BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force
    . $TargetsFile
    $atomic = $DiskCleanerTargets | Where-Object { $_.Key -eq 'USR-ATOMICTMP' }
    $scratch = $DiskCleanerTargets | Where-Object { $_.Key -eq 'USR-ROOTSCRATCH' }

    # A fake profile folder stands in for C:\Users\<u>: the module sees it as the only real profile.
    $root = New-TestRoot
    $env:WDC_TEST_PROFILE = Join-Path $root 'fakeuser'
    New-Item -ItemType Directory -Path $env:WDC_TEST_PROFILE | Out-Null
    Mock -ModuleName DiskCleaner.Common Get-UserProfiles { [IO.DirectoryInfo]::new($env:WDC_TEST_PROFILE) }
    Reset-ProtectionCache
    $u = $env:WDC_TEST_PROFILE

    $keepNames = @('.claude.json', '.claude.json.backup', '.gitconfig', '.gitconfig.local', '.npmrc', '.wslconfig',
                   '.bash_history', '.python_history', '.node_repl_history', '.lesshst', '.viminfo',
                   '.git-for-windows-updater', 'skills-lock.json', 'AGENTS.md', 'CLAUDE.md', 'notes.md', 'fix.patch',
                   'change.diff', 'NTUSER.DAT', 'ntuser.dat.LOG1', 'ntuser.ini', 'desktop.ini')
    foreach ($n in $keepNames) { New-TestFile -Path (Join-Path $u $n) | Out-Null }
    # Old enough to match.
    foreach ($n in '.claude.json.tmp.1234.abcdef', '.claude.json.5678.tmp') { New-TestFile -Path (Join-Path $u $n) -AgeHours 48 | Out-Null }
    foreach ($n in 'out.txt', 'run.log', 'job.out', 'job.err', 'table.tsv', 'sum.sha', 'bundle.tar', '.claude.json.bak', '.claude.json.bak2', '.claude.json.backup-20250101') {
        New-TestFile -Path (Join-Path $u $n) -AgeHours (24 * 10) | Out-Null
    }
    # Too new.
    New-TestFile -Path (Join-Path $u '.claude.json.tmp.9999.fresh') -AgeHours 2 | Out-Null
    New-TestFile -Path (Join-Path $u 'recent.txt') -AgeHours 24 | Out-Null
    # Not matched by any pattern, hidden+system, or below the root.
    New-TestFile -Path (Join-Path $u 'script.py') -AgeHours (24 * 10) | Out-Null
    New-TestFile -Path (Join-Path $u 'hidden.txt') -AgeHours (24 * 10) -Attributes ([IO.FileAttributes]'Hidden, System') | Out-Null
    New-TestFile -Path (Join-Path $u 'Documents\deep.txt') -AgeHours (24 * 10) | Out-Null
    New-TestFile -Path (Join-Path $u 'tool\deep.log') -AgeHours (24 * 10) | Out-Null

    function Get-Matched($t) {
        $exclude = @($t['Exclude']) + @(Get-ProfileRootKeepList) | Where-Object { $_ }
        $m = Measure-Target -Path $u -Include $t.Include -Exclude $exclude -MinAgeHours $t.MinAgeHours -NoRecurse $true `
            -SkipHiddenSystem -ListFiles 100
        return @($m.TopFiles | ForEach-Object Name)
    }
}

AfterAll {
    Remove-TestRoot $root
    Remove-Item Env:\WDC_TEST_PROFILE -ErrorAction SilentlyContinue
    Reset-ProtectionCache
}

Describe 'Profile root gate' {
    It 'accepts only the exact profile root without recursion' {
        Test-ProfileRootFilesTarget -Path $u -NoRecurse $true | Should -BeTrue
        Test-ProfileRootFilesTarget -Path $u -NoRecurse $false | Should -BeFalse
        Test-ProfileRootFilesTarget -Path (Join-Path $u 'Documents') -NoRecurse $true | Should -BeFalse
        Test-ProfileRootFilesTarget -Path $root -NoRecurse $true | Should -BeFalse
    }

    It 'keeps the profile root blocked for ordinary targets' {
        (Get-PathProtection $u).Level | Should -Be 'Critical'
    }

    It 'catalog targets are root-only, non-recursive and personal-allowed' {
        foreach ($t in $atomic, $scratch) {
            $t.RootFilesOnly | Should -BeTrue
            $t.NoRecurse | Should -BeTrue
            $t.Path | Should -Be '{U}'
        }
        $atomic.Risk | Should -Be 'Safe'
        $scratch.Risk | Should -Be 'Attention'
        $scratch.IndividualApproval | Should -BeTrue
    }
}

Describe 'Keep-list' {
    It 'protects <_>' -ForEach @('.claude.json', '.claude.json.backup', '.gitconfig', '.gitconfig.local', '.npmrc',
        '.wslconfig', '.bash_history', '.python_history', '.node_repl_history', '.lesshst', '.viminfo',
        '.git-for-windows-updater', 'skills-lock.json', 'AGENTS.md', 'CLAUDE.md', 'README.md', 'x.patch', 'y.diff',
        'NTUSER.DAT', 'ntuser.ini', 'desktop.ini') {
        Test-ProfileRootKeep $_ | Should -BeTrue
    }

    It 'never matches a keep-list file in either target' {
        $all = @(Get-Matched $atomic) + @(Get-Matched $scratch)
        foreach ($n in $keepNames) { $all | Should -Not -Contain $n }
    }
}

Describe 'USR-ATOMICTMP matching' {
    It 'matches old atomic-write leftovers only' {
        Compare-Object (Get-Matched $atomic) @('.claude.json.5678.tmp', '.claude.json.tmp.1234.abcdef') | Should -BeNullOrEmpty
    }
}

Describe 'USR-ROOTSCRATCH matching' {
    It 'matches old scratch files and old .claude.json backups, nothing else' {
        Compare-Object (Get-Matched $scratch) @(
            '.claude.json.backup-20250101', '.claude.json.bak', '.claude.json.bak2', 'bundle.tar', 'job.err', 'job.out',
            'out.txt', 'run.log', 'sum.sha', 'table.tsv') | Should -BeNullOrEmpty
    }

    It 'applies the 7-day age filter' {
        Get-Matched $scratch | Should -Not -Contain 'recent.txt'
    }

    It 'ignores hidden+system files and anything below the root' {
        $m = Get-Matched $scratch
        $m | Should -Not -Contain 'hidden.txt'
        $m | Should -Not -Contain 'deep.txt'
        $m | Should -Not -Contain 'deep.log'
    }
}

Describe 'Deleting through the work unit' {
    It 'deletes only matched files and keeps every keep-list file' {
        $exclude = @(Get-ProfileRootKeepList)
        $ctx = @{
            RootPrefix = "$u\"; Cutoff = (Get-Date).AddHours(-$scratch.MinAgeHours); MinAgeHours = $scratch.MinAgeHours
            Include = [string[]]$scratch.Include; Exclude = [string[]]$exclude; SkipHiddenSystem = $true
            ExcludeDirs = @(); GitDirPrefix = ''; DryRun = $false; RemoveEmpty = $false
            Phase = 'Test'; Id = '1'; Risk = 'Attention'; UnsafeName = (Get-UnsafeNamePattern)
        }
        $res = Invoke-UnitWork -Unit @{ Path = $u; IsRoot = $true } -Ctx $ctx
        $res.Escaped | Should -BeNullOrEmpty
        $res.Deleted | Should -Be 10
        foreach ($n in $keepNames) { Test-Path -LiteralPath (Join-Path $u $n) | Should -BeTrue }
        foreach ($n in 'recent.txt', 'script.py', 'hidden.txt', 'Documents\deep.txt', 'tool\deep.log', '.claude.json.tmp.1234.abcdef') {
            Test-Path -LiteralPath (Join-Path $u $n) | Should -BeTrue
        }
        Test-Path -LiteralPath (Join-Path $u 'out.txt') | Should -BeFalse
    }
}
