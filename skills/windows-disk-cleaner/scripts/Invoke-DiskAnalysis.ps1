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

.PARAMETER SkipContainers
    Do not look at Docker Desktop or WSL.

.PARAMETER InspectContainers
    Allow the analysis to start Docker Desktop and stopped WSL distros so it can measure what
    is inside them (read-only: lists and measures, deletes nothing). Without it, only engines
    and distros that are already running are measured; the rest show the virtual disk size only.

.PARAMETER SkipBigFolders
    Do not list big folders that no item covers (the "Big folders not covered" report section).
    That walk measures every uncovered sub-folder of each profile, AppData\Local and AppData\Roaming
    and can take minutes.

.EXAMPLE
    pwsh -File Invoke-DiskAnalysis.ps1
    pwsh -File Invoke-DiskAnalysis.ps1 -CustomPath 'D:\old-builds','C:\Users\me\Downloads\iso'
#>
[CmdletBinding()]
param(
    [string[]]$CustomPath = @(),
    [switch]$SkipBuiltIn,
    [switch]$AnalyzeComponentStore,
    [switch]$SkipContainers,
    [switch]$InspectContainers,
    [switch]$SkipBigFolders,
    [string]$OutDir
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'DiskCleaner.Common.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'DiskCleaner.Containers.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'DiskCleaner.CleanMgr.psm1') -Force
. (Join-Path $PSScriptRoot 'DiskCleaner.Targets.ps1')

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
if (-not $OutDir) { $OutDir = Join-Path (Get-DataRoot) "runs\$stamp" }
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$OutDir = ConvertTo-NormalPath (Resolve-Path -LiteralPath $OutDir).ProviderPath
$audit = New-AuditLog -Path (Join-Path $OutDir 'audit.csv')

$isAdmin = Test-IsAdmin
$items = [System.Collections.Generic.List[object]]::new()
$bigFolders = @()
$nextId = 1

function Add-PlanItem {
    param([hashtable]$Data)
    # Fields every item carries (cleanup and report rely on them).
    $defaults = @{ GitRisk = 'None'; GitKind = ''; GitParent = ''; GitState = ''; IndividualApproval = $false; RootFilesOnly = $false
                   Exclude = @(); RequireInclude = @(); ExcludeDirs = @(); FileList = @() }
    foreach ($k in $defaults.Keys) { if (-not $Data.ContainsKey($k)) { $Data[$k] = $defaults[$k] } }
    $Data.Id = $script:nextId
    $script:nextId++
    $obj = [pscustomobject]$Data
    $script:items.Add($obj)
    Write-AuditLog -Writer $audit -Phase 'Analyze' -TargetId $obj.Id -Path $obj.Path -SizeBytes $obj.SizeBytes `
        -Risk $obj.Risk -Action 'Classify' -Result $obj.Method -Reason $obj.Note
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

# Native dev-cache tools first: a Files target inside a folder that a native clean command
# covers (e.g. npm-cache\_cacache) is left out so the same bytes are not counted twice.
$nativeFound = @{}
$nativeCovered = @()
if (-not $SkipBuiltIn) {
    foreach ($t in @($DiskCleanerTargets | Where-Object { $_.Method -eq 'NativeCommand' })) {
        $n = Resolve-NativeCacheTarget -Target $t
        if ($n) {
            $nativeFound[$t.Key] = $n
            if (-not $n.Blocked) { $nativeCovered += $n.MeasurePath }
        }
    }
}

if (-not $SkipBuiltIn) {
    foreach ($t in $DiskCleanerTargets) {
        $method = if ($t.ContainsKey('Method')) { $t.Method } else { 'Files' }
        $include = if ($t.ContainsKey('Include')) { [string[]]$t.Include } else { @('*') }
        $minAge = if ($t.ContainsKey('MinAgeHours')) { [double]$t.MinAgeHours } else { 0 }
        $noRec = $t.ContainsKey('NoRecurse') -and $t.NoRecurse

        # Expand per user and per '*' profile segment.
        $paths = @()
        if ($method -eq 'NativeCommand') {
            if ($nativeFound.ContainsKey($t.Key)) { $paths += $nativeFound[$t.Key].Path }
        } elseif ($t.Scope -eq 'User') {
            foreach ($p in $profiles) {
                $raw = $t.Path.Replace('{U}', $p.FullName)
                if ($raw.Contains('*')) {
                    $found = @(Resolve-Path -Path $raw -ErrorAction SilentlyContinue | ForEach-Object ProviderPath)
                    if ($raw -like '*\AppData\Local\Packages\*') {
                        # System Store packages are never offered (the per-file gate refuses them as well).
                        $deny = @(Get-StorePackageDenyList)
                        $found = @($found | Where-Object {
                            $pkg = $_.Substring($p.FullName.Length).TrimStart('\').Split('\')[3]
                            -not @($deny | Where-Object { $pkg -like $_ })
                        })
                    }
                    $paths += $found
                } elseif (Test-Path -LiteralPath $raw) { $paths += $raw }
            }
        } elseif ($method -eq 'CleanMgr') {
            # Offered only when the Disk Cleanup handler key exists (read-only check).
            if (Test-CleanMgrHandler -Handler $t.Handler) { $paths += "cleanmgr:$($t.Handler)" }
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
                    # Personal locations: only AllowPersonal targets strictly inside a user data root
                    # (never Safe), or RootFilesOnly targets on the exact profile root.
                    $rootOnly = [bool]($t.ContainsKey('RootFilesOnly') -and $t.RootFilesOnly)
                    $allowPers = [bool]($t.ContainsKey('AllowPersonal') -and $t.AllowPersonal)
                    $exclude = if ($t.ContainsKey('Exclude')) { [string[]]$t.Exclude } else { @() }
                    if ($rootOnly) { $exclude = @($exclude) + @(Get-ProfileRootKeepList) }
                    $blocked = ''
                    $prot = Get-PathProtection $path
                    if ($rootOnly) {
                        if (-not (Test-ProfileRootFilesTarget -Path $path -NoRecurse $noRec)) {
                            $blocked = 'Root-files target must be the exact profile root, without recursion'
                        }
                    } elseif ($prot.Level -eq 'Critical') {
                        $blocked = $prot.Reason
                    } elseif ($prot.Level -eq 'Personal') {
                        if (-not $allowPers -or $t.Risk -eq 'Safe') { $blocked = $prot.Reason }
                        elseif (Test-IsPersonalRoot $path) { $blocked = "Is a user data root: $path" }
                    }
                    if (-not $blocked -and (Test-ReparseInChain $path)) { $blocked = 'Path is or goes through a symlink/junction' }
                    if ($blocked) {
                        $base.Risk = 'Critical'; $base.Method = 'ReportOnly'
                        $base.Note = "Blocked by protection rules: $blocked"
                        break
                    }
                    $cov = @($nativeCovered | Where-Object { Test-PathUnder $path $_ })
                    if ($cov) {
                        Write-AuditLog -Writer $audit -Phase 'Analyze' -TargetId '-' -Path $path -SizeBytes 0 -Risk $t.Risk `
                            -Action 'Classify' -Result 'Superseded' -Reason "Covered by the native clean command item for $($cov[0])"
                        $skipItem = $true; break
                    }
                    # Allowlist restriction (e.g. C:\Windows\INF: rotated setupapi logs only) tightens the item.
                    $require = @()
                    if (-not $rootOnly -and $prot.Restriction) {
                        $mr = Merge-AllowRestriction -Include $include -Exclude $exclude -MinAgeHours $minAge -NoRecurse $noRec -Restriction $prot.Restriction
                        $include = $mr.Include; $require = $mr.RequireInclude; $exclude = $mr.Exclude
                        $minAge = $mr.MinAgeHours; $noRec = $mr.NoRecurse
                        $base.Include = $include; $base.MinAgeHours = $minAge; $base.NoRecurse = $noRec
                    }
                    $insight = [bool]($t.ContainsKey('Insight') -and $t.Insight)
                    $m = Measure-Target -Path $path -Include $include -RequireInclude $require -Exclude $exclude -MinAgeHours $minAge -NoRecurse $noRec `
                        -ExcludeDirs @($OutDir) -SkipHiddenSystem:$rootOnly -Insight:$insight -ListFiles $(if ($rootOnly) { 30 } else { 0 })
                    $base.SizeBytes = $m.Bytes; $base.Files = $m.Files; $base.Skipped = $m.Skipped; $base.SkipSummary = $m.SkipSummary
                    if ($m.Files -eq 0) {
                        if (-not $isAdmin -and $t.Scope -eq 'System' -and $t.Key -like 'WIN-*' -and $m.SkipSummary -match 'Not readable') {
                            # Unreadable without elevation: report it instead of dropping it silently.
                            $base.Method = 'ReportOnly'; $base.Risk = 'Attention'
                            $base.Note = "$($t.Note) Skipped: needs an elevated shell."
                            break
                        }
                        $skipItem = $true; break
                    }
                    $base.AllowPersonal = $allowPers; $base.RootFilesOnly = $rootOnly; $base.Exclude = $exclude
                    $base.RequireInclude = [string[]]@($require)
                    $base.ExcludeDirs = @($OutDir)
                    $base.IndividualApproval = [bool]($t.ContainsKey('IndividualApproval') -and $t.IndividualApproval)
                    if ($insight) {
                        $extra = Format-TargetInsight -Measure $m -MinAgeHours $minAge
                        if ($extra) { $base.Note = "$($t.Note) $extra" }
                    }
                    if ($rootOnly) {
                        $base.FileList = @($m.TopFiles | ForEach-Object { "$($_.Name) ($(Format-Bytes $_.Size))" })
                        $topNames = ($m.TopFiles | Select-Object -First 5 | ForEach-Object { "$($_.Name) $(Format-Bytes $_.Size)" }) -join ', '
                        $base.Note = "$($t.Note) Largest: $topNames."
                    }
                }
                'NativeCommand' {
                    $n = $nativeFound[$t.Key]
                    $base.Tool = $t.Tool; $base.Command = $n.Command; $base.MeasurePath = $n.MeasurePath
                    if ($n.Blocked) {
                        $base.Risk = 'Critical'; $base.Method = 'ReportOnly'
                        $base.Note = "Blocked by protection rules: $($n.Blocked)"
                        break
                    }
                    $base.SizeBytes = $n.SizeBytes; $base.Files = $n.Files
                    $base.Note = "$($t.Note) Runs: $($n.Command)."
                    if (-not $n.MeasurePath.Equals($n.Path, [StringComparison]::OrdinalIgnoreCase)) {
                        $base.Note += " Size shown = $($n.MeasurePath); the whole folder holds $(Format-Bytes (Measure-FolderSize $n.Path).Bytes)."
                    }
                }
                'DeliveryOptimization' {
                    if (-not (Get-Command Delete-DeliveryOptimizationCache -ErrorAction SilentlyContinue)) { $skipItem = $true; break }
                    $sum = [int64]0
                    foreach ($c in @("$env:SystemRoot\ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache",
                                     "$env:ProgramData\Microsoft\Windows\DeliveryOptimization\Cache")) {
                        try { if (Test-Path -LiteralPath $c) { $sum += (Measure-Tree $c).Bytes } } catch { }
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
                'CleanMgr' {
                    # cleanmgr does not report what it would free; the cleanup measures the free-space delta.
                    $base.SizeBytes = [int64]0
                    $base.Handler = $t.Handler
                    $base.Note = "$($t.Note) Runs cleanmgr /sagerun:$(Get-CleanMgrSlot); gain unknown, measured by the free-space delta."
                    if (-not $isAdmin) {
                        $base.Method = 'ReportOnly'; $base.Risk = 'Attention'
                        $base.Note = "$($t.Note) Skipped: needs an elevated shell."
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

# A leftover CleanMgr journal means a run did not finish and StateFlags0651 values may still be set.
$cmJournal = Get-CleanMgrJournalPath
if (Test-Path -LiteralPath $cmJournal -PathType Leaf) {
    Add-PlanItem @{
        Key = 'CM-JOURNAL'; Category = 'Windows Update'; Path = $cmJournal; Include = @('*')
        MinAgeHours = 0; NoRecurse = $false; Risk = 'Attention'; Method = 'ReportOnly'
        Note = 'A cleanmgr run did not finish: StateFlags0651 values may still be set. The next approved CleanMgr run restores them, or run Invoke-DiskCleanup.ps1 -RecoverCleanMgr (plan first, then -Confirmed).'
        AllowPersonal = $false; SizeBytes = [int64]0; Files = 0; Skipped = 0; SkipSummary = ''; Source = 'BuiltIn'
    }
}

# Docker Desktop + WSL ----------------------------------------------------------
# Inside-the-VM items free space inside a virtual disk; Windows only gets it back when the
# matching 'VhdCompact' item runs. Their sizes add up without double counting:
#   prune items = reclaimable now, VhdCompact = space already free inside the disk.
function New-ContainerItem {
    param([hashtable]$Data)
    $base = @{
        Key = ''; Category = ''; Path = ''; Include = @(); MinAgeHours = 0; NoRecurse = $false
        Risk = 'Attention'; Method = 'ReportOnly'; Note = ''; AllowPersonal = $false
        SizeBytes = [int64]0; Files = 0; Skipped = 0; SkipSummary = ''; Source = 'Containers'
        Action = ''; Distro = ''; ClusterTool = ''; ClusterName = ''; Vhdx = ''; VhdxBytes = [int64]0
    }
    foreach ($k in $Data.Keys) { $base[$k] = $Data[$k] }
    Add-PlanItem $base
}

if (-not $SkipBuiltIn -and -not $SkipContainers) {
    $cs = Get-ContainerSettings
    $ctx = "docker://$($cs.DockerContext)"
    $dockerVhd = Get-DockerDataVhdx
    $dockerUsed = $null
    $ctxCheck = Test-DockerContext
    if (-not $ctxCheck.Ok) {
        if ($dockerVhd) {
            New-ContainerItem @{ Key = 'DOCKER-INFO'; Category = 'Docker'; Path = $ctx; Risk = 'Critical'
                Note = "Docker items skipped: $($ctxCheck.Reason)." }
        }
    } else {
        $engine = Test-DockerEngine
        if (-not $engine -and $InspectContainers) {
            Write-Host '  Starting Docker Desktop to measure (read-only)...'
            $engine = Start-DockerDesktop
        }
        if (-not $engine) {
            New-ContainerItem @{ Key = 'DOCKER-INFO'; Category = 'Docker'; Path = $ctx; Risk = 'Attention'
                Note = 'Docker Desktop is stopped, so images, containers and build cache were not measured. Re-run the analysis with -InspectContainers (starts Docker Desktop, deletes nothing).' }
        } else {
            Write-Host '  Measuring Docker (docker system df can take minutes on big disks)...'
            $containers = @(Get-DockerContainers)
            $du = Get-DockerDiskUsage
            $dockerUsed = $du.ImagesSize + $du.ContainersSize + $du.VolumesSize + $du.BuildCacheSize

            $running = @($containers | Where-Object Running)
            if ($running) {
                $names = ($running | Select-Object -First 15 | ForEach-Object Name) -join ', '
                New-ContainerItem @{ Key = 'DOCKER-RUNNING'; Category = 'Docker in use'; Path = $ctx; Risk = 'Attention'
                    SizeBytes = [int64](($running | Measure-Object SizeRw -Sum).Sum)
                    Note = "$($running.Count) container(s) running: $names. Never touched by the cleanup (their images are kept). Compacting the Docker disk needs Docker Desktop stopped, which stops them too - asked separately." }
            }

            # Clusters: running = in use; stopped < N days = protected; stopped >= N days = offer delete.
            foreach ($cl in @(Get-ClusterSummary -Containers $containers)) {
                $label = "$($cl.Tool) cluster '$($cl.Name)' ($($cl.Nodes) node(s): $($cl.NodeNames))"
                $cli = switch ($cl.Tool) { 'k3d' { 'k3d' } 'kind' { 'kind' } 'minikube' { 'minikube' } default { $null } }
                $hasCli = $cli -and (Get-Command $cli -ErrorAction SilentlyContinue)
                $d = @{ Key = 'DOCKER-CLUSTER'; Category = 'Local Kubernetes'; Path = "$ctx/cluster/$($cl.Tool)/$($cl.Name)"
                        SizeBytes = $cl.SizeBytes; ClusterTool = $cl.Tool; ClusterName = $cl.Name }
                if ($cl.RunningNodes -gt 0) {
                    $d.Note = "$label is RUNNING - in use, protected."
                } elseif ($cl.Tool -eq 'docker-desktop') {
                    $d.Note = "$label is stopped. Managed by Docker Desktop: turn it off or reset it in Docker Desktop > Settings > Kubernetes."
                } elseif ($null -eq $cl.IdleDays -or $cl.IdleDays -lt $cs.ClusterMinIdleDays) {
                    $d.Note = "$label is stopped ($(if ($null -ne $cl.IdleDays) { "$($cl.IdleDays) days" } else { 'unknown time' })) - protected until $($cs.ClusterMinIdleDays) days idle. Its containers and images are never pruned."
                } elseif (-not $hasCli) {
                    $d.Note = "$label stopped for $($cl.IdleDays) days, but the '$cli' CLI is not installed - delete it with its own tool."
                } else {
                    $d.Method = 'ClusterDelete'
                    $d.Note = "$label stopped for $($cl.IdleDays) days. Deleted with '$cli' (cluster nodes, its images inside the nodes and its kubeconfig entry). Recreating it means setting the cluster up again. Needs individual approval by name."
                }
                New-ContainerItem $d
            }

            $stopped = @($containers | Where-Object { -not $_.Running -and -not $_.ClusterTool })
            if ($stopped) {
                $names = ($stopped | Select-Object -First 10 | ForEach-Object Name) -join ', '
                New-ContainerItem @{ Key = 'DOCKER-CONTAINERS'; Category = 'Docker'; Path = "$ctx/containers/stopped"
                    Method = 'DockerPrune'; Action = 'StoppedContainers'; Files = $stopped.Count
                    SizeBytes = [int64](($stopped | Measure-Object SizeRw -Sum).Sum)
                    Note = "$($stopped.Count) stopped container(s) outside any cluster: $names. Removed one by one with 'docker rm' (re-listed at cleanup time). Volumes are kept; compose recreates its containers on the next 'up'." }
            }
            if ($du.ImagesReclaimable -gt 0) {
                New-ContainerItem @{ Key = 'DOCKER-IMAGES'; Category = 'Docker'; Path = "$ctx/images/unused"
                    Method = 'DockerPrune'; Action = 'UnusedImages'; SizeBytes = $du.ImagesReclaimable
                    Note = "Every image no container uses (docker image prune -a). Images of running, stopped and cluster containers are kept. The next build or pull downloads them again." }
            }
            if ($du.BuildCacheReclaimable -gt 0) {
                New-ContainerItem @{ Key = 'DOCKER-BUILDCACHE'; Category = 'Docker'; Path = "$ctx/build-cache"
                    Method = 'DockerPrune'; Action = 'BuildCache'; SizeBytes = $du.BuildCacheReclaimable
                    Note = 'BuildKit cache (docker builder prune -a). The next build starts cold and is slower.' }
            }
            foreach ($v in @($du.Volumes | Where-Object { $_.SizeBytes -ge 100MB } | Sort-Object SizeBytes -Descending)) {
                $use = if ($v.Links -gt 0) { "used by $($v.Links) container(s)" } else { 'not used by any container' }
                New-ContainerItem @{ Key = 'DOCKER-VOLUME'; Category = 'Docker volumes'; Path = "$ctx/volume/$($v.Name)"
                    SizeBytes = $v.SizeBytes
                    Note = "Volume $use. Volumes hold data (databases, caches, docker-in-docker images) and are never deleted by this skill. Remove with 'docker volume rm' yourself if you are sure." }
            }
        }
    }

    # WSL distros (the docker-desktop* distros are only trimmed and compacted, never cleaned inside).
    $distros = @(Get-WslDistros | Where-Object { $_.Version -eq 2 })
    foreach ($ds in $distros | Where-Object { -not $_.IsDocker }) {
        $m = $null
        if ($ds.Running -or $InspectContainers) {
            Write-Host "  Measuring WSL distro $($ds.Name)..."
            $m = Measure-WslDistro -Distro $ds.Name
        }
        if ($m) {
            $junk = $m.Apt + $m.Journal + $m.Tmp
            if ($junk -gt 0) {
                New-ContainerItem @{ Key = 'WSL-SYSCLEAN'; Category = 'WSL'; Path = "wsl://$($ds.Name)/system-junk"
                    Method = 'WslClean'; Distro = $ds.Name; SizeBytes = $junk; Risk = 'Safe'
                    Note = "apt cache $(Format-Bytes $m.Apt), journal older than 7 days $(Format-Bytes $m.Journal), /tmp and /var/tmp files older than 24 h $(Format-Bytes $m.Tmp). Nothing in user home folders is touched." }
            }
            $free = [math]::Max([int64]0, $ds.VhdxBytes - $m.Used)
            $vNote = "Virtual disk $(Format-Bytes $ds.VhdxBytes), used inside $(Format-Bytes $m.Used)."
        } else {
            $free = [int64]0
            $vNote = "Virtual disk $(Format-Bytes $ds.VhdxBytes). Distro stopped, contents not measured (re-run with -InspectContainers); gain unknown."
        }
        if ($ds.VhdxBytes -ge 1GB) {
            New-ContainerItem @{ Key = 'WSL-COMPACT'; Category = 'Virtual disk compaction'; Path = $ds.Vhdx
                Method = 'VhdCompact'; Distro = $ds.Name; Vhdx = $ds.Vhdx; VhdxBytes = $ds.VhdxBytes; SizeBytes = $free
                Note = "$vNote Returns free space inside the disk to Windows: trims the distro, runs 'wsl --shutdown' (stops every WSL distro and Docker Desktop) and compacts the file. Size shown = space free inside now; add the cleanup items above for the total." }
        }
    }

    if ($dockerVhd -and $dockerVhd.Length -ge 1GB) {
        $dv = [int64]$dockerVhd.Length
        if ($null -ne $dockerUsed) {
            $free = [math]::Max([int64]0, $dv - $dockerUsed)
            $vNote = "Docker data disk $(Format-Bytes $dv), Docker reports $(Format-Bytes $dockerUsed) in use."
        } else {
            $free = [int64]0
            $vNote = "Docker data disk $(Format-Bytes $dv). Docker stopped, contents not measured; gain unknown."
        }
        New-ContainerItem @{ Key = 'DOCKER-COMPACT'; Category = 'Virtual disk compaction'; Path = $dockerVhd.FullName
            Method = 'VhdCompact'; Distro = 'docker-desktop'; Vhdx = $dockerVhd.FullName; VhdxBytes = $dv; SizeBytes = $free
            Note = "$vNote Docker cleanup frees space only inside this file; this item gives it back to Windows: trims, stops Docker Desktop through its own CLI, runs 'wsl --shutdown' and compacts. If containers are running, the cleanup pauses and asks before stopping them." }
    }

    # How big the Docker data disk may grow. Report only: the skill never edits Docker or WSL settings
    # and never deletes or resets the data disk.
    if ($dockerVhd) {
        $di = Get-DockerDiskInfo -Vhdx $dockerVhd.FullName
        New-ContainerItem @{ Key = 'DOCKER-DISKCAP'; Category = 'Docker disk limit'; Path = $dockerVhd.FullName
            Risk = 'Attention'; SizeBytes = $di.FileBytes; VhdType = $di.VhdType; VhdMaxBytes = $di.MaxBytes
            Note = Format-DockerDiskCapNote -Info $di }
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

    # Git: the path itself (repo / worktree / submodule), the repo whose working tree contains it,
    # and every repo/worktree nested below it at any depth. Read-only files under the '.git\' folder of
    # the path and of each nested repo still count: the cleanup may clear ReadOnly there.
    $git = if (Test-Path -LiteralPath $full -PathType Container) { Get-GitSummary -Path $full } else { $null }
    $roAllowed = @(Get-GitDirPrefixes -Root $full -Summary $git | ForEach-Object { $_.TrimEnd('\') })
    if ($git -and $git.Note) { $notes.Add($git.Note) }

    # Allowlist restriction (e.g. C:\Windows\INF): measure and approve only what the cleanup may delete there.
    $mr = Merge-AllowRestriction -Include @('*') -Exclude @() -MinAgeHours 0 -NoRecurse $false -Restriction $prot.Restriction
    $base.Include = $mr.Include; $base.RequireInclude = $mr.RequireInclude; $base.Exclude = $mr.Exclude
    $base.MinAgeHours = $mr.MinAgeHours; $base.NoRecurse = $mr.NoRecurse
    if ($prot.Restriction) {
        $rule = "Allowlisted system location: only files matching $(@($prot.Restriction.Include) -join ', ')"
        if ($mr.Exclude.Count) { $rule += " except $($mr.Exclude -join ', ')" }
        if ($mr.MinAgeHours -gt 0) { $rule += ", older than $($mr.MinAgeHours) h" }
        if ($mr.NoRecurse) { $rule += ', top level only' }
        $notes.Add("$rule.")
    }

    $m = Measure-Target -Path $full -Include $mr.Include -RequireInclude $mr.RequireInclude -Exclude $mr.Exclude -MinAgeHours $mr.MinAgeHours `
        -NoRecurse $mr.NoRecurse -ReadOnlyAllowedUnder $roAllowed -ExcludeDirs @($OutDir)
    $base.SizeBytes = $m.Bytes; $base.Files = $m.Files; $base.Skipped = $m.Skipped; $base.SkipSummary = $m.SkipSummary
    $base.ExcludeDirs = @($OutDir)
    $base.IndividualApproval = $true
    if ($git) {
        $base.GitKind = if ($git.Kind -in 'Repo', 'Worktree', 'Submodule') { $git.Kind } else { '' }
        $base.GitParent = $git.ParentRepo
        $base.GitRisk = $git.Risk
        $base.GitState = $git.State
    }

    $files = @(Get-TargetFiles -Path $full -Include $mr.Include -RequireInclude $mr.RequireInclude -Exclude $mr.Exclude -MinAgeHours $mr.MinAgeHours -NoRecurse:$mr.NoRecurse)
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
    } elseif ($onlyDisposable -and -not $running -and $prot.Level -eq 'None' -and (-not $git -or $git.Kind -eq 'None')) {
        $base.Risk = 'Safe'
    } else {
        $base.Risk = 'Attention'
    }
    $base.Note = $notes -join ' '
    Add-PlanItem $base
}

# Big folders no item covers (info only, never actionable: they are not plan items and have no Id).
if (-not $SkipBuiltIn -and -not $SkipBigFolders) {
    Write-Host '  Looking for big folders no item covers (skip with -SkipBigFolders)...'
    $parents = foreach ($p in $profiles) {
        $p.FullName; Join-Path $p.FullName 'AppData\Local'; Join-Path $p.FullName 'AppData\Roaming'
    }
    # Profile-root items cover loose files only, not the folders below the profile root.
    $covered = @($items | Where-Object { -not $_.RootFilesOnly } | ForEach-Object Path |
        Where-Object { $_ -and $_ -notmatch '^[a-z]+://' -and [IO.Path]::IsPathRooted($_) })
    $bigFolders = @(Get-UncoveredBigFolders -Parents $parents -Covered $covered | Sort-Object Bytes -Descending)
    foreach ($b in $bigFolders) {
        Write-AuditLog -Writer $audit -Phase 'Analyze' -TargetId '-' -Path $b.Path -SizeBytes $b.Bytes -Risk 'Info' `
            -Action 'Classify' -Result 'InfoOnly' -Reason "Big folder not covered by any item. $($b.Hint)"
    }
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
    BigFolders  = $bigFolders   # info only, never executed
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
        $note = ($i.Note + $(if ($i.Skipped) { " Skipped during scan: $($i.SkipSummary)." } else { '' }) +
            $(if ($i.IndividualApproval -and $i.Method -ne 'ReportOnly' -and $i.Risk -ne 'Critical') { ' **Approve individually.**' } else { '' })).Replace('|', '/')
        [void]$sb.AppendLine("| $($i.Id) | $($i.Category) | ``$($i.Path)`` | $(Format-Bytes $i.SizeBytes) | $($i.Files) | $($i.Method) | $note |")
    }
}

# Per-file list, so the user approves profile root scratch files knowing each name.
foreach ($i in @($items | Where-Object { $_.FileList -and $_.Key -eq 'USR-ROOTSCRATCH' })) {
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("## Profile root files - Id $($i.Id) ($($i.Path), $($i.Files) files, $(Format-Bytes $i.SizeBytes))")
    [void]$sb.AppendLine('Approve individually. Largest first (up to 30):')
    [void]$sb.AppendLine()
    foreach ($f in $i.FileList) { [void]$sb.AppendLine("- ``$f``") }
    if ($i.Files -gt $i.FileList.Count) { [void]$sb.AppendLine("- ... and $($i.Files - $i.FileList.Count) more (dry-run lists every file)") }
}

if ($bigFolders.Count) {
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('## Big folders not covered (info only)')
    [void]$sb.AppendLine('Not part of the plan and never deleted by this skill. Decide in the app that owns each folder, or pass it as a custom path for a full check.')
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('| Path | Size | Files | Hint |')
    [void]$sb.AppendLine('|---|---|---|---|')
    foreach ($b in $bigFolders) {
        [void]$sb.AppendLine("| ``$($b.Path)`` | $(Format-Bytes $b.Bytes) | $($b.Files) | $(([string]$b.Hint).Replace('|', '/')) |")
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
exit 0
