"""
Workflows: something the owner did once on the Mac while it was recorded, to run again from Telegram. No AI is needed.
Steps are kept by name ("click Delete All in Notes"), not only by place, so they still work after a window has moved.
Kept in workflows.json next to the settings. What needs the owner's OK is decided in chat.py, for these steps like for any other.
"""
import re

MAX_WORKFLOWS, MAX_STEPS, MAX_MINUTES, NAME_LENGTH = 50, 150, 15, 40
FIELDS = {"AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"}
ROWS = {"AXRow", "AXCell"}
LAUNCHERS = {"com.apple.Spotlight", "com.apple.dock"}
NEAR = 60  # points: with several things of one name, the right one is about where it was
# Dragging one of these is moving a window, scrolling or selecting text: not worth repeating
NOT_DRAGGED = FIELDS | {"", "AXWindow", "AXToolbar", "AXGroup", "AXScrollBar", "AXScrollArea", "AXValueIndicator", "AXSplitter", "AXSplitGroup", "AXStaticText",
                        "AXWebArea", "AXTabGroup", "AXHeading", "AXLayoutArea"}


def clean(events, blocked):
    """Turns what was recorded into steps. blocked(app and bundle) says which apps to leave out, such as password managers."""
    steps, app, launch = [], None, []   # launch: steps that only served to switch to another app

    def go_to(e):
        nonlocal app
        if e.get("regular") and e.get("bundle") and e["bundle"] != app:
            if app is None or not (steps and steps[-1]["do"] == "open" and steps[-1].get("bundle") == e["bundle"]):
                steps.append({"do": "open", "app": e["app"], "bundle": e["bundle"]})
            app = e["bundle"]
            return True
        return False

    for e in events:
        do = e.get("do")
        if do == "ready" or blocked(e.get("bundle", "") + " " + e.get("app", "")):
            continue
        if do == "end":
            if launch or e.get("bundle") != app:
                if not go_to(e):
                    steps += launch
                launch = []
            break
        switching = e.get("bundle") in LAUNCHERS or do == "key" and e["key"] in ("cmd+tab", "cmd+shift+tab", "cmd+space")
        if e.get("role") == "AXDockItem" and e.get("path", "").endswith(".app"):
            launch = [{"do": "open", "app": (e["names"] or ["?"])[0], "path": e["path"]}]
            continue
        if switching or launch and launch[0].get("key") == "cmd+space" and do in ("type", "key") and e.get("bundle") == app:
            launch.append(e)
            continue
        if launch:
            if e.get("bundle") == app or not e.get("regular"):
                steps += launch  # it didn't lead to another app, so it was a step of its own
            launch = []
        go_to(e)
        if do == "click" and e.get("count", 1) > 1:
            if e["count"] == 2 and steps and steps[-1]["do"] == "click":
                before = steps.pop()
                steps.append(dict(e, do="double_click", pic=before.get("pic")))  # the first click's picture is from before it opened
            continue
        if do == "drag" and e.get("role", "") in NOT_DRAGGED:
            if e.get("role") in FIELDS:
                steps.append(dict(e, do="click"))
            continue
        if do == "key" and e["key"] == "return" and steps and steps[-1]["do"] == "password":
            continue  # the owner signs in themselves
        if e.get("secure"):  # a click in a password box
            do = "password"
        if do == "password":
            if not (steps and steps[-1]["do"] == "password"):
                steps.append({k: e.get(k) for k in ("app", "bundle", "regular")} | {"do": "password"})
            continue
        for name in e.get("inside") or []:  # open the menus it is in
            steps.append(dict(e, do="click", names=[name], role="AXMenuItem", inside=[]))
        steps.append(e)
    keep = ("do", "app", "bundle", "path", "regular", "role", "names", "x", "y", "wx", "wy", "text", "key", "lines", "to",
            "window", "page", "near", "pic")
    return [{k: v for k, v in s.items() if k in keep and v is not None} for s in steps]


def name_of(e):
    names = [n for n in e.get("names") or [] if n.strip()]
    text = re.sub(r"\s+", " ", names[0]).strip() if names else ""
    kind = "the text box" if e.get("role") in FIELDS else "the same place" + (" in " + e["app"] if e.get("app") else "")
    return "“{}”".format(text[:60] + ("…" if len(text) > 60 else "")) if text else kind


def where(s):
    """The window or page a step was in, for the owner and the AI."""
    place = s.get("page") or s.get("window") or ""
    return place if place != s.get("app") else ""


def for_ai(steps, first=1):
    """The steps with everything known about them. Names come from the screen, so they are quoted."""
    lines = []
    for n, s in enumerate(steps, first):
        about = [k + " " + repr(v) for k, v in (("app", s.get("app")), ("window", s.get("window")), ("page", s.get("page")), ("next to", ", ".join(s.get("near") or []))) if v and s["do"] != "open"]
        lines.append("{}. {}{}".format(n, words(s), " (" + "; ".join(about) + ")" if about else ""))
    return "\n".join(lines)


def words(s):
    """One step for the owner, in plain words."""
    do = s["do"]
    if do == "open":
        return "Open " + s["app"]
    if do in ("click", "double_click", "right_click"):
        return {"click": "Click ", "double_click": "Double-click ", "right_click": "Right-click "}[do] + name_of(s)
    if do == "type":
        return "Type “{}”".format(s["text"] if len(s["text"]) <= 80 else s["text"][:80] + "…")
    if do == "key":
        return {"cmd+v": "Paste what is copied then"}.get(s["key"], "Press " + s["key"])
    if do == "scroll":
        return "Scroll " + ("up" if s["lines"] > 0 else "down")
    if do == "drag":
        return "Drag {} to {}".format(name_of(s), name_of(s["to"]))
    return "Wait for you to type a password"


def listing(steps, limit=3000):
    text = "\n".join("{}. {}".format(n, words(s)) for n, s in enumerate(steps, 1))
    return text if len(text) <= limit else text[:limit] + "\n…"


def good_name(name, have):
    """The name, tidied. Raises ValueError with the reason."""
    name = " ".join(name.split()).strip(" .\"“”'")
    if not name or name.startswith("/") or not re.search(r"\w", name):
        raise ValueError("Choose a name with letters or numbers in it.")
    if len(name) > NAME_LENGTH:
        raise ValueError("That is too long. Keep it under {} characters.".format(NAME_LENGTH))
    if find_by_name(name, have):
        raise ValueError("You already have a workflow called “{}”. Choose another name.".format(name))
    return name


def plain(name):
    return re.sub(r"[^\w]+", " ", name.lower()).strip()


def find_by_name(name, have):
    return next((w for w in have if plain(w["name"]) == plain(name)), None)


def asked_for(text, have):
    """The workflow in "run morning report", "start my morning report workflow" or just its name."""
    said = plain(text)
    for w in have:
        if re.fullmatch(r"(?:(?:please )?(?:run|start|play|do|trigger) )?(?:my |the )?(?:workflow )?" + re.escape(plain(w["name"])) + r"(?: workflow)?(?: please)?", said):
            return w
    return None


def _same(names, digits=True):
    return {re.sub(r"\s+", " ", n if digits else re.sub(r"\d+", "#", n)).strip().lower()[:120] for n in names if n.strip()}


def expected(e, info):
    """Where it should be now, if the window has moved."""
    at = info.get("at")
    return (e["x"] - e["wx"] + at[0], e["y"] - e["wy"] + at[1]) if at and "wx" in e else (e["x"], e["y"])


def pick(e, items, info):
    """The number of the item on the screen that was recorded, or None if it isn't there or it isn't clear which it is."""
    role, (x, y) = e.get("role"), expected(e, info)
    alike = {n: i for n, i in items.items() if i["role"] == role or i["role"] in ROWS and role in ROWS or i["role"] in FIELDS and role in FIELDS}
    far = lambda i: ((i["x"] - x) ** 2 + (i["y"] - y) ** 2) ** 0.5
    for digits in (True, False):  # then without numbers, such as "4 notes"
        want = _same(e.get("names") or [], digits)
        score = {n: len(want & _same(i.get("names") or [], digits)) for n, i in alike.items()}
        best = max(score.values(), default=0)
        if best:
            found = sorted((n for n in score if score[n] == best), key=lambda n: far(alike[n]))
            places = {(alike[n]["x"], alike[n]["y"]) for n in found}
            return found[0] if len(places) == 1 or far(alike[found[0]]) < NEAR else None
    if role in FIELDS:
        found = sorted(alike, key=lambda n: far(alike[n]))
        if len(found) == 1 or found and far(alike[found[0]]) < NEAR:
            return found[0]
    return None


def rivals(e, items):
    """All items of that kind and name, when pick couldn't say which."""
    want = _same(e.get("names") or [])
    return [i for i in items.values() if i["role"] == e.get("role") and want & _same(i.get("names") or [])]


def best_near(e, nears):
    """Which of these surroundings is most like the recorded ones, or None when it isn't clear."""
    want = _same(e.get("near") or [], False)
    score = [len(want & _same(n, False)) for n in nears]
    best = max(score, default=0)
    return score.index(best) if best and score.count(best) == 1 else None


def nameless(e):
    """Clicked before its app had named it, or it has no name at all. Then its place in the window is all that is known."""
    return not _same(e.get("names") or []) and e.get("role") not in FIELDS


def same_spot(e, info):
    """Is the thing at the old place still the one recorded? For things that aren't in the list, such as pictures."""
    t = info.get("target") or {}
    if nameless(e):  # what is there now is judged by its own name, so something risky still asks
        return info.get("bundle") == e.get("bundle") and not t.get("secure")
    want, now = _same(e.get("names") or [], False), _same(t.get("names") or [], False)
    return info.get("bundle") == e.get("bundle") and t.get("role") == e.get("role") and (bool(want & now) or not want and not now)
