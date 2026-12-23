#!/bin/bash
# <wtl> project: legion-reboot | file: tests/run.sh | author: watchthelight </wtl>
# Host tests for legion-reboot.sh, reboot-detect.sh and install.sh. They run on Linux and on macOS with stub commands
# in a PATH folder and a temporary HOME, and restart nothing. Needs bash and python3.
#   bash tests/run.sh
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
BASE=$(mktemp -d "${TMPDIR:-/tmp}/legion-reboot-test.XXXXXX")
trap '[ -n "${KEEP_TEST_TMP:-}" ] || rm -rf "$BASE"' EXIT
PYBIN=$(command -v python3 || command -v python)
FAILS=0; N=0
ok()   { N=$((N + 1)); echo "ok   $1"; }
fail() { N=$((N + 1)); FAILS=$((FAILS + 1)); echo "FAIL $1${2:+: $2}"; }
check() { local name=$1; shift; if "$@"; then ok "$name"; else fail "$name"; fi; }
has() { grep -q -- "$2" "$1" 2>/dev/null; }
nothas() { ! grep -q -- "$2" "$1" 2>/dev/null; }

# new_env: a fresh fake machine: HOME=$T/home, state folder $S, stubs in $T/bin
new_env() {
  T=$(mktemp -d "$BASE/t.XXXXXX"); S=$T/state; CALLS=$T/calls.log; : > "$CALLS"; : > "$T/osa.log"
  mkdir -p "$T/bin" "$T/home" "$S"
  make_stubs
  export HOME=$T/home PATH="$T/bin:$ORIGPATH" LEGION_REBOOT_CONFIG=$T/none REBOOT_STATE=$S REBOOT_REPO=none REBOOT_PYTHON=$PYBIN
  export REBOOT_SETTLE=0 REBOOT_ASK=0 STUB_CALLS=$CALLS STUB_T=$T REBOOT_GUARDS="x=$T/nonexistent"
  unset STUB_SUDO_RULE STUB_TERM STUB_SUDO_FAIL STUB_SHUTDOWN_FAIL STUB_DIALOG STUB_TAL STUB_COMM REBOOT_OTHERS_OK STUB_SESSION
}
ORIGPATH=$PATH
make_stubs() {
  local b=$T/bin
  w() { cat > "$b/$1"; chmod 755 "$b/$1"; }
  w sysctl <<'X'
#!/bin/bash
case "$*" in
  *bootsessionuuid*) [ -n "${STUB_SESSION:-}" ] || exit 1; echo "$STUB_SESSION" ;;
  *) echo "{ sec = 1000, usec = 5 } Thu Jan  1 00:16:40 1970" ;;
esac
X
  w ps <<'X'
#!/bin/bash
case "$*" in
  *ppid=*) echo 1 ;;
  *comm=*) echo "${STUB_COMM:-/Applications/Ghostty.app/Contents/MacOS/ghostty}" ;;
esac
X
  w pgrep <<'X'
#!/bin/bash
exit 1
X
  w sync <<'X'
#!/bin/bash
exit 0
X
  w sudo <<'X'
#!/bin/bash
echo "sudo $*" >> "$STUB_CALLS"
# like sudo: with STUB_SUDO_RULE=<pattern>, the command and its arguments (for -l too) must match the rule
L=0
while [ $# -gt 0 ]; do case $1 in -S|-n) shift ;; -p) shift 2 ;; -l) L=1; shift ;; *) break ;; esac; done
if [ -n "${STUB_SUDO_RULE:-}" ]; then case "$*" in $STUB_SUDO_RULE) ;; *) exit 1 ;; esac; fi
[ "$L" = 0 ] || { [ -z "${STUB_SUDO_FAIL:-}" ]; exit $?; }
case "$*" in
  *shutdown*)
    [ -z "${STUB_SHUTDOWN_FAIL:-}" ] || { echo "sudo: nope"; exit 1; }
    # the system's shutdown signals the script that asked for it (this stub is run by the script itself)
    [ -z "${STUB_TERM:-}" ] || { kill -TERM "$PPID"; sleep 0.5; } ;;
esac
X
  w defaults <<'X'
#!/bin/bash
echo "defaults $*" >> "$STUB_CALLS"
case "$*" in *"read"*TALLogoutSavesState*) [ -n "${STUB_TAL:-}" ] && echo "$STUB_TAL" || exit 1 ;; esac
exit 0
X
  w osascript <<'X'
#!/bin/bash
{ echo "osascript"; for a; do printf 'ARG<<%s>>\n' "$a"; done; } >> "$STUB_T/osa.log"
case "$*" in *"display dialog"*) [ -z "${STUB_DIALOG:-}" ] || echo "$STUB_DIALOG" ;; esac
exit 0
X
}
run() { ( cd "$T" && "$@" ) > "$T/out.txt" 2>&1; RC=$?; }
lr() { run bash "$HERE/legion-reboot.sh" "$@" </dev/null; }

echo "== a wrong password stops before anything changes"
new_env; export STUB_SUDO_FAIL=1
lr b1 "why"
check "sudo refused: exit 4" [ "$RC" = 4 ]
check "sudo refused: no pending attempt" [ ! -e "$S/pending.json" ]
check "sudo refused: no app was asked to quit" nothas "$T/osa.log" "System Events"
check "sudo refused: no loginwindow setting written" nothas "$CALLS" "defaults -currentHost write"
check "sudo refused: no shutdown tried (only the sudo -l precheck ran)" bash -c '! grep -q -e "^sudo -n /sbin/shutdown" -e "^sudo -S -p  /sbin/shutdown" "$1" && grep -q "^sudo -n -l /sbin/shutdown" "$1"' _ "$CALLS"

echo "== a normal restart"
new_env; export STUB_TAL=1
lr b2 "why"
check "restart: exit 0" [ "$RC" = 0 ]
check "restart: pending attempt recorded" has "$S/pending.json" '"attempt": "b2"'
check "restart: shutdown called" has "$CALLS" "/sbin/shutdown -r now legion-reboot b2: why"
check "restart: the terminal app of the process chain stays open" has "$T/osa.log" 'ARG<<name:Ghostty>>'
check "restart: the default keep list is still there" has "$T/osa.log" 'ARG<<name:iTerm2>>'
check "restart: System Events is always kept" has "$T/osa.log" 'ARG<<name:System Events>>'
check "restart: old TALLogoutSavesState saved" [ "$(cat "$S/tal-prev")" = 1 ]
check "restart: TALLogoutSavesState switched off" has "$CALLS" "write com.apple.loginwindow TALLogoutSavesState -bool false"

echo "== a sudoers rule with arguments is matched by the precheck"
# the documented rule: sudo -l has to be asked with the arguments of the real call, or it fails for this rule
new_env; export STUB_SUDO_RULE="/sbin/shutdown -r now *"
lr r1 "why"
check "rule: the restart goes through" [ "$RC" = 0 ] && has "$CALLS" "/sbin/shutdown -r now legion-reboot r1: why"
check "rule: the precheck asked with the real arguments" has "$CALLS" "sudo -n -l /sbin/shutdown -r now legion-reboot r1: why"
new_env; export STUB_SUDO_RULE="/sbin/reboot *"
lr r2 "why"
check "no rule for shutdown: exit 4, nothing changed" [ "$RC" = 4 ] && [ ! -e "$S/pending.json" ] && nothas "$T/osa.log" "System Events"
new_env; export STUB_SUDO_RULE="/sbin/shutdown -r now *"
printf 'secret\n' | ( cd "$T" && bash "$HERE/legion-reboot.sh" r3 "why" ) > "$T/out.txt" 2>&1; RC=$?
check "rule with a password on stdin: the restart goes through" [ "$RC" = 0 ] && has "$CALLS" "sudo -S -p  -l /sbin/shutdown -r now legion-reboot r3: why"

echo "== a signal from the shutdown itself does not undo the pending attempt"
new_env; export STUB_TERM=1
lr s1 "why"
check "signal during shutdown: the script did get the signal" [ "$RC" = 143 ]
check "signal during shutdown: pending.json stays" [ -f "$S/pending.json" ]
check "signal during shutdown: the saved TALLogoutSavesState stays for reboot-detect" [ -f "$S/tal-prev" ]
new_env; export STUB_SHUTDOWN_FAIL=1
lr s2 "why"
check "shutdown failure: pending.json is still removed" [ "$RC" = 4 ] && [ ! -e "$S/pending.json" ]

echo "== the session's terminal is kept by its process id and its bundle, not only by a name"
new_env; export STUB_COMM=/Applications/iTerm.app/Contents/MacOS/iTermServer-3.5.0
lr c1 "why"
check "chain: the bundle folder is passed" has "$T/osa.log" 'ARG<<path:/Applications/iTerm.app/>>'
check "chain: the process ids of the chain are passed" has "$T/osa.log" 'ARG<<pid:[0-9][0-9]*>>'
check "chain: the script has no data in it" nothas "$T/osa.log" 'ARG<<tell application.*iTerm'
new_env; export STUB_COMM="/Users/x/Apps/Visual Studio Code.app/Contents/MacOS/Electron"
lr c2 "why"
check "bundle path with spaces: passed whole" has "$T/osa.log" 'ARG<<path:/Users/x/Apps/Visual Studio Code.app/>>'
new_env; export STUB_COMM=-zsh
lr c3 "why"
check "no app in the chain: no path entry, the run goes on" [ "$RC" = 0 ] && nothas "$T/osa.log" 'ARG<<path:'

echo "== an earlier run's saved value is not overwritten"
new_env; export STUB_TAL=0; echo 1 > "$S/tal-prev"
lr d1 "why"
check "stale tal-prev: the saved original stays" [ "$(cat "$S/tal-prev")" = 1 ]
new_env; export STUB_TAL=0 STUB_SHUTDOWN_FAIL=1; echo 1 > "$S/tal-prev"
lr d2 "why"
check "stale tal-prev, restart fails: the original is put back" has "$CALLS" "write com.apple.loginwindow TALLogoutSavesState -bool true"
new_env; export STUB_TAL=1; echo junk > "$S/tal-prev"
lr d3 "why"
check "tal-prev with junk in it: the live value is saved" [ "$(cat "$S/tal-prev")" = 1 ]
new_env; export STUB_TAL=1
lr d4 "why"
check "no tal-prev: the live value is saved" [ "$(cat "$S/tal-prev")" = 1 ]

echo "== the shutdown itself fails"
new_env; export STUB_TAL=1 STUB_SHUTDOWN_FAIL=1
lr b3 "why"
check "shutdown failed: exit 4" [ "$RC" = 4 ]
check "shutdown failed: pending attempt removed" [ ! -e "$S/pending.json" ]
check "shutdown failed: TALLogoutSavesState put back" has "$CALLS" "write com.apple.loginwindow TALLogoutSavesState -bool true"
check "shutdown failed: tal-prev removed" [ ! -e "$S/tal-prev" ]

echo "== stopped while waiting"
new_env; export REBOOT_SETTLE=3
( cd "$T" && exec bash "$HERE/legion-reboot.sh" b4 "why" </dev/null > "$T/out.txt" 2>&1 ) &
pid=$!; sleep 1; kill -TERM "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
check "interrupted: pending attempt removed" [ ! -e "$S/pending.json" ]

echo "== the on-screen question"
new_env; export REBOOT_ASK=1
lr 'b"5' 'say "hi" \ done'
check "refused dialog: exit 3" [ "$RC" = 3 ]
check "refused dialog: pending attempt removed" [ ! -e "$S/pending.json" ]
check "refused dialog: nothing quit" nothas "$T/osa.log" "System Events"
check "dialog: the label reaches osascript as an argument" has "$T/osa.log" 'ARG<<b"5>>'
check "dialog: the reason reaches osascript as an argument" has "$T/osa.log" 'ARG<<say "hi" \\ done>>'
check "dialog: the script text holds no part of them" nothas "$T/osa.log" 'ARG<<on run argv>>.*b"5'
new_env; export REBOOT_ASK=1 STUB_DIALOG="button returned:Reboot, gave up:false"
lr b6 "why"
check "accepted dialog: restarts" [ "$RC" = 0 ] && has "$CALLS" "/sbin/shutdown"

echo "== the third argument"
new_env
lr b7 "why" --forse
check "typo for --force: refused" [ "$RC" = 1 ] && [ ! -e "$S/pending.json" ] && nothas "$CALLS" shutdown
lr b8 "why" --force
check "--force: accepted" [ "$RC" = 0 ]

echo "== reboot-detect.sh puts the setting back"
new_env; echo 900 > "$S/boottime.txt"; echo 1 > "$S/tal-prev"
run bash "$HERE/reboot-detect.sh"
check "reboot-detect: setting restored" has "$CALLS" "write com.apple.loginwindow TALLogoutSavesState -bool true"
check "reboot-detect: tal-prev removed" [ ! -e "$S/tal-prev" ]
new_env; echo 900 > "$S/boottime.txt"; echo unset > "$S/tal-prev"
run bash "$HERE/reboot-detect.sh"
check "reboot-detect: an unset value is deleted again" has "$CALLS" "delete com.apple.loginwindow TALLogoutSavesState"
new_env; echo 1000 > "$S/boottime.txt"; echo 1 > "$S/tal-prev"
run bash "$HERE/reboot-detect.sh"
check "reboot-detect: no reboot, setting left alone" nothas "$CALLS" "write com.apple.loginwindow"

echo "== reboot-detect.sh: a corrected clock is no restart"
ID1=11111111-2222-4333-8444-555555555555; ID2=99999999-2222-4333-8444-555555555555
pend() { printf '{"attempt": "%s", "reason": "why", "requested_at": "then", "boottime_before": %s, "session_before": "%s", "repo_head": "abc"}\n' "$1" "$2" "${3:-}" > "$S/pending.json"; }
det() { run bash "$HERE/reboot-detect.sh"; }
new_env; echo 1001 > "$S/boottime.txt"; echo 1 > "$S/tal-prev"; pend c1 1001
det
check "boot time one second off: no banner" nothas "$T/out.txt" "REBOOT DETECTED"
check "boot time one second off: the pending attempt stays" [ -f "$S/pending.json" ]
check "boot time one second off: the saved setting stays" [ -f "$S/tal-prev" ]
new_env; echo 989 > "$S/boottime.txt"; det
check "boot time 11 seconds off, no id: a restart" has "$T/out.txt" "REBOOT DETECTED"
new_env; export STUB_SESSION=$ID1; echo 8200 > "$S/boottime.txt"; echo $ID1 > "$S/bootsession.txt"; det
check "clock two hours off, same boot id: no banner" nothas "$T/out.txt" "REBOOT DETECTED"
new_env; export STUB_SESSION=$ID1; echo 1000 > "$S/boottime.txt"; echo $ID2 > "$S/bootsession.txt"; det
check "same boot time, another boot id: a restart" has "$T/out.txt" "REBOOT DETECTED"
check "the boot id is kept for the next session" has "$S/bootsession.txt" "^$ID1\$"
check "the boot id is not printed" nothas "$T/out.txt" "$ID1"
new_env; echo 990 > "$S/boottime.txt"; echo 500 > "$S/boottime.txt"; pend c2 501; det
check "the attempt was recorded one second off: this is that reboot" has "$T/out.txt" "this is that reboot"
new_env; echo 500 > "$S/boottime.txt"; pend c3 300; det
check "the attempt was recorded in an earlier boot: warned" has "$T/out.txt" "more than one restart happened"
new_env; export STUB_SESSION=$ID1; echo 9000 > "$S/boottime.txt"; echo $ID2 > "$S/bootsession.txt"; pend c4 500 $ID2; det
check "the attempt has the id of the boot before: this is that reboot" has "$T/out.txt" "this is that reboot"
new_env; export STUB_SESSION=$ID1; lr c5 "why"
check "legion-reboot records the boot id" has "$S/bootsession.txt" "^$ID1\$"
check "legion-reboot writes the boot id into the attempt" has "$S/pending.json" "\"session_before\": \"$ID1\""
unset STUB_SESSION

echo "== reboot-detect.sh counts kernel panics (macOS 26 names them Kernel-*.panic)"
new_env; echo 500 > "$S/boottime.txt"; R=$HOME/Library/Logs/DiagnosticReports; mkdir -p "$R"
: > "$R/Kernel-2026-12-20-101010.panic"; : > "$R/app-2026-12-20.ips"; : > "$R/panic-full-2026-12-20-101011.ips"; det
check "panics: three reports counted" has "$T/out.txt" "crash reports since boot: 3 "
check "panics: both names of a kernel panic are named" has "$T/out.txt" "kernel panics: .*Kernel-2026-12-20-101010.panic"
check "panics: the older name too" has "$T/out.txt" "kernel panics: .*panic-full-2026-12-20-101011.ips"
check "panics: an app crash is not one" nothas "$T/out.txt" "kernel panics: .*app-2026"
new_env; echo 500 > "$S/boottime.txt"; det
check "panics: none" has "$T/out.txt" "crash reports since boot: 0 (kernel panics: none)"

echo "== install.sh --autostart on a Mac with no LaunchAgents folder"
new_env
( cd "$HERE" && bash ./install.sh --autostart ) > "$T/out.txt" 2>&1; RC=$?
check "autostart install: exit 0" [ "$RC" = 0 ]
check "autostart install: the LaunchAgent is there" [ -f "$HOME/Library/LaunchAgents/org.watchthelight.claude-autostart.plist" ]

echo
echo "$((N - FAILS)) of $N passed"
[ "$FAILS" = 0 ]
