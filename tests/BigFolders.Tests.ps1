BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force
    # A fake profile folder stands in for C:\Users\<u>: the module sees it as the only real profile.
    $root = New-TestRoot
    $env:WDC_TEST_PROFILE = Join-Path $root 'fakeuser'
    Mock -ModuleName DiskCleaner.Common Get-UserProfiles { [IO.DirectoryInfo]::new($env:WDC_TEST_PROFILE) }
    Reset-ProtectionCache
    $u = $env:WDC_TEST_PROFILE
    foreach ($d in 'Documents', 'OneDrive - Org', 'repos', 'bigapp', '.cache') { New-TestFile -Path (Join-Path $u "$d\f.bin") -Size 5000 | Out-Null }
}

AfterAll {
    Remove-TestRoot $root
    Remove-Item Env:\WDC_TEST_PROFILE -ErrorAction SilentlyContinue
    Reset-ProtectionCache
}

Describe 'Get-UncoveredBigFolders' {
    It 'lists big ordinary folders (also .cache in the profile) and never measures or lists personal folders' {
        Mock -ModuleName DiskCleaner.Common Measure-FolderSize { [pscustomobject]@{ Bytes = [int64]5000; Files = 1 } }
        $b = @(Get-UncoveredBigFolders -Parents @($u) -MinBytes 1000)
        @($b.Path | Sort-Object) | Should -Be @((Join-Path $u '.cache'), (Join-Path $u 'bigapp'))
        Should -Invoke -ModuleName DiskCleaner.Common Measure-FolderSize -Times 2 -Exactly
    }
}
