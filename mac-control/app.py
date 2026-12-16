"""
mac-control: a small web dashboard to set up and run the remote agents on this Mac,
keep it awake, check its health and read logs. Open it from your iPhone over Tailscale.

  python app.py                 run (default http://127.0.0.1:8787)
  python app.py --print-token   show the login token
"""
import hmac
import html
import http.client
import json
import logging
import os
import re
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
import mimetypes
mimetypes.add_type("application/manifest+json", ".webmanifest")
from datetime import timedelta
from pathlib import Path

from flask import Flask, Response, jsonify, redirect, request, send_from_directory, session

ROOT = Path(__file__).resolve().parent.parent          # mac-remote-agent/
HERE = Path(__file__).resolve().parent
HOME = Path("~/.mac-control").expanduser()
CONF_FILE = HOME / "config.json"
LAUNCH_AGENTS = Path("~/Library/LaunchAgents").expanduser()
UID = os.getuid()
def _nvm_node_bin():
    """Newest Node installed with nvm (background services don't load nvm from the shell profile)."""
    versions = sorted(Path("~/.nvm/versions/node").expanduser().glob("v*/bin"),
                      key=lambda p: [int(x) for x in re.findall(r"\d+", p.parent.name)])
    return str(versions[-1]) if versions else ""


NODE_BIN = _nvm_node_bin()
PATH_DIRS = ":".join(filter(None, [
    "/opt/homebrew/bin", "/usr/local/bin", str(Path.home() / ".local/bin"), NODE_BIN,
    "/usr/bin", "/bin", "/usr/sbin", "/sbin"]))
os.environ["PATH"] = PATH_DIRS + ":" + os.environ.get("PATH", "")

AGENTS = {
    "telegram": {
        "name": "Telegram agent", "label": "com.local.tg-agent", "home": "~/.tg-agent",
        "src": "telegram-agent", "kind": "bot",
        "required": ["TELEGRAM_BOT_TOKEN", "TELEGRAM_OWNER_ID"],
        "about": "Controls the Mac from Telegram: terminal, screen, clicks and apps.",
    },
    "keepawake": {
        "name": "Keep awake", "label": "com.local.keep-awake", "home": "~/.mac-control",
        "src": None, "kind": "keepawake", "required": [], "args": ["-i", "-s", "-m"],
        "about": "Stops the Mac going to sleep while it's plugged in.",
    },
    "keepdisplay": {
        "name": "Keep display on", "label": "com.local.keep-display", "home": "~/.mac-control",
        "src": None, "kind": "keepawake", "required": [], "args": ["-d", "-i", "-s"],
        "about": "Stops the screen turning off and locking by itself. Useful when you travel.",
    },
    "control": {
        "name": "Dashboard", "label": "com.local.mac-control", "home": "~/.mac-control",
        "src": "mac-control", "kind": "self", "required": [],
        "about": "The page you are looking at.",
    },
}
PLACEHOLDERS = {"", "123456789", "U0XXXXXXX", "123456789:AA...", "xoxb-...", "xapp-..."}
# Settings shown as a menu instead of a text box.
CHOICES = {
    "CHAT_MODEL": {
        "label": "Claude model for direct chat", "default": "sonnet",
        "help": "Used when you message the bot in plain words. Applies from your next message.",
        "options": [["haiku", "Haiku: fastest, uses least of your plan"],
                    ["sonnet", "Sonnet: better with unclear or multi-step requests"],
                    ["opus", "Opus: strongest, uses most of your plan"]],
    },
}
SECRET_RE = re.compile(r"TOKEN|SECRET|PASSWORD|API_KEY", re.I)
MASK = "••••"
def _python_app():
    """The .app macOS shows in privacy settings for this Python (what to grant permissions to)."""
    exe = os.path.realpath(sys.executable)
    m = re.match(r"(.*?/Python3?\.framework/Versions/[^/]+)/", exe)
    if m and os.path.isdir(m.group(1) + "/Resources/Python.app"):
        return m.group(1) + "/Resources/Python.app"
    return exe


PYTHON_APP = _python_app()
MAC_APP = os.environ.get("MC_APP") or "/Applications/Mac Ctrl.app"  # the app this runs through


def grant_steps(pane):
    """How to grant a macOS permission to whatever runs this dashboard."""
    if os.path.isdir(MAC_APP):
        return ("open the Mac Ctrl menu bar icon on the Mac and click Allow… next to " + pane + " "
                "(or System Settings → Privacy & Security → " + pane + " → switch on Mac Ctrl). "
                "Then click Restart services there.")
    return ("System Settings → Privacy & Security → " + pane + " → + → press Cmd+Shift+G → paste "
            + PYTHON_APP + " → Open, switch it on, then restart the Control panel from the Agents tab.")
PMSET_RECOMMENDED ="sleep 0 disksleep 0 displaysleep {d} womp 1 autorestart 1 tcpkeepalive 1 powernap 1"


# ------------------------------------------------------------------ config & auth
def load_conf():
    HOME.mkdir(parents=True, exist_ok=True)
    try:
        conf = json.loads(CONF_FILE.read_text())
    except Exception:
        conf = {}
    if "token" not in conf or "secret" not in conf:
        conf.setdefault("token", secrets.token_urlsafe(18))
        conf.setdefault("secret", secrets.token_hex(32))
        CONF_FILE.write_text(json.dumps(conf, indent=2))
        os.chmod(CONF_FILE, 0o600)
    return conf


CONF = load_conf()
os.chdir(str(HERE))  # never depend on the launch folder (e.g. ~/Documents is blocked for background services)
app = Flask(__name__, root_path=str(HERE), instance_path=str(HOME / "instance"),
            static_folder=str(HERE / "static"), static_url_path="/static")
app.secret_key = CONF["secret"]
app.config.update(SESSION_COOKIE_HTTPONLY=True, SESSION_COOKIE_SAMESITE="Strict",
                  PERMANENT_SESSION_LIFETIME=timedelta(days=30))


@app.before_request
def guard():
    if request.path in ("/login", "/api/login", "/api/login-code", "/api/login-link", "/login/open", "/api/health") or request.path.startswith("/static/"):
        return None
    if not session.get("ok"):
        if request.path.startswith("/api/"):
            return jsonify(error="Not signed in"), 401
        return redirect("/login")
    if request.method in ("POST", "PUT", "DELETE") and request.headers.get("X-Requested-With") != "mac-control":
        return jsonify(error="Bad request origin"), 403
    return None


@app.get("/api/health")
def api_health():
    """The Mac Ctrl app asks this every few seconds to check that the dashboard really answers."""
    return jsonify(ok=True)


logging.getLogger("werkzeug").addFilter(lambda r: "/api/health" not in r.getMessage())  # keep those out of the log


@app.get("/login")
def login_page():
    return send_from_directory(HERE / "static", "login.html")


# Sign-in codes: 6 characters, sent by Telegram, good once, for 5 minutes and 5 tries. The Telegram bot makes them
# too (new_login_code in bot.py), so the current one is kept, scrambled, in a file both can reach.
CODE_FILE = HOME / "login-code.json"
CODE_LETTERS = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"  # no 0/O or 1/I/L, which look alike
CODE_SEC, CODE_TRIES = 300, 5
CODE_LOCK = threading.Lock()
code_sends = []  # when the sign-in page asked for codes


def scramble(code):
    return hmac.new(CONF["secret"].encode(), b"login-code:" + code.encode(), "sha256").hexdigest()


def save_code(data):
    fd, tmp = tempfile.mkstemp(dir=str(HOME))  # only readable by this user
    with os.fdopen(fd, "w") as f:
        json.dump(data, f)
    os.replace(tmp, CODE_FILE)


def use_code(code):
    """"" if the code is right (it then stops working), otherwise what to tell the person."""
    code = re.sub(r"[^A-Z0-9]", "", code.upper())
    with CODE_LOCK:
        try:
            c = json.loads(CODE_FILE.read_text())
            live = c["until"] > time.time() and c["tries"] > 0
        except (OSError, ValueError, KeyError, TypeError):
            live = False
        if not live:
            return "That code has expired. Get a new one."
        if hmac.compare_digest(scramble(code), c["code"]):
            CODE_FILE.unlink(missing_ok=True)
            return ""
        c["tries"] -= 1
        save_code(c)
        return "Wrong code. Check it and try again." if c["tries"] else "Too many wrong tries. Get a new code."


def telegram(method, **data):
    env = {i["key"]: i["value"].strip("'\"") for i in parse_env(read_env_lines(AGENTS["telegram"]))}
    data["chat_id"] = env["TELEGRAM_OWNER_ID"]
    req = urllib.request.Request("https://api.telegram.org/bot{}/{}".format(env["TELEGRAM_BOT_TOKEN"], method),
                                 json.dumps(data).encode(), {"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=10) as r:
        return json.loads(r.read())["result"]


@app.post("/api/login-code")
def api_login_code():
    """Send a sign-in code to the owner's own Telegram chat. The page never sees it."""
    if request.headers.get("X-Requested-With") != "mac-control":
        return jsonify(error="Bad request origin"), 403
    now = time.time()
    with CODE_LOCK:
        code_sends[:] = [t for t in code_sends if now - t < 900]
        if code_sends and now - code_sends[-1] < 20 or len(code_sends) >= 6:
            return jsonify(error="Wait a little before asking for another code."), 429
        code_sends.append(now)
        code = "".join(secrets.choice(CODE_LETTERS) for _ in range(6))
        save_code({"code": scramble(code), "until": now + CODE_SEC, "tries": CODE_TRIES})
    try:
        telegram("sendMessage", parse_mode="HTML", reply_markup={"inline_keyboard": [[{"text": "📋 Copy", "copy_text": {"text": code}}]]},
                 text="Mac Ctrl sign-in code:\n<code>{}</code>\n\nIt works once, for 5 minutes. If you didn't ask for it, ignore it and don't share it.".format(code))
    except Exception as e:  # the address in some errors contains the bot's token, so only log the kind
        print("couldn't send a sign-in code:", type(e).__name__, flush=True)
        return jsonify(error="Couldn't reach Telegram. Use the login token instead."), 502
    return jsonify(ok=True)


@app.post("/api/login")
def api_login():
    body = request.get_json(silent=True) or {}
    if body.get("code"):
        error = use_code(str(body["code"]))
    else:
        error = "" if hmac.compare_digest(str(body.get("token", "")).strip().encode(), CONF["token"].encode()) else "Wrong token"
    if not error:
        session.permanent = True
        session["ok"] = True
        return jsonify(ok=True)
    time.sleep(1.5)
    return jsonify(error=error), 401


# Automatic sign-in from the Mac Ctrl app. The app can read the login token on this Mac; it swaps it for a link that
# works once within 60 seconds and opens that, so the token itself never ends up in the browser's history.
login_links = {}  # key: when it stops working


@app.post("/api/login-link")
def api_login_link():
    token = str((request.get_json(silent=True) or {}).get("token", ""))
    if not hmac.compare_digest(token.strip().encode(), CONF["token"].encode()):
        time.sleep(1.5)
        return jsonify(error="Wrong token"), 401
    now = time.time()
    with CODE_LOCK:
        for k in [k for k, until in login_links.items() if until < now]:
            del login_links[k]
        key = secrets.token_urlsafe(32)
        login_links[key] = now + 60
    return jsonify(path="/login/open?key=" + key)


@app.get("/login/open")
def login_open():
    with CODE_LOCK:
        until = login_links.pop(request.args.get("key", ""), 0)
    if until > time.time():
        session.permanent = True
        session["ok"] = True
    return redirect("/")  # shows the sign-in page if the link was old and this browser isn't signed in


@app.post("/api/logout")
def api_logout():
    session.clear()
    return jsonify(ok=True)


@app.get("/")
def index():
    return send_from_directory(HERE / "static", "index.html")


# ------------------------------------------------------------------ helpers
def run(cmd, timeout=30, **kw):
    try:
        r = subprocess.run(cmd, capture_output=True, text=True, errors="replace", timeout=timeout, **kw)
        return r.returncode, (r.stdout + r.stderr)
    except FileNotFoundError:
        return 127, "{}: not found".format(cmd[0])
    except subprocess.TimeoutExpired:
        return 124, "timed out after {}s".format(timeout)


def agent_or_404(aid):
    a = AGENTS.get(aid)
    if not a:
        raise KeyError(aid)
    return a


@app.errorhandler(KeyError)
def not_found(e):
    return jsonify(error="Unknown agent: {}".format(e)), 404


def home_of(a):
    return Path(a["home"]).expanduser()


def plist_of(a):
    return LAUNCH_AGENTS / (a["label"] + ".plist")


def launchd_status(label):
    rc, out = run(["launchctl", "print", "gui/{}/{}".format(UID, label)])
    if rc != 0:
        return {"loaded": False, "running": False, "pid": None, "last_exit": None}
    state = re.search(r"^\s*state = (\S+)", out, re.M)
    pid = re.search(r"^\s*pid = (\d+)", out, re.M)
    last = re.search(r"last exit code = (.+)", out)
    return {
        "loaded": True,
        "running": bool(state and state.group(1) == "running"),
        "pid": int(pid.group(1)) if pid else None,
        "last_exit": last.group(1).strip() if last else None,
    }


# ------------------------------------------------------------------ .env handling
def env_path(a):
    return home_of(a) / ".env"


def example_path(a):
    return ROOT / a["src"] / ".env.example" if a.get("src") else None


def read_env_lines(a):
    p = env_path(a)
    if p.exists():
        return p.read_text().splitlines()
    ex = example_path(a)
    if ex and ex.exists():
        return ex.read_text().splitlines()
    return []


def parse_env(lines):
    items, comments = [], []
    for line in lines:
        s = line.strip()
        if not s:
            comments = []
            continue
        if s.startswith("#"):
            if "=" in s and re.match(r"#\s*[A-Z_]+=", s):
                continue  # commented-out alternative value, not a description
            comments.append(s.lstrip("# ").strip())
            continue
        if "=" in s:
            k, v = s.split("=", 1)
            items.append({"key": k.strip(), "value": v.strip(), "help": " ".join(comments)})
            comments = []
    return items


def env_values(a):
    return {i["key"]: i["value"] for i in parse_env(read_env_lines(a))}


def is_configured(a):
    if not a["required"]:
        return True
    if not env_path(a).exists():
        return False
    vals = env_values(a)
    return all(vals.get(k, "") not in PLACEHOLDERS and not vals.get(k, "").endswith("...") for k in a["required"])


def masked(key, value):
    if SECRET_RE.search(key) and value and value not in PLACEHOLDERS:
        return MASK + value[-4:]
    return value


# ------------------------------------------------------------------ agents API
def agent_info(aid):
    a = AGENTS[aid]
    st = launchd_status(a["label"])
    info = {
        "id": aid, "name": a["name"], "about": a["about"], "kind": a["kind"], "label": a["label"],
        "installed": plist_of(a).exists(), "configured": is_configured(a),
        "has_settings": a["kind"] == "bot", "has_logs": a["kind"] in ("bot", "self"),
        "home": str(home_of(a)),
    }
    info.update(st)
    return info


@app.get("/api/agents")
def api_agents():
    return jsonify([agent_info(k) for k in AGENTS])


@app.get("/api/agents/<aid>/env")
def api_env_get(aid):
    a = agent_or_404(aid)
    items = parse_env(read_env_lines(a))
    if aid == "telegram" and not any(i["key"] == "CHAT_MODEL" for i in items):
        items.append({"key": "CHAT_MODEL", "value": "", "help": ""})
    for i in items:
        if i["key"] in CHOICES:
            c = CHOICES[i["key"]]
            i["value"] = i["value"] or c["default"]
            i.update(label=c["label"], help=c["help"], options=list(c["options"]))
            if i["value"] not in [o[0] for o in i["options"]]:  # set by hand in the file: keep it selectable
                i["options"].append([i["value"], i["value"]])
        i["secret"] = bool(SECRET_RE.search(i["key"]))
        i["placeholder"] = ""
        if i["value"] in PLACEHOLDERS or i["value"].endswith("..."):
            i["placeholder"], i["value"] = i["value"], ""
        i["value"] = masked(i["key"], i["value"])
        i["required"] = i["key"] in a["required"]
    items.sort(key=lambda i: i["key"] not in CHOICES)  # menus first, the rest in file order
    return jsonify(exists=env_path(a).exists(), path=str(env_path(a)), items=items)


@app.put("/api/agents/<aid>/env")
def api_env_put(aid):
    a = agent_or_404(aid)
    if a["kind"] != "bot":
        return jsonify(error="This item has no settings"), 400
    new = (request.get_json(silent=True) or {}).get("values", {})
    lines = read_env_lines(a)
    now = env_values(a)
    for k, c in CHOICES.items():
        if k in new and new[k] != now.get(k) and new[k] not in [o[0] for o in c["options"]]:
            return jsonify(error="Pick one of the listed options for: " + c["label"]), 400
    seen = set()
    out = []
    for line in lines:
        m = re.match(r"^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=", line)
        if m and m.group(1) in new:
            k = m.group(1)
            seen.add(k)
            v = str(new[k]).replace("\n", " ").strip()
            if v.startswith(MASK):
                out.append(line)  # unchanged secret
            else:
                out.append("{}={}".format(k, v))
        else:
            out.append(line)
    for k, v in new.items():
        if k not in seen and re.match(r"^[A-Za-z_][A-Za-z0-9_]*$", k) and not str(v).startswith(MASK):
            out.append("{}={}".format(k, str(v).strip()))
    p = env_path(a)
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_text("\n".join(out) + "\n")
    os.chmod(p, 0o600)
    return jsonify(ok=True, configured=is_configured(a))


def write_keepawake_plist(a):
    LAUNCH_AGENTS.mkdir(parents=True, exist_ok=True)
    plist_of(a).write_text("""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>{label}</string>
  <key>ProgramArguments</key><array>
    <string>/usr/bin/caffeinate</string>{args}
  </array>
  <!-- starts at login and again if it stops; turning it off disables it, so it then stays off -->
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict></plist>
""".format(label=a["label"], args="".join("<string>{}</string>".format(x) for x in a["args"])))


@app.post("/api/agents/<aid>/<action>")
def api_agent_action(aid, action):
    a = agent_or_404(aid)
    target = "gui/{}/{}".format(UID, a["label"])
    st = launchd_status(a["label"])

    # Stop = bootout + "disable", so macOS does NOT start it again at the next login.
    # Start/install/restart = "enable" first, so it comes back at every login.
    if action in ("install", "start", "restart", "uninstall"):
        run(["launchctl", "enable", target])

    if action == "install":
        if a["kind"] == "keepawake":
            write_keepawake_plist(a)
            if st["loaded"]:
                run(["launchctl", "bootout", target])
            rc, out = run(["launchctl", "bootstrap", "gui/{}".format(UID), str(plist_of(a))])
            if rc == 0:  # in case an older copy of its settings doesn't start it on loading
                rc, out = run(["launchctl", "kickstart", target])
            return jsonify(ok=rc == 0, output=out or "Keep-awake installed and running.")
        if a["kind"] != "bot":
            return jsonify(error="Run mac-control/install.sh in Terminal to install the control panel."), 400
        if not is_configured(a):
            return jsonify(error="Fill in the required settings first: " + ", ".join(a["required"])), 400
        script = ROOT / a["src"] / "install.sh"
        rc, out = run(["/bin/zsh", str(script)], timeout=900, cwd=str(ROOT / a["src"]))
        return jsonify(ok=rc == 0, output=out[-8000:])

    if action == "uninstall":
        if a["kind"] == "self":
            return jsonify(error="Can't uninstall the control panel from itself."), 400
        if st["loaded"]:
            run(["launchctl", "bootout", target])
        if plist_of(a).exists():
            plist_of(a).unlink()
        return jsonify(ok=True, output="Removed {} from login items. Settings in {} were kept.".format(
            a["label"], home_of(a)))

    if action == "start":
        if a["kind"] == "keepawake" and not st["loaded"]:
            write_keepawake_plist(a)
        if not plist_of(a).exists():
            return jsonify(error="Not installed yet. Fill in settings, then Install."), 400
        if st["loaded"]:
            rc, out = run(["launchctl", "kickstart", target])
        else:
            rc, out = run(["launchctl", "bootstrap", "gui/{}".format(UID), str(plist_of(a))])
            if rc == 0:  # in case an older copy of its settings doesn't start it on loading
                rc, out = run(["launchctl", "kickstart", target])
        return jsonify(ok=rc == 0, output=out)

    if action == "stop":
        if a["kind"] == "self":
            return jsonify(error="Stopping the control panel would cut you off. Use Restart."), 400
        rc, out = run(["launchctl", "bootout", target]) if st["loaded"] else (0, "Already stopped.")
        run(["launchctl", "disable", target])
        return jsonify(ok=rc == 0, output=out or "Stopped. It stays off after a restart until you start it again.")

    if action == "restart":
        if a["kind"] == "self":
            subprocess.Popen(["/bin/sh", "-c", "sleep 1; launchctl kickstart -k " + target],
                             start_new_session=True)
            return jsonify(ok=True, output="Restarting… reload in a few seconds.")
        if not st["loaded"]:
            return api_agent_action(aid, "start")
        rc, out = run(["launchctl", "kickstart", "-k", target])
        return jsonify(ok=rc == 0, output=out)

    return jsonify(error="Unknown action"), 400


# ------------------------------------------------------------------ logs
def tail(path, lines, max_bytes=512 * 1024):
    if not path.exists():
        return ""
    with open(path, "rb") as f:
        f.seek(0, 2)
        size = f.tell()
        f.seek(max(0, size - max_bytes))
        data = f.read().decode("utf-8", "replace")
    return "\n".join(data.splitlines()[-lines:])


@app.get("/api/agents/<aid>/logs")
def api_logs(aid):
    a = agent_or_404(aid)
    stream = "err" if request.args.get("stream") == "err" else "out"
    lines = min(int(request.args.get("lines", 300)), 5000)
    p = home_of(a) / "logs" / "{}.log".format(stream)
    stat = p.stat() if p.exists() else None
    return jsonify(path=str(p), exists=bool(stat), size=stat.st_size if stat else 0,
                   modified=stat.st_mtime if stat else None, text=tail(p, lines))


@app.delete("/api/agents/<aid>/logs")
def api_logs_clear(aid):
    a = agent_or_404(aid)
    for s in ("out", "err"):
        p = home_of(a) / "logs" / "{}.log".format(s)
        if p.exists():
            p.write_text("")
    return jsonify(ok=True)


# ------------------------------------------------------------------ power
def pmset_settings():
    rc, out = run(["pmset", "-g", "custom"])
    sections, cur = {}, None
    for line in out.splitlines():
        if line.strip().endswith(":") and not line.startswith(" "):
            cur = line.strip()[:-1]
            sections[cur] = {}
        elif cur and line.strip():
            parts = line.split()
            sections[cur][" ".join(parts[:-1])] = parts[-1]
    return sections


def assertions():
    rc, out = run(["pmset", "-g", "assertions"])
    summary, holders = {}, []
    in_list = False
    for line in out.splitlines():
        if line.startswith("Listed by owning process"):
            in_list = True
            continue
        if not in_list:
            m = re.match(r"^\s+(\w+)\s+(\d+)$", line)
            if m:
                summary[m.group(1)] = int(m.group(2))
        else:
            m = re.match(r"^\s+pid (\d+)\((.+?)\): \[[^\]]+\] [\d:]+ (\w+) named: \"(.*)\"", line)
            if m:
                holders.append({"pid": int(m.group(1)), "process": m.group(2), "type": m.group(3),
                                "name": m.group(4)[:120]})
    return summary, holders


def sudo_pmset_ok():
    rc, _ = run(["sudo", "-n", "/usr/bin/pmset", "-g"], timeout=5)
    return rc == 0


@app.get("/api/power")
def api_power():
    settings = pmset_settings()
    ac = settings.get("AC Power") or next(iter(settings.values()), {})
    summary, holders = assertions()
    ka = launchd_status(AGENTS["keepawake"]["label"])
    kd = launchd_status(AGENTS["keepdisplay"]["label"])
    sleep_min = int(ac.get("sleep", "1") or 1)
    never_sleeps = sleep_min == 0 or ka["running"] or kd["running"]
    return jsonify(
        settings=settings, ac=ac, assertions=summary, holders=holders,
        keepawake=ka, keepdisplay=kd, sleep_minutes=sleep_min, never_sleeps=never_sleeps,
        autorestart=ac.get("autorestart") == "1",
        sudo_ok=sudo_pmset_ok(),
        command="sudo pmset -a " + PMSET_RECOMMENDED.format(d=10),
        sudoers_line="{} ALL=(root) NOPASSWD: /usr/bin/pmset".format(os.environ.get("USER", "you")),
    )


@app.post("/api/power/apply")
def api_power_apply():
    body = request.get_json(silent=True) or {}
    d = int(body.get("displaysleep", 10))
    d = max(0, min(d, 180))
    args = PMSET_RECOMMENDED.format(d=d).split()
    cmd_text = "sudo pmset -a " + " ".join(args)
    if not sudo_pmset_ok():
        return jsonify(ok=False, needs_password=True, command=cmd_text), 403
    rc, out = run(["sudo", "-n", "/usr/bin/pmset", "-a"] + args)
    return jsonify(ok=rc == 0, output=out or "Applied: " + cmd_text)


@app.post("/api/power/wake")
def api_wake():
    # Declares user activity: turns the display on (does not unlock a locked screen)
    subprocess.Popen(["caffeinate", "-u", "-t", "5"], start_new_session=True)
    return jsonify(ok=True, output="Display woken.")


@app.post("/api/power/display-off")
def api_display_off():
    rc, out = run(["pmset", "displaysleepnow"])
    return jsonify(ok=rc == 0, output=out or "Display is going to sleep.")


# ------------------------------------------------------------------ system
_cache = {}


def cached(key, fn, ttl=300):
    hit = _cache.get(key)
    if hit and time.time() - hit[0] < ttl:
        return hit[1]
    val = fn()
    _cache[key] = (time.time(), val)
    return val


TAILSCALE = shutil.which("tailscale") or "/Applications/Tailscale.app/Contents/MacOS/Tailscale"


def tailscale(*args, timeout=8):
    # The Mac app's binary only acts as a CLI when it looks like it was started from a shell (SHLVL set);
    # under launchd it otherwise tries to launch the GUI and fails with "CLIError error 3".
    return run([TAILSCALE] + list(args), timeout=timeout, env=dict(os.environ, SHLVL="1"))


def tailscale_info():
    if not os.path.exists(TAILSCALE):
        return {"installed": False}
    rc, out = tailscale("status", "--json")
    try:
        j = json.loads(out)
    except ValueError:
        return {"installed": True, "running": False, "error": out.strip()[:200]}
    me = j.get("Self") or {}
    return {"installed": True, "running": j.get("BackendState") == "Running", "state": j.get("BackendState"),
            "dns": (me.get("DNSName") or "").rstrip("."), "ips": me.get("TailscaleIPs") or [],
            "tailnet": (j.get("CurrentTailnet") or {}).get("Name", ""),
            "peers": sum(1 for p in (j.get("Peer") or {}).values() if p.get("Online"))}


# ------------------------------------------------------------------ local servers (a React app on port 3000, say)
MY_PORT = int(os.environ.get("MC_PORT", "8787"))
NOT_WEB = {22, 88, 443, 445, 3283, 3306, 5432, 5900, 6379, 9222, 9229, 11211, 27017}  # databases, debuggers, macOS itself
# Vite refuses addresses it doesn't know. It accepts the one in this setting, if set when it starts (undocumented).
VITE_HOST = "__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS"


def tailnet_name():
    return cached("ts", tailscale_info, 20).get("dns") or ""


def vite_env():
    """tmux options that let dev servers started in the shared terminal be opened from the phone."""
    name = tailnet_name()
    return ["-e", "{}={}".format(VITE_HOST, name)] if name else []


def shared_ports():
    """{port: target} for what Tailscale already shares, apart from this dashboard."""
    rc, out = tailscale("serve", "status", "--json")
    try:
        web = json.loads(out).get("Web") or {}
    except (ValueError, AttributeError):
        return {}
    found = {}
    for host, conf in web.items():
        port = host.rpartition(":")[2]
        target = ((conf.get("Handlers") or {}).get("/") or {}).get("Proxy", "")
        if port.isdigit() and int(port) != 443 and target:
            found[int(port)] = target
    return found


def listening():
    """{port: pid} of this user's programs waiting for connections, without macOS's own."""
    rc, out = run(["lsof", "-nP", "-iTCP", "-sTCP:LISTEN", "-a", "-u", str(os.getuid()), "-Fpn"], timeout=10)
    found, pid = [], None
    for line in out.splitlines():
        if line[:1] == "p":
            pid = int(line[1:])
        elif line[:1] == "n":
            port = line.rpartition(":")[2]
            if port.isdigit() and int(port) < 49152 and int(port) not in NOT_WEB and int(port) != MY_PORT:
                found.append((int(port), pid))
    if not found:
        return {}
    rc, out = run(["ps", "-o", "pid=,comm=", "-p", ",".join(sorted({str(p) for _, p in found}))], timeout=5)
    paths = dict(l.strip().split(None, 1) for l in out.splitlines() if " " in l.strip())
    system = ("/System/", "/usr/libexec/", "/usr/sbin/", "/Library/Apple/")
    ports = {}
    for port, pid in found:  # Tailscale itself also listens on every port it shares, so leave it out
        path = paths.get(str(pid), "")
        if not path.startswith(system) and "tailscale" not in path.lower():
            ports.setdefault(port, (pid, path))
    return ports


def web_get(port, host, scheme="http"):
    """(status, first part of the page), or None if nothing there speaks http."""
    try:
        if scheme == "https":
            ctx = ssl.create_default_context()
            ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE  # local servers sign their own certificates
            c = http.client.HTTPSConnection("localhost", port, timeout=2, context=ctx)
        else:
            c = http.client.HTTPConnection("localhost", port, timeout=2)
        c.request("GET", "/", headers={"Host": host, "Accept": "text/html"})
        r = c.getresponse()
        page = r.read(20000).decode("utf-8", "replace")
        c.close()
        return r.status, page
    except (OSError, http.client.HTTPException):
        return None


# A Mac app's own program, such as Warp. Not .../Xcode.app/Contents/Developer, where Apple's python3 lives.
MAC_APP_PROGRAM = re.compile(r"^(/Users/[^/]+)?/Applications/([^/]+/)?[^/]+\.app/Contents/(MacOS|Frameworks|Helpers|Resources)/")


def look_at(port, pid, path):
    scheme, got = "http", web_get(port, "localhost:{}".format(port))
    if got is None or (got[0] == 400 and "https" in got[1].lower()):
        scheme, got = "https", web_get(port, "localhost:{}".format(port), "https")
    if got is None:
        return None
    name = tailnet_name()
    blocked = ""
    if name and got[0] != 403:
        remote = web_get(port, name + ":{}".format(port), scheme)
        if remote and remote[0] in (400, 403):  # it answers on the Mac but not to the Tailscale address
            blocked = "vite" if "allowedHosts" in remote[1] else "other"
    m = re.search(r"<title[^>]*>([^<]{1,120})", got[1], re.I)
    rc, out = run(["lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"], timeout=5)
    folder = next((l[1:] for l in out.splitlines() if l.startswith("n")), "")
    return {"port": port, "scheme": scheme, "program": os.path.basename(path), "folder": folder,
            "title": html.unescape(m.group(1)).strip() if m else "", "blocked": blocked,
            "no_page": got[0] >= 400 and not m and bool(MAC_APP_PROGRAM.match(path))}


def find_servers():
    ports = listening()
    with ThreadPoolExecutor(8) as pool:
        found = pool.map(lambda i: look_at(i[0], *i[1]), sorted(ports.items()))
    return sorted((s for s in found if s), key=lambda s: (s["blocked"] == "other", s["port"]))


@app.get("/api/servers")
def api_servers():
    name, shared = tailnet_name(), shared_ports()
    servers = [dict(s) for s in cached("servers", find_servers, 5)]
    for s in servers:
        s["shared"] = s["port"] in shared
        s["url"] = "https://{}:{}/".format(name, s["port"]) if name else ""
    servers = [s for s in servers if s["shared"] or not s["no_page"]]  # a shared one stays, so it can be stopped
    if name:
        run(["tmux", "set-environment", "-g", VITE_HOST, name], timeout=5)  # for terminals opened from now on
    running = {s["port"] for s in servers}
    return jsonify(servers=servers, stale=sorted(p for p in shared if p not in running), tailscale=bool(name),
                   fix="export {}={}".format(VITE_HOST, name) if name else "")


@app.post("/api/servers/<int:port>/share")
def api_server_share(port):
    """Share one running local server with this user's own Tailscale devices (never the public internet)."""
    s = next((s for s in find_servers() if s["port"] == port), None)
    if not s:
        return jsonify(error="Nothing is running on port {} now.".format(port)), 404
    if not tailnet_name():
        return jsonify(error="Tailscale isn't connected on the Mac."), 400
    target = "{}://localhost:{}".format("https+insecure" if s["scheme"] == "https" else "http", port)
    rc, out = tailscale("serve", "--bg", "--yes", "--https={}".format(port), target, timeout=20)
    if rc != 0:
        return jsonify(error="Tailscale couldn't share it: " + out.strip()[:300]), 500
    return jsonify(ok=True, url="https://{}:{}/".format(tailnet_name(), port))


@app.post("/api/servers/<int:port>/unshare")
def api_server_unshare(port):
    if port not in shared_ports():  # this also protects the dashboard's own address
        return jsonify(error="Port {} isn't shared.".format(port)), 404
    rc, out = tailscale("serve", "--https={}".format(port), "off", timeout=20)
    return jsonify(ok=True) if rc == 0 else (jsonify(error=out.strip()[:300]), 500)


def memory_info():
    total = int(run(["sysctl", "-n", "hw.memsize"])[1].strip() or 0)
    rc, out = run(["vm_stat"])
    page = int(re.search(r"page size of (\d+)", out).group(1)) if "page size" in out else 16384
    def pages(name):
        m = re.search(r"{}:\s+(\d+)".format(re.escape(name)), out)
        return int(m.group(1)) if m else 0
    used = (pages("Pages active") + pages("Pages wired down") + pages("Pages occupied by compressor")) * page
    return {"total": total, "used": used}


@app.get("/api/system")
def api_system():
    boot = re.search(r"sec = (\d+)", run(["sysctl", "-n", "kern.boottime"])[1])
    du = shutil.disk_usage("/")
    tools = {t: bool(shutil.which(t)) for t in ("tmux", "cliclick", "brew")}
    rc, tmux_out = run(["tmux", "ls"], timeout=5)
    return jsonify(
        hostname=socket.gethostname(),
        macos=cached("macos", lambda: run(["sw_vers", "-productVersion"])[1].strip(), 3600),
        chip=cached("chip", lambda: run(["sysctl", "-n", "machdep.cpu.brand_string"])[1].strip(), 3600),
        uptime=int(time.time() - int(boot.group(1))) if boot else None,
        load=os.getloadavg(), cpus=os.cpu_count(),
        memory=memory_info(), disk={"total": du.total, "used": du.used},
        tailscale=cached("ts", tailscale_info, 20),
        tools=tools,
        tmux=[l.split(":")[0] for l in tmux_out.splitlines()] if rc == 0 else [],
        screen_sharing=run(["launchctl", "print", "system/com.apple.screensharing"], timeout=5)[0] == 0,
    )


@app.get("/api/perms")
def api_perms():
    """Permissions as the services see them (asked through the Mac Ctrl app, which runs them)."""
    exe = os.path.join(MAC_APP, "Contents/MacOS/Mac Ctrl")
    if not os.path.exists(exe):
        return jsonify(app=False)
    rc, out = run([exe, "--perms"], timeout=10)
    try:
        perms = json.loads(out.strip().splitlines()[-1])
    except (ValueError, IndexError):
        return jsonify(app=True, error=out.strip()[:200])
    # Full Disk Access: test real access to folders only it unlocks (more reliable than the app's own probe).
    perms["disk"] = _has_full_disk_access()
    return jsonify(app=True, perms=perms, via_app=_parent_is_app())


def _has_full_disk_access():
    """Every folder must open: macOS 27.3 can also give an app just one of them. Stops at the first that doesn't."""
    found = False
    for p in ("~/Library/Safari", "~/Library/Mail", "~/Library/Messages"):
        p = os.path.expanduser(p)
        if os.path.isdir(p):
            try:
                os.listdir(p)
                found = True
            except PermissionError:
                return False
    return found


def _parent_is_app():
    rc, out = run(["ps", "-o", "comm=", "-p", str(os.getppid())], timeout=5)
    return MAC_APP + "/" in out


@app.get("/api/screenshot")
def api_screenshot():
    path = os.path.join(tempfile.gettempdir(), "mac-control-shot.jpg")
    rc, out = run(["screencapture", "-x", "-m", "-t", "jpg", path], timeout=20)
    if rc != 0 or not os.path.exists(path):
        return jsonify(error="Can't capture the screen yet: macOS needs Screen Recording permission. To fix: "
                             + grant_steps("Screen Recording")), 500
    size = request.args.get("size", "1280")
    q = request.args.get("q", "60")
    run(["sips", "-Z", size if size.isdigit() else "1280",
         "-s", "formatOptions", q if q.isdigit() and 10 <= int(q) <= 90 else "60", path])
    with open(path, "rb") as f:
        data = f.read()
    os.remove(path)
    return Response(data, mimetype="image/jpeg", headers={"Cache-Control": "no-store"})


# ------------------------------------------------------------------ terminal (shared tmux session, same one Telegram uses)
TMUX_SESSION = "main"
TERM_FILE = HOME / "term.json"  # remembers the folder a new terminal starts in
FDA_HELP = ("macOS is blocking the dashboard from reading {path}.\n\nTo fix: " + grant_steps("Full Disk Access").replace("{", "{{").replace("}", "}}")
            + "\n\nIf you chose folders instead, add this one: System Settings → Privacy & Security → Full Disk Access → the info button next to Mac Ctrl."
            + "\n\n(Or tap the folder name above and pick a folder outside Documents, Desktop and Downloads.)")
TERM_KEYS = {  # button name -> tmux key name (only these are accepted)
    "Enter": "Enter", "Escape": "Escape", "C-c": "C-c", "C-d": "C-d", "Tab": "Tab", "BTab": "BTab",
    "Up": "Up", "Down": "Down", "Left": "Left", "Right": "Right", "BSpace": "BSpace",
    "PageUp": "PPage", "PageDown": "NPage", "y": "y", "n": "n", "1": "1", "2": "2", "3": "3",
}


def tmux(*args, timeout=10):
    return run(["tmux"] + list(args), timeout=timeout)


def term_exists():
    return tmux("has-session", "-t", TMUX_SESSION)[0] == 0


def term_start_dir():
    try:
        d = json.loads(TERM_FILE.read_text())["cwd"]
        if os.path.isdir(d):
            return d
    except Exception:
        pass
    return str(Path.home())


@app.get("/api/term")
def api_term():
    if not shutil.which("tmux"):
        return jsonify(exists=False, error="tmux isn't installed: brew install tmux")
    if not term_exists():
        return jsonify(exists=False, start_dir=term_start_dir())
    lines = min(max(request.args.get("lines", 0, type=int), 0), 2000)
    args = ["capture-pane", "-p", "-t", TMUX_SESSION]
    if lines:
        args += ["-S", "-{}".format(lines)]
    rc, out = tmux(*args)
    rc2, info = tmux("display", "-p", "-t", TMUX_SESSION,
                     "#{pane_current_command}\t#{pane_current_path}\t#{window_width}\t#{window_height}\t#{session_attached}")
    cmd, cwd, w, h, attached = (info.strip().split("\t") + ["", "", "0", "0", "0"])[:5]
    return jsonify(exists=True, text="\n".join(l.rstrip() for l in out.splitlines()).rstrip("\n"),
                   cmd=cmd, cwd=cwd, start_dir=term_start_dir(), cols=int(w or 0), rows=int(h or 0), attached=int(attached or 0))


@app.post("/api/term/start")
def api_term_start():
    body = request.get_json(silent=True) or {}
    cwd = os.path.expanduser(body.get("cwd") or term_start_dir())
    if not os.path.isdir(cwd):
        return jsonify(error="Not a folder: " + cwd), 400
    try:
        os.listdir(cwd)
    except PermissionError:
        return jsonify(error=FDA_HELP.format(path=cwd)), 400
    created = False
    if not term_exists():
        cols, rows = int(body.get("cols") or 100), int(body.get("rows") or 36)
        rc, out = tmux("new-session", "-d", "-s", TMUX_SESSION, "-x", str(cols), "-y", str(rows), "-c", cwd, *vite_env())
        if rc != 0:
            return jsonify(error="Couldn't start the terminal: " + out.strip()), 500
        created = True
        time.sleep(0.6)
    return jsonify(ok=True, output="Terminal started." if created else "Terminal is already running.")


@app.post("/api/term/cd")
def api_term_cd():
    """Set the folder a new terminal starts in."""
    path = os.path.abspath(os.path.expanduser((request.get_json(silent=True) or {}).get("path", "").strip() or "~"))
    if not os.path.isdir(path):
        return jsonify(error="Not a folder: " + path), 400
    try:
        os.listdir(path)
    except PermissionError:
        return jsonify(error=FDA_HELP.format(path=path)), 400
    TERM_FILE.write_text(json.dumps({"cwd": path}))
    return jsonify(ok=True, cwd=path)


@app.post("/api/term/send")
def api_term_send():
    body = request.get_json(silent=True) or {}
    if not term_exists():
        return jsonify(error="No terminal running. Press Start first."), 400
    text = body.get("text") or ""
    if text:
        tmux("send-keys", "-t", TMUX_SESSION, "-l", text)
    if body.get("enter", True):
        tmux("send-keys", "-t", TMUX_SESSION, "Enter")
    return jsonify(ok=True)


@app.post("/api/term/key")
def api_term_key():
    key = (request.get_json(silent=True) or {}).get("key", "")
    if key not in TERM_KEYS:
        return jsonify(error="Unknown key"), 400
    if not term_exists():
        return jsonify(error="No terminal running."), 400
    tmux("send-keys", "-t", TMUX_SESSION, TERM_KEYS[key])
    return jsonify(ok=True)


@app.post("/api/term/resize")
def api_term_resize():
    body = request.get_json(silent=True) or {}
    cols = max(40, min(int(body.get("cols") or 100), 300))
    rows = max(12, min(int(body.get("rows") or 36), 120))
    if not term_exists():
        return jsonify(error="No terminal running."), 400
    rc, out = tmux("resize-window", "-t", TMUX_SESSION, "-x", str(cols), "-y", str(rows))
    return jsonify(ok=rc == 0, output=out.strip() or "Resized to {}×{}".format(cols, rows))


@app.post("/api/term/kill")
def api_term_kill():
    if not term_exists():
        return jsonify(ok=True, output="No terminal was running.")
    tmux("kill-session", "-t", TMUX_SESSION)
    return jsonify(ok=True, output="Terminal closed.")


# ------------------------------------------------------------------ mouse / keyboard / open
KEY_ALIASES = {"enter": "return", "escape": "esc", "backspace": "delete", "del": "fwd-delete",
               "up": "arrow-up", "down": "arrow-down", "left": "arrow-left", "right": "arrow-right",
               "pgup": "page-up", "pgdn": "page-down", "pageup": "page-up", "pagedown": "page-down"}
MODS = {"cmd", "ctrl", "alt", "shift", "fn"}
AX_HELP = "macOS needs Accessibility permission before the dashboard can click and type. To fix: " + grant_steps("Accessibility")


def control_blocked(*where):
    """Why macOS would ignore a click at x, y or typing in the front app, or None. With macOS 27.3 people can choose
    which apps Mac Ctrl may control. If the app can't tell, carry on: macOS decides."""
    rc, out = run([os.path.join(MAC_APP, "Contents/MacOS/Mac Ctrl"), "--can-control"] + [str(w) for w in where or ("front",)], timeout=10)
    try:
        answer = json.loads(out.strip().splitlines()[-1])
        if rc == 0 and answer["allowed"] is False:
            return ("Mac Ctrl may not click or type in {}. To allow it, on the Mac: System Settings → Privacy & Security → "
                    "System & App Protection Override → the info button next to Mac Ctrl.").format(answer["app"])
    except (ValueError, IndexError, KeyError, TypeError):
        pass
    return None


def cliclick(args, point=()):
    exe = shutil.which("cliclick")
    if not exe:
        return False, "cliclick isn't installed: brew install cliclick"
    blocked = control_blocked(*point)
    if blocked:
        return False, blocked
    rc, out = run([exe] + args + ["w:300"], timeout=20)
    if "Accessibility privileges not enabled" in out:
        return False, AX_HELP
    return rc == 0, out.strip()


def main_screen_points():
    rc, out = run(["osascript", "-l", "JavaScript", "-e",
                   'ObjC.import("AppKit"); var f=$.NSScreen.mainScreen.frame.size; f.width+","+f.height'], timeout=10)
    try:
        w, h = out.strip().split(",")
        return float(w), float(h)
    except ValueError:
        return None


@app.post("/api/input/click")
def api_input_click():
    body = request.get_json(silent=True) or {}
    try:
        fx, fy = float(body["fx"]), float(body["fy"])
    except (KeyError, TypeError, ValueError):
        return jsonify(error="Missing click position"), 400
    size = main_screen_points()
    if not size:
        return jsonify(error="Couldn't read the screen size"), 500
    x, y = int(max(0, min(fx, 1)) * size[0]), int(max(0, min(fy, 1)) * size[1])
    ok, out = cliclick(["{}:{},{}".format("dc" if body.get("double") else "c", x, y)], (x, y))
    return (jsonify(ok=True, output="Clicked at {}, {}".format(x, y)) if ok else (jsonify(error=out), 400))


@app.post("/api/input/type")
def api_input_type():
    text = (request.get_json(silent=True) or {}).get("text", "")
    if not text:
        return jsonify(error="Nothing to type"), 400
    ok, out = cliclick(["t:" + text])
    return jsonify(ok=True) if ok else (jsonify(error=out), 400)


@app.post("/api/input/key")
def api_input_key():
    combo = (request.get_json(silent=True) or {}).get("combo", "").strip().lower().replace("option", "alt")
    if not combo:
        return jsonify(error="No key given"), 400
    parts = combo.split("+")
    mods = [p for p in parts[:-1] if p in MODS]
    key = KEY_ALIASES.get(parts[-1], parts[-1])
    args = (["kd:" + ",".join(mods)] if mods else []) + [("t:" + key) if len(key) == 1 else ("kp:" + key)]
    if mods:
        args.append("ku:" + ",".join(mods))
    ok, out = cliclick(args)
    return jsonify(ok=True) if ok else (jsonify(error=out), 400)


@app.post("/api/open")
def api_open():
    target = (request.get_json(silent=True) or {}).get("target", "").strip()
    if not target:
        return jsonify(error="Type a website or an app name"), 400
    if "://" in target or target.startswith("localhost") or ("." in target.split("/")[0] and " " not in target):
        url = target if "://" in target else ("http://" if target.startswith("localhost") else "https://") + target
        rc, out = run(["open", url], timeout=20)
    else:
        rc, out = run(["open", "-a", target], timeout=20)
    return jsonify(ok=True, output="Opened " + target) if rc == 0 else (jsonify(error=out.strip()), 400)


if __name__ == "__main__":
    if "--print-token" in sys.argv:
        print(CONF["token"])
        sys.exit(0)
    host = os.environ.get("MC_HOST", "127.0.0.1")
    port = int(os.environ.get("MC_PORT", "8787"))
    print("mac-control on http://{}:{}  (token in {})".format(host, port, CONF_FILE), flush=True)
    app.run(host=host, port=port, threaded=True, debug=False)
