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
}
