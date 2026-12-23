#!/bin/bash
# <wtl> project: legion-reboot | file: reboot-detect.sh | author: watchthelight </wtl>
# Claude Code SessionStart hook. Compares the kernel boot time with the one the last session saw; on a change it
# prints a banner that lands in the new session's context, with the pending attempt from legion-reboot.sh if there
# is one, and the state of any boot guard that left a pending.json. Prints nothing when the machine has not rebooted.
# Writes its own state folder, and puts loginwindow's TALLogoutSavesState back to the value legion-reboot.sh saved.
CONF=${LEGION_REBOOT_CONFIG:-${XDG_CONFIG_HOME:-$HOME/.config}/legion-reboot/config}
[ -f "$CONF" ] && . "$CONF"
S=${REBOOT_STATE:-$HOME/.cache/legion-reboot}; mkdir -p "$S"
GUARDS=${REBOOT_GUARDS:-gpu-guard=${GPU_GUARD_STATE:-$HOME/.cache/gpu-guard} wifi-guard=${WIFI_GUARD_STATE:-$HOME/.cache/wifi-guard}}
NOW=$(sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+),.*/\1/')
# The boot time is the wall clock minus the uptime, so it moves whenever the clock is corrected: by a second when network
# time arrives, by hours on a PC whose clock Windows keeps in local time. kern.bootsessionuuid is made once per boot and
# stays: the id decides when both sides have one, else the times have to agree within 10 seconds.
ID=$(sysctl -n kern.bootsessionuuid 2>/dev/null)
LAST=$(cat "$S/boottime.txt" 2>/dev/null || echo ""); LASTID=$(cat "$S/bootsession.txt" 2>/dev/null || echo "")
echo "$NOW" > "$S/boottime.txt"; echo "$ID" > "$S/bootsession.txt"
same_boot() {
  if [ -n "$ID" ] && [ -n "$LASTID" ]; then [ "$ID" = "$LASTID" ]; return; fi
  [ "$(( NOW > LAST ? NOW - LAST : LAST - NOW ))" -le 10 ]
}
[ -z "$LAST" ] && { echo "[reboot-detect] first run: boot time recorded ($(date -r "$NOW" '+%Y-%m-%d %H:%M:%S')), uptime $(( ($(date +%s) - NOW) / 60 )) min"; exit 0; }
same_boot && exit 0
# legion-reboot.sh turned "save app state at restart" off for its restart and saved the old value; put it back
if [ -f "$S/tal-prev" ]; then
  case $(cat "$S/tal-prev") in
    unset) defaults -currentHost delete com.apple.loginwindow TALLogoutSavesState >/dev/null 2>&1 ;;
    1) defaults -currentHost write com.apple.loginwindow TALLogoutSavesState -bool true ;;
    0) defaults -currentHost write com.apple.loginwindow TALLogoutSavesState -bool false ;;
  esac
  rm -f "$S/tal-prev"
fi
UP=$(( ($(date +%s) - NOW) / 60 ))" min"
echo "[reboot-detect] REBOOT DETECTED: this macOS booted $(date -r "$NOW" '+%Y-%m-%d %H:%M:%S %Z') (uptime $UP); the previous session saw a boot at $(date -r "$LAST" '+%H:%M:%S')."
if [ -f "$S/pending.json" ]; then
  ${REBOOT_PYTHON:-/usr/bin/python3} - "$S/pending.json" "$LAST" "$LASTID" <<'PY'
import sys, json
p = json.load(open(sys.argv[1])); last, last_id = int(sys.argv[2]), sys.argv[3]
before, before_id = p.get("boottime_before"), p.get("session_before")
match = before_id == last_id if before_id and last_id else before is not None and abs(int(before) - last) <= 10
check = p.get("check") or f"the check for {p['attempt']}"
print(f"[reboot-detect] pending attempt {p['attempt']} requested {p['requested_at']} from repo {p.get('repo_head') or '?'}: {p.get('reason','')}")
print(f"[reboot-detect] {'this is that reboot' if match else 'WARNING: the recorded boot time does not match, more than one restart happened'}; run {check} now.")
PY
  mv "$S/pending.json" "$S/last-$(date -r "$NOW" '+%Y%m%d-%H%M%S').json"
else
  echo "[reboot-detect] no pending attempt was recorded (a manual restart, a crash or a power cut); check the newest attempt."
fi
# Boot guards (for example github.com/watchthelight-labs/WTLGpuGuard and wifi-guard) keep their own pending.json;
# print a guard's line only when that file exists.
for g in $GUARDS; do
  name=${g%%=*}; dir=${g#*=}
  [ -f "$dir/pending.json" ] || continue
  ${REBOOT_PYTHON:-/usr/bin/python3} - "$name" "$dir/pending.json" <<'PY'
import sys, json
name, path = sys.argv[1:3]
p = json.load(open(path))
label = f" ({p['label']})" if p.get("label") else ""
stage = f" stage {p['stage']}" if p.get("stage") else ""
recovery = f"; recovery {p['recovery']}" if p.get("recovery") else ""
print(f"[reboot-detect] {name}: attempt {p.get('attempt')}{label}{stage} result {p.get('result') or 'none yet (the guard may still be waiting for a confirmation, or rolls back after its window)'}; reason: {p.get('reason', '')}{recovery}; auto_reboots {p.get('auto_reboots', 0)}")
PY
done
# a kernel panic is panic*.ips up to macOS 15 and Kernel-*.panic on macOS 26
CR=$(find /Library/Logs/DiagnosticReports ~/Library/Logs/DiagnosticReports \( -name '*.ips' -o -name '*.panic' \) -newermt "@$NOW" 2>/dev/null)
PN=$(printf '%s\n' "$CR" | sed 's|.*/||' | grep -E '^(panic.*\.ips|Kernel-.*\.panic)$' | tr '\n' ' ' | sed 's/ $//')
echo "[reboot-detect] crash reports since boot: $(printf '%s' "$CR" | grep -c .) (kernel panics: ${PN:-none})"
