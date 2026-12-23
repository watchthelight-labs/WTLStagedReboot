#!/bin/bash
# <wtl> project: legion-reboot | file: legion-reboot.sh | author: watchthelight </wtl>
# Restart this Mac for a staged boot attempt. Records the pending attempt first so the next Claude Code session
# (SessionStart hook: reboot-detect.sh) knows a reboot happened, why, and which check to run.
#   printf '%s\n' "<sudo password>" | legion-reboot.sh <attempt id> "why this boot"   [--force to ignore uncommitted changes]
#   legion-reboot.sh <attempt id> "why" </dev/null       (with a sudoers rule for shutdown, no password)
# The password is read from stdin once, handed to sudo through a pipe and never written anywhere.
# Never pass it as an argument: arguments are visible to every process through ps.
# sudo is tried before anything else changes: a wrong password stops the script with the apps still open. If it
# stops for any other reason before the restart (Ctrl-C, a refused dialog, an error), the pending attempt is removed.
# Settings: ${XDG_CONFIG_HOME:-~/.config}/legion-reboot/config (see config.example) or the environment.
set -u
CONF=${LEGION_REBOOT_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/legion-reboot/config}
[ -f "$CONF" ] && . "$CONF"
S=${REBOOT_STATE:-$HOME/.cache/legion-reboot}
REPO=${REBOOT_REPO:-$(git rev-parse --show-toplevel 2>/dev/null)}
[ "$REPO" = none ] && REPO=""
CHECK=${REBOOT_CHECK:-}
KEEP=${REBOOT_KEEP_APPS:-Terminal,iTerm2,Finder,System Events}
PY=${REBOOT_PYTHON:-/usr/bin/python3}

ID=${1:?usage: legion-reboot.sh <attempt id> [reason] [--force]}; REASON=${2:-}; FORCE=${3:-}
case $FORCE in ''|--force) ;; *) echo "REFUSED: the third argument can only be --force (got '$FORCE')"; exit 1 ;; esac
mkdir -p "$S"
if [ -n "$REPO" ] && [ -z "$FORCE" ] && [ -n "$(git -C "$REPO" status --porcelain 2>/dev/null | grep -v '^??')" ]; then
  echo "REFUSED: uncommitted changes in $REPO (commit first, or pass --force as the third argument)"; git -C "$REPO" status --short | head; exit 2
fi
# Other agent sessions die mid-turn with the restart, so refuse while any process named in REBOOT_OTHERS_PROCS runs
# outside this caller's own process chain. REBOOT_OTHERS_OK=1 overrides it.
# The same walk finds the apps this script runs inside (the terminal that holds the session): they stay open below.
MINE=" "; P=$$; CHAINAPPS=""; CHAINPATHS=""
while [ "${P:-0}" -gt 1 ]; do
  MINE="$MINE$P "
  C=$(ps -o comm= -p "$P" 2>/dev/null)
  case $C in *.app/*) A=${C%%.app/*}; CHAINAPPS="$CHAINAPPS,${A##*/}"; CHAINPATHS="$CHAINPATHS$A.app/"$'\n' ;; esac
  P=$(ps -o ppid= -p "$P" | tr -d ' ')
done
OTHERS=""
for name in ${REBOOT_OTHERS_PROCS:-claude}; do
  for p in $(pgrep -x "$name"); do echo "$MINE" | grep -q " $p " || OTHERS="$OTHERS $p"; done
done
if [ -n "$OTHERS" ] && [ "${REBOOT_OTHERS_OK:-0}" != 1 ]; then
  echo "REFUSED: other sessions are running; a restart would cut them off (REBOOT_OTHERS_OK=1 to restart anyway)"
  for p in $OTHERS; do ps -o pid=,lstart=,command= -p "$p" | cut -c1-140; done
  exit 5
fi
[ -z "$REPO" ] && echo "note: no git repository to check (set REBOOT_REPO); restarting without the uncommitted-changes check"
# Password from stdin, silently when stdin is a terminal. An empty one means sudo must work without a password
# (a sudoers rule for shutdown, or a cached sudo timestamp).
PW=""
if [ -t 0 ]; then read -rs -p "sudo password (empty if sudoers allows shutdown): " PW; echo; else read -r PW || true; fi
# Try sudo now, before the pending file, the dialog or any app quit: sudo -l asks for the password when it is needed and
# fails for a wrong one or a missing rule. It is asked with the arguments of the real call, because sudo matches them
# against the rule (a rule for "/sbin/shutdown -r now *" does not match a bare "/sbin/shutdown").
MSG="legion-reboot $ID: $REASON"
if [ -n "$PW" ]; then printf '%s\n' "$PW" | sudo -S -p '' -l /sbin/shutdown -r now "$MSG" >/dev/null 2>&1; else sudo -n -l /sbin/shutdown -r now "$MSG" >/dev/null 2>&1; fi
if [ $? -ne 0 ]; then
  unset PW
  echo "FAILED: sudo will not run /sbin/shutdown (wrong password, or no sudoers rule); nothing was changed"; exit 4
fi
DONE=0; TALPREV=""
cleanup() {
  [ "$DONE" = 1 ] && return
  rm -f "$S/pending.json"
  # undo the relaunch-list change when the restart did not happen
  case $TALPREV in
    "") ;;
    unset) defaults -currentHost delete com.apple.loginwindow TALLogoutSavesState >/dev/null 2>&1 ;;
    1) defaults -currentHost write com.apple.loginwindow TALLogoutSavesState -bool true ;;
    *) defaults -currentHost write com.apple.loginwindow TALLogoutSavesState -bool false ;;
  esac
  rm -f "$S/tal-prev"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
BOOT=$(sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+),.*/\1/')
SESSION=$(sysctl -n kern.bootsessionuuid 2>/dev/null)   # the boot time moves when the clock is corrected, this id does not
"$PY" - "$ID" "$REASON" "$BOOT" "$S/pending.json" "$REPO" "$CHECK" "$SESSION" <<'PY'
import sys, json, time, subprocess
aid, reason, boot, path, repo, check, session = sys.argv[1:8]
head = subprocess.run(["git", "-C", repo, "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip() if repo else ""
json.dump({"attempt": aid, "reason": reason, "requested_at": time.strftime("%Y-%m-%d %H:%M:%S %Z"), "boottime_before": int(boot), "session_before": session,
           "repo": repo, "repo_head": head, "check": check.replace("{id}", aid)}, open(path, "w"), indent=1)
print(f"pending {aid} recorded ({path}), boot before = {time.strftime('%H:%M:%S', time.localtime(int(boot)))}, repo {head or 'none'}")
PY
# REBOOT_ASK=1 shows an on-screen question first (Reboot / Cancel, two minutes) and aborts without a yes, for times
# when a person should approve every restart. The text goes to osascript as arguments, never into the script.
if [ "${REBOOT_ASK:-0}" = 1 ]; then
  ANSWER=$(osascript \
    -e 'on run argv' \
    -e 'display dialog ("Claude Code wants to restart this Mac for " & item 1 of argv & "." & return & return & item 2 of argv & return & return & "OK to reboot now?") buttons {"Cancel", "Reboot"} default button "Reboot" cancel button "Cancel" with title ("Reboot " & item 1 of argv) with icon caution giving up after 120' \
    -e 'end run' "$ID" "$REASON" 2>/dev/null)
  case "$ANSWER" in *"button returned:Reboot"*"gave up:false"*) ;; *) echo "REBOOT NOT CONFIRMED ($ID): ${ANSWER:-dialog cancelled or closed}"; exit 3 ;; esac
fi
echo "$BOOT" > "$S/boottime.txt"; echo "$SESSION" > "$S/bootsession.txt"
# Quit the user's apps first and drop loginwindow's relaunch list, so a restart for a boot attempt does not bring
# every app back at login. The apps in REBOOT_KEEP_APPS stay, and so do the apps this script runs inside (the
# terminal that holds the session, found from the process chain), whatever the list says.
if [ "${REBOOT_QUIT_APPS:-1}" = 1 ]; then
  # Everything goes to osascript as arguments (name:, pid:, path: entries), never into the script text. A kept app is
  # matched by process name (the keep list), by unix id (the processes of this chain) and by its bundle folder (the
  # app a chain process runs from): the bundle name and the process name differ for some apps (iTerm, iTerm2).
  KEEPARGS=("name:System Events")
  OLDIFS=$IFS; IFS=,
  for k in $KEEP$CHAINAPPS; do k=$(printf '%s' "$k" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//'); [ -z "$k" ] || KEEPARGS+=("name:$k"); done
  IFS=$OLDIFS
  for k in $MINE; do KEEPARGS+=("pid:$k"); done
  while IFS= read -r k; do [ -z "$k" ] || KEEPARGS+=("path:$k"); done <<EOF
$CHAINPATHS
EOF
  osascript \
    -e 'on run argv' \
    -e 'tell application "System Events"' \
    -e 'repeat with p in (every application process whose background only is false)' \
    -e 'set n to name of p' -e 'set u to (unix id of p) as text' -e 'set f to ""' \
    -e 'try' -e 'set f to POSIX path of (application file of p)' -e 'end try' \
    -e 'set keep to false' \
    -e 'repeat with a in argv' \
    -e 'set s to contents of a' \
    -e 'if s is ("name:" & n) or s is ("pid:" & u) then set keep to true' \
    -e 'if f is not "" and (s is ("path:" & f) or (s & "/") is ("path:" & f)) then set keep to true' \
    -e 'end repeat' \
    -e 'if not keep then' -e 'try' -e 'tell application n to quit' -e 'end try' -e 'end if' \
    -e 'end repeat' -e 'end tell' -e 'end run' "${KEEPARGS[@]}" >/dev/null 2>&1
  # macOS 26 keeps the relaunch list in a group container and rewrites it a few seconds after an app quits; give that
  # timer time, then drop the list as well (a restart 1 s after the quits still relaunched the apps from the old list).
  sleep "${REBOOT_SETTLE:-8}"
  rm -f "$HOME/Library/Group Containers/group.com.apple.loginwindow.persistent-apps/persistantApps"
  defaults -currentHost delete com.apple.loginwindow TALAppsToRelaunchAtLogin >/dev/null 2>&1
  # keep the old value of the switch: reboot-detect.sh puts it back after the restart
  # (an earlier run that never got its restart may have left the switch off and the original in tal-prev: keep that one)
  TALPREV=$(cat "$S/tal-prev" 2>/dev/null || true)
  case $TALPREV in unset|0|1) ;; *) TALPREV=$(defaults -currentHost read com.apple.loginwindow TALLogoutSavesState 2>/dev/null) || TALPREV=unset ;; esac
  echo "$TALPREV" > "$S/tal-prev"
  defaults -currentHost write com.apple.loginwindow TALLogoutSavesState -bool false
fi
sync
# from here the restart is under way: a TERM or HUP that the shutdown itself sends must not remove pending.json
DONE=1
if [ -n "$PW" ]; then
  printf '%s\n' "$PW" | sudo -S -p '' /sbin/shutdown -r now "$MSG" 2>&1 | grep -v "^$"; RC=${PIPESTATUS[1]}
else
  sudo -n /sbin/shutdown -r now "$MSG" 2>&1 | grep -v "^$"; RC=${PIPESTATUS[0]}
fi
unset PW
if [ "$RC" -ne 0 ]; then
  DONE=0
  echo "FAILED: shutdown exited $RC; the pending attempt $ID was removed"
  exit 4
fi
DONE=1
