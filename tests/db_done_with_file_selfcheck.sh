#!/bin/bash
# Self-check for db_done_with_file: a success row only counts when its file exists.
set -u
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DB_MODE=local DB_FILE="$(mktemp)" source "$SCRIPT_DIR/db_history.sh"

f=$(mktemp)
pass=0 fail=0
check() { if [[ "$1" == "$2" ]]; then pass=$((pass+1)); else fail=$((fail+1)); echo "FAIL: $3 (got '$1' want '$2')"; fi; }

check "$(db_done_with_file "title|best|success|$f|2026-01-01" && echo y || echo n)" y "success with real file"
check "$(db_done_with_file "title|best|success|/no/such/file|2026-01-01" && echo y || echo n)" n "success but file missing"
check "$(db_done_with_file "title|best|failed||2026-01-01" && echo y || echo n)" n "failed row"
check "$(db_done_with_file "title|best|success||2026-01-01" && echo y || echo n)" n "success with empty path"

echo "db_done_with_file: $pass passed, $fail failed"
rm -f "$f"
[[ $fail -eq 0 ]]
