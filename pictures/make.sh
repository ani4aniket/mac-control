#!/bin/zsh
# Takes every picture of the app again: website, setup page and readme. Run it after changing how anything looks.
#   pictures/make.sh                    uses the app's current name
#   NAME="Other name" pictures/make.sh  shows another name in the pictures, without changing the app
# Needs Google Chrome, Xcode's command line tools and the Telegram agent's Python (for Pillow).
set -euo pipefail
HERE="${0:A:h}"; ROOT="${HERE:h}"; IMG="$ROOT/docs/images"; PY="$HOME/.tg-agent/venv/bin/python"
T="$(mktemp -d)"; SERVER=""; trap '[[ -n "$SERVER" ]] && kill $SERVER 2>/dev/null; true' EXIT
NOW="$(/usr/libexec/PlistBuddy -c 'Print CFBundleName' "$ROOT/mac-app/Info.plist")"; NAME="${NAME:-$NOW}"

# Work on a copy, so another name never reaches the real files.
rsync -a --exclude build --exclude .DS_Store "$ROOT/mac-app" "$T/"; rsync -a "$ROOT/mac-control/static" "$T/"
if [[ "$NAME" != "$NOW" ]]; then
  grep -rlIF "$NOW" "$T/mac-app/Sources" "$T/static" | while read -r f; do OLD="$NOW" NEW="$NAME" perl -pi -e 's/\Q$ENV{OLD}\E/$ENV{NEW}/g' "$f"; done
fi

echo ">> Icon"
"$PY" "$T/mac-app/make_icon.py" "$T/icon"
cp "$T/icon/icon-rounded.png" "$IMG/icon.png"; cp "$T/icon/logo.png" "$IMG/logo.png"; cp "$T"/icon/{icon-180,icon-192,icon-512,logo}.png "$ROOT/mac-control/static/icons/"; cp "$T"/icon/{icon-180,icon-192,icon-512,logo}.png "$T/static/icons/"

echo ">> Mac app, light and dark"
export MC_ICON="$T/icon/icon-rounded.png"
"$T/mac-app/build.sh" --preview "$T/light" >/dev/null 2>&1; MC_DARK=1 "$T/mac-app/build.sh" --preview "$T/dark" >/dev/null 2>&1

echo ">> Dashboard"
shoot() { "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome" --headless=new --user-data-dir="$T/chrome" --no-first-run --hide-scrollbars --allow-file-access-from-files --virtual-time-budget=4000 "$@" >/dev/null 2>&1; }
serve() { P=$((20000 + RANDOM)); env STATIC="$T/static" P=$P "$@" python3 "$HERE/demo.py" >/dev/null 2>&1 & SERVER=$!; sleep 1; }
serve DARK=1 TOP=62px BOT=34px   # an iPhone 18 Pro's screen: 402 x 874 points, with its safe areas
for t in home screen control term servers; do shoot --window-size=600,960 --force-device-scale-factor=2 --screenshot="$T/p-$t.png" "http://127.0.0.1:$P/frame?$t"; done
kill $SERVER; serve
shoot --window-size=1280,800 --force-device-scale-factor=2 --screenshot="$T/d-light.png" "http://127.0.0.1:$P/?tab=home"
kill $SERVER; serve DARK=1
shoot --window-size=1280,800 --force-device-scale-factor=2 --screenshot="$T/d-dark.png" "http://127.0.0.1:$P/?tab=home"
kill $SERVER; SERVER=""

echo ">> Saving"
cat > "$T/save.py" <<'P'
import glob, io, os, sys
from PIL import Image, ImageCms
t, img = sys.argv[1:]
def load(f):
    """The Mac draws in its screen's own colours; websites want the standard ones."""
    i = Image.open(f); icc = i.info.get("icc_profile"); i = i.convert("RGBA")
    if icc:
        a = i.getchannel("A")
        i = ImageCms.profileToProfile(i.convert("RGB"), ImageCms.ImageCmsProfile(io.BytesIO(icc)), ImageCms.createProfile("sRGB")); i.putalpha(a)
    i.info.clear(); return i
for look, end in (("light", ""), ("dark", "-dark")):
    for f, name in (("01-ready-" + look, "panel"), ("03-apps-" + look, "web-apps"), ("g7-homebrew", "setup-guide")):
        load(f"{t}/{look}/{f}.png").save(f"{img}/{name}{end}.png", optimize=True)
    os.makedirs(f"{img}/steps/dark", exist_ok=True)
    for f in glob.glob(f"{t}/{look}/step-*.png"):
        name = os.path.basename(f)[5:]
        if name != "claude-token-saved.png": load(f).convert("RGB").save(f"{img}/steps/{'dark/' if end else ''}{name}", optimize=True)
    Image.open(f"{t}/d-{look}.png").convert("RGB").resize((1920, 1200), Image.LANCZOS).save(f"{img}/dashboard{end}.png", optimize=True)
for tab, name in (("term", "terminal"), ("screen", "screen"), ("control", "screen-control"), ("servers", "web-apps"), ("home", "home")):
    i = Image.open(f"{t}/p-{tab}.png").convert("RGB").crop((0, 0, 804, 1748)); i.save(f"{t}/{tab}.png")
    i.resize((660, 1435), Image.LANCZOS).save(f"{img}/landing/{name}.webp", quality=78, method=6)
P
"$PY" "$T/save.py" "$T" "$IMG"
cp "$IMG/icon.png" "$T/icon.png"; NEW="$NAME" perl -pe 's/APP_NAME/$ENV{NEW}/g' "$HERE/social.html" > "$T/social.html"
shoot --window-size=1280,640 --force-device-scale-factor=1 --screenshot="$T/social.png" "file://$T/social.html"
cp "$T/social.png" "$IMG/landing/social.png"
echo ">> Done. Pictures of $NAME are in docs/images"
