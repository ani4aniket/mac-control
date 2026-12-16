#!/bin/zsh
# Builds a disk image of "Mac Ctrl.app" to share.
#   ./build.sh                    build only: the disk image goes into build/
#   ./build.sh --install          build, then replace the copy in /Applications and open it
#   ./build.sh --preview <dir>    draw every state of the panel to PNG files
#
# Signing: uses the certificate that ./dev.sh --cert makes, so people keep their permissions when they update. Every
# release needs that same certificate: keep a copy of it. Without one the app is signed "ad hoc", and each build needs
# its permissions granted again. Either way, macOS blocks the first launch on other Macs until the person allows it.
# An Apple Developer account removes that too. Set these first:
#   SIGN_ID="Developer ID Application: Name (TEAMID)"
#   NOTARY_PROFILE=<name saved with: xcrun notarytool store-credentials>
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
BUILD="$HERE/build"
APP="$BUILD/Mac Ctrl.app"
DEST="/Applications/Mac Ctrl.app"
PY="$HOME/.tg-agent/venv/bin/python"   # has Pillow (installed with the Telegram agent)
CERT="Mac Ctrl Dev"
if [[ -z "${SIGN_ID:-}" ]]; then
  if security find-identity -p codesigning | grep -q "\"$CERT\""; then SIGN_ID="$CERT"; else SIGN_ID="-"; fi
fi
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$HERE/Info.plist")"
compile() { xcrun swiftc -O -swift-version 5 "$@" "$HERE"/Sources/*.swift; }

if [[ "${1:-}" == "--preview" ]]; then
  OUT="${2:?Give a folder for the pictures}"; mkdir -p "$OUT" "$BUILD"
  compile -D PREVIEW -target "$(uname -m)-apple-macos14.0" -o "$BUILD/preview"
  "$BUILD/preview" "$OUT"; rm -f "$BUILD/preview"
  echo ">> Pictures are in $OUT"; exit 0
fi

rm -rf "$BUILD"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/services"

echo ">> Compiling for Apple silicon and Intel"
for arch in arm64 x86_64; do compile -target $arch-apple-macos14.0 -o "$BUILD/mc-$arch"; done
lipo -create "$BUILD"/mc-{arm64,x86_64} -output "$APP/Contents/MacOS/Mac Ctrl"
rm "$BUILD"/mc-{arm64,x86_64}
cp "$HERE/Info.plist" "$APP/Contents/Info.plist"

echo ">> Adding the dashboard and Telegram agent"
# Never ship anyone's settings: only .env.example goes in.
rsync -a --exclude '.env' --exclude '.claude' --exclude '__pycache__' --exclude '.DS_Store' --exclude '*.log' \
  "$ROOT/mac-control" "$ROOT/telegram-agent" "$APP/Contents/Resources/services/"
if grep -rqI -e "/Users/$USER" -e "$(scutil --get LocalHostName)" "$APP/Contents/Resources"; then
  echo "Stopped: the bundled files mention this Mac or your user name:"; grep -rlI -e "/Users/$USER" -e "$(scutil --get LocalHostName)" "$APP/Contents/Resources"; exit 1
fi

python3 - "$APP" <<'PY'
# Stop if any real sign-in value of this Mac ended up in the app.
import json, os, re, sys
home, found = os.path.expanduser("~"), []
values = {}
try: values.update({k: str(v) for k, v in json.load(open(home + "/.mac-control/config.json")).items() if k in ("token", "secret")})
except OSError: pass
try:
    for line in open(home + "/.tg-agent/.env"):
        k, _, v = line.strip().partition("=")
        if re.search("TOKEN|SECRET|OWNER|PASSWORD|KEY", k) and len(v.strip("'\"")) > 5: values[k] = v.strip("'\"")
except OSError: pass
for folder, _, names in os.walk(sys.argv[1]):
    for n in names:
        data = open(os.path.join(folder, n), "rb").read()
        found += [k + " in " + n for k, v in values.items() if v.encode() in data]
if found: sys.exit("Stopped: private values ended up in the app: " + ", ".join(found))
PY

echo ">> Icon"
if [[ -x "$PY" ]] && "$PY" -c "import PIL" 2>/dev/null; then
  "$PY" "$HERE/make_icon.py" "$BUILD"
  iconutil -c icns "$BUILD/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
  rm -rf "$BUILD/AppIcon.iconset" "$BUILD"/{icon-*,logo}.png
else
  echo "   Pillow not found, so this build has no icon"
fi

echo ">> Signing"
if [[ "$SIGN_ID" == "-" ]]; then
  echo "   No certificate: people who install this have to allow the permissions again"
  codesign --force --sign - --identifier com.local.maccontrol "$APP"
elif [[ "$SIGN_ID" == "$CERT" ]]; then
  codesign --force --sign "$CERT" --identifier com.local.maccontrol "$APP"
else
  codesign --force --options runtime --timestamp --sign "$SIGN_ID" --identifier com.local.maccontrol "$APP"
fi
codesign --verify --strict "$APP"

echo ">> Disk image"
DMG="$BUILD/Mac Ctrl $VERSION.dmg"
STAGE="$(mktemp -d)"
ditto "$APP" "$STAGE/Mac Ctrl.app"; ln -s /Applications "$STAGE/Applications"
cp "$HERE/Read me first.txt" "$STAGE/"
hdiutil create -quiet -volname "Mac Ctrl" -srcfolder "$STAGE" -fs HFS+ -format UDZO "$DMG"
rm -rf "$STAGE"
if [[ "$SIGN_ID" != "-" && "$SIGN_ID" != "$CERT" && -n "${NOTARY_PROFILE:-}" ]]; then
  echo ">> Apple's check (a few minutes)"
  codesign --sign "$SIGN_ID" --timestamp "$DMG"
  xcrun notarytool submit "$DMG" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
fi

if [[ "${1:-}" == "--install" ]]; then
  echo ">> Installing to $DEST"
  # quit only the menu bar app; service runners ("Mac Ctrl --run …") keep running
  pkill -f "/Contents/MacOS/Mac Ctrl$" 2>/dev/null || true
  pkill -f "/Contents/MacOS/Mac Control$" 2>/dev/null || true   # its name until 2.9
  sleep 0.5
  rm -rf "$DEST"; ditto "$APP" "$DEST"; open "$DEST"
fi
rm -rf "$APP"   # it's in the disk image, and opening this copy would close the installed one
echo ">> Done: $DMG"
