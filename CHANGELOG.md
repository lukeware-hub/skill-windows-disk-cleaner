# Changelog

## 0.4.0

Windows junk cleanup under a no-impact rule.

- Fix: native tool output (`Invoke-NativeTool`) is always an array, so a single-line result (for example one cache path) is no longer treated as a string and split into characters.
- No-impact rule for the new Windows items (`WIN-*`, `CM-*`): the skill never deletes anything that impacts Windows or an application (slower boot, lost sign-in or offline data, lost rollback/repair/diagnosis). Existing items keep their own warnings and confirmation flow.
- New `Files` items: `WIN-SVCTEMP`, `WIN-LOGS`, `WIN-PANTHER`, `WIN-SETUPAPI`, `WIN-DEBUG`, `WIN-RDPCACHE`, `WIN-ELEVDIAG`, `WIN-BURN`, `WIN-STORETEMP` (Store app `AC\INetCache`, `AC\Temp`, `TempState`; system packages denylisted).
- Pattern-restricted deletion allowlist: entries carry include/exclude patterns, minimum age and no-recurse, enforced by the per-file gate (also for custom paths). `Packages` stays a critical root.
- New `CleanMgr` method: `CM-UPGLOGS` (`Windows Upgrade Log Files`) and `CM-SETUPTMP` (`Temporary Setup Files`) through `cleanmgr.exe /sagerun:0651`, one run for all approved items. The registry is written only at `StateFlags0651` under the approved handlers, always restored, refused when a foreign handler already has that flag; every change goes to `audit.csv` (`RegistrySet` / `RegistryRestore`). The gain is shown as `unknown (cleanmgr)` and measured by the free-space delta.
- System-scope Windows junk items show as report-only rows ("Skipped: needs an elevated shell.") when the shell is not elevated.

## 0.3.0

Learnings from a real cleanup session on Windows 11.

- Accurate estimates: read-only and system files are no longer counted for `Files` items (the cleanup never deletes them); they show as skipped with the cleanup's reason text.
- `%TEMP%` insight: `USR-TEMP` / `SYS-TEMP` notes name the top 5 sub-folders by size and the files newer than 24 h.
- New `NativeCommand` method for dev caches, run through each tool's own command: `DEV-UV` (`uv cache clean`), `DEV-NPMCACHE` (`npm cache clean --force`), `DEV-GOBUILD` (`go clean -cache`), `DEV-GOMOD` (`go clean -modcache`), `DEV-PNPMSTORE` (`pnpm store prune`).
- New `Files` targets: `USR-NPX`, `USR-NPMLOGS`, `USR-PLAYWRIGHT`, `USR-CYPRESS`, `USR-GRADLE`, `SELF-RUNS` (this skill's run folders older than 7 days).
- Profile root leftovers through a narrow `RootFilesOnly` gate with a keep-list: `USR-ATOMICTMP` (Safe, `.claude.json` atomic-write temp files) and `USR-ROOTSCRATCH` (Attention, individual approval, per-file list in the report).
- Git-aware custom paths: repo / worktree / submodule state (dirty, git-ignored files no remote has, unpushed on every local branch, stash, remotes, linked worktrees), a folder inside a repo's working tree, and every repo nested below the path at any depth. `GitRisk = 'Loss'` items are prefixed `WORK WILL BE LOST:` and need individual approval; the cleanup re-checks git state first and refuses any change to what would be lost (`GitState`).
- Native tools and git output are read as UTF-8 (paths with accents work), and stderr is kept apart from stdout so a tool warning is never read as the cache path.
- Cleanup of approved custom git repos: ReadOnly cleared only for non-system files under the `.git\` folder of the item and of each repo nested in it (logged `ClearReadOnly`), so no `.git` residue is left, empty folders removed inside the approved root, only the deleted worktree's own admin folder removed from its parent repo (never `git worktree prune`, which would drop offline worktrees).
- Report section "Big folders not covered (info only)" (`-SkipBigFolders` to skip); never actionable, and user data roots (Documents, OneDrive, ...) are never measured or listed.
- `DOCKER-DISKCAP` report item: Docker data disk type, max size and the `DiskSizeMiB` setting, with guidance; the skill never edits Docker or WSL settings.
- `-ApproveAllSafe` no longer selects custom paths or items that need individual approval.
- Output rule: every reply under the skill presents its facts as plain-language tables (clear columns, risk in words, a "Total" row, warnings in bold above the table), so a non-technical user understands it.
- Pester tests in `tests/` (`tests\Run-Tests.ps1`).

## 0.2.0

- Docker Desktop and WSL: clean stopped containers, unused images, build cache, long-idle local clusters, WSL system junk, and compact their virtual disks.

## 0.1.0

- First release: the `windows-disk-cleaner` skill as a Claude Code plugin.
