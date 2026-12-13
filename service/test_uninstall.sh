#!/bin/bash
# Tests for scripts/uninstall-user.sh and uninstall-root.sh (stubs, temp HOME, no root).
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$ROOT/spices/sync.sh" >/dev/null
SD="$ROOT/spices/umlaut@sniemetz/files/umlaut@sniemetz/scripts"
fail=0; n=0
check() { n=$((n+1)); local d="$1"; shift; if "$@"; then echo "ok   $d"; else fail=$((fail+1)); echo "FAIL $d"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
S="$T/bin"; mkdir -p "$S"
for c in systemctl udevadm setfacl; do printf '#!/bin/bash\necho "%s $*" >> "$STUB_LOG"\nexit 0\n' "$c" > "$S/$c"; chmod +x "$S/$c"; done
export STUB_LOG="$T/calls.log"

# --- user
H="$T/home"; mkdir -p "$H/.config/systemd/user" "$H/.config/umlaut"
echo x > "$H/.config/systemd/user/umlaut.service"; echo '{}' > "$H/.config/umlaut/settings.config.json"
export HOME="$H" UMLAUT_SYSTEMCTL="$S/systemctl"
bash "$SD/uninstall-user.sh" >"$T/out" 2>&1; rc=$?
check "user: exit 0" [ $rc -eq 0 ]
check "user: unit removed" [ ! -e "$H/.config/systemd/user/umlaut.service" ]
check "user: config kept" [ -f "$H/.config/umlaut/settings.config.json" ]
check "user: stop+disable+reload called" bash -c "grep -q 'stop umlaut' '$STUB_LOG' && grep -q 'disable umlaut' '$STUB_LOG' && grep -q daemon-reload '$STUB_LOG'"
bash "$SD/uninstall-user.sh" >"$T/out" 2>&1; rc=$?
check "user: rerun exit 0" [ $rc -eq 0 ]
check "user: rerun says not present" grep -q "unit not present" "$T/out"

# --- root
R="$T/rules"; mkdir -p "$R"; echo r > "$R/71-umlaut-uaccess.rules"; echo keep > "$R/60-steam.rules"
mkdir -p "$T/dev"; touch "$T/dev/event1" "$T/dev/uinput"
export UMLAUT_TEST=1 UMLAUT_RULES_DIR="$R" UMLAUT_CMD_PREFIX="$S" UMLAUT_DEV_GLOB="$T/dev/event* $T/dev/uinput"
: > "$STUB_LOG"
bash "$SD/uninstall-root.sh" >"$T/out" 2>&1; rc=$?
check "root: exit 0" [ $rc -eq 0 ]
check "root: our rule removed" [ ! -e "$R/71-umlaut-uaccess.rules" ]
check "root: other rules untouched" [ -f "$R/60-steam.rules" ]
check "root: setfacl -b on each device" bash -c "grep -q 'setfacl -b $T/dev/event1' '$STUB_LOG' && grep -q 'setfacl -b $T/dev/uinput' '$STUB_LOG'"
check "root: reload then trigger" bash -c "grep -q 'control --reload-rules' '$STUB_LOG' && grep -q 'sysname-match=uinput' '$STUB_LOG'"
bash "$SD/uninstall-root.sh" >"$T/out" 2>&1; rc=$?
check "root: rerun exit 0" [ $rc -eq 0 ]
rm "$S/setfacl"; bash "$SD/uninstall-root.sh" >"$T/out" 2>&1; rc=$?
check "root: no setfacl still exit 0" [ $rc -eq 0 ]
UMLAUT_TEST=0 bash "$SD/uninstall-root.sh" >"$T/out" 2>&1; rc=$?
[ "$(id -u)" -eq 0 ] && rc=1
check "root: non-root refused" [ $rc -eq 1 ]
echo "$((n-fail))/$n passed"; [ $fail -eq 0 ]
