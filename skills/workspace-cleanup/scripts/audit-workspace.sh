#!/usr/bin/env bash
# audit-workspace.sh: classify git worktrees, local branches and clones as
# SAFE / REVIEW / KEEP, and (only with --apply) remove the SAFE ones.
#
# Usage:
#   audit-workspace.sh [options] [root ...]
#
# Each root is a directory to scan for git checkouts (main clones and linked
# worktrees) up to --depth levels deep. Default root: the current directory.
#
# Options:
#   --depth N        how deep to look for checkouts under each root (default 3)
#   --branches       also classify local branches of every repo found
#   --fresh-days N   anything touched in the last N days is REVIEW (default 2)
#   --fetch          run `git fetch --prune` in each repo first (network; off by default)
#   --apply          remove SAFE worktrees (`git worktree remove`, never --force),
#                    prune stale worktree metadata, and delete SAFE branches
#                    (`git branch -d`, never -D). Each item is re-checked first.
#   --tsv            machine-readable output: class<TAB>kind<TAB>path<TAB>branch<TAB>reason
#   -h, --help
#
# Classes:
#   KEEP    work would be lost: modified tracked files, commits on no remote,
#           locked worktree, or no remote configured at all
#   REVIEW  nothing provably lost, but a human should decide: untracked files,
#           pushed but unmerged branch, detached HEAD, orphaned worktree,
#           recently touched, duplicate clone
#   SAFE    clean, every commit is on a remote, and merged into the default branch
#
# Never touches main clones, stashes, Docker, databases or files outside git.
# Prints no file contents and no remote credentials.
set -euo pipefail
export GIT_OPTIONAL_LOCKS=0   # read-only scans must not even refresh the index

depth=3 branches=0 fresh_days=2 fetch=0 apply=0 tsv=0
roots=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --depth) depth="$2"; shift 2 ;;
    --branches) branches=1; shift ;;
    --fresh-days) fresh_days="$2"; shift 2 ;;
    --fetch) fetch=1; shift ;;
    --apply) apply=1; shift ;;
    --tsv) tsv=1; shift ;;
    -h|--help) sed -n '2,31p' "$0"; exit 0 ;;
    -*) echo "audit-workspace: unknown option $1" >&2; exit 2 ;;
    *) roots+=("$1"); shift ;;
  esac
done
[[ ${#roots[@]} -gt 0 ]] || roots=(.)

n_safe=0 n_review=0 n_keep=0 n_done=0 n_failed=0
emit() { # class kind path branch reason
  case "$1" in SAFE) n_safe=$((n_safe + 1)) ;; REVIEW) n_review=$((n_review + 1)) ;; KEEP) n_keep=$((n_keep + 1)) ;; esac
  if [[ $tsv -eq 1 ]]; then
    printf '%s\t%s\t%s\t%s\t%s\n' "$@"
  else
    printf '%-7s %-9s %s  [%s]  %s\n' "$@"
  fi
}

# Strip credentials and scheme from a remote URL: host/owner/repo
norm_remote() {
  sed -E 's#^[a-z+]+://##; s#^[^@/]*@##; s#:#/#; s#\.git$##; s#/$##' <<<"$1" | tr '[:upper:]' '[:lower:]'
}

recent() { # path -> 0 if anything at its top level, or its git index, changed in fresh_days
  local p="$1" gd
  [[ $fresh_days -gt 0 ]] || return 1
  gd="$(git -C "$p" rev-parse --absolute-git-dir 2>/dev/null || true)"
  if [[ -n $gd && -n "$(find "$gd/index" "$gd/HEAD" -maxdepth 0 -mtime "-$fresh_days" 2>/dev/null)" ]]; then return 0; fi
  [[ -n "$(find "$p" -mindepth 1 -maxdepth 1 -mtime "-$fresh_days" ! -name .git 2>/dev/null | head -n1)" ]]
}

default_ref() { # common-dir -> origin/<default> (or first remote's HEAD), empty if none
  local g="$1" r d
  r="$(git --git-dir="$g" remote 2>/dev/null | grep -x origin || git --git-dir="$g" remote 2>/dev/null | head -n1 || true)"
  [[ -n $r ]] || return 0
  d="$(git --git-dir="$g" symbolic-ref --quiet --short "refs/remotes/$r/HEAD" 2>/dev/null || true)"
  if [[ -z $d ]]; then
    for c in main master trunk develop; do
      git --git-dir="$g" rev-parse --verify --quiet "refs/remotes/$r/$c" >/dev/null && { d="$r/$c"; break; }
    done
  fi
  printf '%s' "$d"
}

is_merged() { # git-dir branch-ref target-ref; ancestor, or squash-merged (patch-id match)
  local g="$1" b="$2" t="$3" mb pid
  git --git-dir="$g" merge-base --is-ancestor "$b" "$t" 2>/dev/null && return 0
  mb="$(git --git-dir="$g" merge-base "$t" "$b" 2>/dev/null)" || return 1
  pid="$(git --git-dir="$g" diff "$mb" "$b" | git patch-id --stable | cut -d' ' -f1)"
  [[ -n $pid ]] || return 0
  git --git-dir="$g" log -p --no-merges --format='commit %H' "$mb..$t" \
    | git patch-id --stable | cut -d' ' -f1 | grep -xF "$pid" >/dev/null
}

unpushed() { # git-dir ref -> number of commits reachable from ref but from no remote-tracking ref
  git --git-dir="$1" rev-list --count "$2" --not --remotes 2>/dev/null || echo "?"
}

# ---- 1. find checkouts ---------------------------------------------------------
declare -A seen_common=() remote_of=()
checkouts=() orphans=()
for root in "${roots[@]}"; do
  [[ -d $root ]] || { echo "audit-workspace: skip missing root $root" >&2; continue; }
  while IFS= read -r -d '' dotgit; do
    co="$(cd "$(dirname "$dotgit")" && pwd -P)"
    if [[ -f $dotgit ]]; then
      gd="$(sed -n 's/^gitdir: //p' "$dotgit" | head -n1)"
      [[ $gd = /* ]] || gd="$co/$gd"
      if [[ ! -d $gd ]]; then orphans+=("$co"); continue; fi
    fi
    cd_="$(git -C "$co" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || { orphans+=("$co"); continue; }
    checkouts+=("$co")
    seen_common["$cd_"]=1
  done < <(find "$root" -maxdepth "$depth" -name .git \( -type d -o -type f \) -not -path '*/node_modules/*' -print0 2>/dev/null)
done

# ---- 2. per repo: fetch, duplicates ---------------------------------------------
declare -A by_remote=() by_root=()
for g in "${!seen_common[@]}"; do
  root_commit="$(git --git-dir="$g" rev-list --max-parents=0 HEAD 2>/dev/null | tail -n1 || true)"
  [[ -n $root_commit ]] && by_root["$root_commit"]+="$(dirname "$g")|"
  if [[ $fetch -eq 1 ]]; then
    git --git-dir="$g" fetch --all --prune --quiet 2>/dev/null || echo "audit-workspace: fetch failed in $(dirname "$g")" >&2
  fi
  r="$(git --git-dir="$g" remote 2>/dev/null | grep -x origin || git --git-dir="$g" remote 2>/dev/null | head -n1 || true)"
  if [[ -n $r ]]; then
    u="$(norm_remote "$(git --git-dir="$g" remote get-url "$r" 2>/dev/null || true)")"
    remote_of["$g"]="$u"
    by_remote["$u"]+="$(dirname "$g")|"
  fi
done
for u in "${!by_remote[@]}"; do
  IFS='|' read -r -a dups <<<"${by_remote[$u]%|}"
  if [[ ${#dups[@]} -gt 1 ]]; then
    for d in "${dups[@]}"; do emit REVIEW clone "$d" "-" "duplicate clone of $u (${#dups[@]} clones); check which one tools and agents point at before removing any"; done
  fi
done
# Same first commit but different remote URLs: a renamed repo cloned twice, or a fork.
for rc in "${!by_root[@]}"; do
  IFS='|' read -r -a same <<<"${by_root[$rc]%|}"
  [[ ${#same[@]} -gt 1 ]] || continue
  declare -A urls=()
  for d in "${same[@]}"; do urls["${remote_of[$d/.git]:-${remote_of[$d]:-none}}"]=1; done
  if [[ ${#urls[@]} -gt 1 ]]; then
    for d in "${same[@]}"; do emit REVIEW clone "$d" "-" "shares its first commit with ${#same[@]} checkouts under different remotes (renamed repo, fork, or stale copy)"; done
  fi
  unset urls
done

# ---- 3. worktrees -------------------------------------------------------------
classify_worktree() { # sets CLASS and REASON for linked worktree $1 (branch $2, common $3)
  local wt="$1" br="$2" g="$3" def mod untracked up
  CLASS="" REASON=""
  if [[ -z ${remote_of[$g]:-} ]]; then CLASS=KEEP; REASON="repo has no remote configured; cannot prove anything is pushed"; return; fi
  mod="$(git -C "$wt" status --porcelain --untracked-files=no 2>/dev/null | wc -l | tr -d ' ')"
  untracked="$(git -C "$wt" ls-files --others --exclude-standard 2>/dev/null | wc -l | tr -d ' ')"
  if [[ $mod -gt 0 ]]; then CLASS=KEEP; REASON="$mod modified tracked file(s)"; return; fi
  if [[ -z $br ]]; then
    up="$(unpushed "$g" "$(git -C "$wt" rev-parse HEAD)")"
    if [[ $up != 0 ]]; then CLASS=KEEP; REASON="detached HEAD with $up commit(s) on no remote"; return; fi
    CLASS=REVIEW; REASON="detached HEAD (commit is on a remote)"; [[ $untracked -gt 0 ]] && REASON+=", $untracked untracked"; return
  fi
  up="$(unpushed "$g" "refs/heads/$br")"
  if [[ $up != 0 ]]; then CLASS=KEEP; REASON="$up commit(s) on no remote"; return; fi
  if [[ $untracked -gt 0 ]]; then CLASS=REVIEW; REASON="$untracked untracked file(s) (not ignored)"; return; fi
  def="$(default_ref "$g")"
  if [[ -z $def ]]; then CLASS=REVIEW; REASON="no remote default branch found"; return; fi
  if [[ "${def#*/}" == "$br" ]]; then CLASS=REVIEW; REASON="worktree is on the default branch"; return; fi
  if ! is_merged "$g" "refs/heads/$br" "$def"; then CLASS=REVIEW; REASON="pushed but not merged into $def"; return; fi
  if recent "$wt"; then CLASS=REVIEW; REASON="merged, but touched in the last $fresh_days day(s); an agent may still be using it"; return; fi
  CLASS=SAFE; REASON="clean, pushed, merged into $def"
}

for g in "${!seen_common[@]}"; do
  wt="" br="" locked=0 prunable=0 first=1 prune_ok=1
  flush() {
    [[ -n $wt ]] || return 0
    if [[ $first -eq 1 ]]; then first=0; return 0; fi
    if [[ $prunable -eq 1 ]]; then
      if [[ -d "$(dirname "$wt")" ]]; then
        emit SAFE metadata "$wt" "${br:--}" "directory is gone; 'git worktree prune' removes the stale entry"
      else
        prune_ok=0
        emit REVIEW metadata "$wt" "${br:--}" "its parent folder is missing too (unmounted drive?); not pruning this repo"
      fi
      return 0
    fi
    if [[ $locked -eq 1 ]]; then emit KEEP worktree "$wt" "${br:--}" "locked"; return 0; fi
    classify_worktree "$wt" "$br" "$g"
    emit "$CLASS" worktree "$wt" "${br:--}" "$REASON (repo: $(dirname "$g"))"
    if [[ $apply -eq 1 && $CLASS == SAFE ]]; then
      classify_worktree "$wt" "$br" "$g"   # re-check right before acting
      if [[ $CLASS == SAFE ]] && git --git-dir="$g" worktree remove "$wt" 2>/dev/null; then
        n_done=$((n_done + 1)); echo "  removed $wt"
      else
        n_failed=$((n_failed + 1)); echo "  NOT removed $wt (changed since scan, or git refused)"
      fi
    fi
  }
  while IFS= read -r line; do
    case "$line" in
      "worktree "*) flush; wt="${line#worktree }"; br=""; locked=0; prunable=0 ;;
      "branch "*) br="${line#branch refs/heads/}" ;;
      locked*) locked=1 ;;
      prunable*) prunable=1 ;;
    esac
  done < <(git --git-dir="$g" worktree list --porcelain 2>/dev/null)
  flush
  # `git worktree prune` is all-or-nothing per repo: skip it if any missing path looks unmounted.
  if [[ $apply -eq 1 && $prune_ok -eq 1 ]]; then git --git-dir="$g" worktree prune 2>/dev/null || true; fi
done

for g in "${!seen_common[@]}"; do
  ns="$(git --git-dir="$g" stash list 2>/dev/null | wc -l | tr -d ' ')"
  [[ $ns -gt 0 ]] && emit KEEP stash "$(dirname "$g")" "-" "$ns stash entr$([[ $ns -eq 1 ]] && echo y || echo ies) (shared by all its worktrees; never dropped by this script)"
done

for o in "${orphans[@]+"${orphans[@]}"}"; do
  emit REVIEW orphan "$o" "-" "its .git points at metadata that no longer exists; compare its files with the remote by hand before deleting"
done

# ---- 4. branches ----------------------------------------------------------------
if [[ $branches -eq 1 ]]; then
  for g in "${!seen_common[@]}"; do
    [[ -n ${remote_of[$g]:-} ]] || { emit KEEP branches "$(dirname "$g")" "-" "no remote configured; branch checks skipped"; continue; }
    def="$(default_ref "$g")"; [[ -n $def ]] || continue
    declare -A checked_out=()
    while IFS= read -r l; do checked_out["${l#branch refs/heads/}"]=1; done < <(git --git-dir="$g" worktree list --porcelain | grep '^branch ')
    while IFS= read -r b; do
      [[ $b == "${def#*/}" ]] && continue
      [[ -n ${checked_out[$b]:-} ]] && continue
      up="$(unpushed "$g" "refs/heads/$b")"
      if [[ $up != 0 ]]; then emit KEEP branch "$(dirname "$g")" "$b" "$up commit(s) on no remote"; continue; fi
      if git --git-dir="$g" merge-base --is-ancestor "refs/heads/$b" "$def" 2>/dev/null; then
        emit SAFE branch "$(dirname "$g")" "$b" "ancestor of $def"
        if [[ $apply -eq 1 ]]; then
          if git --git-dir="$g" branch -d "$b" >/dev/null 2>&1; then n_done=$((n_done + 1)); else n_failed=$((n_failed + 1)); echo "  NOT deleted $b (git refused)"; fi
        fi
      elif is_merged "$g" "refs/heads/$b" "$def"; then
        emit REVIEW branch "$(dirname "$g")" "$b" "squash-merged into $def (needs 'git branch -D'; delete by hand)"
      fi
    done < <(git --git-dir="$g" for-each-ref --format='%(refname:short)' refs/heads/)
    unset checked_out
  done
fi

echo
if [[ $apply -eq 1 ]]; then
  echo "applied: $n_done done, $n_failed not done. Scan was: SAFE $n_safe, REVIEW $n_review, KEEP $n_keep."
else
  echo "dry run: SAFE $n_safe, REVIEW $n_review, KEEP $n_keep. Nothing was changed. Re-run with --apply to act on SAFE items only."
fi
