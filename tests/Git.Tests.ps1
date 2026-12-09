BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-Module $CommonModule -Force
    $root = New-TestRoot
    $remote = Join-Path $root 'remote.git'
    git init --bare -q -b main $remote | Out-Null

    # Seed the remote with one commit on main.
    $seed = Join-Path $root 'seed'
    git init -q -b main $seed | Out-Null
    Set-Content -LiteralPath (Join-Path $seed 'readme.txt') -Value 'hello'
    Invoke-TestGit $seed add -A
    Invoke-TestGit $seed commit -q -m 'first'
    Invoke-TestGit $seed remote add origin $remote
    Invoke-TestGit $seed push -q -u origin main

    function New-Clone([string]$Name, [string]$Parent = $root) {
        $p = Join-Path $Parent $Name
        git clone -q $remote $p 2>&1 | Out-Null
        return $p
    }
}

AfterAll { Remove-TestRoot $root }

Describe 'Get-GitInfo' {
    It 'clean, pushed repo with a remote -> no loss, recoverable from the remote' {
        $p = New-Clone 'clean'
        $i = Get-GitInfo -Path $p
        $i.Kind | Should -Be 'Repo'
        $i.Branch | Should -Be 'main'
        $i.Risk | Should -Be 'None'
        $i.Summary | Should -Match 'recoverable from origin'
        $i.Summary | Should -Not -Match 'WORK WILL BE LOST'
    }

    It 'dirty working tree -> loss' {
        $p = New-Clone 'dirty'
        Set-Content -LiteralPath (Join-Path $p 'new.txt') -Value 'x'
        Add-Content -LiteralPath (Join-Path $p 'readme.txt') -Value 'edit'
        $i = Get-GitInfo -Path $p
        $i.Risk | Should -Be 'Loss'
        $i.Dirty | Should -Be 2
        $i.Summary | Should -Match '^WORK WILL BE LOST:'
        $i.Summary | Should -Match '2 uncommitted change'
    }

    It 'unpushed commit on a branch that is not HEAD -> loss' {
        $p = New-Clone 'unpushed'
        Invoke-TestGit $p checkout -q -b feature
        Set-Content -LiteralPath (Join-Path $p 'f.txt') -Value 'feature'
        Invoke-TestGit $p add -A
        Invoke-TestGit $p commit -q -m 'feature work'
        Invoke-TestGit $p checkout -q main
        $i = Get-GitInfo -Path $p
        $i.Branch | Should -Be 'main'
        $i.Dirty | Should -Be 0
        $i.Unpushed | Should -Be 1
        $i.Risk | Should -Be 'Loss'
        $i.Summary | Should -Match '1 commit\(s\) on local branches that no remote has'
    }

    It 'stash entry -> loss' {
        $p = New-Clone 'stashed'
        Add-Content -LiteralPath (Join-Path $p 'readme.txt') -Value 'wip'
        Invoke-TestGit $p stash -q
        $i = Get-GitInfo -Path $p
        $i.Dirty | Should -Be 0
        $i.Stash | Should -Be 1
        $i.Risk | Should -Be 'Loss'
        $i.Summary | Should -Match '1 stash entry'
    }

    It 'repo without a remote -> loss' {
        $p = Join-Path $root 'solo'
        git init -q -b main $p | Out-Null
        Set-Content -LiteralPath (Join-Path $p 'a.txt') -Value 'a'
        Invoke-TestGit $p add -A
        Invoke-TestGit $p commit -q -m 'only local'
        $i = Get-GitInfo -Path $p
        $i.Risk | Should -Be 'Loss'
        $i.Summary | Should -Match 'no remote'
    }

    It 'clean worktree -> kind Worktree with its parent repo, no loss' {
        $parent = New-Clone 'wtparent'
        $wt = Join-Path $root 'wt-clean'
        Invoke-TestGit $parent worktree add -q -b wtbranch $wt
        $i = Get-GitInfo -Path $wt
        $i.Kind | Should -Be 'Worktree'
        $i.ParentRepo | Should -Be (Get-Item -LiteralPath $parent).FullName
        $i.Branch | Should -Be 'wtbranch'
        $i.Risk | Should -Be 'None'
        $i.Summary | Should -Match 'git worktree of'
        $i.Summary | Should -Match "only this worktree's metadata"
    }

    It 'dirty worktree -> loss' {
        $parent = Join-Path $root 'wtparent'
        $wt = Join-Path $root 'wt-dirty'
        Invoke-TestGit $parent worktree add -q -b wtdirty $wt
        Set-Content -LiteralPath (Join-Path $wt 'scratch.txt') -Value 'x'
        $i = Get-GitInfo -Path $wt
        $i.Kind | Should -Be 'Worktree'
        $i.Risk | Should -Be 'Loss'
        $i.Summary | Should -Match '^WORK WILL BE LOST: git worktree'
    }

    It 'repo with linked worktrees outside its folder -> loss' {
        $i = Get-GitInfo -Path (Join-Path $root 'wtparent')
        $i.Kind | Should -Be 'Repo'
        $i.LinkedWorktrees.Count | Should -Be 2
        $i.Risk | Should -Be 'Loss'
        $i.Summary | Should -Match 'linked worktree'
    }

    It 'returns nothing for a folder without .git' {
        $p = Join-Path $root 'plain'
        New-Item -ItemType Directory -Path $p | Out-Null
        Get-GitInfo -Path $p | Should -BeNullOrEmpty
    }

    It 'never resolves a sub-folder to the enclosing repository' {
        $p = Join-Path (Join-Path $root 'clean') 'sub'
        New-Item -ItemType Directory -Path $p | Out-Null
        Set-Content -LiteralPath (Join-Path $p '.git') -Value 'gitdir: nowhere'
        $i = Get-GitInfo -Path $p
        $i.Risk | Should -Be 'Loss'
        $i.Error | Should -Not -BeNullOrEmpty
    }
}

Describe 'Get-GitSummary' {
    It 'summarizes children of a workspace folder that has losses' {
        $ws = Join-Path $root 'workspace'
        New-Item -ItemType Directory -Path $ws | Out-Null
        New-Clone 'good' $ws | Out-Null
        $bad = New-Clone 'bad' $ws
        Set-Content -LiteralPath (Join-Path $bad 'wip.txt') -Value 'x'
        New-Item -ItemType Directory -Path (Join-Path $ws 'notes') | Out-Null
        $s = Get-GitSummary -Path $ws
        $s.Kind | Should -Be 'Container'
        $s.Risk | Should -Be 'Loss'
        $s.Children.Count | Should -Be 2
        $s.Note | Should -Match '^WORK WILL BE LOST: contains 2 git repo'
        $s.Note | Should -Match '1 would lose work: bad \(1 uncommitted change'
    }

    It 'reports a workspace of clean repos without loss' {
        $ws = Join-Path $root 'workspace-clean'
        New-Item -ItemType Directory -Path $ws | Out-Null
        New-Clone 'one' $ws | Out-Null
        $s = Get-GitSummary -Path $ws
        $s.Risk | Should -Be 'None'
        $s.Note | Should -Match 'all clean and pushed'
    }

    It 'passes a repo through as itself' {
        $s = Get-GitSummary -Path (Join-Path $root 'solo')
        $s.Kind | Should -Be 'Repo'
        $s.Risk | Should -Be 'Loss'
    }

    It 'returns Kind None for a folder without repos' {
        (Get-GitSummary -Path (Join-Path $root 'plain')).Kind | Should -Be 'None'
    }

    It 'does not leak git exit code 128 into $LASTEXITCODE for a folder outside any repo' {
        $global:LASTEXITCODE = 0
        $null = Get-GitSummary -Path (Join-Path $root 'plain')
        $LASTEXITCODE | Should -Not -Be 128
        $LASTEXITCODE | Should -Be 0
    }
}

Describe 'Git checks: ignored files, encoding, failures, state' {
    It 'ignored file no remote has (.env) -> loss; regenerable ignored entries do not count' {
        $p = New-Clone 'ignored-env'
        Set-Content -LiteralPath (Join-Path $p '.git\info\exclude') -Value ".env`nnode_modules/`n*.pyc"
        Set-Content -LiteralPath (Join-Path $p '.env') -Value 'SECRET=1'
        New-TestFile -Path (Join-Path $p 'node_modules\x\a.js') | Out-Null
        New-TestFile -Path (Join-Path $p 'm.pyc') | Out-Null
        $i = Get-GitInfo -Path $p
        $i.Risk | Should -Be 'Loss'
        $i.Ignored | Should -Be 1
        $i.Short | Should -Match '\.env'
        $i.Short | Should -Not -Match 'node_modules'
    }

    It 'only regenerable ignored folders -> no loss' {
        $p = New-Clone 'ignored-regen'
        Set-Content -LiteralPath (Join-Path $p '.git\info\exclude') -Value "node_modules/`n__pycache__/"
        New-TestFile -Path (Join-Path $p 'node_modules\x\a.js') | Out-Null
        New-TestFile -Path (Join-Path $p 'src\__pycache__\a.pyc') | Out-Null
        (Get-GitInfo -Path $p).Risk | Should -Be 'None'
    }

    It 'non-ASCII path is decoded right even with an OEM console code page' {
        $p = New-Clone 'acentuação-João'
        $saved = [Console]::OutputEncoding
        try {
            [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(850)
            $i = Get-GitInfo -Path $p
        } finally { [Console]::OutputEncoding = $saved }
        $i.Error | Should -BeNullOrEmpty
        $i.Risk | Should -Be 'None'
    }

    It 'does not crash when git fails with an empty stderr' {
        $p = Join-Path $root 'silent-fail'
        New-Item -ItemType Directory -Path (Join-Path $p '.git') -Force | Out-Null
        Mock -ModuleName DiskCleaner.Common Invoke-GitRead { [pscustomobject]@{ Code = 1; Out = @(); Err = @() } }
        $i = Get-GitInfo -Path $p
        $i.Risk | Should -Be 'Loss'
        $i.Error | Should -Match 'cannot read'
    }

    It 'State changes when more work appears even though Risk stays Loss' {
        $p = New-Clone 'state-grows'
        Set-Content -LiteralPath (Join-Path $p 'wip.txt') -Value 'x'
        $before = Get-GitSummary -Path $p
        Invoke-TestGit $p add -A
        Invoke-TestGit $p commit -q -m 'local 1'
        Set-Content -LiteralPath (Join-Path $p 'wip2.txt') -Value 'y'
        $after = Get-GitSummary -Path $p
        $before.Risk | Should -Be 'Loss'
        $after.Risk | Should -Be 'Loss'
        $before.State | Should -Not -BeNullOrEmpty
        $after.State | Should -Not -Be $before.State
        (Get-GitSummary -Path $p).State | Should -Be $after.State
    }
}

Describe 'Git checks: enclosing and deeply nested repos' {
    It 'folder inside a repo working tree with uncommitted work -> loss' {
        $p = New-Clone 'enclosing'
        New-Item -ItemType Directory -Path (Join-Path $p 'src') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $p 'src\edit.txt') -Value 'x'
        $s = Get-GitSummary -Path (Join-Path $p 'src')
        $s.Kind | Should -Be 'InsideRepo'
        $s.Risk | Should -Be 'Loss'
        $s.Note | Should -Match 'WORK WILL BE LOST'
    }

    It 'clean folder inside a repo -> no loss, names the repo' {
        $p = New-Clone 'enclosing-clean'
        New-Item -ItemType Directory -Path (Join-Path $p 'empty') -Force | Out-Null
        $s = Get-GitSummary -Path (Join-Path $p 'empty')
        $s.Kind | Should -Be 'InsideRepo'
        $s.Risk | Should -Be 'None'
        $s.Note | Should -Match 'inside git repo'
    }

    It 'repo two levels down in a workspace -> found, loss' {
        $ws = Join-Path $root 'ws-deep'
        New-Item -ItemType Directory -Path (Join-Path $ws 'org') -Force | Out-Null
        $deep = New-Clone 'repo' (Join-Path $ws 'org')
        Invoke-TestGit $deep checkout -q -b local
        Set-Content -LiteralPath (Join-Path $deep 'l.txt') -Value 'l'
        Invoke-TestGit $deep add -A
        Invoke-TestGit $deep commit -q -m 'unpushed'
        $s = Get-GitSummary -Path $ws
        $s.Kind | Should -Be 'Container'
        $s.Risk | Should -Be 'Loss'
        $s.Note | Should -Match 'no remote has'
    }

    It 'nested clone with its own loss inside a clean repo -> repo is loss' {
        $outer = New-Clone 'outer'
        Set-Content -LiteralPath (Join-Path $outer '.git\info\exclude') -Value 'vendor/'
        New-Item -ItemType Directory -Path (Join-Path $outer 'vendor') | Out-Null
        $inner = New-Clone 'lib' (Join-Path $outer 'vendor')
        Set-Content -LiteralPath (Join-Path $inner 'wip.txt') -Value 'x'
        $s = Get-GitSummary -Path $outer
        $s.Kind | Should -Be 'Repo'
        $s.Risk | Should -Be 'Loss'
        $s.Note | Should -Match 'lib'
    }
}

Describe 'Remove-GitWorktreeAdmin' {
    BeforeAll {
        $wp = New-Clone 'prune-parent'
        $wa = Join-Path $root 'prune-a'
        $wb = Join-Path $root 'prune-b'
        Invoke-TestGit $wp worktree add -q -b pa $wa
        Invoke-TestGit $wp worktree add -q -b pb $wb
    }

    It 'refuses while the worktree folder still exists' {
        (Remove-GitWorktreeAdmin -ParentRepo $wp -WorktreePath $wa).Result | Should -Be 'Refused'
        Test-Path -LiteralPath (Join-Path $wp '.git\worktrees\prune-a') | Should -BeTrue
    }

    It 'removes only the deleted worktree admin dir, not one whose folder is offline' {
        Rename-Item -LiteralPath $wb -NewName 'prune-b-offline'
        Remove-Item -LiteralPath $wa -Recurse -Force
        $r = Remove-GitWorktreeAdmin -ParentRepo $wp -WorktreePath $wa
        $r.Result | Should -Be 'Done'
        Test-Path -LiteralPath (Join-Path $wp '.git\worktrees\prune-a') | Should -BeFalse
        Test-Path -LiteralPath (Join-Path $wp '.git\worktrees\prune-b') | Should -BeTrue
    }

    It 'leaves a locked worktree alone' {
        $wc = Join-Path $root 'prune-c'
        Invoke-TestGit $wp worktree add -q -b pc $wc
        Invoke-TestGit $wp worktree lock $wc
        Remove-Item -LiteralPath $wc -Recurse -Force
        (Remove-GitWorktreeAdmin -ParentRepo $wp -WorktreePath $wc).Result | Should -Be 'Skipped'
        Test-Path -LiteralPath (Join-Path $wp '.git\worktrees\prune-c') | Should -BeTrue
    }
}

Describe 'Get-GitDirPrefixes and Get-ChildWorktreesOutside' {
    BeforeAll {
        $pw = Join-Path $root 'prefix-ws'
        New-Item -ItemType Directory -Path (Join-Path $pw 'org') -Force | Out-Null
        $c1 = New-Clone 'c1' $pw
        $c2 = New-Clone 'c2' (Join-Path $pw 'org')
        Invoke-TestGit $c1 worktree add -q -b inwt (Join-Path $pw 'inner-wt')
        $outsideRepo = New-Clone 'outside-repo'
        Invoke-TestGit $outsideRepo worktree add -q -b outwt (Join-Path $pw 'outer-wt')
        $sum = Get-GitSummary -Path $pw
    }

    It 'returns the .git folder of every child repo, never of worktrees' {
        $p = @(Get-GitDirPrefixes -Root $pw -Summary $sum)
        $p | Should -Contain "$c1\.git\"
        $p | Should -Contain "$c2\.git\"
        $p.Count | Should -Be 2
    }

    It 'includes the root itself when it is a repo' {
        $p = @(Get-GitDirPrefixes -Root $c1 -Summary (Get-GitSummary -Path $c1))
        $p | Should -Contain "$c1\.git\"
    }

    It 'returns nothing for a folder without git' {
        $plain = Join-Path $root 'prefix-plain'
        New-Item -ItemType Directory -Path $plain -Force | Out-Null
        @(Get-GitDirPrefixes -Root $plain -Summary (Get-GitSummary -Path $plain)).Count | Should -Be 0
    }

    It 'lists only child worktrees whose parent repo is outside the folder' {
        $w = @(Get-ChildWorktreesOutside -Root $pw -Summary $sum)
        $w.Count | Should -Be 1
        $w[0].Path | Should -Be (Join-Path $pw 'outer-wt')
        $w[0].ParentRepo | Should -Be $outsideRepo
    }
}
