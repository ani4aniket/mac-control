#!/bin/zsh
# Try your changes on this Mac without a disk image. Installs a build of this folder as its own app,
# "Mac Ctrl (dev)", next to the released Mac Ctrl. They share your setup, so opening one closes the other.
#   ./dev.sh            build, install and open
#   ./dev.sh --watch    the same, and again each time you save a file (Ctrl+C stops)
#   ./dev.sh --cert     once: make a certificate, so macOS keeps the permissions from one build to the next
#
# Your setup stays: dashboard, bot and settings are only brought up to date. To share the app, use build.sh.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
CERT="Mac Ctrl Dev"
NAME="Mac Ctrl (dev)"
ID="com.local.maccontrol.dev"   # an identity of its own, so it also has its own permissions
DEST="/Applications/$NAME.app"
OUT="$HERE/build/dev"
APP="$OUT/$NAME.app"
SERVICES=(--exclude .env --exclude .claude --exclude __pycache__ --exclude .DS_Store --exclude '*.log')

has_cert() { security find-identity -p codesigning | grep -q "\"$CERT\""; }

make_cert() {  # $1: the keychain to put it in
  local tmp="$(mktemp -d)" pass="$(uuidgen)" ok=1
  # LibreSSL comes with macOS. Homebrew's OpenSSL writes a file that Keychain can't read.
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$CERT" -keyout "$tmp/key" -out "$tmp/cert" \
      -config <(print '[req]\ndistinguished_name=n\nx509_extensions=x\n[n]\n[x]\nbasicConstraints=critical,CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning') 2>/dev/null &&
    /usr/bin/openssl pkcs12 -export -inkey "$tmp/key" -in "$tmp/cert" -name "$CERT" -out "$tmp/p12" -passout "pass:$pass" &&
    security import "$tmp/p12" -f pkcs12 -k "$1" -P "$pass" -T /usr/bin/codesign >/dev/null && ok=0
  rm -rf "$tmp"
  return $ok
}

sign() {
  if has_cert; then codesign --force --sign "$CERT" --identifier "$ID" "$1" 2>&1 | grep -v 'replacing existing'
  else codesign --force --sign - --identifier "$ID" "$1" 2>&1 | grep -v 'replacing existing'; fi
  codesign --verify --strict "$1"
}

build() {
  rm -rf "$OUT"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/services"
  # this Mac's processor only and without optimizing, which is much faster
  xcrun swiftc -Onone -swift-version 5 -suppress-warnings -target "$(uname -m)-apple-macos14.0" \
    -o "$APP/Contents/MacOS/Mac Ctrl" "$HERE"/Sources/*.swift || return 1
  cp "$HERE/Info.plist" "$APP/Contents/"
  local key; for key in CFBundleName CFBundleDisplayName; do plutil -replace $key -string "$NAME" "$APP/Contents/Info.plist"; done
  plutil -replace CFBundleIdentifier -string "$ID" "$APP/Contents/Info.plist"
  rsync -a "${SERVICES[@]}" "$ROOT/mac-control" "$ROOT/telegram-agent" "$APP/Contents/Resources/services/"
  local icon="$HERE/build/dev-icon.icns" py="$HOME/.tg-agent/venv/bin/python"
  if [[ ! -f "$icon" || "$HERE/make_icon.py" -nt "$icon" ]] && "$py" -c 'import PIL' 2>/dev/null; then
    "$py" "$HERE/make_icon.py" "$OUT" >/dev/null && iconutil -c icns "$OUT/AppIcon.iconset" -o "$icon"
  fi
  [[ -f "$icon" ]] && cp "$icon" "$APP/Contents/Resources/AppIcon.icns"
  sign "$APP"
}

install() {
  pkill -f '/Contents/MacOS/Mac Ctrl$' 2>/dev/null; sleep 0.5   # only the menu bar app
  rm -rf "$DEST" && ditto "$APP" "$DEST" || return 1
  # The installed dashboard and bot are copies: bring them up to date, then restart the ones that are on.
  [[ -d ~/.mac-control/app ]] && rsync -a "${SERVICES[@]}" "$ROOT/mac-control" "$ROOT/telegram-agent" ~/.mac-control/app/
  [[ -f ~/.tg-agent/bot.py ]] && cp "$ROOT"/telegram-agent/{bot,chat,ai,tips,workflows}.py ~/.tg-agent/
  if [[ -f ~/.tg-agent/axscreen.swift ]] && ! cmp -s "$ROOT/telegram-agent/axscreen.swift" ~/.tg-agent/axscreen.swift; then
    xcrun swiftc -O "$ROOT/telegram-agent/axscreen.swift" -o ~/.tg-agent/axscreen && cp "$ROOT/telegram-agent/axscreen.swift" ~/.tg-agent/
  fi
  local s
  for s in com.local.mac-control com.local.tg-agent; do
    launchctl print "gui/$(id -u)/$s" >/dev/null 2>&1 && launchctl kickstart -k "gui/$(id -u)/$s"
  done
  open "$DEST"
}

go() { print ">> Building…"; if build && install; then print ">> Open at $(date +%H:%M:%S)"; else print ">> That didn't work. Your last build is untouched."; return 1; fi }
saved() { find "$HERE/Sources" "$HERE/Info.plist" "$HERE/make_icon.py" "$ROOT/mac-control" "$ROOT/telegram-agent" -type f ! -path '*/__pycache__/*' ! -name .DS_Store -exec stat -f '%m %N' {} + | sort | md5; }

case "${1:-}" in
  --cert)
    if has_cert; then print "You already have it."; exit 0; fi
    make_cert "$(security login-keychain | tr -d ' "')" && has_cert || { print "The certificate couldn't be made."; exit 1; }
    print ">> Done. At the next build macOS asks whether codesign may use it: type this Mac's password and choose Always Allow."
    print ">> Allow the app's permissions once more after that build. From then on they stay." ;;
  --watch)
    # Two of these would build over each other and leave a broken app.
    running="$HERE/build/dev-watch.pid"; mkdir -p "$HERE/build"
    if other="$(cat "$running" 2>/dev/null)" && [[ -n "$other" ]] && ps -o command= -p "$other" | grep -q 'dev.sh --watch'; then
      print "It is already running in another Terminal window or tab. Use that one, or press Ctrl+C there first."; exit 1
    fi
    print $$ > "$running"
    last="$(saved)"; go
    print ">> Watching. Save a file to build again, or press Ctrl+C to stop."
    while sleep 1; do
      now="$(saved)"
      if [[ "$now" != "$last" ]]; then sleep 0.5; last="$(saved)"; go; fi   # wait for the rest of the files to be saved
    done ;;
  "") has_cert || print ">> Without a certificate, macOS asks for the permissions again after every build. Once: ./dev.sh --cert"
      go ;;
  *) sed -n 2,8p "$0"; exit 1 ;;
esac
