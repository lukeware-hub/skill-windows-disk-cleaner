# windows-disk-cleaner

Claude Code plugin with one skill, `windows-disk-cleaner`: it safely analyzes and frees disk space on **Windows 11**.

Nothing is deleted without this sequence: **survey, risk report, gain estimate, your explicit confirmation**. Every action is written to an audit log.

## What it cleans

- Temp files (Windows and every user profile), Windows Update leftovers, error reports, crash dumps, old logs
- Recycle Bin
- Browser, app and developer caches (npm, pip, yarn, NuGet and others)
- Custom folders you point to (checked first: protection, symlinks, running programs, services)
- Docker Desktop: stopped containers, unused images and build cache (local `desktop-linux` context only), plus long-idle local k3d/kind clusters
- WSL2 distros: apt cache, old journal files, old `/tmp` files
- Docker and WSL virtual disks (`.vhdx`): compacted so the space freed inside goes back to Windows

Each item gets a risk class: **Safe**, **Attention** or **Critical**. Critical items are always refused.

## Requirements

| Requirement | Why |
| --- | --- |
| Windows 11 | The skill targets Windows paths and tools |
| PowerShell 7 (`pwsh`) | Runs the analysis and cleanup scripts |
| Claude Code | Runs the skill |
| Administrator shell (recommended) | Without it, system folders and other users' profiles are skipped (reported, never forced) |

Install PowerShell 7 if `pwsh -v` fails:

```powershell
winget install Microsoft.PowerShell
```

## Install

### Option 1: plugin (recommended)

```
claude plugin marketplace add lukeware-hub/windows-disk-cleaner
claude plugin install windows-disk-cleaner@windows-disk-cleaner
```

Restart Claude Code (or start a new session) so the skill loads.

### Option 2: manual copy

Copy the skill folder into your Claude Code skills directory.

```powershell
git clone https://github.com/lukeware-hub/windows-disk-cleaner.git
Copy-Item -Recurse .\windows-disk-cleaner\skills\windows-disk-cleaner "$env:USERPROFILE\.claude\skills\"
```

Check that this file exists: `%USERPROFILE%\.claude\skills\windows-disk-cleaner\SKILL.md`.

### Update

```
claude plugin marketplace update windows-disk-cleaner
claude plugin update windows-disk-cleaner@windows-disk-cleaner
```

For the manual copy, pull the repository and copy the folder again.

## Usage

Type the slash command, or just ask in natural language ("limpar disco", "C: cheio", "o que posso apagar?").

| Command | What it does |
| --- | --- |
| `/windows-disk-cleaner help` | Shows the help. Runs nothing. |
| `/windows-disk-cleaner analisar` | Read-only survey and report. Can take several minutes. |
| `/windows-disk-cleaner limpar seguros` | Estimate for every Safe item, then asks to confirm. |
| `/windows-disk-cleaner limpar 1,6,8` | Same flow for the chosen Ids from the report. |
| `/windows-disk-cleaner simular 1,6,8` | Dry-run: lists what would be deleted. Deletes nothing. |
| `/windows-disk-cleaner detalhar 6` | Explains one item (path, size, risk, top sub-folders). |
| `/windows-disk-cleaner pasta D:\builds` | Surveys only the given folders. |
| `/windows-disk-cleaner status` | Progress of a running survey or the latest run. |
| `/windows-disk-cleaner relatório` | Shows the latest report and cleanup result again. |

The skill talks in the language of your session (its built-in text is pt-BR).

## How it works

1. **Diagnosis and analysis** (`Invoke-DiskAnalysis.ps1`, read-only): builds `plan.json`, `report.md` and `audit.csv`.
2. **Report**: items grouped Safe / Attention / Critical, with Id, size and notes.
3. **Authorization**: you approve exact Ids. Recycle Bin, crash dumps, custom paths and personal folders always need individual approval.
4. **Estimate and confirmation** (`Invoke-DiskCleanup.ps1` without `-Confirmed` changes nothing): shows the expected gain; you confirm.
5. **Execution** (`-Confirmed`): deletes only approved items, in parallel (one worker per top-level folder).
6. **Final report**: freed space per item, skipped files and why, disk free space before and after.

Output of every run: `%LOCALAPPDATA%\WindowsDiskCleaner\runs\<timestamp>\` (`plan.json`, `report.md`, `audit.csv`, `result.json`).

## Safety

- Never deleted: `C:\Windows` (except Temp, Update downloads, dumps and old logs), Program Files, boot and recovery, registry hives, `pagefile.sys`, `hiberfil.sys`, credentials, `.ssh`, `.gnupg`, cloud CLI configs and personal data without approval.
- Symlinks and junctions are never followed or deleted.
- Every file is checked right before deletion. A file outside its approved root aborts the whole run.
- Files in use, read-only and access-denied files are skipped, never forced. No ownership changes, no service stops, no process kills (only an approved virtual disk compaction stops Docker Desktop gracefully and runs `wsl --shutdown`).
- Temp files only if older than 24 h, Windows Update downloads older than 10 days, logs older than 30 days.
- Windows components use native tools only: `Clear-RecycleBin`, `Delete-DeliveryOptimizationCache`, `DISM /StartComponentCleanup` (never `/ResetBase`).

## Docker Desktop and WSL

Cleaning inside Docker or a WSL distro frees space **inside its virtual disk only**. Windows gets that space back when the matching compaction item runs, so approve both together.

| Item | What happens |
| --- | --- |
| Stopped containers | Removed one by one with `docker rm`. Cluster containers and volumes are kept. |
| Unused images | `docker image prune -a`. Images used by any container are kept. |
| Build cache | `docker builder prune -a`. The next build is slower. |
| Local Kubernetes | k3d/kind clusters: running or stopped for less than 30 days are protected; older ones can be deleted with their own CLI after approval by name. Docker Desktop Kubernetes and minikube are report-only. |
| Volumes | Listed with size. **Never deleted.** |
| WSL system junk | `apt-get clean`, journal older than 7 days, `/tmp` files older than 24 h. Home folders are never touched. |
| Compaction | Stops Docker Desktop through its own CLI, runs `wsl --shutdown`, then `Optimize-VHD` (fallback `diskpart compact vdisk`). If containers or distros are running, it pauses and asks first. Needs an Administrator shell. |

Safety: Docker commands always use the local `desktop-linux` context and refuse remote contexts (ssh/tcp). By default the survey only measures engines that are already running; it starts Docker Desktop or a stopped distro only with `-InspectContainers`, after you agree. Do not start Docker when C: is almost full: its virtual disk grows.

## Troubleshooting

- **Skill does not show up**: restart Claude Code; for manual copy confirm the path of `SKILL.md` above.
- **`pwsh` not found**: install PowerShell 7 (see Requirements) and open a new terminal.
- **System folders or other users skipped**: run Claude Code from an elevated (Administrator) terminal.
- **Survey is slow**: huge `%TEMP%` or cache folders take minutes; wait for the completion notice.
- **Real gain lower than the estimate**: files in use are skipped.

## Repository layout

```
.claude-plugin/        plugin and marketplace manifests
skills/windows-disk-cleaner/
  SKILL.md             skill instructions
  scripts/             analysis, cleanup, safety layer, target catalog, Docker/WSL module
```

To add cleanup targets, edit `skills/windows-disk-cleaner/scripts/DiskCleaner.Targets.ps1`.

## License

MIT
