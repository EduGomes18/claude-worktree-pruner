# claude-worktree-pruner

A Claude Code `SessionStart` hook that cleans up finished git worktrees across every repository under `~/www`, without ever touching work in progress.

## What gets removed

A worktree is removed only when **all** of these hold:

- it is not the repository's main worktree;
- no process has its current directory inside it (`lsof`);
- `git status --porcelain` is empty (no uncommitted or untracked changes);
- its branch's PR is merged or closed, or its HEAD is already in `origin/main`, or it is detached on a commit that exists on a remote branch;
- it is not locked, **or** its lock is older than `PRUNE_WORKTREES_LOCK_TTL_DAYS`.

A worktree whose directory was deleted by hand is pruned. Branches are never deleted.

Locks are the way to protect a fresh worktree (one cut from `origin/main` would otherwise be removed right away). The lock age comes from the `locked` file's mtime, so `git worktree lock <path>` is all that is needed. An expired lock only matters once the worktree also qualifies for removal on its own. When `git worktree remove` refuses, the lock is put back with its original reason.

## Safety

- Every git and `gh` network call is capped at `PRUNE_WORKTREES_NETWORK_TIMEOUT` seconds.
- `GIT_TERMINAL_PROMPT=0`, SSH `BatchMode=yes` and `GH_PROMPT_DISABLED=1`: nothing can stop the run to ask for credentials.
- `git worktree remove` is never forced.

## Usage

```sh
./prune-worktrees.sh            # dry run: prints KEEP / REMOVE with a reason per worktree
./prune-worktrees.sh --apply    # removes what is marked REMOVE
```

| Variable | Default | Meaning |
| --- | --- | --- |
| `PRUNE_WORKTREES_ROOT` | `$HOME/www` | where repositories are searched (depth 3) |
| `PRUNE_WORKTREES_JOBS` | `8` | repositories processed in parallel |
| `PRUNE_WORKTREES_NETWORK_TIMEOUT` | `60` | seconds per `git fetch` / `gh pr list` |
| `PRUNE_WORKTREES_LOCK_TTL_DAYS` | `3` | days after which a lock stops protecting a finished worktree |

Requires macOS (`stat -f`), `git`, `gh` (authenticated), `perl` and `lsof`.

## Hook

In `~/.claude/settings.json`:

```json
{
  "hooks": {
    "SessionStart": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "nohup \"$HOME/.claude/scripts/prune-worktrees.sh\" --apply > \"$HOME/.claude/logs/prune-worktrees.log\" 2>&1 &"
          }
        ]
      }
    ]
  }
}
```

Link the script from this repository so the hook runs the versioned copy:

```sh
ln -sf "$PWD/prune-worktrees.sh" "$HOME/.claude/scripts/prune-worktrees.sh"
```

## Credits

The lock expiry, network timeouts and no-prompt git environment were inspired by the worktree cleanup in [termhub](https://github.com/engenhariainversa/termhub).
