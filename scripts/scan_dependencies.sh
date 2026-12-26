#!/usr/bin/env bash
# Scans the lockfiles under the current directory with osv-scanner.
# Usage: scan_dependencies.sh <osv-scanner binary> <event name>
#
# On a pull_request it fails only on advisories the PR adds, compared with the base branch, so
# a newly published advisory doesn't fail PRs that have nothing to do with it. On every other
# event (a push to the default branch, the weekly run) it fails on any advisory that names a
# fixed version, and on any malicious package. One with no fix yet is a warning: a red default
# branch that nobody can turn green hides the next real failure.
#
# "Added" means the PR's lockfile has the advisory for a package in more versions than the same
# lockfile on the base branch. A bump from one affected version to another adds nothing.
# When the comparison can't be made, the full scan's result stands.
set -euo pipefail

scanner=$1
event=$2
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

scan() {
  local args=(scan source --recursive)
  # The eval harness lock has a non-standard name, so name it explicitly.
  [ -f evals/run.py.lock ] && args+=(--lockfile "uv.lock:evals/run.py.lock")
  "$scanner" "${args[@]}" "$@" .
}

# Whether osv-scanner's call analysis leaves an advisory group standing.
# shellcheck disable=SC2016 # jq's variables, not the shell's
called='def called: [.experimental_analysis // {} | .[]] as $analysis
  | ($analysis | length) == 0
    or (any($analysis[]; .called) and (any($analysis[]; .unimportant) | not));'

# The advisories that fail the default branch, one line each. A malicious package (MAL-...) has no
# fixed version to wait for: it has to go. Doubt blocks too: an advisory whose details are missing,
# or one that names a fix only for another package or release line. A fix that exists only as a
# commit (a GIT range) can't be installed, so it doesn't count.
blocking() {
  jq -r --arg root "$PWD/" "$called"'
    .results[]? | (.source.path | ltrimstr($root)) as $lockfile
      | .packages[]? | .package as $package | (.vulnerabilities // []) as $details
      | .groups[]? | select(called) | .ids as $ids
      | [$details[] | select(.id as $id | $ids | index($id))] as $known
      | ([$known[].affected[]?.ranges[]? | select(.type != "GIT") | .events[]? | .fixed // empty] | unique) as $fixed
      | select(($fixed | length) > 0 or ($known | length) == 0 or any($ids[]; startswith("MAL-")))
      | "\($ids | join(", ")) in \($package.name) \($package.version) (\($lockfile))"
        + if ($fixed | length) > 0 then ", fixed in \($fixed | join(", "))" else "" end' "$1"
}

# One line per lockfile, package and advisory: a JSON key and the number of affected versions.
# Leaves out code osv-scanner found is never called, which doesn't fail its scan either.
advisories() {
  jq --arg root "$PWD/" "$called"'
    [.results[]? | (.source.path | ltrimstr($root)) as $lockfile
      | .packages[]? | .package as $package
      | .groups[]? | select(called)
      | .ids[]
      | {key: ([$lockfile, $package.ecosystem, $package.name, .] | tojson), version: $package.version}]
    | group_by(.key)
    | map({key: .[0].key, value: (map(.version) | unique | length)})
    | from_entries' "$1"
}

rc=0
scan || rc=$?
# 1 means advisories were found. Anything else but 0 is a scanner error.
if [ "$rc" -ne 1 ]; then exit "$rc"; fi

scan --format json --output-file "$tmp/head.json" >/dev/null 2>&1 || [ $? -eq 1 ]
advisories "$tmp/head.json" > "$tmp/head-advisories.json"
# -e also fails on empty output, so a report that can't be read never passes for a clean one.
if ! jq -e 'length > 0' "$tmp/head-advisories.json" >/dev/null; then
  echo "::error::osv-scanner failed on something other than an advisory."
  exit 1
fi

if [ "$event" != pull_request ]; then
  blockers=$(blocking "$tmp/head.json")
  if [ -n "$blockers" ]; then
    echo "These have to be fixed, removed or accepted in osv-scanner.toml:"
    echo "$blockers"
    echo "::error::A dependency has a known vulnerability with a fixed version, or is malicious. The list is in the log."
    exit 1
  fi
  echo "::warning::None of the advisories listed above names a fixed version yet, so they don't fail this run."
  exit 0
fi

# GitHub checks out a PR as a merge commit whose first parent is the base branch.
if ! git rev-parse --verify --quiet 'HEAD^2' >/dev/null; then
  echo "::error::HEAD is not a merge commit, so there is no base branch to compare with."
  exit 1
fi

git worktree add --quiet --detach "$tmp/base" 'HEAD^1'
cd "$tmp/base"
rc=0
scan --format json --output-file "$tmp/base.json" >"$tmp/base.log" 2>&1 || rc=$?
case $rc in
  0 | 1) advisories "$tmp/base.json" > "$tmp/base-advisories.json" ;;
  128) echo '{}' > "$tmp/base-advisories.json" ;;  # no lockfile on the base branch
  *) cat "$tmp/base.log"; echo "::error::osv-scanner failed on the base branch."; exit "$rc" ;;
esac

added=$(jq -r --slurpfile base "$tmp/base-advisories.json" '
  to_entries[] | select(.value > ($base[0][.key] // 0))
  | .key | fromjson | "\(.[3]) in \(.[2]) (\(.[0]))"' "$tmp/head-advisories.json")
if [ -n "$added" ]; then
  echo "This PR adds:"
  echo "$added"
  echo "::error::This PR adds known-vulnerable dependencies. The list is in the log."
  exit 1
fi
echo "::warning::The base branch already has every advisory listed above, so they don't fail this PR. Those with a fixed version fail the scan on the default branch."
