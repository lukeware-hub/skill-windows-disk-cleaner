# Docker Desktop and WSL support for the disk cleaner.
#
# Safety rules (enforced here, not only in SKILL.md):
#   * Docker commands always run with an explicit '--context desktop-linux' and only when that
#     context points at a local named pipe (npipe://). Remote contexts (ssh://, tcp://) are never used.
#     DOCKER_HOST / DOCKER_CONTEXT are cleared for this process so they cannot redirect commands.
#   * Containers that belong to a local Kubernetes cluster (k3d, kind, minikube, Docker Desktop
#     Kubernetes) are never removed by the container cleanup; a whole cluster is only deleted through
#     its own CLI, after individual approval, when it has been stopped for ClusterMinIdleDays.
#   * Volumes are never deleted (report only).
#   * Inside WSL distros only apt cache, journal files older than 7 days and /tmp, /var/tmp files
#     older than 24 h are removed. The docker-desktop* distros are never cleaned from inside.
#   * Virtual disks are compacted (never deleted) after Docker Desktop is stopped through its own CLI
#     and 'wsl --shutdown'; no process is killed.

$script:DockerContext = 'desktop-linux'
$script:ClusterMinIdleDays = 30
$script:DockerDesktopExe = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe'

# Cluster detection by container label. Value of the label = cluster name.
$script:ClusterLabels = [ordered]@{
    'k3d.cluster'               = 'k3d'
    'io.x-k8s.kind.cluster'     = 'kind'
    'name.minikube.sigs.k8s.io' = 'minikube'
    'io.kubernetes.pod.name'    = 'docker-desktop'   # Docker Desktop Kubernetes (kubeadm mode)
}

function Get-ContainerSettings {
    [pscustomobject]@{ DockerContext = $script:DockerContext; ClusterMinIdleDays = $script:ClusterMinIdleDays }
}

function Clear-DockerEnv {
    foreach ($v in 'DOCKER_HOST', 'DOCKER_CONTEXT', 'DOCKER_TLS_VERIFY', 'DOCKER_CERT_PATH') {
        [Environment]::SetEnvironmentVariable($v, $null, 'Process')
    }
}

function ConvertFrom-DockerSize {
    # Docker prints decimal units: 0B, 512kB, 1.5MB, 2.3GB, 1TB. "12MB (40%)" is accepted too.
    param([string]$Text)
    if (-not $Text) { return [int64]0 }
    $t = ($Text -split '\s')[0]
    if ($t -notmatch '^([\d\.]+)\s*([kKMGTP]?)B$') { return [int64]0 }
    $n = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
    $mul = switch ($Matches[2].ToUpperInvariant()) { 'K' { 1e3 } 'M' { 1e6 } 'G' { 1e9 } 'T' { 1e12 } 'P' { 1e15 } default { 1 } }
    return [int64]($n * $mul)
}

function Invoke-Docker {
    # Runs docker with the fixed local context. Returns @{ Code; Out (string[]) }.
    # Plain function on purpose: no param block, so '-a', '-f', '-d' reach docker untouched
    # instead of binding to PowerShell common parameters (-Debug, ...).
    $dockerArgs = @($args)
    Clear-DockerEnv
    $out = & docker --context $script:DockerContext @dockerArgs 2>&1 | ForEach-Object { "$_" }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Out = @($out) }
}

function Test-DockerContext {
    # The context must exist and point at a local named pipe.
    if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
        return [pscustomobject]@{ Ok = $false; Reason = 'docker CLI not installed' }
    }
    Clear-DockerEnv
    $h = & docker context inspect $script:DockerContext --format '{{.Endpoints.docker.Host}}' 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $h) {
        return [pscustomobject]@{ Ok = $false; Reason = "Docker context '$($script:DockerContext)' not found" }
    }
    $h = "$h".Trim()
    if (-not $h.StartsWith('npipe://')) {
        return [pscustomobject]@{ Ok = $false; Reason = "Docker context '$($script:DockerContext)' is not local ($h); refused" }
    }
    return [pscustomobject]@{ Ok = $true; Reason = ''; Host = $h }
}

function Test-DockerEngine {
    $r = Invoke-Docker version --format '{{.Server.Version}}'
    return ($r.Code -eq 0 -and ($r.Out -join '').Trim() -ne '')
}

function Start-DockerDesktop {
    param([int]$TimeoutSec = 240)
    if (Test-DockerEngine) { return $true }
    $r = Invoke-Docker desktop start --timeout $TimeoutSec
    if ($r.Code -ne 0) {
        if (-not (Test-Path -LiteralPath $script:DockerDesktopExe)) { return $false }
        Start-Process -FilePath $script:DockerDesktopExe | Out-Null
    }
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (Test-DockerEngine) { return $true }
        Start-Sleep -Seconds 5
    }
    return $false
}

function Stop-DockerDesktop {
    # Graceful stop through Docker Desktop's own CLI. Never kills processes.
    param([int]$TimeoutSec = 180)
    if (-not (Test-DockerEngine)) { return $true }
    $r = Invoke-Docker desktop stop --timeout $TimeoutSec
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        if (-not (Test-DockerEngine)) { return $true }
        Start-Sleep -Seconds 3
    }
    return ($r.Code -eq 0 -and -not (Test-DockerEngine))
}

function Get-DockerContainers {
    # Every container with state, labels, writable size and cluster membership.
    $ids = Invoke-Docker ps -aq --no-trunc
    if ($ids.Code -ne 0) { throw "docker ps failed: $($ids.Out -join ' ')" }
    $idList = @($ids.Out | Where-Object { $_ -match '^[0-9a-f]{64}$' })
    if (-not $idList) { return @() }
    $ins = Invoke-Docker container inspect --size @idList
    if ($ins.Code -ne 0) { throw "docker inspect failed: $($ins.Out -join ' ')" }
    foreach ($c in (($ins.Out -join "`n") | ConvertFrom-Json)) {
        $labels = @{}
        if ($c.Config.Labels) { foreach ($p in $c.Config.Labels.PSObject.Properties) { $labels[$p.Name] = [string]$p.Value } }
        $tool = $null; $cluster = $null
        foreach ($k in $script:ClusterLabels.Keys) {
            if ($labels.ContainsKey($k)) {
                $tool = $script:ClusterLabels[$k]
                $cluster = if ($tool -eq 'docker-desktop') { 'docker-desktop' } else { $labels[$k] }
                break
            }
        }
        # Docker Desktop Kubernetes in kind mode runs a kind cluster named 'desktop'.
        if ($tool -eq 'kind' -and $cluster -eq 'desktop') { $tool = 'docker-desktop' }
        $finished = $null
        try { $finished = [datetime]::Parse($c.State.FinishedAt, [Globalization.CultureInfo]::InvariantCulture).ToUniversalTime() } catch { }
        if ($finished -and $finished.Year -lt 2000) { $finished = $null }
        [pscustomobject]@{
            Id          = $c.Id
            Name        = $c.Name.TrimStart('/')
            Image       = $c.Config.Image
            State       = $c.State.Status          # created, running, paused, restarting, exited, dead
            Running     = [bool]($c.State.Running -or $c.State.Paused -or $c.State.Restarting)
            FinishedAt  = $finished
            SizeRw      = [int64]($c.SizeRw)
            Compose     = $labels['com.docker.compose.project']
            ClusterTool = $tool
            ClusterName = $cluster
        }
    }
}

function Get-DockerDiskUsage {
    # Totals per type plus volume details. Values are bytes.
    $res = [ordered]@{ ImagesSize = [int64]0; ImagesReclaimable = [int64]0; ContainersSize = [int64]0
                       VolumesSize = [int64]0; BuildCacheSize = [int64]0; BuildCacheReclaimable = [int64]0; Volumes = @() }
    $df = Invoke-Docker system df --format '{{json .}}'
    if ($df.Code -ne 0) { throw "docker system df failed: $($df.Out -join ' ')" }
    foreach ($line in $df.Out) {
        if (-not $line.Trim().StartsWith('{')) { continue }
        $o = $line | ConvertFrom-Json
        switch -Wildcard ($o.Type) {
            'Images'      { $res.ImagesSize = ConvertFrom-DockerSize $o.Size; $res.ImagesReclaimable = ConvertFrom-DockerSize $o.Reclaimable }
            'Containers'  { $res.ContainersSize = ConvertFrom-DockerSize $o.Size }
            'Local Vol*'  { $res.VolumesSize = ConvertFrom-DockerSize $o.Size }
            'Build*'      { $res.BuildCacheSize = ConvertFrom-DockerSize $o.Size; $res.BuildCacheReclaimable = ConvertFrom-DockerSize $o.Reclaimable }
        }
    }
    $dfv = Invoke-Docker system df -v --format '{{json .}}'
    if ($dfv.Code -eq 0) {
        $text = ($dfv.Out | Where-Object { $_.Trim().StartsWith('{') }) -join "`n"
        try {
            $v = $text | ConvertFrom-Json
            $res.Volumes = @($v.Volumes | ForEach-Object {
                [pscustomobject]@{ Name = $_.Name; SizeBytes = ConvertFrom-DockerSize $_.Size; Links = [int]("0$($_.Links)" -replace '\D', '') }
            })
        } catch { }
    }
    return [pscustomobject]$res
}

function Get-ClusterSummary {
    param([object[]]$Containers)
    $now = (Get-Date).ToUniversalTime()
    foreach ($g in @($Containers | Where-Object ClusterTool | Group-Object ClusterTool, ClusterName)) {
        $nodes = @($g.Group)
        $running = @($nodes | Where-Object Running)
        $last = ($nodes | Where-Object FinishedAt | Measure-Object -Property FinishedAt -Maximum).Maximum
        $idle = if ($running.Count -eq 0 -and $last) { [int][math]::Floor(($now - $last).TotalDays) } else { $null }
        [pscustomobject]@{
            Tool = $nodes[0].ClusterTool; Name = $nodes[0].ClusterName
            Nodes = $nodes.Count; RunningNodes = $running.Count; IdleDays = $idle
            SizeBytes = [int64](($nodes | Measure-Object SizeRw -Sum).Sum)
            NodeNames = ($nodes.Name -join ', ')
        }
    }
}

# ------------------------------------------------------------------------- WSL

function Invoke-Wsl {
    # wsl.exe with UTF-8 output. Returns @{ Code; Out }. Plain function: see Invoke-Docker.
    $wslArgs = @($args)
    $env:WSL_UTF8 = '1'
    $out = & wsl.exe @WslArgs 2>&1 | ForEach-Object { ("$_" -replace "`0", '').Trim() }
    return [pscustomobject]@{ Code = $LASTEXITCODE; Out = @($out | Where-Object { $_ }) }
}

function Get-WslDistros {
    # Registered distros from the per-user Lxss registry key (one entry per distro).
    if (-not (Get-Command wsl.exe -ErrorAction SilentlyContinue)) { return @() }
    $running = @((Invoke-Wsl --list --running --quiet).Out)
    $root = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Lxss'
    if (-not (Test-Path $root)) { return @() }
    foreach ($k in Get-ChildItem $root -ErrorAction SilentlyContinue) {
        $p = Get-ItemProperty $k.PSPath
        if (-not $p.DistributionName) { continue }
        $base = ([string]$p.BasePath) -replace '^\\\\\?\\', ''
        $vhdName = if ($p.VhdFileName) { [string]$p.VhdFileName } else { 'ext4.vhdx' }
        $vhd = if ($base) { Join-Path $base $vhdName } else { $null }
        [pscustomobject]@{
            Name      = [string]$p.DistributionName
            Version   = [int]$p.Version            # 2 = WSL2
            Vhdx      = $vhd
            VhdxBytes = if ($vhd -and (Test-Path -LiteralPath $vhd)) { (Get-Item -LiteralPath $vhd -Force).Length } else { [int64]0 }
            Running   = $running -contains [string]$p.DistributionName
            IsDocker  = ([string]$p.DistributionName) -like 'docker-desktop*'
        }
    }
}

function Get-RunningWslDistros { @((Invoke-Wsl --list --running --quiet).Out) }

function Invoke-WslRootScript {
    # Runs a POSIX sh script as root inside a distro. The script travels base64-encoded so no
    # quoting layer (PowerShell -> wsl.exe -> sh) can change it.
    param([string]$Distro, [string]$Script)
    $b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($Script.Replace("`r", '')))
    return Invoke-Wsl -d $Distro -u root --exec sh -c "echo $b64 | base64 -d | sh"
}

$script:WslMeasureScript = @'
sum() { awk '{s+=$1} END {print s+0}'; }
a=0; [ -d /var/cache/apt/archives ] && a=$(find /var/cache/apt/archives -xdev -type f -name '*.deb' -printf '%s\n' 2>/dev/null | sum)
j=0; [ -d /var/log/journal ] && j=$(find /var/log/journal -xdev -type f -name '*@*.journal*' -mtime +7 -printf '%s\n' 2>/dev/null | sum)
t=$(find /tmp /var/tmp -xdev -mindepth 1 -type f -mmin +1440 -printf '%s\n' 2>/dev/null | sum)
u=$(df -B1 --output=used / 2>/dev/null | tail -1 | tr -d ' ')
echo "APT=$a"; echo "JOURNAL=$j"; echo "TMP=$t"; echo "USED=${u:-0}"
'@

$script:WslCleanScript = @'
if command -v apt-get >/dev/null 2>&1; then apt-get clean >/dev/null 2>&1 && echo "apt-get clean: ok"; fi
if command -v journalctl >/dev/null 2>&1; then journalctl --vacuum-time=7d >/dev/null 2>&1 && echo "journal vacuum 7d: ok"; fi
n=$(find /tmp /var/tmp -xdev -mindepth 1 -type f -mmin +1440 -print -delete 2>/dev/null | wc -l)
echo "tmp files removed: $n"
fstrim -v / 2>/dev/null || echo "fstrim: not available"
echo "USED=$(df -B1 --output=used / 2>/dev/null | tail -1 | tr -d ' ')"
'@

function Measure-WslDistro {
    param([string]$Distro)
    $r = Invoke-WslRootScript -Distro $Distro -Script $script:WslMeasureScript
    $v = @{}
    foreach ($l in $r.Out) { if ($l -match '^(APT|JOURNAL|TMP|USED)=(\d+)$') { $v[$Matches[1]] = [int64]$Matches[2] } }
    if ($v.Count -lt 4) { return $null }
    return [pscustomobject]@{ Apt = $v.APT; Journal = $v.JOURNAL; Tmp = $v.TMP; Used = $v.USED }
}

function Invoke-WslSystemClean {
    param([string]$Distro)
    return Invoke-WslRootScript -Distro $Distro -Script $script:WslCleanScript
}

function Invoke-WslTrim {
    # Discards freed blocks inside a running distro so compaction can return them.
    param([string]$Distro)
    return Invoke-Wsl -d $Distro -u root --exec sh -c 'fstrim -av 2>/dev/null || fstrim -v / 2>/dev/null || true'
}

function Wait-WslStopped {
    param([int]$TimeoutSec = 90)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (-not (Get-RunningWslDistros)) { return $true }
        Start-Sleep -Seconds 3
    }
    return $false
}

# ---------------------------------------------------------------- virtual disks

function Get-DockerDataVhdx {
    # Docker Desktop (WSL2 backend) data disk, honouring a custom disk location if set.
    $dirs = [System.Collections.Generic.List[string]]::new()
    $store = Join-Path $env:APPDATA 'Docker\settings-store.json'
    if (Test-Path -LiteralPath $store) {
        try {
            $s = Get-Content -LiteralPath $store -Raw | ConvertFrom-Json
            foreach ($n in 'CustomWslDistroDir', 'customWslDistroDir', 'DataFolder', 'dataFolder') {
                if ($s.$n) { $dirs.Add([string]$s.$n) }
            }
        } catch { }
    }
    $dirs.Add((Join-Path $env:LOCALAPPDATA 'Docker\wsl'))
    foreach ($d in $dirs) {
        foreach ($rel in 'disk\docker_data.vhdx', 'data\ext4.vhdx', 'docker_data.vhdx') {
            $p = Join-Path $d $rel
            if (Test-Path -LiteralPath $p) { return (Get-Item -LiteralPath $p -Force) }
        }
    }
    return $null
}

function Get-DockerDiskInfo {
    <#
    Read-only facts about the Docker data disk for the DOCKER-DISKCAP report item: VHD type and
    maximum size (Get-VHD when the Hyper-V module is usable, otherwise unknown), file size, the
    DiskSizeMiB value and the WSL2-engine flag from settings-store.json. Nothing is ever written:
    this skill never edits settings-store.json or .wslconfig.
    #>
    param([Parameter(Mandatory)][string]$Vhdx)
    $info = [ordered]@{ Path = $Vhdx; FileBytes = [int64]0; VhdType = 'unknown'; MaxBytes = $null; Source = 'file size'
                        DiskSizeMiB = $null; WslEngine = $null }
    try { $info.FileBytes = [int64](Get-Item -LiteralPath $Vhdx -Force).Length } catch { }
    if (Get-Command Get-VHD -ErrorAction SilentlyContinue) {
        try {
            $v = Get-VHD -Path $Vhdx -ErrorAction Stop
            $info.VhdType = [string]$v.VhdType; $info.MaxBytes = [int64]$v.Size; $info.Source = 'Get-VHD'
            if ($v.FileSize) { $info.FileBytes = [int64]$v.FileSize }
        } catch { }
    }
    $store = Join-Path $env:APPDATA 'Docker\settings-store.json'
    if (Test-Path -LiteralPath $store) {
        try {
            $s = Get-Content -LiteralPath $store -Raw | ConvertFrom-Json
            foreach ($n in 'DiskSizeMiB', 'diskSizeMiB') { if ($null -ne $s.$n) { $info.DiskSizeMiB = $s.$n; break } }
            foreach ($n in 'WslEngineEnabled', 'wslEngineEnabled') { if ($null -ne $s.$n) { $info.WslEngine = [bool]$s.$n; break } }
        } catch { }
    }
    if ($null -eq $info.WslEngine) {
        # docker_data.vhdx under ...\wsl\ is the WSL2 backend's disk.
        $info.WslEngine = $Vhdx -match '\\wsl\\'
    }
    return [pscustomobject]$info
}

function Format-DockerDiskCapNote {
    # Note for the DOCKER-DISKCAP report item. Never suggests editing settings files by hand.
    param([Parameter(Mandatory)]$Info)
    $max = if ($Info.MaxBytes) { Format-Bytes $Info.MaxBytes } else { 'unknown (Get-VHD needs the Hyper-V module and an elevated shell)' }
    $cfg = if ($null -ne $Info.DiskSizeMiB) { "$($Info.DiskSizeMiB) MiB" } else { 'not set' }
    $head = "Docker data disk: type $($Info.VhdType), max size $max, file size now $(Format-Bytes $Info.FileBytes) (source: $($Info.Source)). settings-store.json DiskSizeMiB: $cfg."
    if ($Info.WslEngine) {
        $body = 'WSL2 backend: neither Docker settings (DiskSizeMiB applies to the Hyper-V backend only) nor .wslconfig [wsl2] defaultVhdSize caps docker_data.vhdx (verified on Docker Desktop 4.100.1 + WSL 2.7.10: a recreated disk stayed Dynamic with a 1024 GB max). The file is dynamic and only grows with use; keep it small with regular Docker prune items plus the DOCKER-COMPACT item. The Hyper-V backend honours DiskSizeMiB but loses WSL2 GPU support.'
    } else {
        $body = 'Hyper-V backend: DiskSizeMiB sets the disk limit; change it in Docker Desktop > Settings > Resources.'
    }
    $tail = 'This skill never edits settings-store.json or .wslconfig. A full reset (Docker Desktop > Troubleshoot > Clean / Purge data) destroys every image, container and VOLUME - only the user decides that, in the app.'
    return "$head $body $tail"
}

function Test-FileUnlocked {
    param([string]$Path, [int]$TimeoutSec = 60)
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    do {
        try {
            $fs = [IO.File]::Open($Path, 'Open', 'ReadWrite', 'None'); $fs.Dispose(); return $true
        } catch { Start-Sleep -Seconds 3 }
    } while ((Get-Date) -lt $deadline)
    return $false
}

function Invoke-VhdCompact {
    # Optimize-VHD (Hyper-V module) when available, otherwise diskpart 'compact vdisk'.
    # Returns @{ Ok; Tool; Detail }.
    param([string]$Path, [string]$WorkDir)
    if (Get-Command Optimize-VHD -ErrorAction SilentlyContinue) {
        try {
            Optimize-VHD -Path $Path -Mode Full -ErrorAction Stop
            return [pscustomobject]@{ Ok = $true; Tool = 'Optimize-VHD'; Detail = '' }
        } catch { $err = $_.Exception.Message }
    }
    $script = Join-Path $WorkDir ("diskpart-{0}.txt" -f [guid]::NewGuid().ToString('N'))
    @("select vdisk file=`"$Path`"", 'attach vdisk readonly', 'compact vdisk', 'detach vdisk') |
        Set-Content -LiteralPath $script -Encoding ASCII
    $out = & diskpart.exe /s $script 2>&1 | Out-String
    $code = $LASTEXITCODE
    Remove-Item -LiteralPath $script -ErrorAction SilentlyContinue
    if ($code -ne 0) {
        # Never leave the disk attached.
        @("select vdisk file=`"$Path`"", 'detach vdisk') | Set-Content -LiteralPath $script -Encoding ASCII
        & diskpart.exe /s $script 2>&1 | Out-Null
        Remove-Item -LiteralPath $script -ErrorAction SilentlyContinue
    }
    $detail = (($out.Trim() -split "`n") | Select-Object -Last 1).Trim()
    if ($err) { $detail = "Optimize-VHD failed ($err); diskpart: $detail" }
    return [pscustomobject]@{ Ok = ($code -eq 0); Tool = 'diskpart'; Detail = $detail }
}

Export-ModuleMember -Function *
