# Git edge cases in cleanup

| Situation | Effect | Handling |
| --- | --- | --- |
| Squash-merged branch | not an ancestor of the default branch | patch-id match of the branch's total diff against a single commit on the default branch; delete with `-D` only after the user agrees |
| Rebased and merged | different commit ids | same patch-id check per commit (`git cherry <default> <branch>` shows `-` for applied commits) |
| Merged, then more commits added | partially merged | REVIEW: the new commits may be unpushed or unmerged |
| Remote branch deleted after merge | `[gone]` upstream | still check unpushed commits against all remote refs |
| Remote-tracking refs are stale | "pushed" may be wrong | `git fetch --prune` first (ask), or state the fetch time |
| Repo has no remote but old `origin/*` refs | everything looks pushed | treat as no remote: KEEP |
| Renamed repository on the host | two clones with different URLs, same history | detect by first commit; keep the one the tools point at |
| Default branch renamed (`master` → `main`) | `origin/HEAD` missing or stale | `git remote set-head origin -a` (writes a ref; ask) |
| Locked worktree | `git worktree remove` refuses | KEEP; the lock reason is in `git worktree list --porcelain` |
| Worktree on a removable/network drive that is not mounted | shows as prunable | do **not** prune until the drive is mounted again |
| Orphaned worktree (main repo lost its metadata) | `git status` fails inside it | compare files to a remote commit with a temporary index: `GIT_INDEX_FILE=$(mktemp) git --git-dir=<main>/.git --work-tree=<orphan> read-tree <commit> && ... diff-files --stat` |
| Worktree moved by hand | metadata points to old path | `git worktree repair <new-path>` |
| Submodules in a worktree | `worktree remove` refuses with initialized submodules | REVIEW; deinit after checking submodule state |
| Git LFS | objects may exist only locally | `git lfs push --all origin` before removal if unsure |
| Stash | repo-wide, shared by worktrees | never dropped by cleanup |
