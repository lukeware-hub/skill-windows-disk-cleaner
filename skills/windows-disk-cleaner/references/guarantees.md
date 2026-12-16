## What the scripts guarantee

- **Protected (Critical, never deleted, never recursed for deletion):** the whole `C:\Windows` tree
  (System32, SysWOW64, WinSxS, SystemApps, Installer, servicing, DriverStore, Boot, registry hives...)
  except a short allowlist; `Program Files`, `Program Files (x86)`; `ProgramData\Microsoft` except WER
  queues; System Volume Information, Recovery, `$WinREAgent`, EFI/boot files, `Config.Msi`;
  `pagefile.sys`, `hiberfil.sys`, `swapfile.sys`; `$Recycle.Bin` and `Windows.old` (native only);
  per user: NTUSER/UsrClass hives, Credentials, Protect (DPAPI), Vault, certificates, WebCache,
  `AppData\Local\Packages`, `.ssh`, `.gnupg`, `.aws`, `.azure`, `.kube`, `.docker`;
  any drive root and any **ancestor** of a protected path (e.g. `C:\Users`).
- **Deletion allowlist under protected roots:** `Windows\Temp`, `SoftwareDistribution\Download`,
  `Minidump`, `LiveKernelReports`, `MEMORY.DMP`, rotated `Logs\CBS` / `Logs\DISM`, WER ReportArchive/Queue/Temp.
  Plus narrow, pattern-restricted entries for the `WIN-*` folders (service temp folders, the nine
  `Windows\Logs\*` sub-folders, `Panther`, `INF`, `Debug`) and, inside each profile, only
  `Packages\*\AC\INetCache`, `AC\Temp` and `TempState`. Each entry carries its own include/exclude
  patterns, minimum age and no-recurse flag, and the per-file gate enforces them, also for custom
  paths (a custom path on `C:\Windows\INF` can still delete only rotated `setupapi.*.log` older than
  30 days). `Packages` stays a critical root: wildcard segments match one path segment, and the
  denylisted system packages (`Microsoft.AAD.BrokerPlugin_*`, `ShellExperienceHost`,
  `StartMenuExperienceHost`, `CloudExperienceHost`, `WindowsStore`, `MicrosoftWindows.Client.*`,
  `Search`, `LockApp`, `SecHealthUI`, ...; full list in `Get-StorePackageDenyList`) stay protected.
  The `Packages` entries only delete files: their folders (app-created `INetCache` buckets) are never
  removed, even when empty (`KeepDirs`).
- **User data** (profile root, Desktop, Documents, Downloads, Pictures, Videos, Music, OneDrive,
  source/repos...) is never Safe; only deleted when the user approved that exact custom item. Narrow
  exceptions: the two `RootFilesOnly` items (loose files in the exact profile root, non-recursive,
  catalog patterns + keep-list, patterns re-read from the catalog at cleanup, never from `plan.json`)
  and built-in `AllowPersonal` dev caches strictly inside a profile (`.gradle\caches`, Attention only).
- Symlinks and junctions are never followed nor deleted; a root that is or passes through one is refused.
- Each approved root is re-checked once before deletion (protection lists, including any protected
  or personal folder inside it, and the symlink/junction chain). Every entry is then checked right
  before deletion: still under the root, not a symlink/junction, not a reserved name (`nul`, `con`,
  trailing dot/space). A file outside its approved root aborts the whole run.
- File targets always run in parallel, one worker per top-level folder (`-ThrottleLimit`, default =
  CPU count), so folders with millions of files finish in minutes instead of days.
- Files in use, read-only/system files and access-denied files are skipped and logged, never forced.
  No ownership changes, no service stops, no process kills. Only exception: an approved `VhdCompact`
  stops Docker Desktop through its own CLI and runs `wsl --shutdown` (graceful, never killed), and
  restarts Docker Desktop afterwards if it was running before.
- **Attributes are never changed, with one narrow, user-approved relaxation:** for an approved
  custom item, a file under the `.git` folder of the item (when it is a repo) or of a repo nested in
  it (the repos listed by the analysis, re-checked through `GitState`) that is ReadOnly and **not**
  System gets ReadOnly cleared right before its deletion (git pack/object files are read-only),
  logged as `ClearReadOnly` in `audit.csv`; if the delete then fails, ReadOnly is put back. Worktree
  and submodule `.git` files hold no objects and get nothing. Never anywhere else, never for System or Hidden handling, never outside the approved root,
  never through symlinks/junctions, never for built-in items, never in `-DryRun` (logged `WouldClear`).
- Custom items: the git state is re-checked right before deletion; any change to what would be lost
  (`GitState`: more commits, edits, stash, ignored files, nested repos), or a folder that became/stopped
  being a repo, is refused ("Git state changed since the analysis"), also when the plan already had a loss. After deletion, folders left empty inside the approved root are removed bottom-up
  (and the root itself, unless it is a user data root such as Downloads), never following
  symlinks/junctions, each logged as `RemoveEmptyDir`. For a deleted worktree (the item itself, or a
  worktree nested in it whose parent repo is outside), its own admin folder
  (`<parent>\.git\worktrees\<name>`, the one whose `gitdir` points at it) is removed, logged as
  `RemoveWorktreeAdmin`; never `git worktree prune`, which would also drop other worktrees that are
  offline. A locked worktree's metadata is left alone.
- `NativeCommand` items run only the catalog's command (`uv cache clean`, `npm cache clean --force`,
  `go clean -cache`, `go clean -modcache`, `pnpm store prune`) for the current user, after re-checking
  that the tool still reports the approved folder and that the folder is not protected or a
  symlink/junction. The tool process is never killed (a 1-hour timeout reports an error and leaves it).
- The current run folder is never walked by any item (analysis `-OutDir`, cleanup plan folder).
- Never edited: Docker Desktop `settings-store.json` and `.wslconfig`. The Docker data disk is never
  deleted, recreated or reset.
- **The registry is never edited, except one value:** an approved `CleanMgr` run (admin only) writes
  `StateFlags0651` (DWORD 2) under the approved handlers' keys of `VolumeCaches`, runs
  `cleanmgr.exe /sagerun:0651` once, and in a `finally` block puts back the previous value or removes
  the one it created, also when cleanmgr fails. Before any write the previous values are saved in a
  journal (`cleanmgr-stateflags-journal.json` in the skill data folder); if the run is killed before
  its `finally`, the next run restores them from the journal first (`RegistryRestore`, reason
  `orphaned journal`) and then removes it. A journal that cannot be written or used refuses the run.
  The journal is written atomically (`<journal>.tmp`, then moved into place), so a crash never leaves
  a half-written one; a stale `.tmp` is deleted by the next run. Only one real run at a time: a named
  mutex (`Global\WindowsDiskCleaner-CleanMgr`) refuses a second run, and nothing is written for it.
  `-DryRun` and the recovery plan take no lock and write nothing. Only a journal for slot 0651 with
  known value kinds is ever used for a restore.
  `-RecoverCleanMgr -Confirmed -ExpectSource <Journal|Scan> -ExpectActions <n>` (admin only) applies
  only the journal's own restores or, with no usable journal, removes `StateFlags0651` values of kind
  DWORD 2; any other value is kept. It is refused, with nothing written, when the source or the number
  of changes differs from the approved plan, when the journal exists but cannot be read (locked), or
  when the journal path is a directory (never deleted automatically). An unusable journal is renamed
  to `<journal>.unusable-<yyyyMMdd-HHmmss>`, never deleted. A missing handler key is never recreated.
  Without `-Confirmed` it changes nothing.
  Known limitation: the journal lives in the running user's `%LOCALAPPDATA%`, while the lock and the
  `HKLM` values are machine-wide, so a run from another admin account does not see that journal.
  It refuses to run when a handler that was not approved already has `StateFlags0651`, or when any
  handler key under `VolumeCaches` cannot be read for that check. Handler names come from the catalog, never from `plan.json`.
  Every write/restore is logged in `audit.csv` (`RegistrySet` / `RegistryRestore`). The cleanmgr
  process is never killed (a 2-hour timeout reports and leaves it). `-DryRun` prints
  `would run: cleanmgr /sagerun:0651 (handlers: ...)` and writes nothing.
- Docker: every command uses `--context desktop-linux`, refused unless that context is a local
  `npipe://`; `DOCKER_HOST`/`DOCKER_CONTEXT` are cleared. Remote contexts (ssh/tcp, production)
  are never touched. Running containers, their images, cluster containers and all volumes are
  never removed. Cluster state is re-checked right before a cluster delete.
- Temp targets only touch files older than 24 h; Windows Update downloads older than 10 days; logs 30 days.
- Native mechanisms only for Windows components: `Clear-RecycleBin`, `Delete-DeliveryOptimizationCache`,
  `DISM /Online /Cleanup-Image /StartComponentCleanup` (never `/ResetBase`), `Optimize-VHD` /
  `diskpart compact vdisk` for virtual disks (compacted, never deleted), and the Disk Cleanup handlers
  handler `Active Setup Temp Folders` through `cleanmgr.exe /sagerun`.
- Every analysed item and every file action is written to `audit.csv`
  (`Timestamp,Phase,TargetId,Path,SizeBytes,Risk,Action,Result,Reason`).

