BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force
    Reset-ProtectionCache
}

Describe 'Get-PathProtection' {
    It 'marks critical roots as Critical' -ForEach @(
        @{ P = "$env:SystemRoot\System32" }
        @{ P = "$env:SystemRoot\WinSxS\x" }
        @{ P = "$env:SystemDrive\Program Files\App" }
        @{ P = "$env:SystemDrive\ProgramData\Microsoft\Crypto" }
        @{ P = "$env:USERPROFILE\.ssh" }
        @{ P = "$env:USERPROFILE\AppData\Local\Packages\x" }
    ) {
        (Get-PathProtection $P).Level | Should -Be 'Critical'
    }

    It 'marks a drive root as Critical' {
        (Get-PathProtection "$env:SystemDrive\").Level | Should -Be 'Critical'
    }

    It 'marks an ancestor of a protected path as Critical' {
        $r = Get-PathProtection "$env:SystemDrive\Users"
        $r.Level | Should -Be 'Critical'
        $r.Reason | Should -Match 'Contains'
    }

    It 'marks the profile root as Critical because it contains user data folders' {
        (Get-PathProtection $env:USERPROFILE).Level | Should -Be 'Critical'
    }

    It 'lets allowlisted folders under the Windows directory through' -ForEach @(
        @{ P = "$env:SystemRoot\Temp" }
        @{ P = "$env:SystemRoot\SoftwareDistribution\Download\abc" }
        @{ P = "$env:ProgramData\Microsoft\Windows\WER\ReportArchive" }
    ) {
        (Get-PathProtection $P).Level | Should -Be 'None'
    }

    It 'marks user data folders as Personal' -ForEach @(
        @{ P = "$env:USERPROFILE\Documents\notes" }
        @{ P = "$env:USERPROFILE\Downloads" }
        @{ P = "$env:USERPROFILE\.gradle\caches" }
    ) {
        (Get-PathProtection $P).Level | Should -Be 'Personal'
    }

    It 'treats AppData as not personal' {
        (Get-PathProtection "$env:USERPROFILE\AppData\Local\Temp").Level | Should -Be 'None'
    }
}

Describe 'Test-IsPersonalRoot' {
    It 'is true only for the exact user data root' {
        Test-IsPersonalRoot "$env:USERPROFILE\Documents" | Should -BeTrue
        Test-IsPersonalRoot $env:USERPROFILE | Should -BeTrue
        Test-IsPersonalRoot "$env:USERPROFILE\Documents\x" | Should -BeFalse
    }
}

Describe 'Reparse points' {
    BeforeAll {
        $root = New-TestRoot
        $outside = Join-Path $root 'outside'
        $walk = Join-Path $root 'walk'
        New-TestFile -Path (Join-Path $outside 'secret.bin') -Size 5000 | Out-Null
        New-TestFile -Path (Join-Path $walk 'own.bin') -Size 10 | Out-Null
        $link = Join-Path $walk 'link'
        New-Item -ItemType Junction -Path $link -Target $outside | Out-Null
    }
    AfterAll { Remove-TestRoot $root }

    It 'detects a junction in the path chain' {
        Test-ReparseInChain (Join-Path $link 'secret.bin') | Should -BeTrue
        Test-ReparseInChain $link | Should -BeTrue
        Test-ReparseInChain (Join-Path $walk 'own.bin') | Should -BeFalse
    }

    It 'never follows a junction while walking' {
        $skipped = [System.Collections.Generic.List[object]]::new()
        $files = @(Get-SafeFiles -Root $walk -Skipped $skipped)
        $files.Path | Should -Be @((Join-Path $walk 'own.bin'))
        $skipped.Reason | Should -Contain 'Symlink/junction not followed'
    }

    It 'refuses a junction as the walk root' {
        $skipped = [System.Collections.Generic.List[object]]::new()
        @(Get-SafeFiles -Root $link -Skipped $skipped).Count | Should -Be 0
        $skipped.Reason | Should -Contain 'Root is a symlink/junction'
    }

    It 'does not count junction contents in the fast folder size' {
        (Measure-FolderSize $walk).Bytes | Should -Be 10
        (Measure-Tree $walk).Bytes | Should -Be 10
    }
}

Describe 'Test-UnsafeFileName' {
    It 'flags <N>' -ForEach @(
        @{ N = 'nul' }; @{ N = 'CON' }; @{ N = 'con.txt' }; @{ N = 'COM1' }; @{ N = 'LPT9.log' }
        @{ N = 'trailing.' }; @{ N = 'trailing ' }
    ) {
        Test-UnsafeFileName $N | Should -BeTrue
    }
    It 'accepts <N>' -ForEach @(
        @{ N = 'normal.txt' }; @{ N = 'console.log' }; @{ N = 'nullable.cs' }; @{ N = '.gitconfig' }
    ) {
        Test-UnsafeFileName $N | Should -BeFalse
    }
}

Describe 'Allowlist restrictions' {
    It 'allows TempState of a normal package with a restriction' {
        $r = Get-PathProtection "$env:LOCALAPPDATA\Packages\Contoso.App_abc\TempState"
        $r.Level | Should -Be 'None'; $r.Restriction | Should -Not -BeNullOrEmpty
    }
    It 'keeps <P> critical' -ForEach @(
        @{ P = "$env:LOCALAPPDATA\Packages\Microsoft.AAD.BrokerPlugin_cw5n1h2txyewy\TempState" }
        @{ P = "$env:LOCALAPPDATA\Packages\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\AC\INetCache" }
        @{ P = "$env:LOCALAPPDATA\Packages\Contoso.App_abc\LocalCache" }
        @{ P = "$env:LOCALAPPDATA\Packages\Contoso.App_abc" }
        @{ P = "$env:LOCALAPPDATA\Packages\TempState" }
        @{ P = "$env:LOCALAPPDATA\Packages\a\b\TempState" }
        @{ P = "$env:SystemRoot\Logs\CBS2" }
        @{ P = "$env:SystemRoot\Prefetch" }
        @{ P = "$env:SystemRoot\System32\winevt\Logs" }
    ) { (Get-PathProtection $P).Level | Should -Be 'Critical' }
    It 'restricts INF to rotated setupapi logs' {
        $x = (Get-PathProtection "$env:SystemRoot\INF").Restriction
        $x.Include | Should -Be @('setupapi.*.log')
        $x.Exclude | Should -Contain 'setupapi.dev.log'
        $x.MinAgeHours | Should -Be 720; $x.NoRecurse | Should -BeTrue
    }
    It 'keeps the old entries unrestricted' { (Get-PathProtection "$env:SystemRoot\Temp\x").Restriction.Include | Should -Be @('*') }
    It 'returns 15 package denylist wildcards' { @(Get-StorePackageDenyList).Count | Should -Be 15 }
    It 'always returns a Restriction key (<P>)' -ForEach @(
        @{ P = "$env:SystemDrive\" }
        @{ P = "$env:SystemRoot\System32" }
        @{ P = "$env:USERPROFILE\Documents\x" }
        @{ P = "$env:SystemDrive\wdc-not-protected\x" }
    ) { (Get-PathProtection $P).ContainsKey('Restriction') | Should -BeTrue }
    It 'leaves Restriction null outside the allowlist' {
        (Get-PathProtection "$env:SystemRoot\System32").Restriction | Should -BeNullOrEmpty
        (Get-PathProtection "$env:SystemDrive\wdc-not-protected\x").Restriction | Should -BeNullOrEmpty
    }
    It 'allows a file directly inside a no-recurse entry' {
        (Get-PathProtection "$env:SystemRoot\INF\setupapi.dev.20250101_000000.log").Level | Should -Be 'None'
    }
    It 'keeps paths below a no-recurse entry critical (<P>)' -ForEach @(
        @{ P = "$env:SystemRoot\INF\a\setupapi.dev.20250101_000000.log" }
        @{ P = "$env:SystemRoot\INF\en-US" }
    ) { (Get-PathProtection $P).Level | Should -Be 'Critical' }
}

Describe 'Merge-AllowRestriction' {
    It 'tightens an item with the matched allowlist entry' {
        $r = New-AllowEntry -Path 'C:\x' -Include @('setupapi.*.log') -Exclude @('setupapi.dev.log') -MinAgeHours 720 -NoRecurse $true
        $m = Merge-AllowRestriction -Include @('*') -Exclude @() -MinAgeHours 0 -NoRecurse $false -Restriction $r
        $m.Include | Should -Be @('*')
        $m.RequireInclude | Should -Be @('setupapi.*.log')
        $m.Exclude | Should -Contain 'setupapi.dev.log'
        $m.MinAgeHours | Should -Be 720
        $m.NoRecurse | Should -BeTrue
    }
    It 'keeps the stricter item values and unions excludes' {
        $r = New-AllowEntry -Path 'C:\x' -Exclude @('a.log') -MinAgeHours 24
        $m = Merge-AllowRestriction -Include @('*.tmp') -Exclude @('b.log') -MinAgeHours 48 -NoRecurse $true -Restriction $r
        $m.Include | Should -Be @('*.tmp')
        @($m.RequireInclude).Count | Should -Be 0
        $m.Exclude | Should -Contain 'a.log'; $m.Exclude | Should -Contain 'b.log'
        $m.MinAgeHours | Should -Be 48; $m.NoRecurse | Should -BeTrue
    }
    It 'returns the item values without a restriction' {
        $m = Merge-AllowRestriction -Include @('*') -Exclude @('k') -MinAgeHours 5 -NoRecurse $false -Restriction $null
        @($m.RequireInclude).Count | Should -Be 0
        $m.RequireInclude.GetType().Name | Should -Be 'String[]'
        $m.Exclude | Should -Be @('k'); $m.MinAgeHours | Should -Be 5; $m.NoRecurse | Should -BeFalse
    }
}

Describe 'Get-SafeFiles -RequireInclude' {
    BeforeAll {
        $root = New-TestRoot
        New-TestFile -Path (Join-Path $root 'Archive-Application-1.evtx') | Out-Null
        New-TestFile -Path (Join-Path $root 'Application.evtx') | Out-Null
        New-TestFile -Path (Join-Path $root 'notes.txt') | Out-Null
    }
    AfterAll { Remove-TestRoot $root }
    It 'lists only files that also match RequireInclude' {
        $names = @(Get-SafeFiles -Root $root -RequireInclude 'Archive-*.evtx' | ForEach-Object { Split-Path -Leaf $_.Path })
        $names | Should -Be @('Archive-Application-1.evtx')
    }
    It 'applies RequireInclude and Exclude to a single-file target' {
        @(Get-TargetFiles -Path (Join-Path $root 'notes.txt') -RequireInclude 'Archive-*.evtx').Count | Should -Be 0
        @(Get-TargetFiles -Path (Join-Path $root 'notes.txt') -Exclude 'notes.*').Count | Should -Be 0
        @(Get-TargetFiles -Path (Join-Path $root 'Archive-Application-1.evtx') -RequireInclude 'Archive-*.evtx').Count | Should -Be 1
    }
    It 'measures only RequireInclude matches' {
        (Measure-Target -Path $root -RequireInclude @('Archive-*.evtx')).Files | Should -Be 1
    }
}
