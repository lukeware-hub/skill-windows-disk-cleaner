# Native Windows Disk Cleanup (cleanmgr.exe) support for the disk cleaner.
#
# Safety rules (enforced here, not only in SKILL.md):
#   * This module is the only place where the skill writes to the registry. It writes exactly one
#     value, StateFlags<slot> (DWORD 2), and only under the keys of the approved handlers below the
#     VolumeCaches key root. The slot is fixed and owned by the skill.
#   * A run is refused when any handler that was not approved already carries StateFlags<slot>, so
#     cleanmgr can never clean something the user did not approve.
#   * The previous value of each handler is recorded before the write and put back (or the value the
#     run created is removed) in a 'finally' block, also when cleanmgr fails or throws.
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
    param([string[]]$Approved = @(), [string]$KeyRoot = (Get-CleanMgrKeyRoot))
    $name = Get-CleanMgrValueName
    $found = @(Get-ChildItem -LiteralPath $KeyRoot -ErrorAction SilentlyContinue | Where-Object {
            $_.PSChildName -notin $Approved -and @($_.GetValueNames()) -contains $name
        } | ForEach-Object PSChildName)
    return [string[]]$found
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
    #   refuse (missing handler, foreign StateFlags) -> record previous values -> set DWORD 2 ->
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
        [string[]]$Ids = @()
    )
    $slot = Get-CleanMgrSlot
    $name = Get-CleanMgrValueName
    $targetId = if ($Ids.Count) { $Ids -join '+' } else { '-' }
    $result = [pscustomobject]@{ Status = ''; Detail = ''; FreedBytes = [int64]0 }
    $Handlers = @($Handlers | Where-Object { $_ } | Select-Object -Unique)
    $list = $Handlers -join ', '

    if (-not $Handlers.Count) { $result.Status = 'Refused'; $result.Detail = 'No Disk Cleanup handler approved'; return $result }
    $missing = @($Handlers | Where-Object { -not (Test-CleanMgrHandler -Handler $_ -KeyRoot $KeyRoot) })
    if ($missing) {
        $result.Status = 'Refused'; $result.Detail = "Disk Cleanup handler not found: $($missing -join ', ')"
        return $result
    }
    $foreign = @(Get-CleanMgrForeignFlags -Approved $Handlers -KeyRoot $KeyRoot)
    if ($foreign) {
        $result.Status = 'Refused'
        $result.Detail = "$name is already set on handler(s) not approved: $($foreign -join ', '). cleanmgr would clean them too; clear that value first."
        return $result
    }
    if ($DryRun) {
        $result.Status = 'DryRun'; $result.Detail = "would run: cleanmgr /sagerun:$slot (handlers: $list)"
        return $result
    }

    # Previous state of each value, read before any write.
    $previous = foreach ($h in $Handlers) {
        $key = Get-Item -LiteralPath (Join-Path $KeyRoot $h)
        $exists = @($key.GetValueNames()) -contains $name
        [pscustomobject]@{
            Handler = $h; Path = Join-Path $KeyRoot $h; Exists = $exists
            Value = if ($exists) { $key.GetValue($name, $null, 'DoNotExpandEnvironmentNames') } else { $null }
            Kind = if ($exists) { $key.GetValueKind($name) } else { $null }
        }
    }
    $written = [System.Collections.Generic.List[object]]::new()
    $before = Get-SystemDriveFreeBytes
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
        foreach ($o in @($outcomes)) {
            if ($o.Result -eq 'Error') {
                $result.Status = 'Error'
                $result.Detail = "$($result.Detail) Restore of $($o.Path) failed: $($o.Reason)".Trim()
            }
            try { Write-CleanMgrAudit $Audit $Phase $targetId $o.Path 'RegistryRestore' $o.Result $o.Reason } catch { }
        }
    }
    if ($ran) {
        try { $result.FreedBytes = [math]::Max([int64]0, (Get-SystemDriveFreeBytes) - $before) } catch { }
    }
    return $result
}

Export-ModuleMember -Function Get-CleanMgrSlot, Get-CleanMgrKeyRoot, Test-CleanMgrHandler, Get-CleanMgrForeignFlags,
    Get-SystemDriveFreeBytes, Start-CleanMgrProcess, Invoke-CleanMgrRun
