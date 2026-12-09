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
        never forced (no ownership changes, no process kills). Attributes are never changed,
        except ReadOnly (never System) on files under '<root>\.git\' of an approved custom git
        repo, cleared right before deletion and logged as 'ClearReadOnly'.
      * Custom items: the git state is re-checked first (any change to what would be lost since
        the analysis is refused), empty folders left inside the approved root are removed
        afterwards, and only a deleted worktree's own admin folder is removed from its parent repo.
      * NativeCommand items run the tool's own clean command (uv, npm, go, pnpm) taken from the
        catalog, never from plan.json, after re-checking that the cache folder is unchanged.
      * Aborts the whole run on unexpected behaviour (a path escaping its root, or
        more than -MaxUnexpectedErrors unknown errors).
      * Windows components only through native tools (Clear-RecycleBin,
        Delete-DeliveryOptimizationCache, DISM /StartComponentCleanup, cleanmgr /sagerun with the
        Disk Cleanup handlers from the catalog; its StateFlags values are restored afterwards).

    Without -Confirmed (and without -DryRun) it only prints the pre-execution
    estimate (items + expected gain) and exits without changing anything.

.EXAMPLE
    & .\Invoke-DiskCleanup.ps1 -PlanPath <plan.json> -Approve 1,2,5              # estimate only
    & .\Invoke-DiskCleanup.ps1 -PlanPath <plan.json> -Approve 1,2,5 -Confirmed   # after user confirms

.EXAMPLE
    & .\Invoke-DiskCleanup.ps1 -RecoverCleanMgr              # plan the recovery of StateFlags values (writes nothing)
    & .\Invoke-DiskCleanup.ps1 -RecoverCleanMgr -Confirmed -ExpectSource Journal -ExpectActions 2
    # apply it, after the user confirmed the printed plan; -ExpectSource / -ExpectActions repeat its
    # RECOVERY_SOURCE and RECOVERY_PLAN lines, and a state that no longer matches them is refused
#>
[CmdletBinding(DefaultParameterSetName = 'Plan')]
param(
    [Parameter(Mandatory, ParameterSetName = 'Plan')][string]$PlanPath,
    [Parameter(ParameterSetName = 'Plan')][int[]]$Approve = @(),
    [Parameter(ParameterSetName = 'Plan')][switch]$ApproveAllSafe,
    [Parameter(ParameterSetName = 'Plan')][switch]$DryRun,
    # Required to delete (or, with -RecoverCleanMgr, to write); set only after the user confirmed the printed estimate or plan.
    [Parameter(ParameterSetName = 'Plan')][Parameter(ParameterSetName = 'Recover')][switch]$Confirmed,
    [Parameter(ParameterSetName = 'Plan')][int]$MaxUnexpectedErrors = 20,
    [Parameter(ParameterSetName = 'Plan')][int]$ThrottleLimit = [Environment]::ProcessorCount,  # parallel workers for file targets (PowerShell 7+)
    [Parameter(ParameterSetName = 'Plan')][switch]$AllowShutdown,   # VhdCompact may stop running containers / WSL distros (ask the user first)
    # Recovery of StateFlags values left by a Disk Cleanup run that died (see Invoke-CleanMgrRecovery).
    [Parameter(Mandatory, ParameterSetName = 'Recover')][switch]$RecoverCleanMgr,
    # Required with -RecoverCleanMgr -Confirmed: the RECOVERY_SOURCE and RECOVERY_PLAN values of the plan the user approved.
    [Parameter(ParameterSetName = 'Recover')][ValidateSet('Journal', 'Scan', IgnoreCase = $false)][string]$ExpectSource,
    [Parameter(ParameterSetName = 'Recover')][ValidateRange(0, [int]::MaxValue)][int]$ExpectActions
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'DiskCleaner.Common.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'DiskCleaner.Containers.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'DiskCleaner.CleanMgr.psm1') -Force
. (Join-Path $PSScriptRoot 'DiskCleaner.Targets.ps1')   # catalog: native commands and root-file patterns come from here
$script:UnsafeNamePattern = Get-UnsafeNamePattern
# The deletion work unit lives in DiskCleaner.Common.psm1 (Invoke-UnitWork / Get-UnitWorkText) so it
# can be unit-tested; it stays self-contained so it can run in a parallel runspace.
$script:UnitWorkText = Get-UnitWorkText

if ($PSCmdlet.ParameterSetName -eq 'Recover') {
    # Plans (no -Confirmed: writes nothing to the registry or the journal) or applies the recovery,
    # prints one line per action, then RECOVERY_SOURCE=<Journal|Scan> and RECOVERY_PLAN=<n>, or
    # RECOVERY_RESULT=<Status>.
    if ($Confirmed -and -not ($PSBoundParameters.ContainsKey('ExpectSource') -and $PSBoundParameters.ContainsKey('ExpectActions'))) {
        Write-Host 'Refused: -RecoverCleanMgr -Confirmed needs -ExpectSource and -ExpectActions with the RECOVERY_SOURCE and RECOVERY_PLAN values of the plan the user approved. Nothing was written; run the plan first (-RecoverCleanMgr without -Confirmed).'
        Write-Host 'RECOVERY_RESULT=Refused'
        exit 1
    }
    if (-not (Test-IsAdmin)) {
        Write-Host 'Requires elevation: run -RecoverCleanMgr from an elevated PowerShell.'
        exit 1
    }
    $runDir = Join-Path (Get-DataRoot) ("runs\{0}-recover" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Path $runDir -Force | Out-Null
    $audit = New-AuditLog -Path (Join-Path $runDir 'audit.csv')
    try {
        $expect = @{}
        if ($Confirmed) { $expect = @{ ExpectSource = $ExpectSource; ExpectActions = $ExpectActions } }
        $rec = Invoke-CleanMgrRecovery -Confirmed:$Confirmed -Audit $audit -Phase 'Recover' @expect
    } finally { $audit.Dispose() }
    foreach ($a in @($rec.Actions)) {
        $line = "  [$($a.Action)] $($a.Path) ($($a.From))"
        if ($a.Action -eq 'Restore') { $line += " -> $($a.To)" }
        if ($a.Action -eq 'Keep') { $line += ": $($a.Reason)" }
        Write-Host $line
    }
    if ($rec.Source) { Write-Host "  Source: $($rec.Source)" }
    if ($rec.Detail) { Write-Host "  $($rec.Detail)" }
    Write-Host "AUDIT=$(Join-Path $runDir 'audit.csv')"
    if (-not $Confirmed -and $rec.Status -eq 'Plan') {
        Write-Host "RECOVERY_SOURCE=$($rec.Source)"
        Write-Host "RECOVERY_PLAN=$(@($rec.Actions | Where-Object { $_.Action -ne 'Keep' }).Count)"
        exit 0
    }
    Write-Host "RECOVERY_RESULT=$($rec.Status)"
    exit $(if ($rec.Status -eq 'Done') { 0 } else { 1 })
}

$plan = Get-Content -LiteralPath $PlanPath -Raw | ConvertFrom-Json
$runDir = Split-Path -Parent (Resolve-Path -LiteralPath $PlanPath).ProviderPath
$audit = New-AuditLog -Path (Join-Path $runDir 'audit.csv')
$mode = if ($DryRun) { 'DryRun' } else { 'Execute' }
$isAdmin = Test-IsAdmin

# Run order: plain Windows items first, then the native Disk Cleanup run (CleanMgr), then cluster
# deletion, containers, images, build cache, inside-WSL cleanup, and virtual disk compaction last (it needs everything else finished).
$order = @{ CleanMgr = 5; ClusterDelete = 10; StoppedContainers = 20; UnusedImages = 30; BuildCache = 40; WslClean = 50; VhdCompact = 90 }
function Get-RunOrder($i) {
    if ($i.Method -eq 'DockerPrune') { return $order[[string]$i.Action] }
    if ($i.Method -eq 'VhdCompact' -and $i.Distro -eq 'docker-desktop') { return 89 }   # Docker trims need the engine up
    if ($order.ContainsKey([string]$i.Method)) { return $order[[string]$i.Method] }
    return 0
}
# -ApproveAllSafe never picks custom paths or items that need individual approval.
$selected = @($plan.Items | Where-Object { $_.Id -in $Approve -or
        ($ApproveAllSafe -and $_.Risk -eq 'Safe' -and $_.Source -ne 'Custom' -and -not $_.IndividualApproval) } |
    Sort-Object @{ e = { Get-RunOrder $_ } }, Id)
if (-not $selected) { throw 'Nothing approved. Pass -Approve <ids> or -ApproveAllSafe.' }

# ------------------------------------------------ pre-execution estimate (always)
# Without -Confirmed nothing runs: the script only prints what would be done and the
# expected gain, so the user can confirm before any change.
$runnable = @($selected | Where-Object { $_.Risk -ne 'Critical' -and $_.Method -ne 'ReportOnly' })
$refused = @($selected | Where-Object { $_.Risk -eq 'Critical' -or $_.Method -eq 'ReportOnly' })
$expected = ($runnable | Measure-Object SizeBytes -Sum).Sum
Write-Host '=== Pre-execution estimate ===' -ForegroundColor Yellow
foreach ($i in $runnable) {
    $size = if ($i.Method -eq 'ComponentStore') { 'unknown (DISM)' } elseif ($i.Method -eq 'CleanMgr') { 'unknown (cleanmgr)' } else { Format-Bytes $i.SizeBytes }
    Write-Host ("  [{0}] {1,-9} {2,14}  {3} - {4}" -f $i.Id, $i.Risk, $size, $i.Category, $i.Path)
    if ($i.Method -eq 'NativeCommand') { Write-Host "        would run: $($i.Command)" }
    if ($i.Method -eq 'CleanMgr') {
        $h = @($DiskCleanerTargets | Where-Object { $_.Key -eq $i.Key -and $_.Method -eq 'CleanMgr' }) | Select-Object -First 1
        $hName = if ($h) { $h.Handler } else { 'unknown item, will be refused' }
        Write-Host "        Disk Cleanup handler '$hName' (one cleanmgr /sagerun:$(Get-CleanMgrSlot) run for all CM items; StateFlags written, then restored)"
    }
    if ($i.GitRisk -eq 'Loss') {
        Write-Host "        WARNING: git work will be lost here. Approve this Id on its own, naming the folder and the loss." -ForegroundColor Red
        Write-Host "        $(($i.Note -split '(?<=\.) ')[0])" -ForegroundColor Red
    } elseif ($i.IndividualApproval) {
        Write-Host '        Needs individual approval naming this item (never part of a batch).' -ForegroundColor Yellow
    }
}
$gitLoss = @($runnable | Where-Object GitRisk -eq 'Loss')
if ($gitLoss) { Write-Host "GIT_LOSS=$(($gitLoss | ForEach-Object Id) -join ',')" }
foreach ($i in $refused) { Write-Host ("  [{0}] REFUSED ({1}/{2}) {3}" -f $i.Id, $i.Risk, $i.Method, $i.Path) -ForegroundColor Red }

# Docker / WSL side effects the user must know before confirming.
$inside = @($runnable | Where-Object { $_.Method -in 'DockerPrune', 'ClusterDelete', 'WslClean' })
$compact = @($runnable | Where-Object Method -eq 'VhdCompact')
if (@($runnable | Where-Object { $_.Method -in 'DockerPrune', 'ClusterDelete' })) {
    Write-Host '  NOTE: Docker Desktop will be started if it is not running.' -ForegroundColor Yellow
}
if ($compact) {
    Write-Host "  NOTE: compaction runs 'wsl --shutdown' and stops Docker Desktop through its own CLI (all WSL distros and containers stop)." -ForegroundColor Yellow
    Write-Host '        If containers or distros are running it pauses and asks first (re-run with -AllowShutdown after the user agrees).' -ForegroundColor Yellow
}
$dockerInside = @($inside | Where-Object Method -ne 'WslClean')
$wslInside = @($inside | Where-Object Method -eq 'WslClean')
$noCompact = @()
if ($dockerInside -and -not @($compact | Where-Object Distro -eq 'docker-desktop')) { $noCompact += 'Docker' }
foreach ($w in $wslInside) { if (-not @($compact | Where-Object Distro -eq $w.Distro)) { $noCompact += "WSL $($w.Distro)" } }
if ($noCompact) {
    Write-Host ("  WARNING: {0} cleanup frees space only inside the virtual disk; C: gains nothing until the matching compaction item is approved too." -f ($noCompact -join ', ')) -ForegroundColor Yellow
}
Write-Host ("  Expected gain: up to {0} (files in use / newer files are skipped, real gain may be lower)" -f (Format-Bytes $expected)) -ForegroundColor Yellow
Write-Host "ESTIMATE_BYTES=$expected"
if (-not $Confirmed -and -not $DryRun) {
    Write-Host 'Not executed: re-run with -Confirmed after the user confirms this estimate.' -ForegroundColor Yellow
    $audit.Dispose()
    exit 0
}

$diskBefore = @{}; Get-FixedDisks | ForEach-Object { $diskBefore[$_.Drive] = $_.FreeBytes }
$script:unexpected = 0
$script:cleanMgrRun = $null   # all approved CleanMgr items share one cleanmgr run
$results = [System.Collections.Generic.List[object]]::new()

# Docker / WSL state before anything runs, so "in use" means in use by the user, not by us.
$needsContainers = [bool]@($selected | Where-Object { $_.Method -in 'DockerPrune', 'ClusterDelete', 'WslClean', 'VhdCompact' })
$script:dockerCtx = $null; $script:dockerWasRunning = $false; $script:dockerStartedByUs = $false
$script:userDistros = @()
if ($needsContainers) {
    $script:dockerCtx = Test-DockerContext
    if ($script:dockerCtx.Ok) { $script:dockerWasRunning = Test-DockerEngine }
    $script:userDistros = @(Get-RunningWslDistros | Where-Object { $_ -notlike 'docker-desktop*' })
}

# Makes sure the local Docker engine is usable; marks the item and returns $false if not.
function Initialize-Docker($r) {
    if (-not $script:dockerCtx -or -not $script:dockerCtx.Ok) {
        $r.Status = 'Refused'; $r.Detail = if ($script:dockerCtx) { $script:dockerCtx.Reason } else { 'Docker not checked' }
        return $false
    }
    if (Test-DockerEngine) { return $true }
    Write-Host '  Starting Docker Desktop...'
    if (Start-DockerDesktop) { $script:dockerStartedByUs = -not $script:dockerWasRunning; return $true }
    $r.Status = 'Error'; $r.Detail = 'Docker Desktop did not start'
    return $false
}

function Write-ItemAudit($item, $r, [string]$action) {
    Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $item.Path -SizeBytes $r.FreedBytes -Risk $item.Risk `
        -Action $action -Result $r.Status -Reason $r.Detail
}

# Last "<number><unit>B" in docker prune output ("Total reclaimed space: 1.2GB").
function Get-ReclaimedBytes([string[]]$lines) {
    $hit = @($lines | Where-Object { $_ -match '(?i)total' } | ForEach-Object {
        if ($_ -match '([\d\.]+\s*[kKMGTP]?B)\s*$') { ConvertFrom-DockerSize ($Matches[1] -replace '\s', '') } })
    if ($hit) { return [int64]$hit[-1] } else { return [int64]0 }
}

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
    $noAdminNeeded = $item.Method -in 'DockerPrune', 'ClusterDelete', 'WslClean', 'NativeCommand'
    if (-not $isAdmin -and -not $noAdminNeeded -and ($item.Method -ne 'Files' -or -not (Test-PathUnder $item.Path $env:USERPROFILE))) {
        $r.Status = 'Skipped'; $r.Detail = 'Requires elevation'
        Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $item.Path -SizeBytes 0 -Risk $item.Risk -Action 'None' -Result 'Skipped' -Reason $r.Detail
        continue
    }
    Write-Host "[$($item.Id)] $($item.Category) - $($item.Path)" -ForegroundColor Cyan

    switch ($item.Method) {
        'Files' {
            $root = ConvertTo-NormalPath $item.Path
            $rootOnly = [bool]$item.RootFilesOnly
            $catalog = $null
            if ($rootOnly) {
                # Narrow profile-root gate: exact root of a real profile, no recursion, and the patterns
                # come from the catalog (plus the keep-list), never from plan.json.
                $catalog = @($DiskCleanerTargets | Where-Object { $_.Key -eq $item.Key -and $_.RootFilesOnly }) | Select-Object -First 1
                if (-not $catalog -or $item.Source -ne 'BuiltIn' -or -not (Test-ProfileRootFilesTarget -Path $root -NoRecurse $true)) {
                    Stop-Run "Profile-root item failed its re-check: $root (key $($item.Key))"
                }
            } else {
                $prot = Get-PathProtection $root
                if ($prot.Level -eq 'Critical' -or ($prot.Level -eq 'Personal' -and -not $item.AllowPersonal)) {
                    Stop-Run "Approved root failed protection re-check: $root ($($prot.Reason))"
                }
                if ($prot.Level -eq 'Personal' -and $item.Source -eq 'BuiltIn' -and (Test-IsPersonalRoot $root)) {
                    Stop-Run "Built-in item points at a user data root: $root"
                }
            }
            if (Test-ReparseInChain $root) { Stop-Run "Approved root is or goes through a symlink/junction: $root" }
            if (-not (Test-Path -LiteralPath $root)) { $r.Status = 'Skipped'; $r.Detail = 'Path no longer exists'; break }
            $isLeaf = Test-Path -LiteralPath $root -PathType Leaf
            $isCustom = $item.Source -eq 'Custom'

            # Custom items: re-check git now. Any change to what would be lost since the analysis (new
            # commits, edits, stash, ignored files, nested repos) was not part of what the user approved,
            # so the item is refused - also when it already had a loss that has since grown.
            $gitPrefix = @()
            $worktrees = @()
            if ($isCustom -and -not $isLeaf) {
                $g = Get-GitSummary -Path $root
                $planKind = if ($item.GitKind) { [string]$item.GitKind } else { '' }
                $nowKind = if ($g.Kind -in 'Repo', 'Worktree', 'Submodule') { $g.Kind } else { '' }
                $planState = if ($item.PSObject.Properties['GitState'] -and $item.GitState) { [string]$item.GitState } else { '' }
                if (($g.Risk -eq 'Loss' -and $item.GitRisk -ne 'Loss') -or $nowKind -ne $planKind -or $g.State -ne $planState) {
                    $r.Status = 'Refused'; $r.Detail = "Git state changed since the analysis: $($g.Note) Re-run the analysis and ask the user again."
                    Write-ItemAudit $item $r 'GitRecheck'
                    break
                }
                # ReadOnly may be cleared under the .git folder of the item and of every nested repo; the
                # check above already made sure these are exactly the repos the user approved.
                $gitPrefix = @(Get-GitDirPrefixes -Root $root -Summary $g)
                # Worktrees whose metadata must go: the item itself, and nested worktrees of repos outside it.
                if ($item.GitKind -eq 'Worktree' -and $item.GitParent) {
                    $worktrees += [pscustomobject]@{ Path = $root; ParentRepo = [string]$item.GitParent }
                }
                $worktrees += @(Get-ChildWorktreesOutside -Root $root -Summary $g | ForEach-Object { [pscustomobject]@{ Path = $_.Path; ParentRepo = $_.ParentRepo } })
            }

            # The root passed the protection check above, which also refuses any root that contains a
            # protected or personal folder, so everything below it shares that verdict. Each top-level
            # entry becomes one work unit and units run in parallel.
            # An allowlist restriction (e.g. C:\Windows\INF: rotated setupapi logs only) is recomputed here
            # from the approved root, never read from plan.json, and tightens the item values.
            $noRec = if ($rootOnly) { $true } else { [bool]$item.NoRecurse }
            $include = if ($catalog) { [string[]]$catalog.Include } else { [string[]]$item.Include }
            $minAge = if ($catalog) { [double]$catalog.MinAgeHours } else { [double]$item.MinAgeHours }
            $exclude = if ($catalog) { @(@($catalog.Exclude) + @(Get-ProfileRootKeepList) | Where-Object { $_ }) } else { @($item.Exclude | Where-Object { $_ }) }
            $restriction = if ($rootOnly) { $null } else { $prot.Restriction }
            $work = New-FilesWorkCtx -Root $root -Include $include -Exclude ([string[]]$exclude) -MinAgeHours $minAge -NoRecurse $noRec `
                -Restriction $restriction `
                -ExcludeDirs ([string[]]@(@($item.ExcludeDirs) + $runDir | Where-Object { $_ } | ForEach-Object { ConvertTo-NormalPath $_ })) `
                -GitDirPrefix ([string[]]$gitPrefix) -DryRun ([bool]$DryRun) -SkipHiddenSystem $rootOnly `
                -Phase $mode -Id ([string]$item.Id) -Risk ([string]$item.Risk)
            $ctx = $work.Ctx
            $units = $work.Units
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
                $workText = $script:UnitWorkText
                $units | ForEach-Object -ThrottleLimit $ThrottleLimit -Parallel {
                    & ([scriptblock]::Create($using:workText)) $_ $using:ctx
                } | ForEach-Object { & $handle $_ }
            } else {
                foreach ($u in $units) { & $handle (Invoke-UnitWork -Unit $u -Ctx $ctx) }
            }

            # Custom items: folders left empty inside the approved root go too (the root itself as well,
            # unless it is a user data root such as Downloads). Never through symlinks/junctions.
            # Not when only some file names may go (allowlist restriction) or recursion is off, and the
            # root of an allowlisted system location (e.g. C:\Windows\Temp, an app TempState) always stays.
            if ($isCustom -and $ctx.RemoveEmpty) {
                $canRoot = -not $restriction -and -not (Test-IsPersonalRoot $root) -and (Get-PathProtection $root).Level -ne 'Critical'
                foreach ($e in Remove-EmptyDirectories -Root $root -IncludeRoot:$canRoot) {
                    Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $e.Path -SizeBytes 0 -Risk $item.Risk `
                        -Action 'RemoveEmptyDir' -Result $e.Result -Reason $e.Reason
                }
            }
            # A deleted worktree leaves metadata in its parent repo: remove only that worktree's admin
            # folder (never 'git worktree prune', which would also drop other worktrees that are offline).
            # Remove-GitWorktreeAdmin refuses while the worktree folder still exists.
            foreach ($wt in $worktrees) {
                if ($DryRun) {
                    Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $wt.ParentRepo -SizeBytes 0 -Risk $item.Risk `
                        -Action 'RemoveWorktreeAdmin' -Result 'WouldRun' -Reason "after the worktree folder $($wt.Path) is deleted"
                } else {
                    $w = Remove-GitWorktreeAdmin -ParentRepo $wt.ParentRepo -WorktreePath $wt.Path
                    $where = if ($w.AdminDir) { $w.AdminDir } else { $wt.ParentRepo }
                    Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path $where -SizeBytes 0 -Risk $item.Risk `
                        -Action 'RemoveWorktreeAdmin' -Result $w.Result -Reason $w.Reason
                    Write-Host "  worktree metadata of $($wt.Path) in $($wt.ParentRepo)`: $($w.Result)$(if ($w.Reason) { " ($($w.Reason))" })"
                }
            }
            $r.Status = 'Done'
        }
        'NativeCommand' {
            # The command comes from the catalog, never from plan.json, and the cache folder must be
            # the one the user approved.
            $t = @($DiskCleanerTargets | Where-Object { $_.Key -eq $item.Key -and $_.Method -eq 'NativeCommand' }) | Select-Object -First 1
            $n = if ($t) { Resolve-NativeCacheTarget -Target $t } else { $null }
            if (-not $t) { $r.Status = 'Refused'; $r.Detail = "Unknown native target $($item.Key)" }
            elseif (-not $n) { $r.Status = 'Skipped'; $r.Detail = 'Tool or cache folder no longer available, or the cache is empty' }
            elseif ($n.Blocked) { $r.Status = 'Refused'; $r.Detail = $n.Blocked }
            elseif (-not $n.Path.Equals((ConvertTo-NormalPath $item.Path), [StringComparison]::OrdinalIgnoreCase)) {
                $r.Status = 'Refused'; $r.Detail = "Cache folder changed since the analysis (now $($n.Path))"
            } elseif ($DryRun) {
                $r.Status = 'DryRun'; $r.FreedBytes = $n.SizeBytes; $r.Detail = "would run: $($n.Command)"
            } else {
                Write-Host "  Running: $($n.Command)"
                $o = Invoke-NativeTool -Exe $n.Exe -ToolArgs ([string[]]$t.CleanArgs) -TimeoutSec 3600
                $after = if (Test-Path -LiteralPath $n.MeasurePath) { (Measure-Tree $n.MeasurePath).Bytes } else { [int64]0 }
                $r.FreedBytes = [math]::Max([int64]0, $n.SizeBytes - $after)
                $r.Status = if ($o.Code -eq 0) { 'Done' } else { 'Error' }
                # Last line of stdout on success, of stderr on failure; the other stream when that one is empty.
                if ($o.Code -eq 0) { $first = @($o.Out); $second = @($o.Err) } else { $first = @($o.Err); $second = @($o.Out) }
                $tail = if ($first.Count) { $first[-1] } elseif ($second.Count) { $second[-1] } else { '' }
                $r.Detail = "$($n.Command): exit $($o.Code). $tail Size $(Format-Bytes $n.SizeBytes) -> $(Format-Bytes $after)."
            }
            Write-ItemAudit $item $r "NativeCommand: $(if ($n) { $n.Command } else { $item.Command })"
        }
        'CleanMgr' {
            # Handler names come from the catalog by Key, never from plan.json.
            $t = @($DiskCleanerTargets | Where-Object { $_.Key -eq $item.Key -and $_.Method -eq 'CleanMgr' }) | Select-Object -First 1
            if (-not $t) {
                $r.Status = 'Refused'; $r.Detail = "Unknown Disk Cleanup item $($item.Key)"
            } elseif ($script:cleanMgrRun) {
                # Already ran together with the first CleanMgr item; the gain is counted there.
                $r.Status = $script:cleanMgrRun.Result.Status
                $r.Detail = "ran together with item $($script:cleanMgrRun.FirstId): $($script:cleanMgrRun.Result.Detail)"
            } else {
                $cm = @($selected | Where-Object { $_.Method -eq 'CleanMgr' -and $_.Risk -ne 'Critical' } | ForEach-Object {
                        $ci = $_
                        $ct = @($DiskCleanerTargets | Where-Object { $_.Key -eq $ci.Key -and $_.Method -eq 'CleanMgr' }) | Select-Object -First 1
                        if ($ct) { [pscustomobject]@{ Id = [string]$ci.Id; Handler = [string]$ct.Handler } }
                    })
                $o = Invoke-CleanMgrRun -Handlers ([string[]]@($cm | ForEach-Object Handler)) -DryRun:$DryRun -Audit $audit -Phase $mode `
                    -Ids ([string[]]@($cm | ForEach-Object Id))
                $script:cleanMgrRun = [pscustomobject]@{ FirstId = $item.Id; Result = $o }
                $r.Status = $o.Status; $r.Detail = $o.Detail; $r.FreedBytes = [int64]$o.FreedBytes
            }
            Write-ItemAudit $item $r 'CleanMgr'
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
        'ClusterDelete' {
            if (-not (Initialize-Docker $r)) { Write-ItemAudit $item $r 'ClusterDelete'; break }
            $minIdle = (Get-ContainerSettings).ClusterMinIdleDays
            $cl = @(Get-ClusterSummary -Containers @(Get-DockerContainers)) |
                Where-Object { $_.Tool -eq $item.ClusterTool -and $_.Name -eq $item.ClusterName } | Select-Object -First 1
            if (-not $cl) { $r.Status = 'Skipped'; $r.Detail = 'Cluster no longer exists' }
            elseif ($cl.RunningNodes -gt 0) { $r.Status = 'Refused'; $r.Detail = 'Cluster is running now (in use)' }
            elseif ($null -eq $cl.IdleDays -or $cl.IdleDays -lt $minIdle) { $r.Status = 'Refused'; $r.Detail = "Idle less than $minIdle days" }
            elseif ($cl.Tool -notin 'k3d', 'kind') { $r.Status = 'Refused'; $r.Detail = "No supported CLI for $($cl.Tool)" }
            elseif ($DryRun) { $r.Status = 'DryRun'; $r.FreedBytes = $cl.SizeBytes; $r.Detail = "would run: $($cl.Tool) delete cluster $($cl.Name)" }
            else {
                # k3d/kind talk to Docker through DOCKER_HOST; pin it to the verified local pipe.
                $env:DOCKER_HOST = $script:dockerCtx.Host
                try {
                    $out = if ($cl.Tool -eq 'k3d') { & k3d cluster delete $cl.Name 2>&1 } else { & kind delete cluster --name $cl.Name 2>&1 }
                    $code = $LASTEXITCODE
                } finally { Clear-DockerEnv }
                $r.Status = if ($code -eq 0) { 'Done' } else { 'Error' }
                if ($code -eq 0) { $r.FreedBytes = $cl.SizeBytes }
                $r.Detail = (($out | ForEach-Object { "$_" }) | Select-Object -Last 1)
            }
            Write-ItemAudit $item $r "ClusterDelete $($item.ClusterTool)/$($item.ClusterName)"
        }
        'DockerPrune' {
            if (-not (Initialize-Docker $r)) { Write-ItemAudit $item $r "Docker $($item.Action)"; break }
            switch ($item.Action) {
                'StoppedContainers' {
                    # Re-listed now: only stopped containers outside any cluster, removed one by one, volumes kept.
                    $targets = @(Get-DockerContainers | Where-Object { -not $_.Running -and -not $_.ClusterTool })
                    foreach ($c in $targets) {
                        if ($DryRun) {
                            $r.Deleted++; $r.FreedBytes += $c.SizeRw
                            Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path "container/$($c.Name)" -SizeBytes $c.SizeRw -Risk $item.Risk -Action 'docker rm' -Result 'WouldDelete' -Reason $c.Image
                            continue
                        }
                        $o = Invoke-Docker rm $c.Id
                        if ($o.Code -eq 0) { $r.Deleted++; $r.FreedBytes += $c.SizeRw; $res = 'Deleted'; $why = $c.Image }
                        else { $r.Skipped++; $res = 'Skipped'; $why = ($o.Out -join ' ') }
                        Write-AuditLog -Writer $audit -Phase $mode -TargetId $item.Id -Path "container/$($c.Name)" -SizeBytes $c.SizeRw -Risk $item.Risk -Action 'docker rm' -Result $res -Reason $why
                    }
                    $r.Status = if ($DryRun) { 'DryRun' } else { 'Done' }
                }
                'UnusedImages' {
                    if ($DryRun) { $r.Status = 'DryRun'; $r.FreedBytes = [int64]$item.SizeBytes; $r.Detail = 'would run: docker image prune -a -f'; break }
                    $o = Invoke-Docker image prune -a -f
                    $r.Status = if ($o.Code -eq 0) { 'Done' } else { 'Error' }
                    $r.FreedBytes = Get-ReclaimedBytes $o.Out
                    $r.Deleted = @($o.Out | Where-Object { $_ -match '^(deleted|untagged):' }).Count
                    if ($o.Code -ne 0) { $r.Detail = ($o.Out | Select-Object -Last 1) }
                }
                'BuildCache' {
                    if ($DryRun) { $r.Status = 'DryRun'; $r.FreedBytes = [int64]$item.SizeBytes; $r.Detail = 'would run: docker builder prune -a -f'; break }
                    $o = Invoke-Docker builder prune -a -f
                    $r.Status = if ($o.Code -eq 0) { 'Done' } else { 'Error' }
                    $r.FreedBytes = Get-ReclaimedBytes $o.Out
                    if ($o.Code -ne 0) { $r.Detail = ($o.Out | Select-Object -Last 1) }
                }
                default { $r.Status = 'Refused'; $r.Detail = "Unknown Docker action $($item.Action)" }
            }
            Write-ItemAudit $item $r "Docker $($item.Action)"
        }
        'WslClean' {
            $ds = @(Get-WslDistros | Where-Object { $_.Name -eq $item.Distro }) | Select-Object -First 1
            if (-not $ds) { $r.Status = 'Skipped'; $r.Detail = 'Distro no longer registered' }
            elseif ($ds.IsDocker) { $r.Status = 'Refused'; $r.Detail = 'docker-desktop distros are never cleaned inside' }
            elseif ($DryRun) {
                $m = Measure-WslDistro -Distro $ds.Name
                $r.Status = 'DryRun'
                if ($m) { $r.FreedBytes = $m.Apt + $m.Journal + $m.Tmp; $r.Detail = "apt $(Format-Bytes $m.Apt), journal $(Format-Bytes $m.Journal), tmp $(Format-Bytes $m.Tmp)" }
            } else {
                $m = Measure-WslDistro -Distro $ds.Name
                $o = Invoke-WslSystemClean -Distro $ds.Name
                $after = @($o.Out | Where-Object { $_ -match '^USED=(\d+)$' } | ForEach-Object { [int64]($_ -replace '\D', '') }) | Select-Object -Last 1
                $r.Status = if ($o.Code -eq 0) { 'Done' } else { 'Error' }
                if ($m -and $after) { $r.FreedBytes = [math]::Max([int64]0, $m.Used - $after) }
                $r.Detail = (@($o.Out | Where-Object { $_ -notmatch '^USED=' }) -join '; ')
            }
            Write-ItemAudit $item $r 'WSL system cleanup'
        }
        'VhdCompact' {
            $vhd = [string]$item.Vhdx
            if (-not $vhd -or -not (Test-Path -LiteralPath $vhd)) { $r.Status = 'Skipped'; $r.Detail = 'Virtual disk no longer exists'; Write-ItemAudit $item $r 'VhdCompact'; break }
            if ([IO.Path]::GetExtension($vhd) -notin '.vhdx', '.vhd') { Stop-Run "VhdCompact target is not a virtual disk: $vhd" }

            # In use by the user? Running containers and distros that were running before this run.
            $busy = @()
            if ($script:dockerCtx -and $script:dockerCtx.Ok -and (Test-DockerEngine)) {
                $run = @(Get-DockerContainers | Where-Object Running)
                if ($run) { $busy += "containers: $(($run | ForEach-Object Name) -join ', ')" }
            }
            if ($script:userDistros) { $busy += "WSL distros: $($script:userDistros -join ', ')" }
            if ($busy -and -not $AllowShutdown) {
                $r.Status = 'Paused'; $r.Detail = "In use - $($busy -join '; '). Ask the user, then re-run this Id with -AllowShutdown."
                Write-Host "NEEDS_SHUTDOWN_APPROVAL=$($item.Id): $($busy -join '; ')" -ForegroundColor Yellow
                Write-ItemAudit $item $r 'VhdCompact'; break
            }
            if ($DryRun) {
                $r.Status = 'DryRun'; $r.FreedBytes = [int64]$item.SizeBytes
                $r.Detail = "would trim, stop Docker Desktop, wsl --shutdown and compact $vhd$(if ($busy) { " (stops $($busy -join '; '))" })"
                Write-ItemAudit $item $r 'VhdCompact'; break
            }

            # 1. Trim freed blocks so compaction can return them.
            if ($item.Distro -eq 'docker-desktop') {
                if (Test-DockerEngine) { [void](Invoke-WslTrim -Distro 'docker-desktop') }
            } else {
                [void](Invoke-WslTrim -Distro $item.Distro)
            }
            # 2. Stop Docker Desktop gracefully and shut WSL down. Nothing is killed.
            if ($script:dockerCtx -and $script:dockerCtx.Ok -and (Test-DockerEngine)) {
                Write-Host '  Stopping Docker Desktop...'
                if (-not (Stop-DockerDesktop)) {
                    $r.Status = 'Error'; $r.Detail = 'Docker Desktop did not stop gracefully; quit it from the tray icon and re-run'
                    Write-ItemAudit $item $r 'VhdCompact'; break
                }
                $script:dockerStoppedByUs = $true
            }
            Write-Host '  wsl --shutdown...'
            [void](Invoke-Wsl --shutdown)
            if (-not (Wait-WslStopped)) { $r.Status = 'Error'; $r.Detail = 'WSL did not stop'; Write-ItemAudit $item $r 'VhdCompact'; break }
            if (-not (Test-FileUnlocked -Path $vhd)) { $r.Status = 'Error'; $r.Detail = 'Virtual disk still in use by another process'; Write-ItemAudit $item $r 'VhdCompact'; break }

            # 3. Compact. Gain = file size before - after.
            $before = (Get-Item -LiteralPath $vhd -Force).Length
            Write-Host "  Compacting $vhd ($(Format-Bytes $before)) - can take a long time on big disks..."
            $c = Invoke-VhdCompact -Path $vhd -WorkDir $runDir
            $after = (Get-Item -LiteralPath $vhd -Force).Length
            $r.FreedBytes = [math]::Max([int64]0, $before - $after)
            $r.Status = if ($c.Ok) { 'Done' } else { 'Error' }
            $r.Detail = "$($c.Tool): $(Format-Bytes $before) -> $(Format-Bytes $after). $($c.Detail)".Trim()
            Write-ItemAudit $item $r "VhdCompact ($($c.Tool))"
        }
        default {
            $r.Status = 'Refused'; $r.Detail = "Unknown method $($item.Method)"
        }
    }
    Write-Host ("  {0}: {1} files, {2}, {3} skipped {4}" -f $r.Status, $r.Deleted, (Format-Bytes $r.FreedBytes), $r.Skipped, $r.Detail)
}

# Put Docker Desktop back the way the user had it.
if ($needsContainers -and -not $DryRun -and $script:dockerCtx -and $script:dockerCtx.Ok) {
    if ($script:dockerWasRunning -and -not (Test-DockerEngine)) {
        Write-Host 'Restarting Docker Desktop (it was running before)...'
        if (-not (Start-DockerDesktop)) { Write-Warning 'Docker Desktop did not restart; start it from the Start menu.' }
    } elseif ($script:dockerStartedByUs -and (Test-DockerEngine)) {
        Write-Host 'Stopping Docker Desktop (it was stopped before)...'
        [void](Stop-DockerDesktop)
    }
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
exit $(if ($script:unexpected -eq 0 -and -not @($results | Where-Object { $_.Status -in 'Error', 'Refused' })) { 0 } else { 1 })
