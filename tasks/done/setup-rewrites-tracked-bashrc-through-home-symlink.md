# Task: Setup Rewrites Tracked bash/.bashrc Through the ~/.bashrc Symlink

**Status**: done
**Priority**: high
**Created**: 2026-11-27

## Description

When `~/.bashrc` is a symlink into the repo (`~/.bashrc -> <repo>/bash/.bashrc`, as on this
Linux host), running setup (`setup/configure_shell_profiles.sh`, reached via `setup.sh` and the
local test-env setup in `tests/run-tests.sh`) modifies the **tracked** `bash/.bashrc`:
`set_dotfiles_root "$HOME/.bashrc" "$dotdir"` (`setup/setup_functions.sh`, added in dca2ac8)
writes with `cat "$tmp" > "$profile"`, which follows the symlink. The line
`export DOTFILES="${DOTFILES:-$HOME/dotfiles}"` becomes a hardcoded
`export DOTFILES="${DOTFILES:-/home/<user>/dotfiles}"`.

Effects: a dirty working tree after every full test run / setup, a machine-specific path that
can get committed, and `tests/test-cases/test-dotfiles-root.sh` failing 2 assertions afterwards
(it passes on a clean HEAD).

`~/.zshrc` is a regular file here, so it is not affected; the same bug applies to it whenever
it is a symlink into the repo.

## Acceptance Criteria

- [x] Running `setup/configure_shell_profiles.sh` (and the full `tests/run-tests.sh`) when
      `~/.bashrc` and/or `~/.zshrc` are symlinks into the repo leaves `bash/.bashrc` and
      `zsh/.zshrc` byte-identical (`git status` clean for them).
- [x] When a profile is a symlink into the repo, `set_dotfiles_root` does not write through it
      (it skips with a `log_trace`, or the tracked file's portable `$HOME/dotfiles` default is
      accepted as correct). It never replaces the symlink with a regular file.
- [x] Regular-file profiles keep the current behaviour (pin the setup path, migrate older
      profiles, idempotent).
- [x] A regression test in `tests/test-cases/test-dotfiles-root.sh` (or a new covering test)
      reproduces the symlinked-profile case and fails on the current code.
- [x] `append_or_merge_file` for a symlinked profile is checked for the same write-through
      problem and fixed if affected.
- [x] Full suite passes (`/run-tests --full`), and `git status` is clean afterwards.

## Out of Scope

- Changing how profiles are linked/merged in general, or the DOTFILES/dotdir design from dca2ac8.
- Windows `setup.ps1` (separate, tracked in tasks/failed/).

## Edge Cases / Test Scenarios

- `~/.bashrc` symlinked into the repo; `~/.zshrc` regular file (this host's layout).
- Symlink pointing outside the repo (a user's own file): should still be updated, as now?
  Decide and document; the requirement is only that tracked repo files are never modified.
- Repo cloned somewhere other than `~/dotfiles` with a symlinked profile: `$HOME/dotfiles`
  default would be wrong; DOTFILES must still resolve (e.g. document that the user sets
  DOTFILES, or pin in a non-tracked file).
- Running setup twice: no changes on the second run.

## Implementation Notes

- Guard is "resolves into the dotfiles repo", not "is a symlink": a profile linked to a file
  outside the repo is the user's own and is still pinned (tested). Shared helper
  `_resolves_into` in `setup/setup_functions.sh` follows the link chain by hand (no `readlink -f`,
  for older macOS) and also handles dangling links.
- `set_dotfiles_root` skips linked-into-repo profiles; the tracked `${DOTFILES:-$HOME/dotfiles}`
  default then applies. If the repo is not at `~/dotfiles` it logs a warning to export DOTFILES
  (e.g. in `~/.profile_local.sh`) rather than pinning anywhere: no untracked pin location exists
  that both bash and zsh read before `setenv.sh`, and inventing one is out of scope.
- `append_or_merge_file` was affected only for dangling links (GNU cp refuses them, BSD/macOS cp
  writes through); for a link to the source itself it was a no-op. It now skips any target that
  resolves into the repo `setup_functions.sh` lives in (not the source's parent, which broke
  callers merging files from elsewhere).
- Applies to `setup/setup-remote-vm.sh` too (same functions).
