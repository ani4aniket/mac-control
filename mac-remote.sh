#!/bin/zsh
# Start, stop and check the Mac remote services. Started ones come back after a crash or at login;
# stopped ones stay off until you start them again.
#
#   ./mac-remote.sh start              dashboard + Telegram agent
#   ./mac-remote.sh stop
#   ./mac-remote.sh restart
#   ./mac-remote.sh status             (default)
#   ./mac-remote.sh start telegram     just one: dashboard | telegram | keepawake
#   ./mac-remote.sh token              show the dashboard login token
set -u

UID_NUM=$(id -u)
typeset -A LABELS=(
  dashboard com.local.mac-control
  telegram  com.local.tg-agent
  keepawake com.local.keep-awake
)
ACTION="${1:-status}"
WHICH="${2:-all}"

if [[ "$WHICH" == "all" ]]; then
  NAMES=(dashboard telegram)
elif [[ -n "${LABELS[$WHICH]:-}" ]]; then
  NAMES=("$WHICH")
else
  echo "Unknown service '$WHICH'. Use: dashboard, telegram, keepawake or all."; exit 1
fi

loaded()  { launchctl print "gui/$UID_NUM/$1" >/dev/null 2>&1; }
pid_of()  { launchctl print "gui/$UID_NUM/$1" 2>/dev/null | awk '/^\tpid = /{print $3; exit}'; }

start_one() {
  local name=$1 label=$2 plist="$HOME/Library/LaunchAgents/$2.plist"
  if [[ ! -f "$plist" ]]; then echo "  $name: not installed"; return; fi
  for key in RunAtLoad KeepAlive; do plutil -replace $key -bool true "$plist"; done
  launchctl enable "gui/$UID_NUM/$label"
  loaded "$label" || launchctl bootstrap "gui/$UID_NUM" "$plist"
  launchctl kickstart "gui/$UID_NUM/$label"
  sleep 1
  local p=$(pid_of "$label")
  [[ -n "$p" ]] && echo "  $name: started (pid $p)" || echo "  $name: failed to start, check its logs"
}

stop_one() {
  local name=$1 label=$2
  if loaded "$label"; then
    launchctl bootout "gui/$UID_NUM/$label"
    for _ in {1..20}; do loaded "$label" || break; sleep 0.5; done
    echo "  $name: stopped"
  else
    echo "  $name: already stopped"
  fi
  if [[ "$ACTION" == stop ]]; then launchctl disable "gui/$UID_NUM/$label"; fi   # stay off at the next login
}

status_one() {
  local name=$1 label=$2
  if [[ ! -f "$HOME/Library/LaunchAgents/$label.plist" ]]; then printf "  %-10s not installed\n" "$name"; return; fi
  local p=$(pid_of "$label")
  [[ -n "$p" ]] && printf "  %-10s running (pid %s)\n" "$name" "$p" || printf "  %-10s stopped\n" "$name"
}

case "$ACTION" in
  start)   for n in $NAMES; do start_one  $n ${LABELS[$n]}; done ;;
  stop)    for n in $NAMES; do stop_one   $n ${LABELS[$n]}; done ;;
  restart) for n in $NAMES; do stop_one   $n ${LABELS[$n]}; start_one $n ${LABELS[$n]}; done ;;
  status)  for n in ${(k)LABELS}; do status_one $n ${LABELS[$n]}; done ;;
  token)   /usr/bin/python3 -c 'import json,os; print(json.load(open(os.path.expanduser("~/.mac-control/config.json")))["token"])' 2>/dev/null \
             || echo "No token yet: install the dashboard first (mac-control/install.sh)."
           exit 0 ;;
  *) echo "Usage: $0 start|stop|restart|status|token [dashboard|telegram|keepawake|all]"; exit 1 ;;
esac

if [[ "$ACTION" == start* || "$ACTION" == restart ]] && [[ " $NAMES " == *" dashboard "* ]]; then
  echo "  Dashboard: http://127.0.0.1:8787"
fi
