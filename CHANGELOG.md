# Changelog

## Unreleased

- `legion-reboot.sh` refuses (exit 5) while another `claude` session runs outside its own process chain; a restart cut two such sessions off on the Legion (2026-10-22). `REBOOT_OTHERS_PROCS` and `REBOOT_OTHERS_OK` in the config.
- `legion-reboot.sh` tries sudo before it records the attempt or quits any app, so a wrong password no longer leaves the apps closed. The check is run with the arguments of the real call, so a sudoers rule such as `/sbin/shutdown -r now *` matches it. An exit trap removes `pending.json` on any stop before the restart (not once `shutdown` has been called): Ctrl-C, a refused dialog, an error, so the next session is not told about a restart that never happened.
- The app that holds the session (found from the process chain) stays open, whatever `REBOOT_KEEP_APPS` says. It is matched by process id, bundle folder and name, so an app whose bundle name differs from its process name (iTerm2) is kept too. Not run on hardware.
- A `tal-prev` left by an earlier run is kept, so a second run cannot save the `false` it set as the original value of `TALLogoutSavesState`.
- `--force` is the only value the third argument takes; any other one is refused.
- The reason and attempt id go to `osascript` as arguments, not into the AppleScript text, so quotes in them no longer break the dialog or run code.
- `reboot-detect.sh` tells one boot from another by `kern.bootsessionuuid`, which is made once per boot, and `legion-reboot.sh` records that id with the attempt. `kern.boottime` moves when the clock is corrected, and every such move was reported as a restart: a false banner, and the pending attempt was put away before its restart. Without an id on both sides the boot times have to agree within 10 seconds.
- `reboot-detect.sh` counts `Kernel-*.panic` files too and names the kernel panics. macOS 26 writes a kernel panic under that name, so the banner said 0 after one.
- `TALLogoutSavesState` is saved before it is switched off; `reboot-detect.sh` puts it back after the restart, and the trap does so if the restart did not happen. Not run on hardware.
- `install.sh` creates `~/Library/LaunchAgents` when it is missing, so `--autostart` can write its plist there.
- Documentation: the autostart default is `--verbose`, not `--dangerously-skip-permissions`; the other-sessions refusal is exit 5.
- `examples/claude-autostart.command` closes idle Terminal windows left from before the reboot and keeps its own window in front.

## 0.1.2

- iTerm2 is in the default keep list next to Terminal. The quit step used to close it, and with it the session running the script, so the restart never happened (Legion N-187, 2026-10-20).

## 0.1.1

- The autostart example keeps Claude Code's permission prompts by default; `--dangerously-skip-permissions` is an opt-in line in the config.

## 0.1.0 (2026-10-19)

- First public version of the scripts used on the Legion 5 15IAX10 Hackintosh since 2026-10-17.
- Settings through `~/.config/legion-reboot/config` or the environment instead of fixed paths: state folder, repo to check, check command, apps to keep, boot guards.
- Boot guard lines are printed only for guards that left a `pending.json`.
- The password is read silently from a terminal; an empty one uses `sudo -n` for a sudoers rule. A failed shutdown removes the pending attempt and exits 4.
