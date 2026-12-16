---
name: windows-disk-cleaner
description: Analyze and safely free disk space on Windows 11 (temp, update leftovers, caches, Recycle Bin, Docker/WSL, custom folders) with risk report, approval and audit log. Manual only - run /windows-disk-cleaner.
disable-model-invocation: true
argument-hint: "[help | analisar | limpar seguros | limpar <ids> | simular <ids> | detalhar <id> | pasta <caminho> | status | relatório]"
---

# Windows 11 Disk Cleaner

Free space **without ever compromising Windows or user data**. When in doubt, do not delete.

## Cost rules (mandatory)

- Never spawn subagents. Everything runs in this session through the PowerShell scripts below.
- Read a `references/` file only when its step needs it, and only the lines you need (`grep -n`, `Select-String`).
- Never read `plan.json` or `audit.csv` whole. Read `report.md` once per run; group `audit.csv` with a one-liner
  (`Import-Csv ... | Group-Object Reason | Select Count,Name`).
- Long runs: `run_in_background`, then wait for the notice. Do not poll, do not start a second copy.

## Golden rule

Before ANY change to the disk: survey, show which items will be touched and **how much each one and the total
will free**, then get explicit confirmation for that exact list. A new plan or changed selection needs a new
estimate and confirmation. Approvals never carry over between plans.

## Output rule

Replies in the session language, as short Markdown tables a non-technical person understands: one sentence above
each table, plain words, risk in words ("Seguro", "Atenção", "Crítico" = nunca apaga), sizes in GB/MB, a "Total"
row, safety warnings in **bold** above the table, technical details (paths, exit codes) in one final line.
End with 3-5 copy-paste next-step phrases (`references/phrases.md` has the list per stage); use
`AskUserQuestion` for approvals, never while a background survey runs.

## Short commands

| Args | Action |
|---|---|
| `help`, `ajuda`, `?` | Show `references/help.md` and nothing else. |
| *(empty)*, `analisar`, `scan` | Steps 1-3, then status in the same reply. |
| `limpar seguros`, `safe` | Estimate with `-ApproveAllSafe`, then confirm. Needs a current plan. |
| `limpar <ids>` | Estimate for those Ids, then confirm. |
| `simular <ids>`, `dry-run <ids>` | `-DryRun` for those Ids. |
| `detalhar <id>` | Explain the item from `report.md` (read-only). |
| `pasta <caminho>[,...]` | `-SkipBuiltIn -CustomPath ...`; classify with `references/custom-paths.md`. |
| `status` | Last lines of the running task output and newest `runs\<timestamp>\` folder. |
| `recuperar cleanmgr` | See "Recovering a refused cleanmgr run" in `references/items.md`. |
| `relatório`, `report` | Re-show latest `report.md` / `result.json`. |
| anything else | Natural-language request under this skill. |

Latest plan = newest `%LOCALAPPDATA%\WindowsDiskCleaner\runs\*\plan.json`; if older than 1 h, offer a new survey.

## Invocation

```powershell
$s = "<this skill's base directory>\scripts"
pwsh -NoProfile -Command "& '$s\Invoke-DiskAnalysis.ps1'"                                  # survey (read-only)
pwsh -NoProfile -Command "& '$s\Invoke-DiskAnalysis.ps1' -CustomPath 'D:\a','D:\b'"        # + custom paths
pwsh -NoProfile -Command "& '$s\Invoke-DiskCleanup.ps1' -PlanPath '<PLAN>' -Approve 1,6,8"            # estimate only
pwsh -NoProfile -Command "& '$s\Invoke-DiskCleanup.ps1' -PlanPath '<PLAN>' -Approve 1,6,8 -DryRun"    # preview
pwsh -NoProfile -Command "& '$s\Invoke-DiskCleanup.ps1' -PlanPath '<PLAN>' -Approve 1,6,8 -Confirmed" # after yes
```

- Always `pwsh -NoProfile -Command "& ..."`; `-File` breaks array args.
- Other switches: `-SkipBuiltIn`, `-SkipBigFolders`, `-AnalyzeComponentStore`, `-ApproveAllSafe`, `-AllowShutdown`.
- Not elevated: system folders and other users are skipped. Never elevate, take ownership or change ACLs.

## Workflow

1. **Survey** (background). Same reply: report stage (`[1/3]`..`[3/3]`), run folder, disk table, "nada foi apagado".
2. **Report** when done (script prints `PLAN=` and `REPORT=`): disk table; items grouped Safe / Attention /
   Critical by size with Id, size and note (merge items < 1 MB); totals (real gain is lower); report-only items
   (Windows.old, pagefile, hiberfil, `DOCKER-DISKCAP`, `CM-JOURNAL` -> `recuperar cleanmgr`); git-loss items
   (`WORK WILL BE LOST:`) first in bold; `USR-ROOTSCRATCH` per-file list; big folders as info only.
   For an item you need to explain, grep its Id in `references/items.md`.
3. **Approval** (`AskUserQuestion`, multi-select): "All Safe", worthwhile Attention items, "Dry-run first".
   Individual approval naming the item: Recycle Bin, crash dumps, custom paths, `USR-ROOTSCRATCH`, user data
   folders, `DOCKER-CLUSTER`. `GitRisk = 'Loss'` needs its own approval naming folder **and** loss
   (`GIT_LOSS=<ids>`); suggest commit/push first. Pair Docker/WSL cleanup with its compaction
   (`DOCKER-COMPACT`, `WSL-COMPACT`). Refuse Critical items and point to the native alternative.
4. **Estimate**: run without `-Confirmed`; show each item's gain + "Total" + NOTE/WARNING lines; ask
   "Confirma a limpeza que deve liberar ~X?".
5. **Execute** only after "yes": same command + `-Confirmed`, in background. `NEEDS_SHUTDOWN_APPROVAL=<id>`:
   ask whether to stop what is listed; only on yes re-run that Id with `-Confirmed -AllowShutdown`.
   `ABORTED:` -> stop, show the reason, do not retry blindly.
6. **Result**: per-item table (done, freed, skipped and why from grouped `audit.csv`), disk free before/after,
   explain sum-of-files vs free-space delta, give `audit.csv` / `result.json` paths.

## References (read on demand only)

| File | When |
|---|---|
| `references/help.md` | `help` command |
| `references/items.md` | Explaining an item, no-impact rule, cleanmgr recovery, Docker/WSL details |
| `references/custom-paths.md` | `pasta` / custom paths |
| `references/phrases.md` | Next-step phrases per stage |
| `references/guarantees.md` | User asks what the scripts protect or guarantee |
| `references/maintenance.md` | Native options, adding targets, running tests |
