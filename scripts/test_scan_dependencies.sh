#!/usr/bin/env bash
# Tests for scan_dependencies.sh, with a stub in place of osv-scanner. Run from the repo root.
set -euo pipefail
script=$PWD/scripts/scan_dependencies.sh
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com

# The stub "scans" a file named lock. Each line is: package version advisory [flag]. An advisory names
# a fixed version unless the flag says otherwise: nofix, gitfix (fixed only in a commit), nodetails
# (the scanner gives no details) or uncalled.
# A line "empty" makes the scan report advisories but write nothing.
# A line "exit N" makes the scan fail with that code; no lock file exits 128, as osv-scanner does.
cat > "$tmp/osv-scanner" <<'STUB'
#!/usr/bin/env bash
out=/dev/stdout
while [ $# -gt 0 ]; do [ "$1" = --output-file ] && out=$2; shift; done
[ -f lock ] || exit 128
code=$(awk '$1 == "exit" {print $2}' lock); [ -z "$code" ] || exit "$code"
! grep -qx empty lock || { : > "$out"; exit 1; }
jq -Rn --arg path "$PWD/lock" '{results: [{source: {path: $path}, packages: [inputs | select(. != "") | split(" ")
  | {package: {name: .[0], version: .[1], ecosystem: "PyPI"},
     vulnerabilities: (if .[3] == "nodetails" then [] else [{id: .[2], affected: [{ranges: [
       {type: "GIT", events: ([{introduced: "0"}] + (if .[3] == "gitfix" then [{fixed: "abc"}] else [] end))},
       {type: "ECOSYSTEM", events: ([{introduced: "0"}] + (if .[3] | IN("nofix", "gitfix") then [] else [{fixed: "9.0"}] end))}]}]}] end),
     groups: [{ids: [.[2]]} + (if .[3] == "uncalled" then {experimental_analysis: {(.[2]): {called: false}}} else {} end)]}]}]}' lock > "$out"
! grep -qv -e uncalled -e '^$' lock
STUB
chmod +x "$tmp/osv-scanner"

cases=0
# check <name> <expected exit code> <event> <base lock> <PR lock>; "-" means no lock file.
check() {
  local name=$1 want=$2 event=$3 repo rc=0
  cases=$((cases + 1)); repo=$tmp/repo$cases
  git init -q -b main "$repo"
  (
    cd "$repo"
    [ "$4" = - ] || printf '%s\n' "$4" > lock
    git add -A; git commit -q --allow-empty -m base
    git switch -q -c pr
    if [ "$5" = - ]; then rm -f lock; else printf '%s\n' "$5" > lock; fi
    git add -A; git commit -q --allow-empty -m pr
    [ "${6-}" = no-merge ] || { git switch -q main; git merge -q --no-ff -m merge pr; }
    "$script" "$tmp/osv-scanner" "$event"
  ) > "$tmp/log" 2>&1 || rc=$?
  [ "$rc" -eq "$want" ] || { echo "FAIL: $name: exit $rc, want $want"; cat "$tmp/log"; exit 1; }
}

old='a 1.0 GHSA-1'
check "nothing found" 0 pull_request '' ''
check "a push fails on an advisory the last commit had" 1 push "$old" "$old"
check "the weekly run fails on it too" 1 schedule "$old" "$old"
check "a push passes on an advisory with no fixed version" 0 push "$old nofix" "$old nofix"
check "the weekly run passes on it too" 0 schedule "$old nofix" "$old nofix"
check "a fix that is only a commit doesn't count" 0 push "$old gitfix" "$old gitfix"
check "one fixable advisory among others fails a push" 1 push "$old nofix"$'\nb 1.0 GHSA-2' "$old nofix"$'\nb 1.0 GHSA-2'
check "a malicious package fails a push without a fixed version" 1 push 'a 1.0 MAL-1 nofix' 'a 1.0 MAL-1 nofix'
check "an advisory without details fails a push" 1 push "$old nodetails" "$old nodetails"
check "an empty report fails a push" 1 push '' empty
check "an empty report fails a PR" 1 pull_request '' empty
check "a scanner error on a push fails" 127 push '' 'exit 127'
check "a PR that adds an advisory with no fixed version still fails" 1 pull_request '' "$old nofix"
check "a PR passes on the base branch's advisory" 0 pull_request "$old" "$old"
check "a PR that fixes one of two advisories passes" 0 pull_request "$old"$'\nb 1.0 GHSA-2' "$old"
check "a PR that adds an affected package fails" 1 pull_request "$old" "$old"$'\nb 1.0 GHSA-2'
check "a PR that adds an affected package fails on a clean base" 1 pull_request '' "$old"
check "a PR that adds the first lockfile fails" 1 pull_request - "$old"
check "a bump to a version with a new advisory fails" 1 pull_request "$old" 'a 2.0 GHSA-3'
check "a bump to a version with the same advisory passes" 0 pull_request "$old" 'a 1.1 GHSA-1'
check "a second affected version fails" 1 pull_request "$old" "$old"$'\na 0.9 GHSA-1'
check "an added advisory in code that's never called passes" 0 pull_request "$old" "$old"$'\nb 1.0 GHSA-2 uncalled'
check "an advisory whose code the PR starts calling fails" 1 pull_request 'a 1.0 GHSA-1 uncalled' "$old"
check "a scanner error on the PR fails" 127 pull_request '' 'exit 127'
check "a scanner error on the base branch fails" 127 pull_request 'exit 127' "$old"
check "no lockfile fails as before" 128 pull_request - -
check "a PR checkout that isn't a merge commit fails" 1 pull_request "$old" "$old" no-merge
echo "scan_dependencies: $cases cases passed"
