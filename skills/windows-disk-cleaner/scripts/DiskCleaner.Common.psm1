#Requires -Version 5.1
<#
.SYNOPSIS
    Shared safety layer for the windows-disk-cleaner skill.

.DESCRIPTION
    Single gatekeeper for every path the skill touches: protection lists, reparse-point
    checks, reserved-name checks and the audit log. Nothing in here bypasses ACLs,
    takes ownership or kills processes. Attributes are never changed, with one narrow
    exception in the deletion work unit: a ReadOnly (not System) file under the '.git'
    folder of an approved custom git repo root gets ReadOnly cleared right before it is
    deleted, and that is logged as 'ClearReadOnly'.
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

function Get-StorePackageDenyList {
    # System Store packages whose state is never touched (kept under the critical Packages root).
    return @(
        'Microsoft.AAD.BrokerPlugin_*', 'Microsoft.Windows.ShellExperienceHost_*',
        'Microsoft.Windows.StartMenuExperienceHost_*', 'Microsoft.Windows.CloudExperienceHost_*',
        'Microsoft.WindowsStore_*', 'Microsoft.StorePurchaseApp_*', 'MicrosoftWindows.Client.*',
        'Microsoft.Windows.Search_*', 'Microsoft.LockApp_*', 'Microsoft.AccountsControl_*',
        'Microsoft.Windows.ContentDeliveryManager_*', 'windows.immersivecontrolpanel_*',
        'Microsoft.Windows.SecHealthUI_*', 'Microsoft.SecHealthUI_*', 'Microsoft.Windows.Apprep.ChxApp_*'
    )
}

function New-AllowEntry {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$Include = @('*'), [string[]]$Exclude = @(), [double]$MinAgeHours = 0,
        [bool]$NoRecurse = $false, [string[]]$DenySegment = @(),
        # KeepDirs: only files may go; folders (app-created, such as INetCache buckets) are never removed.
        [bool]$KeepDirs = $false
    )
    return [pscustomobject]@{
        Path = $Path; Include = @($Include); Exclude = @($Exclude); MinAgeHours = $MinAgeHours
        NoRecurse = $NoRecurse; DenySegment = @($DenySegment); KeepDirs = $KeepDirs
    }
}

function Test-AllowEntryMatch {
    # True when $Path equals or lives under the entry path. A '*' segment in the entry matches
    # exactly one path segment (never a prefix) and only when that segment matches no DenySegment.
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)]$Entry)
    $pathSeg = @((ConvertTo-NormalPath $Path).Split([char]92) | Where-Object { $_ -ne '' })
    $entrySeg = @((ConvertTo-NormalPath $Entry.Path).Split([char]92) | Where-Object { $_ -ne '' })
    if ($pathSeg.Count -lt $entrySeg.Count) { return $false }
    $deny = @($Entry.DenySegment)
    for ($i = 0; $i -lt $entrySeg.Count; $i++) {
        if ($entrySeg[$i] -eq '*') {
            foreach ($d in $deny) { if ($pathSeg[$i] -like $d) { return $false } }
        } elseif (-not $pathSeg[$i].Equals($entrySeg[$i], [StringComparison]::OrdinalIgnoreCase)) {
            return $false
        }
    }
    return $true
}

function Get-DeletionAllowlist {
    # The ONLY places under a critical root where file deletion may happen, each with the
    # restriction the per-file gate enforces (Include/Exclude on file name, minimum age, depth).
    $list = @(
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
    ) | ForEach-Object { New-AllowEntry -Path $_ }

    foreach ($t in @("$script:Sys\ServiceProfiles\LocalService\AppData\Local\Temp",
                     "$script:Sys\ServiceProfiles\NetworkService\AppData\Local\Temp",
                     "$script:Sys\System32\config\systemprofile\AppData\Local\Temp")) {
        $list += New-AllowEntry -Path $t -MinAgeHours 24
    }
    foreach ($sub in @('WindowsUpdate', 'MoSetup', 'NetSetup', 'SIH', 'waasmedic', 'DPX', 'WinREAgent', 'PITR', 'SetupDiag')) {
        $list += New-AllowEntry -Path "$script:Sys\Logs\$sub" -Include @('*.log', '*.etl', '*.txt', '*.cab') -MinAgeHours 720
    }
    $list += New-AllowEntry -Path "$script:Sys\Panther" -Include @('*.log', '*.etl', '*.txt') -Exclude @('*.xml') -MinAgeHours 720
    $list += New-AllowEntry -Path "$script:Sys\INF" -Include @('setupapi.*.log') `
        -Exclude @('setupapi.dev.log', 'setupapi.app.log', 'setupapi.setup.log', 'setupapi.offline.log') `
        -MinAgeHours 720 -NoRecurse $true
    $list += New-AllowEntry -Path "$script:Sys\Debug" -Include @('*.log', '*.bak') -MinAgeHours 720 -NoRecurse $true

    foreach ($p in Get-UserProfiles) {
        foreach ($sub in @('AC\INetCache', 'AC\Temp', 'TempState')) {
            $list += New-AllowEntry -Path "$($p.FullName)\AppData\Local\Packages\*\$sub" -MinAgeHours 24 `
                -DenySegment @(Get-StorePackageDenyList) -KeepDirs $true
        }
    }
    return $list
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
    Returns @{ Level = 'Critical'|'Personal'|'None'; Reason = '...'; Restriction = <entry>|$null } for a path.
    Restriction is the matched allowlist entry (Include/Exclude/MinAgeHours/NoRecurse) when Level is None.
    Critical: under a critical root (and not in the allowlist), or an ancestor of one.
    Personal: inside a user data folder.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $p = ConvertTo-NormalPath $Path

    if ($p.Length -le 3) { return @{ Level = 'Critical'; Reason = 'Drive root'; Restriction = $null } }

    if (-not $script:Cache) {
        $script:Cache = @{
            Critical  = @(Get-CriticalRoots)
            Allowlist = @(Get-DeletionAllowlist)
            Personal  = @(Get-PersonalRoots)
        }
    }

    $allowed = $false
    $restriction = $null
    foreach ($a in $script:Cache.Allowlist) { if (Test-AllowEntryMatch -Path $p -Entry $a) { $allowed = $true; $restriction = $a; break } }
    if ($allowed -and $restriction.NoRecurse) {
        # A no-recurse entry covers its own folder and the files directly in it, never a sub-folder.
        $depth = @($p.Split([char]92) | Where-Object { $_ -ne '' }).Count
        $entryDepth = @((ConvertTo-NormalPath $restriction.Path).Split([char]92) | Where-Object { $_ -ne '' }).Count
        if ($depth -gt $entryDepth + 1 -or ($depth -eq $entryDepth + 1 -and (Test-Path -LiteralPath $p -PathType Container))) {
            $allowed = $false; $restriction = $null
        }
    }

    foreach ($c in $script:Cache.Critical) {
        if (Test-PathUnder $p $c) {
            if ($allowed) { break }
            return @{ Level = 'Critical'; Reason = "Inside protected location: $c"; Restriction = $null }
        }
        if (Test-PathUnder $c $p) {
            return @{ Level = 'Critical'; Reason = "Contains protected location: $c"; Restriction = $null }
        }
    }
    foreach ($u in $script:Cache.Personal) {
        if ((Test-PathUnder $u $p) -and -not (ConvertTo-NormalPath $u).Equals($p, [StringComparison]::OrdinalIgnoreCase)) {
            return @{ Level = 'Critical'; Reason = "Contains user data folder: $u"; Restriction = $null }
        }
    }
    foreach ($u in $script:Cache.Personal) {
        if ((Test-PathUnder $p $u) -and -not (Test-PathUnder $p "$u\AppData")) {
            return @{ Level = 'Personal'; Reason = "User data folder: $u"; Restriction = $null }
        }
    }
    return @{ Level = 'None'; Reason = ''; Restriction = $restriction }
}

function Merge-AllowRestriction {
    <#
    Tightens a Files item with the allowlist entry its path matched (Get-PathProtection .Restriction).
    Returns @{ Include; RequireInclude; Exclude; MinAgeHours; NoRecurse }:
      Include        unchanged (the item's own patterns).
      RequireInclude the entry's Include, or @() when it is '*' or there is no restriction. A file
                     must match Include AND (RequireInclude empty OR any RequireInclude pattern).
      Exclude        union of both. MinAgeHours: the larger. NoRecurse: either one.
    #>
    param(
        [string[]]$Include = @('*'), [string[]]$Exclude = @(), [double]$MinAgeHours = 0,
        [bool]$NoRecurse = $false, $Restriction
    )
    [string[]]$req = @()
    [string[]]$ex = @($Exclude | Where-Object { $_ })
    $age = $MinAgeHours
    $noRec = $NoRecurse
    if ($null -ne $Restriction) {
        $rInc = @($Restriction.Include | Where-Object { $_ })
        if ($rInc.Count -and -not ($rInc.Count -eq 1 -and $rInc[0] -eq '*')) { $req = [string[]]$rInc }
        $ex = [string[]]@(@($ex) + @($Restriction.Exclude | Where-Object { $_ }) | Select-Object -Unique)
        if ([double]$Restriction.MinAgeHours -gt $age) { $age = [double]$Restriction.MinAgeHours }
        $noRec = $noRec -or [bool]$Restriction.NoRecurse
    }
    return @{ Include = [string[]]@($Include); RequireInclude = $req; Exclude = $ex; MinAgeHours = $age; NoRecurse = $noRec }
}

function Reset-ProtectionCache {
    # Drops the cached protection lists (tests and long sessions where profiles change).
    $script:Cache = $null
}

function Test-IsPersonalRoot {
    # True when $Path IS a user data root (profile folder, Desktop, Documents, ...), not just inside one.
    param([Parameter(Mandatory)][string]$Path)
    $p = ConvertTo-NormalPath $Path
    foreach ($u in Get-PersonalRoots) {
        if ((ConvertTo-NormalPath $u).Equals($p, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

# --------------------------------------------------------- profile root files
# The profile root (C:\Users\<u>) is a personal root and contains protected folders, so
# Get-PathProtection blocks every Files target there. Two built-in targets may still clean
# loose files directly in it, and only through this narrow gate: the target must be the exact
# root of a real profile, must not recurse, and every file name goes through the keep-list.

function Get-ProfileRootKeepList {
    # File names at the profile root that are never matched, whatever the target's patterns say.
    return @('.claude.json', '.claude.json.backup', '.gitconfig', '.gitconfig.*', '.npmrc', '.wslconfig',
             '.bash_history', '.python_history', '.node_repl_history', '.lesshst', '.viminfo',
             '.git-for-windows-updater', 'skills-lock.json', 'AGENTS.md', 'CLAUDE.md', '*.md', '*.patch',
             '*.diff', 'NTUSER*', 'ntuser*', 'desktop.ini')
}

function Test-ProfileRootKeep {
    param([Parameter(Mandatory)][string]$Name)
    foreach ($pat in Get-ProfileRootKeepList) { if ($Name -like $pat) { return $true } }
    return $false
}

function Test-ProfileRootFilesTarget {
    # True only for the exact root folder of a real user profile, walked without recursion.
    param([Parameter(Mandatory)][string]$Path, [bool]$NoRecurse)
    if (-not $NoRecurse) { return $false }
    $p = ConvertTo-NormalPath $Path
    foreach ($u in Get-UserProfiles) {
        if ((ConvertTo-NormalPath $u.FullName).Equals($p, [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

# ------------------------------------------------------------ safe enumeration

function Get-SafeFiles {
    <#
    Walks $Root without ever following symlinks/junctions.
    Emits PSCustomObject { Path; Size; LastWrite; Attributes } for files that match
    $Include (wildcards on file name) and, when given, any $RequireInclude pattern (allowlist
    restriction), match no $Exclude pattern and are older than $MinAgeHours.
    Skipped items are reported through the $Skipped list (path + reason + size).
      -SkipAttributeProtected  skip ReadOnly/System files exactly like the cleanup does, so an
                               estimate never counts what the cleanup will not delete.
      -ReadOnlyAllowedUnder    folders whose ReadOnly (not System) files still count, because the
                               cleanup may clear ReadOnly there (the .git folders of an approved
                               repo and of the repos nested in it).
      -SkipHiddenSystem        silently ignore files that are both Hidden and System.
      -ExcludeDirs             folders that are never walked (e.g. the current run's folder).
    #>
    param(
        [Parameter(Mandatory)][string]$Root,
        [string[]]$Include = @('*'),
        [string[]]$RequireInclude = @(),
        [string[]]$Exclude = @(),
        [double]$MinAgeHours = 0,
        [switch]$NoRecurse,
        [switch]$SkipAttributeProtected,
        [string[]]$ReadOnlyAllowedUnder = @(),
        [switch]$SkipHiddenSystem,
        [string[]]$ExcludeDirs = @(),
        [System.Collections.Generic.List[object]]$Skipped
    )
    $cutoff = (Get-Date).AddHours(-$MinAgeHours)
    $ic = [StringComparison]::OrdinalIgnoreCase
    $roSys = [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::System
    $hidSys = [IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System
    $roPrefixes = @($ReadOnlyAllowedUnder | Where-Object { $_ } | ForEach-Object { (ConvertTo-NormalPath $_) + '\' })
    $exDirs = @($ExcludeDirs | Where-Object { $_ } | ForEach-Object { ConvertTo-NormalPath $_ })
    $exclude = @($Exclude | Where-Object { $_ })
    $require = @($RequireInclude | Where-Object { $_ })
    $rootInfo = [System.IO.DirectoryInfo]::new($Root)
    if (-not $rootInfo.Exists) { return }
    if ($rootInfo.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $Root; Reason = 'Root is a symlink/junction'; Size = [int64]0 }) }
        return
    }
    if ($exDirs -contains $rootInfo.FullName.TrimEnd('\')) { return }
    $stack = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $stack.Push($rootInfo)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        try {
            $entries = $dir.EnumerateFileSystemInfos('*', [System.IO.SearchOption]::TopDirectoryOnly)
            foreach ($e in $entries) {
                if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) {
                    if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $e.FullName; Reason = 'Symlink/junction not followed'; Size = [int64]0 }) }
                    continue
                }
                if (Test-UnsafeFileName $e.Name) {
                    if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $e.FullName; Reason = 'Reserved device name or trailing dot/space (not handled)'; Size = [int64]0 }) }
                    continue
                }
                if ($e -is [System.IO.DirectoryInfo]) {
                    if ($NoRecurse) { continue }
                    if ($exDirs.Count -and $exDirs -contains $e.FullName) {
                        if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $e.FullName; Reason = 'Excluded folder (current run)'; Size = [int64]0 }) }
                        continue
                    }
                    $stack.Push($e)
                    continue
                }
                $match = $false
                foreach ($pat in $Include) { if ($e.Name -like $pat) { $match = $true; break } }
                if (-not $match) { continue }
                if ($require.Count) {
                    $match = $false
                    foreach ($pat in $require) { if ($e.Name -like $pat) { $match = $true; break } }
                    if (-not $match) { continue }
                }
                $excluded = $false
                foreach ($pat in $exclude) { if ($e.Name -like $pat) { $excluded = $true; break } }
                if ($excluded) { continue }
                if ($SkipHiddenSystem -and (($e.Attributes -band $hidSys) -eq $hidSys)) { continue }
                if ($e.LastWriteTime -gt $cutoff) {
                    if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $e.FullName; Reason = "Newer than $MinAgeHours h"; Size = [int64]$e.Length }) }
                    continue
                }
                if ($SkipAttributeProtected -and ($e.Attributes -band $roSys)) {
                    $allowed = $false
                    if (-not ($e.Attributes -band [IO.FileAttributes]::System)) {
                        foreach ($rp in $roPrefixes) { if ($e.FullName.StartsWith($rp, $ic)) { $allowed = $true; break } }
                    }
                    if (-not $allowed) {
                        if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $e.FullName; Reason = 'Read-only/system attribute (not altered)'; Size = [int64]$e.Length }) }
                        continue
                    }
                }
                [pscustomobject]@{
                    Path       = $e.FullName
                    Size       = [int64]$e.Length
                    LastWrite  = $e.LastWriteTime
                    Attributes = $e.Attributes
                }
            }
        } catch {
            if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $dir.FullName; Reason = "Not readable: $($_.Exception.GetType().Name)"; Size = [int64]0 }) }
        }
    }
}

function Get-TargetFiles {
    # Same as Get-SafeFiles but also accepts a single file as the target.
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$Include = @('*'),
        [string[]]$RequireInclude = @(),
        [string[]]$Exclude = @(),
        [double]$MinAgeHours = 0,
        [switch]$NoRecurse,
        [switch]$SkipAttributeProtected,
        [string[]]$ReadOnlyAllowedUnder = @(),
        [switch]$SkipHiddenSystem,
        [string[]]$ExcludeDirs = @(),
        [System.Collections.Generic.List[object]]$Skipped
    )
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        $f = [System.IO.FileInfo]::new($Path)
        if ($f.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $Path; Reason = 'Symlink not followed'; Size = [int64]0 }) }
            return
        }
        $require = @($RequireInclude | Where-Object { $_ })
        if ($require.Count -and -not @($require | Where-Object { $f.Name -like $_ }).Count) { return }
        if (@($Exclude | Where-Object { $_ -and $f.Name -like $_ }).Count) { return }
        if ($f.LastWriteTime -gt (Get-Date).AddHours(-$MinAgeHours)) {
            if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $Path; Reason = "Newer than $MinAgeHours h"; Size = [int64]$f.Length }) }
            return
        }
        if ($SkipAttributeProtected -and ($f.Attributes -band ([IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::System))) {
            if ($null -ne $Skipped) { $Skipped.Add([pscustomobject]@{ Path = $Path; Reason = 'Read-only/system attribute (not altered)'; Size = [int64]$f.Length }) }
            return
        }
        return [pscustomobject]@{ Path = $f.FullName; Size = [int64]$f.Length; LastWrite = $f.LastWriteTime; Attributes = $f.Attributes }
    }
    Get-SafeFiles -Root $Path -Include $Include -RequireInclude $RequireInclude -Exclude $Exclude -MinAgeHours $MinAgeHours -NoRecurse:$NoRecurse `
        -SkipAttributeProtected:$SkipAttributeProtected -ReadOnlyAllowedUnder $ReadOnlyAllowedUnder `
        -SkipHiddenSystem:$SkipHiddenSystem -ExcludeDirs $ExcludeDirs -Skipped $Skipped
}

function Measure-Tree {
    # Read-only size of a folder (no filters), never following reparse points.
    param([Parameter(Mandatory)][string]$Root)
    $sum = [int64]0; $count = 0
    foreach ($f in Get-SafeFiles -Root $Root) { $sum += $f.Size; $count++ }
    return [pscustomobject]@{ Bytes = $sum; Files = $count }
}

function Measure-FolderSize {
    # Fast read-only size of a folder, for info-only reporting. Reparse points are skipped (never
    # followed) and unreadable folders are ignored. Falls back to Measure-Tree on .NET Framework.
    param([Parameter(Mandatory)][string]$Root)
    if (-not ('System.IO.EnumerationOptions' -as [type])) { return Measure-Tree $Root }
    $o = [System.IO.EnumerationOptions]::new()
    $o.RecurseSubdirectories = $true
    $o.IgnoreInaccessible = $true
    $o.AttributesToSkip = [IO.FileAttributes]::ReparsePoint
    $sum = [int64]0; $count = 0
    try {
        foreach ($f in [IO.DirectoryInfo]::new($Root).EnumerateFiles('*', $o)) { $sum += $f.Length; $count++ }
    } catch { }
    return [pscustomobject]@{ Bytes = $sum; Files = $count }
}

function Measure-Target {
    <#
    Read-only measurement of what the cleanup would delete for a Files item. Same filters and
    the same ReadOnly/System rule as the deletion work unit, so the estimate matches the result.
      -Insight     adds the top 5 immediate sub-folders by total size (every file, deletable or
                   not; "(loose files)" = files directly in the root) and the files kept because
                   they are newer than the age cutoff. Same walk, no extra disk pass.
      -ListFiles N keeps the N largest matched files (name + size).
    #>
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$Include = @('*'),
        [string[]]$RequireInclude = @(),
        [string[]]$Exclude = @(),
        [double]$MinAgeHours = 0,
        [bool]$NoRecurse,
        [string[]]$ReadOnlyAllowedUnder = @(),
        [string[]]$ExcludeDirs = @(),
        [switch]$SkipHiddenSystem,
        [switch]$Insight,
        [int]$ListFiles = 0
    )
    $skipped = [System.Collections.Generic.List[object]]::new()
    $bytes = [int64]0; $count = 0
    $byChild = @{}
    $prefix = (ConvertTo-NormalPath $Path).TrimEnd('\') + '\'
    $ic = [StringComparison]::OrdinalIgnoreCase
    $listed = [System.Collections.Generic.List[object]]::new()
    $files = Get-TargetFiles -Path $Path -Include $Include -RequireInclude $RequireInclude -Exclude $Exclude -MinAgeHours $MinAgeHours -NoRecurse:$NoRecurse `
        -SkipAttributeProtected -ReadOnlyAllowedUnder $ReadOnlyAllowedUnder -SkipHiddenSystem:$SkipHiddenSystem `
        -ExcludeDirs $ExcludeDirs -Skipped $skipped
    foreach ($f in $files) {
        $bytes += $f.Size; $count++
        if ($Insight -and $f.Path.StartsWith($prefix, $ic)) {
            $rel = $f.Path.Substring($prefix.Length); $i = $rel.IndexOf('\')
            $k = if ($i -lt 0) { '(loose files)' } else { $rel.Substring(0, $i) }
            $byChild[$k] = [int64]$byChild[$k] + $f.Size
        }
        if ($ListFiles -gt 0) { $listed.Add([pscustomobject]@{ Name = [IO.Path]::GetFileName($f.Path); Size = $f.Size }) }
    }
    $newerFiles = 0; $newerBytes = [int64]0
    foreach ($s in $skipped) {
        if ($s.Reason -like 'Newer than*') { $newerFiles++; $newerBytes += $s.Size }
        if ($Insight -and $s.Size -gt 0 -and $s.Path.StartsWith($prefix, $ic)) {
            $rel = $s.Path.Substring($prefix.Length); $i = $rel.IndexOf('\')
            $k = if ($i -lt 0) { '(loose files)' } else { $rel.Substring(0, $i) }
            $byChild[$k] = [int64]$byChild[$k] + $s.Size
        }
    }
    $reasons = $skipped | Group-Object Reason | ForEach-Object { "$($_.Count)x $($_.Name)" }
    $top = @($byChild.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 5 |
        ForEach-Object { [pscustomobject]@{ Name = $_.Key; Bytes = [int64]$_.Value } })
    return [pscustomobject]@{
        Bytes = $bytes; Files = $count; Skipped = $skipped.Count; SkipSummary = ($reasons -join '; ')
        NewerFiles = $newerFiles; NewerBytes = $newerBytes; TopFolders = $top
        TopFiles = @($listed | Sort-Object Size -Descending | Select-Object -First $ListFiles)
    }
}

function Format-TargetInsight {
    # One-line "which app fills this folder" summary from Measure-Target -Insight.
    param([Parameter(Mandatory)]$Measure, [double]$MinAgeHours)
    $parts = @()
    if ($Measure.TopFolders) {
        $parts += 'Top sub-folders: ' + (($Measure.TopFolders | ForEach-Object { "$($_.Name) $(Format-Bytes $_.Bytes)" }) -join ', ') + '.'
    }
    if ($Measure.NewerFiles) {
        $parts += ('Newer than {0} h (kept): {1:N0} files, {2} - an app is still writing here.' -f $MinAgeHours, $Measure.NewerFiles, (Format-Bytes $Measure.NewerBytes))
    }
    return ($parts -join ' ')
}

# ------------------------------------------------------------------------- git

function Invoke-GitRead {
    # Read-only git call against one folder. Repository discovery cannot climb above $Repo
    # (GIT_CEILING_DIRECTORIES), optional locks are off so 'status' never rewrites the index,
    # and git never prompts. Returns @{ Code; Out (stdout lines); Err (stderr lines) } - stderr is kept
    # apart so warnings (e.g. line-ending notices) never count as 'status' lines. Output is read as
    # UTF-8 with paths unquoted, so non-ASCII paths compare correctly. -NoCeiling lets git climb to
    # an enclosing repository (used only to find one).
    param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string[]]$GitArgs, [switch]$NoCeiling)
    $ErrorActionPreference = 'Continue'
    $vars = @{ GIT_OPTIONAL_LOCKS = '0'; GIT_TERMINAL_PROMPT = '0'
               GIT_CEILING_DIRECTORIES = $(if ($NoCeiling) { $null } else { Split-Path -Parent $Repo }) }
    $saved = @{}
    foreach ($k in $vars.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        [Environment]::SetEnvironmentVariable($k, $vars[$k], 'Process')
    }
    $savedEnc = [Console]::OutputEncoding
    $out = [System.Collections.Generic.List[string]]::new()
    $err = [System.Collections.Generic.List[string]]::new()
    try {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        & git -C $Repo -c core.quotePath=false @GitArgs 2>&1 | ForEach-Object {
            if ($_ -is [System.Management.Automation.ErrorRecord]) { $err.Add("$_") } elseif ("$_" -ne '') { $out.Add("$_") }
        }
        $code = $LASTEXITCODE
    } finally {
        [Console]::OutputEncoding = $savedEnc
        foreach ($k in $vars.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process') }
        $global:LASTEXITCODE = 0   # git's own code (e.g. 128 outside a repo) is returned as Code, never left for the caller
    }
    return [pscustomobject]@{ Code = $code; Out = @($out); Err = @($err) }
}

# Ignored entries that a build or package install recreates. Any other ignored file or folder
# (.env, local databases, IDE settings, data folders) exists nowhere else and counts as loss.
$script:RegenerableIgnored = @(
    'node_modules', '.venv', 'venv', '__pycache__', '.pytest_cache', '.mypy_cache', '.ruff_cache', '.tox',
    'dist', 'build', 'out', 'target', 'bin', 'obj', '.next', '.nuxt', '.turbo', '.parcel-cache', '.svelte-kit',
    '.gradle', 'coverage', '.nyc_output', '.cache', '.terraform', '*.pyc', '*.pyo', '*.log', '.DS_Store', 'Thumbs.db'
)

function Get-GitStatusSplit {
    # Splits 'git status --porcelain --ignored' lines into changes and ignored entries that would be
    # lost (regenerable ones left out). Optional -Under limits it to a sub-folder of the repo.
    param([Parameter(Mandatory)][string]$Repo, [string]$Under = '', [switch]$NoCeiling)
    # 'matching': list the entry that matches an ignore rule (e.g. 'src/__pycache__/'), never a parent
    # folder just because everything in it is ignored.
    $a = @('status', '--porcelain', '--ignored=matching')
    if ($Under) { $a += @('--', $Under) }
    $st = Invoke-GitRead $Repo $a -NoCeiling:$NoCeiling
    $changes = @($st.Out | Where-Object { -not $_.StartsWith('!! ') })
    $ignored = @($st.Out | Where-Object { $_.StartsWith('!! ') } | ForEach-Object { $_.Substring(3).Trim('"').TrimEnd('/') } |
        Where-Object { $leaf = Split-Path -Leaf $_; -not @($script:RegenerableIgnored | Where-Object { $leaf -like $_ }).Count })
    $err = if ($st.Code -ne 0) { "git status failed ($(@($st.Err) | Select-Object -Last 1))" } else { '' }
    return [pscustomobject]@{ Changes = $changes; Ignored = $ignored; Error = $err }
}

function Format-IgnoredLoss {
    param([string[]]$Ignored)
    $list = (@($Ignored) | Select-Object -First 5) -join ', '
    $more = if ($Ignored.Count -gt 5) { ", +$($Ignored.Count - 5) more" } else { '' }
    return "$($Ignored.Count) git-ignored file(s)/folder(s) that no remote has ($list$more)"
}

function Get-GitInfo {
    <#
    Git state of a folder that holds a '.git' folder (repo) or a '.git' file (worktree or submodule).
    Returns $null when there is no '.git'. Read-only. Risk = 'Loss' when deleting the folder would
    lose work:
      repo / submodule: uncommitted changes, commits on any local branch that no remote has, stash
                        entries, no remote, linked worktrees outside the folder (they would break).
      worktree:         uncommitted changes, or commits reachable only from its detached HEAD. Its
                        branches, commits and stash live in the parent repo, which is kept.
      any kind:         a state git could not read (git missing, error) counts as loss.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $root = ConvertTo-NormalPath $Path
    $dotGit = Join-Path $root '.git'
    $isDir = Test-Path -LiteralPath $dotGit -PathType Container
    $isFile = Test-Path -LiteralPath $dotGit -PathType Leaf
    if (-not $isDir -and -not $isFile) { return $null }
    $ic = [StringComparison]::OrdinalIgnoreCase
    $i = [ordered]@{
        Path = $root; Kind = $(if ($isDir) { 'Repo' } else { 'Worktree' }); ParentRepo = ''; Branch = ''
        Dirty = 0; Ignored = 0; IgnoredList = @(); Unpushed = 0; Stash = 0; Orphan = 0; Remotes = @(); RemoteUrl = ''; LinkedWorktrees = @()
        Error = ''; Risk = 'Loss'; Short = ''; Summary = ''
    }
    $toPath = { param($s) ConvertTo-NormalPath (([string]$s).Trim() -replace '/', '\') }
    if (Test-ReparseInChain $dotGit) {
        $i.Error = 'the .git entry is or goes through a symlink/junction'
    } elseif (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) {
        $i.Error = 'git is not on PATH'
    } else {
        $rp = Invoke-GitRead $root @('rev-parse', '--path-format=absolute', '--show-toplevel', '--git-dir', '--git-common-dir')
        if ($rp.Code -ne 0 -or $rp.Out.Count -lt 3) {
            $i.Error = "git cannot read it ($(@($rp.Err) | Select-Object -Last 1))"
        } elseif (-not (& $toPath $rp.Out[0]).Equals($root, $ic)) {
            $i.Error = "git resolves it to another repository ($(& $toPath $rp.Out[0]))"
        } else {
            $gitDir = & $toPath $rp.Out[1]
            $common = & $toPath $rp.Out[2]
            if ($isFile) {
                if (-not $gitDir.Equals($common, $ic)) {
                    $i.Kind = 'Worktree'
                    $i.ParentRepo = if ((Split-Path -Leaf $common) -eq '.git') { Split-Path -Parent $common } else { $common }
                } else {
                    $i.Kind = 'Submodule'
                }
            }
            $b = Invoke-GitRead $root @('symbolic-ref', '--short', '-q', 'HEAD')
            $i.Branch = if ($b.Code -eq 0 -and $b.Out.Count) { $b.Out[0].Trim() } else { 'detached HEAD' }
            $st = Get-GitStatusSplit -Repo $root
            if ($st.Error) { $i.Error = $st.Error }
            $i.Dirty = $st.Changes.Count
            $i.IgnoredList = $st.Ignored
            $i.Ignored = $st.Ignored.Count
            $up = Invoke-GitRead $root @('rev-list', '--count', '--branches', '--not', '--remotes')
            if ($up.Code -eq 0 -and $up.Out.Count) { $i.Unpushed = [int]$up.Out[0] } elseif (-not $i.Error) { $i.Error = 'git rev-list failed' }
            $rm = Invoke-GitRead $root @('remote')
            $i.Remotes = @($rm.Out | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            if ($i.Remotes.Count) {
                $u = Invoke-GitRead $root @('remote', 'get-url', $i.Remotes[0])
                if ($u.Code -eq 0 -and $u.Out.Count) { $i.RemoteUrl = $u.Out[0].Trim() }
            }
            if ($i.Kind -eq 'Worktree') {
                $o = Invoke-GitRead $root @('rev-list', '--count', 'HEAD', '--not', '--branches', '--remotes')
                if ($o.Code -eq 0 -and $o.Out.Count) { $i.Orphan = [int]$o.Out[0] }
            } else {
                $sl = Invoke-GitRead $root @('stash', 'list')
                if ($sl.Code -eq 0) { $i.Stash = $sl.Out.Count }
                $wl = Invoke-GitRead $root @('worktree', 'list', '--porcelain')
                $i.LinkedWorktrees = @($wl.Out | Where-Object { $_ -like 'worktree *' } |
                    ForEach-Object { & $toPath $_.Substring(9) } |
                    Where-Object { -not (Test-PathUnder $_ $root) -and (Test-Path -LiteralPath $_) })
            }
        }
    }

    $loss = [System.Collections.Generic.List[string]]::new()
    if ($i.Error) {
        $loss.Add("git state could not be checked: $($i.Error); assume unsaved work")
    } else {
        if ($i.Dirty) { $loss.Add("$($i.Dirty) uncommitted change(s)") }
        if ($i.Ignored) { $loss.Add((Format-IgnoredLoss $i.IgnoredList)) }
        if ($i.Kind -eq 'Worktree') {
            if ($i.Orphan) { $loss.Add("$($i.Orphan) commit(s) only on its detached HEAD") }
        } else {
            if ($i.Unpushed) { $loss.Add("$($i.Unpushed) commit(s) on local branches that no remote has") }
            if ($i.Stash) { $loss.Add("$($i.Stash) stash entr$(if ($i.Stash -eq 1) { 'y' } else { 'ies' })") }
            if (-not $i.Remotes.Count) { $loss.Add('no remote') }
            if ($i.LinkedWorktrees.Count) { $loss.Add("$($i.LinkedWorktrees.Count) linked worktree(s) outside this folder would break ($($i.LinkedWorktrees -join ', '))") }
        }
    }
    $i.Risk = if ($loss.Count) { 'Loss' } else { 'None' }
    $i.Short = $loss -join ', '
    $what = switch ($i.Kind) {
        'Worktree'  { "git worktree of $($i.ParentRepo) (branch $($i.Branch))" }
        'Submodule' { "git submodule (branch $($i.Branch))" }
        default     { "git repo (branch $($i.Branch))" }
    }
    $remote = if ($i.Remotes.Count) { "$($i.Remotes[0])$(if ($i.RemoteUrl) { " $($i.RemoteUrl)" })" } else { '' }
    if ($i.Risk -eq 'Loss') {
        $i.Summary = "WORK WILL BE LOST: $what - $($loss -join '; ')."
    } elseif ($i.Kind -eq 'Worktree') {
        $kept = if ($i.Unpushed) { " $($i.Unpushed) commit(s) not pushed yet stay in the parent repo." } else { '' }
        $i.Summary = "$what - clean. Its branches and stash live in the parent repo, which is kept; only this worktree's metadata is removed there after deletion.$kept"
    } else {
        $i.Summary = "$what - clean, every local branch pushed, no stash - recoverable from $remote."
    }
    return [pscustomobject]$i
}

function Find-NestedGitFolders {
    # Every folder below $Path (not $Path itself) that holds a '.git' folder or file, at any depth,
    # including repos nested inside other repos. Never enters '.git' folders, symlinks/junctions or
    # folders with reserved names; unreadable folders are skipped.
    param([Parameter(Mandatory)][string]$Path)
    $found = [System.Collections.Generic.List[string]]::new()
    $stack = [System.Collections.Generic.Stack[string]]::new()
    $stack.Push($Path)
    while ($stack.Count) {
        $dir = $stack.Pop()
        try { $subs = @([IO.DirectoryInfo]::new($dir).EnumerateDirectories()) } catch { continue }
        foreach ($d in $subs) {
            if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($d.Name -eq '.git' -or (Test-UnsafeFileName $d.Name)) { continue }
            if (Test-Path -LiteralPath (Join-Path $d.FullName '.git')) { $found.Add($d.FullName) }
            $stack.Push($d.FullName)
        }
    }
    return @($found | Sort-Object)
}

function Get-EnclosingRepo {
    # Top folder of the git working tree that contains $Path, or '' when there is none.
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Get-Command git -CommandType Application -ErrorAction SilentlyContinue)) { return '' }
    $r = Invoke-GitRead $Path @('rev-parse', '--show-toplevel') -NoCeiling
    if ($r.Code -ne 0 -or -not $r.Out.Count) { return '' }
    return ConvertTo-NormalPath (([string]$r.Out[0]).Trim() -replace '/', '\')
}

function Get-GitSummary {
    <#
    Git view of a custom path. Looks at three things:
      - the path itself when it is a repo / worktree / submodule;
      - otherwise the repo whose working tree contains the path (Kind InsideRepo): only work under
        the path counts (uncommitted changes, ignored files no remote has);
      - every repo/worktree nested below the path, at any depth (Kind Container when the path
        itself is not in git).
    Returns @{ Kind = Repo|Worktree|Submodule|InsideRepo|Container|None; ParentRepo; Risk = None|Loss;
    Note; Children; State }. State is a fingerprint of everything that would be lost: the cleanup
    refuses an item whose State changed since the analysis.
    #>
    param([Parameter(Mandatory)][string]$Path)
    $root = ConvertTo-NormalPath $Path
    $self = Get-GitInfo -Path $root
    $children = @(Find-NestedGitFolders $root | ForEach-Object { Get-GitInfo -Path $_ } | Where-Object { $_ })
    $state = [System.Collections.Generic.List[string]]::new()
    $kind = 'None'; $parent = ''; $risk = 'None'; $selfNote = ''

    if ($self) {
        $kind = $self.Kind; $parent = $self.ParentRepo; $risk = $self.Risk; $selfNote = $self.Summary
        $state.Add("self|$($self.Kind)|$($self.Short)")
    } else {
        $top = Get-EnclosingRepo $root
        if ($top -and -not $top.Equals($root, [StringComparison]::OrdinalIgnoreCase)) {
            $kind = 'InsideRepo'; $parent = $top
            $st = Get-GitStatusSplit -Repo $top -Under $root
            $loss = [System.Collections.Generic.List[string]]::new()
            if ($st.Error) { $loss.Add("git state could not be checked: $($st.Error); assume unsaved work") }
            if ($st.Changes.Count) { $loss.Add("$($st.Changes.Count) uncommitted change(s) under it") }
            if ($st.Ignored.Count) { $loss.Add((Format-IgnoredLoss $st.Ignored)) }
            $state.Add("inside|$top|$($loss -join ', ')")
            if ($loss.Count) {
                $risk = 'Loss'
                $selfNote = "WORK WILL BE LOST: folder inside git repo $top - $($loss -join '; ')."
            } else {
                $selfNote = "Folder inside git repo $top; every file under it is committed (recoverable with git checkout) and no ignored file would be lost."
            }
        }
    }

    $childNote = ''
    if ($children.Count) {
        if ($kind -eq 'None') { $kind = 'Container' }
        $rel = { param($c) $c.Path.Substring($root.Length).TrimStart('\') }
        foreach ($c in $children) { $state.Add("child|$(& $rel $c)|$($c.Kind)|$($c.Short)") }
        $lossy = @($children | Where-Object Risk -eq 'Loss')
        $what = if ($kind -eq 'Container') { 'contains' } else { 'also contains nested' }
        if ($lossy.Count) {
            $risk = 'Loss'
            $list = ($lossy | Select-Object -First 10 | ForEach-Object { "$(& $rel $_) ($($_.Short))" }) -join '; '
            $more = if ($lossy.Count -gt 10) { "; +$($lossy.Count - 10) more" } else { '' }
            $childNote = "WORK WILL BE LOST: $what $($children.Count) git repo(s)/worktree(s); $($lossy.Count) would lose work: $list$more."
        } else {
            $childNote = "$(if ($kind -eq 'Container') { 'Contains' } else { 'Also contains nested' }) $($children.Count) git repo(s)/worktree(s), all clean and pushed."
        }
    }

    # The first sentence is what the cleanup prints as the warning, so a loss always comes first.
    $parts = if ($childNote.StartsWith('WORK WILL BE LOST') -and -not $selfNote.StartsWith('WORK WILL BE LOST')) { @($childNote, $selfNote) } else { @($selfNote, $childNote) }
    $note = (@($parts | Where-Object { $_ }) -join ' ')
    return [pscustomobject]@{ Kind = $kind; ParentRepo = $parent; Risk = $risk; Note = $note; Children = $children; State = ($state -join "`n") }
}

function Remove-GitWorktreeAdmin {
    <#
    After an approved worktree folder is deleted, removes only that worktree's admin folder in its
    parent repo ('<parent>\.git\worktrees\<name>', the one whose 'gitdir' points at the deleted
    folder). Unlike 'git worktree prune' it never touches other worktrees, e.g. one on a drive that
    is offline right now. Returns @{ Result = Done|WouldRun|Skipped|Refused; AdminDir; Reason }.
    #>
    param([Parameter(Mandatory)][string]$ParentRepo, [Parameter(Mandatory)][string]$WorktreePath, [switch]$DryRun)
    $wt = ConvertTo-NormalPath $WorktreePath
    $base = Join-Path (ConvertTo-NormalPath $ParentRepo) '.git\worktrees'
    $res = { param($r, $d, $why) [pscustomobject]@{ Result = $r; AdminDir = $d; Reason = $why } }
    if (Test-Path -LiteralPath $wt) { return & $res 'Refused' '' 'the worktree folder still exists' }
    if (-not (Test-Path -LiteralPath $base -PathType Container) -or (Test-ReparseInChain $base)) {
        return & $res 'Skipped' '' 'parent repo has no worktree admin folder'
    }
    $target = "$wt\.git"
    foreach ($d in [IO.DirectoryInfo]::new($base).EnumerateDirectories()) {
        if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        $gd = Join-Path $d.FullName 'gitdir'
        if (-not (Test-Path -LiteralPath $gd -PathType Leaf)) { continue }
        $points = ConvertTo-NormalPath (([IO.File]::ReadAllText($gd)).Trim() -replace '/', '\')
        if (-not $points.Equals($target, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (Test-Path -LiteralPath (Join-Path $d.FullName 'locked')) { return & $res 'Skipped' $d.FullName 'worktree is locked' }
        if ($DryRun) { return & $res 'WouldRun' $d.FullName 'after the worktree folder is deleted' }
        try {
            Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction Stop
            return & $res 'Done' $d.FullName ''
        } catch { return & $res 'Error' $d.FullName "$($_.Exception.Message)" }
    }
    return & $res 'Skipped' '' 'no admin folder points at this worktree'
}

function Get-GitDirPrefixes {
    <#
    '<repo>\.git\' folders under which the cleanup may clear ReadOnly for an approved custom item:
    the item's own when it is a repo, plus every nested child repo from Get-GitSummary. Each must be
    a real folder strictly under $Root, reached through no symlink/junction. Worktrees and
    submodules ('.git' file) hold no objects of their own and are left out.
    #>
    param([Parameter(Mandatory)][string]$Root, $Summary)
    if (-not $Summary) { return }
    $r = ConvertTo-NormalPath $Root
    $repos = @()
    if ($Summary.Kind -eq 'Repo') { $repos += $r }
    $repos += @($Summary.Children | Where-Object { $_.Kind -eq 'Repo' } | ForEach-Object Path)
    foreach ($repo in $repos) {
        $g = Join-Path (ConvertTo-NormalPath $repo) '.git'
        if (-not (Test-PathUnder $g $r) -or $g.Equals($r, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if (-not (Test-Path -LiteralPath $g -PathType Container) -or (Test-ReparseInChain $g)) { continue }
        "$g\"
    }
}

function Get-ChildWorktreesOutside {
    # Worktrees nested under $Root whose parent repo is outside it: after the folder is deleted,
    # their admin folder in that parent repo is removed (Remove-GitWorktreeAdmin).
    param([Parameter(Mandatory)][string]$Root, $Summary)
    if (-not $Summary) { return }
    $r = ConvertTo-NormalPath $Root
    @($Summary.Children | Where-Object { $_.Kind -eq 'Worktree' -and $_.ParentRepo -and -not (Test-PathUnder $_.ParentRepo $r) })
}

# --------------------------------------------------------- native dev-cache tools

function Get-NativeToolPath {
    # Real executable of a CLI on PATH (.exe/.cmd/.bat), never a PowerShell alias or function.
    param([Parameter(Mandatory)][string]$Name)
    $cmd = @(Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue) |
        Where-Object { $_ -and [IO.Path]::GetExtension($_.Source) -in '.exe', '.cmd', '.bat', '.com' } |
        Select-Object -First 1
    if ($cmd) { return $cmd.Source } else { return $null }
}

function Invoke-NativeTool {
    # Runs a CLI without a shell, stdin closed, output captured as UTF-8. Returns
    # @{ Code; Out (stdout lines); Err (stderr lines); TimedOut }. Stderr stays apart so a warning
    # is never read as a result line. On timeout the process is left alone (never killed).
    param([Parameter(Mandatory)][string]$Exe, [string[]]$ToolArgs = @(), [int]$TimeoutSec = 60)
    $psi = [System.Diagnostics.ProcessStartInfo]::new($Exe)
    if ($psi.PSObject.Properties['ArgumentList']) {
        foreach ($a in $ToolArgs) { $psi.ArgumentList.Add($a) }
    } else {
        $psi.Arguments = (@($ToolArgs) | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = $true
    $psi.CreateNoWindow = $true
    $utf8 = [Text.UTF8Encoding]::new($false)
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    try { $p = [System.Diagnostics.Process]::Start($psi) } catch {
        return [pscustomobject]@{ Code = -1; Out = @(); Err = @("$($_.Exception.Message)"); TimedOut = $false }
    }
    $p.StandardInput.Close()
    $so = $p.StandardOutput.ReadToEndAsync()
    $se = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        return [pscustomobject]@{ Code = -1; Out = @(); Err = @("timed out after $TimeoutSec s (process left running)"); TimedOut = $true }
    }
    $p.WaitForExit()
    $split = { param($s) @($s -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }
    return [pscustomobject]@{ Code = $p.ExitCode; Out = @(& $split $so.Result); Err = @(& $split $se.Result); TimedOut = $false }
}

function Resolve-NativeCacheTarget {
    <#
    Read-only discovery for a NativeCommand catalog entry (Tool, PathArgs, CleanArgs, MeasureSub).
    Returns $null unless the tool is on PATH, it reports a cache folder that exists and the
    measured part is bigger than 0. Otherwise @{ Exe; Path; MeasurePath; SizeBytes; Files;
    Command; Blocked } where Blocked explains a refusal (protected path, symlink/junction).
    #>
    param([Parameter(Mandatory)][hashtable]$Target)
    $exe = Get-NativeToolPath $Target['Tool']
    if (-not $exe) { return $null }
    $r = Invoke-NativeTool -Exe $exe -ToolArgs ([string[]]$Target['PathArgs']) -TimeoutSec 60
    if ($r.Code -ne 0 -or -not $r.Out.Count) { return $null }
    $dir = $r.Out[-1].Trim('"', ' ')
    if (-not $dir -or -not [IO.Path]::IsPathRooted($dir)) { return $null }
    if (-not (Test-Path -LiteralPath $dir -PathType Container)) { return $null }
    $dir = ConvertTo-NormalPath $dir
    $measure = if ($Target['MeasureSub']) { Join-Path $dir $Target['MeasureSub'] } else { $dir }
    if (-not (Test-Path -LiteralPath $measure -PathType Container)) { return $null }
    $blocked = ''
    $prot = Get-PathProtection $dir
    if ($prot.Level -eq 'Critical') { $blocked = "Protected: $($prot.Reason)" }
    elseif (Test-IsPersonalRoot $dir) { $blocked = 'Cache folder is a user data root' }
    elseif (Test-ReparseInChain $dir) { $blocked = 'Cache folder is or goes through a symlink/junction' }
    $m = if ($blocked) { [pscustomobject]@{ Bytes = [int64]0; Files = 0 } } else { Measure-Tree $measure }
    if (-not $blocked -and $m.Bytes -le 0) { return $null }
    return [pscustomobject]@{
        Exe = $exe; Path = $dir; MeasurePath = $measure; SizeBytes = [int64]$m.Bytes; Files = $m.Files
        Command = "$($Target['Tool']) $(([string[]]$Target['CleanArgs']) -join ' ')"; Blocked = $blocked
    }
}

# -------------------------------------------------------------- deletion work unit

# Deletes one work unit (a top-level folder, the root's own files, or a single file) and returns
# counters plus its audit lines. Self-contained so it can run in a parallel runspace: it uses no
# module function. Per-entry checks: stays under the approved root, no symlink/junction, no
# reserved name, not in an excluded folder, matches Include and no Exclude, old enough, not
# read-only/system; files in use or denied are skipped, never forced.
# Only attribute change anywhere in the skill: $Ctx.GitDirPrefix lists the '.git\' folders of an
# approved custom item (its own and those of the repos nested in it). Any prefix that is not under
# the approved root is dropped. A ReadOnly file under one of them that is NOT System gets ReadOnly
# cleared right before deletion, logged 'ClearReadOnly'.
# If the delete then fails, ReadOnly is put back.
$script:UnitWork = {
    param($Unit, $Ctx)
    $res = [pscustomobject]@{ Deleted = 0; Freed = [int64]0; Skipped = 0; Errors = 0; Escaped = $null
                              Lines = [System.Text.StringBuilder]::new() }
    $ic = [StringComparison]::OrdinalIgnoreCase
    $ro = [IO.FileAttributes]::ReadOnly
    $sys = [IO.FileAttributes]::System
    $hidSys = [IO.FileAttributes]::Hidden -bor $sys
    $exDirs = @($Ctx['ExcludeDirs'] | Where-Object { $_ } | ForEach-Object { ([string]$_).TrimEnd('\') })
    $gitPrefixes = @(@($Ctx['GitDirPrefix']) | ForEach-Object { [string]$_ } |
        Where-Object { $_ -and $_.EndsWith('\') -and $_.StartsWith($Ctx.RootPrefix, $ic) })   # never outside the root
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
        $require = @(@($Ctx['RequireInclude']) | Where-Object { $_ })
        if ($require.Count) {
            $match = $false
            foreach ($pat in $require) { if ($f.Name -like $pat) { $match = $true; break } }
            if (-not $match) { return }
        }
        foreach ($pat in @($Ctx['Exclude'])) { if ($pat -and $f.Name -like $pat) { return } }
        if ($Ctx['SkipHiddenSystem'] -and (($f.Attributes -band $hidSys) -eq $hidSys)) { return }
        if ($f.LastWriteTime -gt $Ctx.Cutoff) { & $skip $f.FullName 0 "Newer than $($Ctx.MinAgeHours) h"; return }
        $cleared = $false
        if ($f.Attributes -band ($ro -bor $sys)) {
            $gitOk = $false
            if (-not ($f.Attributes -band $sys)) {
                foreach ($gp in $gitPrefixes) { if ($f.FullName.StartsWith($gp, $ic)) { $gitOk = $true; break } }
            }
            if (-not $gitOk) { & $skip $f.FullName $f.Length 'Read-only/system attribute (not altered)'; return }
            if ($Ctx['DryRun']) {
                & $log $f.FullName $f.Length 'ClearReadOnly' 'WouldClear' 'Read-only file under the approved repo .git folder'
            } else {
                try {
                    $f.Attributes = $f.Attributes -band (-bnot $ro)
                    $cleared = $true
                    & $log $f.FullName $f.Length 'ClearReadOnly' 'Done' 'Read-only file under the approved repo .git folder'
                } catch {
                    & $skip $f.FullName $f.Length "Read-only attribute could not be cleared: $($_.Exception.GetType().Name)"; return
                }
            }
        }
        $size = $f.Length
        if ($Ctx['DryRun']) { $res.Deleted++; $res.Freed += $size; & $log $f.FullName $size 'Delete' 'WouldDelete' ''; return }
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
        if ($cleared -and $f.Exists) {
            try { $f.Refresh(); if ($f.Exists) { $f.Attributes = $f.Attributes -bor $ro } } catch { }
        }
    }

    if ($Unit['IsFile']) { & $file ([IO.FileInfo]::new($Unit.Path)); return $res }

    $start = [IO.DirectoryInfo]::new($Unit.Path)
    if (-not $start.FullName.Equals($Ctx.RootPrefix.TrimEnd('\'), $ic) -and -not $start.FullName.StartsWith($Ctx.RootPrefix, $ic)) {
        $res.Escaped = $start.FullName; return $res
    }
    if ($start.Attributes -band [IO.FileAttributes]::ReparsePoint) { & $skip $start.FullName 0 'Symlink/junction not followed'; return $res }
    if ($start.Name -match $Ctx.UnsafeName) { & $skip $start.FullName 0 'Reserved device name or trailing dot/space (not handled)'; return $res }
    if ($exDirs -contains $start.FullName.TrimEnd('\')) { & $skip $start.FullName 0 'Excluded folder (current run)'; return $res }

    $dirs = [System.Collections.Generic.List[IO.DirectoryInfo]]::new()
    if (-not $Unit['IsRoot']) { $dirs.Add($start) }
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
                    if ($Unit['IsRoot']) { continue }
                    if ($exDirs -contains $e.FullName) { & $skip $e.FullName 0 'Excluded folder (current run)'; continue }
                    $dirs.Add($e); $stack.Push($e)
                    continue
                }
                & $file $e
            }
        } catch {
            & $skip $d.FullName 0 "Not readable: $($_.Exception.GetType().Name)"
        }
    }
    # Deepest folders first; only folders that ended up empty are removed, never the approved root.
    if ($Ctx['RemoveEmpty']) {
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

function New-FilesWorkCtx {
    <#
    Builds the work-unit context and the unit list for one approved Files item, as the cleanup runs it.
    $Restriction must come from Get-PathProtection on the approved root (code), never from plan.json:
    it is merged into the item values (Merge-AllowRestriction), so a custom path under an allowlist
    entry such as C:\Windows\INF only ever deletes the files that entry allows.
    Returns @{ Ctx; Units; Recurse }. Folders are only removed when empty if every file name may go
    (Include '*', no RequireInclude), recursion is on, the target is a folder and it is not a dry run.
    #>
    param(
        [Parameter(Mandatory)][string]$Root,
        [string[]]$Include = @('*'), [string[]]$Exclude = @(), [double]$MinAgeHours = 0, [bool]$NoRecurse = $false,
        $Restriction,
        [string[]]$ExcludeDirs = @(), [string[]]$GitDirPrefix = @(),
        [bool]$DryRun = $false, [bool]$SkipHiddenSystem = $false,
        [string]$Phase = 'Cleanup', [string]$Id = '', [string]$Risk = ''
    )
    $isLeaf = Test-Path -LiteralPath $Root -PathType Leaf
    $m = Merge-AllowRestriction -Include $Include -Exclude $Exclude -MinAgeHours $MinAgeHours -NoRecurse $NoRecurse -Restriction $Restriction
    $recurse = -not $m.NoRecurse
    # An allowlist entry with KeepDirs (Store app folders) never has its folders removed.
    $keepDirs = $null -ne $Restriction -and $null -ne $Restriction.PSObject.Properties['KeepDirs'] -and [bool]$Restriction.KeepDirs
    $ctx = @{
        RootPrefix       = if ($isLeaf) { (Split-Path -Parent $Root) + '\' } else { "$Root\" }
        Cutoff           = (Get-Date).AddHours(-$m.MinAgeHours)
        MinAgeHours      = $m.MinAgeHours
        Include          = [string[]]$m.Include
        RequireInclude   = [string[]]$m.RequireInclude
        Exclude          = [string[]]$m.Exclude
        SkipHiddenSystem = $SkipHiddenSystem
        ExcludeDirs      = [string[]]@($ExcludeDirs | Where-Object { $_ })
        GitDirPrefix     = [string[]]@($GitDirPrefix | Where-Object { $_ })
        DryRun           = $DryRun
        RemoveEmpty      = -not $DryRun -and -not $isLeaf -and $recurse -and (@($m.Include) -join '') -eq '*' -and
                           @($m.RequireInclude).Count -eq 0 -and -not $keepDirs
        Phase            = $Phase; Id = $Id; Risk = $Risk
        UnsafeName       = Get-UnsafeNamePattern
    }
    $units = [System.Collections.Generic.List[object]]::new()
    if ($isLeaf) {
        $units.Add(@{ Path = $Root; IsFile = $true })
    } else {
        $units.Add(@{ Path = $Root; IsRoot = $true })   # files directly in the root
        if ($recurse) {
            foreach ($d in [IO.DirectoryInfo]::new($Root).EnumerateDirectories()) { $units.Add(@{ Path = $d.FullName }) }
        }
    }
    return @{ Ctx = $ctx; Units = $units; Recurse = $recurse }
}

function Get-UnitWorkText {
    # Source of the work unit, for parallel runspaces ([scriptblock]::Create in each worker).
    return $script:UnitWork.ToString()
}

function Invoke-UnitWork {
    # Runs one work unit in the current runspace (sequential fallback and unit tests).
    param([Parameter(Mandatory)][hashtable]$Unit, [Parameter(Mandatory)][hashtable]$Ctx)
    return & $script:UnitWork $Unit $Ctx
}

function Remove-EmptyDirectories {
    <#
    After an approved Custom item was deleted: removes folders that are now empty, deepest
    first, strictly inside $Root (and $Root itself with -IncludeRoot). Never follows or deletes
    symlinks/junctions: they are not walked, and a folder that holds one is not empty. Folders
    with reserved names are left alone. Returns one record per folder: Path, Result, Reason.
    #>
    param([Parameter(Mandatory)][string]$Root, [switch]$IncludeRoot, [switch]$DryRun)
    $out = [System.Collections.Generic.List[object]]::new()
    $root = ConvertTo-NormalPath $Root
    $info = [IO.DirectoryInfo]::new($root)
    if (-not $info.Exists) { return $out }
    if ($info.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        $out.Add([pscustomobject]@{ Path = $root; Result = 'Skipped'; Reason = 'Root is a symlink/junction' }); return $out
    }
    $prefix = "$root\"
    $ic = [StringComparison]::OrdinalIgnoreCase
    $all = [System.Collections.Generic.List[IO.DirectoryInfo]]::new()
    $stack = [System.Collections.Generic.Stack[IO.DirectoryInfo]]::new()
    $stack.Push($info)
    while ($stack.Count) {
        $d = $stack.Pop()
        try {
            foreach ($c in $d.EnumerateDirectories()) {
                if (-not $c.FullName.StartsWith($prefix, $ic)) { continue }
                if ($c.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
                if (Test-UnsafeFileName $c.Name) { continue }
                $all.Add($c); $stack.Push($c)
            }
        } catch { }
    }
    if ($IncludeRoot) { $all.Insert(0, $info) }
    # Dry-run: folders already reported as removable count as gone, so their parents are reported too.
    $gone = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    # Pre-order list reversed: every folder comes after all of its descendants.
    for ($i = $all.Count - 1; $i -ge 0; $i--) {
        $d = $all[$i]
        try {
            $d.Refresh()
            if (-not $d.Exists) { continue }
            if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            $busy = $false
            foreach ($e in $d.EnumerateFileSystemInfos()) { if (-not $gone.Contains($e.FullName)) { $busy = $true; break } }
            if ($busy) { continue }
            if ($DryRun) {
                [void]$gone.Add($d.FullName)
                $out.Add([pscustomobject]@{ Path = $d.FullName; Result = 'WouldDelete'; Reason = 'Empty folder' }); continue
            }
            $d.Delete()
            $out.Add([pscustomobject]@{ Path = $d.FullName; Result = 'Deleted'; Reason = 'Empty folder' })
        } catch {
            $out.Add([pscustomobject]@{ Path = $d.FullName; Result = 'Skipped'; Reason = "Not removed: $($_.Exception.GetType().Name)" })
        }
    }
    return $out
}

# --------------------------------------------------------------- big folders (info)

function Get-BigFolderHint {
    param([Parameter(Mandatory)][string]$Name)
    switch -Wildcard ($Name) {
        '.cache'             { return 'Often Hugging Face / pip / model caches - check which app owns it before deleting.' }
        '.claude'            { return 'Claude Code sessions, projects and history - manage it from Claude Code.' }
        'Claude*'            { return 'Claude app data - manage it from the app.' }
        'Docker'             { return 'Docker Desktop data - see the Docker items of this report (run without -SkipContainers).' }
        'wsl'                { return 'WSL / Docker virtual disks - see the WSL and Docker items (run without -SkipContainers).' }
        'WindowsDiskCleaner' { return "This skill's own run logs; the SELF-RUNS item cleans runs older than 7 days." }
        'go'                 { return "Go workspace; its module cache is cleaned with 'go clean -modcache'." }
        'npm-cache'          { return "npm cache; 'npm cache clean --force'." }
        'uv'                 { return "uv cache; 'uv cache clean'." }
        'pnpm'               { return "pnpm store; 'pnpm store prune'." }
        '.gradle'            { return 'Gradle home; the caches sub-folder is the USR-GRADLE item.' }
        '.vscode'            { return 'VS Code extensions - remove unused extensions from VS Code.' }
        '.nuget'             { return "NuGet global packages; 'dotnet nuget locals global-packages --clear'." }
        '.m2'                { return 'Maven local repository - re-downloaded by the next build.' }
        default              { return '' }
    }
}

function Get-UncoveredBigFolders {
    <#
    Info only, never actionable. Immediate sub-folders of $Parents that are at least $MinBytes,
    are not protected (Critical) nor a user data root (Documents, OneDrive, ...), are not symlinks/junctions and are not already covered by a
    planned item (same path, ancestor or descendant of one). Returns Path, Bytes, Files, Hint.
    #>
    param(
        [Parameter(Mandatory)][string[]]$Parents,
        [string[]]$Covered = @(),
        [int64]$MinBytes = 1GB
    )
    $cov = @($Covered | Where-Object { $_ -and [IO.Path]::IsPathRooted($_) } | ForEach-Object { ConvertTo-NormalPath $_ })
    foreach ($parent in $Parents) {
        if (-not (Test-Path -LiteralPath $parent -PathType Container)) { continue }
        foreach ($d in Get-ChildItem -LiteralPath $parent -Directory -Force -ErrorAction SilentlyContinue) {
            if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if (Test-UnsafeFileName $d.Name) { continue }
            # Protected locations and user data roots (Documents, OneDrive, repos, ...) are never measured
            # or listed. Other folders directly in the profile (.cache, .claude) still are.
            if ((Get-PathProtection $d.FullName).Level -eq 'Critical' -or (Test-IsPersonalRoot $d.FullName)) { continue }
            $hit = $false
            foreach ($c in $cov) { if ((Test-PathUnder $c $d.FullName) -or (Test-PathUnder $d.FullName $c)) { $hit = $true; break } }
            if ($hit) { continue }
            $m = Measure-FolderSize $d.FullName
            if ($m.Bytes -lt $MinBytes) { continue }
            [pscustomobject]@{ Path = $d.FullName; Bytes = [int64]$m.Bytes; Files = $m.Files; Hint = Get-BigFolderHint $d.Name }
        }
    }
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
