## Custom path classification

`Invoke-DiskAnalysis.ps1 -CustomPath` checks existence, protection, reparse points, size, file-type
breakdown, executables/libraries, config/data/document files, running processes whose image lives
there and Windows services referencing it.
- **Critical** (refused): protected/ancestor path, missing path, symlink/junction, or a running
  program/service depends on it - suggest uninstalling the app properly instead.
- **Safe**: only disposable types (`.tmp .log .dmp .etl .old .bak .chk`) and nothing using it.
- **Attention**: everything else. Spell out the notes so the user can decide.

Git-aware: when the custom path is a git repo or worktree (`.git` folder or file), the note starts
with its state - kind (repo / worktree with its parent repo / submodule), current branch, uncommitted
changes (`git status --porcelain`), git-ignored files that no remote has (`--ignored`; regenerable
entries such as `node_modules`, `.venv`, `dist`, `__pycache__`, `*.log` do not count), commits on any local branch that no remote has
(`git rev-list --count --branches --not --remotes`), stash entries (repos only; a worktree's stash
belongs to the parent repo, which is kept), remotes, and linked worktrees outside the folder.
- Repo: clean + every branch pushed + no stash + a remote -> Attention, "recoverable from <remote>",
  `GitRisk = 'None'`.
- Repo with uncommitted changes, ignored files such as `.env` or a local database, unpushed commits, stash, no remote, linked worktrees elsewhere, or a
  state git could not read -> still Attention, note prefixed `WORK WILL BE LOST:`, `GitRisk = 'Loss'`.
- Worktree: loss only for uncommitted changes or commits reachable only from a detached HEAD (its
  branches live in the parent repo); unpushed branch commits are reported as kept in the parent.
- A folder inside a repo's working tree (Kind `InsideRepo`): loss when files under it have uncommitted
  changes or ignored files that no remote has; otherwise the note names the repo.
- Every repo/worktree nested below the path is checked, at any depth (e.g. `workspace\org\repo`, or a
  vendored clone inside a repo): the note says how many it holds and which would lose work
  (`GitRisk = 'Loss'` when any would). No separate items are created.
Git is only read (`GIT_OPTIONAL_LOCKS=0`; discovery never climbs above the path, except one
`rev-parse --show-toplevel` to find an enclosing repo), with UTF-8 output so non-ASCII paths work.
Plan fields: `GitRisk`, `GitKind` (`Repo`/`Worktree`/`Submodule`/empty), `GitParent`, `GitState`.

Never classify a folder as disposable by its name alone. If a custom path looks like an app's data
folder, say so and recommend the app's own cleanup or uninstall.

