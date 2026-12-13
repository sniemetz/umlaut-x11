#!/bin/bash
# Copy the canonical sources (repo root) into the Spices applet tree.
#   spices/sync.sh           apply: copy files, remove stale files in synced dirs
#   spices/sync.sh --check   report differences, exit 1 if the copies are stale
# Applet-only files (applet.js, metadata.json, po/, ...) are never touched.
set -eu

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DEST="$ROOT/spices/umlaut@sniemetz/files/umlaut@sniemetz"
MODE=apply
case "${1:-}" in
  "") ;;
  --check) MODE=check ;;
  *) echo "usage: $0 [--check]" >&2; exit 2 ;;
esac

# "source|destination (relative to DEST)|file mode"
ENTRIES=(
  "service/umlaut_daemon.py|daemon/umlaut_daemon.py|755"
  "service/umlaut|daemon/umlaut|755"
  "service/umlaut.service|daemon/umlaut.service|644"
  "lib/umlaut_paths.py|daemon/umlaut_paths.py|644"
  "applet/umlaut_config_manager.py|daemon/umlaut_config_manager.py|755"
)
for f in "$ROOT"/config/*.config.json; do ENTRIES+=("config/$(basename "$f")|config/$(basename "$f")|644"); done
for f in "$ROOT"/icons/*.png;          do ENTRIES+=("icons/$(basename "$f")|icons/$(basename "$f")|644"); done

# Directories that are wholly managed by this script (stale files are removed)
MANAGED_DIRS=(daemon config icons)

problems=0
declare -A expected
for e in "${ENTRIES[@]}"; do
  IFS='|' read -r src dst mode <<<"$e"
  expected["$dst"]=1
  s="$ROOT/$src"; d="$DEST/$dst"
  [ -f "$s" ] || { echo "missing source: $src" >&2; exit 1; }
  if [ -f "$d" ] && cmp -s "$s" "$d" && [ "$(stat -c %a "$d")" = "$mode" ]; then continue; fi
  if [ "$MODE" = check ]; then
    echo "stale: $dst"; problems=$((problems + 1))
  else
    install -D -m "$mode" "$s" "$d"; echo "updated: $dst"
  fi
done

for dir in "${MANAGED_DIRS[@]}"; do
  [ -d "$DEST/$dir" ] || continue
  while IFS= read -r -d '' f; do
    rel="${f#"$DEST"/}"
    [ -n "${expected[$rel]:-}" ] && continue
    if [ "$MODE" = check ]; then echo "extra: $rel"; problems=$((problems + 1))
    else rm -f "$f"; echo "removed: $rel"; fi
  done < <(find "$DEST/$dir" -type f -not -path "*/__pycache__/*" -print0)
done

if [ "$MODE" = check ]; then
  [ "$problems" -eq 0 ] && echo "in sync" || { echo "$problems difference(s); run spices/sync.sh" >&2; exit 1; }
else
  echo "sync done"
fi
