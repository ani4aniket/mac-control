"""
mac-control: a small web dashboard to set up and run the remote agents on this Mac,
keep it awake, check its health and read logs. Open it from your iPhone over Tailscale.

  python app.py                 run (default http://127.0.0.1:8787)
  python app.py --print-token   show the login token
"""
import base64
import ctypes
import hashlib
import hmac
import html
import http.client
import json
import logging
import math
import os
import re
import secrets
import shutil
import socket
import ssl
import struct
import subprocess
import sys
import tempfile
import threading
import wave
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor
import mimetypes
mimetypes.add_type("application/manifest+json", ".webmanifest")
from datetime import timedelta
from pathlib import Path

from flask import Flask, Response, jsonify, redirect, request, send_from_directory, session
from flask.sessions import SecureCookieSessionInterface
from werkzeug.serving import make_server

import lan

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
    "AI_PROVIDER": {
        "label": "AI for plain words and voice", "default": "claude",
        "help": "Does what you ask for in your own words. Everything else works without it. Applies from your next message.",
        "options": [["claude", "Claude: with a paid Claude plan"], ["openai", "ChatGPT: with an OpenAI API key, paid by use"],
                    ["gemini", "Gemini: with a Google API key"], ["ollama", "Ollama: free, runs on this Mac"],
                    ["other", "Another service that works like OpenAI's"]],
    },
    "OPENAI_MODEL": {
        "label": "ChatGPT model", "default": "gpt-6.2-sol", "for": "openai", "help": "",
        "options": [["gpt-6-luna", "GPT-6 Luna: fastest, costs least"], ["gpt-6.2-sol", "GPT-6.2 Sol: better with unclear or multi-step requests"],
                    ["gpt-6.3-astra", "GPT-6.3 Astra: strongest, costs most"]],
    },
    "GEMINI_MODEL": {
        "label": "Gemini model", "default": "gemini-helium", "for": "gemini", "help": "",
        "options": [["gemini-3.5-flash-lite", "Gemini 3.5 Flash-Lite: fastest, costs least"], ["gemini-helium", "Gemini Helium: better with unclear or multi-step requests"],
                    ["gemini-4-carbon", "Gemini 4 Carbon: strongest, needs a paid key"]],
    },
    "CHAT_MODEL": {
        "label": "Claude model", "default": "sonnet", "for": "claude", "help": "",
        "options": [["haiku", "Haiku: fastest, uses least of your plan"],
                    ["sonnet", "Sonnet: better with unclear or multi-step requests"],
                    ["opus", "Opus: strongest, uses most of your plan"]],
    },
}
# Settings that only matter with one AI, shown when it is chosen.
FOR_AI = {"OPENAI_API_KEY": "openai", "GEMINI_API_KEY": "gemini", "OLLAMA_MODEL": "ollama", "OTHER_AI_ADDRESS": "other", "OTHER_AI_MODEL": "other",
          "OTHER_AI_API_KEY": "other", "CLAUDE_CODE_OAUTH_TOKEN": "claude", "CLAUDE_BIN": "claude"}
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


def tool_help(tool, what):
    """What to do when one of the two small tools is missing. They are added after the first visit to the dashboard."""
    if os.path.isdir(MAC_APP):
        return ("{} needs one more step at the Mac: click the Mac Ctrl icon in the menu bar, then the gear, then "
                "Setup guide, and do \"Add the screen and terminal tools\".").format(what)
    return "{} isn't installed: brew install {}".format(tool, tool)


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
def save_conf(conf):
    fd, tmp = tempfile.mkstemp(dir=str(HOME))  # only readable by this user
    with os.fdopen(fd, "w") as f:
        json.dump(conf, f, indent=2)
    os.replace(tmp, CONF_FILE)


def load_conf():
    HOME.mkdir(parents=True, exist_ok=True)
    try:
        conf = json.loads(CONF_FILE.read_text())
    except Exception:
        conf = {}
    if "token" not in conf or "secret" not in conf:
        conf.setdefault("token", secrets.token_urlsafe(18))
        conf.setdefault("secret", secrets.token_hex(32))
        save_conf(conf)
    return conf


CONF = load_conf()
os.chdir(str(HERE))  # never depend on the launch folder (e.g. ~/Documents is blocked for background services)
app = Flask(__name__, root_path=str(HERE), instance_path=str(HOME / "instance"),
            static_folder=str(HERE / "static"), static_url_path="/static")
app.secret_key = CONF["secret"]
app.config.update(SESSION_COOKIE_HTTPONLY=True, SESSION_COOKIE_SAMESITE="Strict",
                  PERMANENT_SESSION_LIFETIME=timedelta(days=30))


class Sessions(SecureCookieSessionInterface):
    def get_cookie_secure(self, app):
        """What was signed in to over https is never sent without it, on a network where others may listen."""
        return bool(lan_visitor()) or request.headers.get("X-Forwarded-Proto") == "https"


app.session_interface = Sessions()


def lan_visitor():
    """The address of a visitor from the home network (see lan.py), or None."""
    return request.environ.get("mc.lan")


def on_this_mac():
    """Asked by a program on this Mac, not through Tailscale or the home network."""
    return not lan_visitor() and request.host == "127.0.0.1:{}".format(MY_PORT) and "X-Forwarded-For" not in request.headers


# Wrong sign-in tries, for each device and for the home network together. Only signing in is stopped: whoever is signed in stays.
TRIES, TRIES_TOGETHER, TRIES_SEC = 5, 20, 900
TRY_LOCK = threading.Lock()
tries = {}  # {device: [when]}


def may_try():
    """"" if this visitor may try to sign in. Counts as a wrong try until right_try() takes it back, so asking many times at once doesn't help."""
    who = lan_visitor() or request.headers.get("X-Forwarded-For", "").rpartition(",")[2].strip()
    if not who:
        return ""  # at the Mac itself
    now, keys = time.time(), [(who, TRIES)] + ([("home network", TRIES_TOGETHER)] if lan_visitor() else [])
    with TRY_LOCK:
        for k in list(tries):
            tries[k] = [t for t in tries[k] if now - t < TRIES_SEC]
            if not tries[k]:
                del tries[k]
        for k, most in keys:
            if len(tries.get(k, [])) >= most:
                return "Too many wrong tries. Try again in {} minutes.".format(max(1, math.ceil((tries[k][0] + TRIES_SEC - now) / 60)))
        for k, _ in keys:
            tries.setdefault(k, []).append(now)
        request.environ["mc.try"] = [k for k, _ in keys] + [now]
    return ""


def right_try():
    *keys, at = request.environ.get("mc.try") or [None]
    with TRY_LOCK:
        for k in keys:
            if at in tries.get(k, []):
                tries[k].remove(at)


@app.before_request
def home_network():
    if not lan_visitor():
        return None
    name = request.host.rpartition(":")[0].lower()
    if name != lan.local_name().lower() and name not in [ip for ip, _ in door.where()[1]]:  # another website pretending to be this one
        return jsonify(error="Unknown address"), 403
    if request.path in ("/api/login-link", "/login/open", "/api/login-code", "/api/visits"):
        return jsonify(error="Not from the local network. Get a code on the Mac: choose Sign-in code under the Mac Ctrl icon."), 403
    if not session.get("ok") and ((request.content_length or 0) > 4096 or request.headers.get("Transfer-Encoding")):
        return jsonify(error="Too much"), 413
    return None


@app.before_request
def guard():
    if request.path in ("/login", "/api/login", "/api/login-code", "/api/login-link", "/login/open", "/api/health", "/api/visits", "/api/lan") or request.path.startswith("/static/"):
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


logging.getLogger("werkzeug").addFilter(lambda r: not any(p in r.getMessage() for p in ("/api/health", "/api/input/pointer")))  # keep those out of the log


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
    body, wait = request.get_json(silent=True) or {}, may_try()
    if wait:
        return jsonify(error=wait), 429
    if body.get("code"):
        error = use_code(str(body["code"]))
    else:
        error = "" if hmac.compare_digest(str(body.get("token", "")).strip().encode(), CONF["token"].encode()) else "Wrong token"
    if not error:
        right_try()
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
    page = request.args.get("tab", "")
    return redirect("/?tab=" + page if re.fullmatch(r"[a-z]{1,12}", page) else "/")  # shows the sign-in page if the link was old and this browser isn't signed in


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
    if aid == "telegram":  # settings files made by older versions don't have all of these
        have = {i["key"] for i in items}
        items += [{"key": k, "value": "", "help": ""} for k in [*CHOICES, *FOR_AI] if k not in have and k != "CLAUDE_BIN"]
    for i in items:
        if i["key"] in CHOICES:
            c = CHOICES[i["key"]]
            i["value"] = i["value"] or c["default"]
            i.update(label=c["label"], help=c["help"], options=list(c["options"]))
            if i["value"] not in [o[0] for o in i["options"]]:  # set by hand in the file: keep it selectable
                i["options"].append([i["value"], i["value"]])
        i["ai"] = CHOICES.get(i["key"], {}).get("for") or FOR_AI.get(i["key"])
        i["secret"] = bool(SECRET_RE.search(i["key"]))
        i["placeholder"] = ""
        if i["value"] in PLACEHOLDERS or i["value"].endswith("..."):
            i["placeholder"], i["value"] = i["value"], ""
        i["value"] = masked(i["key"], i["value"])
        i["required"] = i["key"] in a["required"]
    order = ["AI_PROVIDER", *(k for k in CHOICES if k != "AI_PROVIDER"), *FOR_AI]
    items.sort(key=lambda i: order.index(i["key"]) if i["key"] in order else len(order))  # the AI first, the rest in file order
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
    if "OTHER_AI_ADDRESS" in new and str(new["OTHER_AI_ADDRESS"]).strip() != now.get("OTHER_AI_ADDRESS", "") \
            and str(new.get("OTHER_AI_API_KEY", MASK)).startswith(MASK):
        new["OTHER_AI_API_KEY"] = ""  # a saved key is only for the address it was given for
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


# There can be two Tailscales on a Mac, such as the app and Homebrew's, and only one of them runs.
TAILSCALES = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", os.path.expanduser("~/Applications/Tailscale.app/Contents/MacOS/Tailscale"),
              "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale", "/opt/local/bin/tailscale"]
TS_NAME = re.compile(r"[a-z0-9-]+(\.[a-z0-9-]+)*\.ts\.net", re.I)
TS_PAGE = re.compile(r"https://login\.tailscale\.com/[A-Za-z0-9/?=&_.%-]+")
_ts = {"cli": None, "name": "", "seen": 0}  # the one that answered last, and when a page was last opened over Tailscale


def tailscales():
    found = []
    running = []  # the command next to any Tailscale that runs now, however it was installed
    for path in run(["ps", "-axo", "comm="], timeout=5)[1].splitlines():
        if os.path.basename(path).lower() == "tailscaled" and path.startswith("/"):
            running.append(os.path.join(os.path.dirname(path), "tailscale"))
        elif path.endswith("/Tailscale.app/Contents/MacOS/Tailscale"):
            running.append(path)
    for p in [_ts["cli"], *TAILSCALES, *running, shutil.which("tailscale")]:
        if p and p not in found and os.access(p, os.X_OK):
            found.append(p)
    return found


def tailscale(*args, timeout=8, cli=None):
    """(exit code, answer, warnings and errors). Kept apart: a harmless warning must not spoil the answer."""
    cli = cli or next(iter(tailscales()), None)
    if not cli:
        return 127, "", "Tailscale isn't installed."
    # The Mac app's binary only acts as a CLI when it looks like it was started from a shell (SHLVL set);
    # under launchd it otherwise tries to launch the GUI and fails with "CLIError error 3".
    try:
        r = subprocess.run([cli, *args], capture_output=True, text=True, errors="replace", timeout=timeout,
                           env=dict(os.environ, SHLVL="1", TAILSCALE_BE_CLI="1"))
        return r.returncode, r.stdout, r.stderr.strip()
    except subprocess.TimeoutExpired:
        return 124, "", "It didn't answer within {} seconds.".format(timeout)
    except OSError as e:
        return 126, "", str(e)


def ts_json(out):
    """The answer, even with other lines before or after it."""
    try:
        j = json.loads(out[out.index("{"):out.rindex("}") + 1])
        return j if isinstance(j, dict) else {}
    except ValueError:
        return {}


def seen_over_tailscale():
    """This page was opened over Tailscale a moment ago, so it works, whatever the program on the Mac says."""
    return time.time() - _ts["seen"] < 120


@app.before_request
def notice_tailscale():
    if lan_visitor():
        if request.path != "/api/health" and not request.path.startswith("/static/"):
            agent = request.headers.get("User-Agent", "")
            _visits[lan_visitor()] = (time.time(), bool(session.get("ok")), "iPhone" if "iPhone" in agent else "Phone" if "Android" in agent else "Your device")
        return
    name = request.host.partition(":")[0]
    if not TS_NAME.fullmatch(name):
        return
    if session.get("ok"):
        _ts.update(name=name.lower(), seen=time.time())
    who = request.headers.get("X-Forwarded-For", "").rpartition(",")[2].strip()  # Tailscale fills this in
    if who and request.path != "/api/health" and not request.path.startswith("/static/"):
        if len(_visits) > 100:
            _visits.clear()
        _visits[who] = (time.time(), bool(session.get("ok")), "")


_visits = {}  # {Tailscale address of a device: (when it last asked for something, is it signed in, what it is if it came from the home network)}


@app.get("/api/here")
def api_here():
    """An open page asks for this now and then, so the Mac knows that it is open."""
    return jsonify(ok=True)


@app.get("/api/visits")
def api_visits():
    """For the Mac Ctrl app: which devices use the dashboard now. Answers only on the Mac itself."""
    if not on_this_mac():
        return jsonify(error="Only on the Mac"), 403
    now = time.time()
    return jsonify(visits=[{"ip": ip, "ago": int(now - at), "signed_in": ok, "lan": kind} for ip, (at, ok, kind) in list(_visits.items())])


TS_HELP = {  # state: (what is wrong, what to do, what a button can do)
    "missing": ("Tailscale isn't installed on the Mac", "Install it from tailscale.com/download, then sign in with the same account as on your phone.", None),
    "Stopped": ("Tailscale is off on the Mac", "Connect it here, or choose Connect in Tailscale's menu on the Mac.", "connect"),
    "NeedsLogin": ("Tailscale is signed out on the Mac", "Open it on the Mac and sign in with the same account as on your phone.", "open"),
    "NeedsMachineAuth": ("Tailscale waits for approval", "Whoever manages the Tailscale account has to approve this Mac, on Tailscale's Machines page.", None),
    "InUseOtherUser": ("Tailscale is used by another account on this Mac", "Log in to that account on the Mac and quit Tailscale there, then open it here.", None),
    "Starting": ("Tailscale is starting", "Check again in a moment. If it stays like this, quit Tailscale on the Mac and open it again.", None),
    "silent": ("Tailscale doesn't answer on the Mac", "Open it on the Mac and allow what it asks for. If it is open already, quit it and open it again.", "open"),
}


def tailscale_info():
    best, state, errors = {}, "missing", []
    for cli in tailscales():  # the one that runs, or else the first that says anything
        rc, out, err = tailscale("status", "--json", cli=cli)
        j = ts_json(out)
        now = j.get("BackendState") or "silent"
        now = now if now in TS_HELP or now == "Running" else "silent"
        errors.append({"program": cli, "state": now, "version": (j.get("Version") or "").partition("-")[0], "said": err[:300] or ("" if j else out.strip()[:300])})
        if state == "missing" or state == "silent" and now != "silent" or now == "Running":
            best, state, _ts["cli"] = j, now, cli
        if now == "Running":
            break
    me, proof = best.get("Self") or {}, seen_over_tailscale()
    title, todo, fix = ("", "", None) if state == "Running" or proof else TS_HELP[state]
    return {"installed": state != "missing" or proof, "running": state == "Running" or proof, "state": state,
            "dns": (me.get("DNSName") or "").rstrip(".") or (_ts["name"] if proof else ""), "ips": best.get("TailscaleIPs") or [],
            "tailnet": (best.get("CurrentTailnet") or {}).get("Name", ""),
            "peers": sum(1 for p in (best.get("Peer") or {}).values() if p.get("Online")),
            "https": bool(best.get("CertDomains")), "title": title, "todo": todo, "fix": fix, "programs": errors}


def shares():
    """{port: target} for everything Tailscale shares from this Mac."""
    found = {}
    for host, conf in (ts_json(tailscale("serve", "status", "--json")[1]).get("Web") or {}).items():
        port = host.rpartition(":")[2]
        target = (((conf or {}).get("Handlers") or {}).get("/") or {}).get("Proxy", "")
        if port.isdigit() and target:
            found[int(port)] = target
    return found


def mine(target):
    return re.search(r":{}/?$".format(MY_PORT), target) is not None


def answers_at(ip, name, port):
    """Asks for the dashboard the way a phone does. None if it answers, or else what went wrong."""
    try:
        with socket.create_connection((ip, port), 5) as raw:
            raw.settimeout(20)  # the first time, Tailscale gets a certificate
            with ssl.create_default_context().wrap_socket(raw, server_hostname=name) as c:
                c.sendall("GET /api/health HTTP/1.0\r\nHost: {}\r\n\r\n".format(name).encode())
                head = c.recv(200).decode("latin-1")
        return None if " 200 " in head else "It answered: " + head.partition("\r")[0][:80]
    except (OSError, ValueError) as e:
        return str(e)[:200]


# The home network, without Tailscale: see lan.py. Off until the owner switches it on, in the Mac Ctrl app or in the dashboard.
door = lan.Door(int(os.environ.get("MC_LAN_PORT", int(os.environ.get("MC_PORT", "8787")) + 1)), str(HOME))


def lan_info():
    on = bool(CONF.get("lan"))
    home, nets = door.where() if on else (False, [])
    name, works = lan.local_name(), on and door.is_open and home and bool(nets)
    return {"on": on, "works": works, "home": home, "problem": door.problem if on else "",
            "link": "https://{}:{}".format(name or nets[0][0], door.port) if works else None,
            "link2": "https://{}:{}".format(nets[0][0], door.port) if works else None,
            "fingerprint": lan.fingerprint(str(HOME / "lan-cert.pem")) if on and door.is_open else ""}


def open_door():
    """Starts the inner server, which only the door's visitors can use, and then the door."""
    if not door.inside:
        def marked(environ, start):
            ip = door.visitors.get(int(environ.get("REMOTE_PORT") or 0))
            if not ip:
                start("403 Forbidden", [("Content-Length", "0")])
                return [b""]
            for k in [k for k in environ if k.startswith("HTTP_X_FORWARDED") or k.startswith("HTTP_TAILSCALE")]:
                del environ[k]  # only Tailscale may say these
            environ["mc.lan"], environ["wsgi.url_scheme"] = ip, "https"
            return app(environ, start)
        inner = make_server("127.0.0.1", 0, marked, threaded=True)
        threading.Thread(target=inner.serve_forever, daemon=True).start()
        door.inside = inner.server_port
    door.home = CONF["lan"]["routers"]
    door.forget()
    door.open()


@app.get("/api/lan")
def api_lan():
    if not on_this_mac() and not session.get("ok"):
        return jsonify(error="Not signed in"), 401
    return jsonify(dict(lan_info(), here=bool(lan_visitor())))


@app.post("/api/lan")
def api_lan_switch():
    """For the Mac Ctrl app on this Mac, which knows the token, and for signed-in pages. From the local network it can only be switched off."""
    body = request.get_json(silent=True) or {}
    app_asks = on_this_mac() and hmac.compare_digest(str(body.get("token", "")).encode(), CONF["token"].encode())
    page_asks = session.get("ok") and request.headers.get("X-Requested-With") == "mac-control"
    if not app_asks and not page_asks:
        return jsonify(error="Sign in first"), 403
    if body.get("on") and lan_visitor():
        return jsonify(error="Turn it on from the Mac or through Tailscale."), 403
    if body.get("on"):
        here = lan.routers()
        if not lan.networks():
            return jsonify(error="This Mac isn't connected to Wi-Fi or a cable."), 409
        if not here:  # without it, any other network would look the same as this one
            return jsonify(error="Couldn't recognise this network's router. Wait a minute and try again."), 409
        CONF["lan"] = {"routers": here}
        open_door()
        if door.problem:
            CONF.pop("lan")
            return jsonify(error=door.problem), 500
    else:
        CONF.pop("lan", None)
        if lan_visitor():
            threading.Timer(0.5, lambda: CONF.get("lan") or door.close()).start()  # this answer still has to get out
        else:
            door.close()
        for ip in [ip for ip, v in list(_visits.items()) if v[2]]:
            _visits.pop(ip, None)
    save_conf(CONF)
    return jsonify(lan_info())


@app.get("/api/phone-link")
def api_phone_link():
    """The address that works on a phone. The page shows it when it was opened on the Mac, where the address is another one."""
    t = cached("ts", tailscale_info, 20)
    home = lan_info()["link"] if on_this_mac() else None
    if t["state"] != "Running" or not t["dns"]:
        return jsonify(ready=bool(home), link=home, lan=bool(home))
    port = next((p for p, to in shares().items() if mine(to)), None)
    if home and not port:
        return jsonify(ready=True, link=home, lan=True)
    return jsonify(ready=True, link=port and "https://" + t["dns"] + ("" if port == 443 else ":{}".format(port)))


@app.get("/api/tailscale")
def api_tailscale():
    """Every link between a phone and this dashboard, checked now, with what to do about the first one that fails."""
    t = tailscale_info()
    _cache["ts"] = (time.time(), t)
    proof, steps = seen_over_tailscale(), []

    def step(name, ok, note="", fix=None):
        steps.append({"name": name, "ok": ok, "note": note, "fix": fix})
        return ok
    if t["state"] == "Running":
        step("Tailscale on the Mac", True)
    elif proof:
        step("Tailscale on the Mac", None, "It works, because you opened this page over Tailscale. But Tailscale's program on the Mac didn't say so. "
             "If sharing apps fails, quit Tailscale on the Mac and open it again.")
    else:
        step("Tailscale on the Mac", False, t["title"] + ". " + t["todo"], t["fix"])
    if len(t["programs"]) > 1 and t["state"] == "Running":
        step("Two Tailscales", None, "There is more than one Tailscale on this Mac. That can cause trouble, so keep only the one you use.")
    if t["state"] == "Running":
        shared = shares()
        link = next((p for p, to in shared.items() if mine(to)), None)
        if link:
            step("Sharing the dashboard", True)
            if not proof:
                bad = answers_at(t["ips"][0], t["dns"], link) if t["ips"] and t["dns"] else "The Mac has no Tailscale address."
                step("The dashboard's address", not bad, "" if not bad else "{}. Turn off other VPNs on the Mac, then check again. If it stays, quit Tailscale and open it again.".format(bad.rstrip(".")))
        elif 443 in shared:
            step("Sharing the dashboard", False, "Another app ({}) already uses this Mac's main Tailscale address. Share the dashboard on port 8443 instead.".format(shared[443]), "share8443")
        else:
            step("Sharing the dashboard", False, "Your phone can't open the dashboard until it is shared. Only your own Tailscale devices can open it.", "share")
        if not t["https"] and not proof:
            step("HTTPS", False, "Turn it on once for your account: on Tailscale's DNS page, choose Enable HTTPS near the bottom.", "https")
        if not t["peers"]:
            step("Your phone", None if not proof else True, "" if proof else "No other device is online. Turn on Tailscale on your phone, with the same account as on this Mac.")
    # for "Copy details": without the account, the Mac's name or its addresses
    secret = [x for x in [t["tailnet"], t["dns"], _ts["name"], t["dns"].partition(".")[0], *t["ips"], os.path.expanduser("~")] if x]
    lines = ["Mac Ctrl, Tailscale check", "macOS " + run(["sw_vers", "-productVersion"])[1].strip(), "Page opened over Tailscale: " + ("yes" if proof else "no")]
    lines += ["{program}: {state} {version} {said}".format(**p).strip() for p in t["programs"]] or ["No Tailscale found"]
    lines += ["{}: {} {}".format(x["name"], {True: "ok", False: "PROBLEM", None: "note"}[x["ok"]], x["note"]).strip() for x in steps]
    text = "\n".join(lines)
    for x in sorted(secret, key=len, reverse=True):
        text = re.sub(r"(?<![\w-]){}(?![\w-])".format(re.escape(x)), "[hidden]", text, flags=re.I)
    return jsonify(dict(t, steps=steps, details=text))


@app.post("/api/tailscale/<what>")
def api_tailscale_fix(what):
    if what == "open":
        for bundle in ("io.tailscale.ipn.macsys", "io.tailscale.ipn.macos"):
            if run(["open", "-b", bundle])[0] == 0:
                return jsonify(ok=True, output="Tailscale is opening on the Mac. Finish there, then check again.")
        return jsonify(error="The Tailscale app isn't on this Mac. Start it the way you installed it, or get the app from tailscale.com/download."), 404
    if what == "connect":
        rc, out, err = tailscale("up", timeout=20)
        done = "Connected."
    elif what in ("share", "share8443"):
        port, shared = 8443 if what == "share8443" else 443, shares()
        if port in shared and not mine(shared[port]):  # never replace another app's address
            return jsonify(error="Another app already uses that address. Stop sharing it first."), 409
        rc, out, err = tailscale("serve", "--bg", "--yes", "--https={}".format(port), str(MY_PORT), timeout=25)
        done = "The dashboard is shared."
    else:
        return jsonify(error="Unknown action"), 404
    _cache.pop("ts", None)
    page = TS_PAGE.search(out + err)
    if rc == 0:
        return jsonify(ok=True, output=done)
    if page:
        return jsonify(ok=False, page=page.group(0), output="Tailscale needs your OK on its website. Then check again.")
    return jsonify(error="That didn't work: " + ((err or out).strip()[:300] or "Tailscale gave no reason.")), 500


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
    return {p: to for p, to in shares().items() if p != 443 and not mine(to)}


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
    for port, pid in found:
        if pid == os.getpid():
            continue  # the dashboard itself, on the home network
        # Tailscale itself also listens on every port it shares, so leave it out
        path = paths.get(str(pid), "")
        if not path.startswith(system) and "tailscale" not in path.lower():
            ports.setdefault(port, (pid, path))
    return ports


def web_get(port, host, scheme="http", path="/"):
    """(status, first part of the page), or None if nothing there speaks http."""
    try:
        if scheme == "https":
            ctx = ssl.create_default_context()
            ctx.check_hostname, ctx.verify_mode = False, ssl.CERT_NONE  # local servers sign their own certificates
            c = http.client.HTTPSConnection("localhost", port, timeout=2, context=ctx)
        else:
            c = http.client.HTTPConnection("localhost", port, timeout=2)
        c.request("GET", path, headers={"Host": host, "Accept": "text/html"})
        r = c.getresponse()
        page = r.read(20000).decode("utf-8", "replace")
        c.close()
        return r.status, page
    except (OSError, http.client.HTTPException):
        return None


# A Mac app's own program, such as Warp. Not .../Xcode.app/Contents/Developer, where Apple's python3 lives.
MAC_APP_PROGRAM = re.compile(r"^(/Users/[^/]+)?/Applications/([^/]+/)?[^/]+\.app/Contents/(MacOS|Frameworks|Helpers|Resources)/")


def is_dashboard(port, got, title):
    """Another copy of this dashboard, such as one started by hand: it sends everyone to its sign-in page."""
    if title == "Mac Ctrl":
        return True
    health = web_get(port, "localhost:{}".format(port), path="/api/health") if got[0] == 302 else None
    return bool(health) and health[0] == 200 and re.sub(r"\s", "", health[1]) == '{"ok":true}'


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
    title = html.unescape(m.group(1)).strip() if m else ""
    rc, out = run(["lsof", "-a", "-p", str(pid), "-d", "cwd", "-Fn"], timeout=5)
    folder = next((l[1:] for l in out.splitlines() if l.startswith("n")), "")
    return {"port": port, "scheme": scheme, "program": os.path.basename(path), "folder": folder,
            "title": title, "dashboard": is_dashboard(port, got, title), "blocked": blocked,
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
    servers = [s for s in servers if s["shared"] or not (s["no_page"] or s["dashboard"])]  # a shared one stays, so it can be stopped
    if name:
        run(["tmux", "set-environment", "-g", VITE_HOST, name], timeout=5)  # for terminals opened from now on
    running = {s["port"] for s in servers}
    return jsonify(servers=servers, stale=sorted(p for p in shared if p not in running),
                   tailscale=bool(name) and cached("ts", tailscale_info, 20)["running"],
                   fix="export {}={}".format(VITE_HOST, name) if name else "")


@app.post("/api/servers/<int:port>/share")
def api_server_share(port):
    """Share one running local server with this user's own Tailscale devices (never the public internet)."""
    s = next((s for s in find_servers() if s["port"] == port), None)
    if not s:
        return jsonify(error="Nothing is running on port {} now.".format(port)), 404
    if not (tailnet_name() and cached("ts", tailscale_info, 20)["running"]):
        return jsonify(error=cached("ts", tailscale_info, 20)["title"] or "Tailscale isn't connected on the Mac."), 400
    target = "{}://localhost:{}".format("https+insecure" if s["scheme"] == "https" else "http", port)
    rc, out, err = tailscale("serve", "--bg", "--yes", "--https={}".format(port), target, timeout=20)
    if rc != 0:
        return jsonify(error="Tailscale couldn't share it: " + (err or out).strip()[:300]), 500
    return jsonify(ok=True, url="https://{}:{}/".format(tailnet_name(), port))


@app.post("/api/servers/<int:port>/unshare")
def api_server_unshare(port):
    if port not in shared_ports():  # this also protects the dashboard's own address
        return jsonify(error="Port {} isn't shared.".format(port)), 404
    rc, out, err = tailscale("serve", "--https={}".format(port), "off", timeout=20)
    return jsonify(ok=True) if rc == 0 else (jsonify(error=(err or out).strip()[:300]), 500)


def memory_info():
    total = int(run(["sysctl", "-n", "hw.memsize"])[1].strip() or 0)
    rc, out = run(["vm_stat"])
    page = int(re.search(r"page size of (\d+)", out).group(1)) if "page size" in out else 16384
    def pages(name):
        m = re.search(r"{}:\s+(\d+)".format(re.escape(name)), out)
        return int(m.group(1)) if m else 0
    used = (pages("Pages active") + pages("Pages wired down") + pages("Pages occupied by compressor")) * page
    return {"total": total, "used": used}


# ---------------------------------------------------------------- tools: recorded workflows, and what the bot remembers
# The bot owns both lists. This only reads them, and leaves the bot a note to run or delete something (see watch_app in bot.py).
BOT_HOME = Path("~/.tg-agent").expanduser()
BOT_NOTE = BOT_HOME / "record-request.json"


def bot_list(name):
    try:
        data = json.loads((BOT_HOME / name).read_text())
        return [x for x in data if isinstance(x, dict) and x.get("id")] if isinstance(data, list) else []
    except (OSError, ValueError):
        return []


def step_words(steps):
    """The steps in plain words, said by the bot's own code so they are the same as in Telegram."""
    try:
        import importlib.util
        spec = importlib.util.spec_from_file_location("bot_workflows", BOT_HOME / "workflows.py")
        said = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(said)
        return [{"text": said.words(s), "where": said.where(s), "pic": bool(s.get("pic")), "after": bool(s.get("after"))} for s in steps]
    except Exception:
        return []


@app.get("/api/tools")
def api_tools():
    flows = sorted(bot_list("workflows.json"), key=lambda w: -max(w.get("ran") or 0, w.get("made") or 0))
    return jsonify(installed=(BOT_HOME / "bot.py").exists(), on=bot_is_on(), tips=[{k: t.get(k, "") for k in ("id", "app", "text")} for t in reversed(bot_list("tips.json"))],
                   workflows=[{"id": w["id"], "name": w.get("name", ""), "count": len(w.get("steps") or []), "ran": w.get("ran"), "made": w.get("made"),
                               "steps": step_words(w.get("steps") or [])} for w in flows])


@app.get("/api/tools/<key>/<int:n>/<which>")
def api_tools_picture(key, n, which):
    """How the screen looked at one step of a recording."""
    w = next((w for w in bot_list("workflows.json") if w["id"] == key), None)
    steps = (w or {}).get("steps") or []
    name = str(steps[n].get(which) or "") if n < len(steps) and which in ("pic", "after") else ""
    folder = BOT_HOME / "recordings" / key
    if not re.fullmatch(r"[0-9a-f]{8}", key) or not re.fullmatch(r"\d{3}\.jpg", name) or not (folder / name).is_file():
        return jsonify(error="No picture"), 404
    r = send_from_directory(folder, name)
    r.headers["Cache-Control"] = "private, no-store"
    return r


def bot_is_on():
    rc, out = run(["launchctl", "list", "com.local.tg-agent"], timeout=5)
    return rc == 0 and '"PID"' in out


@app.post("/api/tools/<what>")
def api_tools_do(what):
    key = str((request.get_json(silent=True) or {}).get("id", ""))
    name = {"run": "workflows.json", "delete": "workflows.json", "forget": "tips.json"}.get(what)
    if not name:
        return jsonify(error="Unknown"), 404
    if key not in [x["id"] for x in bot_list(name)]:
        return jsonify(error="That was already deleted."), 404
    if not bot_is_on():
        return jsonify(error="The Telegram bot is off. Turn it on under Services."), 400
    new = BOT_NOTE.with_name("record-request.%s" % secrets.token_hex(4))
    new.write_text(json.dumps({"do": what, "id": key}))
    os.replace(new, BOT_NOTE)
    for _ in range(30):
        time.sleep(0.1)
        if not BOT_NOTE.exists() and (what == "run" or key not in [x["id"] for x in bot_list(name)]):
            return jsonify(ok=True)
    BOT_NOTE.unlink(missing_ok=True)  # or it would happen later, by surprise
    return jsonify(error="The Telegram bot didn't answer. Restart it under Services."), 500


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
        tailscale=cached("ts", tailscale_info, 20), lan=lan_info()["works"],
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
        perms = json.loads(out.strip().split("\n")[-1])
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
        return jsonify(exists=False, error=tool_help("tmux", "The terminal"))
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
        answer = json.loads(out.strip().split("\n")[-1])
        if rc == 0 and answer["allowed"] is False:
            return ("Mac Ctrl may not click or type in {}. To allow it, on the Mac: System Settings → Privacy & Security → "
                    "System & App Protection Override → the info button next to Mac Ctrl.").format(answer["app"])
    except (ValueError, IndexError, KeyError, TypeError):
        pass
    return None


def cliclick(args, point=()):
    exe = shutil.which("cliclick")
    if not exe:
        return False, tool_help("cliclick", "Clicking and typing")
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


class Pointer:
    """The trackpad's pointer. It calls macOS directly, because starting a program for every little move is far too slow."""
    DOWN, UP, MOVED, DRAGGED = {"left": 1, "right": 3}, {"left": 2, "right": 4}, 5, 6
    LET_GO = 6  # seconds: a button held by a phone that lost its connection is let go
    SWIPES = {"left": 123, "right": 124, "down": 125, "up": 126}  # Ctrl with these arrow keys: spaces and Mission Control

    class Point(ctypes.Structure):
        _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]

    class Rect(ctypes.Structure):
        _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double), ("w", ctypes.c_double), ("h", ctypes.c_double)]

    def __init__(self):
        self.lock, self.held, self.timer = threading.Lock(), False, None
        self.at, self.moved = (0, 0), 0  # where it was last put, and when
        q = self.q = ctypes.CDLL("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices")
        ref, num = ctypes.c_void_p, ctypes.c_int32
        for name, result, args in [
                ("CGEventCreate", ref, [ref]), ("CGEventGetLocation", self.Point, [ref]), ("CFRelease", None, [ref]),
                ("CGMainDisplayID", ctypes.c_uint32, []), ("CGDisplayBounds", self.Rect, [ctypes.c_uint32]),
                ("CGEventCreateMouseEvent", ref, [ref, ctypes.c_uint32, self.Point, ctypes.c_uint32]),
                ("CGEventCreateScrollWheelEvent2", ref, [ref, ctypes.c_uint32, ctypes.c_uint32, num, num, num]),
                ("CGEventCreateKeyboardEvent", ref, [ref, ctypes.c_uint16, ctypes.c_bool]),
                ("CGEventSetIntegerValueField", None, [ref, ctypes.c_uint32, ctypes.c_int64]),
                ("CGEventSetFlags", None, [ref, ctypes.c_uint64]), ("CGEventPost", None, [ctypes.c_uint32, ref]),
                ("AXIsProcessTrusted", ctypes.c_bool, [])]:
            f = getattr(q, name)
            f.restype, f.argtypes = result, args

    def allowed(self):
        return self.q.AXIsProcessTrusted()

    def where(self):
        e = self.q.CGEventCreate(None)
        p = self.q.CGEventGetLocation(e)
        self.q.CFRelease(e)
        return p.x, p.y

    def screen(self):
        r = self.q.CGDisplayBounds(self.q.CGMainDisplayID())
        return r.x, r.y, r.w, r.h

    def post(self, event):
        self.q.CGEventPost(0, event)
        self.q.CFRelease(event)

    def mouse(self, kind, x, y, button="left", count=0, dx=0, dy=0):
        e = self.q.CGEventCreateMouseEvent(None, kind, self.Point(x, y), 1 if button == "right" else 0)
        for field, value in ((1, count), (4, round(dx)), (5, round(dy))):  # click count, and how far it moved
            self.q.CGEventSetIntegerValueField(e, field, value)
        self.post(e)

    def wheel(self, dx, dy):
        self.post(self.q.CGEventCreateScrollWheelEvent2(None, 0, 2, round(dy), round(dx), 0))  # in pixels

    def swipe(self, way):
        for down in (True, False):
            e = self.q.CGEventCreateKeyboardEvent(None, self.SWIPES[way], down)
            self.q.CGEventSetFlags(e, 0x40000 | 0x800000)  # Ctrl, and Fn as real arrow keys have it
            self.post(e)

    def let_go(self):
        with self.lock:
            self.release()

    def release(self):
        if self.held:
            self.held = False
            self.mouse(self.UP["left"], *self.now(), count=1)

    def now(self):
        """macOS needs a moment to carry out a move, so right after one the place it was sent to counts."""
        return self.at if time.time() - self.moved < 0.3 else self.where()

    def do(self, events):
        """Carry out what the fingers did, in order. Returns where the pointer is, as fractions of the screen, and the screen's size."""
        with self.lock:
            x, y = self.now()
            sx, sy, w, h = self.screen()
            for e in events:
                kind = e["t"]
                if kind == "move":
                    nx, ny = min(max(x + e["dx"], sx), sx + w - 1), min(max(y + e["dy"], sy), sy + h - 1)
                    self.mouse(self.DRAGGED if self.held else self.MOVED, nx, ny, count=int(self.held), dx=nx - x, dy=ny - y)
                    x, y = nx, ny
                    self.at, self.moved = (x, y), time.time()
                elif kind == "scroll":
                    self.wheel(e["dx"], e["dy"])
                elif kind == "swipe":
                    self.swipe(e["way"])
                elif kind == "up":
                    self.release()
                elif kind in ("down", "click"):
                    if kind == "click":
                        self.release()
                        self.mouse(self.DOWN[e["button"]], x, y, e["button"], e["count"])
                        self.mouse(self.UP[e["button"]], x, y, e["button"], e["count"])
                    elif not self.held:
                        self.held = True
                        self.mouse(self.DOWN["left"], x, y, count=e["count"])
            if self.timer:
                self.timer.cancel()
                self.timer = None
            if self.held:
                self.timer = threading.Timer(self.LET_GO, self.let_go)
                self.timer.daemon = True
                self.timer.start()
        return {"fx": (x - sx) / w, "fy": (y - sy) / h, "w": w, "h": h}

    def blocked(self, events):
        """If macOS ignored a click because that app wasn't chosen, the reason. Asked afterwards, so clicks don't wait for it."""
        return control_blocked(*map(int, self.now())) if any(e["t"] in ("click", "down") for e in events) else None


def pointer_events(raw):
    """Only well-formed events get through. Raises ValueError for anything else."""
    if not isinstance(raw, list) or len(raw) > 200:
        raise ValueError
    out = []
    for e in raw:
        kind = e.get("t") if isinstance(e, dict) else None
        if kind in ("move", "scroll"):
            dx, dy = (float(e.get(k) or 0) for k in ("dx", "dy"))
            if not (math.isfinite(dx) and math.isfinite(dy)):
                raise ValueError
            out.append({"t": kind, "dx": min(max(dx, -5000), 5000), "dy": min(max(dy, -5000), 5000)})
        elif kind in ("click", "down"):
            button = e.get("button", "left")
            if button not in ("left", "right") or e.get("count", 1) not in (1, 2, 3):
                raise ValueError
            out.append({"t": kind, "button": button, "count": int(e.get("count", 1))})
        elif kind == "swipe" and e.get("way") in Pointer.SWIPES:
            out.append({"t": kind, "way": e["way"]})
        elif kind == "up":
            out.append({"t": kind})
        else:
            raise ValueError
    return out


pointer = Pointer()


@app.post("/api/input/pointer")
def api_input_pointer():
    """The trackpad. An empty list only asks where the pointer is, and keeps a held button held."""
    try:
        events = pointer_events((request.get_json(silent=True) or {}).get("events"))
    except (ValueError, TypeError):
        return jsonify(error="That isn't something the trackpad can do"), 400
    if events and not pointer.allowed():
        return jsonify(error=AX_HELP), 400
    place, problem = pointer.do(events), pointer.blocked(events)
    return (jsonify(error=problem), 400) if problem else jsonify(ok=True, **place)


class WebSocket:
    """Just enough of the WebSocket protocol for /api/live, so the dashboard needs no extra package."""
    def __init__(self, sock, key):
        self.sock, self.lock = sock, threading.Lock()
        sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)  # small moves must not wait for more
        sock.settimeout(15)  # the page says something every few seconds
        answer = base64.b64encode(hashlib.sha1((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        sock.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
                      "Sec-WebSocket-Accept: " + answer + "\r\n\r\n").encode())

    def read(self, n):
        data = b""
        while len(data) < n:
            part = self.sock.recv(n - len(data))
            if not part:
                raise ConnectionError
            data += part
        return data

    def receive(self):
        """The next text message. Raises ConnectionError or OSError when it's over."""
        text = b""
        while True:
            a, b = self.read(2)
            kind, size = a & 15, b & 127
            if size == 126:
                size = struct.unpack(">H", self.read(2))[0]
            if not b & 128 or size > 65000 or len(text) > 65000:  # pages always mask, and have nothing long to say
                raise ConnectionError
            mask, data = self.read(4), self.read(size)
            data = bytes(c ^ mask[i & 3] for i, c in enumerate(data))
            if kind == 8:
                raise ConnectionError
            if kind == 9:
                self.send(data, 10)
            elif kind in (0, 1):
                text += data
                if a & 128:
                    return text.decode("utf-8", "replace")

    def send(self, data, kind=2):
        n = len(data)
        head = bytes([128 | kind]) + (bytes([n]) if n < 126 else b"\x7e" + struct.pack(">H", n) if n < 65536 else b"\x7f" + struct.pack(">Q", n))
        with self.lock:
            self.sock.sendall(head + data)

    def say(self, **what):
        self.send(json.dumps(what).encode(), 1)


class LivePicture:
    """Runs `Mac Ctrl --stream` (Stream.swift) and passes its pictures on to one page."""
    def __init__(self, ws, width):
        self.ws, self.over = ws, False
        self.proc = subprocess.Popen([os.path.join(MAC_APP, "Contents/MacOS/Mac Ctrl"), "--stream", str(width)],
                                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        threading.Thread(target=self.pump, daemon=True).start()

    def pump(self):
        out = self.proc.stdout
        try:
            while True:
                head = out.read(4)
                if len(head) < 4:
                    break
                data = out.read(struct.unpack(">I", head)[0])
                if self.over:
                    return
                self.ws.send(data)
            if not self.over:
                why = self.proc.stderr.read(300).decode("utf-8", "replace").strip()
                print("live picture ended:", why, flush=True)
                self.ws.say(picture=False, stopped=why == "stopped here")  # single pictures explain a missing permission
        except OSError:
            pass

    def tell(self, line):
        try:
            self.proc.stdin.write(line.encode() + b"\n")
            self.proc.stdin.flush()
        except OSError:
            pass

    def stop(self):
        self.over = True
        self.proc.kill()
        self.proc.wait()


def _websocket_asked():
    """(key, socket, None), or why this page can't have an open line as the third."""
    origin = request.headers.get("Origin", "").split("://")[-1]
    key, sock = request.headers.get("Sec-WebSocket-Key"), request.environ.get("werkzeug.socket")
    if origin not in (request.host, request.headers.get("X-Forwarded-Host")):  # another website, or a shared app on another port
        return None, None, (jsonify(error="Bad request origin"), 403)
    if not key or not sock or request.headers.get("Upgrade", "").lower() != "websocket":
        return None, None, (jsonify(error="Only for the Screen page"), 400)
    return key, sock, None


TALK_SOCKET = Path("~/.tg-agent/talk.sock").expanduser()  # opened by bot.py, which does what is said
TALK_MAX = 16000 * 2 * 40  # bytes: 40 seconds


@app.route("/api/talk", websocket=True)
def api_talk():
    """One open line for Talk: what the page records goes to the agent, and what the agent does comes back."""
    key, sock, refused = _websocket_asked()
    if refused:
        return refused
    agent, sound = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM), b""
    try:
        ws = WebSocket(sock, key)
        try:
            agent.connect(str(TALK_SOCKET))
        except OSError:
            ws.say(fatal="The Telegram agent isn't running. Start it under More, Agents. It does what you say.")
            raise

        def back():
            try:
                with agent.makefile("rb") as lines:
                    for line in lines:
                        ws.send(line.strip(), 1)
                ws.say(fatal="The agent stopped. Turn Talk on again in a moment.")
            except (OSError, ValueError):
                pass
        threading.Thread(target=back, daemon=True).start()
        ws.say(ready=True)
        while True:
            msg = json.loads(ws.receive())
            if "pcm" in msg and len(sound) < TALK_MAX:
                sound += base64.b64decode(msg["pcm"])
            if msg.get("drop"):
                sound = b""
            if msg.get("end") and sound:
                fd, path = tempfile.mkstemp(suffix=".wav", prefix="mac-control-talk-")
                with os.fdopen(fd, "wb") as f, wave.open(f, "wb") as w:
                    w.setnchannels(1)
                    w.setsampwidth(2)
                    w.setframerate(16000)
                    w.writeframes(sound[:len(sound) & ~1])
                sound = b""
                agent.sendall(json.dumps({"wav": path}).encode() + b"\n")  # the agent deletes it
            if "tap" in msg:
                agent.sendall(json.dumps({"tap": str(msg["tap"])[:60]}).encode() + b"\n")
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        pass  # the page was closed, or sent nonsense
    finally:
        for s in (agent, sock):
            try:
                s.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass
        agent.close()
    return Response(status=204)


@app.route("/api/live", websocket=True)
def api_live():
    """One open line for the Screen page: pictures go out, trackpad moves come in. Signing in was checked in guard()."""
    key, sock, refused = _websocket_asked()
    if refused:
        return refused
    picture, held = None, False
    try:
        ws = WebSocket(sock, key)
        while True:
            msg = json.loads(ws.receive())
            if "a" in msg and picture:
                picture.tell("a {}".format(int(msg["a"])))
            if "calm" in msg and picture:
                picture.tell("c {}".format(int(bool(msg["calm"]))))
            if "t" in msg:
                ws.say(t=msg["t"])  # how long does an answer take?
            if "width" in msg:
                if picture:
                    picture.stop()
                picture = LivePicture(ws, min(max(int(msg["width"]), 320), 2560)) if msg["width"] else None
            if "events" in msg:
                events = pointer_events(msg["events"])
                if events and not pointer.allowed():
                    ws.say(error=AX_HELP)
                    continue
                held = held or any(e["t"] == "down" for e in events)
                place = pointer.do(events)
                ws.say(n=msg.get("n"), **place)
                if picture and events:
                    picture.tell("p {:.4f} {:.4f}".format(place["fx"], place["fy"]))
                if any(e["t"] in ("click", "down") for e in events):
                    threading.Thread(target=lambda: _say_if_blocked(ws, events), daemon=True).start()
    except (OSError, ValueError, TypeError, KeyError, AttributeError):
        pass  # the page was closed, or sent nonsense
    finally:
        if held:
            pointer.let_go()
        if picture:
            picture.stop()
        try:
            sock.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
    return Response(status=204)


def _say_if_blocked(ws, events):
    problem = pointer.blocked(events)
    if problem:
        try:
            ws.say(error=problem)
        except OSError:
            pass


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
    if CONF.get("lan"):
        open_door()
    print("mac-control on http://{}:{}  (token in {})".format(host, port, CONF_FILE), flush=True)
    app.run(host=host, port=port, threaded=True, debug=False)
