# skill-windows-disk-cleaner

English | [Português](README.pt-BR.md)

A Claude Code plugin with one skill, `windows-disk-cleaner`: it safely analyzes and frees disk space on
**Windows 11**.

Nothing is deleted without this sequence: **survey, risk report, gain estimate, your explicit confirmation**. Every
action is written to an audit log.

## Contents

- [How it works](#how-it-works)
- [Requirements](#requirements)
- [Install](#install)
- [Use it](#use-it)
- [What it cleans](#what-it-cleans)
- [Developer caches](#developer-caches)
- [Profile folder leftovers](#profile-folder-leftovers)
- [Custom folders and git](#custom-folders-and-git)
- [Docker Desktop and WSL](#docker-desktop-and-wsl)
- [Update and uninstall](#update-and-uninstall)
- [Renamed from windows-disk-cleaner](#renamed-from-windows-disk-cleaner)
- [Limits](#limits)
- [Privacy and safety](#privacy-and-safety)
- [Script reference](#script-reference)
- [Troubleshooting](#troubleshooting)
- [Develop and test](#develop-and-test)
- [License](#license)

## How it works

1. **Diagnosis and analysis** (`Invoke-DiskAnalysis.ps1`, read-only): builds `plan.json`, `report.md` and `audit.csv`.
2. **Report**: items grouped Safe / Attention / Critical, with Id, size and notes, plus the info-only "Big folders not
   covered" section. Critical items are always refused.
3. **Authorization**: you approve exact Ids. Recycle Bin, crash dumps, custom paths, personal folders, profile-root
   scratch files and anything marked "work will be lost" always need individual approval by name.
4. **Estimate and confirmation** (`Invoke-DiskCleanup.ps1` without `-Confirmed` changes nothing): shows the expected
   gain; you confirm.
5. **Execution** (`-Confirmed`): deletes only approved items, in parallel (one worker per top-level folder). Native
   developer-cache items run the tool's own clean command.
6. **Final report**: freed space per item, skipped files and why, disk free space before and after.

Output of every run: `%LOCALAPPDATA%\WindowsDiskCleaner\runs\<timestamp>\` (`plan.json`, `report.md`, `audit.csv`,
`result.json`). Runs older than 7 days are offered for cleanup by the `SELF-RUNS` item.

**Accurate estimates.** The survey counts only what the cleanup can really delete. Read-only and system files are
never altered by the cleanup, so the survey leaves them out of the size and lists them as skipped (`Read-only/system
attribute (not altered)`), together with files newer than the age limit. The estimate is therefore close to the real
gain; files locked by a running app can still lower it.

**Who fills `%TEMP%`.** For Windows temp (`SYS-TEMP`) and each user's `%TEMP%` (`USR-TEMP`), the note shows the 5
biggest sub-folders and how many files (and bytes) are newer than 24 h. Many new files mean an app is still writing
there every day: the note names the folder so you can find the app. Those new files are kept and become eligible one
day later.

## Requirements

| Need | Why |
| --- | --- |
| Windows 11 | the skill targets Windows paths and tools |
| PowerShell 7 (`pwsh`) | runs the analysis and cleanup scripts |
| [Claude Code](https://claude.com/claude-code) | runs the skill |
| Administrator shell (recommended) | without it, system folders and other users' profiles are skipped (reported, never forced); Docker/WSL disk compaction and `Get-VHD` need it |
| `git` on PATH (optional) | checks custom folders for unsaved git work; without it, a git folder is treated as "work will be lost" |
| `uv`, `npm`, `go`, `pnpm` (optional) | each native developer-cache item appears only when its tool is on PATH |
| Pester 5 (only to run the tests) | test suite in `tests/` |

Install PowerShell 7 if `pwsh -v` fails:

```powershell
winget install Microsoft.PowerShell
```

## Install

**Option A: inside Claude Code** (type these in the chat box):

```
/plugin marketplace add lukeware-hub/skill-windows-disk-cleaner
/plugin install skill-windows-disk-cleaner@skill-windows-disk-cleaner
```

**Option B: from a terminal:**

```
claude plugin marketplace add lukeware-hub/skill-windows-disk-cleaner
claude plugin install skill-windows-disk-cleaner@skill-windows-disk-cleaner
```

**Option C: ask Claude.** Say: "install the skill-windows-disk-cleaner plugin from the
lukeware-hub/skill-windows-disk-cleaner marketplace". Claude runs the commands of option B.

Then **start a new Claude Code session** (or restart the app) so the skill is loaded. Check it with
`claude plugin list`: you should see `skill-windows-disk-cleaner@skill-windows-disk-cleaner`, status enabled.

## Use it

Type the slash command, or just ask in natural language ("limpar disco", "C: cheio", "o que posso apagar?"). The
command is `/skill-windows-disk-cleaner:windows-disk-cleaner` followed by one of these:

| Command part | What it does |
| --- | --- |
| `help` | Shows the help. Runs nothing. |
| `analisar` | Read-only survey and report. Can take several minutes. |
| `limpar seguros` | Estimate for every Safe item, then asks to confirm. |
| `limpar 1,6,8` | Same flow for the chosen Ids from the report. |
| `simular 1,6,8` | Dry-run: lists what would be deleted. Deletes nothing. |
| `detalhar 6` | Explains one item (path, size, risk, top sub-folders). |
| `pasta D:\builds` | Surveys only the given folders (git-aware). |
| `status` | Progress of a running survey or the latest run. |
| `relatório` | Shows the latest report and cleanup result again. |

The skill talks in the language of your session (its built-in text is pt-BR). Every reply shows its facts as
plain-language tables, so a non-technical user understands them.

## What it cleans

- Temp files (Windows and every user profile), Windows Update leftovers, error reports, crash dumps, old logs
- Recycle Bin
- Browser and app caches (Chrome, Edge, Brave, Firefox, Teams, Discord, VS Code)
- Developer caches: npm, npx, pip, yarn, NuGet, pnpm, Playwright browsers, Cypress, Gradle, and (through each tool's
  own command) uv, npm, Go build cache, Go module cache, pnpm store
- Leftovers in your profile folder: orphaned `.claude.json` temp copies and old loose scratch files left by agents and
  scripts
- Windows junk (no-impact rule, new items only): old Windows setup/update/debug logs, temp folders of Windows
  services, Remote Desktop cache, troubleshooter and disc-burn leftovers, Store app web cache/temp, and the native
  Disk Cleanup handler `Active Setup Temp Folders` ("Temporary Setup Files": leftovers in `msdownld.tmp` of setup
  programs that are no longer running)
- The skill's own old run logs
- Custom folders you point to, including git repositories and worktrees (checked first: protection, symlinks, running
  programs, services, unsaved git work)
- Docker Desktop: stopped containers, unused images and build cache (local `desktop-linux` context only), plus
  long-idle local k3d/kind clusters
- WSL2 distros: apt cache, old journal files, old `/tmp` files
- Docker and WSL virtual disks (`.vhdx`): compacted so the space freed inside goes back to Windows

It also **reports, without touching**, the big folders no item covers (for example `.cache`, `.claude`) and the size
limit of the Docker data disk. Each item gets a risk class: **Safe**, **Attention** or **Critical**.

## Developer caches

| Key | What | How it is cleaned | After cleaning |
| --- | --- | --- | --- |
| `DEV-UV` | uv package cache (`uv cache dir`) | `uv cache clean` | next `uv sync`/install downloads packages again |
| `DEV-NPMCACHE` | npm `_cacache` (`npm config get cache`) | `npm cache clean --force` | offline installs need the network |
| `DEV-GOBUILD` | Go build cache (`go env GOCACHE`) | `go clean -cache` | next build recompiles everything |
| `DEV-GOMOD` | Go module cache (`go env GOMODCACHE`) | `go clean -modcache` (its files are read-only, so only Go can remove them) | next build downloads modules again |
| `DEV-PNPMSTORE` | pnpm content store (`pnpm store path`) | `pnpm store prune` | removes only packages no project references |
| `USR-NPM` | `npm-cache\_cacache` | file deletion | fallback when `npm` is not on PATH; left out when `DEV-NPMCACHE` exists, so the cache is never counted twice |
| `USR-NPX` | `npm-cache\_npx` (older than 24 h) | file deletion | next `npx` run downloads again |
| `USR-NPMLOGS` | `npm-cache\_logs` (older than 24 h) | file deletion | nothing |
| `USR-PIP`, `USR-YARN`, `USR-NUGET`, `USR-PNPM` | pip, Yarn v1, NuGet HTTP and pnpm metadata caches | file deletion | packages download again |
| `USR-PLAYWRIGHT` | `ms-playwright` browser builds | file deletion | `npx playwright install` downloads them again |
| `USR-CYPRESS` | `Cypress\Cache` binaries | file deletion | next `npm install` / `npx cypress install` downloads again |
| `USR-GRADLE` | `.gradle\caches` | file deletion | next build downloads dependencies again; run `gradle --stop` first |

Native items (`DEV-*`, method `NativeCommand`) are offered only for the user running the survey, only when the tool is
on PATH and its cache folder exists and is not empty. The survey measures the folder read-only; the cleanup measures
it again after the command to report the real gain. The command and its arguments always come from the catalog, never
from `plan.json`. In `-DryRun` the command is printed, never run. A command still running after 1 hour is reported as
an error; its process is not killed. `DEV-NPMCACHE` measures only `_cacache`, because that is all
`npm cache clean --force` empties; `_npx` and `_logs` are the separate `USR-NPX` and `USR-NPMLOGS` items.

## Profile folder leftovers

The profile root is personal data, so the skill normally never deletes there. Two narrow items are the exception. They
look only at **loose files directly in the profile root** (never sub-folders), only by file name pattern, and every
name also passes a fixed keep-list.

| Key | Risk | Matches | Age |
| --- | --- | --- | --- |
| `USR-ATOMICTMP` | Safe | `.claude.json.tmp.*`, `.claude.json.*.tmp` (orphaned temp copies Claude Code leaves when it saves `.claude.json`) | older than 24 h |
| `USR-ROOTSCRATCH` | Attention, individual approval | `*.txt`, `*.log`, `*.out`, `*.err`, `*.tsv`, `*.sha`, `*.tar`, `.claude.json.bak*`, `.claude.json.backup-*` | older than 7 days |

Never matched, whatever the age: `.claude.json`, `.claude.json.backup`, `.gitconfig`, `.npmrc`, `.wslconfig`, shell
histories, `.viminfo`, `skills-lock.json`, `AGENTS.md`, `CLAUDE.md`, any `*.md`, `*.patch`, `*.diff`, registry hives
(`NTUSER*`) and hidden system files. The report lists the files of `USR-ROOTSCRATCH` by name so you can decide.

## Custom folders and git

`pasta <path>` (or `-CustomPath`) checks each folder before offering it: protection lists, symlinks/junctions, file
types, running programs and Windows services that use it. Custom folders always need individual approval.

When the folder is a **git repository or worktree**, the survey also reads its git state (read-only):

- uncommitted changes (`git status --porcelain`)
- commits on **any** local branch that no remote has
- commits only on a detached HEAD
- stash entries
- whether a remote exists
- linked worktrees outside the folder that would break

For a **worktree**, branches and stash live in the parent repository, which is kept, so only uncommitted changes and
detached-HEAD-only commits count as loss. For a **repository**, every item above counts. If git is missing or its
state cannot be read, the folder is treated as a loss.

If anything would be lost, the note starts with **`WORK WILL BE LOST:`**, the plan item gets `GitRisk = 'Loss'`, the
estimate prints `GIT_LOSS=<ids>`, and it can only be approved alone, by name, never in a batch. A clean folder whose
commits all exist on a remote gets `GitRisk = 'None'` and the note says it can be cloned again. Repositories nested at
any depth are checked too, and the note summarizes how many of them would lose work. Git-ignored files that no remote
has (such as `.env` or a local database) count as loss; regenerable ones such as `node_modules` do not. Right before
deletion the cleanup reads the git state again (`GitRecheck` in `audit.csv`).

When an approved git item is deleted:

- Read-only files **inside the `.git` folder** of that folder and of every repository nested in it get the read-only
  attribute cleared right before deletion, so no residue is left. Each one is logged as `ClearReadOnly` in
  `audit.csv`. This is the only place where the skill changes an attribute: never for System files, never outside the
  approved folder, and only for the repositories the analysis listed (the cleanup refuses the item if they changed).
- Empty sub-folders are removed bottom-up (logged as `RemoveEmptyDir`), and the folder itself if it ends empty,
  unless it is a personal folder (such as Documents or Downloads) or a protected location.
- For a worktree, only its own metadata folder in the parent repository is removed, so git forgets the deleted
  worktree. Other worktrees (for example one on a drive that is unplugged) are never touched, and a locked worktree
  is left alone.

### Big folders not covered (info only)

At the end of the survey, the report lists every folder of at least 1 GB directly under each profile,
`AppData\Local` and `AppData\Roaming` that no item covers, with its size (your data folders, such as Documents,
Pictures, Downloads, Desktop, OneDrive, `source` and `repos`, are never measured or listed) and a hint for well-known
names. These rows have no Id and are never deleted. Skip this step, which can be slow, with `-SkipBigFolders`.

## Docker Desktop and WSL

Cleaning inside Docker or a WSL distro frees space **inside its virtual disk only**. Windows gets that space back when
the matching compaction item runs, so approve both together.

| Item | What happens |
| --- | --- |
| Stopped containers | removed one by one with `docker rm`; cluster containers and volumes are kept |
| Unused images | `docker image prune -a`; images used by any container are kept |
| Build cache | `docker builder prune -a`; the next build is slower |
| Local Kubernetes | k3d/kind clusters: running or stopped for less than 30 days are protected; older ones can be deleted with their own CLI after approval by name; Docker Desktop Kubernetes and minikube are report-only |
| Volumes | listed with size; **never deleted** |
| WSL system junk | `apt-get clean`, journal older than 7 days, `/tmp` files older than 24 h; home folders are never touched |
| Compaction | stops Docker Desktop through its own CLI, runs `wsl --shutdown`, then `Optimize-VHD` (fallback `diskpart compact vdisk`); if containers or distros are running, it pauses and asks first; needs an Administrator shell |
| Disk size limit (`DOCKER-DISKCAP`) | report only: type, maximum size and file size of `docker_data.vhdx`, and how the limit works on your backend |

Safety: Docker commands always use the local `desktop-linux` context and refuse remote contexts (ssh/tcp). By default
the survey only measures engines that are already running; it starts Docker Desktop or a stopped distro only with
`-InspectContainers`, after you agree. Do not start Docker when C: is almost full: its virtual disk grows.

### Docker data disk size

With the **WSL 2 backend** (the default), `docker_data.vhdx` is a dynamic disk with a 1 TB maximum, and nothing caps
it below that:

- The Docker Desktop disk limit (`DiskSizeMiB`) applies to the **Hyper-V backend only**. On WSL 2 the Resources page
  says limits are managed by Windows and shows no disk limit.
- `.wslconfig` `[wsl2] defaultVhdSize` does **not** apply to `docker_data.vhdx`. Verified on Docker Desktop 4.100.1
  with WSL 2.7.10: a disk recreated with `defaultVhdSize=100GB` still had a 1024 GB maximum.
- Editing `settings-store.json` by hand is not a fix: on Docker Desktop 4.98 the value was rejected (`converting
  DiskSizeMiB from type float64 to expected int type`).

The file only grows with use. Keep it small with the Docker prune items plus `DOCKER-COMPACT`, regularly. The Hyper-V
backend honors `DiskSizeMiB`, but it loses WSL 2 GPU support. The skill never edits `.wslconfig` or
`settings-store.json`. A full reset (Docker Desktop > Troubleshoot > Clean / Purge data) deletes every image,
container and **volume**; the skill never does it, you run it yourself if you choose to.

## Update and uninstall

Update (then start a new session):

```
claude plugin marketplace update skill-windows-disk-cleaner
claude plugin update skill-windows-disk-cleaner@skill-windows-disk-cleaner
```

Uninstall:

```
claude plugin uninstall skill-windows-disk-cleaner@skill-windows-disk-cleaner
claude plugin marketplace remove skill-windows-disk-cleaner
```

## Renamed from windows-disk-cleaner

Until 0.4.0 this plugin was `windows-disk-cleaner`. If you installed it under that name, remove the old install, then
install it again with the commands above:

```
claude plugin uninstall windows-disk-cleaner@windows-disk-cleaner
claude plugin marketplace remove windows-disk-cleaner
```

The skill itself is the same; only the plugin name changed, so it now shows as
`skill-windows-disk-cleaner:windows-disk-cleaner`. If you had a manual copy in `~/.claude/skills`, remove it so the
skill is not loaded twice.

## Limits

- Windows 11 only. It needs PowerShell 7.
- Without an Administrator shell, system folders and other users' profiles are skipped (reported, never forced).
- Files in use, read-only and access-denied files are skipped, never forced, so the real gain can be lower than the
  estimate.
- Known limitation of `CM-SETUPTMP`: the registry journal is per user (`%LOCALAPPDATA%`) while the lock and the
  registry values are machine-wide, so another admin account does not see it.
- Not offered under the no-impact rule: the Disk Cleanup handler `Windows Upgrade Log Files`.

See the [release notes](https://github.com/lukeware-hub/skill-windows-disk-cleaner/releases) and `CHANGELOG.md` for what
each version changed.

## Privacy and safety

- Never deleted: `C:\Windows` (except Temp, Update downloads, dumps, old logs and the restricted Windows junk folders
  below), Program Files, boot and recovery, registry hives, `pagefile.sys`, `hiberfil.sys`, credentials, `.ssh`,
  `.gnupg`, cloud CLI configs and personal data without approval.
- The profile root is touched only by `USR-ATOMICTMP` and `USR-ROOTSCRATCH`: loose files, fixed name patterns, fixed
  keep-list, no sub-folders.
- Symlinks and junctions are never followed or deleted.
- Every file is checked right before deletion. A file outside its approved root aborts the whole run.
- Files in use, read-only and access-denied files are skipped, never forced. One narrow exception: read-only files
  inside the `.git` folder of a git item you approved by name (logged as `ClearReadOnly`). No ownership changes, no
  service stops, no process kills (only an approved virtual disk compaction stops Docker Desktop gracefully and runs
  `wsl --shutdown`).
- Temp files only if older than 24 h, Windows Update downloads older than 10 days, logs older than 30 days,
  profile-root scratch files and old run logs older than 7 days.
- Windows junk folders are pattern-restricted: service temp folders (`ServiceProfiles\LocalService` /
  `NetworkService` and `config\systemprofile` `AppData\Local\Temp`, files older than 24 h), nine `Windows\Logs`
  sub-folders and `Panther` (`*.log *.etl *.txt`, plus `*.cab` in `Logs`, older than 30 days; Panther `*.xml` never),
  rotated `setupapi.*.log` directly in `Windows\INF` and `*.log *.bak` directly in `Windows\Debug` (older than 30
  days), and in each profile only `Packages\*\AC\INetCache`, `AC\Temp` and `TempState` of non-system Store apps
  (files older than 24 h; folders kept). The same limits apply to custom paths.
- The registry is never edited, with one exception: an approved `CM-SETUPTMP` run (admin only) writes
  `StateFlags0651` under the approved Disk Cleanup handler, journals the previous value first, and always restores it
  afterwards (a run killed midway is restored by the next run from the journal). It refuses to run if another handler
  already carries that value or if any handler key cannot be read. If a run is refused or the analysis shows
  `CM-JOURNAL` (an unfinished run), `Invoke-DiskCleanup.ps1 -RecoverCleanMgr` (admin; plan first, then `-Confirmed
  -ExpectSource <RECOVERY_SOURCE> -ExpectActions <RECOVERY_PLAN>` with the values the plan printed) restores the
  journal's values or, with no usable journal, removes only `StateFlags0651` values of kind DWORD 2 and keeps any
  other. An unusable journal is renamed to `<journal>.unusable-<date-time>`, never deleted.
- Windows components use native tools only: `Clear-RecycleBin`, `Delete-DeliveryOptimizationCache`,
  `DISM /StartComponentCleanup` (never `/ResetBase`), `cleanmgr /sagerun`. Developer caches with their own clean
  command use that command.
- Anything that would lose unsaved git work is flagged `WORK WILL BE LOST:` and needs approval by name.
- Every run writes an audit log (`audit.csv`) in your local app data folder. Nothing is sent anywhere.

## Script reference

Always call through `pwsh -NoProfile -Command "& '<script>' ..."`: `pwsh -File` does not bind arrays such as
`-CustomPath a,b` or `-Approve 1,2,3`.

`Invoke-DiskAnalysis.ps1` (read-only):

| Parameter | What it does |
| --- | --- |
| `-CustomPath <paths>` | also analyze these folders (git-aware) |
| `-SkipBuiltIn` | only the custom paths |
| `-AnalyzeComponentStore` | measure the component store with DISM (slow, admin) |
| `-SkipContainers` | skip Docker Desktop and WSL |
| `-InspectContainers` | start Docker Desktop / stopped distros to measure them (deletes nothing) |
| `-SkipBigFolders` | skip the "Big folders not covered" section |
| `-OutDir <folder>` | write the run here instead of `%LOCALAPPDATA%\WindowsDiskCleaner\runs\<timestamp>` |

`Invoke-DiskCleanup.ps1`:

| Parameter | What it does |
| --- | --- |
| `-PlanPath <plan.json>` | plan from the analysis (required) |
| `-Approve <ids>` | item Ids to clean |
| `-ApproveAllSafe` | every Safe built-in item; custom paths and items that need individual approval are never included |
| `-DryRun` | list what would happen, change nothing |
| `-Confirmed` | really delete; only after you confirmed the printed estimate |
| `-ThrottleLimit <n>` | parallel workers for file items (default: CPU count) |
| `-MaxUnexpectedErrors <n>` | abort after this many unexpected errors (default 20) |
| `-AllowShutdown` | let a compaction stop running containers / distros (only after you agree) |

Plan item fields (every item): `GitRisk` (`None`/`Loss`), `GitKind` (`Repo`/`Worktree`/`Submodule`/empty),
`GitParent`, `IndividualApproval`, `RootFilesOnly`, `Exclude`, `ExcludeDirs`, `FileList`. `NativeCommand` items also
carry `Tool`, `Command`, `MeasurePath`; `DOCKER-DISKCAP` carries `VhdType`, `VhdMaxBytes`. Plan top level: `BigFolders`
(info only, outside `Items`, no Id). Estimate output: `GIT_LOSS=<ids>`.

`audit.csv` actions: `ClearReadOnly` (`Done`/`WouldClear`), `RemoveEmptyDir`, `RemoveWorktreeAdmin`
(`Done`/`Skipped`/`Error`/`WouldRun`), `NativeCommand: <cmd>`, `GitRecheck`, `RegistrySet`, `RegistryRestore`; results
`Superseded` and `InfoOnly`.

To add cleanup targets, edit `skills/windows-disk-cleaner/scripts/DiskCleaner.Targets.ps1`. A `Files` target must
point inside the allowlist or outside every protected root, or the analysis reclassifies it as Critical. A
`NativeCommand` target needs `Tool`, `PathArgs` and `CleanArgs` (and `MeasureSub` when the command empties only a
sub-folder).

## Troubleshooting

- **Skill does not show up**: start a new session, then check `claude plugin list`.
- **`pwsh` not found**: install PowerShell 7 (see Requirements) and open a new terminal.
- **System folders or other users skipped**: run Claude Code from an elevated (Administrator) terminal.
- **Survey is slow**: huge `%TEMP%` or cache folders take minutes; wait for the completion notice. Add
  `-SkipBigFolders` to skip the big-folder listing.
- **Real gain lower than the estimate**: files in use, or files written between the survey and the cleanup, are
  skipped.
- **`%TEMP%` fills up again every day**: read the `USR-TEMP` note; it names the sub-folder with the most new files.
- **A developer-cache item is missing**: its tool is not on PATH for the user running the survey, or its cache is
  empty.
- **A git folder says `WORK WILL BE LOST:`**: commit, push or stash-and-push the listed work first, or approve it by
  name knowing it is lost.
- **Docker disk keeps its 1 TB maximum**: expected on WSL 2, see [Docker data disk size](#docker-data-disk-size).

## Develop and test

The suite uses Pester 5 and only creates and deletes files in its own temporary folders.

```powershell
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck   # once
pwsh -NoProfile -File .\tests\Run-Tests.ps1
pwsh -NoProfile -File .\tests\Run-Tests.ps1 -PesterVersion 5.7.1   # pick a specific Pester
claude plugin validate .
```

`Run-Tests.ps1` exits with a non-zero code when a test fails. It runs on Pester 5 and 6 (243 tests in 0.4.0). The tests
cover the protection layer (critical roots, ancestors, personal roots, allowlist, junctions, reserved names),
profile-root matching and its keep-list, the read-only exclusion in estimates, git classification (dirty, unpushed on
another branch, no remote, worktrees), the `.git` read-only handling and empty-folder removal confined to the approved
folder, and native-tool discovery.

Layout:

```
.claude-plugin/        plugin and marketplace manifests
skills/windows-disk-cleaner/
  SKILL.md             skill instructions
  scripts/             analysis, cleanup, safety layer, target catalog, Docker/WSL module
tests/                 Pester 5 suite and Run-Tests.ps1
CHANGELOG.md           version history
```

## License

[MIT](LICENSE)
