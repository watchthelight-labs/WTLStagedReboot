# How legion-reboot works

## Detecting a reboot

`sysctl -n kern.bootsessionuuid` gives an id that the kernel makes once per boot, so it identifies a boot without any daemon or login item. `sysctl -n kern.boottime` gives the boot time as `{ sec = 1792430593, usec = ... }`. That value is the wall clock minus the uptime, so it is not fixed: when the clock is corrected during a boot it moves by the same amount, a second when network time arrives, hours on a PC whose clock Windows keeps in local time.

`reboot-detect.sh` keeps the last values it saw in `bootsession.txt` and `boottime.txt` in the state folder (`REBOOT_STATE`, default `~/.cache/legion-reboot`). On every session start:

1. No `boottime.txt`: first run. It records both values and prints one line.
2. Same id: same boot, nothing printed. When one side has no id (the first run after an update), two boot times within 10 seconds count as one boot. Claude Code starts sessions often (`startup`, `resume`, `clear`), so silence is the normal case.
3. Anything else: `REBOOT DETECTED`, then the details below. The new values are written first, so the banner appears once per boot.

## The pending attempt

`legion-reboot.sh` writes `pending.json` before it restarts:

```json
{
 "attempt": "boot-42",
 "reason": "new framebuffer patch",
 "requested_at": "2026-10-19 13:21:40 EDT",
 "boottime_before": 1792430593,
 "session_before": "6F1C0E52-4B7A-4D0E-9A35-2C81D7B0E4F6",
 "repo": "/Users/you/src/project",
 "repo_head": "1dc999c",
 "check": "/boot-check boot-42"
}
```

and writes the two values to `boottime.txt` and `bootsession.txt` as well. After the restart, `reboot-detect.sh` compares them with what the previous session saw, by the same rule. Same boot: this is the reboot that was asked for. Another one: the machine restarted more than once in between (a panic, a guard rollback, a manual restart), and the banner says so. Then `pending.json` is renamed to `last-<boot time>.json`, which keeps a history and makes sure the attempt is reported only once.

When the shutdown command fails, `legion-reboot.sh` deletes `pending.json` again, so a later real restart is not mistaken for that attempt. The on-screen confirmation (`REBOOT_ASK=1`) does the same on Cancel or after two minutes without an answer.

## The order of steps in legion-reboot.sh

1. Check the repo: `git status --porcelain` without the `??` lines. Anything left means staged or modified files, and it stops with exit 2.
2. Refuse any third argument but `--force`, refuse while other sessions run (exit 5), read the password and try `sudo -l /sbin/shutdown -r now "<message>"` (the arguments of the real call, so that a rule such as `/sbin/shutdown -r now *` matches). A failure exits 4 with nothing changed.
3. Record `pending.json`. From here on an exit trap removes it again unless the shutdown went through.
4. Ask on screen if `REBOOT_ASK=1` (exit 3 without a yes). The reason text goes to `osascript` as an argument.
5. Quit apps and clear the relaunch list (below).
6. `sync`, `shutdown -r now "legion-reboot <id>: <reason>"`. The message ends up in the system log.

## Apps coming back after the restart

macOS reopens the apps that were running at shutdown. For a boot test that means a desktop full of apps fighting for the GPU while the new driver comes up. The script asks System Events for every non-background app and tells each one to quit, except the ones in `REBOOT_KEEP_APPS` (Terminal, iTerm2 and Finder by default) and the app that holds this script's process chain, so the agent's own terminal stays whatever the list says. That app is matched by process id, by the bundle folder it runs from and by name, because a bundle name and a process name can differ (an app folder `iTerm.app` runs as `iTerm2`). The names, ids and folders go to `osascript` as arguments, not into its script.

On macOS 26 the relaunch list lives in `~/Library/Group Containers/group.com.apple.loginwindow.persistent-apps/persistantApps` (Apple's spelling), and loginwindow rewrites it a few seconds after an app quits. A restart one second after the quits still brought the apps back from the old list. So the script waits 8 seconds, then deletes that file, deletes `TALAppsToRelaunchAtLogin` and sets `TALLogoutSavesState` to false in `com.apple.loginwindow` (current host). The old value is saved in `tal-prev` in the state folder (an earlier run's `tal-prev` that is still there is kept, because the live value may be the `false` that run set); `reboot-detect.sh` puts it back after the restart, and the exit trap does so when the restart did not happen.

## The password

```
read -r PW                                   # read -rs with a prompt when stdin is a terminal
printf '%s\n' "$PW" | sudo -S -p '' /sbin/shutdown -r now "$MSG"
unset PW
```

`printf` is a bash builtin, so the password is never the argument of a separate process and never shows up in `ps`. The script has no `set -x`. An empty password switches to `sudo -n`, which works with a NOPASSWD sudoers rule or a cached sudo timestamp and fails at once otherwise.

When the agent supplies the password, it has to get it from somewhere; keep it in a credential store the agent can read, never in the repo or the agent's instructions. A sudoers rule for `/sbin/shutdown -r now *` avoids the question.

## Boot guards

`REBOOT_GUARDS` is a space-separated list of `name=folder` pairs. For each one whose `folder/pending.json` exists, `reboot-detect.sh` prints the fields `attempt`, `label`, `stage`, `result`, `reason`, `recovery` and `auto_reboots` when present. `examples/claude-autostart.command` reads the same files and starts the session with a prompt when a guard's result is one of `AUTOSTART_PROMPT_RESULTS` (default: `rolled-back`, `pass-after-rollback`, `stuck`, `failed-after-rollback`), once per result: the last one it prompted for is kept in `reported-<name>.txt` in the legion-reboot state folder.

## The autostart

A LaunchAgent opens Terminal at login with `claude-autostart.command`. That changes to `AUTOSTART_DIR` (Claude Code does not save folder trust for the home directory, so it has to be a project folder) and runs `claude --continue "<prompt>"` when there is something to check, else `claude --continue`. `--continue` fails when the folder has no earlier session, and the script then starts a new one with the same prompt.
