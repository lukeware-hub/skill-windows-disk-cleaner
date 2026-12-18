# Changelog

## 0.6.1

Fixed: the analysis stopped with an access-denied error when a system folder (DeliveryOptimization cache under ServiceProfiles) could not be read by a non-elevated session. Unreadable folders are now skipped (try/catch around the size measurement).


## 0.6.0

Token cost: the skill is manual-only (`disable-model-invocation: true`, short description), so it never loads into a session unless `/windows-disk-cleaner` is typed. SKILL.md cut from 51 KB to 6 KB; catalog, help, guarantees, custom-path rules, phrases and maintenance moved to `references/`, read on demand. New cost rules: no subagents, never read `plan.json`/`audit.csv` whole.

## 0.5.1

Fixed: a successful cleanup or analysis could end with exit code 128, because git's 'not a repository' code leaked from Invoke-GitRead. The scripts now reset it and exit explicitly: cleanup exits 1 when an item ends in Error or Refused, otherwise 0 (PR #4).

## 0.5.0

Renamed to `skill-windows-disk-cleaner` (repo, marketplace and plugin). Install with
`claude plugin install skill-windows-disk-cleaner@skill-windows-disk-cleaner`. README rewritten (EN and pt-BR).

## 0.4.0

Windows junk cleanup under a no-impact rule.

- Fix: native tool output (`Invoke-NativeTool`) is always an array, so a single-line result (for example one cache path) is no longer treated as a string and split into characters.
- No-impact rule for the new Windows items (`WIN-*`, `CM-*`): the skill never deletes anything that impacts Windows or an application (slower boot, lost sign-in or offline data, lost rollback/repair/diagnosis). Existing items keep their own warnings and confirmation flow.
- New `Files` items: `WIN-SVCTEMP`, `WIN-LOGS`, `WIN-PANTHER`, `WIN-SETUPAPI`, `WIN-DEBUG`, `WIN-RDPCACHE`, `WIN-ELEVDIAG`, `WIN-BURN`, `WIN-STORETEMP` (Store app `AC\INetCache`, `AC\Temp`, `TempState`; system packages denylisted).
- Pattern-restricted deletion allowlist: entries carry include/exclude patterns, minimum age and no-recurse, enforced by the per-file gate (also for custom paths). `Packages` stays a critical root.
- New `CleanMgr` method: `CM-SETUPTMP` (Disk Cleanup handler `Active Setup Temp Folders`, shown as "Temporary Setup Files": files left in `msdownld.tmp` by setup programs that are no longer running) through `cleanmgr.exe /sagerun:0651`, one run for all approved items. The registry is written only at `StateFlags0651` under the approved handlers, always restored, refused when a foreign handler already has that flag or when any handler key cannot be read for that check; every change goes to `audit.csv` (`RegistrySet` / `RegistryRestore`). The previous values are journaled (`cleanmgr-stateflags-journal.json` in the data folder) before any write, so a run killed before its restore is undone by the next run. The gain is shown as `unknown (cleanmgr)` and measured by the free-space delta.
- CleanMgr hardening: the registry journal is written atomically (`<journal>.tmp`, then moved; a stale `.tmp` is removed by the next run), only one real run at a time (named mutex `Global\WindowsDiskCleaner-CleanMgr`, `-DryRun` takes no lock), and a journal is used only for slot 0651 with known value kinds. Refusals about an orphaned journal end with the recovery command.
- New `Invoke-DiskCleanup.ps1 -RecoverCleanMgr [-Confirmed]` (admin): plans, then applies, the recovery of an unfinished run. It restores the journal's values or, with no usable journal, removes only `StateFlags0651` values of kind DWORD 2 and keeps any other. Without `-Confirmed` nothing is changed.
- The analysis shows a report-only `CM-JOURNAL` row (Windows Update, Attention) when a cleanmgr journal is left over.
- Recovery confirms only the approved plan: the plan prints `RECOVERY_SOURCE=<Journal|Scan>` and `RECOVERY_PLAN=<n>`, and `-RecoverCleanMgr -Confirmed` needs `-ExpectSource` and `-ExpectActions` with those values; a state that changed since the plan is refused with nothing written.
- A journal that exists but cannot be read (locked, access denied) refuses the recovery plan and confirmation instead of falling back to a scan; only bad content leads to a scan, and a confirmed scan renames that journal to `<journal>.unusable-<yyyyMMdd-HHmmss>` instead of deleting it.
- A journal entry whose handler key no longer exists is done when it had no previous value and an error when it had one; keys are never recreated. A directory at the journal path refuses runs and recovery and is never deleted automatically.
- Known limitation: the journal lives in the running user's `%LOCALAPPDATA%`, while the lock and the `HKLM` values are machine-wide, so a run from another admin account does not see it.
- Not offered under the no-impact rule: the Disk Cleanup handler `Windows Upgrade Log Files` (loses setup troubleshooting logs, no age limit; `WIN-LOGS` / `WIN-PANTHER` cover old setup logs after 30 days).
- Store app allowlist entries (`Packages\*\AC\INetCache`, `AC\Temp`, `TempState`) delete files only; their folders are never removed (`KeepDirs`).
- Without an elevated shell, a System-scope Windows junk item whose folder exists but cannot be read shows as a report-only row ("Skipped: needs an elevated shell."); folders whose existence cannot be checked without admin are not listed.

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
