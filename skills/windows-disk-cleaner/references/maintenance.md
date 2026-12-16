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
