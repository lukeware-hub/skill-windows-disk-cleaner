# CleanMgr Journal Follow-ups Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Close the five deferred items of the 0.4.0 final review in the StateFlags journal: atomic journal write, run lock, free-space read placement, journal slot validation, and a guided recovery command.

**Architecture:** All registry logic stays in `skills/windows-disk-cleaner/scripts/DiskCleaner.CleanMgr.psm1`. A named mutex serializes CleanMgr runs and recovery. The journal is written through a temp file plus an atomic move. A new `Invoke-CleanMgrRecovery` (plan → confirm) is exposed through `Invoke-DiskCleanup.ps1 -RecoverCleanMgr`. The analysis surfaces an orphaned journal as a ReportOnly row.

**Tech Stack:** PowerShell 7, Pester 5.5+ (Pester 6 OK).

**Spec:** `docs/superpowers/specs/2026-11-28-windows-junk-design.md` (section "New native method: CleanMgr"). Approved change plan: `C:\Users\Administrator\.claude\plans\vamos-implemtear-solucao-para-optimized-eagle.md`.

## Global Constraints

- Registry: only `StateFlags0651` values under `HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches\<handler>`. Every write and restore is audited as `RegistrySet` / `RegistryRestore`. Restores run first; audit lines follow, each in a try/catch that swallows errors.
- Fail closed: any read error, lock contention or unusable journal returns `Refused` with nothing written and `Start-CleanMgrProcess` not invoked.
- Recovery never removes a value unless it is the journal's own restore, or a `StateFlags0651` value of kind `DWord` with data `2`. It never writes without `-Confirmed`.
- Lock: named mutex, default name `Global\WindowsDiskCleaner-CleanMgr`, acquired with `WaitOne(0)`. `AbandonedMutexException` counts as acquired. Released in an outer `finally`. The `-LockName` parameter is for tests.
- Journal file: `cleanmgr-stateflags-journal.json` in `Get-DataRoot`. The temp file is `<journal>.tmp`.
- Tests: registry only under `HKCU:\Software\wdc-tests-<guid>`; journal only in `New-TestRoot` folders; unique `-LockName` per test; `Start-CleanMgrProcess` always mocked; never start cleanmgr; never run anything `-Confirmed` against HKLM.
- No version bump: these changes join 0.4.0, which is unreleased. Code, comments, commits and docs in English, except the pt-BR help text block in SKILL.md.
- Full suite: `pwsh -NoProfile -File tests\Run-Tests.ps1` must exit 0 after every task.
- Commit trailer, required on every commit:
  `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>` and `Claude-Session: https://claude.ai/code/session_01TBannbHNesLRYywR3R8SY2`.

## Review Focus

1. A second run while the first holds the lock: Refused, nothing written, journal of the first untouched. Test in T1.
2. A crash between writing `<journal>.tmp` and the move: no final journal, so the next run deletes the stale `.tmp` and proceeds normally. Test in T1.
3. A journal from another slot, or with an unparsable Kind, is never used for restore and never deleted automatically. The refusal points at `-RecoverCleanMgr`. Test in T2.
4. Recovery on an unreadable journal leaves `DWORD 7` and `String "2"` values untouched and removes only `DWORD 2`. Test in T3.
5. `-RecoverCleanMgr` without `-Confirmed` changes nothing, even when values are found. Test in T3.

---

### Task 1: Atomic journal, run lock, free-space read

**Files:**
- Modify: `skills/windows-disk-cleaner/scripts/DiskCleaner.CleanMgr.psm1` (`Write-CleanMgrJournal`, `Invoke-CleanMgrRun`, new private helpers)
- Test: `tests/CleanMgr.Tests.ps1`

**Interfaces:**
- Produces:
  - `Move-CleanMgrJournalFile -Source <string> -Destination <string>` (private, mockable): wraps `[IO.File]::Move($Source, $Destination, $true)`.
  - `Enter-CleanMgrLock -Name <string>`: returns the `[System.Threading.Mutex]`, or `$null` when another holder has it.
  - `Exit-CleanMgrLock -Mutex <Mutex>`: releases and disposes; never throws.
  - `Invoke-CleanMgrRun` gains `[string]$LockName = 'Global\WindowsDiskCleaner-CleanMgr'`. `-DryRun` does not take the lock.
  - `Get-CleanMgrJournalPath` is exported (T4 uses it).

- [ ] **Step 1: Failing tests** (`Describe 'CleanMgr journal and lock'`):
  - `Mock Move-CleanMgrJournalFile { throw 'disk full' }` → `Status` Refused, no `StateFlags0651` on the approved handler, `Start-CleanMgrProcess` invoked 0 times, and neither the journal nor `<journal>.tmp` exists.
  - A pre-existing `<journal>.tmp` with garbage and no final journal → the run is `Done` and `<journal>.tmp` is gone.
  - A second runspace holds the mutex. It runs `[System.Threading.Mutex]::new($false, $name)`, then `WaitOne()`, then waits on a `ManualResetEvent` passed in. The run returns `Refused`, `Detail -match 'another disk cleaner run'`, the mock is invoked 0 times and no value is written. After the event is set and the runspace ends, the same call returns `Done`.
  - Abandoned mutex: a runspace takes the mutex and ends without releasing it. The run is then `Done`.
  - `Mock Get-SystemDriveFreeBytes { throw 'drive gone' }` → `Status` Done, value removed, journal removed, `FreedBytes` 0, and `Detail -match 'free space'`.
- [ ] **Step 2:** `pwsh -NoProfile -Command "Invoke-Pester tests\CleanMgr.Tests.ps1 -Output Detailed"` shows the new tests FAILING.
- [ ] **Step 3: Implement.**
  - `Write-CleanMgrJournal` writes `<Path>.tmp` with `[IO.File]::WriteAllText`, then calls `Move-CleanMgrJournalFile`. On failure it deletes the `.tmp` and rethrows.
  - In `Invoke-CleanMgrRun`, when not `-DryRun`, take the lock before the orphan check and wrap the rest in `try { ... } finally { Exit-CleanMgrLock }`. Delete a stale `<journal>.tmp` right after taking the lock.
  - Read `$before` inside a `try` placed before the journal write. On failure, `$before = $null` and add the note "free space could not be measured". Compute `FreedBytes` only when `$before` is not null.
- [ ] **Step 4:** Run CleanMgr tests, then the full suite. Expected: PASS.
- [ ] **Step 5:** Commit `fix: atomic CleanMgr journal, run lock and safe free-space read`.

### Task 2: Journal slot check and actionable refusals

**Files:** `DiskCleaner.CleanMgr.psm1` (`Read-CleanMgrJournal`, orphan branch of `Invoke-CleanMgrRun`). Test: `tests/CleanMgr.Tests.ps1`.

**Interfaces:**
- Consumes: T1 lock and journal path.
- Produces: refusal `Detail` strings that always contain `-RecoverCleanMgr` when an orphaned journal blocks a run.

- [ ] **Step 1: Failing tests.**
  - A journal with `Slot = '0652'`, a journal with no `Slot`, and a journal with `Kind = 'Bogus'` are each `Refused`.
  - In each case the journal is kept byte-identical, nothing is written, and `Detail -match '-RecoverCleanMgr'`.
  - Existing tests for an unreadable JSON journal and a failed restore must now also match `-RecoverCleanMgr`.
  - For the failed restore, `Detail` must list the handler name and the expected previous value (e.g. `7 (DWord)`).
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3: Implement.**
  - `Read-CleanMgrJournal` throws `"journal slot '<x>' is not <slot>"` when the slot is missing or different.
  - It parses `Kind` with `[Enum]::TryParse` and throws `"journal holds an unknown value kind '<k>' for <handler>"`.
  - Every orphan refusal `Detail` ends with: `To recover: run Invoke-DiskCleanup.ps1 -RecoverCleanMgr to see the plan, then again with -Confirmed.`
  - Restore-failure details name `handler: expected <value> (<kind>) or absent — <error>`.
- [ ] **Step 4:** CleanMgr tests, then the full suite. Expected: PASS.
- [ ] **Step 5:** Commit `fix: validate CleanMgr journal slot and make refusals actionable`.

### Task 3: Guided recovery (`Invoke-CleanMgrRecovery`, `-RecoverCleanMgr`)

**Files:**
- Modify: `DiskCleaner.CleanMgr.psm1`. Refactor the orphan restore loop into private `Restore-CleanMgrFromJournal`, and the handler scan into private `Get-CleanMgrSlotValues`. Add exported `Invoke-CleanMgrRecovery`.
- Modify: `skills/windows-disk-cleaner/scripts/Invoke-DiskCleanup.ps1` (parameter sets).
- Test: `tests/CleanMgr.Tests.ps1`. Script-level tests go in `tests/Windows.Tests.ps1` using its copied-scripts harness.

**Interfaces:**
- Consumes: T1 `Enter-CleanMgrLock` / `Exit-CleanMgrLock`, `-LockName`; T2 `Read-CleanMgrJournal` (strict).
- Produces:
  - `Restore-CleanMgrFromJournal -Entries <object[]> -Name <string> -Audit -Phase -TargetId -Reason <string>`. It returns `[pscustomobject[]]` outcomes `{ Path; Result = Done|Error; Reason }`, restores first and audits after. `Invoke-CleanMgrRun`'s orphan branch calls it with Reason `orphaned journal`.
  - `Get-CleanMgrSlotValues -KeyRoot <string>`. It returns `[pscustomobject[]]` `{ Handler; Path; Kind; Value }` for every handler key holding `StateFlags<slot>`. It fails closed with the same `SubKeyCount` check and is now used by `Get-CleanMgrForeignFlags`, whose result must be unchanged.
  - `Invoke-CleanMgrRecovery [-KeyRoot] [-JournalPath] [-LockName] [-Confirmed] [-Audit] [-Phase = 'Recover']`. It returns `[pscustomobject]@{ Status = Plan|Done|Error|Refused; Detail; Source = Journal|Scan; Actions = @({ Path; Action = Restore|Remove|Keep; From; To; Reason }) }`.
    - Takes the lock, so it is `Refused` when the lock is busy.
    - With a readable journal: `Source` is Journal and each entry becomes a Restore/Remove action.
    - Otherwise (journal unreadable or absent): `Source` is Scan. A `DWord` 2 becomes Remove; any other value becomes Keep, with a reason.
    - Without `-Confirmed` it returns `Plan` and writes nothing, not even the journal or `.tmp`.
    - With `-Confirmed` it applies the actions (Journal source via `Restore-CleanMgrFromJournal` with reason `recovery`; Scan source via `Remove-ItemProperty`, audited `RegistryRestore` / `recovery`), then deletes the journal and `.tmp`. Any failed action sets `Status` Error and keeps the journal.
  - `Invoke-DiskCleanup.ps1`:
    - Parameter set `Plan` (default) is the current parameters, with `PlanPath` mandatory only there.
    - Parameter set `Recover` has `[switch]$RecoverCleanMgr` (mandatory) and `[switch]$Confirmed`.
    - In Recover mode it requires admin (else prints `Requires elevation` and exits 1), creates the run folder and `audit.csv` like the plan mode, and calls `Invoke-CleanMgrRecovery`.
    - It prints one line per action (`  [Remove] <path> (DWord 2)`), then `RECOVERY_PLAN=<n>` (no `-Confirmed`) or `RECOVERY_RESULT=<Status>`, then exits.

- [ ] **Step 1: Failing tests.**
  - Plan mode with a readable journal (prior 7 on one handler, absent on another, both now 2): `Status` Plan, `Source` Journal, two actions, registry unchanged, journal kept.
  - Confirmed with that journal: 7 is back, the created value is removed, the journal and `.tmp` are gone, and the audit has 2 `RegistryRestore` rows with reason `recovery`.
  - Journal is garbage, with handlers A = `DWord 2`, B = `DWord 7`, C = `String '2'`: the plan has `Source` Scan, Remove on A and Keep on B and C. Confirmed: A is removed, B and C are unchanged, and the journal is deleted.
  - No journal and no values: `Status` Plan with 0 actions. Confirmed returns `Done` with 0 actions.
  - Lock busy (runspace holder from T1): `Refused`, nothing written.
  - `Get-CleanMgrForeignFlags` regression tests from 0.4.0 stay green.
  - Script level: the copied harness runs `Invoke-DiskCleanup.ps1 -RecoverCleanMgr` with `Test-IsAdmin` mocked `$true` and `Invoke-CleanMgrRecovery` mocked to return 1 Remove action with Status Plan. The output contains `RECOVERY_PLAN=1`. The mock receives `-Confirmed:$false`, and `-PlanPath` is not required. With `Test-IsAdmin` `$false`, the output contains `Requires elevation` and the mock is invoked 0 times.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement per the Interfaces block.
- [ ] **Step 4:** CleanMgr and Windows tests, then the full suite. Expected: PASS.
- [ ] **Step 5:** Commit `feat: guided CleanMgr recovery command`.

### Task 4: Orphaned-journal row in the analysis and docs

**Files:**
- Modify: `skills/windows-disk-cleaner/scripts/Invoke-DiskAnalysis.ps1`. After the catalog loop, add the row when `Test-Path (Get-CleanMgrJournalPath)` holds.
- Modify: `skills/windows-disk-cleaner/SKILL.md`, `README.md`, `CHANGELOG.md` (0.4.0 entry), `docs/superpowers/specs/2026-11-28-windows-junk-design.md`.
- Test: `tests/Windows.Tests.ps1` (copied-scripts harness).

**Interfaces:**
- Consumes: T1 exported `Get-CleanMgrJournalPath`; T3 `-RecoverCleanMgr`.
- Produces: the plan item. Key `CM-JOURNAL`, Method `ReportOnly`, Category `Windows Update`, Risk `Attention`, Path = the journal path. Note exactly: `A cleanmgr run did not finish: StateFlags0651 values may still be set. The next approved CleanMgr run restores them, or run Invoke-DiskCleanup.ps1 -RecoverCleanMgr (plan first, then -Confirmed).`

- [ ] **Step 1: Failing tests.** With `Get-CleanMgrJournalPath` mocked to an existing temp file, the plan has one `CM-JOURNAL` ReportOnly item with that Note. When the file is absent, there is no such item.
- [ ] **Step 2:** Run. Expected: FAIL.
- [ ] **Step 3:** Implement the row. Then update the docs:
  - SKILL.md:
    - Add a section "Recovering a refused cleanmgr run": when it happens, the plan command, an AskUserQuestion confirmation naming each action, and the `-Confirmed` command.
    - Add the Short-commands row `recuperar cleanmgr` → `-RecoverCleanMgr` plan, then confirm.
    - Add the pt-BR help-text line `/windows-disk-cleaner recuperar cleanmgr`.
    - Add guarantees: atomic journal, lock, and recovery removes only `DWORD 2` / journal values.
  - README: extend the registry bullet.
  - CHANGELOG: add 0.4.0 bullets.
  - Spec: update the CleanMgr section.
- [ ] **Step 4:** Full suite PASS. Then the read-only checks:
  - `pwsh -NoProfile -Command "& '.\skills\windows-disk-cleaner\scripts\Invoke-DiskCleanup.ps1' -RecoverCleanMgr"` prints `RECOVERY_PLAN=0`;
  - the analysis with `-SkipContainers -SkipBigFolders` shows no `CM-JOURNAL` row;
  - the HKLM `VolumeCaches` handlers have no `StateFlags0651`.
- [ ] **Step 5:** Commit `docs: document CleanMgr lock, atomic journal and recovery`.
