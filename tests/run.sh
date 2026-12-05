#!/usr/bin/env bash
# Run every check and test for this skill repo.
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd -P)"
status=0
cd "$here" || exit 1
run() { echo "== $*"; "$@" || status=1; }
run python3 "$here/tools/check_skill.py" "$here"
shopt -s nullglob
sh_files=("$here"/skills/*/scripts/*.sh "$here"/skills/*/assets/*.sh "$here"/tests/*.sh)
if [[ ${#sh_files[@]} -gt 0 ]]; then
  if command -v shellcheck >/dev/null; then run shellcheck -x "${sh_files[@]}"; else echo "== shellcheck not installed; skipped"; fi
fi
for f in "$here"/skills/*/scripts/*.mjs "$here"/skills/*/assets/*.mjs; do run node --check "$f"; done
for f in "$here"/skills/*/assets/*.json; do run python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$f"; done
for t in "$here"/tests/test_*.sh; do run bash "$t"; done
exit $status
