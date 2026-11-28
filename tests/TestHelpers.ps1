# Shared helpers for the Pester tests. Dot-sourced from BeforeAll blocks.
# Every test folder lives under %LOCALAPPDATA%\Temp\wdc-tests-<guid> (the long form of
# $env:TEMP, so path comparisons never meet 8.3 short names) and is removed afterwards.

$script:ScriptsDir = Join-Path $PSScriptRoot '..\skills\windows-disk-cleaner\scripts' | Resolve-Path | ForEach-Object ProviderPath
$script:CommonModule = Join-Path $script:ScriptsDir 'DiskCleaner.Common.psm1'
$script:TargetsFile = Join-Path $script:ScriptsDir 'DiskCleaner.Targets.ps1'

function New-TestRoot {
    $p = Join-Path $env:LOCALAPPDATA ("Temp\wdc-tests-{0}" -f [guid]::NewGuid().ToString('N').Substring(0, 12))
    New-Item -ItemType Directory -Path $p -Force | Out-Null
    return (Get-Item -LiteralPath $p).FullName
}

function Remove-TestRoot {
    # Only ever removes a folder this test suite created. Junctions are unlinked first (never
    # followed), read-only attributes inside the test folder are cleared, then the tree is removed.
    param([string]$Path)
    if (-not $Path -or $Path -notlike "*\Temp\wdc-tests-*" -or -not (Test-Path -LiteralPath $Path)) { return }
    Get-ChildItem -LiteralPath $Path -Recurse -Force -Attributes ReparsePoint -ErrorAction SilentlyContinue |
        ForEach-Object { [IO.Directory]::Delete($_.FullName, $false) }
    Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Attributes = 'Normal' }
    Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
}

function New-TestFile {
    # Creates a file of $Size bytes, $AgeHours old, with optional attributes.
    param([string]$Path, [int]$Size = 100, [double]$AgeHours = 24 * 30, [IO.FileAttributes]$Attributes = 0)
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    [IO.File]::WriteAllBytes($Path, [byte[]]::new($Size))
    $f = Get-Item -LiteralPath $Path -Force
    $f.LastWriteTime = (Get-Date).AddHours(-$AgeHours)
    if ($Attributes) { $f.Attributes = $f.Attributes -bor $Attributes }
    return $f
}

function Invoke-TestGit {
    # git with a fixed identity and no signing, for building test repositories.
    param([string]$Repo, [Parameter(ValueFromRemainingArguments)][string[]]$GitArgs)
    $out = & git -C $Repo -c user.name=wdc-test -c user.email=wdc-test@example.invalid -c commit.gpgsign=false `
        -c core.autocrlf=false -c init.defaultBranch=main @GitArgs 2>&1
    if ($LASTEXITCODE -ne 0) { throw "git $($GitArgs -join ' ') failed in ${Repo}: $out" }
}
