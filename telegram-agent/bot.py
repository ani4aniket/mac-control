"""
tg-agent: control your Mac mini from Telegram on your iPhone.
Only TELEGRAM_OWNER_ID is obeyed; everyone else is ignored.
Plain messages go to direct chat (chat.py); /commands are handled here.
"""
import asyncio
import base64
import hmac
import html
import io
import json
import os
import re
import secrets
import shutil
import signal
import tempfile
import time
from datetime import datetime
from pathlib import Path
from types import SimpleNamespace

from dotenv import load_dotenv
from PIL import Image, ImageDraw, ImageFont
from telegram import BotCommand, CopyTextButton, InlineKeyboardButton, InlineKeyboardMarkup, InputMediaPhoto, Update
from telegram.error import BadRequest, RetryAfter, TelegramError
from telegram.ext import Application, CallbackQueryHandler, CommandHandler, ContextTypes, MessageHandler, filters

HOME = Path("~/.tg-agent").expanduser()
load_dotenv(HOME / ".env")
load_dotenv()

import chat as direct  # noqa: E402  (reads its settings from .env, loaded above)

TOKEN = os.environ.pop("TELEGRAM_BOT_TOKEN")  # removed so commands the bot runs never inherit it
OWNER = int(os.environ["TELEGRAM_OWNER_ID"])
DEFAULT_DIR = os.path.expanduser(os.environ.get("DEFAULT_PROJECT_DIR", "~"))
SHELL_TIMEOUT = int(os.environ.get("SHELL_TIMEOUT_SEC", "300"))
SHOT_MAX_PX = int(os.environ.get("SCREENSHOT_MAX_PX", "1280"))
SHOT_QUALITY = int(os.environ.get("SCREENSHOT_JPEG_QUALITY", "55"))
AUTO_SHOT = os.environ.get("AUTO_SHOT_AFTER_ACTION", "true").lower() == "true"
MAC_APP = os.environ.get("MC_APP") or "/Applications/Mac Ctrl.app"  # the app this runs through
TMUX = os.environ.get("TMUX_BIN", "tmux")
TMUX_SESSION = os.environ.get("TMUX_SESSION", "main")
TERM_WAIT = float(os.environ.get("TERM_WAIT_SEC", "3"))
CLICLICK = os.environ.get("CLICLICK_BIN", "cliclick")
INBOX = Path(os.path.expanduser(os.environ.get("INBOX_DIR", "~/Downloads/telegram-inbox")))

STATE_FILE = HOME / "state.json"
TG_LIMIT = 3900
CHAT_IDLE_RESET = 3600   # forget the conversation after an hour of silence
JOBS = {}              # chat_id -> asyncio Task of the direct-chat job
SAID = {}              # chat_id -> the owner's latest messages
STOPS = {}             # button id -> the job its Stop button ends
PROGRESS = {}          # chat_id -> Progress of the running job
PENDING = {}           # button id -> Future waiting for Run / Cancel
LAST_SHOT = {"w": None}  # width of the last screenshot sent (for /click scaling)


# ------------------------------------------------------------------ state
def load_state():
    try:
        return json.loads(STATE_FILE.read_text())
    except Exception:
        return {}


def get_state(chat_id):
    state = load_state()
    return state, state.setdefault(str(chat_id), {"cwd": DEFAULT_DIR})


def save_state(state):
    STATE_FILE.parent.mkdir(parents=True, exist_ok=True)
    STATE_FILE.write_text(json.dumps(state, indent=2))


def cwd_of(chat_id):
    cwd = get_state(chat_id)[1]["cwd"]
    return cwd if os.path.isdir(cwd) else os.path.expanduser("~")


# ------------------------------------------------------------------ helpers
async def run(cmd, cwd=None, timeout=SHELL_TIMEOUT, shell=False):
    """Run a command; return (returncode, combined output)."""
    if shell:
        proc = await asyncio.create_subprocess_shell(
            cmd, cwd=cwd, stdin=asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT, start_new_session=True)
    else:
        proc = await asyncio.create_subprocess_exec(
            *cmd, cwd=cwd, stdin=asyncio.subprocess.DEVNULL,
            stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.STDOUT)
    try:
        out, _ = await asyncio.wait_for(proc.communicate(), timeout)
    except asyncio.TimeoutError:
        kill_tree(proc, shell)
        return 124, "Timed out after {}s".format(timeout)
    except asyncio.CancelledError:  # /stop
        kill_tree(proc, shell)
        raise
    return proc.returncode, out.decode("utf-8", "replace")


def kill_tree(proc, group):
    try:
        os.killpg(proc.pid, signal.SIGKILL) if group else proc.kill()
    except ProcessLookupError:
        pass


async def send_long(chat, text, name="output"):
    text = text.strip() or "(no output)"
    if len(text) <= TG_LIMIT:
        await chat.send_message(text)
        return
    await chat.send_message(text[:1500] + "\n…(full output attached)")
    await chat.send_document(document=io.BytesIO(text.encode()), filename=name + ".txt")


async def send_pre(chat, text):
    text = text.rstrip() or "(empty)"
    if len(text) > TG_LIMIT:
        text = "…" + text[-TG_LIMIT:]
    await chat.send_message("<pre>{}</pre>".format(html.escape(text)), parse_mode="HTML")


def arg_text(update):
    """Everything after the /command (keeps spaces and quotes intact)."""
    text = update.effective_message.text or ""
    parts = text.split(None, 1)
    return parts[1] if len(parts) > 1 else ""


def compress(path, grid=False):
    """Resize + JPEG-compress an image for slow networks. Returns (bytes, width, height)."""
    img = Image.open(path).convert("RGB")
    img.thumbnail((SHOT_MAX_PX, SHOT_MAX_PX))
    if grid:
        draw = ImageDraw.Draw(img)
        font = ImageFont.load_default()
        step = 100
        for x in range(0, img.width, step):
            draw.line([(x, 0), (x, img.height)], fill=(255, 0, 80), width=1)
            draw.text((x + 2, 2), str(x), fill=(255, 0, 80), font=font)
        for y in range(0, img.height, step):
            draw.line([(0, y), (img.width, y)], fill=(255, 0, 80), width=1)
            draw.text((2, y + 2), str(y), fill=(255, 0, 80), font=font)
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=SHOT_QUALITY, optimize=True)
    return buf.getvalue(), img.width, img.height


async def screen_points_width():
    rc, out = await run(["osascript", "-l", "JavaScript", "-e",
                         'ObjC.import("AppKit"); $.NSScreen.mainScreen.frame.size.width'], timeout=10)
    try:
        return float(out.strip())
    except ValueError:
        return None


# ------------------------------------------------------------------ handlers: general
# "open terminal" in plain words is the same as /term, and needs no Claude
TERMINAL_ASK = re.compile(r"(?:please |can you |pls )?(?:open|show|see|view|start)(?: me)?(?: (?:the|my|a|up))?( new| another| next)? terminals?"
                          r"(?: session| window)?(?: please| pls)?[.!?]*", re.I)


CLOSE_ASK = re.compile(r"(?:please |can you |pls )?close(?: (?:the|this|my))?(?: current)? terminal(?: (?:number )?(\d+))?(?: please| pls)?[.!?]*", re.I)


async def on_text(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    await on_words(update, ctx, update.effective_message.text)


async def on_voice(update, ctx):
    """A spoken request: turned into text on this Mac, then done like a typed one, without a "done" message afterwards."""
    msg, chat = update.effective_message, update.effective_chat
    if msg.voice.duration > 600:
        await chat.send_message("That is longer than 10 minutes, so I can't listen to it. Send a shorter one.")
        return
    await chat.send_action("typing")
    fd, path = tempfile.mkstemp(suffix=".oga")
    os.close(fd)
    try:
        await (await msg.voice.get_file()).download_to_drive(path)
        heard, problem = await listen(path)
    finally:
        os.remove(path)
    if problem:
        await chat.send_message("❌ I couldn't listen to that. {} Please type it.".format(problem))
    elif not heard:
        await chat.send_message("🎤 I didn't hear any words in that.")
    else:
        await msg.reply_text("🎤 “{}”".format(heard[:TG_LIMIT]))  # so you can see how well it listens
        if not msg.forward_origin:  # someone else's words are not a request
            await on_words(update, ctx, short(heard), spoken_note())


WHISPER = os.environ.get("WHISPER_BIN", "whisper-cli")
WHISPER_MODELS = Path("~/Library/Application Support/Mac Ctrl/speech").expanduser()


async def listen(path):
    """What is said in a sound file, worked out on this Mac by Whisper. macOS listens too (Hear.swift), but only to tell whether
    anyone spoke at all, because Whisper makes up words for silence. Its words are used only on a Mac without Whisper.
    Returns (text, None), or ("", what went wrong or None)."""
    model = next(iter(sorted(WHISPER_MODELS.glob("ggml-*.bin"))), None)

    async def macos():
        try:
            return json.loads((await run([MAC_APP + "/Contents/MacOS/Mac Ctrl", "--hear", path], timeout=120))[1].strip().splitlines()[-1])
        except (OSError, ValueError, IndexError):
            return {"error": "Something went wrong on the Mac."}

    async def whisper():
        wav = path + ".wav"
        try:
            rc, out = await run(["afconvert", path, "-f", "WAVE", "-d", "LEI16@16000", "-c", "1", wav], timeout=60)
            if rc:
                return None
            proc = await asyncio.create_subprocess_exec(WHISPER, "-m", str(model), "-f", wav, "-l", "auto", "-nt", "-np",
                                                        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
            try:
                out, _ = await asyncio.wait_for(proc.communicate(), 120)
            finally:
                if proc.returncode is None:
                    proc.kill()
            return None if proc.returncode else " ".join(out.decode("utf-8", "replace").split())
        except (OSError, asyncio.TimeoutError):
            return None
        finally:
            if os.path.exists(wav):
                os.remove(wav)
    if model and shutil.which(WHISPER):
        mac, text = await asyncio.gather(macos(), whisper())
        problem = "Whisper didn't work." if text is None else None
        if mac.get("text") == "" or not any(c.isalnum() for c in text or ""):
            text = ""
    else:
        mac = await macos()
        text, problem = (mac.get("text") or "").strip(), mac.get("error")
    print("{} voice: heard {} characters".format(time.strftime("%F %T"), len(text)), flush=True)  # not the words
    return text, problem


def short(text):
    """Without the full stop speech recognition adds, so "Open terminal." is still that command."""
    return text.rstrip(".?!") if len(text.split()) <= 6 else text


def spoken_note(live=False):
    """Tells Claude the words may be wrong, and which names exist here. No list of known mistakes: it goes by the sound."""
    def names(folder, only="*"):
        try:
            return {p.stem if only != "*" else p.name for p in Path(folder).glob(only) if not p.name.startswith(".") and p.is_dir()}
        except OSError:
            return set()
    apps, projects = names("/Applications", "*.app") | names("/System/Applications", "*.app"), names(DEFAULT_DIR)
    note = ("This was spoken. If something makes no sense or names nothing you know, take the app, website, project or word that "
            "sounds closest and fits the request.")
    note += (" Names are often replaced by other words that sound alike. If it isn't clear who should get a message, or what to delete or "
             "change, ask first.\nThe user wants no confirmation: when the task is simply done, finish with an empty message. Write one only "
             "if they asked to know something, if something didn't work, or if you have a question.")
    if live:
        note += ("\nIt came from a microphone that stays on, so it can also be people talking to each other, or half a sentence. If it "
                 "isn't a request to you, use done with an empty message.")
    return "\n({}\nApps on this Mac: {}\nProject folders: {})".format(note, ", ".join(sorted(apps))[:1500], ", ".join(sorted(projects))[:1500] or "none")


async def on_words(update, ctx, text, note=""):
    if update.effective_chat.id in JOBS and is_stop(text):
        await cmd_stop(update, ctx)
        return
    m = TERMINAL_ASK.fullmatch(text.strip())
    if m:
        which = (m.group(1) or "").strip().lower()
        await show_terminal(update.effective_chat, "new" if which == "another" else which)
        return
    m = CLOSE_ASK.fullmatch(text.strip())
    if m:
        await close_terminal(update.effective_chat, m.group(1) or "")
        return
    if wants_mac_control(text):
        await show_mac(update.effective_chat)
        return
    if text.strip().lower() in ("menu", "show menu", "buttons"):
        await cmd_menu(update, ctx)
        return
    await start_job(update.effective_chat, text + note)


def is_stop(text):
    return text.strip().lower().rstrip(".!") in ("stop", "stop it", "cancel", "stop stop")


async def start_job(chat, text):
    if chat.id in JOBS:
        await chat.send_message("Still working on your last message. Send /stop to cancel it.")
        return
    JOBS[chat.id] = asyncio.current_task()
    try:
        await chat_job(chat, text)
    except asyncio.CancelledError:
        await chat.send_message("🛑 Stopped.")
    except direct.ChatError as e:
        await chat.send_message("❌ {}".format(e))
    finally:
        JOBS.pop(chat.id, None)


def hide_secrets(text):
    """Keep this setup's own tokens out of what Claude sees, even if a command prints them."""
    secrets = [TOKEN, direct.CLAUDE_TOKEN]
    try:
        conf = json.loads(Path("~/.mac-control/config.json").expanduser().read_text())
        secrets += [conf.get("token"), conf.get("secret")]
    except (OSError, ValueError):
        pass
    for s in filter(None, secrets):
        text = text.replace(s, "[hidden]")
    return text


class Progress:
    """One message that shows what the agent is doing: the steps, a small picture of the screen and a Stop button.
    Telegram is updated on the side, so the agent never waits for it, and a failed update never stops the work."""
    SHOWN = 8       # steps; earlier ones are only counted
    PIC_EVERY = 4   # seconds

    def __init__(self, chat):
        self.chat, self.key = chat, os.urandom(6).hex()
        self.steps, self.state = [], "⏳ Working…"
        self.msg = self.sent = self.pic = None
        self.want_pic = self.lower = self.over = self.photo = False  # photo: the message has a picture now
        self.pic_at = 0
        self.news, self.shown, self.ending = asyncio.Event(), asyncio.Event(), asyncio.Event()
        self.task = asyncio.create_task(self.work())
        STOPS[self.key] = asyncio.current_task()

    def step(self, text):
        self.steps.append(["▶️", direct._clean(text, 90)])
        self.news.set()

    def result(self, text, screen=False):
        bad = text.startswith(("Not done", "Failed", "The user declined", "The screenshot failed", "Not a f"))
        self.steps[-1][0] = "✖️" if bad else "✅"
        self.want_pic = self.want_pic or screen and not getattr(self.chat, "live", False)  # the Talk page has its own
        self.news.set()

    def waiting(self, yes):
        self.state = "✋ Waiting for your OK" if yes else "⏳ Working…"
        self.lower = self.lower or not yes  # the question is below it now, so carry on underneath
        self.news.set()

    async def finish(self, state):
        """Returns when the final text is there. A last picture may follow."""
        STOPS.pop(self.key, None)
        self.state, self.over = state, True
        if self.steps and self.steps[-1][0] == "▶️":
            self.steps[-1][0] = "✖️"
        self.news.set()
        self.ending.set()
        try:
            await asyncio.wait_for(self.shown.wait(), 10)
        except asyncio.TimeoutError:
            pass

    def text(self):
        early, n = len(self.steps) - self.SHOWN, len(self.steps)
        head = self.state + (" · {} step{}".format(n, "" if n == 1 else "s") if self.over else "")
        return "\n".join([head, ""] + (["… {} earlier".format(early)] if early > 0 else []) + [" ".join(x) for x in self.steps[-self.SHOWN:]])

    async def work(self):
        look = None  # the picture being taken
        try:
            while True:
                await self.news.wait()
                self.news.clear()
                over = self.over
                if self.steps:
                    await self.show()
                if over:
                    self.shown.set()
                if not look and self.want_pic and (over or time.time() - self.pic_at > self.PIC_EVERY):
                    look = asyncio.create_task(self.look())
                    look.add_done_callback(lambda _: self.news.set())
                if look and (over or look.done()):
                    if await look:
                        await self.show(new_pic=True)
                    look = None
                if over:
                    if self.want_pic and await self.look():  # something changed since that picture
                        await self.show(new_pic=True)
                    return
                try:
                    await asyncio.wait_for(self.ending.wait(), 1)  # Telegram doesn't like faster edits
                except asyncio.TimeoutError:
                    pass
        except Exception as e:
            print("progress:", repr(e), flush=True)
        finally:
            self.shown.set()

    async def look(self):
        """A small picture of the screen, unless it is locked or a password is in front."""
        self.want_pic, self.pic_at = False, time.time()
        info = await screen_info("front")
        if not info or direct.screen_blocked(info):
            return False
        shot = await grab()
        if not shot:
            return False
        img, buf = Image.open(io.BytesIO(shot[0])), io.BytesIO()
        img.thumbnail((800, 800))
        img.save(buf, "JPEG", quality=60)
        self.pic = buf.getvalue()
        return True

    async def show(self, new_pic=False):
        for _ in range(2):
            text = self.text()
            if text == self.sent and not new_pic and not self.lower:
                return
            keys = None if self.over else InlineKeyboardMarkup([[InlineKeyboardButton("🛑 Stop", callback_data="stop:" + self.key)]])
            try:
                if self.lower and self.msg:
                    old, self.msg = self.msg, None
                    await old.delete()
                self.lower = False
                if not self.msg:
                    photo = bool(self.pic)
                    self.msg = (await self.chat.send_photo(photo=io.BytesIO(self.pic), caption=text, reply_markup=keys, disable_notification=True)
                                if photo else await self.chat.send_message(text, reply_markup=keys, disable_notification=True))
                    self.photo = photo
                elif new_pic:
                    await self.msg.edit_media(InputMediaPhoto(io.BytesIO(self.pic), caption=text), reply_markup=keys)
                    self.photo = True
                elif self.photo:
                    await self.msg.edit_caption(text, reply_markup=keys)
                else:
                    await self.msg.edit_text(text, reply_markup=keys)
                self.sent = text
                return
            except RetryAfter as e:
                wait = e.retry_after
                await asyncio.sleep(min(getattr(wait, "total_seconds", lambda: wait)(), 10))
            except BadRequest as e:
                if "not modified" in str(e).lower():
                    self.sent = text
                    return
                self.lower = True  # it can't be edited (deleted, for example): send it again
            except TelegramError as e:
                print("progress:", repr(e), flush=True)
                return


async def on_stop_button(update, ctx):
    q = update.callback_query
    if q.from_user.id != OWNER:
        return
    job = STOPS.pop(q.data.partition(":")[2], None)
    print("{} button: Stop {}".format(time.strftime("%F %T"), "accepted" if job else "ignored (already over)"), flush=True)
    if job:
        job.cancel()
    await q.answer("Stopping…" if job else "That has already ended.")
    if not job:
        await q.edit_message_reply_markup(None)


async def chat_job(chat, text):
    p = PROGRESS[chat.id] = Progress(chat)
    end = "❌ Didn't finish"
    try:
        reply = await chat_steps(chat, text, p)
        end = "⏹ Stopped at the limit" if reply is None else "✅ Finished"
    except asyncio.CancelledError:
        end = "🛑 Stopped"
        raise
    finally:
        PROGRESS.pop(chat.id, None)
        await p.finish(end)
    if reply:
        await send_long(chat, reply, "reply")
    elif reply is None:
        await chat.send_message("I stopped after {} steps without finishing. Tell me to continue, or try a smaller request."
                                .format(direct.MAX_STEPS))


async def chat_steps(chat, text, p):
    """Works through the request. Returns the reply, or None if it took too many steps."""
    _, st = get_state(chat.id)
    fresh = time.time() - st.get("chat_at", 0) > CHAT_IDLE_RESET
    session = None if fresh else st.get("chat_session")
    workdir = HOME / "chat"  # an empty folder, so Claude picks up no project files
    workdir.mkdir(parents=True, exist_ok=True)
    prompt = "Now: {}\nCurrent folder: {}\nMessage from the user:\n{}".format(datetime.now().strftime("%A %Y-%m-%d %H:%M"), cwd_of(chat.id), text)
    image = None
    VIEW.pop(chat.id, None)  # a click needs a fresh look first
    MENU_AT.pop(chat.id, None)
    LISTS.setdefault(chat.id, direct.ScreenList()).forget()
    said = SAID.setdefault(chat.id, [])
    said[:] = said[-9:] + [text]
    known, on_screen, refused = " ".join(said), 0, 0
    for n in range(direct.MAX_STEPS):
        await chat.send_action("typing")
        step, session = await direct.ask(prompt, session, str(workdir), image)
        image = None
        state, st = get_state(chat.id)
        st["chat_session"], st["chat_at"] = session, time.time()
        save_state(state)
        if step["action"] == "done":
            return step["message"] or ("" if p.steps or getattr(chat, "live", False) else "Done.")  # empty: it was spoken and is simply done
        # After many steps on the screen without getting there, an address is better than giving up.
        if step["action"] == "open" and on_screen < 8 and direct.guessed_address(step["arg"], known):
            print("{} refused, click instead: open {}".format(time.strftime("%F %T"), step["arg"][:300]), flush=True)
            refused += 1
            prompt = ("RESULT of open:\nNot done: the user wants to see you click, and didn't give this address. Use the page that is "
                      "open: click its links, menus and search box (look shows them). If that site isn't open yet, open its front page.")
            continue
        p.step(step["message"] or STEP_LABEL.get(step["action"], step["action"]))
        if step["action"] in direct.SCREEN_ACTIONS:
            result, image = await screen_step(chat, step)
            p.result(result, screen=True)
            on_screen += 1
            prompt = "RESULT of {}:\n{}".format(step["action"], hide_secrets(result))
            continue
        if step["action"] == "save_task":
            result = await save_task(chat, step)
            p.result(result)
            prompt = "RESULT of save_task:\n" + result
            continue
        ask_first = direct.needs_ok(step["action"], step["arg"], n - refused, cwd_of(chat.id))
        rule = direct.always_rule(step["action"], step["arg"], cwd=cwd_of(chat.id)) if ask_first else None
        ask_first = ask_first and not always_allowed(rule)
        if not ask_first:
            print("{} no approval needed: {} {}".format(time.strftime("%F %T"), step["action"], step["arg"][:300]), flush=True)
        if ask_first and not await confirm(chat, step, rule=rule):
            result = "The user declined this step. It was not run."
        else:
            result = hide_secrets(await do_step(chat, step))
        p.result(result, screen=step["action"] == "open")
        known += " " + result  # such as an address a command printed
        if len(result) > 8000:
            result = result[:4000] + "\n…(middle left out)…\n" + result[-4000:]
        if step["action"] == "open" and result == "Opened.":  # let Claude see what opened, so it can carry on by clicking
            await asyncio.sleep(3 if "://" in step["arg"] else 1)
            seen, image = await show_claude(chat, "Opened. ", full=True)
            result = hide_secrets(seen)
        prompt = "RESULT of {}:\n{}".format(step["action"], result)


STEP_LABEL = {"shell": "Run", "cd": "Go to this folder", "screenshot": "Send a screenshot", "terminal_view": "Read the terminal",
              "send_file": "Send this file", "open": "Open", "terminal_type": "Type in the terminal",
              "terminal_keys": "Press in the terminal", "type_text": "Type on the Mac's screen",
              "click": "Click", "double_click": "Double-click", "right_click": "Right-click", "hover": "Point at",
              "drag": "Drag", "save_task": "Save this task", "saved_tasks": "Show the saved tasks", "press_key": "Press on the Mac"}


AXSCREEN = str(Path(__file__).with_name("axscreen"))  # built from axscreen.swift by install.sh
VIEW = {}  # chat_id -> screen points per pixel of the picture in Claude's latest result, if it had one
LISTS = {}  # chat_id -> the numbered items Claude can click
MENU_AT = {}  # chat_id -> where a right-click opened a menu that may still be open


async def screen_info(*args):
    """What macOS says is in front, has the cursor, or is under a point. None if unknown."""
    try:
        rc, out = await run([AXSCREEN] + [str(a) for a in args], timeout=15)
        info = json.loads(out.strip().splitlines()[-1])
    except (OSError, ValueError, IndexError):
        return None
    if info.get("error"):
        print("{} axscreen: {}".format(time.strftime("%F %T"), info["error"]), flush=True)
        return None
    return info


async def grab(mark=None):
    """Picture of the main screen as (jpeg, width, height); mark = a point on the screen to circle, or two to draw a drag."""
    fd, path = tempfile.mkstemp(suffix=".png")
    os.close(fd)
    try:
        rc, _ = await run(["screencapture", "-x", "-m", path], timeout=20)
        if rc != 0 or not os.path.getsize(path):
            return None
        img = Image.open(path).convert("RGB")
    finally:
        os.remove(path)
    img.thumbnail((1280, 1280))
    width = await screen_points_width() if mark else None
    if width:
        points = [tuple(v * img.width / width for v in m) for m in (mark if isinstance(mark[0], tuple) else (mark,))]
        draw = ImageDraw.Draw(img)
        if len(points) > 1:
            draw.line(points, fill="white", width=6)
            draw.line(points, fill="red", width=3)
        for n, (x, y) in enumerate(points):
            for rad, colour in ((24, "white"), (22, "red"), (21, "red"), (20, "red"), (19, "white")):
                draw.ellipse([x - rad, y - rad, x + rad, y + rad], outline=colour)
            if n:  # where it is dropped
                draw.ellipse([x - 7, y - 7, x + 7, y + 7], fill="red", outline="white")
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=75)
    return buf.getvalue(), img.width, img.height


def describe(info):
    """One line on where we are, for Claude and for the owner."""
    if not info:
        return "macOS couldn't say what is in front."
    line = "In front: {}{}.".format(info.get("app") or "?", ", window \"{}\"".format(info["window"]) if info.get("window") else "")
    focus = info.get("focus") or {}
    if focus.get("editable"):
        line += " The cursor is in the field \"{}\".".format(" / ".join(focus.get("names") or []) or "no name")
    return line


def drag_points(chat_id, arg):
    """Both ends of a drag, each as target_point gives it."""
    ends = re.split(r"\s*(?:\bto\b|->|→)\s*", arg)
    if len(ends) != 2:
        raise ValueError('say it as "12 to 15".')
    return [target_point(chat_id, "click", e) for e in ends]


def target_point(chat_id, action, arg):
    """Where a click or scroll should go: (point, the item picked by number or None). Raises ValueError with the reason."""
    view, items = VIEW.get(chat_id), LISTS[chat_id].items
    m = re.fullmatch(r"(\d+)(?:\s*,\s*(\d+))?(?:\s*,\s*(up|down))?", arg)
    if not m or (action == "scroll") != bool(m.group(3)):
        raise ValueError("give the number of an item from the list" + (", then up or down." if action == "scroll" else "."))
    if not view and not items:
        raise ValueError("use look first.")
    a, b = int(m.group(1)), m.group(2)
    if b is None:
        if a not in items:
            raise ValueError("item {} isn't on the screen now. Use look for the current list.".format(a))
        return (items[a]["x"], items[a]["y"]), items[a]
    if not view:
        raise ValueError("x,y only works right after an image. Use an item's number, or picture first.")
    scale, w, h = view
    if a >= w or int(b) >= h:
        raise ValueError("that is outside the picture, which is {}x{}.".format(w, h))
    return (round(a * scale), round(int(b) * scale)), None


async def show_claude(chat, start, full=False, picture=False):
    """What Claude gets to see after a step: the list or its changes, and a picture only if needed."""
    VIEW.pop(chat.id, None)
    info = await screen_info("list", *MENU_AT.get(chat.id, ()))
    if not (info or {}).get("menu"):
        MENU_AT.pop(chat.id, None)
    blocked = direct.screen_blocked(info)
    if blocked:
        return start + "I can't show you the screen now. " + blocked, None
    text = start + describe(info)
    if info:
        text += "\n" + LISTS[chat.id].update(info, full)
    else:
        LISTS[chat.id].forget()
    if not (picture or not info or info.get("cut") or LISTS[chat.id].thin() and not info.get("menu")):
        return text, None
    shot, width = await grab(), await screen_points_width()
    if not shot or not width:
        return text + "\nThe screen picture failed.", None
    VIEW[chat.id] = (width / shot[1], shot[1], shot[2])
    return text + "\nThe image shows the whole screen, {}x{} pixels.".format(shot[1], shot[2]), shot[0]


async def screen_step(chat, step):
    """Carry out one action on the Mac's screen. Returns (result text, picture for Claude or None)."""
    action, arg = step["action"], step["arg"] if step["action"] == "type_text" else step["arg"].strip()
    if action in ("look", "picture"):
        print("{} no approval needed: {}".format(time.strftime("%F %T"), action), flush=True)
        return await show_claude(chat, "", full=action == "look", picture=action == "picture")
    if action == "drag":
        return await drag_step(chat, step)
    point = item = None
    if action in ("click", "double_click", "right_click", "hover", "scroll"):
        try:
            point, item = target_point(chat.id, action, arg)
        except ValueError as e:
            return "Not done: {}".format(e), None
    denied = await control_blocked(*(point or ()))
    if denied:  # say so before asking the owner to approve something that can't work
        return "Not done. " + denied, None
    query = ("at",) + point if "click" in action else ("front",)
    info = await screen_info(*query)
    blocked = direct.screen_blocked(info)
    if blocked:
        return "Not done. " + blocked, None
    if item and "click" in action and not direct.same_item(item, info):
        print("{} click {}: expected {}, found {}".format(time.strftime("%F %T"), arg, item.get("names"), (info or {}).get("target")), flush=True)
        return await show_claude(chat, "Not done: something else is at that spot now, or covers it. ", full=True, picture=True)
    ask_first = direct.screen_needs_ok(action, arg, info)
    rule = direct.always_rule(action, arg, info) if ask_first else None
    if ask_first and not always_allowed(rule):
        if not await confirm(chat, step, info, point, rule):
            return "The user declined this step. It was not run.", None
        now = await screen_info(*query)
        blocked = direct.screen_blocked(now)
        if blocked or direct.screen_signature(action, now) != direct.screen_signature(action, info):
            await chat.send_message("The screen changed after you approved, so I didn't do that step.")
            return "Not done: the screen changed after the user approved. Look again.", None
    else:
        target = " / ".join(((info or {}).get("target") or {}).get("names") or [])
        print("{} no approval needed: {} {} in {} {}".format(
            time.strftime("%F %T"), action, "({} characters)".format(len(arg)) if action == "type_text" else arg,
            (info or {}).get("app", "?"), target[:80]), flush=True)
    if "click" in action:
        ok = await cliclick(chat, ["{}:{},{}".format({"click": "c", "double_click": "dc", "right_click": "rc"}[action], *point)])
        if action == "right_click":
            MENU_AT[chat.id] = point
    elif action == "hover":
        await show_cursor("hover", *point)
        ok = bool(await screen_info("hover", *point))
    elif action == "scroll":
        await show_cursor("scroll", *point)
        ok = bool(await screen_info("scroll", point[0], point[1], 3 if arg.lower().endswith("up") else -3))
    elif action == "type_text":
        ok = await cliclick(chat, ["t:" + arg])
    else:  # press_key
        ok = await cliclick(chat, key_args(arg))
    if not ok:
        return "Failed.", None
    await asyncio.sleep(1 if action in ("click", "double_click", "press_key") else 0.4)
    # What appears while pointing at something is often only drawn, so show that as a picture.
    return await show_claude(chat, "Done. ", picture=action == "hover" or bool(point) and item is None)


async def drag_step(chat, step):
    """Drag one thing onto another. Always asks, with both ends marked in the picture."""
    try:
        ends = drag_points(chat.id, step["arg"].strip())
    except ValueError as e:
        return "Not done: {}".format(e), None
    points = [p for p, _ in ends]

    async def look():
        infos = []
        for point, item in ends:
            denied = await control_blocked(*point)
            info = None if denied else await screen_info("at", *point)
            denied = denied or direct.screen_blocked(info)
            if denied:
                return "Not done. " + denied, None
            if item and not direct.same_item(item, info):
                return "Not done: something else is where \"{}\" was, or covers it. Look again.".format(item["label"]), None
            infos.append(info)
        return None, infos
    problem, infos = await look()
    if problem:
        return problem, None
    names = [" / ".join(((i or {}).get("target") or {}).get("names") or [])[:150] or "something without a name" for i in infos]
    if not await confirm(chat, step, infos[0], tuple(points), onto=names):
        return "The user declined this step. It was not run.", None
    problem, now = await look()
    if problem or [direct.screen_signature("click", i) for i in now] != [direct.screen_signature("click", i) for i in infos]:
        await chat.send_message("The screen changed after you approved, so I didn't do that step.")
        return "Not done: the screen changed after the user approved. Look again.", None
    await show_cursor("drag", *points[0])
    # Finish it even if the owner taps Stop now: otherwise the mouse button would stay down.
    drag = asyncio.ensure_future(asyncio.gather(screen_info("drag", *points[0], *points[1]), show_cursor("drag", *points[1])))
    try:
        ok = (await asyncio.shield(drag))[0]
    except asyncio.CancelledError:
        await asyncio.wait([drag])
        raise
    if not ok:
        return "Failed.", None
    await asyncio.sleep(1)
    return await show_claude(chat, "Done. ", picture=True)


# ------------------------------------------------------------------ "Always allow this", and saved tasks
def read_list(name):
    try:
        data = json.loads((HOME / name).read_text())
        return data if isinstance(data, list) else []
    except (OSError, ValueError):
        return []


def write_list(name, items):
    tmp = HOME / (name + ".new")
    tmp.write_text(json.dumps(items, indent=2, ensure_ascii=False))
    os.replace(tmp, HOME / name)


def always_allowed(rule):
    if not rule or rule[0] not in [r.get("key") for r in read_list("allowed.json")]:
        return False
    print("{} always allowed: {}".format(time.strftime("%F %T"), rule[1][:200]), flush=True)
    return True


async def cmd_allowed(update, ctx):
    await show_allowed(update.effective_chat)


async def show_allowed(chat, msg=None):
    rules = read_list("allowed.json")
    text = "These run without asking. Tap a number to make it ask again.\n\n" + "\n".join(
        "{}. {}".format(n + 1, direct._clean(r["label"], 120)) for n, r in enumerate(rules)) if rules else (
        "Nothing is always allowed yet. When I ask you to approve something, tap “Always allow this”.")
    keys = [InlineKeyboardButton("✖️ {}".format(n + 1), callback_data="unallow:" + r["id"]) for n, r in enumerate(rules)]
    rows = InlineKeyboardMarkup([keys[i:i + 5] for i in range(0, len(keys), 5)]) if keys else None
    await (msg.edit_text(text[:4000], reply_markup=rows) if msg else chat.send_message(text[:4000], reply_markup=rows))


async def on_unallow_button(update, ctx):
    q = update.callback_query
    if q.from_user.id != OWNER:
        return
    key = q.data.partition(":")[2]
    write_list("allowed.json", [r for r in read_list("allowed.json") if r["id"] != key])
    await q.answer("It will ask again.")
    await show_allowed(update.effective_chat, q.message)


MAX_TASKS = 30
LATE = 3600  # seconds: a task that missed its time by more than this is skipped


async def save_task(chat, step):
    """Returns what Claude gets to know. Saving always needs the owner's tap, because it runs later on its own."""
    try:
        task = direct.parse_task(step["arg"], datetime.now())
    except ValueError as e:
        return "Not done: {}".format(e)
    if len(read_list("tasks.json")) >= MAX_TASKS:
        return "Not done: there are already {} saved tasks. The user can delete some with /tasks.".format(MAX_TASKS)
    words = "{}\n\n{}".format(direct.when_words(task), task["text"])
    if not await confirm(chat, {"action": "save_task", "arg": words, "message": step["message"]}):
        return "The user declined this step. It was not saved."
    task.update(id=os.urandom(4).hex(), chat=chat.id, next=direct.next_run(task, datetime.now()))
    if task["next"] is None:
        return "Not done: that time has just passed."
    write_list("tasks.json", read_list("tasks.json") + [task])
    return "Saved. {}. The first time is {}. The user can see and delete it with /tasks.".format(
        direct.when_words(task), datetime.fromtimestamp(task["next"]).strftime("%A %-d %B at %H:%M"))


async def cmd_tasks(update, ctx):
    await show_tasks(update.effective_chat)


async def show_tasks(chat, msg=None):
    tasks = read_list("tasks.json")
    text, rows = "No saved tasks yet. Ask for one, for example: “every morning at 9, tell me my unread Slack messages”.", []
    if tasks:
        text = "⏰ Saved tasks"
        for n, t in enumerate(tasks, 1):
            text += "\n\n{}. {}{}\n{}".format(n, direct.when_words(t), " (paused)" if t.get("paused") else "", direct._clean(t["text"], 110))
            rows.append([InlineKeyboardButton(word.format(n), callback_data="task:{}:{}".format(what, t["id"])) for word, what in
                         (("▶️ Run {}", "run"), ("⏯ Resume {}" if t.get("paused") else "⏸ Pause {}", "pause"), ("🗑 Delete {}", "del"))])
    rows = InlineKeyboardMarkup(rows) if rows else None
    await (msg.edit_text(text[:4000], reply_markup=rows) if msg else chat.send_message(text[:4000], reply_markup=rows))


async def on_task_button(update, ctx):
    q = update.callback_query
    if q.from_user.id != OWNER:
        return
    _, what, key = q.data.split(":")
    tasks = read_list("tasks.json")
    task = next((t for t in tasks if t["id"] == key), None)
    print("{} saved task button: {}".format(time.strftime("%F %T"), what), flush=True)
    if not task:
        await q.answer("That task is gone.")
    elif what == "run":
        await q.answer("Starting…")
        await start_job(update.effective_chat, TASK_START + task["text"])
        return
    elif what == "pause":
        task["paused"] = not task.get("paused")
        if not task["paused"]:
            task["next"] = direct.next_run(task, datetime.now())
        if task["next"] is None:
            tasks.remove(task)
        write_list("tasks.json", tasks)
        await q.answer("Paused." if task["paused"] else "It will run again." if task["next"] else "Its time has passed, so I deleted it.")
    else:
        write_list("tasks.json", [t for t in tasks if t["id"] != key])
        await q.answer("Deleted.")
    await show_tasks(update.effective_chat, q.message)


TASK_START = "(This is a saved task I set up earlier. It is time for it now, so do it and tell me the result.)\n"


def due_tasks(now):
    """Takes the tasks whose time has come, as (task, seconds late), and sets when each runs next."""
    tasks, due = read_list("tasks.json"), []
    for t in list(tasks):
        if t.get("paused") or t["next"] > now:
            continue
        due.append((dict(t), now - t["next"]))
        t["next"] = direct.next_run(t, datetime.fromtimestamp(now))
        if t["next"] is None:
            tasks.remove(t)
    if due:
        write_list("tasks.json", tasks)  # before running them, so a restart can't run one twice
    return due


async def run_task(bot, task, late):
    print("{} saved task: {} ({} s late)".format(time.strftime("%F %T"), direct.when_words(task), int(late)), flush=True)
    chat = await bot.get_chat(task["chat"])
    if late > LATE:
        await chat.send_message("⏰ I missed this one because the Mac or I was off: {}\n{}".format(direct.when_words(task), task["text"][:500]))
        return
    for _ in range(360):  # another job may be busy: wait up to half an hour
        if chat.id not in JOBS:
            break
        await asyncio.sleep(5)
    await chat.send_message("⏰ " + task["text"][:500])
    await start_job(chat, TASK_START + task["text"])


async def watch_tasks(bot):
    async def one_by_one(due):
        for task, late in due:
            try:
                await run_task(bot, task, late)
            except Exception as e:
                print("saved task:", repr(e), flush=True)
    while True:
        try:
            due = due_tasks(time.time())
            if due:
                RUNNING.add(asyncio.create_task(one_by_one(due)))
        except Exception as e:
            print("saved tasks:", repr(e), flush=True)
        RUNNING.difference_update([t for t in RUNNING if t.done()])
        await asyncio.sleep(10)


RUNNING = set()  # asyncio only holds on to a task weakly


async def confirm(chat, step, info=None, mark=None, rule=None, onto=None):
    """Show exactly what will run and wait for the owner's tap (5 minutes). rule: what "Always allow this" would allow."""
    arg = step["arg"]
    if len(arg) > 3000:
        await chat.send_message("That step is too long to show here, so I didn't run it.")
        return False
    on_screen = step["action"] in direct.SCREEN_ACTIONS
    if on_screen:  # show what is really there, with the click marked
        shot = await grab(mark)
        if shot:
            await chat.send_photo(photo=io.BytesIO(shot[0]), caption="The screen right now" + (". It would be dropped at the red dot." if onto else ""))
        else:
            await chat.send_message("I couldn't take a screenshot, so check the Mac's screen before you approve this.")
    key = os.urandom(6).hex()
    fut = PENDING[key] = asyncio.get_running_loop().create_future()
    label = STEP_LABEL.get(step["action"], step["action"])
    if step["action"] == "shell":
        label += "</b> in {}<b>".format(html.escape(cwd_of(chat.id)))
    body = "{}\n<b>{}</b>".format(html.escape(step["message"][:300]), label)
    if on_screen:
        target, focus = (info or {}).get("target"), (info or {}).get("focus") or {}
        if not info:
            body += "\n⚠️ macOS couldn't tell me what this is. Check the picture."
        else:
            body += "\nApp: {}".format(html.escape(info.get("app") or "unknown"))
        if onto:
            body += "\nDragging: {}\nOnto: {}".format(*map(html.escape, onto))
        elif target and step["action"] != "scroll":
            body += "\nClicking: {}".format(html.escape(" / ".join(target.get("names") or [])[:300] or "something without a name"))
        elif focus.get("editable"):
            body += "\nField: {}".format(html.escape(" / ".join(focus.get("names") or [])[:300] or "no name"))
        if step["action"] == "press_key" and re.search(r"return|enter|shift\+.*d$|cmd\+.*shift", arg.strip(), re.I):
            body += "\n⚠️ This may send what is typed. Check the name and text."
            if focus.get("value"):
                body += "\nText: {}".format(html.escape(focus["value"][:600]))
    if arg.strip() and "click" not in step["action"] and step["action"] != "drag":  # a click's number means nothing to the owner
        body += "\n<pre>{}</pre>".format(html.escape(arg))
    progress = PROGRESS.get(chat.id)
    if progress:
        progress.waiting(True)
    keys = [[InlineKeyboardButton("✅ Save" if step["action"] == "save_task" else "✅ Run", callback_data="ok:" + key),
             InlineKeyboardButton("Cancel", callback_data="no:" + key)]]
    if rule:
        keys.append([InlineKeyboardButton("♾ Always allow this", callback_data="always:" + key)])
    msg = await chat.send_message(body, parse_mode="HTML", reply_markup=InlineKeyboardMarkup(keys))
    answer = None
    try:
        answer = await asyncio.wait_for(fut, 300)
    except asyncio.TimeoutError:
        answer = False
    finally:
        PENDING.pop(key, None)
        if answer == "always":
            write_list("allowed.json", read_list("allowed.json") + [{"id": os.urandom(4).hex(), "key": rule[0], "label": rule[1]}])
        note = {True: "✅ Approved", "always": "♾ Approved, and I won't ask for exactly this again. /allowed shows the list.",
                False: "✖️ Not run"}.get(answer, "🛑 Stopped")
        await msg.edit_text(body + "\n" + note, parse_mode="HTML")
        if progress and answer is not None:
            progress.waiting(False)
    return bool(answer)


# ------------------------------------------------------------------ tap buttons, and getting into Mac Ctrl
MENU = [[("📷 Screenshot", "shot"), ("🔑 Mac Ctrl", "mac")], [("💻 Terminal", "term"), ("➕ New terminal", "new")],
        [("⏭ Next terminal", "next"), ("📋 List terminals", "list")], [("⏰ Saved tasks", "tasks"), ("✨ New chat", "chat")],
        [("🛑 Stop", "stop"), ("❌ Close terminal", "close")], [("📁 Status", "status"), ("❔ All commands", "help")]]
DASHBOARD = "com.local.mac-control"
TAILSCALES = ["/Applications/Tailscale.app/Contents/MacOS/Tailscale", "/opt/homebrew/bin/tailscale", "/usr/local/bin/tailscale", "/opt/local/bin/tailscale"]


def buttons(rows):
    return InlineKeyboardMarkup([[InlineKeyboardButton(text, callback_data="do:" + what) for text, what in row] for row in rows])


async def cmd_menu(update, ctx):
    await update.effective_chat.send_message("What do you need?", reply_markup=buttons(MENU))


async def dashboard_up():
    try:
        _, writer = await asyncio.wait_for(asyncio.open_connection("127.0.0.1", 8787), 3)
        writer.close()
        return True
    except (OSError, asyncio.TimeoutError):
        return False


async def dashboard_url():
    """The private https address Tailscale serves the dashboard on, or None."""
    for cli in filter(os.path.exists, TAILSCALES):  # there can be two, and only one of them runs
        try:  # the Mac app's binary only acts as a command when it is told to
            rc, out = await run(["/usr/bin/env", "SHLVL=1", "TAILSCALE_BE_CLI=1", cli, "serve", "status", "--json"], timeout=10)
            web = json.loads(out[out.index("{"):out.rindex("}") + 1]).get("Web") or {}
        except (OSError, ValueError, AttributeError):
            continue
        for host, conf in web.items():
            if re.search(r":8787/?$", (((conf or {}).get("Handlers") or {}).get("/") or {}).get("Proxy", "")):
                return "https://" + host.removesuffix(":443")
    return None


async def vite_env():
    """tmux options that let a Vite app started in the terminal be opened over Tailscale (see Servers in Mac Ctrl)."""
    url = await dashboard_url()
    return ["-e", "__VITE_ADDITIONAL_SERVER_ALLOWED_HOSTS=" + url.split("//")[1].split(":")[0]] if url else []


async def show_mac(chat):
    up, url = await dashboard_up(), await dashboard_url()
    rows = []
    if not up:
        text = "Mac Ctrl is stopped."
        rows.append([InlineKeyboardButton("▶️ Start it", callback_data="do:startmac")])
    elif not url:
        text = "Mac Ctrl is running, but Tailscale isn't sharing it. Open Mac Ctrl on the Mac: it shows what is wrong and has a button to share it."
    else:
        text = "Mac Ctrl is running:\n{}\n\nTurn on Tailscale on your phone before you open it. It asks for a sign-in code once.".format(url)
        rows.append([InlineKeyboardButton("🖥 Open Mac Ctrl", url=url)])
    rows.append([InlineKeyboardButton("🔑 Get sign-in code", callback_data="do:code")])
    await chat.send_message(text, reply_markup=InlineKeyboardMarkup(rows), disable_web_page_preview=True)


async def cmd_mac(update, ctx):
    await show_mac(update.effective_chat)


def new_login_code():
    """A sign-in code for Mac Ctrl: works once, for 5 minutes and 5 tries. Checked by use_code in mac-control/app.py."""
    home = Path("~/.mac-control").expanduser()
    secret = json.loads((home / "config.json").read_text())["secret"]
    code = "".join(secrets.choice("ABCDEFGHJKMNPQRSTUVWXYZ23456789") for _ in range(6))
    fd, tmp = tempfile.mkstemp(dir=str(home))
    with os.fdopen(fd, "w") as f:
        json.dump({"code": hmac.new(secret.encode(), b"login-code:" + code.encode(), "sha256").hexdigest(),
                   "until": time.time() + 300, "tries": 5}, f)
    os.replace(tmp, home / "login-code.json")
    return code


async def send_code(chat):
    """A sign-in code, only in the owner's private chat."""
    if chat.type != "private" or chat.id != OWNER:
        await chat.send_message("I only send sign-in codes in our private chat.")
        return
    try:
        code = new_login_code()
    except (OSError, ValueError, KeyError):
        await chat.send_message("I couldn't make a code. Install the dashboard first.")
        return
    await chat.send_message(
        "Mac Ctrl sign-in code:\n<code>{}</code>\n\nIt works once, for 5 minutes. Don't share it.".format(code), parse_mode="HTML",
        reply_markup=InlineKeyboardMarkup([[InlineKeyboardButton("📋 Copy", copy_text=CopyTextButton(code))]]))


async def start_dashboard(chat):
    me = "gui/{}".format(os.getuid())
    plist = Path("~/Library/LaunchAgents/{}.plist".format(DASHBOARD)).expanduser()
    await run(["launchctl", "enable", me + "/" + DASHBOARD], timeout=10)
    rc, _ = await run(["launchctl", "print", me + "/" + DASHBOARD], timeout=10)
    if rc != 0:
        await run(["launchctl", "bootstrap", me, str(plist)], timeout=10)
    await run(["launchctl", "kickstart", me + "/" + DASHBOARD], timeout=10)
    for _ in range(10):
        if await dashboard_up():
            break
        await asyncio.sleep(1)
    await show_mac(chat)


def wants_mac_control(text):
    """Asking for the link or a code, as in "send me the mac control url". Other mentions go to Claude."""
    t = text.lower()
    n = len(t.split())
    if not re.search(r"mac ?control|dashboard", t) or re.search(r"\b(restart|stop|logs?|settings?|model|tab|chrome|running|why)\b", t):
        return False
    return n <= 16 and bool(re.search(r"\b(url|link|address|token|login|log in|sign in|signin|sign-in|password|(?:get|send|need|give)\b.*\bcode)\b", t)) or n <= 5 and bool(re.search(r"\b(open|access|show)\b", t))


async def on_menu_button(update, ctx):
    q = update.callback_query
    if q.from_user.id != OWNER:
        return
    await q.answer()
    chat, what = update.effective_chat, q.data.partition(":")[2]
    print("{} menu: {}".format(time.strftime("%F %T"), what), flush=True)
    if what == "term" or what in ("new", "next", "list"):
        await show_terminal(chat, "" if what == "term" else what)
    elif what == "close":
        await close_terminal(chat)
    elif what.startswith("kill:") or what == "keep":
        await q.edit_message_reply_markup(None)  # so it can't be tapped twice
        if what == "keep":
            await chat.send_message("OK, it stays open.")
        else:
            await kill_terminal(chat, what[5:])
    elif what == "shot":
        await send_screen(chat)
    elif what == "mac":
        await show_mac(chat)
    elif what in ("code", "token"):  # "token" is on buttons sent before 16 Dec 2026
        await send_code(chat)
    elif what == "startmac":
        await start_dashboard(chat)
    elif what == "status":
        await cmd_status(update, ctx)
    elif what == "tasks":
        await show_tasks(chat)
    elif what == "chat":
        await cmd_new(update, ctx)
    elif what == "stop":
        await cmd_stop(update, ctx)
    elif what == "help":
        await send_pre(chat, HELP_ALL)


def answer(data):
    """Run, Cancel or Always allow was tapped. False if that question is over."""
    verb, _, key = (data or "").partition(":")
    fut = PENDING.get(key)
    active = bool(fut and not fut.done())
    print("{} button: {} {}".format(time.strftime("%F %T"), {"ok": "Run", "no": "Cancel", "always": "Always allow"}.get(verb, "?"),
                                    "accepted" if active else "ignored (already answered)"), flush=True)
    if active:
        fut.set_result("always" if verb == "always" else verb == "ok")
    return active


async def on_button(update, ctx):
    q = update.callback_query
    if q.from_user.id == OWNER:
        await q.answer(None if answer(q.data) else "This is no longer active.")


# ------------------------------------------------------------------ Talk on the dashboard
# The dashboard sends what it records through a socket only this Mac user can open, and shows what comes back. It is the same
# conversation as in Telegram. When the page closes, whatever is still going on carries on there.
TALK_SOCKET = HOME / "talk.sock"


class TalkMessage:
    def __init__(self, chat, n, keys):
        self.chat, self.n, self.keys = chat, n, keys

    async def edit_text(self, text, reply_markup=None, parse_mode=None, **_):
        self.keys = self.chat.keys(reply_markup) or []
        self.chat.put(id=self.n, text=plain(text, parse_mode), keys=self.keys)

    edit_caption = edit_text

    async def delete(self):
        self.keys = []
        self.chat.put(id=self.n, gone=True)


def plain(text, parse_mode):
    return html.unescape(re.sub(r"</?(b|i|pre|code)>", "", text)) if parse_mode == "HTML" else text


class TalkChat:
    """Looks like a Telegram chat to the rest of the bot."""
    id, type, live = OWNER, "private", True

    def __init__(self, bot, writer):
        self.bot, self.writer, self.messages = bot, writer, []

    def put(self, **what):
        if self.writer:
            self.writer.write(json.dumps(what).encode() + b"\n")

    async def close(self):
        """The page is gone. Questions that still wait for an answer go to Telegram."""
        self.writer = None
        for m in self.messages:
            if any(k[1].partition(":")[2] in PENDING for k in m.keys):
                await (await self.bot.get_chat(OWNER)).send_message(m.text, reply_markup=InlineKeyboardMarkup(
                    [[InlineKeyboardButton(t, callback_data=d)] for t, d in m.keys]))

    @staticmethod
    def keys(markup):
        """[[text, data]], or None if it has buttons that only work in Telegram."""
        keys = [(b.text, b.callback_data or "") for row in (markup.inline_keyboard if markup else ()) for b in row]
        return keys if all(d.startswith(("ok:", "no:", "always:", "stop:")) for _, d in keys) else None

    async def elsewhere(self):
        self.put(id=os.urandom(4).hex(), text="Sent to your Telegram.", keys=[])
        return await self.bot.get_chat(OWNER)

    async def send_action(self, _):
        pass

    async def send_message(self, text, reply_markup=None, parse_mode=None, **more):
        keys = self.keys(reply_markup)
        if not self.writer or keys is None:
            return await (await self.elsewhere()).send_message(text, reply_markup=reply_markup, parse_mode=parse_mode, **more)
        m = TalkMessage(self, os.urandom(4).hex(), keys)
        m.text = plain(text, parse_mode)
        self.messages = self.messages[-20:] + [m]
        self.put(id=m.n, text=m.text, keys=keys)
        return m

    async def send_photo(self, photo, caption="", **more):
        if not self.writer:
            return await (await self.elsewhere()).send_photo(photo=photo, caption=caption, **more)
        n = os.urandom(4).hex()
        self.put(id=n, text=caption or "", keys=[], photo=base64.b64encode(photo.read()).decode())
        return TalkMessage(self, n, [])

    async def send_document(self, **what):
        return await (await self.elsewhere()).send_document(**what)


async def talk_page(bot, reader, writer):
    """One open Talk page."""
    chat, waiting, hearing = TalkChat(bot, writer), asyncio.Queue(3), set()
    here = SimpleNamespace(effective_chat=chat)

    async def hear(path):
        try:
            heard, problem = await listen(path)
        finally:
            os.remove(path)
        chat.put(heard=heard[:500], problem=problem)
        if not heard:
            return
        if is_stop(heard):
            if OWNER in JOBS:
                JOBS[OWNER].cancel()
        elif waiting.full():
            chat.put(problem="I'm still busy with the things you said before.")
        else:
            waiting.put_nowait(heard)

    async def work():
        while True:
            heard = await waiting.get()
            while OWNER in JOBS:  # also one from Telegram
                await asyncio.sleep(0.3)
            # a task of its own, so that Stop ends the job and not this loop
            job = asyncio.create_task(on_words(here, None, short(heard), spoken_note(live=True)))
            RUNNING.add(job)
            await asyncio.wait([job])
            if not job.cancelled() and job.exception():
                print("talk:", repr(job.exception()), flush=True)
                chat.put(problem="Something went wrong: {}".format(job.exception()))
    worker = asyncio.create_task(work())
    print("{} talk: page opened".format(time.strftime("%F %T")), flush=True)
    try:
        while True:
            line = await reader.readline()
            if not line:
                break
            said = json.loads(line)
            if "wav" in said:
                task = asyncio.create_task(hear(said["wav"]))
                hearing.add(task)
                task.add_done_callback(hearing.discard)
            elif "tap" in said:
                data = str(said["tap"])
                if data.startswith("stop:"):
                    job = STOPS.pop(data[5:], None)
                    if job:
                        job.cancel()
                else:
                    answer(data)
    except (ConnectionError, ValueError):
        pass
    finally:
        worker.cancel()  # a running job is its own task and carries on
        writer.close()
        await chat.close()
        print("{} talk: page closed".format(time.strftime("%F %T")), flush=True)


async def open_talk(bot):
    TALK_SOCKET.unlink(missing_ok=True)
    old = os.umask(0o177)
    try:
        return await asyncio.start_unix_server(lambda r, w: talk_page(bot, r, w), path=str(TALK_SOCKET))
    finally:
        os.umask(old)


TERMINAL_CLOSED = ("Not done: no terminal is open, and you must not open one yourself. If the task needs it, finish with done "
                   "and tell the user to send /term first. If they only asked whether one is open or running, just answer.")


async def do_step(chat, step):
    """Carry out one action. Returns the text Claude sees as the result."""
    action, arg = step["action"], step["arg"].strip()
    cwd = cwd_of(chat.id)
    if action == "shell":
        rc, out = await run(arg, cwd=cwd, timeout=60, shell=True)
        return "exit {}\n{}".format(rc, out.strip() or "(no output)")
    if action == "cd":
        path = os.path.abspath(os.path.join(cwd, os.path.expanduser(arg or "~")))
        if not os.path.isdir(path):
            return "Not a folder: " + path
        state, st = get_state(chat.id)
        st["cwd"] = path
        save_state(state)
        return "Now in " + path
    if action == "screenshot":
        return "Sent to the user." if await send_screen(chat) else "The screenshot failed."
    if action == "send_file":
        path = os.path.join(cwd, os.path.expanduser(arg))
        if not os.path.isfile(path):
            return "Not a file: " + path
        if os.path.getsize(path) > 49 * 1024 * 1024:
            return "Too big: Telegram bots can send at most 50 MB."
        with open(path, "rb") as f:
            await chat.send_document(document=f, filename=os.path.basename(path))
        return "Sent to the user."
    if action == "open":
        rc, out = await run(["open", arg] if "://" in arg else ["open", "-a", arg], timeout=20)
        return "Opened." if rc == 0 else "Failed: " + out.strip()
    if action == "saved_tasks":
        await show_tasks(chat)
        return "Sent to the user, with buttons to run, pause and delete them."
    if action == "mac_control":
        await show_mac(chat)
        return "Sent to the user: whether it is running, its link, and a button for a sign-in code."
    if action == "terminal_show":
        m = re.fullmatch(r"close ?(\d*)", arg)
        if m:
            await close_terminal(chat, m.group(1))
            return "Handled. The user was told the result, or was asked to confirm with a button because something is running."
        if arg not in ("", "new", "next", "list"):
            return "Not done: arg must be empty, new, next, list or close."
        if arg != "new" and not await tmux_is_open():
            return TERMINAL_CLOSED
        await show_terminal(chat, arg)
        return "Sent to the user."
    if action.startswith("terminal_"):
        if not await tmux_is_open():
            return TERMINAL_CLOSED
        if action == "terminal_type":
            await run([TMUX, "send-keys", "-t", TMUX_SESSION, "-l", "--", arg], timeout=10)
            await run([TMUX, "send-keys", "-t", TMUX_SESSION, "Enter"], timeout=10)
        elif action == "terminal_keys":
            await run([TMUX, "send-keys", "-t", TMUX_SESSION, "--"] + arg.split(), timeout=10)
        await asyncio.sleep(1 if action == "terminal_view" else TERM_WAIT)
        rc, out = await run([TMUX, "capture-pane", "-p", "-J", "-t", TMUX_SESSION], timeout=10)
        return "The terminal shows:\n" + out.strip()
    return "Unknown action."


async def cmd_stop(update, ctx):
    job = JOBS.get(update.effective_chat.id)
    if job:
        job.cancel()
    else:
        await update.effective_chat.send_message("Nothing is running. To stop a program in the terminal, send /tk C-c")


async def cmd_new(update, ctx):
    state, st = get_state(update.effective_chat.id)
    st["chat_session"] = None
    save_state(state)
    await update.effective_chat.send_message("✨ Fresh start. I've forgotten our earlier messages.")


async def on_file(update: Update, ctx: ContextTypes.DEFAULT_TYPE):
    msg = update.effective_message
    INBOX.mkdir(parents=True, exist_ok=True)
    if msg.photo:
        tg_file = await msg.photo[-1].get_file()
        name = "photo-{}.jpg".format(int(time.time()))
    else:
        doc = msg.document or msg.video or msg.audio
        tg_file = await doc.get_file()
        name = getattr(doc, "file_name", None) or "file-{}".format(int(time.time()))
    path = INBOX / name
    await tg_file.download_to_drive(str(path))
    await msg.reply_text("📥 Saved to {}".format(path))
    if msg.caption:
        await start_job(update.effective_chat, "{}\n(The user attached a file, saved at {})".format(msg.caption, path))


HELP = """Just tell me what you want, for example:

• what's using the most space in Downloads?
• send me the newest PDF in Documents
• show me the screen
• open github.com
• reply "ok" to Aman on Slack
• right-click the newest file in Finder and show me the menu
• every morning at 9, tell me my unread Slack messages

You can also send a voice message. I ask before anything risky, like deleting, installing, or sending a message.

/menu  tap buttons for common things
/mac   link and sign-in code for Mac Ctrl
/shot  screenshot
/term  see the terminal
/tasks  saved tasks: run, pause, delete
/allowed  what runs without asking
/stop  stop what I'm doing
/new  start a fresh conversation

/help all lists the manual commands."""

HELP_ALL = """EASY
/menu          tap buttons
/mac           Mac Ctrl link, code

TERMINAL
/term [lines]  show it
/term new      open another
/term next     switch to next
/term list     list them all
/term close [n] close this one, or n
/t <text>      type + Enter
/tk <keys>     C-c Escape Up Enter
/sh <cmd>      one-off command
/cd <folder>   switch folder
/status        folder, terminal

SCREEN
/shot [grid]   screenshot
/click x y [2] click, 2 = double, r = right
/type <text>   type
/key cmd+t     key or shortcut
/open <url|app>
/file <path>   get a file

SIMULATOR
/sim [list | boot <name> | shot |
 url <url> | launch <id> |
 dark | light]"""


async def cmd_help(update, ctx):
    if arg_text(update).strip().lower() == "all":
        await send_pre(update.effective_chat, HELP_ALL)
    else:
        await update.effective_chat.send_message(HELP, reply_markup=buttons(MENU))


async def cmd_status(update, ctx):
    chat = update.effective_chat
    try:
        rc, out = await run([TMUX, "display", "-p", "-t", TMUX_SESSION, "#{pane_current_command} in #{pane_current_path}"],
                            timeout=10)
    except FileNotFoundError:
        rc, out = 1, ""
    await chat.send_message("📁 {}\n🖥 terminal: {}".format(
        cwd_of(chat.id), out.strip() if rc == 0 and out.strip() else "not open (send /term)"))


async def cmd_cd(update, ctx):
    path = os.path.abspath(os.path.expanduser(arg_text(update).strip() or "~"))
    if not os.path.isdir(path):
        await update.effective_chat.send_message("❌ Not a folder: {}".format(path))
        return
    state, st = get_state(update.effective_chat.id)
    st["cwd"] = path
    save_state(state)
    await update.effective_chat.send_message("📁 Now in {}".format(path))


async def cmd_sh(update, ctx):
    command = arg_text(update)
    if not command:
        await update.effective_chat.send_message("Usage: /sh <command>")
        return
    rc, out = await run(command, cwd=cwd_of(update.effective_chat.id), shell=True)
    await send_long(update.effective_chat, "exit {}\n{}".format(rc, out[-30000:]), "shell-output")


# ------------------------------------------------------------------ handlers: terminal (tmux)
# Once the last terminal is closed it stays closed. Only /term and /term new (and their buttons) open one.
NO_TERMINAL = "No terminal is open. Send /term to open one."


async def tmux_is_open():
    try:
        rc, _ = await run([TMUX, "has-session", "-t", TMUX_SESSION], timeout=10)
    except FileNotFoundError:
        return False
    return rc == 0


async def tmux_ensure(cwd):
    rc, _ = await run([TMUX, "has-session", "-t", TMUX_SESSION], timeout=10)
    if rc != 0:
        await run([TMUX, "new-session", "-d", "-s", TMUX_SESSION, "-x", "120", "-y", "40", "-c", cwd] + await vite_env(), timeout=10)
        return True
    return False


async def tmux_view(chat, lines=45):
    rc, out = await run([TMUX, "capture-pane", "-p", "-J", "-t", TMUX_SESSION, "-S", "-{}".format(lines)], timeout=10)
    if rc != 0:
        await chat.send_message(NO_TERMINAL)
        return
    await send_pre(chat, "\n".join(l.rstrip() for l in out.splitlines()).strip("\n"))


async def show_terminal(chat, what="", lines=45):
    """Send the shared terminal to the owner. what: "" as it is, "new", "next" or "list". The last two never open one."""
    if what in ("next", "list") and not await tmux_is_open():
        await chat.send_message("0 terminals open. Send /term to open one." if what == "list" else NO_TERMINAL)
        return
    cwd = cwd_of(chat.id)
    try:
        created = await tmux_ensure(cwd)
    except FileNotFoundError:
        await chat.send_message("❌ The terminal needs tmux. On the Mac, open the Setup guide from Mac Ctrl's gear menu and do \"Add the screen and terminal tools\". Or run: brew install tmux")
        return
    target = TMUX_SESSION + ":"  # the colon means "in this session"
    if what == "new" and not created:
        rc, out = await run([TMUX, "new-window", "-t", target, "-c", cwd] + await vite_env(), timeout=10)
        if rc != 0:
            await chat.send_message("Couldn't open a new terminal: " + out.strip()[:300])
            return
        created = True
    if what == "next":
        await run([TMUX, "next-window", "-t", target], timeout=10)
    if created:
        await asyncio.sleep(1)
    rc, out = await run([TMUX, "list-windows", "-t", target, "-F",
                         "#{window_index}  #{window_name}  #{b:pane_current_path}#{?window_active,  <- showing,}"], timeout=10)
    if what == "list":
        await send_pre(chat, out.strip())
        return
    if what:
        await chat.send_message(("New terminal. " if what == "new" else "") + "Now showing: " + next(
            (l.replace("<- showing", "").strip() for l in out.splitlines() if l.endswith("<- showing")), "?"))
    await tmux_view(chat, lines)


async def tmux_windows():
    """The shared terminals, as dicts. key stays the same for one terminal and is never used for another."""
    rc, out = await run([TMUX, "list-windows", "-t", TMUX_SESSION + ":", "-F",
                         "#{window_index}\t#{window_active}\t#{window_id}.#{pane_pid}\t#{window_panes}\t#{pane_current_command}\t#{b:pane_current_path}"],
                        timeout=10)
    rows = [l.split("\t") for l in out.splitlines() if l.count("\t") == 5] if rc == 0 else []
    return [dict(zip(("index", "active", "key", "panes", "program", "folder"), r)) for r in rows]


async def close_terminal(chat, number=""):
    """Close the terminal that is showing, or the one with this number. Asks first if something is running in it."""
    try:
        wins = await tmux_windows()
    except FileNotFoundError:
        wins = []
    if not wins:
        await chat.send_message(NO_TERMINAL)
        return
    w = next((w for w in wins if (w["index"] == number if number else w["active"] == "1")), None)
    if not w:
        await chat.send_message("There is no terminal {}. Send /term list to see them.".format(number))
        return
    rc, _ = await run(["pgrep", "-P", w["key"].split(".")[1]], timeout=5)
    idle = rc == 1 and w["panes"] == "1" and w["program"].lstrip("-") in ("zsh", "bash", "sh", "fish")
    if idle:
        await kill_terminal(chat, w["key"])
        return
    await chat.send_message(
        "Terminal {} is running {} in {}. Closing it stops that.".format(w["index"], w["program"], w["folder"]),
        reply_markup=InlineKeyboardMarkup([[InlineKeyboardButton("❌ Close it", callback_data="do:kill:" + w["key"]),
                                            InlineKeyboardButton("Keep it", callback_data="do:keep")]]))


async def kill_terminal(chat, key):
    w = next((w for w in await tmux_windows() if w["key"] == key), None)
    if not w:
        await chat.send_message("That terminal is already closed.")
        return
    rc, out = await run([TMUX, "kill-window", "-t", key.split(".")[0]], timeout=10)
    if rc != 0:
        await chat.send_message("Couldn't close it: " + out.strip()[:300])
        return
    left = await tmux_windows()
    showing = next((x for x in left if x["active"] == "1"), None)
    await chat.send_message("Closed terminal {} ({}). ".format(w["index"], w["folder"]) + (
        "Now showing: {}  {}  {}".format(showing["index"], showing["program"], showing["folder"]) if showing
        else "That was the last one. Send /term when you want a new one."))


async def cmd_term(update, ctx):
    word = ctx.args[0].lower() if ctx.args else ""
    if word == "close":
        number = ctx.args[1] if len(ctx.args) > 1 else ""
        if number and not number.isdigit():
            await update.effective_chat.send_message("Use /term close, or /term close 1 with a number from /term list.")
            return
        await close_terminal(update.effective_chat, number)
        return
    if word and not word.isdigit() and word not in ("new", "next", "list"):
        await update.effective_chat.send_message(
            "Use /term, /term new, /term next, /term list, /term close, or /term 100 for more lines.")
        return
    if word.isdigit():
        await show_terminal(update.effective_chat, lines=int(word))
    else:
        await show_terminal(update.effective_chat, word)


async def cmd_t(update, ctx):
    text = arg_text(update)
    chat = update.effective_chat
    if not await tmux_is_open():
        await chat.send_message(NO_TERMINAL)
        return
    if text:
        await run([TMUX, "send-keys", "-t", TMUX_SESSION, "-l", text], timeout=10)
    await run([TMUX, "send-keys", "-t", TMUX_SESSION, "Enter"], timeout=10)
    await asyncio.sleep(TERM_WAIT)
    await tmux_view(chat)


async def cmd_tk(update, ctx):
    keys = ctx.args or ["Enter"]
    if not await tmux_is_open():
        await update.effective_chat.send_message(NO_TERMINAL)
        return
    await run([TMUX, "send-keys", "-t", TMUX_SESSION] + keys, timeout=10)
    await asyncio.sleep(1.5)
    await tmux_view(update.effective_chat)


# ------------------------------------------------------------------ handlers: screen & input
async def send_screen(chat, grid=False):
    path = os.path.join(tempfile.gettempdir(), "tg-agent-shot.png")
    rc, out = await run(["screencapture", "-x", "-m", path], timeout=20)
    if rc != 0 or not os.path.exists(path):
        await chat.send_message("❌ Screenshot failed. Give the agent's Python Screen Recording permission "
                                "(System Settings → Privacy & Security → Screen & System Audio Recording).")
        return False
    data, w, h = compress(path, grid)
    os.remove(path)
    LAST_SHOT["w"] = w
    cap = "{}×{} · {} KB".format(w, h, len(data) // 1024)
    if grid:
        cap += " · /click x y uses these numbers"
    await chat.send_photo(photo=io.BytesIO(data), caption=cap)
    return True


async def cmd_shot(update, ctx):
    grid = bool(ctx.args) and ctx.args[0].lower() == "grid"
    await send_screen(update.effective_chat, grid=grid)


async def cmd_grid(update, ctx):  # hidden alias for /shot grid
    await send_screen(update.effective_chat, grid=True)


async def to_points(x, y):
    pts_w = await screen_points_width()
    img_w = LAST_SHOT["w"] or SHOT_MAX_PX
    scale = (pts_w / img_w) if pts_w else 1.0
    return int(x * scale), int(y * scale)


async def control_blocked(*where):
    """Why macOS would ignore a click at x, y or typing in the front app, or None. With macOS 27.3 people can choose
    which apps Mac Ctrl may control. If the app can't tell, carry on: macOS decides."""
    try:
        rc, out = await run([MAC_APP + "/Contents/MacOS/Mac Ctrl", "--can-control"]
                            + [str(w) for w in where or ("front",)], timeout=10)
        answer = json.loads(out.strip().splitlines()[-1])
        if rc == 0 and answer["allowed"] is False:
            return ("Mac Ctrl may not click or type in {}. To allow it, on the Mac: System Settings → Privacy & Security → "
                    "System & App Protection Override → the info button next to Mac Ctrl.").format(answer["app"])
    except (OSError, ValueError, IndexError, KeyError, TypeError):
        pass
    return None


async def show_cursor(kind, *where):
    """Mac Ctrl shows the agent's cursor there first (see Cursor.swift). Only for show, so failing doesn't matter."""
    try:
        await run([MAC_APP + "/Contents/MacOS/Mac Ctrl", "--cursor", kind] + [str(w) for w in where], timeout=3)
    except OSError:
        pass


async def cliclick(chat, args):
    m = re.match(r"[dr]?c:(\d+),(\d+)$", args[0])
    blocked = await control_blocked(*(m.groups() if m else ()))
    if blocked:
        await chat.send_message("❌ " + blocked)
        return False
    await show_cursor(*(({"d": "double", "r": "right"}.get(args[0][0], "click"),) + m.groups() if m else ("type" if args[0].startswith("t:") else "key",)))
    try:
        rc, out = await run([CLICLICK] + args + ["w:300"], timeout=20)  # without the wait it quits before keys like Return arrive
    except FileNotFoundError:
        await chat.send_message("❌ Clicking and typing needs cliclick. On the Mac, open the Setup guide from Mac Ctrl's gear menu and do \"Add the screen and terminal tools\". Or run: brew install cliclick")
        return False
    if rc != 0:
        out = out.strip() or "cliclick failed"
        if "Invalid key" in out:  # wrong key name: short hint instead of cliclick's full key list
            await chat.send_message("❌ " + out.splitlines()[0] + "\nTry: return esc tab space delete up down "
                                    "left right home end pgup pgdn f1-f12, or combos like cmd+t")
        else:
            await chat.send_message("❌ " + out + "\nGive the agent's Python Accessibility permission.")
        return False
    return True


async def _click(update, ctx, action):
    chat = update.effective_chat
    try:
        x, y = int(ctx.args[0]), int(ctx.args[1])
    except (IndexError, ValueError):
        await chat.send_message("Usage: /click x y [2 or r]  (numbers from /shot grid; 2 = double click, r = right click)")
        return
    px, py = await to_points(x, y)
    if await cliclick(chat, ["{}:{},{}".format(action, px, py)]) and AUTO_SHOT:
        await asyncio.sleep(0.8)
        await send_screen(chat)


async def cmd_click(update, ctx):
    how = ctx.args[2].lower() if len(ctx.args or []) > 2 else ""
    await _click(update, ctx, "dc" if how in ("2", "d", "double") else "rc" if how in ("r", "right") else "c")


async def cmd_dclick(update, ctx):  # hidden alias for /click x y 2
    await _click(update, ctx, "dc")


async def cmd_type(update, ctx):
    text = arg_text(update)
    if text and await cliclick(update.effective_chat, ["t:" + text]) and AUTO_SHOT:
        await asyncio.sleep(0.5)
        await send_screen(update.effective_chat)


KEY_ALIASES = {
    "enter": "return", "escape": "esc", "backspace": "delete", "del": "fwd-delete",
    "up": "arrow-up", "down": "arrow-down", "left": "arrow-left", "right": "arrow-right",
    "pgup": "page-up", "pgdn": "page-down", "pageup": "page-up", "pagedown": "page-down",
}
MODS = {"cmd", "ctrl", "alt", "shift", "fn"}


async def cmd_key(update, ctx):
    combo = (ctx.args[0] if ctx.args else "").lower()
    if not combo:
        await update.effective_chat.send_message("Usage: /key return | esc | tab | cmd+t | cmd+shift+4 | down")
        return
    if await cliclick(update.effective_chat, key_args(combo)) and AUTO_SHOT:
        await asyncio.sleep(0.8)
        await send_screen(update.effective_chat)


def key_args(combo):
    """cmd+t -> cliclick arguments"""
    parts = combo.lower().replace("option", "alt").split("+")
    mods = [p for p in parts[:-1] if p in MODS]
    key = KEY_ALIASES.get(parts[-1], parts[-1])
    args = ["kd:" + ",".join(mods)] if mods else []
    args.append(("t:" + key) if len(key) == 1 else ("kp:" + key))
    if mods:
        args.append("ku:" + ",".join(mods))
    return args


async def cmd_open(update, ctx):
    target = arg_text(update).strip()
    chat = update.effective_chat
    if not target:
        await chat.send_message("Usage: /open github.com  or  /open Safari")
        return
    if "://" in target or ("." in target.split("/")[0] and " " not in target) or target.startswith("localhost"):
        url = target if "://" in target else ("http://" if target.startswith("localhost") else "https://") + target
        rc, out = await run(["open", url], timeout=20)
    else:
        rc, out = await run(["open", "-a", target], timeout=20)
    if rc != 0:
        await chat.send_message("❌ " + out.strip())
        return
    await chat.send_message("🌐 Opened {}".format(target))
    if AUTO_SHOT:
        await asyncio.sleep(2.5)
        await send_screen(chat)


async def cmd_file(update, ctx):
    p = os.path.expanduser(arg_text(update).strip())
    if not os.path.isabs(p):
        p = os.path.join(cwd_of(update.effective_chat.id), p)
    if not os.path.isfile(p):
        await update.effective_chat.send_message("❌ Not a file: {}".format(p))
        return
    with open(p, "rb") as f:
        await update.effective_chat.send_document(document=f, filename=os.path.basename(p))


# ------------------------------------------------------------------ handlers: simulator
async def cmd_sim(update, ctx):
    chat = update.effective_chat
    args = ctx.args or []
    sub = args[0].lower() if args else ""
    rest = arg_text(update).split(None, 1)[1] if len(args) > 1 else ""

    if sub == "":
        rc, out = await run(["xcrun", "simctl", "list", "devices", "booted"], timeout=30)
        booted = [l.strip() for l in out.splitlines() if "(Booted)" in l]
        await send_pre(chat, "\n".join(booted) or "No simulator booted. /sim list, then /sim boot <name>")
    elif sub == "list":
        rc, out = await run(["xcrun", "simctl", "list", "devices", "available"], timeout=30)
        keep = [l for l in out.splitlines() if l.startswith("--") or "iPhone" in l or "iPad" in l]
        await send_pre(chat, "\n".join(keep))
    elif sub == "boot":
        rc, out = await run(["xcrun", "simctl", "boot", rest], timeout=120)
        await run(["open", "-a", "Simulator"], timeout=20)
        await chat.send_message(("📱 Booted " + rest) if rc == 0 else ("❌ " + out.strip()))
    elif sub in ("shot", "screenshot"):
        path = os.path.join(tempfile.gettempdir(), "tg-agent-sim.png")
        rc, out = await run(["xcrun", "simctl", "io", "booted", "screenshot", path], timeout=30)
        if rc != 0:
            await chat.send_message("❌ " + out.strip())
            return
        data, w, h = compress(path)
        os.remove(path)
        await chat.send_photo(photo=io.BytesIO(data), caption="Simulator · {} KB".format(len(data) // 1024))
    elif sub in ("url", "open"):
        rc, out = await run(["xcrun", "simctl", "openurl", "booted", rest], timeout=30)
        await chat.send_message("🔗 Opened" if rc == 0 else "❌ " + out.strip())
    elif sub == "launch":
        rc, out = await run(["xcrun", "simctl", "launch", "booted", rest], timeout=60)
        await chat.send_message(("🚀 " + out.strip()) if rc == 0 else "❌ " + out.strip())
    elif sub in ("dark", "light"):
        rc, out = await run(["xcrun", "simctl", "ui", "booted", "appearance", sub], timeout=30)
        await chat.send_message("🎨 " + sub if rc == 0 else "❌ " + out.strip())
    else:
        await chat.send_message("Usage: /sim | list | boot <name> | shot | url <url> | launch <bundle> | dark | light")


# ------------------------------------------------------------------ main
# The short menu. The other commands still work when typed (see HELP_ALL).
COMMANDS = [
    ("menu", "Tap buttons for common things"), ("mac", "Mac Ctrl link and sign-in code"),
    ("shot", "Screenshot"), ("term", "See the terminal (new, next, list, close)"), ("stop", "Stop what I'm doing"),
    ("tasks", "Saved tasks: run, pause, delete"), ("allowed", "What runs without asking"),
    ("new", "Start a fresh conversation"), ("t", "Type in the terminal: /t npm run dev"),
    ("tk", "Press keys in the terminal: /tk C-c"), ("sh", "Run one command: /sh ls"),
    ("cd", "Switch folder: /cd Downloads"), ("status", "Current folder and terminal"),
    ("click", "Click on the screen: /click 400 300"), ("type", "Type on the screen: /type hello"),
    ("key", "Press a key: /key cmd+t"), ("open", "Open a website or app: /open Safari"),
    ("file", "Get a file: /file notes.txt"), ("sim", "iPhone simulator"), ("help", "What you can ask"),
]


async def post_init(app):
    RUNNING.add(asyncio.create_task(watch_tasks(app.bot)))
    app.bot_data["talk"] = await open_talk(app.bot)
    await app.bot.set_my_commands([BotCommand(c, d) for c, d in COMMANDS])


async def post_stop(app):
    for t in RUNNING:
        t.cancel()


async def on_error(update, ctx):
    print("error:", repr(ctx.error), flush=True)
    try:
        if isinstance(update, Update) and update.effective_chat:
            await update.effective_chat.send_message("❌ {}: {}".format(type(ctx.error).__name__, ctx.error))
    except Exception:
        pass


def main():
    app = (Application.builder().token(TOKEN).post_init(post_init).post_stop(post_stop).concurrent_updates(True)
           .connect_timeout(30).read_timeout(60).write_timeout(120).pool_timeout(30)
           .get_updates_read_timeout(60).build())
    owner = filters.User(user_id=OWNER)
    handlers = {
        "menu": cmd_menu, "mac": cmd_mac, "help": cmd_help, "start": cmd_help, "status": cmd_status, "stop": cmd_stop, "new": cmd_new,
        "cd": cmd_cd, "sh": cmd_sh, "term": cmd_term, "tv": cmd_term, "t": cmd_t, "tk": cmd_tk,
        "shot": cmd_shot, "grid": cmd_grid, "click": cmd_click, "dclick": cmd_dclick, "type": cmd_type,
        "tasks": cmd_tasks, "allowed": cmd_allowed, "key": cmd_key, "open": cmd_open, "file": cmd_file, "sim": cmd_sim,
    }
    for name, fn in handlers.items():
        app.add_handler(CommandHandler(name, fn, filters=owner))
    app.add_handler(MessageHandler(owner & filters.TEXT & ~filters.COMMAND, on_text))
    app.add_handler(MessageHandler(owner & (filters.PHOTO | filters.Document.ALL | filters.VIDEO | filters.AUDIO), on_file))
    app.add_handler(MessageHandler(owner & filters.VOICE, on_voice))
    app.add_handler(CallbackQueryHandler(on_menu_button, pattern="^do:"))
    app.add_handler(CallbackQueryHandler(on_stop_button, pattern="^stop:"))
    app.add_handler(CallbackQueryHandler(on_task_button, pattern="^task:"))
    app.add_handler(CallbackQueryHandler(on_unallow_button, pattern="^unallow:"))
    app.add_handler(CallbackQueryHandler(on_button))
    app.add_error_handler(on_error)
    print("tg-agent starting; owner={} dir={}".format(OWNER, DEFAULT_DIR), flush=True)
    # drop_pending_updates: commands sent while the Mac was offline are NOT replayed later
    app.run_polling(drop_pending_updates=True, allowed_updates=Update.ALL_TYPES)


if __name__ == "__main__":
    main()
