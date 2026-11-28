#Requires -Version 7
<#
.SYNOPSIS
    Runs every Pester test of the windows-disk-cleaner skill and exits non-zero on failure.

.DESCRIPTION
    Needs Pester 5.5 or newer (Pester 6 works too):
        Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck
    The tests only create and delete folders under %LOCALAPPDATA%\Temp\wdc-tests-*; they never run
    the cleanup script against real folders. Git tests need git on PATH.

.PARAMETER PesterVersion
    Use this exact installed Pester version instead of the newest one (e.g. 5.7.1).

.EXAMPLE
    pwsh -NoProfile -File tests\Run-Tests.ps1
#>
[CmdletBinding()]
param(
    [string]$Path = $PSScriptRoot,
    [version]$PesterVersion
)

$ErrorActionPreference = 'Stop'
$candidates = Get-Module -ListAvailable Pester | Where-Object { $_.Version -ge [version]'5.5' } | Sort-Object Version -Descending
if ($PesterVersion) { $candidates = $candidates | Where-Object Version -eq $PesterVersion }
$pester = $candidates | Select-Object -First 1
if (-not $pester) {
    Write-Error 'Pester 5.5+ not found. Install it with: Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser -Force -SkipPublisherCheck'
    exit 2
}
Remove-Module Pester -ErrorAction SilentlyContinue
Import-Module $pester.Path -Force
Write-Host "Pester $($pester.Version)"

$cfg = New-PesterConfiguration
$cfg.Run.Path = $Path
$cfg.Run.PassThru = $true
$cfg.Output.Verbosity = 'Detailed'
$result = Invoke-Pester -Configuration $cfg

Write-Host ("TESTS: {0} passed, {1} failed, {2} skipped, {3} not run" -f
    $result.PassedCount, $result.FailedCount, $result.SkippedCount, $result.NotRunCount)
if ($result.FailedCount -gt 0 -or $result.Result -ne 'Passed') { exit 1 }
exit 0
