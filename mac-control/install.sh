#!/bin/zsh
# Installs the Mac Ctrl dashboard as a login agent (auto-start, auto-restart).
#   ./install.sh            install / update
#   ./install.sh --token    show the login token
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
DEST="$HOME/.mac-control"
LABEL="com.local.mac-control"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
PORT="${MC_PORT:-8787}"

mkdir -p "$DEST/logs" "$HOME/Library/LaunchAgents"
# macOS blocks background services from reading ~/Documents, so run from a copy in ~/.mac-control/app
PROJECT="$(cd "$SRC/.." && pwd)"
mkdir -p "$DEST/app"
rsync -a --delete --exclude '.claude' --exclude '__pycache__' --exclude '.env' \
  "$PROJECT/mac-control" "$PROJECT/telegram-agent" "$DEST/app/"
SRC="$DEST/app/mac-control"
# Its own Python. Made again when it or a package no longer works, for example after a macOS or Python update.
make_python() {
  PYTHON=python3; "$PYTHON" -c "import venv, ensurepip" 2>/dev/null || PYTHON=/usr/bin/python3   # another Python may be broken
  rm -rf "$DEST/venv"
  "$PYTHON" -m venv "$DEST/venv"
  "$DEST/venv/bin/python" -m pip install -q --upgrade pip || true   # an older one works too
}
add_packages() { "$DEST/venv/bin/python" -m pip install -q --retries 5 -r "$SRC/requirements.txt"; }
"$DEST/venv/bin/python" -m pip --version >/dev/null 2>&1 || make_python
add_packages
# pip can believe that a damaged package is fine
"$DEST/venv/bin/python" -c "import flask" 2>/dev/null || { make_python; add_packages; }

if [[ "${1:-}" == "--token" ]]; then
  "$DEST/venv/bin/python" "$SRC/app.py" --print-token
  exit 0
fi

# Node may come from nvm, which background services don't load: find it now and add it to PATH
NODE_BIN="$( { command -v node 2>/dev/null || true; } | head -1)"
NODE_BIN="${NODE_BIN:+$(dirname "$NODE_BIN")}"
if [[ -z "$NODE_BIN" ]]; then NODE_BIN="$(print -l $HOME/.nvm/versions/node/v*/bin(N) | sort -V | tail -1)"; fi

# Run through "Mac Ctrl.app" when installed, so the service gets the app's macOS permissions
MC_APP="${MC_APP:-}/Contents/MacOS/Mac Ctrl"   # the app that started this installer, or else the usual one
[[ -x "$MC_APP" ]] || MC_APP="/Applications/Mac Ctrl.app/Contents/MacOS/Mac Ctrl"
RUNNER=""
[[ -x "$MC_APP" ]] && RUNNER="<string>$MC_APP</string><string>--run</string>"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array>
    $RUNNER<string>$DEST/venv/bin/python</string><string>$SRC/app.py</string>
  </array>
  <key>WorkingDirectory</key><string>$SRC</string>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin${NODE_BIN:+:$NODE_BIN}:/usr/bin:/bin:/usr/sbin:/sbin</string>
    <key>HOME</key><string>$HOME</string>
    <key>MC_HOST</key><string>127.0.0.1</string>
    <key>MC_PORT</key><string>$PORT</string>
  </dict>
  <!-- starts at login and again if it stops; turning it off disables it, so it then stays off -->
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>StandardOutPath</key><string>$DEST/logs/out.log</string>
  <key>StandardErrorPath</key><string>$DEST/logs/err.log</string>
</dict></plist>
EOF

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
# wait for the old copy to finish unloading, otherwise bootstrap fails with "Input/output error"
for _ in {1..20}; do launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1 || break; sleep 0.5; done
launchctl enable "gui/$(id -u)/$LABEL"
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl kickstart "gui/$(id -u)/$LABEL"

TOKEN="$("$DEST/venv/bin/python" "$SRC/app.py" --print-token)"
echo
echo ">> Mac Ctrl is running:  http://127.0.0.1:$PORT"
echo ">> Login token:             $TOKEN"
echo ">> From your iPhone (after Tailscale is set up), run once:"
echo "     tailscale serve --bg $PORT"
echo "   then open the https://<this-mac>.<tailnet>.ts.net address it prints."
