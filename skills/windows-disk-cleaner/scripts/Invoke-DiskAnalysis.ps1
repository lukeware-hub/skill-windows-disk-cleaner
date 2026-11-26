#Requires -Version 5.1
<#
.SYNOPSIS
    Steps 1-3 (diagnosis, analysis, report). READ-ONLY: never deletes anything.

.DESCRIPTION
    Builds a cleanup plan from the built-in catalog (system + every user profile)
    plus optional custom paths, classifies each item Safe / Attention / Critical,
    measures reclaimable space and writes:
        <OutDir>\plan.json    machine-readable plan consumed by Invoke-DiskCleanup.ps1
        <OutDir>\report.md    human-readable report
        <OutDir>\audit.csv    audit log (Phase=Analyze)

.PARAMETER CustomPath
    Extra files/folders the user wants analyzed. Never classified Safe unless they
    contain only disposable file types and nothing references them.

.PARAMETER SkipBuiltIn
    Analyze only -CustomPath.

.PARAMETER AnalyzeComponentStore
    Also run "DISM /AnalyzeComponentStore" (slow, 1-5 min).

.EXAMPLE
    pwsh -File Invoke-DiskAnalysis.ps1
    pwsh -File Invoke-DiskAnalysis.ps1 -CustomPath 'D:\old-builds','C:\Users\me\Downloads\iso'
#>
[CmdletBinding()]
param(
    [string[]]$CustomPath = @(),
    [switch]$SkipBuiltIn,
    [switch]$AnalyzeComponentStore,
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'DiskCleaner.Common.psm1') -Force
. (Join-Path $PSScriptRoot 'DiskCleaner.Targets.ps1')

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
if (-not $OutDir) { $OutDir = Join-Path (Get-DataRoot) "runs\$stamp" }
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$audit = New-AuditLog -Path (Join-Path $OutDir 'audit.csv')

$isAdmin = Test-IsAdmin
$items = [System.Collections.Generic.List[object]]::new()
$nextId = 1

function Add-PlanItem {
    param([hashtable]$Data)
    $Data.Id = $script:nextId
    $script:nextId++
    $obj = [pscustomobject]$Data
    $script:items.Add($obj)
    Write-AuditLog -Writer $audit -Phase 'Analyze' -TargetId $obj.Id -Path $obj.Path -SizeBytes $obj.SizeBytes `
        -Risk $obj.Risk -Action 'Classify' -Result $obj.Method -Reason $obj.Note
}

function Measure-Target {
    param([string]$Path, [string[]]$Include, [double]$MinAgeHours, [bool]$NoRecurse)
    $skipped = [System.Collections.Generic.List[object]]::new()
    $bytes = [int64]0; $count = 0
    foreach ($f in Get-TargetFiles -Path $Path -Include $Include -MinAgeHours $MinAgeHours -NoRecurse:$NoRecurse -Skipped $skipped) {
        $bytes += $f.Size; $count++
    }
    $reasons = $skipped | Group-Object Reason | ForEach-Object { "$($_.Count)x $($_.Name)" }
    return [pscustomobject]@{ Bytes = $bytes; Files = $count; Skipped = $skipped.Count; SkipSummary = ($reasons -join '; ') }
}

# ------------------------------------------------------------ step 1: diagnosis
Write-Host "[1/3] Diagnosis" -ForegroundColor Cyan
$disks = @(Get-FixedDisks)
foreach ($d in $disks) {
    Write-Host ("  {0} {1,10} free of {2,10} ({3}%)" -f $d.Drive, (Format-Bytes $d.FreeBytes), (Format-Bytes $d.SizeBytes), $d.FreePct)
}
if (-not $isAdmin) { Write-Warning 'Not elevated: other users and system folders may be unreadable and will be skipped.' }

# ------------------------------------------------------------- step 2: analysis
Write-Host "[2/3] Analysis" -ForegroundColor Cyan
$profiles = @(Get-UserProfiles)

if (-not $SkipBuiltIn) {
    foreach ($t in $DiskCleanerTargets) {
        $method = if ($t.ContainsKey('Method')) { $t.Method } else { 'Files' }
        $include = if ($t.ContainsKey('Include')) { [string[]]$t.Include } else { @('*') }
        $minAge = if ($t.ContainsKey('MinAgeHours')) { [double]$t.MinAgeHours } else { 0 }
        $noRec = $t.ContainsKey('NoRecurse') -and $t.NoRecurse

        # Expand per user and per '*' profile segment.
        $paths = @()
        if ($t.Scope -eq 'User') {
            foreach ($p in $profiles) {
                $raw = $t.Path.Replace('{U}', $p.FullName)
                if ($raw.Contains('*')) {
                    $paths += @(Resolve-Path -Path $raw -ErrorAction SilentlyContinue | ForEach-Object ProviderPath)
                } elseif (Test-Path -LiteralPath $raw) { $paths += $raw }
            }
        } elseif ($method -eq 'DeliveryOptimization') {
            $paths += 'DeliveryOptimization'
        } elseif ($method -eq 'RecycleBin') {
            foreach ($d in $disks) {
                $rb = "$($d.Drive)\`$Recycle.Bin"
                if (Test-Path -LiteralPath $rb) { $paths += $rb }
            }
        } elseif (Test-Path -LiteralPath $t.Path) {
            $paths += $t.Path
        }

        foreach ($path in $paths) {
            $base = @{
                Key = $t.Key; Category = $t.Category; Path = $path; Include = $include
                MinAgeHours = $minAge; NoRecurse = $noRec; Risk = $t.Risk; Method = $method
                Note = $t.Note; AllowPersonal = $false; SizeBytes = [int64]0; Files = 0; Skipped = 0; SkipSummary = ''
                Source = 'BuiltIn'
            }
            $skipItem = $false   # 'continue' inside switch would not skip the foreach item
            switch ($method) {
                'Files' {
                    # Catalog entries must still pass the protection gate (defence in depth).
                    $prot = Get-PathProtection $path
                    if ($prot.Level -ne 'None' -or (Test-ReparseInChain $path)) {
                        $base.Risk = 'Critical'; $base.Method = 'ReportOnly'
                        $base.Note = "Blocked by protection rules: $($prot.Reason)"
                    } else {
                        $m = Measure-Target -Path $path -Include $include -MinAgeHours $minAge -NoRecurse $noRec
                        $base.SizeBytes = $m.Bytes; $base.Files = $m.Files; $base.Skipped = $m.Skipped; $base.SkipSummary = $m.SkipSummary
                        if ($m.Files -eq 0) { $skipItem = $true; break }
                    }
                }
                'DeliveryOptimization' {
                    if (-not (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue)) { $skipItem = $true; break }
                    $sum = [int64]0
                    foreach ($c in @("$env:SystemRoot\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache",
                                     "$env:ProgramData\Microsoft\Windows\DeliveryOptimization\Cache")) {
                        if (Test-Path -LiteralPath $c) { $sum += (Measure-Tree $c).Bytes }
                    }
                    if ($sum -eq 0) { $skipItem = $true; break }
                    $base.SizeBytes = $sum
                }
                'RecycleBin' {
                    $m = Measure-Tree $path
                    if ($m.Bytes -eq 0) { $skipItem = $true; break }
                    $base.SizeBytes = $m.Bytes; $base.Files = $m.Files
                    $base.Note = "$($t.Note) Drive $($path.Substring(0,2))."
                }
                'ComponentStore' {
                    $base.SizeBytes = 0
                    if ($AnalyzeComponentStore -and $isAdmin) {
                        Write-Host '  Running DISM /AnalyzeComponentStore (can take minutes)...'
                        $out = & dism.exe /English /Online /Cleanup-Image /AnalyzeComponentStore 2>&1 | Out-String
                        $rec = if ($out -match 'Component Store Cleanup Recommended\s*:\s*(\w+)') { $Matches[1] } else { '?' }
                        $rp = if ($out -match 'Number of Reclaimable Packages\s*:\s*(\d+)') { $Matches[1] } else { '?' }
                        $actual = if ($out -match 'Actual Size of Component Store\s*:\s*([\d\.,]+\s*\w+)') { $Matches[1] } else { '?' }
                        $base.Note = "$($t.Note) DISM: actual size $actual, reclaimable packages $rp, cleanup recommended: $rec."
                        if ($rec -eq 'No') { $base.Method = 'ReportOnly' }
                    } else {
                        $base.Note = "$($t.Note) Size not measured (run with -AnalyzeComponentStore)."
                    }
                }
                'ReportOnly' {
                    if (Test-Path -LiteralPath $path -PathType Leaf) {
                        try { $base.SizeBytes = (Get-Item -LiteralPath $path -Force).Length } catch { }
                    } else {
                        $base.SizeBytes = (Measure-Tree $path).Bytes
                    }
                }
            }
            if ($skipItem) { continue }
            Add-PlanItem $base
        }
    }
}

# Custom paths ----------------------------------------------------------------
$disposableExt = @('.tmp', '.temp', '.log', '.dmp', '.etl', '.old', '.bak', '.chk', '.gid', '.~tmp')
$codeExt = @('.exe', '.dll', '.sys', '.drv', '.ocx', '.msi', '.msp', '.ps1', '.bat', '.cmd', '.vbs', '.com', '.scr', '.efi')
$dataExt = @('.db', '.sqlite', '.sqlite3', '.mdf', '.ldf', '.pst', '.ost', '.kdbx', '.ini', '.config', '.json', '.xml',
             '.yaml', '.yml', '.reg', '.pfx', '.pem', '.key', '.cer', '.vhd', '.vhdx', '.docx', '.xlsx', '.pptx', '.pdf')

if ($CustomPath.Count) {
    $procs = @(Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.Path } |
        Select-Object Name, Id, Path)
    $svcs = @(Get-CimInstance Win32_Service -ErrorAction SilentlyContinue | Where-Object PathName |
        Select-Object Name, State, PathName)
}

foreach ($raw in $CustomPath) {
    $base = @{
        Key = 'CUSTOM'; Category = 'Custom path'; Path = $raw; Include = @('*'); MinAgeHours = 0; NoRecurse = $false
        Risk = 'Attention'; Method = 'Files'; Note = ''; AllowPersonal = $false
        SizeBytes = [int64]0; Files = 0; Skipped = 0; SkipSummary = ''; Source = 'Custom'
    }
    try { $full = ConvertTo-NormalPath $raw } catch { $full = $null }
    if (-not $full -or -not (Test-Path -LiteralPath $full)) {
        $base.Risk = 'Critical'; $base.Method = 'ReportOnly'; $base.Note = 'Path does not exist or is invalid.'
        Add-PlanItem $base; continue
    }
    $base.Path = $full
    $notes = [System.Collections.Generic.List[string]]::new()

    $prot = Get-PathProtection $full
    if ($prot.Level -eq 'Critical') {
        # Not measured: protected trees can be the whole disk and will never be deleted anyway.
        $base.Risk = 'Critical'; $base.Method = 'ReportOnly'; $base.Note = "Protected: $($prot.Reason)"
        Add-PlanItem $base; continue
    }
    if (Test-ReparseInChain $full) {
        $base.Risk = 'Critical'; $base.Method = 'ReportOnly'; $base.Note = 'Path is or goes through a symlink/junction; not followed.'
        Add-PlanItem $base; continue
    }

    $m = Measure-Target -Path $full -Include @('*') -MinAgeHours 0 -NoRecurse $false
    $base.SizeBytes = $m.Bytes; $base.Files = $m.Files; $base.Skipped = $m.Skipped; $base.SkipSummary = $m.SkipSummary

    $files = @(Get-TargetFiles -Path $full)
    $byExt = $files | Group-Object { [IO.Path]::GetExtension($_.Path).ToLowerInvariant() } |
        Sort-Object { ($_.Group | Measure-Object Size -Sum).Sum } -Descending
    $top = $byExt | Select-Object -First 6 | ForEach-Object {
        $n = if ($_.Name) { $_.Name } else { '(none)' }
        "$n $(Format-Bytes (($_.Group | Measure-Object Size -Sum).Sum))"
    }
    if ($top) { $notes.Add("Types: $($top -join ', ')") }

    $exts = @($byExt | ForEach-Object Name)
    $hasCode = @($exts | Where-Object { $_ -in $codeExt })
    $hasData = @($exts | Where-Object { $_ -in $dataExt })
    if ($hasCode) { $notes.Add("Contains executables/libraries ($($hasCode -join ' ')) - may belong to an installed app.") }
    if ($hasData) { $notes.Add("Contains config/data/documents ($($hasData -join ' ')).") }

    $running = @($procs | Where-Object { Test-PathUnder $_.Path $full })
    if ($running) { $notes.Add("In use by running process(es): $(($running | ForEach-Object { "$($_.Name)#$($_.Id)" }) -join ', ').") }
    $svcHits = @($svcs | Where-Object { $_.PathName -like "*$full*" })
    if ($svcHits) { $notes.Add("Referenced by Windows service(s): $(($svcHits | ForEach-Object Name) -join ', ').") }

    if ($prot.Level -eq 'Personal') {
        $base.AllowPersonal = $true
        $notes.Add("User data location ($($prot.Reason)). Will only be deleted if explicitly approved.")
    }

    $onlyDisposable = $exts.Count -gt 0 -and @($exts | Where-Object { $_ -notin $disposableExt }).Count -eq 0
    if ($svcHits -or ($running -and $hasCode)) {
        $base.Risk = 'Critical'; $base.Method = 'ReportOnly'
        $notes.Add('Blocked: active program or service depends on this path. Uninstall the app instead.')
    } elseif ($onlyDisposable -and -not $running -and $prot.Level -eq 'None') {
        $base.Risk = 'Safe'
    } else {
        $base.Risk = 'Attention'
    }
    $base.Note = $notes -join ' '
    Add-PlanItem $base
}

# --------------------------------------------------------------- step 3: report
Write-Host "[3/3] Report" -ForegroundColor Cyan
$plan = [pscustomobject]@{
    CreatedAt   = (Get-Date).ToString('o')
    Computer    = $env:COMPUTERNAME
    User        = "$env:USERDOMAIN\$env:USERNAME"
    Elevated    = $isAdmin
    Disks       = $disks
    Items       = $items
}
$plan | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $OutDir 'plan.json') -Encoding UTF8

$sb = [System.Text.StringBuilder]::new()
[void]$sb.AppendLine("# Disk cleanup report - $env:COMPUTERNAME - $(Get-Date -Format 'yyyy-MM-dd HH:mm')")
[void]$sb.AppendLine()
[void]$sb.AppendLine("Elevated: $isAdmin")
[void]$sb.AppendLine()
[void]$sb.AppendLine('## Disks')
[void]$sb.AppendLine('| Drive | Size | Free | Free % |')
[void]$sb.AppendLine('|---|---|---|---|')
foreach ($d in $disks) { [void]$sb.AppendLine("| $($d.Drive) | $(Format-Bytes $d.SizeBytes) | $(Format-Bytes $d.FreeBytes) | $($d.FreePct) |") }

foreach ($risk in 'Safe', 'Attention', 'Critical') {
    $group = @($items | Where-Object Risk -eq $risk | Sort-Object SizeBytes -Descending)
    if (-not $group) { continue }
    $total = ($group | Where-Object Method -ne 'ReportOnly' | Measure-Object SizeBytes -Sum).Sum
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("## $risk - $(Format-Bytes $total) actionable")
    [void]$sb.AppendLine('| Id | Category | Path | Size | Files | Method | Note |')
    [void]$sb.AppendLine('|---|---|---|---|---|---|---|')
    foreach ($i in $group) {
        $note = ($i.Note + $(if ($i.Skipped) { " Skipped during scan: $($i.SkipSummary)." } else { '' })).Replace('|', '/')
        [void]$sb.AppendLine("| $($i.Id) | $($i.Category) | ``$($i.Path)`` | $(Format-Bytes $i.SizeBytes) | $($i.Files) | $($i.Method) | $note |")
    }
}
$safeTotal = ($items | Where-Object { $_.Risk -eq 'Safe' -and $_.Method -ne 'ReportOnly' } | Measure-Object SizeBytes -Sum).Sum
$attTotal = ($items | Where-Object { $_.Risk -eq 'Attention' -and $_.Method -ne 'ReportOnly' } | Measure-Object SizeBytes -Sum).Sum
[void]$sb.AppendLine()
[void]$sb.AppendLine("**Potentially recoverable:** Safe $(Format-Bytes $safeTotal) + Attention $(Format-Bytes $attTotal). Actual result is usually lower (files in use are skipped).")
$sb.ToString() | Set-Content -LiteralPath (Join-Path $OutDir 'report.md') -Encoding UTF8
$audit.Dispose()

Write-Host ''
Write-Host "Safe: $(Format-Bytes $safeTotal)  Attention: $(Format-Bytes $attTotal)  Items: $($items.Count)"
Write-Host "PLAN=$(Join-Path $OutDir 'plan.json')"
Write-Host "REPORT=$(Join-Path $OutDir 'report.md')"
