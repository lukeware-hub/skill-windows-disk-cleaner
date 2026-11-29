BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force
    Import-Module (Join-Path $ScriptsDir 'DiskCleaner.CleanMgr.psm1') -Force
    . $TargetsFile

    # Registry only under HKCU:\Software\wdc-tests-<guid>. Never HKLM; cleanmgr.exe is never started
    # (Start-CleanMgrProcess is mocked inside the module in every test that can reach it).
    $script:regBase = 'HKCU:\Software\wdc-tests-{0}' -f [guid]::NewGuid().ToString('N').Substring(0, 12)
    $script:keyRoot = Join-Path $regBase 'VolumeCaches'
    $script:handlers = @('Fake Handler One', 'Active Setup Temp Folders', 'DownloadsFolder')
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
    It 'defines CM-SETUPTMP with the msdownld.tmp handler (Active Setup Temp Folders)' {
        # 'Temporary Setup Files' is setupcln.dll (Windows upgrade staging), not this item.
        $t = @($DiskCleanerTargets | Where-Object Key -eq 'CM-SETUPTMP')
        $t.Count | Should -Be 1
        $t[0].Handler | Should -Be 'Active Setup Temp Folders'
        $t[0].Method | Should -Be 'CleanMgr'
        $t[0].Scope | Should -Be 'System'
        $t[0].Risk | Should -Be 'Safe'
        $t[0].Category | Should -Be 'Windows temp'
        $t[0].Note | Should -Match 'msdownld\.tmp'
    }
    It 'has only the CM-SETUPTMP key (CM-UPGLOGS fails the no-impact rule)' {
        $cm = @($DiskCleanerTargets | Where-Object { $_.Key -like 'CM-*' -or $_.Method -eq 'CleanMgr' })
        $cm.Count | Should -Be 1
        $cm[0].Key | Should -Be 'CM-SETUPTMP'
        @($DiskCleanerTargets | Where-Object { $_.Handler -in @('Windows Upgrade Log Files', 'Temporary Setup Files') }).Count | Should -Be 0
    }
}

Describe 'CleanMgr module constants' {
    It 'uses slot 0651 and the VolumeCaches key root' {
        (Get-CleanMgrSlot) | Should -Be '0651'
        (Get-CleanMgrKeyRoot) | Should -Be 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\VolumeCaches'
    }
    It 'exports Get-CleanMgrJournalPath' {
        @(Get-Command -Module DiskCleaner.CleanMgr -Name Get-CleanMgrJournalPath -ErrorAction SilentlyContinue).Count | Should -Be 1
    }
}

Describe 'Test-CleanMgrHandler and Get-CleanMgrForeignFlags' {
    BeforeEach { Reset-FakeVolumeCaches }

    It 'finds an existing handler key' { Test-CleanMgrHandler -Handler 'Active Setup Temp Folders' -KeyRoot $keyRoot | Should -BeTrue }
    It 'reports a missing handler key' { Test-CleanMgrHandler -Handler 'No Such Handler' -KeyRoot $keyRoot | Should -BeFalse }
    It 'refuses a handler name that leaves its key (<Name>)' -ForEach @(
        @{ Name = '..\VolumeCaches' }, @{ Name = 'Temporary Setup Files\..' }, @{ Name = 'Temp*' }, @{ Name = '' }
    ) { Test-CleanMgrHandler -Handler $Name -KeyRoot $keyRoot | Should -BeFalse }

    It 'lists handlers outside the approved list that already carry the slot value' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'DownloadsFolder') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Active Setup Temp Folders') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        $f = @(Get-CleanMgrForeignFlags -Approved @('Active Setup Temp Folders') -KeyRoot $keyRoot)
        $f | Should -Be @('DownloadsFolder')
    }
    It 'returns nothing when no other handler carries the slot value' {
        @(Get-CleanMgrForeignFlags -Approved @('Active Setup Temp Folders') -KeyRoot $keyRoot).Count | Should -Be 0
    }
    It 'throws when the key root cannot be listed (fails closed)' {
        Mock -ModuleName DiskCleaner.CleanMgr Get-ChildItem { throw 'access denied' }
        { Get-CleanMgrForeignFlags -Approved @('Active Setup Temp Folders') -KeyRoot $keyRoot } | Should -Throw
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
            $seenRef.Upg = (Get-Item -LiteralPath (Join-Path $rootRef 'Fake Handler One')).GetValue('StateFlags0651')
            $seenRef.Setup = (Get-Item -LiteralPath (Join-Path $rootRef 'Active Setup Temp Folders')).GetValue('StateFlags0651')
            $seenRef.Downloads = (Get-Item -LiteralPath (Join-Path $rootRef 'DownloadsFolder')).GetValue('StateFlags0651')
            return 0
        }.GetNewClosure()
        # The journal always lives in a test folder, never under the real data root.
        $script:jdir = New-TestRoot
        $script:journal = Join-Path $jdir 'cleanmgr-stateflags-journal.json'
        # A unique lock per test, never the real Global name.
        $PSDefaultParameterValues['Invoke-CleanMgrRun:LockName'] = 'Local\wdc-test-{0}' -f [guid]::NewGuid().ToString('N')
    }
    AfterEach {
        $PSDefaultParameterValues.Remove('Invoke-CleanMgrRun:LockName')
        Remove-TestRoot $jdir
    }

    It 'refuses, writes nothing and never starts cleanmgr when the key root cannot be listed' {
        Mock -ModuleName DiskCleaner.CleanMgr Get-ChildItem { throw 'access denied' }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match 'access denied'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        Test-Path -LiteralPath $journal | Should -BeFalse
    }
    It 'refuses when fewer sub-keys are read than the key root holds' {
        $r0 = $keyRoot
        Mock -ModuleName DiskCleaner.CleanMgr Get-ChildItem { @(Get-Item -LiteralPath (Join-Path $r0 'DownloadsFolder')) }.GetNewClosure()
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
    }
    It 'refuses when the values of a sub-key cannot be read' {
        Mock -ModuleName DiskCleaner.CleanMgr Get-ChildItem {
            foreach ($n in 'Fake Handler One', 'Active Setup Temp Folders', 'DownloadsFolder') {
                $o = [pscustomobject]@{ PSChildName = $n }
                $o | Add-Member -MemberType ScriptMethod -Name GetValueNames -Value { throw 'denied' }
                $o
            }
        }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
    }

    It 'journals the previous state during the run and removes the journal afterwards' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Active Setup Temp Folders') -Name $flag -Value 7 -PropertyType DWord | Out-Null
        $jRef = @{ Text = $null }
        $jPath = $journal
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess {
            if (Test-Path -LiteralPath $jPath) { $jRef.Text = Get-Content -LiteralPath $jPath -Raw }
            0
        }.GetNewClosure()
        $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Done'
        $jRef.Text | Should -Not -BeNullOrEmpty
        $j = $jRef.Text | ConvertFrom-Json
        $e = @($j.Entries)
        $e.Count | Should -Be 2
        $s = @($e | Where-Object Handler -eq 'Active Setup Temp Folders')[0]
        $s.Existed | Should -BeTrue
        $s.Kind | Should -Be 'DWord'
        $s.Data | Should -Be 7
        @($e | Where-Object Handler -eq 'Fake Handler One')[0].Existed | Should -BeFalse
        Test-Path -LiteralPath $journal | Should -BeFalse
    }
    It 'restores an orphaned journal first (prior value 7 back, created value removed), then runs' {
        # State left by a run killed after the write: both values are 2, the journal holds what was there before.
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Active Setup Temp Folders') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Fake Handler One') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        @{ Slot = '0651'; Entries = @(
                @{ Handler = 'Active Setup Temp Folders'; Existed = $true; Kind = 'DWord'; Data = 7 }
                @{ Handler = 'Fake Handler One'; Existed = $false; Kind = $null; Data = $null }
            ) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $journal -Encoding UTF8
        $dir = New-TestRoot
        try {
            $csv = Join-Path $dir 'audit.csv'
            $w = New-AuditLog -Path $csv
            try {
                # Same handler again: the restored 7 must be recorded as its previous value, not the leftover 2.
                $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders', 'DownloadsFolder') -KeyRoot $keyRoot -JournalPath $journal -Audit $w
            } finally { $w.Dispose() }
            $orphan = @(Import-Csv -LiteralPath $csv | Where-Object { $_.Action -eq 'RegistryRestore' -and $_.Reason -match 'orphaned journal' })
            $orphan.Count | Should -Be 2
        } finally { Remove-TestRoot $dir }
        $r.Status | Should -Be 'Done'
        $seen.Setup | Should -Be 2
        $seen.Upg | Should -BeNullOrEmpty
        $seen.Downloads | Should -Be 2
        Get-Flag 'Active Setup Temp Folders' | Should -Be 7
        Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
        Get-Flag 'DownloadsFolder' | Should -BeNullOrEmpty
        Test-Path -LiteralPath $journal | Should -BeFalse
    }
    It 'reports an orphaned journal in dry-run without touching it or the registry' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Fake Handler One') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        @{ Slot = '0651'; Entries = @(@{ Handler = 'Fake Handler One'; Existed = $false; Kind = $null; Data = $null }) } |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $journal -Encoding UTF8
        $before = Get-Content -LiteralPath $journal -Raw
        $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One') -KeyRoot $keyRoot -JournalPath $journal -DryRun
        $r.Status | Should -Be 'DryRun'
        $r.Detail | Should -Match 'orphaned journal'
        Get-Content -LiteralPath $journal -Raw | Should -Be $before
        Get-Flag 'Fake Handler One' | Should -Be 2
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
    }
    It 'refuses and keeps an orphaned journal it cannot use (<Case>)' -ForEach @(
        @{ Case = 'bad handler name'; Text = '{"Slot":"0651","Entries":[{"Handler":"..\\x","Existed":false,"Kind":null,"Data":null}]}' }
        @{ Case = 'not JSON'; Text = 'garbage{' }
    ) {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Fake Handler One') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        Set-Content -LiteralPath $journal -Value $Text -Encoding UTF8
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match 'journal'
        $r.Detail | Should -Match '-RecoverCleanMgr'
        Test-Path -LiteralPath $journal | Should -BeTrue
        Get-Flag 'Fake Handler One' | Should -Be 2
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
    }
    It 'refuses a journal from another slot or with an unknown kind and keeps it byte-identical (<Case>)' -ForEach @(
        @{ Case = 'other slot'; Text = '{"Slot":"0652","Entries":[{"Handler":"Fake Handler One","Existed":false,"Kind":null,"Data":null}]}'; Match = "journal slot '0652' is not 0651" }
        @{ Case = 'no slot'; Text = '{"Entries":[{"Handler":"Fake Handler One","Existed":false,"Kind":null,"Data":null}]}'; Match = "journal slot '' is not 0651" }
        @{ Case = 'numeric kind'; Text = '{"Slot":"0651","Entries":[{"Handler":"Fake Handler One","Existed":true,"Kind":"7","Data":7}]}'; Match = "unknown value kind '7' for Fake Handler One" }
        @{ Case = 'kind None'; Text = '{"Slot":"0651","Entries":[{"Handler":"Fake Handler One","Existed":true,"Kind":"None","Data":7}]}'; Match = "unknown value kind 'None' for Fake Handler One" }
        @{ Case = 'kind Unknown'; Text = '{"Slot":"0651","Entries":[{"Handler":"Fake Handler One","Existed":true,"Kind":"Unknown","Data":7}]}'; Match = "unknown value kind 'Unknown' for Fake Handler One" }
        @{ Case = 'lower-case kind'; Text = '{"Slot":"0651","Entries":[{"Handler":"Fake Handler One","Existed":true,"Kind":"dword","Data":7}]}'; Match = "unknown value kind 'dword' for Fake Handler One" }
        @{ Case = 'bogus kind'; Text = '{"Slot":"0651","Entries":[{"Handler":"Fake Handler One","Existed":true,"Kind":"Bogus","Data":7}]}'; Match = "unknown value kind 'Bogus' for Fake Handler One" }
    ) {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Fake Handler One') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        [IO.File]::WriteAllText($journal, $Text)
        $before = [IO.File]::ReadAllBytes($journal)
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match '-RecoverCleanMgr'
        $r.Detail | Should -Match ([regex]::Escape($Match))
        (@([IO.File]::ReadAllBytes($journal)) -join ',') | Should -Be ($before -join ',')
        Get-Flag 'Fake Handler One' | Should -Be 2
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
    }
    It 'treats an orphan entry with no previous value whose handler key is gone as done, then runs' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Active Setup Temp Folders') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        @{ Slot = '0651'; Entries = @(
                @{ Handler = 'Active Setup Temp Folders'; Existed = $true; Kind = 'DWord'; Data = 7 }
                @{ Handler = 'Gone Handler'; Existed = $false; Kind = $null; Data = $null }
            ) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $journal -Encoding UTF8
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Done'
        $seen.Setup | Should -Be 2
        Get-Flag 'Active Setup Temp Folders' | Should -Be 7
        Test-Path -LiteralPath (Join-Path $keyRoot 'Gone Handler') | Should -BeFalse
        Test-Path -LiteralPath $journal | Should -BeFalse
        $seen.Calls | Should -Be 1
    }
    It 'refuses an orphan entry with a previous value whose handler key is gone and never recreates the key' {
        @{ Slot = '0651'; Entries = @(@{ Handler = 'Gone Handler'; Existed = $true; Kind = 'DWord'; Data = 7 }) } |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $journal -Encoding UTF8
        $r = Invoke-CleanMgrRun -Handlers @('DownloadsFolder') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match 'handler key no longer exists'
        Test-Path -LiteralPath (Join-Path $keyRoot 'Gone Handler') | Should -BeFalse
        Test-Path -LiteralPath $journal | Should -BeTrue
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
    }
    It 'refuses when the journal path is a directory and never deletes it (<Case>)' -ForEach @(
        @{ Case = 'run'; Dry = $false }
        @{ Case = 'dry-run'; Dry = $true }
    ) {
        New-Item -ItemType Directory -Path $journal | Out-Null
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -DryRun:$Dry
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match ([regex]::Escape("journal path is a directory: $journal; remove it by hand"))
        Test-Path -LiteralPath $journal -PathType Container | Should -BeTrue
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
    }
    It 'refuses a failed orphan restore with handler, expected value and recovery hint' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Active Setup Temp Folders') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        @{ Slot = '0651'; Entries = @(@{ Handler = 'Active Setup Temp Folders'; Existed = $true; Kind = 'DWord'; Data = 7 }) } |
            ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $journal -Encoding UTF8
        Mock -ModuleName DiskCleaner.CleanMgr Restore-CleanMgrValue { throw 'access denied' }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match '-RecoverCleanMgr'
        $r.Detail | Should -Match ([regex]::Escape('Active Setup Temp Folders: expected 7 (DWord) or absent'))
        $r.Detail | Should -Match 'access denied'
        Test-Path -LiteralPath $journal | Should -BeTrue
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
    }
    It 'refuses before any registry write when the journal cannot be written' {
        New-Item -ItemType Directory -Path $journal | Out-Null   # a folder where the file should go
        $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath (Join-Path $journal 'missing\j.json')
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match 'journal'
        Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
    }

    It 'sets DWORD 2 during the run and removes the values afterwards' {
        $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Done'
        $seen.Calls | Should -Be 1
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 1 -Exactly -ParameterFilter { $Slot -eq '0651' }
        $seen.Upg | Should -Be 2
        $seen.Setup | Should -Be 2
        $seen.Downloads | Should -BeNullOrEmpty
        Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        $r.FreedBytes | Should -BeGreaterOrEqual 0
    }
    It 'writes the value as a DWORD' {
        $kindRef = @{}
        $rootRef = $keyRoot
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess {
            $kindRef.Kind = (Get-Item -LiteralPath (Join-Path $rootRef 'Active Setup Temp Folders')).GetValueKind('StateFlags0651')
            0
        }.GetNewClosure()
        $null = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $kindRef.Kind | Should -Be ([Microsoft.Win32.RegistryValueKind]::DWord)
    }
    It 'restores a value that existed before the run' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Active Setup Temp Folders') -Name $flag -Value 7 -PropertyType DWord | Out-Null
        $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Done'
        $seen.Setup | Should -Be 2
        Get-Flag 'Active Setup Temp Folders' | Should -Be 7
        (Get-Item -LiteralPath (Join-Path $keyRoot 'Active Setup Temp Folders')).GetValueKind($flag) | Should -Be ([Microsoft.Win32.RegistryValueKind]::DWord)
        Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
    }
    It 'restores and removes the values when the process throws' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Active Setup Temp Folders') -Name $flag -Value 7 -PropertyType DWord | Out-Null
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { throw 'boom' }
        $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Error'
        $r.Detail | Should -Match 'boom'
        Get-Flag 'Active Setup Temp Folders' | Should -Be 7
        Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
    }
    It 'reports an error for a non-zero exit code and still restores' {
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { 5 }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Error'
        $r.Detail | Should -Match 'exit 5'
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
    }
    It 'reports a timeout, leaves the process running and still restores' {
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { -1 }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -TimeoutSec 5
        $r.Status | Should -Be 'Error'
        $r.Detail | Should -Match 'still running'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 1 -Exactly -ParameterFilter { $TimeoutSec -eq 5 }
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
    }
    It 'refuses when a non-approved handler already carries the slot value' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'DownloadsFolder') -Name $flag -Value 2 -PropertyType DWord | Out-Null
        $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match 'DownloadsFolder'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
        Get-Flag 'DownloadsFolder' | Should -Be 2
    }
    It 'refuses a handler whose key does not exist' {
        $r = Invoke-CleanMgrRun -Handlers @('No Such Handler') -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Test-Path -LiteralPath (Join-Path $keyRoot 'No Such Handler') | Should -BeFalse
    }
    It 'refuses an empty handler list' {
        $r = Invoke-CleanMgrRun -Handlers @() -KeyRoot $keyRoot -JournalPath $journal
        $r.Status | Should -Be 'Refused'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
    }
    It 'writes nothing in dry-run' {
        $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -DryRun
        $r.Status | Should -Be 'DryRun'
        $r.Detail | Should -Match 'would run: cleanmgr /sagerun:0651'
        $r.Detail | Should -Match 'Fake Handler One'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
    }
    It 'restores every value and still returns a result when every audit write throws' {
        New-ItemProperty -LiteralPath (Join-Path $keyRoot 'Active Setup Temp Folders') -Name $flag -Value 7 -PropertyType DWord | Out-Null
        Mock -ModuleName DiskCleaner.CleanMgr Write-AuditLog { throw 'disk full' }
        $dir = New-TestRoot
        try {
            $w = New-AuditLog -Path (Join-Path $dir 'audit.csv')
            try {
                $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -Audit $w
            } finally { $w.Dispose() }
        } finally { Remove-TestRoot $dir }
        $r | Should -Not -BeNullOrEmpty
        $r.Status | Should -BeIn @('Done', 'Error')
        Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
        Get-Flag 'Active Setup Temp Folders' | Should -Be 7
    }
    It 'restores every value and still returns a result when the audit writer is disposed' {
        $dir = New-TestRoot
        try {
            $w = New-AuditLog -Path (Join-Path $dir 'audit.csv')
            $w.Dispose()
            $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -Audit $w
        } finally { Remove-TestRoot $dir }
        $r | Should -Not -BeNullOrEmpty
        Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
    }
    It 'restores the other handlers when one restore fails' {
        # Pester 6 has no fallback to the real command for a filtered mock, so one mock fails the first
        # handler and removes the value (none existed before) for the others.
        Mock -ModuleName DiskCleaner.CleanMgr Restore-CleanMgrValue {
            if ($Previous.Handler -eq 'Fake Handler One') { throw 'access denied' }
            Remove-ItemProperty -LiteralPath $Previous.Path -Name $Name -Force -ErrorAction Stop
            'removed the value this run created'
        }
        $dir = New-TestRoot
        try {
            $csv = Join-Path $dir 'audit.csv'
            $w = New-AuditLog -Path $csv
            try {
                $r = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders', 'DownloadsFolder') -KeyRoot $keyRoot -JournalPath $journal -Audit $w
            } finally { $w.Dispose() }
            $rows = @(Import-Csv -LiteralPath $csv | Where-Object Action -eq 'RegistryRestore')
            $rows.Count | Should -Be 3
            @($rows | Where-Object Result -eq 'Error').Count | Should -Be 1
        } finally { Remove-TestRoot $dir }
        $r.Status | Should -Be 'Error'
        $r.Detail | Should -Match 'access denied'
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        Get-Flag 'DownloadsFolder' | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Restore-CleanMgrValue -Times 3 -Exactly
        # The failed value is still journaled, so the next run retries its restore.
        Test-Path -LiteralPath $journal | Should -BeTrue
    }
    It 'logs one RegistrySet and one RegistryRestore line per value' {
        $dir = New-TestRoot
        try {
            $csv = Join-Path $dir 'audit.csv'
            $w = New-AuditLog -Path $csv
            try {
                $null = Invoke-CleanMgrRun -Handlers @('Fake Handler One', 'Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal `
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

Describe 'CleanMgr journal and lock' {
    BeforeAll {
        # Holds the named mutex from another runspace on its own thread (mutexes are thread-affine and
        # re-entrant on the owning thread, so the test thread cannot stand in for another run).
        # Returns a holder; Stop-MutexHolder releases it (or, with -Abandon, its thread ends without
        # releasing) and cleans up the runspace and handles.
        if (-not ('WdcTest.Native' -as [type])) {
            Add-Type -Namespace WdcTest -Name Native -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)] public static extern IntPtr OpenThread(int access, bool inherit, int id);
[DllImport("kernel32.dll")] public static extern int GetCurrentThreadId();
'@
        }
        function Start-MutexHolder {
            param([string]$Name, [switch]$Abandon)
            $h = @{
                Ready = [System.Threading.ManualResetEvent]::new($false)
                Release = [System.Threading.ManualResetEvent]::new($false)
                Box = [hashtable]::Synchronized(@{})
                Rs = [runspacefactory]::CreateRunspace()
                Ps = $null; Async = $null
            }
            $h.Rs.ThreadOptions = 'UseNewThread'
            $h.Rs.Open()
            $h.Ps = [powershell]::Create()
            $h.Ps.Runspace = $h.Rs
            $null = $h.Ps.AddScript({
                    param($n, $ready, $release, $box, $abandon)
                    $m = [System.Threading.Mutex]::new($false, $n)
                    if (-not $m.WaitOne(10000)) { $m.Dispose(); return }   # never ready: the caller throws
                    # The handle is kept in $box, so the mutex object outlives this thread when abandoned.
                    $box.Mutex = $m
                    # Native handle to this OS thread (SYNCHRONIZE), signalled only once the thread has
                    # really exited, which is when Windows marks the mutex abandoned.
                    $box.ThreadHandle = [WdcTest.Native]::OpenThread(0x00100000, $false, [WdcTest.Native]::GetCurrentThreadId())
                    $null = $ready.Set()
                    if (-not $abandon) {
                        $null = $release.WaitOne(30000)
                        $m.ReleaseMutex()
                    }
                }).AddArgument($Name).AddArgument($h.Ready).AddArgument($h.Release).AddArgument($h.Box).AddArgument([bool]$Abandon)
            $h.Async = $h.Ps.BeginInvoke()
            if (-not $h.Ready.WaitOne(10000)) { Stop-MutexHolder $h; throw 'mutex holder did not start' }
            if ($Abandon) {
                # The mutex is abandoned only once the owning OS thread has exited. The async handle and
                # Thread.Join are both signalled earlier, so wait on the native thread handle itself.
                $exited = $false
                if ($h.Box.ThreadHandle -and $h.Box.ThreadHandle -ne [IntPtr]::Zero) {
                    $w = [System.Threading.ManualResetEvent]::new($false)
                    try {
                        $w.SafeWaitHandle = [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new($h.Box.ThreadHandle, $true)
                        $h.Box.ThreadHandle = [IntPtr]::Zero   # now owned (and closed) by $w
                        $exited = $w.WaitOne(10000)
                    } finally { $w.Dispose() }
                }
                if (-not $exited) { Stop-MutexHolder $h; throw 'mutex holder thread did not exit' }
            }
            return $h
        }
        function Stop-MutexHolder {
            param($Holder)
            try { $null = $Holder.Release.Set() } catch { }
            try { if ($Holder.Async -and $Holder.Async.AsyncWaitHandle.WaitOne(10000)) { $null = $Holder.Ps.EndInvoke($Holder.Async) } } catch { }
            try { if ($Holder.Box.Mutex) { $Holder.Box.Mutex.Dispose() } } catch { }
            try {
                if ($Holder.Box.ThreadHandle -and $Holder.Box.ThreadHandle -ne [IntPtr]::Zero) {
                    [Microsoft.Win32.SafeHandles.SafeWaitHandle]::new($Holder.Box.ThreadHandle, $true).Dispose()
                }
            } catch { }
            foreach ($d in $Holder.Ps, $Holder.Rs, $Holder.Ready, $Holder.Release) { try { if ($d) { $d.Dispose() } } catch { } }
        }
    }
    BeforeEach {
        Reset-FakeVolumeCaches
        $script:calls = @{ Count = 0 }
        $callsRef = $script:calls
        Mock -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess { $callsRef.Count++; return 0 }.GetNewClosure()
        $script:jdir = New-TestRoot
        $script:journal = Join-Path $jdir 'cleanmgr-stateflags-journal.json'
        $script:lock = 'Local\wdc-test-{0}' -f [guid]::NewGuid().ToString('N')
    }
    AfterEach { Remove-TestRoot $jdir }

    It 'refuses and leaves no journal or temp file when the journal cannot be moved into place' {
        Mock -ModuleName DiskCleaner.CleanMgr Move-CleanMgrJournalFile { throw 'disk full' }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
        $r.Status | Should -Be 'Refused'
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Test-Path -LiteralPath $journal | Should -BeFalse
        Test-Path -LiteralPath "$journal.tmp" | Should -BeFalse
    }
    It 'removes a stale temp journal and runs' {
        Set-Content -LiteralPath "$journal.tmp" -Value '{ not json' -NoNewline
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
        $r.Status | Should -Be 'Done'
        Test-Path -LiteralPath "$journal.tmp" | Should -BeFalse
        Test-Path -LiteralPath $journal | Should -BeFalse
    }
    It 'refuses while another run holds the lock, then runs once it is released' {
        $holder = Start-MutexHolder -Name $lock
        try {
            $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            $r.Status | Should -Be 'Refused'
            $r.Detail | Should -Match 'another disk cleaner run'
            Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
            Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
            Test-Path -LiteralPath $journal | Should -BeFalse
        } finally { Stop-MutexHolder $holder }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
        $r.Status | Should -Be 'Done'
        $calls.Count | Should -Be 1
    }
    It 'takes over an abandoned lock' {
        $holder = Start-MutexHolder -Name $lock -Abandon
        try {
            $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            $r.Status | Should -Be 'Done'
            $calls.Count | Should -Be 1
            Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        } finally { Stop-MutexHolder $holder }
    }
    It 'does not take the lock in dry-run' {
        $holder = Start-MutexHolder -Name $lock
        try {
            $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -DryRun
            $r.Status | Should -Be 'DryRun'
        } finally { Stop-MutexHolder $holder }
    }
    It 'refuses, writes nothing and never starts cleanmgr when the lock cannot be opened' {
        Mock -ModuleName DiskCleaner.CleanMgr Enter-CleanMgrLock { throw 'denied' }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
        $r.Status | Should -Be 'Refused'
        $r.Detail | Should -Match 'denied'
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        Test-Path -LiteralPath $journal | Should -BeFalse
    }
    It 'moves the journal without the overwrite overload (Windows PowerShell 5.1 path, <Case>)' -ForEach @(
        @{ Case = 'no journal yet'; Existing = $false }
        @{ Case = 'journal replaced'; Existing = $true }
    ) {
        Mock -ModuleName DiskCleaner.CleanMgr Test-CleanMgrMoveOverwrite { $false }
        $src = Join-Path $jdir 'j.json.tmp'
        $dst = Join-Path $jdir 'j.json'
        Set-Content -LiteralPath $src -Value 'new' -NoNewline
        if ($Existing) { Set-Content -LiteralPath $dst -Value 'old' -NoNewline }
        InModuleScope DiskCleaner.CleanMgr -Parameters @{ S = $src; D = $dst } { param($S, $D) Move-CleanMgrJournalFile -Source $S -Destination $D }
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Test-CleanMgrMoveOverwrite -Times 1 -Exactly
        Get-Content -LiteralPath $dst -Raw | Should -Be 'new'
        Test-Path -LiteralPath $src | Should -BeFalse
    }
    It 'runs with the Windows PowerShell 5.1 journal move' {
        Mock -ModuleName DiskCleaner.CleanMgr Test-CleanMgrMoveOverwrite { $false }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
        $r.Status | Should -Be 'Done'
        $calls.Count | Should -Be 1
        Should -Invoke -ModuleName DiskCleaner.CleanMgr Test-CleanMgrMoveOverwrite -Times 1 -Exactly
        Test-Path -LiteralPath $journal | Should -BeFalse
    }
    It 'notes the free space when only the second read fails' {
        $n = @{ Reads = 0 }
        Mock -ModuleName DiskCleaner.CleanMgr Get-SystemDriveFreeBytes {
            $n.Reads++
            if ($n.Reads -gt 1) { throw 'drive gone' }
            [int64]1000
        }.GetNewClosure()
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
        $r.Status | Should -Be 'Done'
        $r.FreedBytes | Should -Be 0
        $r.Detail | Should -Match 'free space could not be measured'
        $n.Reads | Should -Be 2
    }
    It 'still runs and restores when the free space cannot be read' {
        Mock -ModuleName DiskCleaner.CleanMgr Get-SystemDriveFreeBytes { throw 'drive gone' }
        $r = Invoke-CleanMgrRun -Handlers @('Active Setup Temp Folders') -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
        $r.Status | Should -Be 'Done'
        $r.FreedBytes | Should -Be 0
        $r.Detail | Should -Match 'free space'
        Get-Flag 'Active Setup Temp Folders' | Should -BeNullOrEmpty
        Test-Path -LiteralPath $journal | Should -BeFalse
        $calls.Count | Should -Be 1
    }

    Context 'Invoke-CleanMgrRecovery' {
        # Same per-test journal, lock and HKCU key root as above. Recovery never starts cleanmgr.
        BeforeAll {
            function Set-Flag([string]$Handler, $Value, [string]$Kind = 'DWord') {
                $p = Join-Path $keyRoot $Handler
                if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null }
                New-ItemProperty -LiteralPath $p -Name $flag -Value $Value -PropertyType $Kind -Force | Out-Null
            }
            function Get-FlagKind([string]$Handler) {
                return (Get-Item -LiteralPath (Join-Path $keyRoot $Handler)).GetValueKind($flag)
            }
            # State left by a run killed after its write: both values are 2; the journal holds 7 / absent.
            function Write-KilledRunState {
                Set-Flag 'Active Setup Temp Folders' 2
                Set-Flag 'Fake Handler One' 2
                @{ Slot = '0651'; Entries = @(
                        @{ Handler = 'Active Setup Temp Folders'; Existed = $true; Kind = 'DWord'; Data = 7 }
                        @{ Handler = 'Fake Handler One'; Existed = $false; Kind = $null; Data = $null }
                    ) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $journal -Encoding UTF8
            }
            # Garbage journal; A = DWORD 2, B = DWORD 7, C = String '2', D = QWORD 2.
            function Write-ScanState {
                Set-Content -LiteralPath $journal -Value 'garbage{' -Encoding UTF8
                Set-Flag 'Fake Handler One' 2
                Set-Flag 'Active Setup Temp Folders' 7
                Set-Flag 'DownloadsFolder' '2' 'String'
                Set-Flag 'QWord Handler' 2 'QWord'
            }
            function Get-Bytes([string]$Path) { return (@([IO.File]::ReadAllBytes($Path)) -join ',') }
            function Get-Action($Result, [string]$Handler) {
                return @($Result.Actions | Where-Object { $_.Path -eq "$(Join-Path $keyRoot $Handler)\$flag" })
            }
        }

        It 'plans a restore from a readable journal and writes nothing' {
            Write-KilledRunState
            $before = Get-Bytes $journal
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            $r.Status | Should -Be 'Plan'
            $r.Source | Should -Be 'Journal'
            @($r.Actions).Count | Should -Be 2
            $a = Get-Action $r 'Active Setup Temp Folders'
            $a.Count | Should -Be 1
            $a[0].Action | Should -Be 'Restore'
            $a[0].From | Should -Be 'DWord 2'
            $a[0].To | Should -Be 'DWord 7'
            $b = Get-Action $r 'Fake Handler One'
            $b[0].Action | Should -Be 'Remove'
            $b[0].To | Should -Be 'absent'
            Get-Flag 'Active Setup Temp Folders' | Should -Be 2
            Get-Flag 'Fake Handler One' | Should -Be 2
            Get-Bytes $journal | Should -Be $before
            Test-Path -LiteralPath "$journal.tmp" | Should -BeFalse
            Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        }
        It 'does not touch a temp journal without -Confirmed' {
            Write-KilledRunState
            Set-Content -LiteralPath "$journal.tmp" -Value 'partial' -NoNewline
            $null = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            Get-Content -LiteralPath "$journal.tmp" -Raw | Should -Be 'partial'
        }
        It 'applies the journal with -Confirmed, removes the journal and temp file and audits each restore' {
            Write-KilledRunState
            Set-Content -LiteralPath "$journal.tmp" -Value 'partial' -NoNewline
            $dir = New-TestRoot
            try {
                $csv = Join-Path $dir 'audit.csv'
                $w = New-AuditLog -Path $csv
                try {
                    $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed -Audit $w
                } finally { $w.Dispose() }
                $rows = @(Import-Csv -LiteralPath $csv | Where-Object Action -eq 'RegistryRestore')
                $rows.Count | Should -Be 2
                foreach ($row in $rows) {
                    $row.Reason | Should -Match '^recovery'
                    $row.Phase | Should -Be 'Recover'
                    $row.Result | Should -Be 'Done'
                }
            } finally { Remove-TestRoot $dir }
            $r.Status | Should -Be 'Done'
            $r.Source | Should -Be 'Journal'
            Get-Flag 'Active Setup Temp Folders' | Should -Be 7
            Get-FlagKind 'Active Setup Temp Folders' | Should -Be ([Microsoft.Win32.RegistryValueKind]::DWord)
            Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
            Test-Path -LiteralPath $journal | Should -BeFalse
            Test-Path -LiteralPath "$journal.tmp" | Should -BeFalse
            Should -Invoke -ModuleName DiskCleaner.CleanMgr Start-CleanMgrProcess -Times 0 -Exactly
        }
        It 'applies the confirmation when the expected source and action count match the state' {
            Write-KilledRunState
            $p = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            $n = @($p.Actions | Where-Object Action -ne 'Keep').Count
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed -ExpectSource $p.Source -ExpectActions $n
            $r.Status | Should -Be 'Done'
            Get-Flag 'Active Setup Temp Folders' | Should -Be 7
        }
        It 'refuses the confirmation when the source changed since the plan (journal corrupted) and writes nothing' {
            Write-KilledRunState
            $p = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            $p.Source | Should -Be 'Journal'
            Set-Content -LiteralPath $journal -Value 'garbage{' -Encoding UTF8
            $before = Get-Bytes $journal
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed -ExpectSource Journal -ExpectActions 2
            $r.Status | Should -Be 'Refused'
            $r.Detail | Should -Match 'changed since the plan'
            $r.Detail | Should -Match 'nothing was written'
            Get-Flag 'Active Setup Temp Folders' | Should -Be 2
            Get-Flag 'Fake Handler One' | Should -Be 2
            Get-Bytes $journal | Should -Be $before
            @(Get-ChildItem -LiteralPath $jdir -Filter '*.unusable-*').Count | Should -Be 0
        }
        It 'refuses the confirmation when the number of planned changes differs and writes nothing' {
            Write-KilledRunState
            $before = Get-Bytes $journal
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed -ExpectSource Journal -ExpectActions 1
            $r.Status | Should -Be 'Refused'
            $r.Detail | Should -Match 'changed since the plan'
            Get-Flag 'Active Setup Temp Folders' | Should -Be 2
            Get-Flag 'Fake Handler One' | Should -Be 2
            Get-Bytes $journal | Should -Be $before
        }
        It 'recovers a journal entry with no previous value whose handler key is gone as done' {
            Set-Flag 'Active Setup Temp Folders' 2
            @{ Slot = '0651'; Entries = @(
                    @{ Handler = 'Active Setup Temp Folders'; Existed = $true; Kind = 'DWord'; Data = 7 }
                    @{ Handler = 'Gone Handler'; Existed = $false; Kind = $null; Data = $null }
                ) } | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $journal -Encoding UTF8
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed -ExpectSource Journal -ExpectActions 2
            $r.Status | Should -Be 'Done'
            Get-Flag 'Active Setup Temp Folders' | Should -Be 7
            Test-Path -LiteralPath (Join-Path $keyRoot 'Gone Handler') | Should -BeFalse
            Test-Path -LiteralPath $journal | Should -BeFalse
        }
        It 'reports Error and keeps the journal for an entry with a previous value whose handler key is gone' {
            @{ Slot = '0651'; Entries = @(@{ Handler = 'Gone Handler'; Existed = $true; Kind = 'DWord'; Data = 7 }) } |
                ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $journal -Encoding UTF8
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed -ExpectSource Journal -ExpectActions 1
            $r.Status | Should -Be 'Error'
            $r.Detail | Should -Match 'handler key no longer exists'
            Test-Path -LiteralPath (Join-Path $keyRoot 'Gone Handler') | Should -BeFalse
            Test-Path -LiteralPath $journal | Should -BeTrue
        }
        It 'refuses plan and confirm when the journal path is a directory and never deletes it' {
            Set-Flag 'Fake Handler One' 2
            New-Item -ItemType Directory -Path $journal | Out-Null
            $p = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            $c = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed -ExpectSource Scan -ExpectActions 1
            foreach ($r in $p, $c) {
                $r.Status | Should -Be 'Refused'
                $r.Detail | Should -Match ([regex]::Escape("journal path is a directory: $journal; remove it by hand"))
            }
            Test-Path -LiteralPath $journal -PathType Container | Should -BeTrue
            Get-Flag 'Fake Handler One' | Should -Be 2
        }
        It 'keeps the journal and reports Error when a journal restore fails' {
            Write-KilledRunState
            Mock -ModuleName DiskCleaner.CleanMgr Restore-CleanMgrValue { throw 'access denied' }
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed
            $r.Status | Should -Be 'Error'
            $r.Detail | Should -Match 'access denied'
            Test-Path -LiteralPath $journal | Should -BeTrue
        }
        It 'plans from a scan when the journal is unusable: Remove only DWORD 2, Keep the rest' {
            Write-ScanState
            $before = Get-Bytes $journal
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            $r.Status | Should -Be 'Plan'
            $r.Source | Should -Be 'Scan'
            $r.Detail | Should -Match 'journal'
            @($r.Actions).Count | Should -Be 4
            (Get-Action $r 'Fake Handler One')[0].Action | Should -Be 'Remove'
            (Get-Action $r 'Fake Handler One')[0].From | Should -Be 'DWord 2'
            foreach ($h in 'Active Setup Temp Folders', 'DownloadsFolder', 'QWord Handler') {
                $k = Get-Action $r $h
                $k.Count | Should -Be 1 -Because $h
                $k[0].Action | Should -Be 'Keep' -Because $h
                $k[0].Reason | Should -Not -BeNullOrEmpty -Because $h
            }
            (Get-Action $r 'DownloadsFolder')[0].From | Should -Be "String '2'"
            Get-Flag 'Fake Handler One' | Should -Be 2
            Get-Bytes $journal | Should -Be $before
        }
        It 'refuses plan and confirm while the journal exists but cannot be read, and keeps it' {
            Write-KilledRunState
            $before = Get-Bytes $journal
            # Another process holds the journal open with no sharing: reading it fails with a sharing violation.
            $fs = [IO.File]::Open($journal, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
            try {
                $p = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
                $c = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed
            } finally { $fs.Dispose() }
            foreach ($r in $p, $c) {
                $r.Status | Should -Be 'Refused'
                $r.Detail | Should -Match 'could not be read'
                $r.Detail | Should -Match 'try again'
                $r.Detail | Should -Match 'nothing was written'
                @($r.Actions).Count | Should -Be 0
            }
            Get-Bytes $journal | Should -Be $before
            Get-Flag 'Active Setup Temp Folders' | Should -Be 2
            Get-Flag 'Fake Handler One' | Should -Be 2
            @(Get-ChildItem -LiteralPath $jdir -Filter '*.unusable-*').Count | Should -Be 0
        }
        It 'removes only the DWORD 2 value with -Confirmed and keeps the unusable journal under a new name' {
            Write-ScanState
            $jbytes = Get-Bytes $journal
            $dir = New-TestRoot
            try {
                $csv = Join-Path $dir 'audit.csv'
                $w = New-AuditLog -Path $csv
                try {
                    $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed -Audit $w
                } finally { $w.Dispose() }
                $rows = @(Import-Csv -LiteralPath $csv | Where-Object Action -eq 'RegistryRestore')
                $rows.Count | Should -Be 1
                $rows[0].Path | Should -Be "$(Join-Path $keyRoot 'Fake Handler One')\$flag"
                $rows[0].Reason | Should -Match '^recovery'
            } finally { Remove-TestRoot $dir }
            $r.Status | Should -Be 'Done'
            $r.Source | Should -Be 'Scan'
            Get-Flag 'Fake Handler One' | Should -BeNullOrEmpty
            Get-Flag 'Active Setup Temp Folders' | Should -Be 7
            Get-FlagKind 'Active Setup Temp Folders' | Should -Be ([Microsoft.Win32.RegistryValueKind]::DWord)
            Get-Flag 'DownloadsFolder' | Should -Be '2'
            Get-FlagKind 'DownloadsFolder' | Should -Be ([Microsoft.Win32.RegistryValueKind]::String)
            Get-Flag 'QWord Handler' | Should -Be 2
            Get-FlagKind 'QWord Handler' | Should -Be ([Microsoft.Win32.RegistryValueKind]::QWord)
            Test-Path -LiteralPath $journal | Should -BeFalse
            $kept = @(Get-ChildItem -LiteralPath $jdir -Filter 'cleanmgr-stateflags-journal.json.unusable-*')
            $kept.Count | Should -Be 1
            $kept[0].Name | Should -Match '^cleanmgr-stateflags-journal\.json\.unusable-\d{8}-\d{6}$'
            Get-Bytes $kept[0].FullName | Should -Be $jbytes
            $r.Detail | Should -Match ([regex]::Escape($kept[0].FullName))
        }
        It 'plans nothing and confirms Done when there is no journal and no value' {
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            $r.Status | Should -Be 'Plan'
            $r.Source | Should -Be 'Scan'
            @($r.Actions).Count | Should -Be 0
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed
            $r.Status | Should -Be 'Done'
            @($r.Actions).Count | Should -Be 0
        }
        It 'refuses -Confirmed while another run holds the lock and writes nothing' {
            Write-KilledRunState
            Set-Content -LiteralPath "$journal.tmp" -Value 'partial' -NoNewline
            $before = Get-Bytes $journal
            $holder = Start-MutexHolder -Name $lock
            try {
                $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed
            } finally { Stop-MutexHolder $holder }
            $r.Status | Should -Be 'Refused'
            $r.Detail | Should -Match 'nothing was written'
            Get-Flag 'Active Setup Temp Folders' | Should -Be 2
            Get-Flag 'Fake Handler One' | Should -Be 2
            Get-Bytes $journal | Should -Be $before
            Get-Content -LiteralPath "$journal.tmp" -Raw | Should -Be 'partial'
        }
        It 'still plans while another run holds the lock and says to confirm later' {
            Write-KilledRunState
            $holder = Start-MutexHolder -Name $lock
            try {
                $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock
            } finally { Stop-MutexHolder $holder }
            $r.Status | Should -Be 'Plan'
            @($r.Actions).Count | Should -Be 2
            $r.Detail | Should -Match ([regex]::Escape('another run holds the lock; confirm later'))
            Get-Flag 'Active Setup Temp Folders' | Should -Be 2
        }
        It 'refuses and keeps the journal when the scan cannot read every handler key' {
            Write-ScanState
            Mock -ModuleName DiskCleaner.CleanMgr Get-ChildItem { throw 'access denied' }
            $r = Invoke-CleanMgrRecovery -KeyRoot $keyRoot -JournalPath $journal -LockName $lock -Confirmed
            $r.Status | Should -Be 'Refused'
            $r.Detail | Should -Match 'access denied'
            Get-Flag 'Fake Handler One' | Should -Be 2
            Test-Path -LiteralPath $journal | Should -BeTrue
        }
        It 'lists every handler holding the slot value with its kind and data (Get-CleanMgrSlotValues)' {
            Write-ScanState
            $v = @(InModuleScope DiskCleaner.CleanMgr -Parameters @{ R = $keyRoot } { param($R) Get-CleanMgrSlotValues -KeyRoot $R })
            $v.Count | Should -Be 4
            $s = @($v | Where-Object Handler -eq 'DownloadsFolder')[0]
            $s.Kind | Should -Be ([Microsoft.Win32.RegistryValueKind]::String)
            $s.Value | Should -Be '2'
            $s.Path | Should -Be (Join-Path $keyRoot 'DownloadsFolder')
        }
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
        # CM-UPGLOGS was removed from the catalog (no-impact rule), so an old plan item is refused.
        $plan = New-FakePlan 'once' @((New-CmItem 1 'CM-SETUPTMP' 'DownloadsFolder'), (New-CmItem 2 'CM-SETUPTMP' 'Evil\..\Key'),
            (New-CmItem 3 'CM-UPGLOGS' 'Windows Upgrade Log Files'))
        $out = & (Join-Path $ScriptsDir 'Invoke-DiskCleanup.ps1') -PlanPath $plan -Approve 1, 2, 3 -DryRun *>&1 | Out-String
        Should -Invoke Invoke-CleanMgrRun -Times 1 -Exactly
        Should -Invoke Invoke-CleanMgrRun -Times 1 -Exactly -ParameterFilter {
            $DryRun -and $Phase -eq 'DryRun' -and (@($Handlers | Sort-Object -Unique) -join '|') -eq 'Active Setup Temp Folders' -and
            (@($Ids) -join '+') -eq '1+2'
        }
        $out | Should -Match 'unknown \(cleanmgr\)'
        $out | Should -Match 'would run: cleanmgr /sagerun:0651'
        $res = Get-RunResult $plan
        @($res.Items | Where-Object Id -eq 2)[0].Detail | Should -Match 'ran together with item 1'
        @($res.Items | Sort-Object Id | ForEach-Object Status) | Should -Be @('DryRun', 'DryRun', 'Refused')
    }
    It 'refuses an item whose key is not a CleanMgr catalog entry' {
        $plan = New-FakePlan 'unknown' @((New-CmItem 1 'CM-NOPE' 'Active Setup Temp Folders'))
        $null = & (Join-Path $ScriptsDir 'Invoke-DiskCleanup.ps1') -PlanPath $plan -Approve 1 -DryRun *>&1
        Should -Invoke Invoke-CleanMgrRun -Times 0 -Exactly
        @((Get-RunResult $plan).Items)[0].Status | Should -Be 'Refused'
    }
    It 'skips CM items without elevation' {
        Mock Test-IsAdmin { $false }
        $plan = New-FakePlan 'user' @((New-CmItem 1 'CM-SETUPTMP' 'Active Setup Temp Folders'))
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
        $plan = New-FakePlan 'order' @((New-CmItem 1 'CM-SETUPTMP' 'Active Setup Temp Folders'), $files)
        $null = & (Join-Path $ScriptsDir 'Invoke-DiskCleanup.ps1') -PlanPath $plan -Approve 1, 2 -DryRun *>&1
        @((Get-RunResult $plan).Items | ForEach-Object Id) | Should -Be @(2, 1)
    }
}
