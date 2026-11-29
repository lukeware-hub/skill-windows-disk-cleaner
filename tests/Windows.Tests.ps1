BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force
    . $TargetsFile
    $script:profileRoot = (Get-UserProfiles | Select-Object -First 1).FullName
    $script:winItems = @($DiskCleanerTargets | Where-Object { $_.Key -like 'WIN-*' })

    # Catalog path with {U} and '*' filled in so Get-PathProtection can judge it.
    function Get-ConcretePath($Target) {
        return $Target.Path.Replace('{U}', $script:profileRoot).Replace('*', 'Contoso.App_1.0_x64__abc123')
    }
}

Describe 'WIN-* catalog items' {
    It 'defines <Key>' -ForEach @(
        @{ Key = 'WIN-SVCTEMP'; Count = 3 }, @{ Key = 'WIN-LOGS'; Count = 9 }, @{ Key = 'WIN-PANTHER'; Count = 1 }
        @{ Key = 'WIN-SETUPAPI'; Count = 1 }, @{ Key = 'WIN-DEBUG'; Count = 1 }, @{ Key = 'WIN-RDPCACHE'; Count = 1 }
        @{ Key = 'WIN-ELEVDIAG'; Count = 1 }, @{ Key = 'WIN-BURN'; Count = 1 }, @{ Key = 'WIN-STORETEMP'; Count = 3 }
    ) {
        @($DiskCleanerTargets | Where-Object Key -eq $Key).Count | Should -Be $Count
    }
    It 'has only the expected WIN-* keys' {
        @($winItems | ForEach-Object Key | Sort-Object -Unique).Count | Should -Be 9
    }
    It 'never asks for individual approval' {
        @($winItems | Where-Object { $_.ContainsKey('IndividualApproval') -and $_.IndividualApproval }).Count | Should -Be 0
    }
    It 'is Safe except WIN-STORETEMP, which is Attention' {
        foreach ($t in $winItems) {
            $t.Risk | Should -Be $(if ($t.Key -eq 'WIN-STORETEMP') { 'Attention' } else { 'Safe' })
        }
    }
    It 'uses the Files method and carries a note' {
        foreach ($t in $winItems) { $t.ContainsKey('Method') | Should -BeFalse; $t.Note | Should -Not -BeNullOrEmpty }
    }
    It 'never points at a no-impact exclusion (<Bad>)' -ForEach @(
        @{ Bad = 'Prefetch' }, @{ Bad = 'winevt' }, @{ Bad = 'LogFiles\WMI' }, @{ Bad = 'Diagnosis' }
        @{ Bad = 'LocalCache' }, @{ Bad = 'IconCache' }
    ) {
        @($winItems | Where-Object { $_.Path -like "*$Bad*" }).Count | Should -Be 0
    }
    It 'keeps the catalog in step with the allowlist for every System item' {
        foreach ($t in @($winItems | Where-Object Scope -eq 'System')) {
            $prot = Get-PathProtection (Get-ConcretePath $t)
            $prot.Level | Should -Not -Be 'Critical' -Because $t.Path
            $prot.Restriction | Should -Not -BeNullOrEmpty -Because $t.Path
            $inc = if ($t.ContainsKey('Include')) { @($t.Include) } else { @('*') }
            if (@($prot.Restriction.Include) -notcontains '*') {
                foreach ($i in $inc) { @($prot.Restriction.Include) | Should -Contain $i -Because $t.Path }
            }
            $age = if ($t.ContainsKey('MinAgeHours')) { $t.MinAgeHours } else { 0 }
            $age | Should -BeGreaterOrEqual $prot.Restriction.MinAgeHours -Because $t.Path
        }
    }
    It 'keeps the catalog in step with the allowlist for every User item' {
        foreach ($t in @($winItems | Where-Object Scope -eq 'User')) {
            $prot = Get-PathProtection (Get-ConcretePath $t)
            $prot.Level | Should -Not -Be 'Critical' -Because $t.Path
            $prot.Level | Should -Not -Be 'Personal' -Because $t.Path
        }
    }
    It 'blocks a denylisted Store package (<Pkg>)' -ForEach @(
        @{ Pkg = 'Microsoft.WindowsStore_8wekyb3d8bbwe' }, @{ Pkg = 'MicrosoftWindows.Client.CBS_cw5n1h2txyewy' }
        @{ Pkg = 'Microsoft.AAD.BrokerPlugin_cw5n1h2txyewy' }
    ) {
        foreach ($t in @($DiskCleanerTargets | Where-Object Key -eq 'WIN-STORETEMP')) {
            $p = $t.Path.Replace('{U}', $profileRoot).Replace('*', $Pkg)
            (Get-PathProtection $p).Level | Should -Be 'Critical'
        }
    }
    It 'allows an ordinary Store package' {
        foreach ($t in @($DiskCleanerTargets | Where-Object Key -eq 'WIN-STORETEMP')) {
            $p = $t.Path.Replace('{U}', $profileRoot).Replace('*', 'MSTeams_8wekyb3d8bbwe')
            (Get-PathProtection $p).Level | Should -Be 'None'
        }
    }
    It 'documents the no-impact rule in the catalog header' {
        (Get-Content -LiteralPath $TargetsFile -TotalCount 60) -join "`n" | Should -Match 'No-impact rule'
    }
}

Describe 'Built-in Files branch applies the allowlist restriction' {
    # Runs a copy of the scripts folder whose catalog holds one test item, so the product script is
    # untouched. Import-Module is mocked so the copy keeps using the module loaded here, whose allowlist
    # is mocked to one restricted entry for the fake folder.
    BeforeAll {
        $base = New-TestRoot
        $fake = Join-Path $base 'Windows\Logs\Fake'
        foreach ($n in 'old.log', 'old.txt', 'keep.log') { New-TestFile -Path (Join-Path $fake $n) -Size 100 -AgeHours (24 * 40) | Out-Null }
        New-TestFile -Path (Join-Path $fake 'new.log') -Size 100 -AgeHours 1 | Out-Null
        New-TestFile -Path (Join-Path $fake 'sub\old.log') -Size 100 -AgeHours (24 * 40) | Out-Null

        $copy = Join-Path $base 'scripts'
        Copy-Item -LiteralPath $ScriptsDir -Destination $copy -Recurse
        $catalog = "`$DiskCleanerTargets = @( @{ Key='WIN-FAKE'; Scope='System'; Category='Test'; Path='$fake'; MinAgeHours=0; Risk='Safe'; Note='Fake.' } )"
        Set-Content -LiteralPath (Join-Path $copy 'DiskCleaner.Targets.ps1') -Value $catalog -Encoding UTF8
        $run = Join-Path $base 'run'
        New-Item -ItemType Directory -Path $run | Out-Null

        Import-Module (Join-Path $ScriptsDir 'DiskCleaner.Containers.psm1') -Force
        Mock -ModuleName DiskCleaner.Common Get-DeletionAllowlist {
            @(New-AllowEntry -Path $fake -Include @('*.log') -Exclude @('keep.log') -MinAgeHours 720 -NoRecurse $true)
        }.GetNewClosure()
        Mock Import-Module { }
        Reset-ProtectionCache

        $null = & (Join-Path $copy 'Invoke-DiskAnalysis.ps1') -SkipContainers -SkipBigFolders -OutDir $run *>&1
        $item = @((Get-Content -LiteralPath (Join-Path $run 'plan.json') -Raw | ConvertFrom-Json).Items |
            Where-Object Key -eq 'WIN-FAKE')[0]
    }
    AfterAll {
        Reset-ProtectionCache
        Remove-TestRoot $base
    }

    It 'plans the item as a Files item' { $item.Method | Should -Be 'Files' }
    It 'stores the restriction as RequireInclude, Exclude, age and depth' {
        @($item.RequireInclude) | Should -Be @('*.log')
        $item.Exclude | Should -Contain 'keep.log'
        $item.MinAgeHours | Should -Be 720
        $item.NoRecurse | Should -BeTrue
    }
    It 'measures only what the restriction allows' {
        $item.Files | Should -Be 1
        $item.SizeBytes | Should -Be 100
    }
}

Describe 'Non-admin analysis keeps unreadable WIN-* system folders as report-only rows' {
    # Same harness as above (copied scripts, one fake WIN-* System item). Test-IsAdmin and Measure-Target
    # are mocked: the measurement reports no files and a 'Not readable' skip, as an unelevated scan would.
    BeforeAll {
        $base = New-TestRoot
        $fake = Join-Path $base 'Windows\Logs\Fake'
        New-TestFile -Path (Join-Path $fake 'old.log') -Size 100 -AgeHours (24 * 40) | Out-Null
        $copy = Join-Path $base 'scripts'
        Copy-Item -LiteralPath $ScriptsDir -Destination $copy -Recurse
        $catalog = "`$DiskCleanerTargets = @( @{ Key='WIN-FAKE'; Scope='System'; Category='Test'; Path='$fake'; MinAgeHours=0; Risk='Safe'; Note='Fake.' } )"
        Set-Content -LiteralPath (Join-Path $copy 'DiskCleaner.Targets.ps1') -Value $catalog -Encoding UTF8

        Import-Module (Join-Path $ScriptsDir 'DiskCleaner.Containers.psm1') -Force
        Mock -ModuleName DiskCleaner.Common Get-DeletionAllowlist { @(New-AllowEntry -Path $fake -MinAgeHours 0) }.GetNewClosure()
        Mock Import-Module { }
        Mock Measure-Target {
            [pscustomobject]@{ Bytes = [int64]0; Files = 0; Skipped = 1; SkipSummary = '1x Not readable: UnauthorizedAccessException'
                               TopFiles = @(); TopDirs = @(); Newer = @() }
        }
        Reset-ProtectionCache

        function Get-FakePlanItem([bool]$Admin) {
            $script:adminFlag = $Admin
            $run = Join-Path $base ("run-$Admin")
            New-Item -ItemType Directory -Path $run | Out-Null
            $null = & (Join-Path $copy 'Invoke-DiskAnalysis.ps1') -SkipContainers -SkipBigFolders -OutDir $run *>&1
            return @((Get-Content -LiteralPath (Join-Path $run 'plan.json') -Raw | ConvertFrom-Json).Items | Where-Object Key -eq 'WIN-FAKE')
        }
    }
    AfterAll {
        Reset-ProtectionCache
        Remove-TestRoot $base
    }

    It 'adds a ReportOnly Attention row when not elevated' {
        Mock Test-IsAdmin { $false }
        $items = Get-FakePlanItem $false
        $items.Count | Should -Be 1
        $items[0].Method | Should -Be 'ReportOnly'
        $items[0].Risk | Should -Be 'Attention'
        $items[0].Note | Should -BeLike '*Skipped: needs an elevated shell.'
    }
    It 'adds no item when elevated' {
        Mock Test-IsAdmin { $true }
        @(Get-FakePlanItem $true).Count | Should -Be 0
    }
}

Describe 'Invoke-DiskCleanup -RecoverCleanMgr' {
    # Same harness as above (copied scripts, Import-Module mocked). Invoke-CleanMgrRecovery is mocked,
    # so the registry is never read or written; Get-DataRoot points the run folder at a test folder.
    BeforeAll {
        $base = New-TestRoot
        $copy = Join-Path $base 'scripts'
        Copy-Item -LiteralPath $ScriptsDir -Destination $copy -Recurse
        Import-Module (Join-Path $ScriptsDir 'DiskCleaner.Containers.psm1') -Force
        Import-Module (Join-Path $ScriptsDir 'DiskCleaner.CleanMgr.psm1') -Force
        Mock Import-Module { }
        Mock Get-DataRoot { $base }.GetNewClosure()
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { throw 'must not run' }
    }
    AfterAll { Remove-TestRoot $base }
    BeforeEach {
        Mock Invoke-CleanMgrRecovery {
            [pscustomobject]@{ Status = 'Plan'; Detail = 'mocked'; Source = 'Scan'
                Actions = @([pscustomobject]@{ Path = 'HKLM:\Fake\Handler\StateFlags0651'; Action = 'Remove'; From = 'DWord 2'; To = 'absent'; Reason = 'mocked' }) }
        }
    }

    It 'prints the plan without -PlanPath and passes -Confirmed:$false' {
        Mock Test-IsAdmin { $true }
        $out = & (Join-Path $copy 'Invoke-DiskCleanup.ps1') -RecoverCleanMgr *>&1 | Out-String
        $out | Should -Match 'RECOVERY_PLAN=1'
        $out | Should -Match 'RECOVERY_SOURCE=Scan'
        $out | Should -Match ([regex]::Escape('  [Remove] HKLM:\Fake\Handler\StateFlags0651 (DWord 2)'))
        Should -Invoke Invoke-CleanMgrRecovery -Times 1 -Exactly -ParameterFilter {
            $PesterBoundParameters.ContainsKey('Confirmed') -and -not $Confirmed -and $Phase -eq 'Recover' -and $null -ne $Audit
        }
        @(Get-ChildItem -LiteralPath (Join-Path $base 'runs') -Recurse -Filter 'audit.csv').Count | Should -BeGreaterOrEqual 1
    }
    It 'passes -Confirmed with the expected source and action count and prints the result status' {
        Mock Test-IsAdmin { $true }
        Mock Invoke-CleanMgrRecovery { [pscustomobject]@{ Status = 'Done'; Detail = 'mocked'; Source = 'Scan'; Actions = @() } }
        $out = & (Join-Path $copy 'Invoke-DiskCleanup.ps1') -RecoverCleanMgr -Confirmed -ExpectSource Scan -ExpectActions 0 *>&1 | Out-String
        $out | Should -Match 'RECOVERY_RESULT=Done'
        Should -Invoke Invoke-CleanMgrRecovery -Times 1 -Exactly -ParameterFilter {
            [bool]$Confirmed -and $ExpectSource -ceq 'Scan' -and $ExpectActions -eq 0
        }
    }
    It 'refuses -Confirmed without -ExpectSource and -ExpectActions and calls nothing (<Case>)' -ForEach @(
        @{ Case = 'neither'; Extra = @{} }
        @{ Case = 'no -ExpectActions'; Extra = @{ ExpectSource = 'Journal' } }
        @{ Case = 'no -ExpectSource'; Extra = @{ ExpectActions = 2 } }
    ) {
        Mock Test-IsAdmin { $true }
        $out = & (Join-Path $copy 'Invoke-DiskCleanup.ps1') -RecoverCleanMgr -Confirmed @Extra *>&1 | Out-String
        $out | Should -Match '-ExpectSource'
        $out | Should -Match '-ExpectActions'
        $out | Should -Match 'RECOVERY_RESULT=Refused'
        Should -Invoke Invoke-CleanMgrRecovery -Times 0 -Exactly
    }
    It 'requires elevation and never calls the recovery' {
        Mock Test-IsAdmin { $false }
        $out = & (Join-Path $copy 'Invoke-DiskCleanup.ps1') -RecoverCleanMgr *>&1 | Out-String
        $out | Should -Match 'Requires elevation'
        Should -Invoke Invoke-CleanMgrRecovery -Times 0 -Exactly
    }
    It 'rejects plan parameters in recovery mode' {
        { & (Join-Path $copy 'Invoke-DiskCleanup.ps1') -RecoverCleanMgr -Approve 1 *>&1 } | Should -Throw
        Should -Invoke Invoke-CleanMgrRecovery -Times 0 -Exactly
    }
}

Describe 'Analysis reports an unfinished cleanmgr run' {
    # Same harness as above (copied scripts, Import-Module mocked, empty catalog). Get-CleanMgrJournalPath
    # is mocked to a test folder, so the real journal and the registry are never touched.
    BeforeAll {
        $base = New-TestRoot
        $copy = Join-Path $base 'scripts'
        Copy-Item -LiteralPath $ScriptsDir -Destination $copy -Recurse
        Set-Content -LiteralPath (Join-Path $copy 'DiskCleaner.Targets.ps1') -Value '$DiskCleanerTargets = @()' -Encoding UTF8
        Import-Module (Join-Path $ScriptsDir 'DiskCleaner.Containers.psm1') -Force
        Import-Module (Join-Path $ScriptsDir 'DiskCleaner.CleanMgr.psm1') -Force
        Mock Import-Module { }
        $journal = Join-Path $base 'cleanmgr-stateflags-journal.json'
        Mock Get-CleanMgrJournalPath { $journal }.GetNewClosure()

        function Get-JournalPlanItem([string]$Name) {
            $run = Join-Path $base $Name
            New-Item -ItemType Directory -Path $run | Out-Null
            $null = & (Join-Path $copy 'Invoke-DiskAnalysis.ps1') -SkipContainers -SkipBigFolders -OutDir $run *>&1
            return @((Get-Content -LiteralPath (Join-Path $run 'plan.json') -Raw | ConvertFrom-Json).Items | Where-Object Key -eq 'CM-JOURNAL')
        }
    }
    AfterAll { Remove-TestRoot $base }

    It 'adds one ReportOnly CM-JOURNAL row when the journal exists' {
        Set-Content -LiteralPath $journal -Value '{}' -Encoding UTF8
        $items = Get-JournalPlanItem 'run-present'
        $items.Count | Should -Be 1
        $items[0].Method | Should -Be 'ReportOnly'
        $items[0].Risk | Should -Be 'Attention'
        $items[0].Category | Should -Be 'Windows Update'
        $items[0].Path | Should -Be $journal
        $items[0].Note | Should -Be 'A cleanmgr run did not finish: StateFlags0651 values may still be set. The next approved CleanMgr run restores them, or run Invoke-DiskCleanup.ps1 -RecoverCleanMgr (plan first, then -Confirmed).'
    }
    It 'adds no row when the journal is absent' {
        Remove-Item -LiteralPath $journal -Force
        @(Get-JournalPlanItem 'run-absent').Count | Should -Be 0
    }
}
