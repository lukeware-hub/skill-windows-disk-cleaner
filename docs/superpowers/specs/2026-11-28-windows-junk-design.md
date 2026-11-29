# Windows junk cleanup - design

Date: 2026-11-28. Target version: 0.4.0 of the `windows-disk-cleaner` skill.

## Intent

The user wants the skill to clean every kind of junk that **Windows itself** produces: logs,
caches and temporary files. This part is about Windows only (not developer tools). The user first
chose the aggressive scope with confirmation, then added a hard rule that overrides it:

> **No-impact rule:** the skill must never delete anything that impacts Windows or any application.

"Impact" here means any change a person or program could notice after the cleanup: slower boot or
app start, a sign-in asked again, lost offline data, lost ability to roll back, reset, repair,
uninstall or diagnose, or a component an app loads. Junk is only what Windows and apps no longer
read: rotated/old logs, temp files of finished processes, caches that are not used for state.

## Goals

- Add built-in catalog items for Windows junk the skill does not cover today, each one passing the
  no-impact rule (table below).
- Add a native method `CleanMgr` for the Disk Cleanup handler that only removes leftovers
  (`Active Setup Temp Folders`, shown by Windows as "Temporary Setup Files": `*.tmp` in
  `msdownld.tmp` left by setup programs that are no longer running).
- Keep today's guarantees: survey -> estimate -> explicit confirmation, protection lists,
  symlink/junction guard, per-file gate, audit log, files in use skipped, never forced.
- Write the no-impact rule into `SKILL.md` and the catalog header as the admission test for every
  `WIN-*` / `CM-*` item, so future items cannot slip in.

## Non-goals (removed by the no-impact rule)

| Removed | Why it impacts |
|---|---|
| Prefetch | Boot and app start slower for days. |
| Archived event logs (`Archive-*.evtx`), WMI / telemetry traces (`LogFiles\WMI`, `Diagnosis\ETLLogs`) | Loses the history used to diagnose problems. |
| Store app `LocalCache` | Some apps (new Teams, WhatsApp) keep sign-in and offline data there. |
| `IconCache.db` | Explorer reads it; icons go blank until rebuilt. |
| Disk Cleanup: `Previous Installations`, `Device Driver Packages`, `Windows ESD installation files` | Removes rollback, driver rollback, and the local image used by "Reset this PC". |
| Disk Cleanup: `Update Cleanup` | Same job as the existing DISM item; can remove the ability to uninstall updates. |
| Disk Cleanup: `Downloaded Program Files` | Holds installed ActiveX controls that apps may load. |
| Disk Cleanup: `Windows Upgrade Log Files` (was `CM-UPGLOGS`) | Windows' own description: deleting them makes setup problems harder to troubleshoot; no age limit. Loses diagnosis. `WIN-LOGS` / `WIN-PANTHER` already cover old setup logs with a 30-day minimum. |
| Disk Cleanup key `Temporary Setup Files` (`setupcln.dll`) | Despite its key name, this is Windows upgrade staging ("Temporary Windows installation files"), not setup leftovers. The leftovers handler is `Active Setup Temp Folders`. |
| Event log clearing, `Installer\$PatchCache$`, `SoftwareDistribution\DataStore`, Defender folders, font cache, `WinSxS` files, restore points, recent items / jump lists, cookies | Break repair, uninstall, update history, protection, backups or user state. |

Existing items of the skill are **not** changed by this design: the user decided the no-impact
rule applies only to the new Windows items (`WIN-*`, `CM-*`). Existing items keep their warnings and
confirmation flow.

## Anti-goals

- Any noticeable effect on Windows or an app after the cleanup (the rule above).
- Opening the allowlist so wide that a `pasta <caminho>` (custom path) survey could delete files in
  `C:\Windows` that the catalog items do not.
- Registry left modified after a `CleanMgr` run.

## Approaches (decided)

| | Approach | Trade-off |
|---|---|---|
| **A (picked)** | Extend the catalog (`DiskCleaner.Targets.ps1`) with new `Files` items, add narrow allowlist entries, add one native method `CleanMgr`. | Reuses every safety layer; each item has an estimate, audit and tests. Registry is written in exactly one bounded place. |
| B | Only `cleanmgr /sagerun` | No size estimate before confirmation; no Store app temp. |
| C | Separate "Windows junk" module | Duplicates protection logic. |

## New catalog items

| Key | Scope | Path | Include / Exclude | Min age | Risk | Category | Note to show |
|---|---|---|---|---|---|---|---|
| `WIN-SVCTEMP` | System | `%SystemRoot%\ServiceProfiles\LocalService\AppData\Local\Temp`, `...\NetworkService\AppData\Local\Temp`, `%SystemRoot%\System32\config\systemprofile\AppData\Local\Temp` (one item per existing folder) | `*` | 24 h | Safe | Windows temp | Temp folders of Windows services. |
| `WIN-LOGS` | System | `%SystemRoot%\Logs\<sub>` for sub in `WindowsUpdate, MoSetup, NetSetup, SIH, waasmedic, DPX, WinREAgent, PITR, SetupDiag` (one item per existing folder) | `*.log *.etl *.txt *.cab` | 30 days | Safe | Old logs | Old Windows setup/update logs Windows no longer reads. |
| `WIN-PANTHER` | System | `%SystemRoot%\Panther` | `*.log *.etl *.txt`; Exclude `*.xml` (unattend files) | 30 days | Safe | Old logs | Setup logs of past upgrades. |
| `WIN-SETUPAPI` | System | `%SystemRoot%\INF` | `setupapi.*.log` except the live `setupapi.dev.log`, `setupapi.app.log`, `setupapi.setup.log`, `setupapi.offline.log`; NoRecurse | 30 days | Safe | Old logs | Rotated driver-install logs. |
| `WIN-DEBUG` | System | `%SystemRoot%\Debug` | `*.log *.bak`; NoRecurse | 30 days | Safe | Old logs | Old debug logs. |
| `WIN-RDPCACHE` | User | `{U}\AppData\Local\Microsoft\Terminal Server Client\Cache` | `*` | 24 h | Safe | Windows caches | Remote Desktop image cache; files of an open session are locked and skipped. |
| `WIN-ELEVDIAG` | User | `{U}\AppData\Local\ElevatedDiagnostics` | `*` | 24 h | Safe | Windows temp | Leftovers of finished Windows troubleshooters. |
| `WIN-BURN` | User | `{U}\AppData\Local\Microsoft\Windows\Burn\Burn` | `*` | 24 h | Safe | Windows temp | Files staged for a disc burn that never happened. |
| `WIN-STORETEMP` | User | `{U}\AppData\Local\Packages\<pkg>\AC\INetCache`, `...\AC\Temp`, `...\TempState` | `*` | 24 h | Attention | Store apps | Store app web cache and temp (Windows may delete `TempState` itself). The app re-downloads web content; nothing it needs to run or sign in lives here. Close the app for full effect. Note lists top 5 apps by size. |

Risk of `WIN-STORETEMP` is Attention only because it touches third-party app folders; it still
passes the no-impact rule. One plan item per profile.

Measured on the user's machine (2026-11-28): Store app temp/web cache part of 2.34 GB (Teams
1.27 GB), `Logs` sub-folders ~90 MB, Panther 35 MB.

## Store app scope (decided by the user)

`WIN-STORETEMP` covers every package except a fixed system denylist, kept in
`DiskCleaner.Common.psm1` and enforced both at analysis and by the per-file gate (a denylisted
package stays under the critical `Packages` root):
`Microsoft.AAD.BrokerPlugin_*`, `Microsoft.Windows.ShellExperienceHost_*`,
`Microsoft.Windows.StartMenuExperienceHost_*`, `Microsoft.Windows.CloudExperienceHost_*`,
`Microsoft.WindowsStore_*`, `Microsoft.StorePurchaseApp_*`, `MicrosoftWindows.Client.*`,
`Microsoft.Windows.Search_*`, `Microsoft.LockApp_*`, `Microsoft.AccountsControl_*`,
`Microsoft.Windows.ContentDeliveryManager_*`, `windows.immersivecontrolpanel_*`,
`Microsoft.Windows.SecHealthUI_*`, `Microsoft.SecHealthUI_*`, `Microsoft.Windows.Apprep.ChxApp_*`.

## New native method: `CleanMgr`

- Catalog list (fixed): `CM-SETUPTMP` = handler `Active Setup Temp Folders` (Safe; folder
  `msdownld.tmp`, `*.tmp`). Offered only when the handler key exists under
  `HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches`. The machinery stays
  generic (any number of catalog handlers, one run).
- Size: the estimate shows "gain unknown" (`unknown (cleanmgr)`), measured by the system-drive
  free-space delta afterwards (same as `ComponentStore`): cleanmgr does not report what it would
  free.
- Cleanup (admin only): writes `StateFlags<NNNN>` (DWORD 2) only under the approved handlers' keys
  with a fixed skill-owned slot, runs `cleanmgr.exe /sagerun:<NNNN>` once for all approved `CM-*`
  items, waits (never killed; a long timeout reports and leaves it), then in a `finally` block
  restores the previous value or removes the value it created. Refused when any non-approved handler
  already has `StateFlags<NNNN>` set, and also when that check cannot read the key root, any handler
  key or its value names, or reads fewer handler keys than the key root holds (fails closed).
- Journal: before any write, the previous state of each value (handler, existed, kind, data) is
  saved to `cleanmgr-stateflags-journal.json` in the skill data folder; a journal that cannot be
  written refuses the run. It is removed once every value is restored. A run killed before its
  `finally` leaves the journal: the next run restores those values first (`RegistryRestore`, reason
  `orphaned journal`) and removes it before anything else; a journal it cannot use refuses the run and
  is kept. `-DryRun` only reports an orphaned journal. Every registry write/restore is logged in `audit.csv`
  (`RegistrySet` / `RegistryRestore`). `FreedBytes` = system-drive free-space delta.
- Atomic journal: written to `<journal>.tmp` and moved into place (Windows PowerShell 5.1-safe
  fallback), so a crash leaves either no journal or a whole one; a stale `.tmp` is deleted by the next
  run. Reading is strict: slot `0651` and a Kind from a fixed whitelist, otherwise the journal is
  unusable, never used and never deleted automatically.
- Run lock: named mutex `Global\WindowsDiskCleaner-CleanMgr`, taken with `WaitOne(0)` (an abandoned
  mutex counts as acquired) and released in an outer `finally`. A second real run is `Refused` with
  nothing written. `-DryRun` and the recovery plan take no lock.
- Refusals about the journal end with `To recover: run Invoke-DiskCleanup.ps1 -RecoverCleanMgr to see
  the plan, then again with -Confirmed.`
- Recovery: `Invoke-DiskCleanup.ps1 -RecoverCleanMgr` plans; `-RecoverCleanMgr -Confirmed
  -ExpectSource <Journal|Scan> -ExpectActions <n>` applies (admin only). `Source Journal`
  restores the journal's values; `Source Scan` (no usable journal) removes only `StateFlags<NNNN>`
  values of kind DWord with data 2 and keeps anything else. A DWORD 2 left on a non-approved handler
  is in the plan only with `Source Scan`; after a `Source Journal` recovery the plan is run again. It
  prints one line per action, then `RECOVERY_SOURCE=<Journal|Scan>` and `RECOVERY_PLAN=<n>`, or
  `RECOVERY_RESULT=<Status>`. Without `-Confirmed` nothing is written. `-Confirmed` without both
  expect values is refused by the script; a recomputed source or number of non-Keep actions that
  differs from them is `Refused` with nothing written (the state changed since the plan). A usable
  journal is deleted only when every action succeeded.
- Journal read vs. parse: a journal that exists but cannot be read (locked, access denied, I/O error)
  makes recovery `Refused` in plan and confirm mode, journal untouched, nothing written. Only bad
  content (JSON, Entries, slot, kind, handler name) leads to `Source Scan`; a confirmed scan renames
  that journal to `<journal>.unusable-<yyyyMMdd-HHmmss>` (kept as evidence, named in the detail).
- A directory at the journal path refuses runs (also `-DryRun`) and recovery with `journal path is a
  directory: <path>; remove it by hand`; it is never deleted automatically.
- A journal entry whose handler key no longer exists: no previous value -> done (nothing to remove);
  a previous value -> error. Keys are never recreated. Same rule for the orphan branch and recovery.
- Known limitation: the journal lives in the running user's `%LOCALAPPDATA%`, while the lock and the
  `HKLM` values are machine-wide; a run from another admin account does not see that journal.
- Analysis: a leftover journal adds the report-only row `CM-JOURNAL` (Windows Update, Attention) with
  the journal path and the recovery hint.
- `-DryRun` prints `would run: cleanmgr /sagerun:<NNNN> (handlers: ...)` and writes nothing.
- Handler names come from the catalog at cleanup time, never from `plan.json`.

## Allowlist and protection changes

- `Get-DeletionAllowlist` gains the exact folders above under `C:\Windows`. Entries become
  pattern-restricted (`Path`, `Include`, `Exclude`, `MinAgeHours`, `NoRecurse`) and the per-file gate
  enforces them, so a custom path on `C:\Windows\INF` can still delete only rotated
  `setupapi.*.log` older than 30 days.
- `Packages` stays a critical root; only `AC\INetCache`, `AC\Temp`, `TempState` of non-denylisted
  packages are allowed. Wildcard segments are matched per path segment, never as a prefix.
- System items without admin: shown as report-only "Skipped: needs an elevated shell." when the
  folder exists but cannot be read; folders whose existence cannot be checked without admin (for
  example under `ServiceProfiles` or `config\systemprofile`) are not listed.
- The `Packages` allowlist entries delete files only; their folders (app-created `INetCache` buckets)
  are never removed, even when empty.

## Constraints

- PowerShell 7, existing module structure, Pester 5.5+ tests; tests never touch real system folders
  (fake roots under `%LOCALAPPDATA%\Temp\wdc-tests-*`, mocks for registry and `cleanmgr`).
- No elevation, ownership or ACL changes.
- `SKILL.md`: no-impact rule, new items table, guarantees (allowlist, registry exception), help text.
- Version bump to 0.4.0.

## Left to the builder

- Data shape of pattern-restricted allowlist entries and where the check lives.
- The fixed `StateFlags` slot number (e.g. 0651).
- Test layout (extend existing files or add `tests\Windows.Tests.ps1`).
