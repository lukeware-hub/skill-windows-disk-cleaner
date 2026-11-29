# Native Windows Disk Cleanup (cleanmgr.exe) support for the disk cleaner.
#
# Safety rules (enforced here, not only in SKILL.md):
#   * This module is the only place where the skill writes to the registry. It writes exactly one
#     value, StateFlags<slot> (DWORD 2), and only under the keys of the approved handlers below the
#     VolumeCaches key root. The slot is fixed and owned by the skill.
#   * A run is refused when any handler that was not approved already carries StateFlags<slot>, so
#     cleanmgr can never clean something the user did not approve.
#   * A run is also refused when that check cannot read every handler key (it fails closed).
#   * The previous value of each handler is recorded before the write and put back (or the value the
#     run created is removed) in a 'finally' block, also when cleanmgr fails or throws.
#   * The previous values are journaled (cleanmgr-stateflags-journal.json in the data root) before
#     any write, so a run killed before its 'finally' is restored by the next run; the journal is
#     removed once every value is back. A journal that cannot be written refuses the run. It is
#     written to <journal>.tmp and moved into place, so it is never half-written.
#   * Only one real run at a time: a named mutex (Global\WindowsDiskCleaner-CleanMgr) is taken
#     without waiting; a run that cannot take it is refused with nothing written.
#   * Start-CleanMgrProcess is the only place that starts cleanmgr.exe. It waits and never kills the
#     process: on timeout it reports and leaves it running.
#   * Handler names come from the catalog (DiskCleaner.Targets.ps1), never from plan.json; the caller
#     passes them in. Every registry write and restore goes to the audit log
#     (RegistrySet / RegistryRestore) through Write-AuditLog of DiskCleaner.Common.psm1.

Set-StrictMode -Version Latest

$script:CleanMgrSlot = '0651'
$script:CleanMgrKeyRoot = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'

function Get-CleanMgrSlot { return $script:CleanMgrSlot }

function Get-CleanMgrKeyRoot { return $script:CleanMgrKeyRoot }

function Get-CleanMgrValueName { return "StateFlags$($script:CleanMgrSlot)" }

function Test-CleanMgrHandlerName {
    # A handler is one plain key name: no path separators, wildcards or '..'.
    param([string]$Handler)
    return [bool]($Handler -and $Handler -match '^[A-Za-z0-9 ._()-]+$' -and $Handler -notmatch '\.\.' -and $Handler.Trim() -eq $Handler)
}

function Test-CleanMgrHandler {
    param([string]$Handler, [string]$KeyRoot = (Get-CleanMgrKeyRoot))
    if (-not (Test-CleanMgrHandlerName $Handler)) { return $false }
    return [bool](Test-Path -LiteralPath (Join-Path $KeyRoot $Handler) -PathType Container)
}

function Get-CleanMgrForeignFlags {
    # Handlers not in -Approved that already carry StateFlags<slot> (set by someone else).
    # Fails closed: throws when the key root, a sub-key or its value names cannot be read, or when
    # fewer sub-keys are read than the key root holds. The caller refuses the run on any throw.
    param([string[]]$Approved = @(), [string]$KeyRoot = (Get-CleanMgrKeyRoot))
    $name = Get-CleanMgrValueName
    $expected = [int](Get-Item -LiteralPath $KeyRoot -ErrorAction Stop).SubKeyCount
    $keys = @(Get-ChildItem -LiteralPath $KeyRoot -ErrorAction Stop)
    if ($keys.Count -ne $expected) {
        throw "read $($keys.Count) of $expected Disk Cleanup handler keys under $KeyRoot"
    }
    $found = [System.Collections.Generic.List[string]]::new()
    foreach ($k in $keys) {
        $names = @($k.GetValueNames())
        if ($k.PSChildName -notin $Approved -and $names -contains $name) { $found.Add([string]$k.PSChildName) }
    }
    return [string[]]@($found)
}

function Get-CleanMgrJournalPath {
    # Where the previous StateFlags values are kept while a run has them modified.
    return (Join-Path (Get-DataRoot) 'cleanmgr-stateflags-journal.json')
}

function Write-CleanMgrJournal {
    # Persists the previous state of every value about to be written. Throws on failure.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][object[]]$Previous)
    $entries = @(foreach ($p in $Previous) {
            [ordered]@{
                Handler = $p.Handler; Existed = [bool]$p.Exists
                Kind = if ($p.Exists) { [string]$p.Kind } else { $null }
                Data = if ($p.Exists) { $p.Value } else { $null }
            }
        })
    $json = [ordered]@{ Slot = (Get-CleanMgrSlot); Entries = $entries } | ConvertTo-Json -Depth 5
    # Written to <journal>.tmp, then moved over the journal, so a crash never leaves a half-written journal.
    $tmp = "$Path.tmp"
    try {
        [IO.File]::WriteAllText($tmp, $json, [Text.UTF8Encoding]::new($false))
        Move-CleanMgrJournalFile -Source $tmp -Destination $Path
    } catch {
        try { if (Test-Path -LiteralPath $tmp -PathType Leaf) { Remove-Item -LiteralPath $tmp -Force -ErrorAction Stop } } catch { }
        throw
    }
}

function Move-CleanMgrJournalFile {
    # Replaces the journal with the finished temp file in one step (private; mocked by tests).
    param([Parameter(Mandatory)][string]$Source, [Parameter(Mandatory)][string]$Destination)
    if (Test-CleanMgrMoveOverwrite) {
        [IO.File]::Move($Source, $Destination, $true)
    } elseif ([IO.File]::Exists($Destination)) {
        # Windows PowerShell 5.1 (.NET Framework) has no overwriting Move; Replace swaps in one step.
        # [NullString]::Value: a plain $null reaches .NET as '' and Replace rejects an empty backup path.
        [IO.File]::Replace($Source, $Destination, [NullString]::Value)
    } else {
        [IO.File]::Move($Source, $Destination)
    }
}

function Test-CleanMgrMoveOverwrite {
    # True when [IO.File]::Move has the (string, string, bool) overwrite overload (.NET Core 3.0+, i.e.
    # PowerShell 7). Private; mocked by tests to cover the Windows PowerShell 5.1 path.
    return [bool]([IO.File].GetMethod('Move', [type[]]@([string], [string], [bool])))
}

function Enter-CleanMgrLock {
    # Takes the named run lock without waiting. Returns the held Mutex, or $null when another run holds
    # it. A mutex abandoned by a run that died counts as taken. Throws when the mutex cannot be opened.
    param([Parameter(Mandatory)][string]$Name)
    $m = [System.Threading.Mutex]::new($false, $Name)
    try {
        $got = $m.WaitOne(0)
    } catch [System.Threading.AbandonedMutexException] {
        $got = $true
    } catch {
        $m.Dispose()
        throw
    }
    if (-not $got) { $m.Dispose(); return $null }
    return $m
}

function Exit-CleanMgrLock {
    # Releases and disposes the run lock. Never throws.
    param([System.Threading.Mutex]$Mutex)
    if ($null -eq $Mutex) { return }
    try { $Mutex.ReleaseMutex() } catch { }
    try { $Mutex.Dispose() } catch { }
}

function Read-CleanMgrJournal {
    # Returns the journal entries as Restore-CleanMgrValue 'Previous' objects. Throws when the journal
    # cannot be read or holds anything but valid handler names, so nothing is restored from it.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$KeyRoot)
    $j = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    if (-not $j -or -not $j.PSObject.Properties['Entries']) { throw 'journal has no Entries' }
    $jSlot = if ($j.PSObject.Properties['Slot']) { [string]$j.Slot } else { '' }
    if ($jSlot -ne (Get-CleanMgrSlot)) { throw "journal slot '$jSlot' is not $(Get-CleanMgrSlot)" }
    $out = foreach ($e in @($j.Entries)) {
        $h = [string]$e.Handler
        if (-not (Test-CleanMgrHandlerName $h)) { throw "journal names an invalid handler: '$h'" }
        $existed = [bool]$e.Existed
        $kind = $null; $value = $null
        if ($existed) {
            # Exact canonical names only (the writer emits these): no numbers, lists, None/Unknown or other
            # case. Plain cast, no Enum.TryParse overload that Windows PowerShell 5.1 lacks.
            if ([string]$e.Kind -cnotin @('String', 'ExpandString', 'Binary', 'DWord', 'MultiString', 'QWord')) {
                throw "journal holds an unknown value kind '$([string]$e.Kind)' for $h"
            }
            $kind = [Microsoft.Win32.RegistryValueKind]([string]$e.Kind)
            $value = switch ($kind) {
                'DWord' { [int]$e.Data }
                'QWord' { [int64]$e.Data }
                'Binary' { [byte[]]@($e.Data) }
                'MultiString' { [string[]]@($e.Data) }
                default { [string]$e.Data }
            }
        }
        [pscustomobject]@{ Handler = $h; Path = (Join-Path $KeyRoot $h); Exists = $existed; Value = $value; Kind = $kind }
    }
    return @($out)
}

function Get-SystemDriveFreeBytes {
    return [int64]([IO.DriveInfo]::new($env:SystemDrive).TotalFreeSpace)
}

function Start-CleanMgrProcess {
    # The only place that starts cleanmgr.exe. Returns its exit code, or -1 when it is still running
    # after -TimeoutSec. The process is never killed.
    param([Parameter(Mandatory)][string]$Slot, [int]$TimeoutSec = 7200)
    if ($Slot -notmatch '^\d{4}$') { throw "Invalid cleanmgr slot: $Slot" }
    $exe = Join-Path $env:SystemRoot 'System32\cleanmgr.exe'
    $p = Start-Process -FilePath $exe -ArgumentList "/sagerun:$Slot" -PassThru
    $null = $p.Handle   # keep the handle so ExitCode is readable after exit
    if (-not $p.WaitForExit([int]([math]::Min([int64]$TimeoutSec * 1000, [int]::MaxValue)))) { return -1 }
    return [int]$p.ExitCode
}

function Write-CleanMgrAudit {
    param($Audit, [string]$Phase, [string]$TargetId, [string]$Path, [string]$Action, [string]$Result, [string]$Reason)
    if (-not $Audit) { return }
    Write-AuditLog -Writer $Audit -Phase $Phase -TargetId $TargetId -Path $Path -SizeBytes 0 -Risk 'Safe' `
        -Action $Action -Result $Result -Reason $Reason
}

function Restore-CleanMgrValue {
    # Puts back the value recorded before the run (same data and kind), or removes the value the run
    # created. Returns a short description; throws on failure.
    param([Parameter(Mandatory)]$Previous, [Parameter(Mandatory)][string]$Name)
    if ($Previous.Exists) {
        New-ItemProperty -LiteralPath $Previous.Path -Name $Name -Value $Previous.Value -PropertyType $Previous.Kind -Force -ErrorAction Stop | Out-Null
        return "restored previous value $($Previous.Value) ($($Previous.Kind))"
    }
    $key = Get-Item -LiteralPath $Previous.Path -ErrorAction Stop
    if (@($key.GetValueNames()) -contains $Name) {
        Remove-ItemProperty -LiteralPath $Previous.Path -Name $Name -Force -ErrorAction Stop
    }
    return 'removed the value this run created'
}

function Invoke-CleanMgrRun {
    # Runs cleanmgr /sagerun:<slot> once for the given handlers:
    #   take the run lock -> restore an orphaned journal ->
    #   refuse (missing handler, foreign StateFlags, unreadable keys) ->
    #   record previous values -> read free space -> journal them -> set DWORD 2 ->
    #   Start-CleanMgrProcess -> finally: restore the previous value or remove the value.
    # Returns @{ Status = Done|Error|Refused|DryRun; Detail; FreedBytes } (FreedBytes = system drive
    # free-space delta, never negative).
    param(
        [string[]]$Handlers = @(),
        [string]$KeyRoot = (Get-CleanMgrKeyRoot),
        [int]$TimeoutSec = 7200,
        [switch]$DryRun,
        $Audit = $null,
        [string]$Phase = 'Execute',
        [string[]]$Ids = @(),
        # Journal of the previous values (tests pass a temp file); defaults to the skill data root.
        [string]$JournalPath = '',
        # Named mutex that keeps runs from overlapping (tests pass a unique Local\ name).
        [string]$LockName = 'Global\WindowsDiskCleaner-CleanMgr'
    )
    $slot = Get-CleanMgrSlot
    $name = Get-CleanMgrValueName
    $targetId = if ($Ids.Count) { $Ids -join '+' } else { '-' }
    $result = [pscustomobject]@{ Status = ''; Detail = ''; FreedBytes = [int64]0 }
    $Handlers = @($Handlers | Where-Object { $_ } | Select-Object -Unique)
    $list = $Handlers -join ', '
    if (-not $JournalPath) { $JournalPath = Get-CleanMgrJournalPath }
    $recoverHint = 'To recover: run Invoke-DiskCleanup.ps1 -RecoverCleanMgr to see the plan, then again with -Confirmed.'

    # One run at a time: a second run would treat the first run's live journal as orphaned and journal
    # its DWORD 2 values as "previous". -DryRun writes nothing and does not take the lock.
    $lock = $null
    if (-not $DryRun) {
        try {
            $lock = Enter-CleanMgrLock -Name $LockName
        } catch {
            $result.Status = 'Refused'
            $result.Detail = "Could not open the run lock $LockName ($($_.Exception.Message)); nothing was written."
            return $result
        }
        if ($null -eq $lock) {
            $result.Status = 'Refused'
            $result.Detail = "Another disk cleaner run is using Disk Cleanup (lock $LockName); nothing was written. Try again when it ends."
            return $result
        }
    }
    try {
        # A temp journal left by a run that died while writing it is never a usable journal.
        if (-not $DryRun) {
            try { if (Test-Path -LiteralPath "$JournalPath.tmp" -PathType Leaf) { Remove-Item -LiteralPath "$JournalPath.tmp" -Force -ErrorAction Stop } } catch { }
        }

        # A journal left behind means an earlier run died with its values still written: put them back
        # first. -DryRun only reports it. Nothing else is written while a journal cannot be restored.
        $orphanNote = ''
        if (Test-Path -LiteralPath $JournalPath) {
            if ($DryRun) {
                $orphanNote = "orphaned journal $JournalPath found; a real run restores its $name values first. "
            } else {
                try {
                    $orphans = @(Read-CleanMgrJournal -Path $JournalPath -KeyRoot $KeyRoot)
                } catch {
                    $result.Status = 'Refused'
                    $result.Detail = "Orphaned journal $JournalPath cannot be used ($(([string]$_.Exception.Message).TrimEnd('.', ' '))); it was kept and nothing was written. $recoverHint"
                    return $result
                }
                $failed = @()
                $outcomes = foreach ($p in $orphans) {
                    try {
                        $what = Restore-CleanMgrValue -Previous $p -Name $name
                        [pscustomobject]@{ Handler = $p.Handler; Expected = ''; Error = ''; Path = "$($p.Path)\$name"; Result = 'Done'; Reason = "orphaned journal: $what" }
                    } catch {
                        $exp = if ($p.Exists) { "$($p.Value) ($($p.Kind)) or absent" } else { 'absent' }
                        [pscustomobject]@{ Handler = $p.Handler; Expected = $exp; Error = ([string]$_.Exception.Message).TrimEnd('.', ' '); Path = "$($p.Path)\$name"; Result = 'Error'; Reason = "orphaned journal: $([string]$_.Exception.Message)" }
                    }
                }
                foreach ($o in @($outcomes)) {
                    if ($o.Result -eq 'Error') { $failed += "$($o.Handler): expected $($o.Expected) $([char]0x2014) $($o.Error)" }
                    try { Write-CleanMgrAudit $Audit $Phase $targetId $o.Path 'RegistryRestore' $o.Result $o.Reason } catch { }
                }
                if ($failed) {
                    $result.Status = 'Refused'
                    $result.Detail = "Orphaned journal $JournalPath could not be fully restored; it was kept and nothing was written. $($failed -join '; '). $recoverHint"
                    return $result
                }
                try { Remove-Item -LiteralPath $JournalPath -Force -ErrorAction Stop } catch {
                    $result.Status = 'Refused'
                    $result.Detail = "Orphaned journal restored but could not be removed ($(([string]$_.Exception.Message).TrimEnd('.', ' '))); nothing else was written. $recoverHint"
                    return $result
                }
            }
        }

        if (-not $Handlers.Count) { $result.Status = 'Refused'; $result.Detail = "$($orphanNote)No Disk Cleanup handler approved"; return $result }
        $missing = @($Handlers | Where-Object { -not (Test-CleanMgrHandler -Handler $_ -KeyRoot $KeyRoot) })
        if ($missing) {
            $result.Status = 'Refused'; $result.Detail = "$($orphanNote)Disk Cleanup handler not found: $($missing -join ', ')"
            return $result
        }
        try {
            $foreign = @(Get-CleanMgrForeignFlags -Approved $Handlers -KeyRoot $KeyRoot)
        } catch {
            $result.Status = 'Refused'
            $result.Detail = "$($orphanNote)Could not check $name on every Disk Cleanup handler ($($_.Exception.Message)); nothing was written."
            return $result
        }
        if ($foreign) {
            $result.Status = 'Refused'
            $result.Detail = "$($orphanNote)$name is already set on handler(s) not approved: $($foreign -join ', '). cleanmgr would clean them too; clear that value first."
            return $result
        }
        if ($DryRun) {
            $result.Status = 'DryRun'; $result.Detail = "$($orphanNote)would run: cleanmgr /sagerun:$slot (handlers: $list)"
            return $result
        }

        # Previous state of each value, read before any write, then journaled so a run killed before its
        # 'finally' is restored by the next run.
        try {
            $previous = @(foreach ($h in $Handlers) {
                    $key = Get-Item -LiteralPath (Join-Path $KeyRoot $h) -ErrorAction Stop
                    $exists = @($key.GetValueNames()) -contains $name
                    [pscustomobject]@{
                        Handler = $h; Path = Join-Path $KeyRoot $h; Exists = $exists
                        Value = if ($exists) { $key.GetValue($name, $null, 'DoNotExpandEnvironmentNames') } else { $null }
                        Kind = if ($exists) { $key.GetValueKind($name) } else { $null }
                    }
                })
        } catch {
            $result.Status = 'Refused'; $result.Detail = "Could not read the current $name values ($($_.Exception.Message)); nothing was written."
            return $result
        }
        # Read before the journal exists, so a failed read can never leave values written or a journal
        # behind; the run goes on without a FreedBytes figure.
        try { $before = Get-SystemDriveFreeBytes } catch { $before = $null }
        try {
            Write-CleanMgrJournal -Path $JournalPath -Previous $previous
        } catch {
            $result.Status = 'Refused'; $result.Detail = "Could not write the journal $JournalPath ($($_.Exception.Message)); nothing was written."
            try { if (Test-Path -LiteralPath $JournalPath -PathType Leaf) { Remove-Item -LiteralPath $JournalPath -Force } } catch { }
            return $result
        }
        $written = [System.Collections.Generic.List[object]]::new()
        $ran = $false
        try {
            foreach ($p in $previous) {
                $written.Add($p)   # added first: a failed write is restored as well
                New-ItemProperty -LiteralPath $p.Path -Name $name -Value 2 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
                $was = if ($p.Exists) { "previous value $($p.Value) ($($p.Kind))" } else { 'no previous value' }
                Write-CleanMgrAudit $Audit $Phase $targetId "$($p.Path)\$name" 'RegistrySet' 'Done' "DWORD 2; $was"
            }
            Write-Host "  Running: cleanmgr /sagerun:$slot (handlers: $list)"
            $code = Start-CleanMgrProcess -Slot $slot -TimeoutSec $TimeoutSec
            $ran = $true
            if ($code -eq 0) {
                $result.Status = 'Done'; $result.Detail = "cleanmgr /sagerun:$slot exit 0 (handlers: $list)"
            } elseif ($code -eq -1) {
                $result.Status = 'Error'
                $result.Detail = "cleanmgr /sagerun:$slot still running after $TimeoutSec s; left running, not killed (handlers: $list)"
            } else {
                $result.Status = 'Error'; $result.Detail = "cleanmgr /sagerun:$slot exit $code (handlers: $list)"
            }
        } catch {
            $result.Status = 'Error'; $result.Detail = "cleanmgr run failed: $($_.Exception.Message)"
        } finally {
            # Every value is restored first, with no audit call in this path, so nothing (a full disk, a
            # disposed audit writer) can stop the remaining restores. The audit lines are written afterwards.
            $outcomes = foreach ($p in $written) {
                try {
                    $what = Restore-CleanMgrValue -Previous $p -Name $name
                    [pscustomobject]@{ Path = "$($p.Path)\$name"; Result = 'Done'; Reason = $what }
                } catch {
                    [pscustomobject]@{ Path = "$($p.Path)\$name"; Result = 'Error'; Reason = [string]$_.Exception.Message }
                }
            }
            $restoreFailed = $false
            foreach ($o in @($outcomes)) {
                if ($o.Result -eq 'Error') {
                    $restoreFailed = $true
                    $result.Status = 'Error'
                    $result.Detail = "$($result.Detail) Restore of $($o.Path) failed: $($o.Reason)".Trim()
                }
                try { Write-CleanMgrAudit $Audit $Phase $targetId $o.Path 'RegistryRestore' $o.Result $o.Reason } catch { }
            }
            # The journal goes only when every value is back; otherwise the next run retries from it.
            if ($restoreFailed) {
                $result.Detail = "$($result.Detail) Journal kept at $JournalPath; the next run restores from it."
            } else {
                try { Remove-Item -LiteralPath $JournalPath -Force -ErrorAction Stop } catch {
                    $result.Detail = "$($result.Detail) Journal $JournalPath could not be removed: $($_.Exception.Message)".Trim()
                }
            }
        }
        if ($null -eq $before) {
            $result.Detail = "$($result.Detail) (free space could not be measured)".Trim()
        } elseif ($ran) {
            try { $result.FreedBytes = [math]::Max([int64]0, (Get-SystemDriveFreeBytes) - $before) } catch {
                $result.Detail = "$($result.Detail) (free space could not be measured)".Trim()
            }
        }
        return $result
    } finally {
        Exit-CleanMgrLock -Mutex $lock
    }
}

Export-ModuleMember -Function Get-CleanMgrSlot, Get-CleanMgrKeyRoot, Test-CleanMgrHandler, Get-CleanMgrForeignFlags,
    Get-CleanMgrJournalPath, Get-SystemDriveFreeBytes, Start-CleanMgrProcess, Invoke-CleanMgrRun
