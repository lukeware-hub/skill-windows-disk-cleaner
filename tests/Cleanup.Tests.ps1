BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force

    function New-Ctx([string]$Root, [string[]]$GitDirPrefix = @(), [switch]$DryRun) {
        return @{
            RootPrefix = "$Root\"; Cutoff = (Get-Date); MinAgeHours = 0; Include = @('*'); Exclude = @()
            SkipHiddenSystem = $false; ExcludeDirs = @(); GitDirPrefix = $GitDirPrefix; DryRun = [bool]$DryRun
            RemoveEmpty = -not $DryRun; Phase = 'Test'; Id = '1'; Risk = 'Attention'; UnsafeName = (Get-UnsafeNamePattern)
        }
    }

    # Same unit split as Invoke-DiskCleanup.ps1: the root's own files, then one unit per top-level folder.
    function Invoke-AllUnits([string]$Root, [hashtable]$Ctx) {
        $all = @(Invoke-UnitWork -Unit @{ Path = $Root; IsRoot = $true } -Ctx $Ctx)
        foreach ($d in [IO.DirectoryInfo]::new($Root).EnumerateDirectories()) { $all += Invoke-UnitWork -Unit @{ Path = $d.FullName } -Ctx $Ctx }
        return $all
    }

    function New-RepoLayout([string]$Base) {
        $r = Join-Path $Base 'repo'
        New-TestFile -Path (Join-Path $r '.git\objects\pack\p.pack') -Size 4000 -Attributes ReadOnly | Out-Null
        New-TestFile -Path (Join-Path $r '.git\objects\ab\cdef') -Size 100 -Attributes ReadOnly | Out-Null
        New-TestFile -Path (Join-Path $r '.git\sys.idx') -Size 50 -Attributes 'ReadOnly, System' | Out-Null
        New-TestFile -Path (Join-Path $r 'src\ro.txt') -Size 30 -Attributes ReadOnly | Out-Null
        New-TestFile -Path (Join-Path $r 'src\ok.txt') -Size 7 | Out-Null
        New-TestFile -Path (Join-Path $Base 'sibling\.git\outside.pack') -Size 9 -Attributes ReadOnly | Out-Null
        return $r
    }
}

Describe 'ReadOnly clearing under the approved repo .git folder' {
    BeforeAll {
        $base = New-TestRoot
        $repo = New-RepoLayout $base
        $results = Invoke-AllUnits $repo (New-Ctx $repo "$repo\.git\")
        $log = ($results | ForEach-Object { $_.Lines.ToString() }) -join ''
    }
    AfterAll { Remove-TestRoot $base }

    It 'deletes read-only git object files and logs ClearReadOnly' {
        Test-Path -LiteralPath (Join-Path $repo '.git\objects\pack\p.pack') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $repo '.git\objects\ab\cdef') | Should -BeFalse
        $log | Should -Match 'ClearReadOnly,Done'
        ([regex]::Matches($log, 'ClearReadOnly,Done')).Count | Should -Be 2
    }

    It 'never touches System files, even under .git' {
        $f = Get-Item -LiteralPath (Join-Path $repo '.git\sys.idx') -Force
        $f.Attributes -band [IO.FileAttributes]::ReadOnly | Should -Be ([IO.FileAttributes]::ReadOnly)
        $f.Attributes -band [IO.FileAttributes]::System | Should -Be ([IO.FileAttributes]::System)
    }

    It 'keeps read-only files outside .git read-only and skipped' {
        $f = Get-Item -LiteralPath (Join-Path $repo 'src\ro.txt') -Force
        $f.Attributes -band [IO.FileAttributes]::ReadOnly | Should -Be ([IO.FileAttributes]::ReadOnly)
        Test-Path -LiteralPath (Join-Path $repo 'src\ok.txt') | Should -BeFalse
    }

    It 'never goes outside the approved root' {
        $f = Get-Item -LiteralPath (Join-Path $base 'sibling\.git\outside.pack') -Force
        $f.Attributes -band [IO.FileAttributes]::ReadOnly | Should -Be ([IO.FileAttributes]::ReadOnly)
        $results.Escaped | Where-Object { $_ } | Should -BeNullOrEmpty
    }
}

Describe 'ReadOnly clearing guards' {
    BeforeAll { $base = New-TestRoot; $repo = New-RepoLayout $base }
    AfterAll { Remove-TestRoot $base }

    It 'does nothing without a GitDirPrefix' {
        $null = Invoke-AllUnits $repo (New-Ctx $repo '')
        Test-Path -LiteralPath (Join-Path $repo '.git\objects\pack\p.pack') | Should -BeTrue
    }

    It 'ignores a GitDirPrefix that is not under the unit root' {
        $sub = Join-Path $repo '.git\objects'
        $null = Invoke-AllUnits $sub (New-Ctx $sub "$base\sibling\.git\")
        Test-Path -LiteralPath (Join-Path $repo '.git\objects\pack\p.pack') | Should -BeTrue
    }

    It 'only reports in dry-run and changes no attribute' {
        $results = Invoke-AllUnits $repo (New-Ctx $repo "$repo\.git\" -DryRun)
        $log = ($results | ForEach-Object { $_.Lines.ToString() }) -join ''
        $log | Should -Match 'ClearReadOnly,WouldClear'
        $f = Get-Item -LiteralPath (Join-Path $repo '.git\objects\pack\p.pack') -Force
        $f.Attributes -band [IO.FileAttributes]::ReadOnly | Should -Be ([IO.FileAttributes]::ReadOnly)
    }
}

Describe 'ReadOnly clearing in the child repos of an approved workspace' {
    BeforeAll {
        $base = New-TestRoot
        $ws = Join-Path $base 'ws'
        foreach ($c in 'one', 'org\two') {
            New-TestFile -Path (Join-Path $ws "$c\.git\objects\pack\p.pack") -Size 400 -Attributes ReadOnly | Out-Null
            New-TestFile -Path (Join-Path $ws "$c\.git\HEAD") -Size 20 | Out-Null
            New-TestFile -Path (Join-Path $ws "$c\src\a.txt") -Size 10 | Out-Null
        }
        New-TestFile -Path (Join-Path $ws 'one\.git\sys.idx') -Size 50 -Attributes 'ReadOnly, System' | Out-Null
        New-TestFile -Path (Join-Path $ws 'notes\ro.txt') -Size 30 -Attributes ReadOnly | Out-Null
        New-TestFile -Path (Join-Path $base 'outside\.git\o.pack') -Size 9 -Attributes ReadOnly | Out-Null
        $prefixes = @("$ws\one\.git\", "$ws\org\two\.git\", "$base\outside\.git\")
        $results = Invoke-AllUnits $ws (New-Ctx $ws $prefixes)
        $log = ($results | ForEach-Object { $_.Lines.ToString() }) -join ''
    }
    AfterAll { Remove-TestRoot $base }

    It 'deletes the read-only pack files of every child repo' {
        Test-Path -LiteralPath (Join-Path $ws 'one\.git\objects\pack\p.pack') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $ws 'org\two\.git\objects\pack\p.pack') | Should -BeFalse
        ([regex]::Matches($log, 'ClearReadOnly,Done')).Count | Should -Be 2
    }

    It 'never touches System files or read-only files outside a .git' {
        (Get-Item -LiteralPath (Join-Path $ws 'one\.git\sys.idx') -Force).Attributes -band [IO.FileAttributes]::System |
            Should -Be ([IO.FileAttributes]::System)
        (Get-Item -LiteralPath (Join-Path $ws 'notes\ro.txt') -Force).Attributes -band [IO.FileAttributes]::ReadOnly |
            Should -Be ([IO.FileAttributes]::ReadOnly)
    }

    It 'ignores a prefix outside the approved root' {
        (Get-Item -LiteralPath (Join-Path $base 'outside\.git\o.pack') -Force).Attributes -band [IO.FileAttributes]::ReadOnly |
            Should -Be ([IO.FileAttributes]::ReadOnly)
    }

    It 'only reports in dry-run' {
        $b2 = New-TestRoot
        $w2 = Join-Path $b2 'ws'
        New-TestFile -Path (Join-Path $w2 'a\.git\p.pack') -Size 10 -Attributes ReadOnly | Out-Null
        $r = Invoke-AllUnits $w2 (New-Ctx $w2 @("$w2\a\.git\") -DryRun)
        (($r | ForEach-Object { $_.Lines.ToString() }) -join '') | Should -Match 'ClearReadOnly,WouldClear'
        (Get-Item -LiteralPath (Join-Path $w2 'a\.git\p.pack') -Force).Attributes -band [IO.FileAttributes]::ReadOnly |
            Should -Be ([IO.FileAttributes]::ReadOnly)
        Remove-TestRoot $b2
    }
}

Describe 'Remove-EmptyDirectories' {
    BeforeAll {
        $base = New-TestRoot
        $r = Join-Path $base 'approved'
        New-Item -ItemType Directory -Path (Join-Path $r 'a\b\c'), (Join-Path $r 'e') -Force | Out-Null
        New-TestFile -Path (Join-Path $r 'd\keep.txt') | Out-Null
        $outside = Join-Path $base 'outside'
        New-Item -ItemType Directory -Path (Join-Path $outside 'empty-inside') -Force | Out-Null
        New-Item -ItemType Junction -Path (Join-Path $r 'j') -Target $outside | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $base 'sibling-empty') | Out-Null
    }
    AfterAll { Remove-TestRoot $base }

    It 'removes empty folders bottom-up, keeps non-empty ones and the junction' {
        $out = @(Remove-EmptyDirectories -Root $r -IncludeRoot)
        foreach ($p in 'a\b\c', 'a\b', 'a', 'e') { Test-Path -LiteralPath (Join-Path $r $p) | Should -BeFalse }
        Test-Path -LiteralPath (Join-Path $r 'd\keep.txt') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $r 'j') | Should -BeTrue
        Test-Path -LiteralPath $r | Should -BeTrue
        ($out | Where-Object Result -eq 'Deleted').Count | Should -Be 4
    }

    It 'never follows the junction and never leaves the root' {
        Test-Path -LiteralPath (Join-Path $outside 'empty-inside') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $base 'sibling-empty') | Should -BeTrue
    }

    It 'reports without deleting in dry-run' {
        New-Item -ItemType Directory -Path (Join-Path $r 'z\y') -Force | Out-Null
        $out = @(Remove-EmptyDirectories -Root $r -DryRun)
        ($out | Where-Object Result -eq 'WouldDelete').Count | Should -Be 2
        Test-Path -LiteralPath (Join-Path $r 'z\y') | Should -BeTrue
    }

    It 'removes the root itself only with -IncludeRoot once it is empty' {
        [IO.Directory]::Delete((Join-Path $r 'j'), $false)
        Remove-Item -LiteralPath (Join-Path $r 'd\keep.txt') -Force
        $null = Remove-EmptyDirectories -Root $r
        Test-Path -LiteralPath $r | Should -BeTrue
        $null = Remove-EmptyDirectories -Root $r -IncludeRoot
        Test-Path -LiteralPath $r | Should -BeFalse
        Test-Path -LiteralPath $outside | Should -BeTrue
    }

    It 'refuses a junction as the root' {
        $j2 = Join-Path $base 'j2'
        New-Item -ItemType Junction -Path $j2 -Target $outside | Out-Null
        $out = @(Remove-EmptyDirectories -Root $j2 -IncludeRoot)
        $out[0].Result | Should -Be 'Skipped'
        Test-Path -LiteralPath (Join-Path $outside 'empty-inside') | Should -BeTrue
    }
}

Describe 'Allowlist restriction in the per-file gate' {
    BeforeAll {
        $root = New-TestRoot
        New-TestFile -Path (Join-Path $root 'setupapi.dev.log') -AgeHours (24 * 40) | Out-Null
        New-TestFile -Path (Join-Path $root 'setupapi.dev.20250101_000000.log') -AgeHours (24 * 40) | Out-Null
        New-TestFile -Path (Join-Path $root 'other.txt') -AgeHours (24 * 40) | Out-Null
        $ctx = New-Ctx $root
        $ctx.Include = @('*'); $ctx.RequireInclude = [string[]]@('setupapi.*.log'); $ctx.Exclude = [string[]]@('setupapi.dev.log')
        $null = Invoke-AllUnits $root $ctx
    }
    AfterAll { Remove-TestRoot $root }

    It 'deletes only files that match RequireInclude and no Exclude' {
        Test-Path -LiteralPath (Join-Path $root 'setupapi.dev.20250101_000000.log') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $root 'setupapi.dev.log') | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $root 'other.txt') | Should -BeTrue
    }
}

Describe 'Custom item under a restricted allowlist entry (cleanup ctx)' {
    # Same flow as the cleanup 'Files' branch for a custom path such as C:\Windows\INF: the plan item
    # asks for everything (Include '*', no age, recursion), the restriction comes from the allowlist.
    BeforeAll {
        $root = New-TestRoot
        foreach ($n in 'setupapi.dev.log', 'setupapi.app.log', 'setupapi.dev.20250101_000000.log',
                       'setupapi.app.20240101_000000.log', 'driver.inf', 'other.txt') {
            New-TestFile -Path (Join-Path $root $n) -AgeHours (24 * 40) | Out-Null
        }
        New-TestFile -Path (Join-Path $root 'setupapi.dev.20991231_000000.log') -AgeHours 1 | Out-Null
        New-TestFile -Path (Join-Path $root 'sub\setupapi.dev.20230101_000000.log') -AgeHours (24 * 40) | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $root 'emptydir') | Out-Null
        $restriction = New-AllowEntry -Path $root -Include @('setupapi.*.log') `
            -Exclude @('setupapi.dev.log', 'setupapi.app.log', 'setupapi.setup.log', 'setupapi.offline.log') `
            -MinAgeHours 720 -NoRecurse $true
        $w = New-FilesWorkCtx -Root $root -Include @('*') -Exclude @() -MinAgeHours 0 -NoRecurse $false `
            -Restriction $restriction -Phase 'Test' -Id '1' -Risk 'Attention'
        $results = @(foreach ($u in $w.Units) { Invoke-UnitWork -Unit $u -Ctx $w.Ctx })
    }
    AfterAll { Remove-TestRoot $root }

    It 'builds a restricted ctx' {
        $w.Ctx.RequireInclude | Should -Be @('setupapi.*.log')
        $w.Ctx.RequireInclude.GetType().Name | Should -Be 'String[]'
        $w.Ctx.MinAgeHours | Should -Be 720
        $w.Ctx.RemoveEmpty | Should -BeFalse
        $w.Units.Count | Should -Be 1
    }
    It 'deletes only old rotated setupapi logs at the top level' {
        Test-Path -LiteralPath (Join-Path $root 'setupapi.dev.20250101_000000.log') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $root 'setupapi.app.20240101_000000.log') | Should -BeFalse
        ($results | Measure-Object Deleted -Sum).Sum | Should -Be 2
    }
    It 'keeps <N>' -ForEach @(
        @{ N = 'setupapi.dev.log' }; @{ N = 'setupapi.app.log' }; @{ N = 'driver.inf' }; @{ N = 'other.txt' }
        @{ N = 'setupapi.dev.20991231_000000.log' }; @{ N = 'sub\setupapi.dev.20230101_000000.log' }; @{ N = 'emptydir' }
    ) { Test-Path -LiteralPath (Join-Path $root $N) | Should -BeTrue }
}

Describe 'New-FilesWorkCtx without a restriction' {
    BeforeAll { $root = New-TestRoot; New-TestFile -Path (Join-Path $root 'd\a.tmp') | Out-Null }
    AfterAll { Remove-TestRoot $root }
    It 'keeps the item values, recursion and empty-folder removal' {
        $w = New-FilesWorkCtx -Root $root -Include @('*') -Exclude @('x') -MinAgeHours 2 -NoRecurse $false -Restriction $null
        @($w.Ctx.RequireInclude).Count | Should -Be 0
        $w.Ctx.MinAgeHours | Should -Be 2
        $w.Ctx.RemoveEmpty | Should -BeTrue
        $w.Units.Count | Should -Be 2
    }
    It 'never removes empty folders in dry-run' {
        (New-FilesWorkCtx -Root $root -Include @('*') -Restriction $null -DryRun $true).Ctx.RemoveEmpty | Should -BeFalse
    }
}

Describe 'KeepDirs allowlist entries (Store app folders)' {
    # AC\INetCache buckets and TempState sub-folders are created by the app; only files may go.
    BeforeAll {
        $root = New-TestRoot
        New-TestFile -Path (Join-Path $root 'bucket\old.tmp') -AgeHours 48 | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $root 'emptybucket') | Out-Null
        $restriction = New-AllowEntry -Path $root -MinAgeHours 24 -KeepDirs $true
        $w = New-FilesWorkCtx -Root $root -Include @('*') -Restriction $restriction -Phase 'Test' -Id '1' -Risk 'Attention'
        $results = @(foreach ($u in $w.Units) { Invoke-UnitWork -Unit $u -Ctx $w.Ctx })
    }
    AfterAll { Remove-TestRoot $root }

    It 'turns off empty-folder removal' { $w.Ctx.RemoveEmpty | Should -BeFalse }
    It 'still deletes the old file' {
        Test-Path -LiteralPath (Join-Path $root 'bucket\old.tmp') | Should -BeFalse
        ($results | Measure-Object Deleted -Sum).Sum | Should -Be 1
    }
    It 'keeps <N>' -ForEach @(@{ N = 'bucket' }, @{ N = 'emptybucket' }) {
        Test-Path -LiteralPath (Join-Path $root $N) -PathType Container | Should -BeTrue
    }
    It 'is set on every Packages allowlist entry and on no other' {
        $all = @(Get-DeletionAllowlist)
        $pkg = @($all | Where-Object { $_.Path -match '\\Packages\\' })
        $pkg.Count | Should -BeGreaterThan 0
        foreach ($e in $pkg) { $e.KeepDirs | Should -BeTrue }
        foreach ($e in @($all | Where-Object { $_.Path -notmatch '\\Packages\\' })) { $e.KeepDirs | Should -BeFalse }
    }
}

Describe 'Restriction wiring through the analysis and cleanup scripts (custom path)' {
    # Both scripts run in-process against a fake INF-like folder. Their 'Import-Module -Force' calls are
    # mocked so they keep using the module already loaded here, whose allowlist is mocked to hold one
    # INF-like entry for the fake folder. Everything else (Get-PathProtection, the merge, measurement,
    # the work units) is the real code, so dropping the restriction in either script fails this test.
    BeforeAll {
        $base = New-TestRoot
        $inf = Join-Path $base 'Windows\INF'
        foreach ($n in 'setupapi.dev.log', 'setupapi.dev.20250101_000000.log', 'driver.inf', 'other.txt') {
            New-TestFile -Path (Join-Path $inf $n) -Size 100 -AgeHours (24 * 40) | Out-Null
        }
        New-TestFile -Path (Join-Path $inf 'setupapi.dev.20991231_000000.log') -Size 100 -AgeHours 1 | Out-Null
        New-TestFile -Path (Join-Path $inf 'en-US\setupapi.dev.20230101_000000.log') -Size 100 -AgeHours (24 * 40) | Out-Null
        $run = Join-Path $base 'run'
        New-Item -ItemType Directory -Path $run | Out-Null

        Import-Module (Join-Path $ScriptsDir 'DiskCleaner.Containers.psm1') -Force
        Mock -ModuleName DiskCleaner.Common Get-DeletionAllowlist {
            @(New-AllowEntry -Path $inf -Include @('setupapi.*.log') `
                -Exclude @('setupapi.dev.log', 'setupapi.app.log', 'setupapi.setup.log', 'setupapi.offline.log') `
                -MinAgeHours 720 -NoRecurse $true)
        }.GetNewClosure()
        Mock Import-Module { }
        Reset-ProtectionCache

        $null = & (Join-Path $ScriptsDir 'Invoke-DiskAnalysis.ps1') -SkipBuiltIn -CustomPath $inf -OutDir $run *>&1
        $planPath = Join-Path $run 'plan.json'
        $item = @((Get-Content -LiteralPath $planPath -Raw | ConvertFrom-Json).Items)[0]
        $null = & (Join-Path $ScriptsDir 'Invoke-DiskCleanup.ps1') -PlanPath $planPath -Approve $item.Id -Confirmed *>&1
    }
    AfterAll {
        Reset-ProtectionCache
        Remove-TestRoot $base
    }

    It 'analysis stores and measures only what the restriction allows' {
        $item.Method | Should -Be 'Files'
        @($item.RequireInclude) | Should -Be @('setupapi.*.log')
        $item.Exclude | Should -Contain 'setupapi.dev.log'
        $item.MinAgeHours | Should -Be 720
        $item.NoRecurse | Should -BeTrue
        $item.Files | Should -Be 1
        $item.SizeBytes | Should -Be 100
    }
    It 'cleanup deletes only the old rotated setupapi log' {
        Test-Path -LiteralPath (Join-Path $inf 'setupapi.dev.20250101_000000.log') | Should -BeFalse
    }
    It 'cleanup keeps <N>' -ForEach @(
        @{ N = 'setupapi.dev.log' }; @{ N = 'driver.inf' }; @{ N = 'other.txt' }
        @{ N = 'setupapi.dev.20991231_000000.log' }; @{ N = 'en-US\setupapi.dev.20230101_000000.log' }
    ) { Test-Path -LiteralPath (Join-Path $inf $N) | Should -BeTrue }
    It 'cleanup keeps the approved root' { Test-Path -LiteralPath $inf | Should -BeTrue }
}

Describe 'Process exit code of the cleanup script' {
    # Runs the real script in a child pwsh and reads its exit code, the way a caller that propagates
    # $LASTEXITCODE sees it. Only -DryRun, only on a throw-away folder under the test root.
    BeforeAll {
        $base = New-TestRoot
        $target = Join-Path $base 'junk'
        New-TestFile -Path (Join-Path $target 'a.txt') -Size 100 | Out-Null
        $run = Join-Path $base 'run'
        New-Item -ItemType Directory -Path $run | Out-Null
        $null = & pwsh -NoProfile -File (Join-Path $ScriptsDir 'Invoke-DiskAnalysis.ps1') -SkipBuiltIn -CustomPath $target -OutDir $run 2>&1
        $planPath = Join-Path $run 'plan.json'
        $item = @((Get-Content -LiteralPath $planPath -Raw | ConvertFrom-Json).Items) | Where-Object Path -like "$target*" | Select-Object -First 1

        function Invoke-ChildCleanup([string]$Plan) {
            $script = Join-Path $ScriptsDir 'Invoke-DiskCleanup.ps1'
            $null = & pwsh -NoProfile -Command "& '$script' -PlanPath '$Plan' -Approve '$($item.Id)' -DryRun; exit `$LASTEXITCODE" 2>&1
            return $LASTEXITCODE
        }
    }
    AfterAll { Remove-TestRoot $base }

    It 'exits 0 after a successful dry run on a non-git custom item' {
        Invoke-ChildCleanup $planPath | Should -Be 0
    }
    It 'exits 1 when an item ends in Refused' {
        $bad = Get-Content -LiteralPath $planPath -Raw | ConvertFrom-Json
        ($bad.Items | Where-Object Id -eq $item.Id).Method = 'NoSuchMethod'
        $badPath = Join-Path $run 'plan-bad.json'
        $bad | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $badPath -Encoding UTF8
        Invoke-ChildCleanup $badPath | Should -Be 1
    }
}
