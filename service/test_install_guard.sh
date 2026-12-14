#!/bin/bash
# Tests the applet conflict guard extracted from install.sh (no root needed).
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fail=0; n=0
check() { n=$((n+1)); local d="$1"; shift; if "$@"; then echo "ok   $d"; else fail=$((fail+1)); echo "FAIL $d"; fi; }
# shellcheck disable=SC1090
source <(sed -n '/BEGIN applet conflict guard/,/END applet conflict guard/p' "$ROOT/install.sh")
T="$(mktemp -d)"; trap 'rm -rf "$T" "$FAKE_PS"' EXIT
# pgrep stub: the guard's pattern is matched against a fake process list (the real
# machine may legitimately be running the applet's daemon).
FAKE_PS="$(mktemp)"
pgrep() { grep -Eq -- "${@: -1}" "$FAKE_PS"; }
noconf() { ! applet_conflict "$@" >/dev/null; }
H="$T/home"; mkdir -p "$H"; U="$(id -un)"

check "clean home: no conflict" noconf "$H" "$U"
mkdir -p "$H/.local/share/cinnamon/applets/umlaut@sniemetz"
out=$(applet_conflict "$H" "$U"); rc=$?
check "applet dir: conflict" [ $rc -eq 0 ]
check "applet dir: reason shown" bash -c "echo '$out' | grep -q 'applet folder'"
rmdir "$H/.local/share/cinnamon/applets/umlaut@sniemetz"
ln -s /nonexistent "$H/.local/share/cinnamon/applets/umlaut@sniemetz"
check "dangling symlink: conflict" applet_conflict "$H" "$U" >/dev/null
rm "$H/.local/share/cinnamon/applets/umlaut@sniemetz"
mkdir -p "$H/.config/systemd/user"
echo "ExecStart=/x/umlaut@sniemetz/daemon/umlaut_daemon.py" > "$H/.config/systemd/user/umlaut.service"
check "unit pointing into applet: conflict" applet_conflict "$H" "$U" >/dev/null
echo "ExecStart=/usr/local/bin/umlaut-scripts/umlaut_daemon.py" > "$H/.config/systemd/user/umlaut.service"
check "system-style unit: no conflict" noconf "$H" "$U"
rm "$H/.config/systemd/user/umlaut.service"
# running process whose command line contains the applet path
echo "/usr/bin/python3 /home/x/.local/share/cinnamon/applets/umlaut@sniemetz/daemon/umlaut_daemon.py" > "$FAKE_PS"
check "running applet daemon: conflict" applet_conflict "$H" "$U" >/dev/null
echo "/usr/bin/python3 /usr/local/bin/umlaut-scripts/umlaut_daemon.py" > "$FAKE_PS"
check "system daemon running: no conflict" noconf "$H" "$U"
: > "$FAKE_PS"
check "nothing running: no conflict" noconf "$H" "$U"
echo "$((n-fail))/$n passed"; [ $fail -eq 0 ]
