#!/bin/bash
# Tests for spices/.../scripts/setup-user.sh against a temp HOME with a stub systemctl.
# Run: bash service/test_setup_user.sh
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
"$ROOT/spices/sync.sh" >/dev/null
SCRIPT="$ROOT/spices/umlaut@sniemetz/files/umlaut@sniemetz/scripts/setup-user.sh"
BUNDLE="$(dirname "$(dirname "$SCRIPT")")"
fail=0; n=0
ok()  { n=$((n+1)); echo "ok   $*"; }
bad() { n=$((n+1)); fail=$((fail+1)); echo "FAIL $*"; }
check() { local d="$1"; shift; if "$@"; then ok "$d"; else bad "$d"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
cat > "$T/systemctl" <<'STUB'
#!/bin/bash
echo "$*" >> "$STUB_LOG"
if [ "$3" = "is-active" ] || [ "$2" = "is-active" ]; then [ "${STUB_ACTIVE:-0}" = 1 ]; exit; fi
exit 0
STUB
chmod +x "$T/systemctl"
export STUB_LOG="$T/calls.log" UMLAUT_SYSTEMCTL="$T/systemctl"
H="$T/home"; mkdir -p "$H"; export HOME="$H"

# 1. fresh run
out=$(bash "$SCRIPT" 2>&1); rc=$?
check "fresh run exits 0" [ $rc -eq 0 ]
for c in settings shortcuts germanicromance slavic symbols; do
  check "config installed: $c" [ -f "$H/.config/umlaut/$c.config.json" ]
done
check "enabled_sequences seeded" python3 -c "
import json,sys; d=json.load(open('$H/.config/umlaut/settings.config.json'))
sys.exit(0 if 'enabled_sequences' in d and 'settings' not in d['enabled_sequences'] and len(d['enabled_sequences'])>=4 else 1)"
U="$H/.config/systemd/user/umlaut.service"
check "unit ExecStart -> bundled daemon" grep -qxF "ExecStart=$BUNDLE/daemon/umlaut_daemon.py" "$U"
check "unit has PYTHONDONTWRITEBYTECODE" grep -qx "Environment=PYTHONDONTWRITEBYTECODE=1" "$U"
check "unit has no /usr/local path" bash -c "! grep -q /usr/local '$U'"
check "unit keeps StartLimitBurst" grep -q "^StartLimitBurst=" "$U"
check "reload+enable+start called" bash -c "grep -qx -- '--user daemon-reload' '$STUB_LOG' && grep -qx -- '--user enable umlaut' '$STUB_LOG' && grep -qx -- '--user start umlaut' '$STUB_LOG'"

# 2. user edits survive a re-run
echo '{"icon_set":"mine","enabled_sequences":["symbols"]}' > "$H/.config/umlaut/settings.config.json"
echo '{"custom":true}' > "$H/.config/umlaut/symbols.config.json"
: > "$STUB_LOG"
out=$(bash "$SCRIPT" 2>&1); rc=$?
check "rerun exits 0" [ $rc -eq 0 ]
check "settings untouched" grep -q '"icon_set":"mine"' "$H/.config/umlaut/settings.config.json"
check "symbols config untouched" grep -q custom "$H/.config/umlaut/symbols.config.json"
check "unit unchanged on rerun" bash -c "echo '$out' | grep -q 'unit unchanged'"
check "no restart when unit unchanged" bash -c "! grep -q restart '$STUB_LOG'"

# 3. settings without enabled_sequences: seed, keep other keys
echo '{"icon_set":"mine"}' > "$H/.config/umlaut/settings.config.json"
bash "$SCRIPT" >/dev/null 2>&1
check "seed keeps icon_set" python3 -c "
import json,sys; d=json.load(open('$H/.config/umlaut/settings.config.json'))
sys.exit(0 if d.get('icon_set')=='mine' and d.get('enabled_sequences') else 1)"

# 4. changed unit + running service -> restart
echo "# stale" >> "$U"; : > "$STUB_LOG"
STUB_ACTIVE=1 bash "$SCRIPT" >/dev/null 2>&1
check "stale unit rewritten" bash -c "! grep -q '# stale' '$U'"
check "restart when unit changed and active" grep -qx -- '--user restart umlaut' "$STUB_LOG"

# 5. legacy file removed
touch "$H/.config/umlaut/enabled.sequences"; bash "$SCRIPT" >/dev/null 2>&1
check "legacy enabled.sequences removed" [ ! -e "$H/.config/umlaut/enabled.sequences" ]

# 6. cwd independence
check "script works from another cwd" bash -c "cd / && bash '$SCRIPT' >/dev/null 2>&1"

echo "$((n-fail))/$n passed"; [ $fail -eq 0 ]
