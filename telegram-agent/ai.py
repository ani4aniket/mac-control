"""
The other AIs that can take Claude's place in chat.py: ChatGPT, Gemini, Ollama on this Mac, or any service that speaks
OpenAI's "chat completions". They get the same instructions and answer with the same single action. What is carried out,
and what needs the owner's OK, is decided in chat.py and bot.py and is the same for all of them.
"""
import base64
import ipaddress
import json
import os
import re
import secrets
from pathlib import Path
from urllib.parse import urlsplit

import httpx
from dotenv import dotenv_values

# Each service has its own key and model, so choosing another one can never send a key to the wrong company.
SERVICES = {
    "openai": {"name": "ChatGPT", "url": "https://api.openai.com/v1", "key": "OPENAI_API_KEY", "model": "OPENAI_MODEL", "default": "gpt-6.2-sol"},
    "gemini": {"name": "Gemini", "url": "https://generativelanguage.googleapis.com/v1beta/openai", "key": "GEMINI_API_KEY",
               "model": "GEMINI_MODEL", "default": "gemini-helium"},
    "ollama": {"name": "Ollama", "url": "http://127.0.0.1:11434", "key": None, "model": "OLLAMA_MODEL", "default": ""},
    "other": {"name": "The other AI", "url": None, "key": "OTHER_AI_API_KEY", "model": "OTHER_AI_MODEL", "default": ""},
}
KEYS = [s["key"] for s in SERVICES.values() if s["key"]]
for _k in KEYS:
    os.environ.pop(_k, None)  # commands the bot runs never inherit them; they are read from the settings file when needed

HISTORY = 120_000        # characters of the conversation sent along; the oldest go first
OLLAMA_CONTEXT = 16_384  # tokens. Its usual 4096 would cut off the instructions
OLLAMA_HISTORY = 24_000


class AIError(Exception):
    pass


def settings():
    """Read for every message, so a change applies without a restart."""
    return dotenv_values(Path(__file__).with_name(".env"))


def chosen(conf=None):
    """"claude", or one of SERVICES."""
    p = ((conf or settings()).get("AI_PROVIDER") or "claude").strip().lower()
    return p if p in SERVICES else "claude"


def saved_keys():
    conf = settings()
    return [conf.get(k) for k in KEYS if conf.get(k)]


def address(raw):
    """The address of another service. Encrypted, unless it is on this Mac or the home network."""
    url = (raw or "").strip().rstrip("/")
    url = url[:-len("/chat/completions")] if url.endswith("/chat/completions") else url
    try:
        parts = urlsplit(url)
        host = parts.hostname or ""
        parts.port
    except ValueError:
        host, parts = "", None
    if not host or parts.scheme not in ("http", "https") or parts.username or parts.query:
        raise AIError("The address of your AI service isn't right. It looks like https://example.com/v1.")
    if parts.scheme == "http":
        try:
            near = ipaddress.ip_address(host).is_private
        except ValueError:
            near = host == "localhost" or host.endswith(".local")
        if not near:
            raise AIError("The address of your AI service has to start with https://, or your key and messages could be read on the way.")
    return url


class Talk:
    """One conversation. These services remember nothing, so it is kept here and sent along each time."""
    def __init__(self, provider):
        self.id, self.provider, self.turns = "{}:{}".format(provider, secrets.token_hex(8)), provider, []


TALK = None
PLAIN = {}  # (address, model) -> how much of "answer in this form" it understands: "schema", "json" or "none"


def in_budget(turns, limit):
    """The newest turns that fit, starting with one from the user."""
    kept, size = [], 0
    for t in reversed(turns):
        size += len(t["text"])
        if kept and size > limit:
            break
        kept.insert(0, t)
    while len(kept) > 1 and kept[0]["role"] != "user":
        kept.pop(0)
    return kept


def find_step(text, actions):
    """The action in an answer. Some models wrap it in a code block or put words around it."""
    if not isinstance(text, str):
        return None
    text = re.sub(r"<think>.*?</think>", "", text, flags=re.S)
    for m in re.finditer(r"\{", text):
        try:
            step, _ = json.JSONDecoder().raw_decode(text[m.start():])
        except ValueError:
            continue
        if isinstance(step, dict) and step.get("action") in actions:
            return {k: "" if step.get(k) is None else str(step[k]) for k in ("action", "arg", "message")}
    return None


def problem(name, provider, code, body):
    try:
        e = json.loads(body)
        e = e[0] if isinstance(e, list) and e else e
        said = e.get("error", e) if isinstance(e, dict) else ""
        said = said.get("message", "") if isinstance(said, dict) else said
    except (ValueError, AttributeError):
        said = ""
    said = re.sub(r"\S*(sk-|AIza)\S*", "[key]", str(said))[:250]
    if code in (401, 403) or (code == 400 and "api key" in said.lower()):
        return "{} didn't accept the key. Put in a new one: Setup guide on the Mac, or the bot's Settings in the dashboard.".format(name)
    if code == 402 or "quota" in said.lower() or "billing" in said.lower() or "credit" in said.lower():
        return "{} says the account has no credit or has reached its limit. {}".format(name, said).strip()
    if code == 429:
        return "{} is getting too many requests right now. Wait a minute and try again.".format(name)
    if code == 404:
        return ("Ollama doesn't have that model on this Mac. Choose another one in the Setup guide." if provider == "ollama"
                else "{} doesn't have the model you chose. Choose another one in the bot's Settings in the dashboard.".format(name))
    return "{} had a problem ({}). {}".format(name, code, said).strip()


def request(provider, url, model, system, schema, turns, form):
    """(address, body) for one question."""
    if provider == "ollama":  # its own way of asking, because only that one sets how much it can remember
        messages = [{"role": "system", "content": system}]
        for t in turns:
            m = {"role": t["role"], "content": t["text"]}
            if t.get("image"):
                m["images"] = [t["image"]]
            messages.append(m)
        body = {"model": model, "messages": messages, "stream": False, "keep_alive": "10m", "options": {"num_ctx": OLLAMA_CONTEXT, "temperature": 0}}
        if form != "none":
            body["format"] = schema if form == "schema" else "json"
        return url + "/api/chat", body
    messages = [{"role": "system", "content": system}]
    for t in turns:
        content = t["text"]
        if t.get("image"):
            content = [{"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + t["image"]}}, {"type": "text", "text": t["text"]}]
        messages.append({"role": t["role"], "content": content})
    body = {"model": model, "messages": messages}
    if form == "schema":
        body["response_format"] = {"type": "json_schema", "json_schema": {"name": "step", "strict": True, "schema": schema}}
    elif form == "json":
        body["response_format"] = {"type": "json_object"}
    return url + "/chat/completions", body


def said_by(provider, data):
    if provider == "ollama":
        return (data.get("message") or {}).get("content")
    m = ((data.get("choices") or [{}])[0] or {}).get("message") or {}
    if m.get("refusal"):
        raise AIError("It won't do that: " + str(m["refusal"])[:300])
    c = m.get("content")
    return "".join(p.get("text", "") for p in c if isinstance(p, dict)) if isinstance(c, list) else c


async def ask(prompt, session, image, system, schema, timeout):
    """One turn. Returns (step dict, session id), like chat.ask."""
    global TALK
    conf = settings()
    provider = chosen(conf)
    s = SERVICES[provider]
    name, key = s["name"], (conf.get(s["key"]) or "").strip() if s["key"] else ""
    model = (conf.get(s["model"]) or s["default"]).strip()
    url = s["url"] or address(conf.get("OTHER_AI_ADDRESS"))
    if s["key"] and not key and provider != "other":
        raise AIError("{} needs a key first. Open the Setup guide on the Mac, then Ask in plain words. Everything else works without it: /help".format(name))
    if not model:
        raise AIError("No model is chosen for {} yet. Open the Setup guide on the Mac, then Ask in plain words.".format("Ollama" if provider == "ollama" else "your AI service"))
    talk = TALK if TALK and session == TALK.id and TALK.provider == provider else Talk(provider)
    turns = [dict(t, image=None) for t in talk.turns]  # only the newest picture counts, and pictures are costly
    turns.append({"role": "user", "text": prompt, "image": base64.b64encode(image).decode() if image else None})
    actions = schema["properties"]["action"]["enum"]
    system += ("\n\nAnswer with one JSON object and nothing else: {\"action\": …, \"arg\": …, \"message\": …}. All three are text. action is one of: "
               + ", ".join(actions) + ".")
    limit = OLLAMA_HISTORY if provider == "ollama" else HISTORY
    headers = {"Authorization": "Bearer " + key} if key else {}
    form, extra, again = PLAIN.get((url, model), "schema"), [], 0
    # Redirects aren't followed, so the key only ever goes to the address above.
    async with httpx.AsyncClient(timeout=httpx.Timeout(timeout, connect=10), headers=headers, follow_redirects=False) as web:
        while True:
            to, body = request(provider, url, model, system, schema, in_budget(turns, limit) + extra, form)
            try:
                r = await web.post(to, json=body)
            except httpx.TimeoutException:
                raise AIError("No answer from {} after {} s. {}".format(name, timeout, "A smaller model is faster." if provider == "ollama" else "Please try again."))
            except httpx.HTTPError:
                raise AIError("Ollama isn't running on the Mac. Open the Ollama app there." if provider == "ollama" else "{} can't be reached. Check the Mac's internet connection.".format(name))
            if r.status_code == 400 and form != "none" and re.search(r"response_format|json_schema|json_object|schema|format", r.text, re.I):
                form = "json" if form == "schema" else "none"
                continue
            if r.status_code == 400 and turns[-1]["image"] and re.search(r"image|vision|multimodal", r.text, re.I):
                turns[-1] = dict(turns[-1], image=None, text=turns[-1]["text"] + "\n(You can't see pictures. Use the numbered list from look.)")
                continue
            if r.status_code >= 500 and not again:
                again = 1
                continue
            if r.status_code != 200:
                raise AIError(problem(name, provider, r.status_code, r.text))
            try:
                text = said_by(provider, r.json())
            except (ValueError, AttributeError, IndexError):
                text = None
            step = find_step(text, actions)
            if step:
                break
            if extra:
                raise AIError("{} gave an answer I couldn't use. Try rewording it, or choose a stronger model.".format(name))
            extra = [{"role": "assistant", "text": (text or "(empty)")[:2000]},
                     {"role": "user", "text": "That wasn't a valid answer. Answer again with only the JSON object, using one of the listed actions."}]
    PLAIN[(url, model)] = form
    talk.turns = [dict(t, image=None) for t in turns] + [{"role": "assistant", "text": json.dumps(step, ensure_ascii=False)}]
    TALK = talk
    return step, talk.id
