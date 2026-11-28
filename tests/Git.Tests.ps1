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
        $i.Summary | Should -Match 'worktree prune'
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
}
