# skill-workspace-cleanup

Dry-run-first cleanup of worktrees, branches, duplicate clones and Docker that never loses work.

Part of [dxbh-skills](https://github.com/dxbh0517/dxbh-skills). Browse all skills at
[skills.dxbh.dev](https://skills.dxbh.dev).

## What it does

Safely reclaim disk and reduce clutter on a machine where coding agents create many git worktrees - classifies worktrees, local branches, duplicate or renamed clones, orphaned worktrees, scratch folders, per-worktree databases and Docker containers, volumes and images as SAFE, REVIEW or KEEP, runs as a dry run first, and only removes SAFE items after confirmation, never touching modified, untracked, unpushed or locked work or running stacks.

Goal: free space and remove confusion without ever losing work. Every action is reversible or provably redundant (the same commits exist on a remote).

## Install

```sh
# 1. skills CLI
npx skills add dxbh0517/skill-workspace-cleanup

# 2. hub installer
git clone https://github.com/dxbh0517/dxbh-skills && ./dxbh-skills/install.sh workspace-cleanup

# 3./4. manual: clone and symlink into your harness's skills folder
git clone https://github.com/dxbh0517/skill-workspace-cleanup
ln -s "$PWD/skill-workspace-cleanup/skills/workspace-cleanup" ~/.claude/skills/workspace-cleanup   # Claude Code
# or ~/.agents/skills/workspace-cleanup, ~/.cursor/skills/workspace-cleanup, ~/.codex/skills/workspace-cleanup
```

## Triggers

Use when the user says "clean up my worktrees", "my disk is full of worktrees", "prune merged branches", "delete old branches", "remove duplicate clones", "docker is using too much space", "agent worktrees keep piling up", or "schedule a weekly cleanup".

Not for organising which folders projects live in (project-registry) or deleting cloud resources (infra-audit, environment-model).

Works alongside [project-registry](https://skills.dxbh.dev/skills/project-registry), [project-bootstrap](https://skills.dxbh.dev/skills/project-bootstrap) if installed; it does not need them.

## Requirements

- `git`
- `bash>=4`
- Harnesses: Claude Code, Codex, Cursor, T3 Code.

## Privacy

`scripts/audit-workspace.sh` is read-only unless you pass `--apply`, and then removes only items classified SAFE, re-checking each first. It never deletes secret files it finds; it reports their paths.

## Development

```sh
python3 tools/check_skill.py
bash tests/run.sh
```

## License

MIT
