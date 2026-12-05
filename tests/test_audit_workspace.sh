#!/usr/bin/env bash
# shellcheck disable=SC2015,SC2086,SC2329  # ok/bad helpers never fail; runner strings split on purpose; trap-invoked cleanup
# Fixture test for skills/workspace-cleanup/scripts/audit-workspace.sh.
# Builds throwaway repos in a temp dir; never touches real checkouts.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd -P)"
script="$here/skills/workspace-cleanup/scripts/audit-workspace.sh"
t="$(mktemp -d)"; trap 'rm -rf "$t"' EXIT
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
g() { git -c init.defaultBranch=main -c advice.detachedHead=false "$@"; }
fail=0
check() { # description, grep pattern, file
  if grep -Eq "$2" "$3"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi
}

# remote + main clone
g init -q --bare "$t/remote.git"
g clone -q "$t/remote.git" "$t/ws/app" 2>/dev/null
cd "$t/ws/app"
echo base > a.txt; g add a.txt; g commit -qm base; g push -q origin main
g remote set-head origin main

mk() { # name: branch + worktree with one commit
  g worktree add -q "$t/ws/wt/$1" -b "$1" main
  echo "$1" > "$t/ws/wt/$1/$1.txt"; g -C "$t/ws/wt/$1" add .; g -C "$t/ws/wt/$1" commit -qm "$1"
}
# merged (ancestor) + pushed + clean -> SAFE
mk merged; g -C "$t/ws/wt/merged" push -q origin merged; g merge -q --ff-only merged; g push -q origin main
# dirty tracked -> KEEP
mk dirty; g -C "$t/ws/wt/dirty" push -q origin dirty; echo changed >> "$t/ws/wt/dirty/a.txt"
# a stash in the main clone -> KEEP stash
echo s >> a.txt; g stash -q
# untracked only -> REVIEW
mk untracked; g -C "$t/ws/wt/untracked" push -q origin untracked; echo x > "$t/ws/wt/untracked/new.txt"
# unpushed commit -> KEEP
mk unpushed
# pushed, not merged -> REVIEW
mk open; g -C "$t/ws/wt/open" push -q origin open
# squash-merged -> SAFE
mk squashed; g -C "$t/ws/wt/squashed" push -q origin squashed
g merge -q --squash squashed; g commit -qm "squash: squashed"; g push -q origin main
# prunable: directory deleted behind git's back
mk gone; g -C "$t/ws/wt/gone" push -q origin gone; rm -rf "$t/ws/wt/gone"
# worktree on a "drive" that is not mounted: parent folder missing -> REVIEW, no prune
g worktree add -q "$t/ws/mnt/drive/wt-unmounted" -b unmounted main; g -C "$t/ws/mnt/drive/wt-unmounted" push -q origin unmounted
mv "$t/ws/mnt" "$t/unmounted-away"
# orphan: a worktree whose metadata is gone
mk orphan; g -C "$t/ws/wt/orphan" push -q origin orphan
rm -rf "$t/ws/app/.git/worktrees/orphan"
# duplicate clone of the same remote
g clone -q "$t/remote.git" "$t/ws/app-copy" 2>/dev/null
# repo with no remote and a worktree
g init -q "$t/ws/local"; (cd "$t/ws/local" && echo l > l.txt && g add . && g commit -qm l && g worktree add -q "$t/ws/wt/local-wt" -b side)
# a merged local branch that is not checked out -> SAFE branch
g branch old-merged merged~0 2>/dev/null || true
g fetch -q origin

out="$t/out.txt"
bash "$script" --fresh-days 0 --branches --depth 3 "$t/ws" > "$out"
cat "$out"
check "merged clean worktree is SAFE"        "^SAFE +worktree +.*/wt/merged " "$out"
check "squash-merged worktree is SAFE"       "^SAFE +worktree +.*/wt/squashed " "$out"
check "dirty worktree is KEEP"               "^KEEP +worktree +.*/wt/dirty .*modified" "$out"
check "untracked-only worktree is REVIEW"    "^REVIEW +worktree +.*/wt/untracked .*untracked" "$out"
check "unpushed worktree is KEEP"            "^KEEP +worktree +.*/wt/unpushed .*no remote" "$out"
check "pushed unmerged worktree is REVIEW"   "^REVIEW +worktree +.*/wt/open .*not merged" "$out"
check "missing directory is SAFE metadata"   "^SAFE +metadata +.*/wt/gone " "$out"
check "unmounted parent is REVIEW"           "^REVIEW +metadata +.*wt-unmounted .*unmounted" "$out"
check "orphan is REVIEW"                     "^REVIEW +orphan +.*/wt/orphan " "$out"
check "duplicate clone flagged"              "^REVIEW +clone +.*app-copy .*duplicate" "$out"
check "no-remote repo worktree is KEEP"      "^KEEP +worktree +.*/wt/local-wt .*no remote" "$out"
check "stash reported as KEEP"            "^KEEP +stash +.*/ws/app .*1 stash entry" "$out"
check "merged branch is SAFE"                "^SAFE +branch +.*\[old-merged\]" "$out"
check "dry run says nothing changed"         "Nothing was changed" "$out"
[[ -d "$t/ws/wt/merged" ]] && echo "ok   dry run removed nothing" || { echo "FAIL dry run removed a worktree"; fail=1; }

# fresh-days: the same merged worktree is REVIEW when recently touched
bash "$script" --depth 3 "$t/ws" > "$t/fresh.txt"
check "recently touched merged worktree is REVIEW" "^REVIEW +worktree +.*/wt/merged .*touched" "$t/fresh.txt"

# apply: only SAFE items go
bash "$script" --fresh-days 0 --branches --apply --depth 3 "$t/ws" > "$t/apply.txt"
for gone in merged squashed; do
  [[ ! -d "$t/ws/wt/$gone" ]] && echo "ok   apply removed $gone" || { echo "FAIL apply kept $gone"; fail=1; }
done
for kept in dirty untracked unpushed open orphan local-wt; do
  [[ -d "$t/ws/wt/$kept" ]] && echo "ok   apply kept $kept" || { echo "FAIL apply removed $kept"; fail=1; }
done
grep -q "changed" "$t/ws/wt/dirty/a.txt" && echo "ok   dirty edit intact" || { echo "FAIL dirty edit lost"; fail=1; }
git -C "$t/ws/app" rev-parse --verify --quiet refs/heads/old-merged >/dev/null && { echo "FAIL merged branch not deleted"; fail=1; } || echo "ok   merged branch deleted"
git -C "$t/ws/app" rev-parse --verify --quiet refs/heads/unpushed >/dev/null && echo "ok   unpushed branch kept" || { echo "FAIL unpushed branch deleted"; fail=1; }
git -C "$t/ws/app" worktree list --porcelain | grep -q "wt-unmounted" && echo "ok   no prune while a path looks unmounted" || { echo "FAIL pruned an unmounted worktree"; fail=1; }
mv "$t/unmounted-away" "$t/ws/mnt"; git -C "$t/ws/app" worktree remove "$t/ws/mnt/drive/wt-unmounted"
bash "$script" --fresh-days 0 --apply --depth 3 "$t/ws" > /dev/null
git -C "$t/ws/app" worktree list --porcelain | grep -q "wt/gone" && { echo "FAIL stale metadata not pruned"; fail=1; } || echo "ok   stale metadata pruned once all paths are present"

exit $fail
