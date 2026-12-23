"""
What the AI is told about an app when it is in front: where things are that are hard to find. These come with Mac Ctrl.
The owner's own tips are in tips.json next to the settings: they say "remember that in Notes …" and approve it (/tips lists them).
A tip only helps to find things. What needs the owner's OK is decided in chat.py and doesn't change.
"""
MAX_TIPS, TIP_LENGTH = 60, 400
EVERYWHERE = "everywhere"

# By the app's bundle id. Keep each short. Notes was checked on macOS 27.3; the others are the usual menu names.
BUILT_IN = {
    "com.apple.Notes": [
        'The 3-dot (…) button above the list of notes is called "View Options": sort, view as gallery and, inside the Recently Deleted folder, "Delete All", which empties it in one go.',
        'The 3-dot (…) button above the open note is called "More": pin, lock, move or delete that one note.',
        "Recently Deleted is a folder at the end of the sidebar. It is hidden while it is empty.",
    ],
    "com.apple.finder": ['Empty the Trash in one go: menu Finder, then "Empty Trash…".'],
    "com.apple.mail": ['Empty the deleted mail in one go: menu Mailbox, then "Erase Deleted Items".'],
    "com.apple.Safari": ['Clear the history in one go: menu History, then "Clear History…".'],
}


def for_app(info, own):
    """The tips for the app in front, as text for the AI. own: the owner's, as [{"app", "text"}]."""
    name, bundle = (info.get("app") or "").lower(), info.get("bundle") or ""
    lines = [t["text"] for t in own if name and t["app"].lower() == name] + BUILT_IN.get(bundle, [])
    return "Good to know about {}:\n".format(info.get("app")) + "\n".join("- " + t for t in lines) if lines else ""


def menu_bar(info):
    """What is in the app's menus, so the AI knows without opening each one."""
    lines = ["- {}: {}".format(m["menu"], ", ".join(m["items"])) for m in info.get("bar") or [] if m.get("items")]
    text = "\n".join(lines)
    return "In its menus (click the menu's number first, then the item):\n" + text[:3500] if lines else ""


def learn(known, bundle, button, items):
    """Adds what a menu button turned out to contain. The names come from macOS, not from the AI. Returns whether it was new."""
    items = [i[:40] for i in items if i and i.isprintable()][:20]
    if not bundle or not button or not items:
        return False
    buttons = known.setdefault(bundle, {})
    have = buttons.get(button, [])
    now = (have + [i for i in items if i not in have])[-25:]  # a menu can differ from place to place, so keep both
    if now == have:
        return False
    buttons[button] = now
    while len(buttons) > 40:
        buttons.pop(next(iter(buttons)))
    while len(known) > 80:
        known.pop(next(iter(known)))
    return True


def general(own):
    lines = [t["text"] for t in own if t["app"].lower() == EVERYWHERE]
    return "The owner asked you to remember:\n" + "\n".join("- " + t for t in lines) + "\n" if lines else ""


def parse(arg):
    """"Notes | Delete All is in the 3-dot menu" as {"app", "text"}. Raises ValueError with the reason."""
    app, bar, text = arg.partition("|")
    app, text = " ".join(app.split()), " ".join(text.split())
    if not bar or not app or not text:
        raise ValueError('arg must look like "Notes | what to remember", or "everywhere | what to remember"')
    if len(app) > 60 or len(text) > TIP_LENGTH:
        raise ValueError("that is too long. Keep it under {} characters.".format(TIP_LENGTH))
    return {"app": app, "text": text}
