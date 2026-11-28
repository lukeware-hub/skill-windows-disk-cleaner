# Windows Junk Cleanup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add no-impact Windows junk items (`WIN-*` files, `CM-*` Disk Cleanup handlers) to the windows-disk-cleaner skill, with allowlist entries that are restricted by file pattern.

**Architecture:** The allowlist in `DiskCleaner.Common.psm1` changes from plain folder prefixes to entries that can also restrict which files may go (`Include`, `Exclude`, `MinAgeHours`, `NoRecurse`, wildcard segments, package denylist). `Get-PathProtection` returns the restriction, and analysis and cleanup combine it with the item's own filters. The per-file gate enforces it. New `Files` items go into the catalog. A new module `DiskCleaner.CleanMgr.psm1` adds method `CleanMgr` (StateFlags slot 0651, always restored).

**Tech Stack:** PowerShell 7, Pester 5.5+.

**Spec:** `docs/superpowers/specs/2026-11-28-windows-junk-design.md`

## Global Constraints

- No-impact rule: a `WIN-*` / `CM-*` item may only delete what Windows and apps no longer read. Existing items are unchanged.
- Tests never touch real system folders or HKLM: fake roots via `New-TestRoot`, registry under `HKCU:\Software\wdc-tests-<guid>`, `cleanmgr` mocked.
- Item filters for `WIN-*` / `CM-*` come from the catalog or code at cleanup, never from `plan.json` alone. Plan values may only make the filter stricter.
- No elevation, ACL, ownership or attribute changes. Files in use are skipped, never forced.
- Registry: only `StateFlags0651` values under `HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches\<handler>`. Restore or remove them in `finally`. Log `RegistrySet` / `RegistryRestore` in `audit.csv`.
- Version 0.4.0. Code, comments, commits and docs in English.
- Full suite: `pwsh -NoProfile -File tests\Run-Tests.ps1` (exit 0) after every task.

## Review Focus

1. A custom path (`pasta C:\Windows\INF`) on an allowlisted folder must still delete only rotated `setupapi.*.log` older than 30 days, never `setupapi.dev.log`. Test in Task 2.
2. `Packages\<denylisted pkg>\TempState` (e.g. `Microsoft.AAD.BrokerPlugin_x`) stays Critical. `Packages\<pkg>\LocalCache` and `Packages\<pkg>` itself stay Critical. Test in Task 1.
3. A wildcard entry must not match a prefix or a deeper/shallower path: `Packages\a\b\TempState` and `Packages\TempState` are not allowed. Test in Task 1.
4. `cleanmgr` fails or throws: the StateFlags values must still be restored. A value that existed before keeps its old data. Test in Task 4.
5. A non-approved handler already has `StateFlags0651`: the run is refused and nothing is written. Test in Task 4.

---

### Task 0: Branch and commit the pending native-tool fix

**Files:** existing uncommitted changes in `skills/windows-disk-cleaner/scripts/DiskCleaner.Common.psm1` and `tests/Native.Tests.ps1`. The spec and this plan sit under `docs/`.

- [ ] **Step 1:** `git switch -c feat/windows-junk`
- [ ] **Step 2:** Run the suite. Expected: `Tests Passed: 132, Failed: 0`.
- [ ] **Step 3:** Commit the fix: `git add skills/windows-disk-cleaner/scripts/DiskCleaner.Common.psm1 tests/Native.Tests.ps1`, message `fix: keep native tool output as arrays for single-line results`.
- [ ] **Step 4:** Commit the docs: `git add docs/`, message `docs: windows junk cleanup design and plan`.

### Task 1: Pattern-restricted allowlist

**Files:**
- Modify: `skills/windows-disk-cleaner/scripts/DiskCleaner.Common.psm1` (`Get-DeletionAllowlist`, `Get-PathProtection`, new helpers, `Export-ModuleMember` if used)
- Test: `tests/Protection.Tests.ps1`

**Interfaces:**
- Produces:
  - `Get-DeletionAllowlist` returns `[pscustomobject[]]` with `Path` (string, may hold `*` segments), `Include` (`string[]`, default `@('*')`), `Exclude` (`string[]`, default `@()`), `MinAgeHours` (double, default 0), `NoRecurse` (bool), `DenySegment` (`string[]`: wildcards the `*` segment must not match, default `@()`). The current 10 entries keep their behaviour (defaults).
  - `Test-AllowEntryMatch -Path <string> -Entry <object>` returns `[bool]`. True when `Path` equals or is under the entry path. Each `*` matches exactly one segment, and that segment must not match any `DenySegment`.
  - `Get-PathProtection` adds a key `Restriction` (the matched entry, or `$null`) when Level is `None` because of an allowlist entry.
  - `Get-StorePackageDenyList` returns the 15 package wildcards listed in the spec.

- [ ] **Step 1: Write failing tests** in `Describe 'Allowlist restrictions'`:

```powershell
It 'allows TempState of a normal package with a restriction' {
    $r = Get-PathProtection "$env:LOCALAPPDATA\Packages\Contoso.App_abc\TempState"
    $r.Level | Should -Be 'None'; $r.Restriction | Should -Not -BeNullOrEmpty
}
It 'keeps <P> critical' -ForEach @(
    @{ P = "$env:LOCALAPPDATA\Packages\Microsoft.AAD.BrokerPlugin_cw5n1h2txyewy\TempState" }
    @{ P = "$env:LOCALAPPDATA\Packages\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\AC\INetCache" }
    @{ P = "$env:LOCALAPPDATA\Packages\Contoso.App_abc\LocalCache" }
    @{ P = "$env:LOCALAPPDATA\Packages\Contoso.App_abc" }
    @{ P = "$env:LOCALAPPDATA\Packages\TempState" }
    @{ P = "$env:LOCALAPPDATA\Packages\a\b\TempState" }
    @{ P = "$env:SystemRoot\Logs\CBS2" }
    @{ P = "$env:SystemRoot\Prefetch" }
    @{ P = "$env:SystemRoot\System32\winevt\Logs" }
) { (Get-PathProtection $P).Level | Should -Be 'Critical' }
It 'restricts INF to rotated setupapi logs' {
    $x = (Get-PathProtection "$env:SystemRoot\INF").Restriction
    $x.Include | Should -Be @('setupapi.*.log')
    $x.Exclude | Should -Contain 'setupapi.dev.log'
    $x.MinAgeHours | Should -Be 720; $x.NoRecurse | Should -BeTrue
}
It 'keeps the old entries unrestricted' { (Get-PathProtection "$env:SystemRoot\Temp\x").Restriction.Include | Should -Be @('*') }
```

- [ ] **Step 2:** Run `pwsh -NoProfile -Command "Invoke-Pester tests\Protection.Tests.ps1 -Output Detailed"`. Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Add the new entries to `Get-DeletionAllowlist`. Values come from the spec table. `{SR}` = `$script:Sys`, `{U}` = each profile (loop like `Get-CriticalRoots`).

| Path | Include | Exclude | MinAgeHours | NoRecurse | DenySegment |
|---|---|---|---|---|---|
| `{SR}\ServiceProfiles\LocalService\AppData\Local\Temp`, `...\NetworkService\...\Temp`, `{SR}\System32\config\systemprofile\AppData\Local\Temp` | `*` | | 24 | no | |
| `{SR}\Logs\<sub>` for `WindowsUpdate MoSetup NetSetup SIH waasmedic DPX WinREAgent PITR SetupDiag` | `*.log *.etl *.txt *.cab` | | 720 | no | |
| `{SR}\Panther` | `*.log *.etl *.txt` | `*.xml` | 720 | no | |
| `{SR}\INF` | `setupapi.*.log` | `setupapi.dev.log setupapi.app.log setupapi.setup.log setupapi.offline.log` | 720 | yes | |
| `{SR}\Debug` | `*.log *.bak` | | 720 | yes | |
| `{U}\AppData\Local\Packages\*\AC\INetCache`, `...\*\AC\Temp`, `...\*\TempState` | `*` | | 24 | no | `Get-StorePackageDenyList` |

In `Get-PathProtection`, replace the `Test-PathUnder $p $a` loop with `Test-AllowEntryMatch` and keep the matched entry. The "ancestor of a critical root" check stays as it is. `Reset-ProtectionCache` keeps working.
- [ ] **Step 4:** Run Protection tests, then the full suite. Expected: all PASS.
- [ ] **Step 5:** Commit `feat: pattern-restricted deletion allowlist`.

### Task 2: Enforce restrictions in analysis, cleanup and the per-file gate

**Files:**
- Modify: `DiskCleaner.Common.psm1` (new `Merge-AllowRestriction`, `$script:UnitWork` `$file` block)
- Modify: `Invoke-DiskAnalysis.ps1` (`'Files'` branch around lines 146-195, and the custom-path measurement)
- Modify: `Invoke-DiskCleanup.ps1` (`'Files'` branch around lines 198-268)
- Test: `tests/Protection.Tests.ps1`, `tests/Cleanup.Tests.ps1`

**Interfaces:**
- Consumes: `Get-PathProtection(...).Restriction` (Task 1).
- Produces: `Merge-AllowRestriction -Include <string[]> -Exclude <string[]> -MinAgeHours <double> -NoRecurse <bool> -Restriction <object>` returns `@{ Include; RequireInclude; Exclude; MinAgeHours; NoRecurse }`. Rules: `RequireInclude` = restriction `Include` (`@()` when it is `@('*')` or there is no restriction). `Exclude` = union. `MinAgeHours` = max. `NoRecurse` = OR. `Include` unchanged. A file must match `Include` AND (`RequireInclude` empty OR any `RequireInclude`). UnitWork reads `$Ctx['RequireInclude']`. `Get-SafeFiles` / `Get-TargetFiles` / `Measure-Target` gain `-RequireInclude [string[]]` with the same meaning.

- [ ] **Step 1: Failing tests.**
  - `Merge-AllowRestriction` with restriction `{Include=setupapi.*.log; Exclude=setupapi.dev.log; MinAgeHours=720; NoRecurse=$true}` and item `{Include='*'; MinAgeHours=0; NoRecurse=$false}` → `RequireInclude = setupapi.*.log`, `MinAgeHours = 720`, `NoRecurse = $true`, `Exclude` contains `setupapi.dev.log`.
  - UnitWork on a fake root holding `setupapi.dev.log`, `setupapi.dev.20250101_000000.log` (both 40 days old) and `other.txt`, with Ctx `Include='*'`, `RequireInclude='setupapi.*.log'`, `Exclude='setupapi.dev.log'` → only `setupapi.dev.20250101_000000.log` is deleted (`DryRun` false). Uses the existing UnitWork test pattern in `Cleanup.Tests.ps1`.
  - `Get-SafeFiles -RequireInclude 'Archive-*.evtx'` on a fake root lists only matching files.
- [ ] **Step 2:** Run. Expected: FAIL (`Merge-AllowRestriction` not found / extra files deleted).
- [ ] **Step 3: Implement.**
  - Analysis `'Files'`: after `Get-PathProtection`, merge when `$prot.Restriction` exists and pass the merged values to `Measure-Target`. Store the merged `Include`/`Exclude`/`MinAgeHours`/`NoRecurse` plus `RequireInclude` on the plan item. Do the same for custom paths.
  - Cleanup `'Files'`: after the protection re-check, recompute the merge from `$prot.Restriction` (code, not plan). Put `RequireInclude`, `Exclude`, `MinAgeHours`, `NoRecurse` into `$ctx`. `RemoveEmpty` only when `RequireInclude` is empty.
  - Add the `$plan` default `RequireInclude = @()` in `Add-PlanItem`.
- [ ] **Step 4:** Run the full suite. Expected: PASS.
- [ ] **Step 5:** Commit `feat: enforce allowlist file patterns in analysis, cleanup and per-file gate`.

### Task 3: WIN-* catalog items

**Files:**
- Modify: `skills/windows-disk-cleaner/scripts/DiskCleaner.Targets.ps1` (header: no-impact rule. New block `# ------- windows junk (no-impact rule)`)
- Modify: `Invoke-DiskAnalysis.ps1` (non-admin row for `WIN-*` system items)
- Test: create `tests/Windows.Tests.ps1`

**Interfaces:**
- Consumes: Tasks 1-2.
- Produces: catalog keys `WIN-SVCTEMP` (3 entries with the same key, one per folder), `WIN-LOGS` (one entry per `Logs` sub-folder, same key), `WIN-PANTHER`, `WIN-SETUPAPI`, `WIN-DEBUG`, `WIN-RDPCACHE`, `WIN-ELEVDIAG`, `WIN-BURN`, `WIN-STORETEMP` (3 entries: `{U}\AppData\Local\Packages\*\AC\INetCache`, `...\*\AC\Temp`, `...\*\TempState`). Path, Include, Exclude, MinAgeHours, Risk, Category and Note are copied from the spec table. No `IndividualApproval`.

- [ ] **Step 1: Failing tests** in `tests/Windows.Tests.ps1`:
  - Every `WIN-*` key above exists. None has `IndividualApproval`. Every key except `WIN-STORETEMP` is Safe. `WIN-STORETEMP` is Attention.
  - For each `WIN-*` System entry: `Get-PathProtection` on its path is not Critical, and the catalog `Include` patterns are a subset of the restriction `Include`, or the restriction is `*`. This catches a catalog/allowlist mismatch.
  - No `WIN-*` path contains `Prefetch`, `winevt`, `LogFiles\WMI`, `Diagnosis`, `LocalCache` or `IconCache` (no-impact guard).
  - `WIN-STORETEMP` path for a denylisted package resolves Critical (uses `Get-PathProtection`).
- [ ] **Step 2:** Run. Expected: FAIL (keys missing).
- [ ] **Step 3: Implement** the catalog entries. In the analysis, when `-not $isAdmin`, `$t.Scope -eq 'System'`, the key matches `WIN-*`, the path exists and `$m.Files -eq 0` with a `Not readable` skip, add a `ReportOnly` item: Risk `Attention`, Note `"$($t.Note) Skipped: needs an elevated shell."`. Do not drop it.
- [ ] **Step 4:** Full suite PASS. Then run a real read-only analysis: `pwsh -NoProfile -Command "& '.\skills\windows-disk-cleaner\scripts\Invoke-DiskAnalysis.ps1' -SkipContainers -SkipBigFolders"`. Expected: no errors. `WIN-*` items appear (e.g. `WIN-STORETEMP` for MSTeams), and none for denylisted packages.
- [ ] **Step 5:** Commit `feat: add no-impact Windows junk items`.

Builder call: one plan item per resolved package sub-folder (existing `*` expansion, empty ones skipped) instead of one per profile. The report merges items under 1 MB.

### Task 4: CleanMgr method

**Files:**
- Create: `skills/windows-disk-cleaner/scripts/DiskCleaner.CleanMgr.psm1`
- Modify: `DiskCleaner.Targets.ps1` (`CM-UPGLOGS` Handler `Windows Upgrade Log Files`, `CM-SETUPTMP` Handler `Temporary Setup Files`, both Scope System, Risk Safe, Method `CleanMgr`, Category `Windows Update` / `Windows temp`)
- Modify: `Invoke-DiskAnalysis.ps1` (import module, `'CleanMgr'` branch: item only when the handler key exists. `SizeBytes` 0, note "gain unknown, measured by the free-space delta". Path `cleanmgr:<Handler>`)
- Modify: `Invoke-DiskCleanup.ps1` (import, estimate shows `unknown (cleanmgr)`, `CleanMgr` runs once for all approved CM items, after `Files` items. Order value 5)
- Test: `tests/CleanMgr.Tests.ps1`

**Interfaces:**
- Produces (module exports):
  - `$script:CleanMgrSlot = '0651'`, `Get-CleanMgrKeyRoot` → `'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'`.
  - `Test-CleanMgrHandler -Handler <string> [-KeyRoot <string>]` → `[bool]`.
  - `Get-CleanMgrForeignFlags -Approved <string[]> [-KeyRoot]` → `string[]`: handlers not in `Approved` that already have `StateFlags0651`.
  - `Invoke-CleanMgrRun -Handlers <string[]> [-KeyRoot] [-TimeoutSec 7200] [-DryRun] [-Audit <writer>] [-Phase] [-Ids]` → `[pscustomobject]@{ Status = 'Done'|'Error'|'Refused'|'DryRun'; Detail; FreedBytes }`. Order: refuse if `Get-CleanMgrForeignFlags` returns anything. Record the previous values, set DWORD 2, call `Start-CleanMgrProcess`, then in `finally` restore the previous value or remove the value. `FreedBytes` = system drive free bytes after - before (min 0).
  - `Start-CleanMgrProcess -Slot <string> -TimeoutSec <int>` → exit code (`-1` on timeout, process never killed). It is the only place that starts `cleanmgr.exe /sagerun:<slot>`. Tests mock it.
- Cleanup takes handler names from the catalog by `Key`, never from `plan.json`.

- [ ] **Step 1: Failing tests** (registry root `HKCU:\Software\wdc-tests-<guid>\VolumeCaches` with sub-keys `Windows Upgrade Log Files`, `Temporary Setup Files`, `DownloadsFolder`):
  - Run with both handlers and the mocked process returning 0 → values exist during the mock call (assert inside the mock) and are absent afterwards. `Status` is `Done`.
  - `Temporary Setup Files` had `StateFlags0651 = 7` before → after the run it is 7 again.
  - The mock throws → `Status` is `Error`, and values are restored/removed.
  - `DownloadsFolder` has `StateFlags0651 = 2`, approved only `Windows Upgrade Log Files` → `Status` is `Refused`, the mock is never called, and no value is written.
  - `-DryRun` → no value written, mock not called, Detail matches `would run: cleanmgr /sagerun:0651`.
- [ ] **Step 2:** Run. Expected: FAIL (module missing).
- [ ] **Step 3:** Implement the module and wire analysis and cleanup. Non-admin: cleanup skips with `Requires elevation` (existing rule). Analysis non-admin adds the item as `ReportOnly`, "Skipped: needs an elevated shell".
- [ ] **Step 4:** Full suite PASS. Real check: `Invoke-DiskCleanup.ps1 -PlanPath <new plan> -Approve <CM ids> -DryRun`. Expected: `would run: cleanmgr /sagerun:0651 (handlers: ...)`, and no registry change: `Get-ItemProperty` on both handler keys shows no `StateFlags0651`.
- [ ] **Step 5:** Commit `feat: native Disk Cleanup handlers with restored StateFlags`.

### Task 5: Docs and version

**Files:**
- Modify: `skills/windows-disk-cleaner/SKILL.md`. Add the no-impact rule paragraph. Add a "Built-in items added in 0.4.0" table (WIN-*/CM-*). Under "What the scripts guarantee", add the restricted allowlist, the Packages denylist, and the registry exception (StateFlags0651 only, restored). In the help text "analisar" line, mention "lixo do Windows (logs antigos, temporários de serviços, cache dos apps da Loja)". Add `CleanMgr` to the Files table and the Docker-free methods list.
- Modify: `.claude-plugin/plugin.json` version `0.4.0`; `CHANGELOG.md` entry 0.4.0 (fix + feature); `README.md` item list.

- [ ] **Step 1:** Edit the docs and run the full suite. Expected: PASS.
- [ ] **Step 2:** Commit `docs: document Windows junk items and bump to 0.4.0`.
