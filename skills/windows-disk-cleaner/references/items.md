# Item catalog, cleanmgr recovery, big folders, Docker/WSL
#### Built-in items added in 0.3.0

| Key | Method | Risk | What it does |
|---|---|---|---|
| `USR-TEMP` / `SYS-TEMP` | Files | Safe | As before; the note now names the top 5 sub-folders by size (`(loose files)` = files directly in `%TEMP%`) and how many files/bytes are newer than 24 h, so the app that fills it is visible. |
| `DEV-UV` | NativeCommand | Attention | `uv cache clean`; size = folder from `uv cache dir`. |
| `DEV-NPMCACHE` | NativeCommand | Attention | `npm cache clean --force`; size = `_cacache` (the only part that command empties). Supersedes `USR-NPM`. |
| `DEV-GOBUILD` | NativeCommand | Attention | `go clean -cache`; folder from `go env GOCACHE`. |
| `DEV-GOMOD` | NativeCommand | Attention | `go clean -modcache`; folder from `go env GOMODCACHE`. Its files are read-only, so only this command can remove them. |
| `DEV-PNPMSTORE` | NativeCommand | Attention | `pnpm store prune`; removes only unreferenced packages, real gain is usually lower than the store size. |
| `USR-NPX` / `USR-NPMLOGS` | Files | Attention / Safe | `npm-cache\_npx` (npx packages) and `npm-cache\_logs` (older than 24 h). |
| `USR-PLAYWRIGHT` / `USR-CYPRESS` / `USR-GRADLE` | Files | Attention | `ms-playwright` browsers, `Cypress\Cache`, `{profile}\.gradle\caches`. All re-downloaded on next use; offline runs fail until then. |
| `USR-ATOMICTMP` | Files (profile root) | Safe | `.claude.json.tmp.*` and `.claude.json.*.tmp` directly in the profile folder, older than 24 h (Claude Code atomic-write leftovers). |
| `USR-ROOTSCRATCH` | Files (profile root) | Attention | Loose `*.txt *.log *.out *.err *.tsv *.sha *.tar` plus `.claude.json.bak*` / `.claude.json.backup-*` directly in the profile folder, older than 7 days. **Individual approval**; the report lists up to 30 file names. |
| `SELF-RUNS` | Files | Safe | This skill's own run folders under `%LOCALAPPDATA%\WindowsDiskCleaner\runs` older than 7 days. The current run folder is always excluded. |

`NativeCommand` items are offered only for the current user, when the tool is on PATH and its cache
folder exists and is not empty. The analysis only asks the tool for the folder (read-only) and
measures it. The cleanup takes the command from the catalog (never from `plan.json`), re-checks that
the folder is unchanged, runs it, and reports `FreedBytes` = size before - size after. `-DryRun` only
prints `would run: <command>`. A `Files` target inside a folder a native command covers (e.g.
`npm-cache\_cacache`) is left out so bytes are not counted twice.

Profile root rules: the profile folder (`C:\Users\<u>`) stays a protected personal root. Only the
two `RootFilesOnly` targets above may clean it, and only loose files directly in the exact profile
root (never recursive), matching their patterns, and never a name on the keep-list:
`.claude.json`, `.claude.json.backup`, `.gitconfig`, `.gitconfig.*`, `.npmrc`, `.wslconfig`,
`.bash_history`, `.python_history`, `.node_repl_history`, `.lesshst`, `.viminfo`,
`.git-for-windows-updater`, `skills-lock.json`, `AGENTS.md`, `CLAUDE.md`, `*.md`, `*.patch`, `*.diff`,
`NTUSER*`, `ntuser*`, `desktop.ini`, nor any Hidden+System file. Never propose other profile-root
files for deletion on your own.

#### No-impact rule for Windows junk (items `WIN-*` and `CM-*`)

The skill must never delete anything that impacts Windows or any application through the new
Windows junk items. "Impact" is any change a person or program could notice afterwards: slower boot
or app start, a sign-in asked again, lost offline data, lost ability to roll back, reset, repair,
uninstall or diagnose, or a component an app loads. Junk is only what Windows and apps no longer
read: rotated/old logs, temp files of finished processes, caches that are not used for state. This
is the admission test for every `WIN-*` / `CM-*` item; an item that cannot pass it is not added (so
never propose Prefetch, archived event logs, `IconCache.db`, Store app `LocalCache`, or Disk Cleanup
handlers such as Previous Installations, Device Driver Packages, Update Cleanup, Windows Upgrade Log
Files). It applies only to
these new items: existing items (`SYS-*`, `USR-*`, `DEV-*`, ...) keep their own warnings and
confirmation flow.

#### Built-in items added in 0.4.0 (Windows junk)

Present them to the user grouped as "Lixo do Windows". Without an elevated shell, a System-scope
item whose folder exists but cannot be read is shown as a report-only row ("Skipped: needs an
elevated shell."); folders whose existence cannot be checked without admin (for example under
`ServiceProfiles` or `config\systemprofile`) are not listed at all.

| Key | Method | Risk | What it does |
|---|---|---|---|
| `WIN-SVCTEMP` | Files (System) | Safe | Temp folders of Windows services (`LocalService`, `NetworkService`, `config\systemprofile`), files older than 24 h. |
| `WIN-LOGS` | Files (System) | Safe | `Windows\Logs\<WindowsUpdate, MoSetup, NetSetup, SIH, waasmedic, DPX, WinREAgent, PITR, SetupDiag>`: `*.log *.etl *.txt *.cab` older than 30 days. |
| `WIN-PANTHER` | Files (System) | Safe | `Windows\Panther` setup logs (`*.log *.etl *.txt`) older than 30 days; `*.xml` unattend files never matched. |
| `WIN-SETUPAPI` | Files (System) | Safe | Rotated `setupapi.*.log` directly in `Windows\INF`, older than 30 days; the live `setupapi.dev/app/setup/offline.log` are never matched. |
| `WIN-DEBUG` | Files (System) | Safe | `*.log *.bak` directly in `Windows\Debug`, older than 30 days. |
| `WIN-RDPCACHE` | Files (each profile) | Safe | Remote Desktop image cache (`Terminal Server Client\Cache`), older than 24 h; locked files of an open session are skipped. |
| `WIN-ELEVDIAG` | Files (each profile) | Safe | `AppData\Local\ElevatedDiagnostics`: leftovers of finished troubleshooters, older than 24 h. |
| `WIN-BURN` | Files (each profile) | Safe | `Microsoft\Windows\Burn\Burn`: files staged for a disc burn that never happened, older than 24 h. |
| `WIN-STORETEMP` | Files (each profile) | Attention | Store apps: only `AC\INetCache`, `AC\Temp` and `TempState` of each package, older than 24 h; never `LocalCache`, `LocalState` or settings. Denylisted system packages are not listed. Close the app for the full effect. |
| `CM-SETUPTMP` | CleanMgr | Safe | Native Disk Cleanup handler `Active Setup Temp Folders` (shown by Windows as "Temporary Setup Files"): files left in `msdownld.tmp` by setup programs that are no longer running. |

Not offered: the handler `Windows Upgrade Log Files` (it removes the logs Windows uses to troubleshoot
setup problems, with no age limit; `WIN-LOGS` / `WIN-PANTHER` cover old setup logs after 30 days),
and the handler key named `Temporary Setup Files` (`setupcln.dll`, Windows upgrade staging).

`CleanMgr` items are offered only when the handler key exists under
`HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches`, and need an elevated shell.
Their estimate shows the gain as `unknown (cleanmgr)`: cleanmgr does not report what it would free,
so the real gain is the system-drive free-space delta measured after the run. The cleanup runs `cleanmgr.exe /sagerun:0651` once for all
approved `CM-*` items. Tell the user cleanmgr may show its own progress window and can take a while;
run it with `run_in_background`.

#### Recovering a refused cleanmgr run

A `CleanMgr` run can be refused with a detail that ends in `To recover: run Invoke-DiskCleanup.ps1
-RecoverCleanMgr to see the plan, then again with -Confirmed.` That happens when an orphaned journal cannot be
restored or used (unparsable, from another slot, unknown value kind). A `StateFlags0651` left set on a
non-approved handler also refuses a run (without the recovery hint). Recovery plans the removal of that
value only with `Source Scan` (no usable journal) and only when it is DWORD 2; with a usable journal
(`Source Journal`) the plan holds only the journal's own entries, so that value is not in it. After a
`Source Journal` recovery, run the plan again: it now scans and shows the leftover value. Any value
that is not DWORD 2 is kept: tell the user which handler holds it and that they must clear it themselves,
because the run stays refused until then. The analysis also shows a report-only `CM-JOURNAL` row when the journal file exists
(an earlier cleanmgr run did not finish). Recovery needs an elevated shell.

1. Plan (writes nothing, takes no lock):
   `pwsh -NoProfile -Command "& '$s\Invoke-DiskCleanup.ps1' -RecoverCleanMgr"`.
   It prints one line per action (`[Restore]`, `[Remove]` or `[Keep]`), the `Source` and ends with
   `RECOVERY_SOURCE=<Journal|Scan>` and `RECOVERY_PLAN=<n>` (the number of Restore/Remove actions).
   Keep both values: the confirmation needs them. `Source Journal` restores the values the
   journal saved. `Source Scan` (no usable journal) removes only `StateFlags0651` values of kind DWORD
   with data 2 (what the disk cleaner writes) and keeps every other value (`[Keep]`). When another run
   holds the lock the plan says so; confirm later.
   If the plan prints `RECOVERY_RESULT=Refused` (exit 1) instead, nothing was planned or written. Show
   the detail line in plain language, do not confirm anything, and suggest the fix it names: a journal
   that exists but cannot be read (another program has it open) means close that program or wait, then
   run the plan again; a directory at the journal path must be removed by hand; a busy lock or an
   unreadable handler key means try again after the other run ends.
2. Show the actions as a plain-language table (handler, what is there now, what will happen).
3. Ask with `AskUserQuestion`, naming each action ("Restaurar ... para ...", "Remover o valor DWORD 2 de ...").
   `RECOVERY_PLAN=0` means nothing to do: say so and do not ask.
4. Only after an explicit "yes", with the two values the approved plan printed:
   `pwsh -NoProfile -Command "& '$s\Invoke-DiskCleanup.ps1' -RecoverCleanMgr -Confirmed -ExpectSource <RECOVERY_SOURCE> -ExpectActions <RECOVERY_PLAN>"`.
   `-Confirmed` without both is refused and nothing runs. When the source or the number of changes
   differs from the plan (the state changed since), it prints `RECOVERY_RESULT=Refused` and writes
   nothing: run the plan again and ask again. It prints `RECOVERY_RESULT=<Status>` (`Done` on success).
   A usable journal (and a stale `<journal>.tmp`) is deleted only when every action succeeded (a stale
   `.tmp` always goes); on any error it is kept, so report it and run the plan again. A journal whose
   content cannot be used is never deleted: after a confirmed `Source Scan` recovery it is renamed to
   `<journal>.unusable-<yyyyMMdd-HHmmss>` (the detail names it) and kept as evidence. A journal entry
   whose handler key no longer exists is done when it had no previous value and an error when it had
   one; the key is never recreated.

Never combine `-RecoverCleanMgr` with plan parameters (`-PlanPath`, `-Approve`, ...). It audits to a
`runs\<timestamp>-recover\audit.csv`.

#### Big folders not covered (info only)

After the built-in items the analysis lists immediate sub-folders of every profile, `AppData\Local`
and `AppData\Roaming` that are at least 1 GB and are not covered by any planned item (same path,
ancestor or descendant), skipping protected folders, user data roots (Documents, Pictures,
Downloads, Desktop, OneDrive*, `source`, `repos`, ... are never measured or listed) and
symlinks/junctions. They are in the report
section "Big folders not covered (info only)" and in `plan.json` under `BigFolders`, **never** as plan
items: they have no Id and nothing can approve them. Present them as information with the hint
(e.g. `.cache` = often Hugging Face/pip/model caches, `.claude` = Claude Code sessions). If the user
wants one gone, the route is the owning app, or a separate `pasta <caminho>` survey with its own
approval.

#### Docker Desktop and WSL

The analysis also looks at Docker Desktop (context `desktop-linux` only) and WSL2 distros, unless
`-SkipContainers` is passed. By default it only measures what is **already running**; stopped
engines show just the virtual disk size with "gain unknown". When Docker or a distro is stopped and
its `.vhdx` is big, offer `-InspectContainers` (starts Docker Desktop / the distro to measure,
deletes nothing) - ask first, because starting Docker also starts containers with a restart policy,
which write to the disk. **Never start Docker when C: has less than ~5 GB free:** its virtual disk
grows and can fill C: completely. Free space with the Windows items first.

Items it can produce:

| Key | Method | Risk | What it does |
|---|---|---|---|
| `DOCKER-CONTAINERS` | DockerPrune | Attention | `docker rm` of stopped containers outside any cluster, one by one, re-listed at run time. Volumes kept. |
| `DOCKER-IMAGES` | DockerPrune | Attention | `docker image prune -a -f`: every image no container uses. Next build/pull downloads again. |
| `DOCKER-BUILDCACHE` | DockerPrune | Attention | `docker builder prune -a -f`. Next build is cold. |
| `DOCKER-CLUSTER` | ClusterDelete or ReportOnly | Attention | Local k3d / kind cluster. Running = in use, protected. Stopped < 30 days = protected. Stopped >= 30 days = `k3d cluster delete` / `kind delete cluster`, **individual approval by name**. Docker Desktop Kubernetes and minikube: report only. |
| `DOCKER-VOLUME` | ReportOnly | Attention | Volumes >= 100 MB with size and whether a container uses them. **Never deleted.** |
| `DOCKER-RUNNING` / `DOCKER-INFO` | ReportOnly | - | What is running now / why Docker was not measured. |
| `WSL-SYSCLEAN` | WslClean | Safe | Inside a distro, as root: `apt-get clean`, `journalctl --vacuum-time=7d`, `/tmp` + `/var/tmp` files older than 24 h, then `fstrim`. Never the user's home. Never inside `docker-desktop*`. |
| `WSL-COMPACT` / `DOCKER-COMPACT` | VhdCompact | Attention | Trim, stop Docker Desktop via `docker desktop stop`, `wsl --shutdown`, then `Optimize-VHD -Mode Full` (fallback `diskpart compact vdisk`). Admin only. |
| `DOCKER-DISKCAP` | ReportOnly | Attention | `docker_data.vhdx` type, max size (`Get-VHD` when usable), file size, and `DiskSizeMiB` from `settings-store.json`. Never actionable. |

Docker disk size (`DOCKER-DISKCAP`), what to tell the user:
- WSL2 backend: `docker_data.vhdx` is a dynamic disk (max 1024 GB) that only grows with use. Neither
  Docker settings (`DiskSizeMiB` applies to the Hyper-V backend only; Docker Desktop's
  Resources > Advanced page shows no disk limit in WSL2 mode) nor `.wslconfig` `[wsl2] defaultVhdSize`
  caps it - verified on Docker Desktop 4.100.1 + WSL 2.7.10, where a recreated disk stayed Dynamic with
  a 1024 GB max. Keep it small with regular Docker prune items plus `DOCKER-COMPACT`.
- Hyper-V backend: honours `DiskSizeMiB`, but loses WSL2 GPU support.
- Pitfall: editing `settings-store.json` by hand does not help (Docker Desktop 4.98 ignored a
  hand-written `"DiskSizeMiB": 102400` with "converting DiskSizeMiB from type float64 to expected int
  type" and fell back to defaults; later versions read it but still apply it only to Hyper-V).
  **This skill never edits `settings-store.json` or `.wslconfig`.**
- A full reset (Docker Desktop > Troubleshoot > Clean / Purge data) destroys **every image, container
  and volume**. It is user-driven only: never automate it, never delete or recreate the data disk.

When presenting the report, explain: cleaning inside Docker/WSL frees space **inside the virtual
disk only**; C: gains nothing until the matching `*-COMPACT` item runs. Compaction item size = space
already free inside the disk; add the inside items for the total. Big volumes (e.g. a
docker-in-docker data volume) are usually the real space hog - point them out so the user can decide
in the app that owns them.

