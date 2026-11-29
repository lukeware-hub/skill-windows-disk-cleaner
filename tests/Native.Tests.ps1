BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force
    . $TargetsFile
    $natives = @($DiskCleanerTargets | Where-Object { $_.Method -eq 'NativeCommand' })
    $root = New-TestRoot
}

AfterAll { Remove-TestRoot $root }

Describe 'NativeCommand catalog' {
    It 'has the expected tools and clean commands' {
        $natives.Count | Should -Be 5
        ($natives | Where-Object Key -eq 'DEV-UV').CleanArgs -join ' ' | Should -Be 'cache clean'
        ($natives | Where-Object Key -eq 'DEV-NPMCACHE').CleanArgs -join ' ' | Should -Be 'cache clean --force'
        ($natives | Where-Object Key -eq 'DEV-GOBUILD').CleanArgs -join ' ' | Should -Be 'clean -cache'
        ($natives | Where-Object Key -eq 'DEV-GOMOD').CleanArgs -join ' ' | Should -Be 'clean -modcache'
        ($natives | Where-Object Key -eq 'DEV-PNPMSTORE').CleanArgs -join ' ' | Should -Be 'store prune'
        foreach ($t in $natives) { $t.Risk | Should -Be 'Attention'; $t.Scope | Should -Be 'Current' }
    }
}

Describe 'Resolve-NativeCacheTarget' {
    It 'offers nothing when <Key> is not on PATH' -ForEach @(
        @{ Key = 'DEV-UV' }, @{ Key = 'DEV-NPMCACHE' }, @{ Key = 'DEV-GOBUILD' }, @{ Key = 'DEV-GOMOD' }, @{ Key = 'DEV-PNPMSTORE' }
    ) {
        Mock -ModuleName DiskCleaner.Common Get-Command { $null }
        Mock -ModuleName DiskCleaner.Common Invoke-NativeTool { throw 'must not run a missing tool' }
        $t = $natives | Where-Object Key -eq $Key
        Resolve-NativeCacheTarget -Target $t | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DiskCleaner.Common Invoke-NativeTool -Times 0
    }

    It 'offers nothing when the reported folder does not exist' {
        Mock -ModuleName DiskCleaner.Common Get-NativeToolPath { 'C:\fake\uv.exe' }
        Mock -ModuleName DiskCleaner.Common Invoke-NativeTool { [pscustomobject]@{ Code = 0; Out = @('C:\no\such\wdc-folder'); TimedOut = $false } }
        Resolve-NativeCacheTarget -Target ($natives | Where-Object Key -eq 'DEV-UV') | Should -BeNullOrEmpty
    }

    It 'offers nothing when the tool fails' {
        Mock -ModuleName DiskCleaner.Common Get-NativeToolPath { 'C:\fake\go.exe' }
        Mock -ModuleName DiskCleaner.Common Invoke-NativeTool { [pscustomobject]@{ Code = 1; Out = @('boom'); TimedOut = $false } }
        Resolve-NativeCacheTarget -Target ($natives | Where-Object Key -eq 'DEV-GOMOD') | Should -BeNullOrEmpty
    }

    It 'offers nothing for an empty cache folder' {
        $env:WDC_TEST_CACHE = Join-Path $root 'empty-cache'
        New-Item -ItemType Directory -Path $env:WDC_TEST_CACHE -Force | Out-Null
        Mock -ModuleName DiskCleaner.Common Get-NativeToolPath { 'C:\fake\uv.exe' }
        Mock -ModuleName DiskCleaner.Common Invoke-NativeTool { [pscustomobject]@{ Code = 0; Out = @($env:WDC_TEST_CACHE); TimedOut = $false } }
        Resolve-NativeCacheTarget -Target ($natives | Where-Object Key -eq 'DEV-UV') | Should -BeNullOrEmpty
    }

    It 'measures the folder read-only and builds the command from the catalog' {
        $env:WDC_TEST_CACHE = Join-Path $root 'uv-cache'
        New-TestFile -Path (Join-Path $env:WDC_TEST_CACHE 'wheels\a.whl') -Size 1234 -Attributes ReadOnly | Out-Null
        Mock -ModuleName DiskCleaner.Common Get-NativeToolPath { 'C:\fake\uv.exe' }
        Mock -ModuleName DiskCleaner.Common Invoke-NativeTool { [pscustomobject]@{ Code = 0; Out = @($env:WDC_TEST_CACHE); TimedOut = $false } }
        $n = Resolve-NativeCacheTarget -Target ($natives | Where-Object Key -eq 'DEV-UV')
        $n.Path | Should -Be $env:WDC_TEST_CACHE
        $n.SizeBytes | Should -Be 1234
        $n.Command | Should -Be 'uv cache clean'
        $n.Blocked | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Join-Path $env:WDC_TEST_CACHE 'wheels\a.whl') | Should -BeTrue
    }

    It 'measures only the sub-folder the clean command empties (npm _cacache)' {
        $env:WDC_TEST_CACHE = Join-Path $root 'npm-cache'
        New-TestFile -Path (Join-Path $env:WDC_TEST_CACHE '_cacache\x') -Size 500 | Out-Null
        New-TestFile -Path (Join-Path $env:WDC_TEST_CACHE '_npx\y') -Size 9000 | Out-Null
        Mock -ModuleName DiskCleaner.Common Get-NativeToolPath { 'C:\fake\npm.cmd' }
        Mock -ModuleName DiskCleaner.Common Invoke-NativeTool { [pscustomobject]@{ Code = 0; Out = @($env:WDC_TEST_CACHE); TimedOut = $false } }
        $n = Resolve-NativeCacheTarget -Target ($natives | Where-Object Key -eq 'DEV-NPMCACHE')
        $n.SizeBytes | Should -Be 500
        $n.MeasurePath | Should -Be (Join-Path $env:WDC_TEST_CACHE '_cacache')
    }

    It 'blocks a cache folder that is a protected location' {
        Mock -ModuleName DiskCleaner.Common Get-NativeToolPath { 'C:\fake\go.exe' }
        Mock -ModuleName DiskCleaner.Common Invoke-NativeTool { [pscustomobject]@{ Code = 0; Out = @("$env:SystemRoot\System32"); TimedOut = $false } }
        $n = Resolve-NativeCacheTarget -Target ($natives | Where-Object Key -eq 'DEV-GOBUILD')
        $n.Blocked | Should -Match 'Protected'
        $n.SizeBytes | Should -Be 0
    }

    AfterAll { Remove-Item Env:\WDC_TEST_CACHE -ErrorAction SilentlyContinue }
}

Describe 'Get-NativeToolPath' {
    It 'returns nothing when Get-Command finds nothing' {
        Mock -ModuleName DiskCleaner.Common Get-Command { $null }
        Get-NativeToolPath 'uv' | Should -BeNullOrEmpty
    }
}

Describe 'Invoke-NativeTool output' {
    It 'keeps stderr apart from stdout so a warning is never read as the cache path' {
        $cmd = Join-Path $root 'warn.cmd'
        Set-Content -LiteralPath $cmd -Value "@echo C:\some\cache`r`n@echo npm warn config something 1>&2" -Encoding ascii
        $r = Invoke-NativeTool -Exe $cmd
        $r.Code | Should -Be 0
        @($r.Out)[-1] | Should -Be 'C:\some\cache'
        $r.Err -join ' ' | Should -Match 'npm warn'
    }

    It 'decodes UTF-8 output (non-ASCII path)' {
        $git = Get-NativeToolPath git
        $p = Join-Path $root 'ação-ü'
        git init -q $p | Out-Null
        $saved = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(850)
            $r = Invoke-NativeTool -Exe $git -ToolArgs @('-C', $p, 'rev-parse', '--show-toplevel')
        } finally { [Console]::OutputEncoding = $saved }
        (@($r.Out)[-1] -replace '/', '\') | Should -Be $p
    }

    It 'returns Out and Err as arrays even for a single line' {
        $cmd = Join-Path $root 'one-line.cmd'
        Set-Content -LiteralPath $cmd -Value "@echo C:\one\line`r`n@echo only-warning 1>&2" -Encoding ascii
        $r = Invoke-NativeTool -Exe $cmd
        , $r.Out | Should -BeOfType [object[]]
        , $r.Err | Should -BeOfType [object[]]
        $r.Out.Count | Should -Be 1
        $r.Out[-1] | Should -Be 'C:\one\line'
    }

    It 'lets Resolve-NativeCacheTarget read a single-line path from a real tool process' {
        $cache = Join-Path $root 'real-one-line-cache'
        New-TestFile -Path (Join-Path $cache 'blob') -Size 321 | Out-Null
        $cmd = Join-Path $root 'fake-uv.cmd'
        Set-Content -LiteralPath $cmd -Value "@echo $cache" -Encoding ascii
        Mock -ModuleName DiskCleaner.Common Get-NativeToolPath { $cmd }.GetNewClosure()
        $n = Resolve-NativeCacheTarget -Target ($natives | Where-Object Key -eq 'DEV-UV')
        $n.Path | Should -Be $cache
        $n.SizeBytes | Should -Be 321
    }
}
