# Cinnamon Applet (Spices) — Plan & Decisions

Status: planning. Nothing implemented. Date: 2026-12-12.

## Goal

- Offer a native Cinnamon applet (JS) as a Spices submission to Linux Mint.
- Keep the current download (this repo, `install.sh`, Python GTK3 tray) as the personal-repo distribution.
- Spices UUID: `umlaut@sniemetz`.

## Decisions

| # | Decision | Choice |
|---|----------|--------|
| 1 | Applet type | Native Cinnamon applet, Spices submission |
| 2 | Python tray applet | Keep (non-Cinnamon desktops, personal-repo download) |
| 3 | Repo layout | Personal repo = full download. Spices tree gets applet pieces only (separate flavor kept in personal repo) |
| 4 | Feature parity | Required: Status, Start, Stop, Restart, Configure…, Quit; 4 states (active/inactive/failed/error); journal error message on failure; icon sets |
| 5 | Icons | Shipped inside the applet folder. Applet reads `icon_set` from `~/.config/umlaut/settings.config.json`, re-read on every poll |
| 6 | Duplicate tray | Mutually exclusive (see below) |
| 7 | Wayland | Parked until Mint 23 ships and Wayland is no longer experimental. Expect an applet refactor then anyway |

## Feature parity — what is impacted

- Menu + state machine: port from `applet/umlaut_applet.py` to `applet.js` (small).
- Failed-state message: `journalctl --user -u umlaut` via `Util.spawnCommandLine`.
- Configure: spawn GTK4 `umlaut_config_manager.py` as child; Quit kills it, SIGTERM-equivalent does not.
- Settings: `icon_set` read from daemon JSON (decision 5). No applet-side duplicate setting.
- Strings: own gettext domain + `po/`, checked with cinnamon-spices-makepot.
- `service/umlaut` (ctl script): `_start_applet` launches the Python tray. Needs guard: skip when Cinnamon applet is loaded/installed.
- `install.sh`: guard for duplicate (below). Update `uninstall.sh` and `PROJECT_STRUCTURE.md`.

## Duplicate-install guard

- Applet on load: if system install exists (`/usr/local/bin/umlaut-scripts`) **or** the Python tray process is running (`pgrep -f umlaut_applet`) → show message "Uninstall the system version first", do not start.
- `install.sh`: if `~/.local/share/cinnamon/applets/umlaut@sniemetz` exists **or** the applet is running → abort with matching message.
- Process check covers an uninstall that did not kill the running tray.
- Limit: an applet cannot block its own installation; it can only act at load time.

## Spices rules (from cinnamon-spices-applets README)

- Layout: `UUID/info.json`, `UUID/screenshot.png`, optional `UUID/README.md`, `UUID/files/UUID/{metadata.json, applet.js, icon.png}`, `po/`.
- Distro packages as dependencies: allowed; applet may offer install via apt/PackageKit + pkexec.
- Not allowed: manual downloads, runtime code fetching, pre-compiled blobs, GSettings schemas.
- Validate with `./validate-spice UUID`. Cinnamon team accepts/rejects, justification in PR.
- Precedent for bundled daemon + privileged setup: `Sensors@claudiux` (ships `SensorsDaemon.sh`, `DisksDaemon.sh`, `pkexec_*.sh`, `lib/checkDependencies.js` with `apt-get install` per distro).

## Privileged setup (input group / uinput)

Current `install.sh` (lines ~101-126): adds user to `input` group, writes `/etc/udev/rules.d/99-umlaut.rules` (`event*` and `uinput`, GROUP=input, MODE=0660), reloads udev. Group change only takes effect after re-login (existing note at line ~274).

A Spices applet cannot run `install.sh` as root at install time. First-run setup would need pkexec scripts (Sensors precedent).

### uaccess test result (2026-12-12, this machine, Mint/Cinnamon 6.6.9, X11)

- Rule tested: `SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_INPUT_KEYBOARD}=="1", TAG+="uaccess"` as `71-umlaut-uaccess-test.rules` (must be < 73; `73-seat-late` applies the ACL).
- Before: no user ACL on `/dev/input/event4`. After `udevadm control --reload-rules` + `udevadm trigger --action=change --subsystem-match=input`: ACL `user:sven:rw-` appeared immediately, no re-login.
- Process run as the user with **only** its primary group (`setpriv --groups=<gid>`, no `input`): opened `/dev/input/event4` (read) and `/dev/uinput` (write) successfully.
- `/dev/uinput` already had a `uaccess` ACL here from Steam's `60-steam-input.rules` (`steam-devices`). Not a Mint default — Umlaut must add its own rule.
- Cleanup gotcha: removing the rule + `trigger --action=change` does **not** remove the stale ACL (builtin `uaccess` only runs when the tag is present). ACL persists until device re-add or reboot; clear manually with `setfacl -b <node>`. Uninstall must account for this (harmless: user already has group access).
- **Test 2 (real daemon, groups dropped via `setpriv`, ACL only):** daemon created the virtual keyboard, grabbed `AT Translated Set 2 keyboard`, passed plain keys through, and compose output (`ä`, `š`) worked. Run as a foreground process, not as a systemd user service.
- **Hotplug proxy:** after a simulated udev `add`, the ACL was re-applied within ~100–200 ms. Daemon hotplug code (`_check_new_devices`, `service/umlaut_daemon.py` ~1205) sleeps only 0.3 s before opening, and swallows failures at debug level → thin margin. **To-do:** retry loop on `PermissionError` (e.g. up to ~2 s).
- **Test 3 (systemd user service, second local user `tester`, never in `input`):** with tester's graphical session already running (second VT via Switch User), rule + service file + dev daemon were installed from the other session. In tester's session: `id` showed no `input`; ACL had moved to `user:tester`; after `systemctl --user daemon-reload && start umlaut` the daemon ran as a real user service, grabbed the keyboard, passed keys through, and compose output (`ï`, `š`) worked. No re-login needed.
  - Service file written after login → needs `systemctl --user daemon-reload` before `enable --now`.
  - uaccess ACL follows the **active session**: sven's session active → ACL on sven; tester's active → ACL on tester (sven's entry gone).
  - Already-open fds survive an ACL move (a running daemon keeps its grab after its session goes inactive), new opens fail with `PermissionError`. On a multi-user machine an inactive session's daemon keeps holding the grab and blocks the active user's daemon (EBUSY). Not an issue on single-user desktops. See open question 10.
  - Test cleanup gotcha: removing rule/files does not stop the running daemon; uninstall must `systemctl --user stop` it (and for other users' sessions this is not possible — document).
- **Hotplug daemon bug found + fixed:** `_check_xdotool()` reset `_inotify_fd = None` after `_setup_inotify()`, so hotplug detection was dead since v1.0. Removed; hotplug now uses a non-blocking pending queue with retry on `PermissionError` (0.3 s settle, 0.2 s retry, 3 s give-up; no threads/timers; `select` wakes at next retry). 7 new unit tests (`service/test_daemon.py`, 48 pass).
- Verdict: uaccess works end-to-end (grab + uinput + output) as a real user service, without group and without re-login.
- Not yet tested: real USB hotplug (retry loop on hardware); exact pkexec installer flow and ordering (rule write → `udevadm trigger` → service enable); ACL applies only to the active-seat user (fine for desktop, not for SSH/headless).

### Implied first-run flow (if uaccess is adopted)

1. Applet detects missing setup (no ACL on keyboard node / no rule file).
2. One pkexec step: write `/etc/udev/rules.d/7x-umlaut.rules` (keyboard `event*` + `uinput` with `TAG+="uaccess"`), `udevadm control --reload-rules`, `udevadm trigger`.
3. Write `~/.config/systemd/user/umlaut.service`, `systemctl --user enable --now umlaut`.
4. No logout/restart. Uninstall: remove rule, `setfacl -b` on nodes (stale ACLs otherwise persist until re-add/reboot).
5. Dependencies (`python3-evdev`, `xdotool`, …) via distro packages, same pkexec step or `checkDependencies`-style helper.

## Wayland (parked)

- evdev grab + uinput re-emit: probably compositor-independent (unverified).
- Blocker is output: `xdotool type` / `xdotool key` (daemon `emit_string`, `emit_unicode_char`).
- Candidates: `wtype` (needs virtual-keyboard protocol; Mutter support unverified), `ydotool`/`dotool` (uinput, layout-dependent Unicode), libei via RemoteDesktop portal (consent prompt; Cinnamon support unverified), IBus/fcitx engine (not researched).
- Also X11-only: `install.sh:9` Wayland block, `Gdk.keyboard_grab` in config manager test drawer, X11 `hardware_keycode` mapping in `key_capture_dialog.py`.
- Cinnamon Wayland: opt-in session; Mint 23 (~Christmas 2026) expected to drop "experimental". JS applet loading on Wayland unverified.

## Repo split design (decided 2026-12-13: A1, B1, C1)

Precedent: YASM (dev repo + `cinnamon-spices-applets` fork, one PR per feature, subject prefix `umlaut@sniemetz: …`, PRs from `sniemetz:<branch>` against `linuxmint:master`).

### A1 — Spices source lives in this repo, mirroring the Spices tree

```
umlaut-x11/
├── (existing root: install.sh, uninstall.sh, lib/, service/, applet/, config/, icons/, tests, docs/)
└── spices/
    ├── sync.sh                         # B1: copies canonical sources into files/umlaut@sniemetz/
    └── umlaut@sniemetz/                # exact copy target for cinnamon-spices-applets/umlaut@sniemetz/
        ├── info.json
        ├── README.md
        ├── screenshot.png
        └── files/umlaut@sniemetz/
            ├── metadata.json           # applet-only (not synced)
            ├── applet.js               # applet-only
            ├── settings-schema.json    # applet-only (if used)
            ├── icon.png                # applet-only
            ├── po/                     # applet-only (gettext)
            ├── scripts/                # applet-only: pkexec setup/uninstall scripts
            ├── daemon/umlaut_daemon.py         # synced from service/
            ├── daemon/umlaut_paths.py          # synced from lib/
            ├── daemon/umlaut                   # synced from service/ (ctl)
            ├── daemon/umlaut_config_manager.py # synced from applet/
            ├── config/*.config.json            # synced from config/
            └── icons/*.png                     # synced from icons/ (possibly trimmed)
```

Not in the Spices tree: `install.sh`, `uninstall.sh`, Python tray (`applet/umlaut_applet.py`), tests, docs, `.remember`.

### B1 — one source of truth

- Canonical = repo root (`lib/`, `service/`, `applet/`, `config/`, `icons/`).
- `spices/sync.sh` copies those into `spices/umlaut@sniemetz/files/umlaut@sniemetz/…`. Copies are committed (Spices needs real files; no symlinks).
- `sync.sh --check` exits non-zero if copies are stale (run before commit / in a test).
- Applet-only files (`applet.js`, `metadata.json`, `po/`, `scripts/`, …) are edited in place and never overwritten by sync.
- Port flow to Spices: branch off `upstream/master` in the fork, `diff -qr` the two `umlaut@sniemetz/` trees, copy differences, commit, PR.

### C1 — paths derived from `__file__`

Same code must run from `/usr/local/bin/umlaut-scripts/` (personal install) and `~/.local/share/cinnamon/applets/umlaut@sniemetz/files/…` (Spices). Places that hard-code the system path today:

- `lib/umlaut_paths.py`: `INSTALL_DIR`, `UMLAUT_CTL`, `SYSTEM_ICON_DIR`, `APPLET_SCRIPT`, `CONFIG_MGR_SCRIPT`, `DAEMON_SCRIPT` → derive from `Path(__file__).resolve().parent`; icon dir = bundled dir if present, else system pixmaps.
- `service/umlaut` (ctl): `sys.path.insert(0, '/usr/local/bin/umlaut-scripts')`, `APPLET_SCRIPT`.
- `service/umlaut.service`: `ExecStart` is generated at setup (applet first-run / `install.sh`) with the actual daemon path.
- `install.sh` / `applet/umlaut_applet.py`: use resolved paths; keep behaviour unchanged for the personal install.
- Layout detail to settle: personal install has flat `umlaut-scripts/`; Spices copy uses `daemon/` subdir — both resolve imports via the script's own directory, so keep modules together in one dir.

**C1 status (2026-12-13): path resolution implemented, not yet committed/installed.**
- `lib/umlaut_paths.py`: `INSTALL_DIR` = own directory when `umlaut_daemon.py` sits beside it, else `/usr/local/bin/umlaut-scripts`; `UMLAUT_CTL` = `INSTALL_DIR/umlaut` if present else `/usr/local/bin/umlaut`; `SYSTEM_ICON_DIR` = bundled `icons/` (beside or one above, never for the system install) else `/usr/share/pixmaps/umlaut`. Source checkout and system install behave exactly as before.
- `service/umlaut` (ctl): also imports `umlaut_paths` from its own dir; `APPLET_SCRIPT` comes from `umlaut_paths` (bundle without a tray script → `_start_applet` is a no-op).
- `applet/umlaut_applet.py`: config manager launched via `CONFIG_MGR_SCRIPT`.
- Tests: `service/test_paths.py` (9 tests, incl. a bundled-layout import in an isolated interpreter); `service/test_daemon.py` still 48 pass.
- Not in C1 (later steps): generating `ExecStart` in `umlaut.service` at setup (`install.sh` still copies the template; first-run script will write it); duplicate-install guard in ctl/`install.sh`; bundled default-config location for first-run copy.
- Found: `applet/umlaut_paths.py` is a stale tracked duplicate of `lib/umlaut_paths.py` (lacks `TEST_MODE_FILE`, older `load_settings`). Contradicts B1 (single source). Decision pending: delete it.

### Applet skeleton status (2026-12-13)

Created under `spices/umlaut@sniemetz/` (uncommitted): `info.json`, `README.md`, `screenshot.png` (placeholder = tray menu shot; replace with a panel screenshot), `files/umlaut@sniemetz/{metadata.json, applet.js, icon.png}`. `./validate-spice umlaut@sniemetz` (run from `spices/`) passes. `applet.js` syntax-checked with `node --check` only — **not yet loaded in Cinnamon**.

Implemented in `applet.js`:
- State machine ported from the tray (`active`, `inactive`, `failed`, `error` + new `setup`, `conflict`); 3 s polling via `systemctl --user is-active umlaut`; sticky failed state with journal error line; `expected_running` error detection.
- Menu: Status, error/info line, Set up…, Start, Stop, Restart, Configure…
- Icons: `icon_set` re-read from `~/.config/umlaut/settings.config.json` on every refresh; lookup user icons dir then bundled `icons/`, falls back to `default` set, then a symbolic theme icon.
- Configure: `pkill` then `python3 <applet>/daemon/umlaut_config_manager.py` (single instance).
- Duplicate guard: `conflict` state if `/usr/local/bin/umlaut-scripts/umlaut_daemon.py` exists or `pgrep -f umlaut_applet.py` finds the tray.
- Start/Stop/Restart call `systemctl --user` directly (the ctl script would also launch the Python tray).

Findings / parity impacts:
- **Spices validator forbids non-ASCII in every `metadata.json` field** (name and description). Listing name is therefore `Umlaut` (not `Ümlaut`); `info.json` matched for consistency. The Ü can still appear in `applet.js` strings, README and translations.
- **Tray "Quit" has no equivalent**: Cinnamon applets are removed via panel edit mode. Dropped on purpose.
- Error dialog → `Main.notifyError`.
- Config manager is not killed on applet removal/reload (tray's SIGTERM behaviour is the same); revisit if it leaves orphans.
- Not done: first-run setup (`_onSetup` is a stub), `sync.sh`/bundled `daemon/`, `icons/`, `config/`, `po/`, settings-schema (none needed so far), `stylesheet`.
- Not tested: loading in Cinnamon (needs system install removed first, or the conflict state shows), vertical panels, `Util.spawnCommandLineAsyncIO` callback types across 6.0–6.6.

### sync.sh status (2026-12-13)

`spices/sync.sh` implemented and tested (`--check` exits 1 on stale/extra files; apply copies, normalizes modes 755/644, removes stale files in `daemon/`, `config/`, `icons/`). Synced: `daemon/{umlaut_daemon.py, umlaut, umlaut.service, umlaut_paths.py, umlaut_config_manager.py}`, `config/*.config.json` (5), `icons/*.png` (108, ~530 KB). `key_capture_dialog.py` is not synced (merged into the config manager; nothing imports it). `validate-spice` still passes with the synced tree.

### Applet test plan (manual, in Cinnamon)

Prereq: system install removed (`./uninstall.sh`, answer N to both prompts), uaccess rule installed, a hand-written unit file pointing at the bundled daemon (first-run setup does not exist yet), applet dir symlinked into `~/.local/share/cinnamon/applets/`. Checks: states (stopped/running), Start/Stop/Restart, compose works, Configure opens the GTK4 manager, icon_set change shows within ~3 s, failed state (invalid settings JSON), conflict state (dummy `/usr/local/bin/umlaut-scripts/umlaut_daemon.py`), no errors in Looking Glass / `~/.xsession-errors`. Afterwards: remove link + rule, `sudo bash install.sh` to restore the personal install.

### Dev workflow

- No dev toggle (decision: functionality is final, tested as the single installed applet).
- Test by symlinking `~/.local/share/cinnamon/applets/umlaut@sniemetz` → `spices/umlaut@sniemetz/files/umlaut@sniemetz`, or copying.
- The system install (Python tray) must be uninstalled first: the duplicate guard makes the applet refuse to start while it exists, and both would write the same `~/.config/systemd/user/umlaut.service` with different `ExecStart` paths.

## First-run setup — todo (started 2026-12-13)

Vertical panel: tested OK (2026-12-13).

Design (pending decisions D1–D4 below). Two scripts in `files/umlaut@sniemetz/scripts/` (applet-only, not synced):
- `setup-root.sh` — run via `pkexec`, constant content, idempotent: install missing distro packages, write `/etc/udev/rules.d/71-umlaut-uaccess.rules`, reload + trigger udev.
- `setup-user.sh` — no privileges: copy default configs (never overwrite), seed `enabled_sequences`, generate `~/.config/systemd/user/umlaut.service` from `daemon/umlaut.service` (ExecStart → bundled daemon, `Environment=PYTHONDONTWRITEBYTECODE=1`), `systemctl --user daemon-reload`, `enable --now`.
- `uninstall-root.sh` / `uninstall-user.sh` — mirror: stop+disable, remove unit, remove rule, `setfacl -b` on event nodes and `/dev/uinput`, keep `~/.config/umlaut`.

Todo:
- [x] D1–D4 decided (suggestions: pkexec constant scripts, apt only, notify+status line, enable+start)
- [x] (security review finding, pre-existing since v1.0) test-mode flag `/tmp/umlaut_test_mode` is world-creatable: another local user can disable all daemons' compose sequences, and daemon startup cleanup can't remove their file (sticky `/tmp`). Availability only. Fix: `$XDG_RUNTIME_DIR/umlaut/test_mode` (dir 0700, fallback when unset) in `lib/umlaut_paths.py` + test; re-sync. Done.
- [x] `scripts/setup-user.sh` + `service/test_setup_user.sh` (22 checks, temp HOME, stub systemctl; not yet run for real)
- [x] `scripts/setup-root.sh` + `service/test_setup_root.sh` (17 checks, stubbed; not yet run for real). Packages: python3-evdev xdotool python3-gi gir1.2-gtk-3.0 (config manager is GTK3, not GTK4). Open: uinput module only modprobed, not persisted via modules-load.d
- [x] applet: dependency check (once at load + after setup: evdev/gi/Gtk3 import, xdotool in PATH), udev-rule file check, unit file check; root step skipped if packages+rule present
- [x] (written, untested in Cinnamon) applet: `_onSetup()` — run root step (pkexec) then user step, with status/notifications and error handling (pkexec cancelled = 126/127, script failure)
- [x] (written, untested) applet: `setup` state shows what is missing
- [x] (written; scripts tested with stubs 14/14, menu untested) `scripts/uninstall-{user,root}.sh` + menu "Remove setup..." (ConfirmDialog; user step first, then pkexec)
- [ ] `spices/` validate + sync check
- [ ] manual test on this machine (remove unit + rule, run setup from the applet) and on `tester` (fresh user, no configs)
- [x] README (Spices) requirements/first-run section (2026-12-14); [ ] doc update

## Open questions to research

1. **Logout avoidance:** ~~can uaccess replace the group?~~ Opening works without group/logout (see test result). Remaining: full daemon run under the user service with ACL only (grab + uinput emit), hotplug, seat switch, uninstall cleanup of stale ACLs. Security trade-off vs. group (any process of the active-seat user can read keystrokes — same as `input` group).
2. **systemd user manager groups:** if group route stays, does `systemctl --user` service pick up the new group without full re-login? (Expectation: no — user manager keeps login-time groups.)
3. **Spices review of privileged setup:** is a pkexec script that edits `/etc/udev/rules.d` and group membership acceptable? Ask in an informal issue/PR before building.
4. **Spices review of bundled daemon:** applet ships Python daemon + GTK4 config manager + service file. Acceptable size/scope? Total icon payload (~45 sets × 3 PNG) vs. limits.
5. **Dependencies:** `python3-evdev`, `xdotool`, `python3-gi`, GTK4 typelibs, `gir1.2-ayatanaappindicator3` (tray only). Exact set for applet-only flavor; detection via `lib/checkDependencies.js`-style helper.
6. **Service file location:** applet writes `~/.config/systemd/user/umlaut.service` on first run — confirm acceptable, plus path of bundled daemon (applet dir vs. `/usr/local/bin`). Paths in `umlaut_paths.py` / `service/umlaut` assume `/usr/local/bin/umlaut-scripts`.
7. **Update path:** how Spices updates (applet files replaced) interact with an already-running daemon and a separate personal-repo install.
8. **Wayland (later):** JS applet loads under Cinnamon Wayland? Output backend choice; test on Mint 22.x Wayland session or Mint 23.
10. **Multi-user / inactive session — DEFERRED (decision 2026-12-12: later, not needed for first Spices submission; option (b) preferred when done).** Effort estimate for (b): ~100 lines + tests (session-id lookup ~15, inotify on `/run/systemd/sessions/` ~25, pause ~15, resume with retry ~15, hotplug-while-paused ~10, unit tests ~50) and one two-user test round like test 3. Risks: handover race (incoming daemon grabs before outgoing ungrabs → EBUSY, needs retry), stuck keys on switch (`force_release_all`), `Display` session ID not right in every setup (SSH, greeter). Original question: should the daemon release (or exit) when its logind session goes inactive? Options: (a) ignore (single-user focus); (b) ungrab on inactive, regrab on active — via logind session `Active` (D-Bus `PropertiesChanged`, or inotify on `/run/systemd/sessions/<id>` `ACTIVE=`); (c) exit and let a restart policy handle it. Needs session-id discovery from a user service (`XDG_SESSION_ID` may be unset; `loginctl show-user -p Display`).
9. **Repo split mechanics:** where the Spices flavor lives in the personal repo (e.g. `spices/umlaut@sniemetz/`) and how it syncs to a fork of cinnamon-spices-applets.

## Security review notes — setup-root.sh (2026-12-13)

- Fixed: env overrides (`UMLAUT_TEST`, `UMLAUT_RULES_DIR`, `UMLAUT_CMD_PREFIX`) are refused when euid 0; fixed `PATH` and `IFS` at top.
- Decided: pkexec of the bundled script is accepted as is (applet code is user-writable by nature); not documented further.
- Acknowledged: `uaccess` on all keyboards + `/dev/uinput` = same exposure as `input` group for the active-seat user (any of their processes can read keystrokes). Decided earlier (uaccess-only); to be stated in the Spices README.

## Observation: touchpad freeze after first setup (2026-12-13)

- First applet setup on this machine (new udev rule): ~1 s after the password prompt the touchpad stopped moving the pointer (clicks and external events fine; X still listed the device as enabled). `xinput disable 9; xinput enable 9` fixed it; toggling the touchpad in Cinnamon settings did not.
- Not reproduced in a second Remove setup → Set up cycle.
- Theory (unconfirmed): libinput "Disable While Typing" stuck because the daemon grabbed the keyboard while libinput still counted a key as down. Test if it recurs: `xinput set-prop <touchpad id> "libinput Disable While Typing Enabled" 0`.
- Candidate mitigation (only if reproducible): daemon waits until no key is held before grabbing (`device.active_keys()`).
- Re-check on `tester` (fresh user, fresh rule).
- Fresh-user test on `tester` (2026-12-13): full setup via applet worked, touchpad unaffected, compose works. Freeze not reproduced (1 of 3 setups on the main account). Treated as one-off; revisit only if it recurs.

## Translations (2026-12-14)

- `po/` ships `umlaut@sniemetz.pot` + `da de es fr hu it nl pt_BR` (same set as YASM). **Machine translation** (Last-Translator says so); all strings are complete sentences with `%s` (no concatenation). `msgfmt --check` clean.
- Regenerate the `.pot`: copy `spices/umlaut@sniemetz` into a scratch dir and run `cinnamon-spices-makepot umlaut@sniemetz` there (it works on cwd); then update `.po` files.
- **Possibly too long** (menu strings longer than the longest English one, 31 chars; checked only by character count, not rendered): conflict label in de/da/nl (33), hu (32), fr (37), pt_BR (38), es/it (42); fr "Suppression de la configuration…" (34). Notifications and the error line wrap, so they are not flagged. Store description is longer than English (110 chars) in es 148, fr 160, hu 136, it 148, pt_BR 142.
- Not yet checked visually in a non-English locale (`LANG=de_DE.UTF-8 cinnamon --replace`).

## Duplicate guard (2026-12-14)

- `install.sh` refuses (exit 1) when the applet is present for the target user: applet folder (incl. dangling symlink), `umlaut.service` referencing `umlaut@sniemetz`, or a running daemon from the applet path. Message: remove setup in applet menu, remove applet, re-run. Tested by `service/test_install_guard.sh` (9 checks, stubbed `pgrep`).
- `service/umlaut` (ctl): does not launch the tray if the applet folder exists.
- Applet side was already in place (conflict state: system dir or tray process).
- Not done: guard in `uninstall.sh` (not needed); no `--force` override.

## Shelved

- Real USB hotplug test (needs spare USB keyboard): shelved 2026-12-14 by user.
- pkexec trust model: not raised proactively; wait for Spices reviewers to comment (precedent: Sensors@claudiux).
