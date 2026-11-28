BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force
    Import-Module (Join-Path $ScriptsDir 'DiskCleaner.CleanMgr.psm1') -Force
    . $TargetsFile

    # Registry only under HKCU:\Software\wdc-tests-<guid>. Never HKLM; cleanmgr.exe is never started
    # (Start-CleanMgrProcess is mocked inside the module in every test that can reach it).
    $script:regBase = 'HKCU:\Software\wdc-tests-{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 12)
    $script:keyRoot = Join-Path $regBase 'VolumeCaches'
    $script:handlers = @('Windows Upgrade Log Files', 'Temporary Setup Files', 'DownloadsFolder')
    $script:flag = 'StateFlags0651'

    function Reset-FakeVolumeCaches {
        if (Test-Path -LiteralPath $regBase) { Remove-Item -LiteralPath $regBase -Recurse -Force }
        foreach ($h in $handlers) { New-Item -Path (Join-Path $keyRoot $h) -Force | Out-Null }
    }
    function Get-Flag([string]$Handler) {
        $k = Get-Item -LiteralPath (Join-Path $keyRoot $Handler)
        return $k.GetValue($flag)
    }
}

AfterAll {
    if ($regBase -like 'HKCU:\Software\wdc-tests-*' -and (Test-Path -LiteralPath $regBase)) {
        Remove-Item -LiteralPath $regBase -Recurse -Force
    }
}

Describe 'CleanMgr catalog items' {
    It 'defines <Key> with handler <Handler>' -ForEach @(
        @{ Key = 'CM-UPGLOGS'; Handler = 'Windows Upgrade Log Files'; Category = 'Windows Update' }
        @{ Key = 'CM-SETUPTMP'; Handler = 'Temporary Setup Files'; Category = 'Windows temp' }
    ) {
        $t = @($DiskCleanerTargets | Where-Object Key -eq $Key)
        $t.Count | Should -Be 1
        $t[0].Handler | Should -Be $Handler
        $t[0].Method | Should -Be 'CleanMgr'
        $t[0].Scope | Should -Be 'System'
        $t[0].Risk | Should -Be 'Safe'
        $t[0].Category | Should -Be $Category
    }
    It 'has only the two CM-* keys' {
        @($DiskCleanerTargets | Where-Object { $_.Key -like 'CM-*' -or $_.Method -eq 'CleanMgr' }).Count | Should -Be 2
    }
}

Describe 'CleanMgr module constants' {
    It 'uses slot 0651 and the VolumeCaches key root' {
        (Get-CleanMgrSlot) | Should -Be '0651'
        (Get-CleanMgrKeyRoot) | Should -Be 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'
    }
}

Describe 'Test-CleanMgrHandler and Get-CleanMgrForeignFlags' {
    BeforeEach { Reset-FakeVolumeCaches }

    It 'finds an existing handler key' { Test-CleanMgrHandler -Handler 'Temporary Setup Files' -KeyRoot $keyRoot | Should -BeTrue }
    It 'reports a missing handler key' { Test-CleanMgrHandler -Handler 'No Such Handler' -KeyRoot $keyRoot | Should -BeFalse }
    It 'refuses a handler name that leaves its key (<Name>)' -ForEach @(
        @{ Name = '..\VolumeCaches' }, @{ Name = 'Temporary Setup Files\..' }, @{ Name = 'Temp*' }, @{ Name = '' }
    ) { Test-CleanMgrHandler -Handler $Name -KeyRoot $keyRoot | Should -BeFalse }

    It 'lists handlers outside the approved list that already carry the slot value' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'DownloadsFolder') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Temporary Setup Files') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        $f = @(Get-CleanMgrForeignFlags -Approved @('Temporary Setup Files') -KeyRoot $keyRoot)
        $f | Should -Be @('DownloadsFolder')
    }
    It 'returns nothing when no other handler carries the slot value' {
        @(Get-CleanMgrForeignFlags -Approved @('Temporary Setup Files') -KeyRoot $keyRoot).Count | Should -Be 0
    }
}

Describe 'Invoke-CleanMgrRun' {
    BeforeEach {
        Reset-FakeVolumeCaches
        $script:seen = @{ Calls = 0; Upg = $null; Setup = $null; Downloads = 'unset' }
        $seenRef = $script:seen
        $rootRef = $keyRoot
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess {
            $seenRef.Calls++
            $seenRef.Upg = (Get-Item -LiteralPath (Join-Path $rootRef 'Windows Upgrade Log Files')).GetValue('StateFlags0651')
            $seenRef.Setup = (Get-Item -LiteralPath (Join-Path $rootRef 'Temporary Setup Files')).GetValue('StateFlags0651')
            $seenRef.Downloads = (Get-Item -LiteralPath (Join-Path $rootRef 'DownloadsFolder')).GetValue('StateFlags0651')
            return 0
        }.GetNewClosure()
    }

    It 'sets DWORD 2 during the run and removes the values afterwards' {
        $r = Invoke-CleanMgrRun -Handlers @('Windows Upgrade Log Files', 'Temporary Setup Files') -KeyRoot $keyRoot
        $r.Status | Should -Be 'Done'
        $seen.Calls | Should -Be 1
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 1 -Exactly -ParameterFilter { $Slot -eq '0651' }
        $seen.Upg | Should -Be 2
        $seen.Setup | Should -Be 2
        $seen.Downloads | Should -BeNullOrEmpty
        Get-Flag 'Windows Upgrade Log Files' | Should -BeNullOrEmpty
        Get-Flag 'Temporary Setup Files' | Should -BeNullOrEmpty
        $r.FreedBytes | Should -BeGreaterOrEqual 0
    }
    It 'writes the value as a DWORD' {
        $kindRef = @{}
        $rootRef = $keyRoot
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess {
            $kindRef.Kind = (Get-Item -LiteralPath (Join-Path $rootRef 'Temporary Setup Files')).GetValueKind('StateFlags0651')
            0
        }.GetNewClosure()
        $null = Invoke-CleanMgrRun -Handlers @('Temporary Setup Files') -KeyRoot $keyRoot
        $kindRef.Kind | Should -Be ([Microsoft.Win32.RegistryValueKind]::DWord)
    }
    It 'restores a value that existed before the run' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Temporary Setup Files') -Name $flag -Value 7 -PropertyType DWord | Out-Null
        $r = Invoke-CleanMgrRun -Handlers @('Windows Upgrade Log Files', 'Temporary Setup Files') -KeyRoot $keyRoot
        $r.Status | Should -Be 'Done'
        $seen.Setup | Should -Be 2
        Get-Flag 'Temporary Setup Files' | Should -Be 7
        (Get-Item -LiteralPath (Join-Path $keyRoot 'Temporary Setup Files')).GetValueKind($flag) | Should -Be ([Microsoft.Win32.RegistryValueKind]::DWord)
        Get-Flag 'Windows Upgrade Log Files' | Should -BeNullOrEmpty
    }
    It 'restores and removes the values when the process throws' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Temporary Setup Files') -Name $flag -Value 7 -PropertyType DWord | Out-Null
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { throw 'boom' }
        $r = Invoke-CleanMgrRun -Handlers @('Windows Upgrade Log Files', 'Temporary Setup Files') -KeyRoot $keyRoot
        $r.Status | Should -Be 'Error'
        $r.Detail | Should -Match 'boom'
        Get-Flag 'Temporary Setup Files' | Should -Be 7
        Get-Flag 'Windows Upgrade Log Files' | Should -BeNullOrEmpty
    }
    It 'reports an error for a non-zero exit code and still restores' {
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { 5 }
        $r = Invoke-CleanMgrRun -Handlers @('Temporary Setup Files') -KeyRoot $keyRoot
        $r.Status | Should -Be 'Error'
        $r.Detail | Should -Match 'exit 5'
        Get-Flag 'Temporary Setup Files' | Should -BeNullOrEmpty
    }
    It 'reports a timeout, leaves the process running and still restores' {
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { -1 }
        $r = Invoke-CleanMgrRun -Handlers @('Temporary Setup Files') -KeyRoot $keyRoot -TimeoutSec 5
        $r.Status | Should -Be 'Error'
        $r.Detail | Should -Match 'still running'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 1 -Exactly -ParameterFilter { $TimeoutSec -eq 5 }
        Get-Flag 'Temporary Setup Files' | Should -BeNullOrEmpty
    }
    It 'refuses when a non-approved handler already carries the slot value' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'DownloadsFolder') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        $r = Invoke-CleanMgrRun -Handlers @('Windows Upgrade Log Files') -KeyRoot $keyRoot
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match 'DownloadsFolder'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Get-Flag 'Windows Upgrade Log Files' | Should -BeNullOrEmpty
        Get-Flag 'DownloadsFolder' | Should -Be 2
    }
    It 'refuses a handler whose key does not exist' {
        $r = Invoke-CleanMgrRun -Handlers @('No Such Handler') -KeyRoot $keyRoot
        $r.Status | Should -Be 'Refused'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Test-Path -LiteralPath (Join-Path $keyRoot 'No Such Handler') | Should -BeFalse
    }
    It 'refuses an empty handler list' {
        $r = Invoke-CleanMgrRun -Handlers @() -KeyRoot $keyRoot
        $r.Status | Should -Be 'Refused'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
    }
    It 'writes nothing in dry-run' {
        $r = Invoke-CleanMgrRun -Handlers @('Windows Upgrade Log Files', 'Temporary Setup Files') -KeyRoot $keyRoot -DryRun
        $r.Status | Should -Be 'DryRun'
        $r.Detail | Should -Match 'would run: cleanmgr /sagerun:0651'
        $r.Detail | Should -Match 'Windows Upgrade Log Files'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Get-Flag 'Windows Upgrade Log Files' | Should -BeNullOrEmpty
        Get-Flag 'Temporary Setup Files' | Should -BeNullOrEmpty
    }
    It 'restores every value and still returns a result when every audit write throws' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Temporary Setup Files') -Name $flag -Value 7 -PropertyType DWord | Out-Null
        Mock -ModuleName DiskCleaner.CleanMgr Write-AuditLog { throw 'disk full' }
        $dir = New-TestRoot
        try {
            $w = New-AuditLog -Path (Join-Path $dir 'audit.csv')
            try {
                $r = Invoke-CleanMgrRun -Handlers @('Windows Upgrade Log Files', 'Temporary Setup Files') -KeyRoot $keyRoot -Audit $w
            } finally { $w.Dispose() }
        } finally { Remove-TestRoot $dir }
        $r | Should -Not -BeNullOrEmpty
        $r.Status | Should -BeIn @('Done', 'Error')
        Get-Flag 'Windows Upgrade Log Files' | Should -BeNullOrEmpty
        Get-Flag 'Temporary Setup Files' | Should -Be 7
    }
    It 'restores every value and still returns a result when the audit writer is disposed' {
        $dir = New-TestRoot
        try {
            $w = New-AuditLog -Path (Join-Path $dir 'audit.csv')
            $w.Dispose()
            $r = Invoke-CleanMgrRun -Handlers @('Windows Upgrade Log Files', 'Temporary Setup Files') -KeyRoot $keyRoot -Audit $w
        } finally { Remove-TestRoot $dir }
        $r | Should -Not -BeNullOrEmpty
        Get-Flag 'Windows Upgrade Log Files' | Should -BeNullOrEmpty
        Get-Flag 'Temporary Setup Files' | Should -BeNullOrEmpty
    }
    It 'restores the other handlers when one restore fails' {
        # Pester 6 has no fallback to the real command for a filtered mock, so one mock fails the first
        # handler and removes the value (none existed before) for the others.
        Mock -ModuleName DiskCleaner.CleanMgr Restore-CleanMgrValue {
            if ($Previous.Handler -eq 'Windows Upgrade Log Files') { throw 'access denied' }
            Remove-ItemProperty -LiteralPath $Previous.Path -Name $Name -Force -ErrorAction Stop
            'removed the value this run created'
        }
        $dir = New-TestRoot
        try {
            $csv = Join-Path $dir 'audit.csv'
            $w = New-AuditLog -Path $csv
            try {
                $r = Invoke-CleanMgrRun -Handlers @('Windows Upgrade Log Files', 'Temporary Setup Files', 'DownloadsFolder') -KeyRoot $keyRoot -Audit $w
            } finally { $w.Dispose() }
            $rows = @(Import-Csv -LiteralPath $csv | Where-Object Action -eq 'RegistryRestore')
            $rows.Count | Should -Be 3
            @($rows | Where-Object Result -eq 'Error').Count | Should -Be 1
        } finally { Remove-TestRoot $dir }
        $r.Status | Should -Be 'Error'
        $r.Detail | Should -Match 'access denied'
        Get-Flag 'Temporary Setup Files' | Should -BeNullOrEmpty
        Get-Flag 'DownloadsFolder' | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Restore-CleanMgrValue -Times 3 -Exactly
    }
    It 'logs one RegistrySet and one RegistryRestore line per value' {
        $dir = New-TestRoot
        try {
            $csv = Join-Path $dir 'audit.csv'
            $w = New-AuditLog -Path $csv
            try {
                $null = Invoke-CleanMgrRun -Handlers @('Windows Upgrade Log Files', 'Temporary Setup Files') -KeyRoot $keyRoot `
                    -Audit $w -Phase 'Execute' -Ids @('7', '8')
            } finally { $w.Dispose() }
            $rows = @(Import-Csv -LiteralPath $csv)
            @($rows | Where-Object Action -eq 'RegistrySet').Count | Should -Be 2
            @($rows | Where-Object Action -eq 'RegistryRestore').Count | Should -Be 2
            foreach ($row in $rows) {
                $row.Phase | Should -Be 'Execute'
                $row.TargetId | Should -Be '7+8'
                $row.Path | Should -BeLike '*\StateFlags0651'
            }
        } finally { Remove-TestRoot $dir }
    }
}

Describe 'Analysis wiring for CleanMgr items' {
    # Copied scripts folder with a one-item catalog; Import-Module is mocked so the copy keeps using the
    # modules loaded here. Test-CleanMgrHandler is mocked: the analysis never needs the real HKLM key.
    BeforeAll {
        $base = New-TestRoot
        $copy = Join-Path $base 'scripts'
        Copy-Item -LiteralPath $ScriptsDir -Destination $copy -Recurse
        $catalog = "`$DiskCleanerTargets = @( @{ Key='CM-FAKE'; Scope='System'; Category='Test'; Path=''; Method='CleanMgr'; Handler='Fake Handler'; Risk='Safe'; Note='Fake.' } )"
        Set-Content -LiteralPath (Join-Path $copy 'DiskCleaner.Targets.ps1') -Value $catalog -Encoding UTF8
        Import-Module (Join-Path $ScriptsDir 'DiskCleaner.Containers.psm1') -Force
        Mock Import-Module { }
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { throw 'must not run' }

        function Get-FakePlanItem([string]$Tag) {
            $run = Join-Path $base "run-$Tag"
            New-Item -ItemType Directory -Path $run | Out-Null
            $null = & (Join-Path $copy 'Invoke-DiskAnalysis.ps1') -SkipContainers -SkipBigFolders -OutDir $run *>&1
            return @((Get-Content -LiteralPath (Join-Path $run 'plan.json') -Raw | ConvertFrom-Json).Items | Where-Object Key -eq 'CM-FAKE')
        }
    }
    AfterAll { Remove-TestRoot $base }

    It 'adds a CleanMgr item with unknown size when elevated and the handler exists' {
        Mock Test-IsAdmin { $true }
        Mock Test-CleanMgrHandler { $Handler -eq 'Fake Handler' }
        $items = Get-FakePlanItem 'admin'
        $items.Count | Should -Be 1
        $items[0].Method | Should -Be 'CleanMgr'
        $items[0].Path | Should -Be 'cleanmgr:Fake Handler'
        $items[0].SizeBytes | Should -Be 0
        $items[0].Risk | Should -Be 'Safe'
        $items[0].Note | Should -Match 'gain unknown, measured by the free-space delta'
    }
    It 'adds a ReportOnly Attention row when not elevated' {
        Mock Test-IsAdmin { $false }
        Mock Test-CleanMgrHandler { $true }
        $items = Get-FakePlanItem 'user'
        $items.Count | Should -Be 1
        $items[0].Method | Should -Be 'ReportOnly'
        $items[0].Risk | Should -Be 'Attention'
        $items[0].Note | Should -BeLike '*Skipped: needs an elevated shell.'
    }
    It 'adds no item when the handler key is missing' {
        Mock Test-IsAdmin { $true }
        Mock Test-CleanMgrHandler { $false }
        @(Get-FakePlanItem 'missing').Count | Should -Be 0
    }
}

Describe 'Cleanup wiring for CleanMgr items' {
    # The real cleanup script runs in-process in -DryRun mode on a hand-written plan. Invoke-CleanMgrRun
    # is mocked to record what the script passes; Start-CleanMgrProcess is mocked as a second guard.
    BeforeAll {
        $base = New-TestRoot
        Import-Module (Join-Path $ScriptsDir 'DiskCleaner.Containers.psm1') -Force
        Mock Import-Module { }
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { throw 'must not run' }

        function New-FakePlan([string]$Tag, [object[]]$Items) {
            $run = Join-Path $base "run-$Tag"
            New-Item -ItemType Directory -Path $run | Out-Null
            $p = Join-Path $run 'plan.json'
            [pscustomobject]@{ CreatedAt = (Get-Date).ToString('o'); Items = $Items } | ConvertTo-Json -Depth 5 |
                Set-Content -LiteralPath $p -Encoding UTF8
            return $p
        }
        function New-CmItem([int]$Id, [string]$Key, [string]$Handler) {
            [pscustomobject]@{ Id = $Id; Key = $Key; Category = 'Test'; Path = "cleanmgr:$Handler"; Handler = $Handler
                Risk = 'Safe'; Method = 'CleanMgr'; SizeBytes = 0; Source = 'BuiltIn'; IndividualApproval = $false; Note = '' }
        }
        function Get-RunResult([string]$PlanPath) {
            Get-Content -LiteralPath (Join-Path (Split-Path -Parent $PlanPath) 'dryrun.json') -Raw | ConvertFrom-Json
        }
    }
    AfterAll { Remove-TestRoot $base }

    BeforeEach {
        Mock Test-IsAdmin { $true }
        Mock Invoke-CleanMgrRun {
            [pscustomobject]@{ Status = 'DryRun'; Detail = 'would run: cleanmgr /sagerun:0651 (handlers: mocked)'; FreedBytes = [int64]0 }
        }
    }

    It 'runs once for every approved CM item with handler names from the catalog' {
        # plan.json carries tampered handler names; the catalog ones must be used.
        $plan = New-FakePlan 'once' @((New-CmItem 1 'CM-UPGLOGS' 'DownloadsFolder'), (New-CmItem 2 'CM-SETUPTMP' 'Evil\..\Key'))
        $out = & (Join-Path $ScriptsDir 'Invoke-DiskCleanup.ps1') -PlanPath $plan -Approve 1, 2 -DryRun *>&1 | Out-String
        Should -Invoke Invoke-CleanMgrRun -Times 1 -Exactly
        Should -Invoke Invoke-CleanMgrRun -Times 1 -Exactly -ParameterFilter {
            $DryRun -and $Phase -eq 'DryRun' -and (@($Handlers | Sort-Object) -join '|') -eq 'Temporary Setup Files|Windows Upgrade Log Files' -and
            (@($Ids) -join '+') -eq '1+2'
        }
        $out | Should -Match 'unknown \(cleanmgr\)'
        $out | Should -Match 'would run: cleanmgr /sagerun:0651'
        $res = Get-RunResult $plan
        @($res.Items | Where-Object Id -eq 2)[0].Detail | Should -Match 'ran together with item 1'
        @($res.Items | ForEach-Object Status) | Should -Be @('DryRun', 'DryRun')
    }
    It 'refuses an item whose key is not a CleanMgr catalog entry' {
        $plan = New-FakePlan 'unknown' @((New-CmItem 1 'CM-NOPE' 'Temporary Setup Files'))
        $null = & (Join-Path $ScriptsDir 'Invoke-DiskCleanup.ps1') -PlanPath $plan -Approve 1 -DryRun *>&1
        Should -Invoke Invoke-CleanMgrRun -Times 0 -Exactly
        @((Get-RunResult $plan).Items)[0].Status | Should -Be 'Refused'
    }
    It 'skips CM items without elevation' {
        Mock Test-IsAdmin { $false }
        $plan = New-FakePlan 'user' @((New-CmItem 1 'CM-UPGLOGS' 'Windows Upgrade Log Files'))
        $null = & (Join-Path $ScriptsDir 'Invoke-DiskCleanup.ps1') -PlanPath $plan -Approve 1 -DryRun *>&1
        Should -Invoke Invoke-CleanMgrRun -Times 0 -Exactly
        $r = @((Get-RunResult $plan).Items)[0]
        $r.Status | Should -Be 'Skipped'
        $r.Detail | Should -Be 'Requires elevation'
    }
    It 'runs CM items after Files items' {
        $dir = Join-Path $base 'files-target'
        New-TestFile -Path (Join-Path $dir 'a.tmp') -Size 10 | Out-Null
        $files = [pscustomobject]@{ Id = 2; Key = 'CUSTOM'; Category = 'Test'; Path = $dir; Include = @('*'); MinAgeHours = 0; NoRecurse = $false
            Risk = 'Attention'; Method = 'Files'; SizeBytes = 10; Source = 'Custom'; IndividualApproval = $true; Note = ''
            AllowPersonal = $false; Exclude = @(); ExcludeDirs = @(); GitRisk = 'None'; GitKind = ''; GitParent = ''; GitState = '' }
        $plan = New-FakePlan 'order' @((New-CmItem 1 'CM-UPGLOGS' 'Windows Upgrade Log Files'), $files)
        $null = & (Join-Path $ScriptsDir 'Invoke-DiskCleanup.ps1') -PlanPath $plan -Approve 1, 2 -DryRun *>&1
        @((Get-RunResult $plan).Items | ForEach-Object Id) | Should -Be @(2, 1)
    }
}
