---
name: windows-disk-cleaner
description: Safely analyze and free disk space on Windows 11 - temp files, Windows Update leftovers, error reports, crash dumps, old logs, Recycle Bin, browser/app/developer caches for every user profile (uv, npm, Go, pnpm through their own clean commands), profile-root leftovers, plus user-supplied custom folders with git-aware checks. Diagnose, classify risk (Safe / Attention / Critical), report, ask for explicit approval, then delete only approved items with a full audit log. Use whenever the user asks to clean the disk, free space, "limpar disco", "liberar espaço", "limpar temp", "disco cheio", "C: cheio", "o que posso apagar", "analisar disco", "espaço em disco", "pouco espaço", "limpar cache", remove caches/temporary files, or check what can be deleted on Windows - even if they do not name this skill.
argument-hint: "[help | analisar | limpar seguros | limpar <ids> | simular <ids> | detalhar <id> | pasta <caminho> | status | relatório]"
---

# Windows 11 Disk Cleaner

Free as much space as possible **without ever compromising Windows 11 or user data**.
Windows integrity beats reclaimed space, every time. When in doubt, do not delete.

**Golden rule - survey, announce the gain, confirm. Always.** Before ANY action that changes the disk
(file deletion, Recycle Bin, DISM, Delivery Optimization), first run the survey, tell the user
exactly which items will be touched and **how much space each one and the total will free**,
then get an explicit confirmation for that exact list. No confirmation, no action - including
on re-runs, retries and "just the rest". A new plan or a changed selection needs a new estimate
and a new confirmation.

**Output rule - plain-language tables, always.** Every reply under this skill (status, report,
estimate, confirmation, result, refusal, error) presents its facts in Markdown tables with clear
columns and rows, in the session language, written so a person with no technical background
understands what is happening and why:
- One short sentence above each table says what it shows and why it matters ("Itens que podem ser
  apagados sem risco para o Windows").
- Plain words in every cell: say what a thing is and what happens if it is removed ("cache = cópia
  temporária que o programa baixa de novo quando precisar"). No unexplained jargon or acronyms; a
  technical term may follow in parentheses.
- Risk in words, not codes: "Seguro" (pode apagar), "Atenção" (pode apagar, mas leia a nota),
  "Crítico" (a skill nunca apaga). Sizes in GB/MB with the session's number format.
- A full path only where the user must recognise or approve the item by name; otherwise a short,
  familiar name ("Lixeira", "Cache do Chrome").
- Safety warnings (work that will be lost, something that will stop) go in **bold** above the table,
  never only inside a cell.
- Technical details (Ids for approval stay in the table; commands, `audit.csv`/`report.md` paths,
  exit codes) go in one short "Detalhes técnicos" line after the tables.
- Totals get their own last row ("Total").

Suggested columns per stage:

| Stage | Columns |
|---|---|
| Disk / status | Disco · Tamanho · Livre · % livre · Situação |
| Survey items | Id · O que é · Tamanho · Risco · O que acontece se apagar |
| Git in custom paths | Pasta · Situação do git · O que seria perdido · Como evitar a perda |
| Estimate / confirmation | Id · O que será limpo · Espaço que deve liberar · Observação |
| Result | Item · O que foi feito · Espaço liberado · O que ficou e por quê |
| Big folders (info only) | Pasta · Tamanho · O que costuma ser · O que fazer |

**Always offer autocomplete for the next step.** Every reply under this skill ends with next-step
suggestions picked for the current stage (see "Phrase suggestions" below), in the session language,
matching what the skill can actually do at that point:
- **Harness with a choice tool** (Claude Code `AskUserQuestion`, or any equivalent): when the reply
  ends waiting for the user, present 2-4 suggestions as clickable options. The harness always adds a
  free-text "Other", so the user can still type anything. Do not open a choice dialog while a
  background survey is running - use the text block then.
- **Always, in every harness** (fallback and for terminals without a choice tool): also print a
  "Você pode pedir:" block with 3-5 quoted, copy-paste-ready phrases.
- Slash-command autocomplete: the `argument-hint` in the frontmatter shows the short commands
  after `/windows-disk-cleaner` in Claude Code; harnesses that ignore that field just skip it.

## Short commands (`/windows-disk-cleaner <args>`)

Map the arguments (any language, typos tolerated) to the workflow. Every command that would change
the disk still goes through survey + estimate + confirmation.

| Args | Action |
|---|---|
| `help`, `ajuda`, `?` | Print the help text below (in the session language) and do nothing else - no scripts, no survey. |
| *(empty)*, `analisar`, `scan` | Steps 1-3 (survey + report). Right after launching, return the status in the same reply (see "Status after launch"). |
| `limpar seguros`, `safe` | Estimate for every Safe item (`-ApproveAllSafe`), then ask to confirm. Needs a current plan; run the survey first if none exists. |
| `limpar <ids>` e.g. `limpar 1,6,8` | Estimate for those Ids, then ask to confirm. |
| `simular <ids>`, `dry-run <ids>` | `-DryRun` for those Ids (changes nothing). |
| `detalhar <id>` | Explain the item: path, size, files, risk, note, top sub-folders (read-only). |
| `pasta <caminho>[, <caminho>]` | Survey only those paths (`-SkipBuiltIn -CustomPath`). |
| `status` | Progress of a running survey/cleanup, or the latest run folder. |
| `recuperar cleanmgr`, `recover cleanmgr` | Run `Invoke-DiskCleanup.ps1 -RecoverCleanMgr` (plan only), show the actions as a plain-language table, confirm with `AskUserQuestion` naming each action, then run `-RecoverCleanMgr -Confirmed -ExpectSource <RECOVERY_SOURCE> -ExpectActions <RECOVERY_PLAN>`. See "Recovering a refused cleanmgr run". |
| `relatório`, `report` | Re-show the latest `report.md` / `result.json` from `%LOCALAPPDATA%\WindowsDiskCleaner\runs`. |
| anything else | Treat as a natural-language request under this skill. |

The latest plan is the newest `runs\*\plan.json`; if it is older than 1 hour, say so and offer a new survey.

### Help text (`/windows-disk-cleaner help`)

Show this as-is (translate if the session language is not pt-BR), then add the usual next-step
suggestions. If a survey is running or a plan exists, add one line saying so (run folder, age).

```
Windows Disk Cleaner - comandos

Nada é apagado sem: levantamento -> estimativa de ganho -> sua confirmação.

/windows-disk-cleaner help
    Mostra esta ajuda. Não executa nada.

/windows-disk-cleaner analisar            (ou sem argumento)
    Levantamento só leitura: discos, temporários do Windows e de todos os usuários
    (com as subpastas que mais ocupam o %TEMP%), Windows Update, relatórios de erro,
    crash dumps, logs antigos, Lixeira, caches de navegadores, apps e ferramentas de dev
    (uv, npm, Go, pnpm, Playwright, Cypress, Gradle), lixo do Windows (logs antigos,
    temporários de serviços, cache dos apps da Loja), sobras na raiz do perfil e os logs
    antigos desta skill. Gera relatório com Id, tamanho e risco (Seguro / Atenção /
    Crítico) de cada item, mais uma lista só informativa de pastas grandes que nenhum
    item cobre. Pode levar vários minutos.

/windows-disk-cleaner limpar seguros
    Calcula quanto os itens Seguros vão liberar e pede confirmação. Só apaga depois do "sim".
    Lixeira, crash dumps, pastas personalizadas e pastas pessoais nunca entram aqui.

/windows-disk-cleaner limpar 1,6,8
    Mesmo fluxo, só para os Ids escolhidos do relatório. Itens Críticos são sempre recusados.

/windows-disk-cleaner simular 1,6,8
    Dry-run: mostra arquivo por arquivo o que seria apagado. Não apaga nada.

/windows-disk-cleaner detalhar 6
    Explica um item: caminho, tamanho, quantidade de arquivos, risco, impacto e
    subpastas que mais ocupam. Só leitura.

/windows-disk-cleaner pasta D:\builds, E:\tmp
    Analisa só essas pastas: existência, tipos de arquivo, programas/serviços que usam,
    risco e espaço recuperável. Em repositórios git (ou pastas com repositórios dentro)
    mostra alterações não commitadas, commits não enviados, stash e remoto; se algo
    se perderia, avisa "WORK WILL BE LOST". Exclusão só com aprovação item a item.

/windows-disk-cleaner status
    Andamento do levantamento/limpeza em execução, ou a última execução.

/windows-disk-cleaner relatório
    Mostra de novo o último relatório e o resultado da última limpeza.

/windows-disk-cleaner recuperar cleanmgr
    Mostra o que seria desfeito após uma limpeza do Disk Cleanup interrompida e só
    desfaz depois do seu "sim".

Também funciona em linguagem natural: "limpar disco", "liberar espaço", "C: cheio",
"o que posso apagar?", "analisar a pasta D:\builds".

Nunca apagados: C:\Windows (exceto Temp/Update/dumps/logs e as pastas de lixo listadas),
Program Files, boot e recuperação, pagefile/hiberfil, credenciais, .ssh e dados pessoais
sem aprovação. O registro nunca é editado, exceto o valor StateFlags0651 do Disk Cleanup
(sempre restaurado; o valor anterior fica num diário, então até uma execução interrompida é
desfeita na próxima, ou por "recuperar cleanmgr"). Itens novos do Windows nunca apagam nada que afete o Windows ou um app.
Nunca editados: configurações do Docker Desktop e o .wslconfig.
Logs de auditoria: %LOCALAPPDATA%\WindowsDiskCleaner\runs\<data>\
```

All file operations go through the scripts in `scripts/`. Do not improvise `Remove-Item -Recurse`,
`del /s`, `rd /s` or similar against system or user folders - the scripts carry the protection list,
the symlink/junction guard and the audit log; ad-hoc commands bypass all of that.

## Files

| File | Role |
|---|---|
| `scripts/Invoke-DiskAnalysis.ps1` | Steps 1-3. **Read-only.** Builds `plan.json`, `report.md`, `audit.csv`. |
| `scripts/Invoke-DiskCleanup.ps1` | Steps 5-6. Executes only approved plan Ids. Supports `-DryRun`. |
| `scripts/DiskCleaner.Common.psm1` | Safety layer: protection lists, per-file gate, safe walker, measurement, deletion work unit, empty-folder removal, git state, native dev-cache tools, audit log. |
| `scripts/DiskCleaner.Targets.ps1` | Built-in catalog of cleanup targets (edit here to add targets). |
| `scripts/DiskCleaner.Containers.psm1` | Docker Desktop + WSL: local-context guard, cluster detection, WSL inside cleanup, VHDX compaction. |
| `scripts/DiskCleaner.CleanMgr.psm1` | Native Disk Cleanup (`CleanMgr` method, run lock, atomic journal, `-RecoverCleanMgr` recovery): the only place that writes the registry (`StateFlags0651`, journaled and restored) and the only place that starts `cleanmgr.exe`. |

Run output lands in `%LOCALAPPDATA%\WindowsDiskCleaner\runs\<timestamp>\` unless `-OutDir` is given.

## Invocation rules

- Always call through `pwsh -NoProfile -Command "& '<script>' ..."` (or `&` in an existing pwsh).
  `pwsh -File` does **not** bind arrays, so `-CustomPath a,b` and `-Approve 1,2,3` break with it.
- Prefer an elevated shell. Not elevated: system folders and other users are skipped (reported, not forced).
  Never try to elevate, take ownership, or change ACLs to get around this - tell the user instead.
- Analysis can take many minutes when `%TEMP%` or caches hold hundreds of thousands of files.
  Run it with `run_in_background` and wait for the completion notice; do not start a second copy.

## Workflow

### Step 1-3 - Diagnosis, analysis, report (no approval needed, read-only)

```powershell
$s = "<this skill's base directory>\scripts"   # the directory that contains this SKILL.md (shown when the skill loads)
pwsh -NoProfile -Command "& '$s\Invoke-DiskAnalysis.ps1'"
# with custom paths from the user:
pwsh -NoProfile -Command "& '$s\Invoke-DiskAnalysis.ps1' -CustomPath 'D:\old-builds','C:\Users\me\Downloads\isos'"
# also measure the component store (slow, admin):
pwsh -NoProfile -Command "& '$s\Invoke-DiskAnalysis.ps1' -AnalyzeComponentStore"
```

Custom paths only: add `-SkipBuiltIn`. The script prints `PLAN=` and `REPORT=` paths at the end.
`-SkipBigFolders` skips the "Big folders not covered" walk (it measures every uncovered sub-folder of
each profile, `AppData\Local` and `AppData\Roaming`, which can take minutes).

Estimates match what the cleanup really deletes: files with the ReadOnly or System attribute are not
counted for `Files` items (the cleanup never deletes them); they appear under "Skipped during scan"
with the same reason text the cleanup logs. Only exception: read-only files under `<repo>\.git\` of a
custom git repo count, because the cleanup may clear ReadOnly there (see "What the scripts guarantee").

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

#### Status after launch (mandatory for `analisar`, `scan`, `pasta` and natural-language survey requests)

Do not end the turn with only "survey started". In the same reply, right after launching the
background survey:
1. Read the last lines of the background task output file (the survey's own output, not a new copy)
   and the newest `runs\<timestamp>\` folder (file names, sizes, last write time).
2. Report the status like the `status` command does: current stage (`[1/3] Diagnosis`,
   `[2/3] Analysis`, `[3/3] Report`), start time and elapsed time, run folder, and the disk table
   if the diagnosis already printed it (size, free, free %, with a note when free space is low).
3. Say that nothing was deleted and that the full report comes when the survey finishes.

If the first read happens before the script has printed anything, report "starting" with the run
folder (if already created) instead of waiting or sleeping. Then end the turn with the
"Survey running" suggestions (text block only, no choice dialog). When the completion notice
arrives, present the full report as described below.

Read `report.md` and present it to the user in the session language, as plain-language tables
(see "Output rule" at the top):
1. Disk table (size, free, free %).
2. Items grouped **Safe / Attention / Critical**, sorted by size, each with its **Id**, path, size, file
   count and the note. Merge tiny items (< 1 MB) into one line per category to keep it readable.
3. Totals for Safe and Attention, with the warning that real results are lower (files in use are skipped).
4. Report-only items (Windows.old, pagefile, hiberfil, `DOCKER-DISKCAP`, protected custom paths, and
   `CM-JOURNAL` - an unfinished cleanmgr run: point at `recuperar cleanmgr`, mention the next approved
   CleanMgr run also restores it) with the native way to handle them, if any - never as something the
   skill will delete.
5. Custom items with git: repeat the git summary; items whose note starts with `WORK WILL BE LOST:`
   (plan field `GitRisk = 'Loss'`) go first, in bold, with what would be lost.
6. `USR-ROOTSCRATCH`: show the per-file list from the report so the user approves knowing each name.
7. "Big folders not covered (info only)": size and hint, clearly marked as not actionable.

Add your own judgement where it helps: e.g. a huge `%TEMP%` usually comes from one app - the
`USR-TEMP` note names the top sub-folders and the files newer than 24 h (still being written, so not
deleted); browser caches only clear fully with the browser closed; dev caches (npm, pip, yarn, NuGet,
uv, Go) mean slower first build/install afterwards.

### Step 4 - Authorization (mandatory)

Never run `Invoke-DiskCleanup.ps1` without explicit approval in the conversation for **these Ids**.
- Ask with `AskUserQuestion` (multi-select): "All Safe items", Attention items worth offering
  individually (Recycle Bin, Windows Update downloads, component store, dev caches, crash dumps),
  and "Dry-run first".
- Recycle Bin, crash dumps, custom paths, `USR-ROOTSCRATCH` and anything in user data folders
  (Desktop, Documents, Downloads, OneDrive...) need **individual** approval naming the item - "all Safe"
  never covers them (`-ApproveAllSafe` also skips custom items and items with `IndividualApproval`).
- **Git rule:** an item with `GitRisk = 'Loss'` (note starts with `WORK WILL BE LOST:`) needs its own
  approval that names the folder **and** the loss (e.g. "apagar D:\work\api mesmo perdendo 3 alterações
  não commitadas e 2 commits não enviados"). Never part of a batch, never inferred from "limpar tudo".
  Suggest pushing/committing first. The estimate prints `GIT_LOSS=<ids>` for these.
- `NativeCommand` dev caches are Attention items: say which command runs and that the next
  install/build downloads again.
- Approval from a previous run or plan does not carry over to a new plan.
- If the user asks to delete something classified Critical, refuse and explain the native alternative.
- Docker/WSL: offer "Docker lixo + imagens" together with `DOCKER-COMPACT`, and `WSL-SYSCLEAN` together
  with its `WSL-COMPACT` (one without the other gives C: nothing). `DOCKER-CLUSTER` delete items need
  individual approval naming the cluster. "All Safe" never includes Docker items or compaction.

### Step 5 - Gain estimate + final confirmation, then execution

1. Run the cleanup script **without** `-Confirmed`. It changes nothing; it prints the selected items,
   refused items and `ESTIMATE_BYTES` (expected gain).
2. Show the user a table: each item with its expected gain, a "Total" row, and the reminder that the
   real gain can be lower. Ask "Confirma a limpeza que deve liberar ~X?" with `AskUserQuestion`.
3. Only after an explicit "yes" for that estimate, run the same command with `-Confirmed`.

```powershell
pwsh -NoProfile -Command "& '$s\Invoke-DiskCleanup.ps1' -PlanPath '<PLAN>' -Approve 1,6,8"              # estimate only
pwsh -NoProfile -Command "& '$s\Invoke-DiskCleanup.ps1' -PlanPath '<PLAN>' -Approve 1,6,8 -DryRun"      # optional per-file preview
pwsh -NoProfile -Command "& '$s\Invoke-DiskCleanup.ps1' -PlanPath '<PLAN>' -Approve 1,6,8 -Confirmed"   # after confirmation
```

`-ApproveAllSafe` selects every Safe item; it still needs the estimate + confirmation round.

Docker/WSL in the estimate: the script prints NOTE lines when it will start Docker Desktop or run
`wsl --shutdown`, and a WARNING when an inside cleanup has no matching compaction. Repeat those to
the user in the confirmation question. If a `VhdCompact` item ends `Paused` with
`NEEDS_SHUTDOWN_APPROVAL=<id>: containers: ...; WSL distros: ...`, something of the user's is running:
ask with `AskUserQuestion` whether it may be stopped (name what will stop), and only on "yes" re-run
**that Id** with `-Confirmed -AllowShutdown`. Never pass `-AllowShutdown` without that answer.
Compaction of a 500 GB disk can take a long time: always `run_in_background`.

Long runs (big temp, DISM): `run_in_background`, then wait. If the script prints `ABORTED:`,
stop, show the reason from `audit.csv`, and do not retry until the cause is understood.

### Step 6 - Validation and final report

From the script output and `result.json`, report in a table, one row per item: what was done, files
deleted, space freed, files skipped and why in plain words (group `audit.csv` by `Reason`), plus a
second table with disk free space before/after.
Explain the difference between "sum of deleted files" and the measured free-space delta (other
processes write to the disk meanwhile; DISM/Recycle Bin are measured only by the delta).
Give the paths of `audit.csv`, `report.md` and `result.json`.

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

## Custom path classification

`Invoke-DiskAnalysis.ps1 -CustomPath` checks existence, protection, reparse points, size, file-type
breakdown, executables/libraries, config/data/document files, running processes whose image lives
there and Windows services referencing it.
- **Critical** (refused): protected/ancestor path, missing path, symlink/junction, or a running
  program/service depends on it - suggest uninstalling the app properly instead.
- **Safe**: only disposable types (`.tmp .log .dmp .etl .old .bak .chk`) and nothing using it.
- **Attention**: everything else. Spell out the notes so the user can decide.

Git-aware: when the custom path is a git repo or worktree (`.git` folder or file), the note starts
with its state - kind (repo / worktree with its parent repo / submodule), current branch, uncommitted
changes (`git status --porcelain`), git-ignored files that no remote has (`--ignored`; regenerable
entries such as `node_modules`, `.venv`, `dist`, `__pycache__`, `*.log` do not count), commits on any local branch that no remote has
(`git rev-list --count --branches --not --remotes`), stash entries (repos only; a worktree's stash
belongs to the parent repo, which is kept), remotes, and linked worktrees outside the folder.
- Repo: clean + every branch pushed + no stash + a remote -> Attention, "recoverable from <remote>",
  `GitRisk = 'None'`.
- Repo with uncommitted changes, ignored files such as `.env` or a local database, unpushed commits, stash, no remote, linked worktrees elsewhere, or a
  state git could not read -> still Attention, note prefixed `WORK WILL BE LOST:`, `GitRisk = 'Loss'`.
- Worktree: loss only for uncommitted changes or commits reachable only from a detached HEAD (its
  branches live in the parent repo); unpushed branch commits are reported as kept in the parent.
- A folder inside a repo's working tree (Kind `InsideRepo`): loss when files under it have uncommitted
  changes or ignored files that no remote has; otherwise the note names the repo.
- Every repo/worktree nested below the path is checked, at any depth (e.g. `workspace\org\repo`, or a
  vendored clone inside a repo): the note says how many it holds and which would lose work
  (`GitRisk = 'Loss'` when any would). No separate items are created.
Git is only read (`GIT_OPTIONAL_LOCKS=0`; discovery never climbs above the path, except one
`rev-parse --show-toplevel` to find an enclosing repo), with UTF-8 output so non-ASCII paths work.
Plan fields: `GitRisk`, `GitKind` (`Repo`/`Worktree`/`Submodule`/empty), `GitParent`, `GitState`.

Never classify a folder as disposable by its name alone. If a custom path looks like an app's data
folder, say so and recommend the app's own cleanup or uninstall.

## Phrase suggestions

Pick 3-5 that fit the moment; adapt sizes, Ids and paths to the real report. Never suggest a
phrase that would delete without the estimate + confirmation round, and never one for a Critical item.

| Stage | Example phrases (pt-BR) |
|---|---|
| First contact / no survey yet | "/windows-disk-cleaner help" · "limpar disco" · "liberar espaço no C:" · "C: cheio, o que posso apagar?" · "analisar o disco sem apagar nada" · "analisar a pasta D:\builds" |
| Survey running | "como está o levantamento?" · "o que está ocupando o %TEMP%?" |
| Report shown | "limpar só os itens seguros" · "limpar os itens 1, 6 e 8" · "simular a limpeza antes (dry-run)" · "detalhar o item 6" · "por que o item 5 é crítico?" |
| Estimate shown, waiting for confirmation | "confirmo, pode limpar" · "tirar o item 8 da lista" · "mostrar arquivo por arquivo antes" · "cancelar" |
| After cleanup | "quanto espaço foi liberado?" · "mostrar o que foi pulado e por quê" · "limpar também o cache do npm" · "analisar de novo" · "como evitar que o disco encha de novo?" |
| Report-only items present | "como remover o Windows.old com segurança?" · "vale desativar a hibernação?" · "como ativar o Sensor de Armazenamento?" · "como evitar que o disco do Docker cresça?" · "o que é a pasta .cache de 23 GB?" |

Clickable form (Claude Code): one `AskUserQuestion`, header "Próximo passo", options = the 2-4 best
phrases for the stage (label = the phrase, description = what it does and the expected gain if known).

Text form, always at the end of the reply:

```
Você pode pedir:
- "limpar só os itens seguros"
- "simular a limpeza antes (dry-run)"
- "detalhar o item 6"
```

## Native options to mention (user runs or approves them explicitly)

- `Windows.old`: Settings > System > Storage > Temporary files > Previous Windows installation(s).
- Hibernation file: `powercfg /hibernate off` (disables hibernation and Fast Startup).
- Page file size: System Properties > Advanced > Performance > Virtual memory.
- Storage Sense: Settings > System > Storage > Storage Sense, for ongoing automatic cleanup.

## Adding targets

Edit `scripts/DiskCleaner.Targets.ps1`. A new `Files` target must point at a folder inside the
allowlist or outside every protected root - otherwise the analysis reclassifies it as Critical
automatically. Pick `MinAgeHours` conservatively and write a `Note` that explains the impact.
A dev tool with its own clean command is a `NativeCommand` target (`Tool`, `PathArgs`, `CleanArgs`,
optional `MeasureSub`). The field list is at the top of the catalog file.

## Tests

Pester 5.5+ (Pester 6 works too) tests live in `tests/` at the repository root (not shipped inside the
skill folder). They only touch folders they create under `%LOCALAPPDATA%\Temp\wdc-tests-*` and never
run the cleanup script against real folders.

```powershell
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck   # once
pwsh -NoProfile -File tests\Run-Tests.ps1                                                  # exits 1 on any failure
```
