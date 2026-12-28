#!/usr/bin/env bash
# Tests for check_merge_gate.py. Run from the repo root.
set -euo pipefail
repo_root=$PWD
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
work="$tmp/work"
other="$tmp/work-other"
mkdir -p "$work" "$other"
run() { (cd "$work" && uv run --no-build --project "$repo_root/tools" python "$repo_root/scripts/check_merge_gate.py" "$1" ci-ok) >/dev/null 2>&1; }

printf 'jobs:\n  a: {}\n  b: {}\n  ci-ok:\n    needs: [a, b]\n' > "$work/ok.yml"
printf 'jobs:\n  a: {}\n  b: {}\n  ci-ok:\n    needs: [a]\n' > "$work/missing.yml"
printf 'jobs:\n  a: {}\n  ci-ok:\n    needs: a\n' > "$work/string.yml"
printf 'jobs:\n  a: {}\n' > "$work/nogate.yml"
printf 'jobs:\n  a: {}\n  ci-ok:\n    needs: [a]\n' > "$other/ok.yml"
ln -s "$other/ok.yml" "$work/escape.yml"

run ok.yml || { echo "FAIL: complete needs rejected"; exit 1; }
run string.yml || { echo "FAIL: string needs rejected"; exit 1; }
if run missing.yml; then echo "FAIL: missing job accepted"; exit 1; fi
if run nogate.yml; then echo "FAIL: missing gate accepted"; exit 1; fi
if run ../work-other/ok.yml; then echo "FAIL: parent path traversal accepted"; exit 1; fi
if run "$other/ok.yml"; then echo "FAIL: absolute path outside cwd accepted"; exit 1; fi
if run escape.yml; then echo "FAIL: symlink outside cwd accepted"; exit 1; fi
echo "check_merge_gate: 7 cases passed"
