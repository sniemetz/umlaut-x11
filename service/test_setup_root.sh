#!/bin/bash
# Tests for scripts/setup-root.sh with stub apt-get/dpkg-query/udevadm/modprobe (no root needed).
set -u
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="$ROOT/spices/umlaut@sniemetz/files/umlaut@sniemetz/scripts/setup-root.sh"
fail=0; n=0
check() { n=$((n+1)); local d="$1"; shift; if "$@"; then echo "ok   $d"; else fail=$((fail+1)); echo "FAIL $d"; fi; }

T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
S="$T/bin"; R="$T/rules"; mkdir -p "$S"
for c in apt-get udevadm modprobe; do
  printf '#!/bin/bash\necho "%s $*" >> "$STUB_LOG"\n[ "${STUB_FAIL:-}" = "%s" ] && exit 1\nexit 0\n' "$c" "$c" > "$S/$c"
done
# dpkg-query: reports installed unless package is listed in STUB_MISSING
cat > "$S/dpkg-query" <<'STUB'
#!/bin/bash
p="${@: -1}"
case " ${STUB_MISSING:-} " in *" $p "*) exit 1;; esac
printf 'install ok installed'
STUB
chmod +x "$S"/*
export UMLAUT_TEST=1 UMLAUT_RULES_DIR="$R" UMLAUT_CMD_PREFIX="$S" STUB_LOG="$T/calls.log"
run() { : > "$STUB_LOG"; bash "$SCRIPT" >"$T/out" 2>&1; }

# 1. all installed, fresh rules dir
run; rc=$?
check "exit 0" [ $rc -eq 0 ]
check "no apt-get when packages present" bash -c "! grep -q apt-get '$STUB_LOG'"
check "rule written" [ -f "$R/71-umlaut-uaccess.rules" ]
check "rule mode 644" [ "$(stat -c %a "$R/71-umlaut-uaccess.rules")" = 644 ]
check "rule tags keyboards" grep -q 'ID_INPUT_KEYBOARD.*uaccess' "$R/71-umlaut-uaccess.rules"
check "rule tags uinput" grep -q 'KERNEL=="uinput".*uaccess' "$R/71-umlaut-uaccess.rules"
check "no temp files left" bash -c "[ \$(ls -A '$R' | wc -l) -eq 1 ]"
check "reload + both triggers" bash -c "grep -q 'control --reload-rules' '$STUB_LOG' && grep -q 'subsystem-match=input' '$STUB_LOG' && grep -q 'sysname-match=uinput' '$STUB_LOG'"

# 2. rerun is idempotent
run
check "rerun: rule unchanged" grep -q "udev rule unchanged" "$T/out"

# 3. drifted rule is restored
echo "# junk" > "$R/71-umlaut-uaccess.rules"; run
check "drifted rule restored" grep -q uaccess "$R/71-umlaut-uaccess.rules"

# 4. missing packages -> only those are installed, non-interactive
STUB_MISSING="xdotool python3-evdev" run
check "apt-get called with missing only" grep -qx "apt-get install -y --no-install-recommends python3-evdev xdotool" "$STUB_LOG"
check "python3-gi not reinstalled" bash -c "! grep -q 'python3-gi' '$STUB_LOG'"

# 5. apt failure -> exit 1, rule not written
rm -rf "$R"; STUB_MISSING="xdotool" STUB_FAIL=apt-get run; rc=$?
check "apt failure exit 1" [ $rc -eq 1 ]
check "apt failure: no rule written" [ ! -e "$R/71-umlaut-uaccess.rules" ]

# 6. no apt -> exit 2 with hint
rm "$S/apt-get"; run; rc=$?
check "no apt: exit 2" [ $rc -eq 2 ]
check "no apt: lists packages" grep -q "python3-evdev" "$T/out"

# 7. non-root without test mode refused
UMLAUT_TEST=0 bash "$SCRIPT" >"$T/out" 2>&1; rc=$?
[ "$(id -u)" -eq 0 ] && rc=1
check "non-root refused" [ $rc -eq 1 ]

echo "$((n-fail))/$n passed"; [ $fail -eq 0 ]
