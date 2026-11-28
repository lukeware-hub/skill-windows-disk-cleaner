# Changelog

## 0.3.0

Learnings from a real cleanup session on Windows 11.

- Accurate estimates: read-only and system files are no longer counted for `Files` items (the cleanup never deletes them); they show as skipped with the cleanup's reason text.
- `%TEMP%` insight: `USR-TEMP` / `SYS-TEMP` notes name the top 5 sub-folders by size and the files newer than 24 h.
- New `NativeCommand` method for dev caches, run through each tool's own command: `DEV-UV` (`uv cache clean`), `DEV-NPMCACHE` (`npm cache clean --force`), `DEV-GOBUILD` (`go clean -cache`), `DEV-GOMOD` (`go clean -modcache`), `DEV-PNPMSTORE` (`pnpm store prune`).
- New `Files` targets: `USR-NPX`, `USR-NPMLOGS`, `USR-PLAYWRIGHT`, `USR-CYPRESS`, `USR-GRADLE`, `SELF-RUNS` (this skill's run folders older than 7 days).
- Profile root leftovers through a narrow `RootFilesOnly` gate with a keep-list: `USR-ATOMICTMP` (Safe, `.claude.json` atomic-write temp files) and `USR-ROOTSCRATCH` (Attention, individual approval, per-file list in the report).
- Git-aware custom paths: repo / worktree / submodule state (dirty, unpushed on every local branch, stash, remotes, linked worktrees) and a workspace summary of child repos. `GitRisk = 'Loss'` items are prefixed `WORK WILL BE LOST:` and need individual approval; the cleanup re-checks git state first.
- Cleanup of approved custom git repos: ReadOnly cleared only for non-system files under `<root>\.git\` (logged `ClearReadOnly`), empty folders removed inside the approved root, `git worktree prune` for deleted worktrees.
- Report section "Big folders not covered (info only)" (`-SkipBigFolders` to skip); never actionable.
- `DOCKER-DISKCAP` report item: Docker data disk type, max size and the `DiskSizeMiB` setting, with guidance; the skill never edits Docker or WSL settings.
- `-ApproveAllSafe` no longer selects custom paths or items that need individual approval.
- Pester tests in `tests/` (`tests\Run-Tests.ps1`).

## 0.2.0

- Docker Desktop and WSL: clean stopped containers, unused images, build cache, long-idle local clusters, WSL system junk, and compact their virtual disks.

## 0.1.0

- First release: the `windows-disk-cleaner` skill as a Claude Code plugin.
