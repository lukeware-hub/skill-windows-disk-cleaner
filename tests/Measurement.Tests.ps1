BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force
    $root = New-TestRoot
    $t = Join-Path $root 'target'
    New-TestFile -Path (Join-Path $t 'plain.bin') -Size 1000 | Out-Null
    New-TestFile -Path (Join-Path $t 'readonly.bin') -Size 2000 -Attributes ReadOnly | Out-Null
    New-TestFile -Path (Join-Path $t 'system.bin') -Size 3000 -Attributes System | Out-Null
    New-TestFile -Path (Join-Path $t 'fresh.bin') -Size 400 -AgeHours 1 | Out-Null
    New-TestFile -Path (Join-Path $t 'bigapp\a.bin') -Size 50000 | Out-Null
    New-TestFile -Path (Join-Path $t 'bigapp\b.bin') -Size 7000 -AgeHours 1 | Out-Null
    New-TestFile -Path (Join-Path $t 'small\c.bin') -Size 10 | Out-Null
    New-TestFile -Path (Join-Path $t 'run\audit.csv') -Size 900 | Out-Null
}

AfterAll { Remove-TestRoot $root }

Describe 'Measure-Target attribute rule' {
    It 'does not count read-only or system files and reports them as skipped' {
        $m = Measure-Target -Path $t -MinAgeHours 24 -NoRecurse $true
        $m.Bytes | Should -Be 1000
        $m.Files | Should -Be 1
        $m.SkipSummary | Should -Match '2x Read-only/system attribute \(not altered\)'
        $m.SkipSummary | Should -Match '1x Newer than 24 h'
    }

    It 'uses the same reason text as the cleanup work unit' {
        $ctx = @{
            RootPrefix = "$t\"; Cutoff = (Get-Date).AddHours(-24); MinAgeHours = 24; Include = @('*'); Exclude = @()
            SkipHiddenSystem = $false; ExcludeDirs = @(); GitDirPrefix = ''; DryRun = $true; RemoveEmpty = $false
            Phase = 'Test'; Id = '1'; Risk = 'Safe'; UnsafeName = (Get-UnsafeNamePattern)
        }
        $res = Invoke-UnitWork -Unit @{ Path = $t; IsRoot = $true } -Ctx $ctx
        $res.Freed | Should -Be 1000
        $res.Lines.ToString() | Should -Match 'Read-only/system attribute \(not altered\)'
    }

    It 'counts read-only files under an allowed .git folder but never system files' {
        $repo = Join-Path $root 'repo'
        New-TestFile -Path (Join-Path $repo '.git\objects\pack\p.pack') -Size 4000 -Attributes ReadOnly | Out-Null
        New-TestFile -Path (Join-Path $repo '.git\sys.idx') -Size 50 -Attributes 'ReadOnly, System' | Out-Null
        New-TestFile -Path (Join-Path $repo 'src\ro.txt') -Size 30 -Attributes ReadOnly | Out-Null
        New-TestFile -Path (Join-Path $repo 'src\ok.txt') -Size 7 | Out-Null
        $without = Measure-Target -Path $repo
        $without.Bytes | Should -Be 7
        $with = Measure-Target -Path $repo -ReadOnlyAllowedUnder (Join-Path $repo '.git')
        $with.Bytes | Should -Be 4007
        $with.Skipped | Should -Be 2
    }
}

Describe 'Measure-Target insight' {
    It 'ranks immediate sub-folders by total size and reports newer files' {
        $m = Measure-Target -Path $t -MinAgeHours 24 -NoRecurse $false -Insight
        $m.TopFolders[0].Name | Should -Be 'bigapp'
        $m.TopFolders[0].Bytes | Should -Be 57000
        ($m.TopFolders | Where-Object Name -eq '(loose files)').Bytes | Should -Be 6400
        $m.NewerFiles | Should -Be 2
        $m.NewerBytes | Should -Be 7400
        $note = Format-TargetInsight -Measure $m -MinAgeHours 24
        $note | Should -Match 'Top sub-folders: bigapp'
        $note | Should -Match 'Newer than 24 h \(kept\): 2 files'
    }

    It 'never walks an excluded folder (the current run)' {
        $m = Measure-Target -Path $t -MinAgeHours 24 -NoRecurse $false -ExcludeDirs @((Join-Path $t 'run'))
        $m.Bytes | Should -Be (1000 + 50000 + 10)
        $m.SkipSummary | Should -Match 'Excluded folder \(current run\)'
    }
}

Describe 'Measure-Target with several ReadOnly-allowed folders' {
    It 'counts read-only files under any of the given .git folders, and nothing else read-only' {
        $ws = Join-Path $root 'ro-ws'
        New-TestFile -Path (Join-Path $ws 'a\.git\p.pack') -Size 100 -Attributes ReadOnly | Out-Null
        New-TestFile -Path (Join-Path $ws 'b\c\.git\p.pack') -Size 200 -Attributes ReadOnly | Out-Null
        New-TestFile -Path (Join-Path $ws 'x\ro.txt') -Size 400 -Attributes ReadOnly | Out-Null
        $m = Measure-Target -Path $ws -Include @('*') -MinAgeHours 0 -NoRecurse $false `
            -ReadOnlyAllowedUnder @((Join-Path $ws 'a\.git'), (Join-Path $ws 'b\c\.git'))
        $m.Bytes | Should -Be 300
    }
}
