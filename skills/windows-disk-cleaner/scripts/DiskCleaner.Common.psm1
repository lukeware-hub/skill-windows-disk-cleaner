#Requires -Version 5.1
<#
.SYNOPSIS
    Shared safety layer for the windows-disk-cleaner skill.

.DESCRIPTION
    Single gatekeeper for every path the skill touches: protection lists, reparse-point
    checks, reserved-name checks and the audit log. Nothing in here bypasses ACLs,
    takes ownership, clears attributes or kills processes.
#>

Set-StrictMode -Version Latest

$script:Sys = $env:SystemRoot.TrimEnd('\')
$script:SysDrive = $env:SystemDrive.TrimEnd('\')
$script:ProgramData = $env:ProgramData.TrimEnd('\')
$script:Cache = $null   # protection lists, built on first use

# ---------------------------------------------------------------- path helpers

function ConvertTo-NormalPath {
    param([Parameter(Mandatory)][string]$Path)
    $full = [System.IO.Path]::GetFullPath($Path)
    if ($full.Length -gt 3) { $full = $full.TrimEnd('\') }
    return $full
}

function Test-PathUnder {
    # True when $Child equals $Parent or lives below it (case-insensitive).
    param([string]$Child, [string]$Parent)
    $c = ConvertTo-NormalPath $Child
    $p = ConvertTo-NormalPath $Parent
    if ($c.Equals($p, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    $prefix = if ($p.EndsWith('\')) { $p } else { "$p\" }
    return $c.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)
}

function Get-UnsafeNamePattern {
    # Names that Win32 path normalization rewrites: reserved device names (NUL, CON, COM1,
    # nul.txt...) resolve to \\.\<device>, and a trailing dot or space is stripped, so "a."
    # would act on "a". Such entries are never touched.
    return '^(CON|PRN|AUX|NUL|COM[0-9¹²³]|LPT[0-9¹²³]|CONIN\$|CONOUT\$)(\s*\..*)?$|[. ]$'
}

function Test-UnsafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    return $Name -match (Get-UnsafeNamePattern)
}

function Test-ReparseInChain {
    # True when the path itself or any existing ancestor is a symlink/junction.
    # Used so a redirected folder can never pull deletion outside its real location.
    # Any reparse point (symlink, junction, cloud placeholder) is treated as unsafe.
    # -StopAt limits the walk up to a folder already verified (cheap per-file check).
    param([Parameter(Mandatory)][string]$Path, [string]$StopAt)
    $current = ConvertTo-NormalPath $Path
    $stop = if ($StopAt) { ConvertTo-NormalPath $StopAt } else { $null }
    while ($current) {
        try {
            $attr = [System.IO.File]::GetAttributes($current)
            if ($attr -band [IO.FileAttributes]::ReparsePoint) { return $true }
        } catch [System.IO.FileNotFoundException], [System.IO.DirectoryNotFoundException] {
            # missing segment: nothing to follow
        } catch {
            return $true   # cannot verify, assume unsafe
        }
        if ($stop -and $current.Equals($stop, [StringComparison]::OrdinalIgnoreCase)) { break }
        $parent = [System.IO.Path]::GetDirectoryName($current)
        if (-not $parent -or $parent -eq $current) { break }
        $current = $parent
    }
    return $false
}

function Get-UserProfiles {
    # Real profile folders only (skips junctions such as "Default User", "All Users").
    $root = Join-Path $script:SysDrive 'Users'
    Get-ChildItem -LiteralPath $root -Directory -Force -ErrorAction SilentlyContinue |
        Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } |
        Where-Object { $_.Name -notin @('Public', 'Default', 'Default User', 'All Users', 'WDAGUtilityAccount') }
}

# ----------------------------------------------------------- protection lists

function Get-CriticalRoots {
    # Never deleted, never recursed into for deletion. Ancestors of these are critical too.
    $roots = @(
        $script:Sys,                                         # whole Windows dir (allowlist below)
        "$script:SysDrive\Program Files",
        "$script:SysDrive\Program Files (x86)",
        "$script:SysDrive\ProgramData\Microsoft",            # crypto keys, Defender, etc. (allowlist below)
        "$script:SysDrive\System Volume Information",
        "$script:SysDrive\Recovery",
        "$script:SysDrive\`$WinREAgent",
        "$script:SysDrive\`$Recycle.Bin",                    # native Clear-RecycleBin only
        "$script:SysDrive\Windows.old",                      # native Storage Sense / cleanmgr only
        "$script:SysDrive\Boot",
        "$script:SysDrive\EFI",
        "$script:SysDrive\Config.Msi",
        "$script:SysDrive\pagefile.sys",
        "$script:SysDrive\hiberfil.sys",
        "$script:SysDrive\swapfile.sys",
        "$script:SysDrive\DumpStack.log",
        "$script:SysDrive\DumpStack.log.tmp",
        "$script:SysDrive\bootmgr",
        "$script:SysDrive\BOOTNT",
        "$script:SysDrive\BOOTSECT.BAK"
    )
    foreach ($p in Get-UserProfiles) {
        $u = $p.FullName
        $roots += @(
            "$u\NTUSER.DAT", "$u\ntuser.dat.LOG1", "$u\ntuser.dat.LOG2", "$u\ntuser.ini",
            "$u\AppData\Local\Microsoft\Windows\UsrClass.dat",
            "$u\AppData\Local\Microsoft\Credentials",
            "$u\AppData\Roaming\Microsoft\Credentials",
            "$u\AppData\Roaming\Microsoft\Protect",
            "$u\AppData\Roaming\Microsoft\SystemCertificates",
            "$u\AppData\Roaming\Microsoft\Crypto",
            "$u\AppData\Local\Microsoft\Vault",
            "$u\AppData\Local\Microsoft\Windows\WebCache",
            "$u\AppData\Local\Packages",                         # UWP app state
            "$u\.ssh", "$u\.gnupg", "$u\.aws", "$u\.azure", "$u\.kube", "$u\.docker"
        )
    }
    return $roots
}

function Get-DeletionAllowlist {
    # The ONLY places under a critical root where file deletion may happen.
    return @(
        "$script:Sys\Temp",
        "$script:Sys\SoftwareDistribution\Download",
        "$script:Sys\Minidump",
        "$script:Sys\LiveKernelReports",
        "$script:Sys\MEMORY.DMP",
        "$script:Sys\Logs\CBS",
        "$script:Sys\Logs\DISM",
        "$script:ProgramData\Microsoft\Windows\WER\ReportArchive",
        "$script:ProgramData\Microsoft\Windows\WER\ReportQueue",
        "$script:ProgramData\Microsoft\Windows\WER\Temp"
    )
}

function Get-PersonalRoots {
    # User data. Never classified Safe; built-in targets never point here.
    $list = @()
    foreach ($p in Get-UserProfiles) {
        $u = $p.FullName
        $list += $u
        $list += @('Desktop', 'Documents', 'Downloads', 'Pictures', 'Videos', 'Music',
                   'Favorites', 'Contacts', 'Saved Games', 'Searches', 'Links', 'source', 'repos') |
            ForEach-Object { Join-Path $u $_ }
        $list += Get-ChildItem -LiteralPath $u -Directory -Force -Filter 'OneDrive*' -ErrorAction SilentlyContinue |
            ForEach-Object FullName
    }
    return $list
}

function Get-PathProtection {
    <#
    Returns @{ Level = 'Critical'|'Personal'|'None'; Reason = '...' } for a path.
    Critical: under a critical root (and not in the allowlist), or an ancestor of one.
    Personal: inside a user data folder.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $p = ConvertTo-NormalPath $Path

    if ($p.Length -le 3) { return @{ Level = 'Critical'; Reason = 'Drive root' } }

    if (-not $script:Cache) {
        $script:Cache = @{
            Critical  = @(Get-CriticalRoots)
            Allowlist = @(Get-DeletionAllowlist)
            Personal  = @(Get-PersonalRoots)
        }
    }

    $allowed = $false
    foreach ($a in $script:Cache.Allowlist) { if (Test-PathUnder $p $a) { $allowed = $true; break } }

    foreach ($c in $script:Cache.Critical) {
        if (Test-PathUnder $p $c) {
            if ($allowed) { break }
            return @{ Level = 'Critical'; Reason = "Inside protected location: $c" }
        }
        if (Test-PathUnder $c $p) {
            return @{ Level = 'Critical'; Reason = "Contains protected location: $c" }
        }
    }
    foreach ($u in $script:Cache.Personal) {
        if ((Test-PathUnder $u $p) -and -not (ConvertTo-NormalPath $u).Equals($p, [StringComparison]::OrdinalIgnoreCase)) {
            return @{ Level = 'Critical'; Reason = "Contains user data folder: $u" }
        }
    }
    foreach ($u in $script:Cache.Personal) {
        if ((Test-PathUnder $p $u) -and -not (Test-PathUnder $p "$u\AppData")) {
            return @{ Level = 'Personal'; Reason = "User data folder: $u" }
        }
    }
    return @{ Level = 'None'; Reason = '' }
}

# ------------------------------------------------------------ safe enumeration

function Get-SafeFiles {
    <#
    Walks $Root without ever following symlinks/junctions.
    Emits PSCustomObject { Path; Size; LastWrite; Attributes } for files that match
    $Include (wildcards on file name) and are older than $MinAgeHours.
    Skipped items are reported through the $Skipped list (path + reason).
    #>
    param(
        [Parameter(Mandatory)][string]$Root,
        [string[]]$Include = @('*'),
        [double]$MinAgeHours = 0,
        [switch]$NoRecurse,
        [System.Collections.Generic.List[object]]$Skipped
    )
    $cutoff = (Get-Date).AddHours(-$MinAgeHours)
    $rootInfo = [System.IO.DirectoryInfo]::new($Root)
    if (-not $rootInfo.Exists) { return }
    if ($rootInfo.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $Root; Reason = 'Root is a symlink/junction' }) }
        return
    }
    $stack = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $stack.Push($rootInfo)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try {
            $entries = $dir.EnumerateFileSystemInfos('*', [System.IO.SearchOption]::TopDirectoryOnly)
            foreach ($e in $entries) {
                if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                    if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $e.FullName; Reason = 'Symlink/junction not followed' }) }
                    continue
                }
                if (Test-UnsafeFileName $e.Name) {
                    if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $e.FullName; Reason = 'Reserved device name or trailing dot/space (not handled)' }) }
                    continue
                }
                if ($e -is [System.IO.DirectoryInfo]) {
                    if (-not $NoRecurse) { $stack.Push($e) }
                    continue
                }
                $match = $false
                foreach ($pat in $Include) { if ($e.Name -like $pat) { $match = $true; break } }
                if (-not $match) { continue }
                if ($e.LastWriteTime -gt $cutoff) {
                    if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $e.FullName; Reason = "Newer than $MinAgeHours h" }) }
                    continue
                }
                [pscustomobject]@{
                    Path       = $e.FullName
                    Size       = [int64]$e.Length
                    LastWrite  = $e.LastWriteTime
                    Attributes = $e.Attributes
                }
            }
        } catch {
            if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $dir.FullName; Reason = "Not readable: $($_.Exception.GetType().Name)" }) }
        }
    }
}

function Get-TargetFiles {
    # Same as Get-SafeFiles but also accepts a single file as the target.
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$Include = @('*'),
        [double]$MinAgeHours = 0,
        [switch]$NoRecurse,
        [System.Collections.Generic.List[object]]$Skipped
    )
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $f = [System.IO.FileInfo]::new($Path)
        if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $Path; Reason = 'Symlink not followed' }) }
            return
        }
        if ($f.LastWriteTime -gt (Get-Date).AddHours(-$MinAgeHours)) {
            if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $Path; Reason = "Newer than $MinAgeHours h" }) }
            return
        }
        return [pscustomobject]@{ Path = $f.FullName; Size = [int64]$f.Length; LastWrite = $f.LastWriteTime; Attributes = $f.Attributes }
    }
    Get-SafeFiles -Root $Path -Include $Include -MinAgeHours $MinAgeHours -NoRecurse:$NoRecurse -Skipped $Skipped
}

function Measure-Tree {
    # Read-only size of a folder (no filters), never following reparse points.
    param([Parameter(Mandatory)][string]$Root)
    $sum = [int64]0; $count = 0
    foreach ($f in Get-SafeFiles -Root $Root) { $sum += $f.Size; $count++ }
    return [pscustomobject]@{ Bytes = $sum; Files = $count }
}

# ------------------------------------------------------------------- reporting

function Format-Bytes {
    param([double]$Bytes)
    if ($Bytes -ge 1TB) { return '{0:N2} TB' -f ($Bytes / 1TB) }
    if ($Bytes -ge 1GB) { return '{0:N2} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} MB' -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return '{0:N0} KB' -f ($Bytes / 1KB) }
    return "$([int64]$Bytes) B"
}

function Get-FixedDisks {
    Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
        [pscustomobject]@{
            Drive      = $_.DeviceID
            Label      = $_.VolumeName
            FileSystem = $_.FileSystem
            SizeBytes  = [int64]$_.Size
            FreeBytes  = [int64]$_.FreeSpace
            FreePct    = if ($_.Size) { [math]::Round(100 * $_.FreeSpace / $_.Size, 1) } else { 0 }
        }
    }
}

function Get-DataRoot {
    $root = Join-Path $env:LOCALAPPDATA 'WindowsDiskCleaner'
    if (-not (Test-Path -LiteralPath $root)) { New-Item -ItemType Directory -Path $root | Out-Null }
    return $root
}

function New-AuditLog {
    # CSV audit log: Timestamp,Phase,TargetId,Path,SizeBytes,Risk,Action,Result,Reason
    param([Parameter(Mandatory)][string]$Path)
    $w = [System.IO.StreamWriter]::new($Path, $true, [System.Text.UTF8Encoding]::new($false))
    if ((Get-Item -LiteralPath $Path).Length -eq 0) {
        $w.WriteLine('Timestamp,Phase,TargetId,Path,SizeBytes,Risk,Action,Result,Reason')
    }
    $w.AutoFlush = $true
    return $w
}

function Write-AuditLog {
    param(
        [Parameter(Mandatory)][System.IO.StreamWriter]$Writer,
        [string]$Phase, [string]$TargetId, [string]$Path, [int64]$SizeBytes,
        [string]$Risk, [string]$Action, [string]$Result, [string]$Reason
    )
    $esc = { param($s) '"' + ([string]$s).Replace('"', '""') + '"' }
    $line = @(
        (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss.fffK'), $Phase, $TargetId, (& $esc $Path),
        $SizeBytes, $Risk, $Action, $Result, (& $esc $Reason)
    ) -join ','
    $Writer.WriteLine($line)
}

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$id).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

Export-ModuleMember -Function *
