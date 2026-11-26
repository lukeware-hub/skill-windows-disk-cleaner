#Requires -Version 5.1
<#
.SYNOPSIS
    Steps 5-6 (execution, validation) for a plan produced by Invoke-DiskAnalysis.ps1.

.DESCRIPTION
    Deletes ONLY the plan items whose Ids are passed in -Approve (or every Safe item
    with -ApproveAllSafe). Critical and ReportOnly items are always refused.

    Safety behaviour:
      * Re-validates every approved root (protection list + symlink/junction chain).
      * Re-scans files with the same filters; never trusts the stored plan blindly.
      * Checks each approved root once (protection lists, including any protected or personal
        folder inside it, plus the symlink/junction chain), then checks every entry before
        deleting it: still under the root, not a symlink/junction, not a reserved name.
      * Runs top-level folders of a file target in parallel (-ThrottleLimit, PowerShell 7+).
      * Files in use, read-only/system files and access-denied files are skipped,
        never forced (no attribute changes, no ownership changes, no process kills).
      * Aborts the whole run on unexpected behaviour (a path escaping its root, or
        more than -MaxUnexpectedErrors unknown errors).
      * Windows components only through native tools (Clear-RecycleBin,
        Delete-DeliveryOptimizationCache, DISM /StartComponentCleanup).

    Without -Confirmed (and without -DryRun) it only prints the pre-execution
    estimate (items + expected gain) and exits without changing anything.

.EXAMPLE
    & .\Invoke-DiskCleanup.ps1 -PlanPath <plan.json> -Approve 1,2,5              # estimate only
    & .\Invoke-DiskCleanup.ps1 -PlanPath <plan.json> -Approve 1,2,5 -Confirmed   # after user confirms
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$PlanPath,
    [int[]]$Approve = @(),
    [switch]$ApproveAllSafe,
    [switch]$DryRun,
    [switch]$Confirmed,   # required to delete; set only after the user confirmed the printed estimate
    [int]$MaxUnexpectedErrors = 20,
    [int]$ThrottleLimit = [Environment]::ProcessorCount   # parallel workers for file targets (PowerShell 7+)
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'DiskCleaner.Common.psm1') -Force
$script:UnsafeNamePattern = Get-UnsafeNamePattern

# Deletes one work unit (a top-level folder, the root's own files, or a single file) and returns
# counters plus its audit lines. Self-contained so it can run in a parallel runspace.
# Per-entry checks: stays under the approved root, no symlink/junction, no reserved name,
# old enough, not read-only/system; files in use or denied are skipped, never forced.
$script:UnitWork = {
    param($Unit, $Ctx)
    $res = [pscustomobject]@{ Deleted = 0; Freed = [int64]0; Skipped = 0; Errors = 0; Escaped = $null
                              Lines = [System.Text.StringBuilder]::new() }
    $ic = [StringComparison]::OrdinalIgnoreCase
    $log = {
        param($path, $size, $action, $result, $reason)
        $q = { param($s) '"' + ([string]$s).Replace('"', '""') + '"' }
        [void]$res.Lines.AppendLine((@((Get-Date).ToString('yyyy-MM-ddTHH:mm:ss.fffK'), $Ctx.Phase, $Ctx.Id,
            (& $q $path), $size, $Ctx.Risk, $action, $result, (& $q $reason)) -join ','))
    }
    $skip = { param($path, $size, $reason) $res.Skipped++; & $log $path $size 'None' 'Skipped' $reason }
    $file = {
        param([IO.FileInfo]$f)
        $match = $false
        foreach ($pat in $Ctx.Include) { if ($f.Name -like $pat) { $match = $true; break } }
        if (-not $match) { return }
        if ($f.LastWriteTime -gt $Ctx.Cutoff) { & $skip $f.FullName 0 "Newer than $($Ctx.MinAgeHours) h"; return }
        if ($f.Attributes -band ([IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::System)) {
            & $skip $f.FullName $f.Length 'Read-only/system attribute (not altered)'; return
        }
        $size = $f.Length
        if ($Ctx.DryRun) { $res.Deleted++; $res.Freed += $size; & $log $f.FullName $size 'Delete' 'WouldDelete' ''; return }
        try {
            $f.Delete()
            $res.Deleted++; $res.Freed += $size
            & $log $f.FullName $size 'Delete' 'Deleted' ''
        } catch [System.UnauthorizedAccessException] {
            $res.Skipped++; & $log $f.FullName $size 'Delete' 'Skipped' 'Access denied (permissions not bypassed)'
        } catch [System.IO.IOException] {
            $res.Skipped++; & $log $f.FullName $size 'Delete' 'Skipped' 'In use (not forced)'
        } catch {
            $res.Errors++; & $log $f.FullName $size 'Delete' 'Error' $_.Exception.Message
        }
    }

    if ($Unit.IsFile) { & $file ([IO.FileInfo]::new($Unit.Path)); return $res }

    $start = [IO.DirectoryInfo]::new($Unit.Path)
    if (-not $start.FullName.Equals($Ctx.RootPrefix.TrimEnd('\'), $ic) -and -not $start.FullName.StartsWith($Ctx.RootPrefix, $ic)) {
        $res.Escaped = $start.FullName; return $res
    }
    if ($start.Attributes -band [IO.FileAttributes]::ReparsePoint) { & $skip $start.FullName 0 'Symlink/junction not followed'; return $res }
    if ($start.Name -match $Ctx.UnsafeName) { & $skip $start.FullName 0 'Reserved device name or trailing dot/space (not handled)'; return $res }

    $dirs = [System.Collections.Generic.List[IO.DirectoryInfo]]::new()
    if (-not $Unit.IsRoot) { $dirs.Add($start) }
    $stack = [System.Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $stack.Push($start)
    while ($stack.Count) {
        $d = $stack.Pop()
        try {
            foreach ($e in $d.EnumerateFileSystemInfos()) {
                if (-not $e.FullName.StartsWith($Ctx.RootPrefix, $ic)) { $res.Escaped = $e.FullName; return $res }
                if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) { & $skip $e.FullName 0 'Symlink/junction not followed'; continue }
                if ($e.Name -match $Ctx.UnsafeName) { & $skip $e.FullName 0 'Reserved device name or trailing dot/space (not handled)'; continue }
                if ($e -is [IO.DirectoryInfo]) {
                    if (-not $Unit.IsRoot) { $dirs.Add($e); $stack.Push($e) }
                    continue
                }
                & $file $e
            }
        } catch {
            & $skip $d.FullName 0 "Not readable: $($_.Exception.GetType().Name)"
        }
    }
    # Deepest folders first; only folders that ended up empty are removed, never the approved root.
    if ($Ctx.RemoveEmpty) {
        for ($i = $dirs.Count - 1; $i -ge 0; $i--) {
            try {
                if (-not $dirs[$i].EnumerateFileSystemInfos().GetEnumerator().MoveNext()) {
                    $dirs[$i].Delete()
                    & $log $dirs[$i].FullName 0 'RemoveEmptyDir' 'Deleted' ''
                }
            } catch { }
        }
    }
    return $res
}

$plan = Get-Content -LiteralPath $PlanPath -Raw | ConvertFrom-Json
$runDir = Split-Path -Parent (Resolve-Path -LiteralPath $PlanPath).ProviderPath
$audit = New-AuditLog -Path (Join-Path $runDir 'audit.csv')
$mode = if ($DryRun) { 'DryRun' } else { 'Execute' }
$isAdmin = Test-IsAdmin

$selected = @($plan.Items | Where-Object { $_.Id -in $Approve -or ($ApproveAllSafe -and $_.Risk -eq 'Safe') })
if (-not $selected) { throw 'Nothing approved. Pass -Approve <ids> or -ApproveAllSafe.' }

# ------------------------------------------------ pre-execution estimate (always)
# Without -Confirmed nothing runs: the script only prints what would be done and the
# expected gain, so the user can confirm before any change.
$runnable = @($selected | Where-Object { $_.Risk -ne 'Critical' -and $_.Method -ne 'ReportOnly' })
$refused = @($selected | Where-Object { $_.Risk -eq 'Critical' -or $_.Method -eq 'ReportOnly' })
$expected = ($runnable | Measure-Object SizeBytes -Sum).Sum
Write-Host '=== Pre-execution estimate ===' -ForegroundColor Yellow
foreach ($i in $runnable) {
    $size = if ($i.Method -eq 'ComponentStore') { 'unknown (DISM)' } else { Format-Bytes $i.SizeBytes }
    Write-Host ("  [{0}] {1,-9} {2,14}  {3} - {4}" -f $i.Id, $i.Risk, $size, $i.Category, $i.Path)
}
foreach ($i in $refused) { Write-Host ("  [{0}] REFUSED ({1}/{2}) {3}" -f $i.Id, $i.Risk, $i.Method, $i.Path) -ForegroundColor Red }
Write-Host ("  Expected gain: up to {0} (files in use / newer files are skipped, real gain may be lower)" -f (Format-Bytes $expected)) -ForegroundColor Yellow
Write-Host "ESTIMATE_BYTES=$expected"
if (-not $Confirmed -and -not $DryRun) {
    Write-Host 'Not executed: re-run with -Confirmed after the user confirms this estimate.' -ForegroundColor Yellow
    $audit.Dispose()
    return
}

$diskBefore = @{}; Get-FixedDisks | ForEach-Object { $diskBefore[$_.Drive] = $_.FreeBytes }
$script:unexpected = 0
$results = [System.Collections.Generic.List[object]]::new()

function Stop-Run([string]$why) {
    Write-AuditLog -Writer $audit -Phase $mode -TargetId '-' -Path '-' -SizeBytes 0 -Risk '-' -Action 'Abort' -Result 'Aborted' -Reason $why
    $audit.Dispose()
    throw "ABORTED: $why"
}

function Register-Unexpected($item, $path, $err) {
    $script:unexpected++
    Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $path -SizeBytes 0 -Risk $item.Risk `
        -Action 'Delete' -Result 'Error' -Reason $err
    if ($script:unexpected -gt $MaxUnexpectedErrors) { Stop-Run "More than $MaxUnexpectedErrors unexpected errors" }
}

foreach ($item in $selected) {
    $r = [pscustomobject]@{ Id = $item.Id; Category = $item.Category; Path = $item.Path; Risk = $item.Risk
                            Method = $item.Method; Deleted = 0; FreedBytes = [int64]0; Skipped = 0; Status = '' ; Detail = '' }
    $results.Add($r)

    if ($item.Risk -eq 'Critical' -or $item.Method -eq 'ReportOnly') {
        $r.Status = 'Refused'; $r.Detail = 'Critical/report-only items are never executed'
        Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $item.Path -SizeBytes 0 -Risk $item.Risk -Action 'None' -Result 'Refused' -Reason $r.Detail
        continue
    }
    if (-not $isAdmin -and ($item.Method -ne 'Files' -or -not (Test-PathUnder $item.Path $env:USERPROFILE))) {
        $r.Status = 'Skipped'; $r.Detail = 'Requires elevation'
        Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $item.Path -SizeBytes 0 -Risk $item.Risk -Action 'None' -Result 'Skipped' -Reason $r.Detail
        continue
    }
    Write-Host "[$($item.Id)] $($item.Category) - $($item.Path)" -ForegroundColor Cyan

    switch ($item.Method) {
        'Files' {
            $root = ConvertTo-NormalPath $item.Path
            $prot = Get-PathProtection $root
            if ($prot.Level -eq 'Critical' -or ($prot.Level -eq 'Personal' -and -not $item.AllowPersonal)) {
                Stop-Run "Approved root failed protection re-check: $root ($($prot.Reason))"
            }
            if (Test-ReparseInChain $root) { Stop-Run "Approved root is or goes through a symlink/junction: $root" }
            if (-not (Test-Path -LiteralPath $root)) { $r.Status = 'Skipped'; $r.Detail = 'Path no longer exists'; break }

            # The root passed the protection check above, which also refuses any root that contains a
            # protected or personal folder, so everything below it shares that verdict. Each top-level
            # entry becomes one work unit and units run in parallel.
            $isLeaf = Test-Path -LiteralPath $root -PathType Leaf
            $recurse = -not $item.NoRecurse
            $ctx = @{
                RootPrefix  = if ($isLeaf) { (Split-Path -Parent $root) + '\' } else { "$root\" }
                Cutoff      = (Get-Date).AddHours(-[double]$item.MinAgeHours)
                MinAgeHours = [double]$item.MinAgeHours
                Include     = [string[]]$item.Include
                DryRun      = [bool]$DryRun
                RemoveEmpty = -not $DryRun -and -not $isLeaf -and $recurse -and (@($item.Include) -join '') -eq '*'
                Phase       = $mode; Id = [string]$item.Id; Risk = $item.Risk
                UnsafeName  = $script:UnsafeNamePattern
            }
            $units = [System.Collections.Generic.List[object]]::new()
            if ($isLeaf) {
                $units.Add(@{ Path = $root; IsFile = $true })
            } else {
                $units.Add(@{ Path = $root; IsRoot = $true })   # files directly in the root
                if ($recurse) {
                    foreach ($d in [IO.DirectoryInfo]::new($root).EnumerateDirectories()) { $units.Add(@{ Path = $d.FullName }) }
                }
            }
            Write-Host ("  {0} work units, {1} parallel workers" -f $units.Count, $ThrottleLimit)

            $handle = {
                param($u)
                if ($u.Escaped) { Stop-Run "File escaped approved root: $($u.Escaped)" }
                if ($u.Lines.Length) { $audit.Write($u.Lines.ToString()) }
                $r.Deleted += $u.Deleted; $r.FreedBytes += $u.Freed; $r.Skipped += $u.Skipped
                $script:unexpected += $u.Errors
                if ($script:unexpected -gt $MaxUnexpectedErrors) { Stop-Run "More than $MaxUnexpectedErrors unexpected errors" }
                $script:done++
                if ($script:done % 5000 -eq 0) {
                    Write-Host ("  progress: {0}/{1} units, {2} files, {3}" -f $script:done, $units.Count, $r.Deleted, (Format-Bytes $r.FreedBytes))
                }
            }
            $script:done = 0
            if ($PSVersionTable.PSVersion.Major -ge 7) {
                $workText = $script:UnitWork.ToString()
                $units | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                    & ([scriptblock]::Create($using:workText)) $_ $using:ctx
                } | ForEach-Object { & $handle $_ }
            } else {
                foreach ($u in $units) { & $handle (& $script:UnitWork $u $ctx) }
            }
            $r.Status = 'Done'
        }
        'RecycleBin' {
            $letter = $item.Path.Substring(0, 1)
            if ($DryRun) { $r.Status = 'DryRun'; $r.FreedBytes = [int64]$item.SizeBytes; break }
            try {
                if (Get-Command Clear-RecycleBin -ErrorAction SilentlyContinue) {
                    Clear-RecycleBin -DriveLetter $letter -Force -ErrorAction Stop
                } else {
                    & powershell.exe -NoProfile -NonInteractive -Command "Clear-RecycleBin -DriveLetter $letter -Force -ErrorAction Stop"
                    if ($LASTEXITCODE) { throw "powershell.exe exit $LASTEXITCODE" }
                }
                $r.Status = 'Done'; $r.FreedBytes = [int64]$item.SizeBytes
            } catch { $r.Status = 'Error'; $r.Detail = $_.Exception.Message }
            Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $item.Path -SizeBytes $item.SizeBytes -Risk $item.Risk -Action 'Clear-RecycleBin' -Result $r.Status -Reason $r.Detail
        }
        'DeliveryOptimization' {
            if ($DryRun) { $r.Status = 'DryRun'; $r.FreedBytes = [int64]$item.SizeBytes; break }
            try { Delete-DeliveryOptimizationCache -Force -ErrorAction Stop; $r.Status = 'Done'; $r.FreedBytes = [int64]$item.SizeBytes }
            catch { $r.Status = 'Error'; $r.Detail = $_.Exception.Message }
            Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $item.Path -SizeBytes $item.SizeBytes -Risk $item.Risk -Action 'Delete-DeliveryOptimizationCache' -Result $r.Status -Reason $r.Detail
        }
        'ComponentStore' {
            if ($DryRun) { $r.Status = 'DryRun'; break }
            Write-Host '  DISM /StartComponentCleanup running (can take 10+ minutes)...'
            $out = & dism.exe /English /Online /Cleanup-Image /StartComponentCleanup 2>&1 | Out-String
            $r.Status = if ($LASTEXITCODE -eq 0) { 'Done' } else { 'Error' }
            $r.Detail = "DISM exit $LASTEXITCODE"
            Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $item.Path -SizeBytes 0 -Risk $item.Risk -Action 'DISM StartComponentCleanup' -Result $r.Status -Reason ($out.Trim() -split "`n" | Select-Object -Last 1)
        }
        default {
            $r.Status = 'Refused'; $r.Detail = "Unknown method $($item.Method)"
        }
    }
    Write-Host ("  {0}: {1} files, {2}, {3} skipped {4}" -f $r.Status, $r.Deleted, (Format-Bytes $r.FreedBytes), $r.Skipped, $r.Detail)
}

# ---------------------------------------------------------- step 6: validation
$diskAfter = @(Get-FixedDisks)
$diskRows = foreach ($d in $diskAfter) {
    $before = $diskBefore[$d.Drive]
    [pscustomobject]@{ Drive = $d.Drive; FreeBefore = $before; FreeAfter = $d.FreeBytes; Delta = $d.FreeBytes - $before }
}
$claimed = ($results | Measure-Object FreedBytes -Sum).Sum
$measured = ($diskRows | Measure-Object Delta -Sum).Sum
Write-AuditLog -Writer $audit -Phase $mode -TargetId '-' -Path '-' -SizeBytes $claimed -Risk '-' -Action 'Summary' -Result 'Done' `
    -Reason "Measured free-space delta $measured bytes; unexpected errors $script:unexpected"
$audit.Dispose()

$summary = [pscustomobject]@{
    FinishedAt = (Get-Date).ToString('o'); Mode = $mode; Items = $results; Disks = $diskRows
    FreedByFiles = $claimed; FreeSpaceDelta = $measured; UnexpectedErrors = $script:unexpected
}
$name = if ($DryRun) { 'dryrun' } else { 'result' }
$summary | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $runDir "$name.json") -Encoding UTF8

Write-Host ''
Write-Host "$mode finished. Freed (sum of deleted files): $(Format-Bytes $claimed)."
foreach ($d in $diskRows) { Write-Host ("  {0} free {1} -> {2} (delta {3})" -f $d.Drive, (Format-Bytes $d.FreeBefore), (Format-Bytes $d.FreeAfter), (Format-Bytes $d.Delta)) }
Write-Host "RESULT=$(Join-Path $runDir "$name.json")"
Write-Host "AUDIT=$(Join-Path $runDir 'audit.csv')"
