---
name: workspace-cleanup
description: Safely reclaim disk and reduce clutter on a machine where coding agents create many git worktrees - classifies worktrees, local branches, duplicate or renamed clones, orphaned worktrees, scratch folders, per-worktree databases and Docker containers, volumes and images as SAFE, REVIEW or KEEP, runs as a dry run first, and only removes SAFE items after confirmation, never touching modified, untracked, unpushed or locked work or running stacks. Use when the user says "clean up my worktrees", "my disk is full of worktrees", "prune merged branches", "delete old branches", "remove duplicate clones", "docker is using too much space", "agent worktrees keep piling up", or "schedule a weekly cleanup". Not for organising which folders projects live in (project-registry) or deleting cloud resources (infra-audit, environment-model).
---

# Workspace cleanup

Goal: free space and remove confusion without ever losing work. Every action
is reversible or provably redundant (the same commits exist on a remote).

## Rules

1. **Dry run first, always.** Show the classified list and totals; act only
   after the user approves, and only on SAFE items. REVIEW items are the
   user's decision, one by one or by explicit group.
2. Never use `git worktree remove --force`, `git branch -D`, `rm -rf` on a
   checkout, `docker system prune -a`, or `docker volume prune` as a bulk
   step. Use the forms that refuse when something would be lost.
3. Modified tracked files, commits on no remote, stashes, locked worktrees,
   and repos with no remote are KEEP. Untracked files are REVIEW (they may be
   notes, generated files, or the only copy of new work).
4. Something recently touched may be in use by a running agent: REVIEW.
5. Never stop or remove a running container or compose project without
   asking; a scratch folder can be the bind-mount source of a live stack.
6. Never delete secret material found during cleanup; report the path and
   move it only to where the user says.
7. Re-check each item immediately before acting (the script does).

## Workflow

### 1. Find the roots

Ask or infer where clones and worktrees live: the code folder(s) and the
agent tools' worktree folders. `git worktree list` in each main clone is the
authority on which worktrees exist; harness folders may also hold orphans.
Note which agent tool "projects" point at which clone: a stale duplicate
clone often owns hundreds of worktrees, and deleting it first orphans them.

### 2. Audit git (read-only)

```bash
bash <this skill>/scripts/audit-workspace.sh --branches <root> [<root> ...]
bash <this skill>/scripts/audit-workspace.sh --branches --tsv <roots> > <scratch>/audit.tsv
```

Options: `--depth N` (search depth, default 3), `--fresh-days N` (default 2;
anything touched more recently is REVIEW), `--fetch` (update remote refs
first; network, writes only remote-tracking refs: ask before using).
Without `--fetch`, "pushed" and "merged" are judged against the last fetch;
say so in the report.

What it classifies:

| Item | SAFE when | Otherwise |
| --- | --- | --- |
| linked worktree | clean, no untracked files, every commit on a remote, merged into the default branch (ancestor or squash-merged), not touched recently | KEEP (modified, unpushed, locked, no remote) or REVIEW (untracked, unmerged, detached, recent) |
| stale worktree metadata (directory gone) | always (prune only edits git metadata) | — |
| orphaned worktree (its git metadata is gone) | never | REVIEW: compare files to the remote by hand |
| clone | never automatically | REVIEW when another clone has the same remote, or the same first commit under a different remote (renamed repo, fork, stale copy) |
| local branch (not checked out) | ancestor of the default branch, nothing unpushed | REVIEW when squash-merged (needs `-D`), KEEP when unpushed |

Edge cases (squash merges, rebases, renamed default branches, stale
remote-tracking refs, submodules, LFS): [references/git-edge-cases.md](references/git-edge-cases.md).

### 3. Audit everything else (read-only)

- Docker: [references/docker.md](references/docker.md) lists read-only
  commands and how to classify containers, volumes, images and build cache.
- Scratch/temp folders: list by last modification, size, and whether any
  container bind-mounts them (`docker inspect` mounts). Older than N days and
  not mounted → SAFE candidate; anything else REVIEW.
- Per-worktree databases: for each repo using them, list databases whose
  worktree no longer exists (project-bootstrap's `ensure-db.sh --list`).
- Secrets on disk: report paths of `*.p12`, `*.key`, `*.pem`, `.env.production`,
  `.env.bak` and similar with permissions; never open them.

### 4. Report and ask

Present one table per category with counts and sizes (`du -sh`, apparent
size), then the decisions needed:

```
SAFE   125 worktrees (86 GB) · 3 stale entries · 138 branches · 45 volumes (2 GB)
REVIEW 39 worktrees (18 GB): 12 pushed-but-unmerged on one feature, 7 orphans, ...
KEEP   37 worktrees with uncommitted edits (list), 13 unpushed branches (list)
Risks: clone A is a renamed duplicate of B and owns 95 worktrees; repoint the
agent tool to B before removing A.
```

Suggest an order: first commit/push anything the user wants to keep, then
repoint tools away from stale clones, then apply SAFE, then decide REVIEW.

### 5. Apply (after approval)

```bash
bash <this skill>/scripts/audit-workspace.sh --branches --apply <roots>
```

It removes SAFE worktrees with `git worktree remove` (no force), prunes stale
metadata, and deletes SAFE branches with `git branch -d`. Docker and scratch
removals are done item by item with the commands in the Docker reference,
using exact names from the approved list.

### 6. Verify and prevent

- Re-run the dry run: SAFE count is 0, KEEP items untouched, disk freed
  (`df -h` before/after).
- Prevent regrowth: a weekly reminder or timer that runs the **dry run** and
  shows the list (never an unattended `--apply` on a machine where agents work),
  "delete branch on merge" on the git host, and the worktree setup/teardown
  hooks from project-bootstrap.

## Hand-offs

Folder layout and which clone is canonical: **project-registry**. Removing a
worktree's database: **project-bootstrap**. Cloud resources: **infra-audit**.
