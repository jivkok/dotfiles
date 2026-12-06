# Task: Tmux Use DOTFILES Variable For Helper And Fragment Paths

**Status**: done
**Priority**: medium
**Created**: 2026-10-31

## Description

`tmux/.tmux.conf` currently reaches `bin/tmux-helper.py` through `~/bin` and the platform fragments (`tmux.unix.conf`, `tmux.windows.conf`) through dot-prefixed symlinks in `$HOME`. Both only exist because the config assumes fixed locations. The repo location is now held in `DOTFILES` (exported by the `~/.bashrc` / `~/.zshrc` bootstrap and, on Windows, persisted as a user variable by `setup/setup.ps1`), so the tmux config should reference the repo directly and the extra links go away. This keeps a checkout outside `~/dotfiles` working and removes setup steps. Applies to the tmux config, `tmux/configure_tmux.sh`, the remote-VM scripts, the tests and docs.

## Acceptance Criteria

- [x] `tmux/.tmux.conf` loads the platform fragment with `source-file "$DOTFILES/tmux/tmux.windows.conf"` or `source-file "$DOTFILES/tmux/tmux.unix.conf"` (same `TMUX_PLATFORM` / `OS=Windows_NT` condition as today) and contains no `~/.tmux.unix.conf` / `~/.tmux.windows.conf` reference.
- [x] Before the fragment is sourced, `tmux/.tmux.conf` defines `DOTFILES` as `$HOME/dotfiles` (a `%hidden` config variable, applied at parse time) when it is empty, so a server started without `DOTFILES` still loads the config.
- [x] `tmux/tmux.unix.conf` defines `@th` as `python3 "$DOTFILES/bin/tmux-helper.py"` and `tmux/tmux.windows.conf` defines it as `python "$DOTFILES/bin/tmux-helper.py"` (path quoted so a space in `DOTFILES` works); the `@py` option no longer exists.
- [x] `tmux/.tmux.conf` invokes the helper only as `#(#{@th} <subcommand> ...)` or `run-shell "#{@th} <subcommand>"`; no `~/bin/tmux-helper.py` text remains.
- [x] With `DOTFILES` pointing at a directory whose path contains a space, a tmux server started on `tmux/.tmux.conf` reports the expected `@th` value (unix: starts with `python3`, windows: starts with `python`) and `status-docker` run through `#(#{@th} …)` produces output.
- [x] `tmux/configure_tmux.sh` no longer creates `~/bin/tmux-helper.py`, `~/.tmux.unix.conf` or `~/.tmux.windows.conf`; it still links `~/.tmux.conf` and `~/.tmux/osc52.sh` and still installs `python3` / `python`.
- [x] `setup/setup-remote-vm.sh` no longer links `tmux-helper.py` into `~/bin` or the two fragments into `$HOME`; it still links `~/.tmux.conf`, `~/.tmux/osc52.sh` and the `bat` symlink.
- [x] `setup/deploy-remote-vm.sh` still syncs `bin/tmux-helper.py` and the `tmux/` directory.
- [x] `tests/test-cases/helpers/startup-checks.sh` no longer checks `~/.tmux.unix.conf`, `~/.tmux.windows.conf` or `~/bin/tmux-helper.py`.
- [x] `tests/test-cases/test-tmux-helper.sh` starts the real config with `DOTFILES` set (no fragment symlinks in the fake `HOME`) and asserts: `@th` per platform (unset, `unix`, `bogus`, `TMUX_PLATFORM=windows`, `OS=Windows_NT`), the unset-`DOTFILES` fallback (with `HOME` containing a `dotfiles` link), and the path-with-a-space case.
- [x] `docs/structure.md` describes the helper and fragments as referenced through `$DOTFILES` (not linked into `~/bin` / `$HOME`) and keeps the remote-VM note that `python3` is required. The docs do not state any motivation beyond that.
- [x] `/run-tests --full` passes (local, Debian, Arch).

## Out of Scope

- `~/.tmux/osc52.sh` and its symlink (unchanged).
- Verifying the config under psmux on Windows (no Windows environment here); the `source-file "$DOTFILES/..."` and `set-environment` behaviour under psmux is checked manually by the user.
- Moving other `~/bin` consumers or changing `bin/tmux-helper.py` behaviour.
- Making tmux read `DOTFILES` from anywhere but its own environment.

## Edge Cases / Test Scenarios

- `DOTFILES` unset when the server starts: fallback `$HOME/dotfiles` is used.
- `DOTFILES` exported but pointing elsewhere: that checkout's fragments and helper are used.
- `DOTFILES` containing a space: both `source-file` and the `@th` command line stay intact.
- An existing machine that still has the old `~/.tmux.unix.conf`, `~/.tmux.windows.conf` and `~/bin/tmux-helper.py` symlinks: they are harmless leftovers; the config no longer uses them (setup does not delete them).
- `TMUX_PLATFORM=bogus`: treated as unix.

## Assumptions

- tmux resolves `$VAR` in config files at parse time from its global environment (the server's process environment plus any `%hidden` assignment, which the sourced fragments also see); `set-environment -g` does not work for this because it runs after parsing. Verified with the local tmux; psmux is assumed compatible (manual check).
- The Windows `DOTFILES` user variable (set by `setup/setup.ps1`) reaches psmux through the environment it is started from.
- Leftover links from earlier setups are not cleaned up; the old fragment/helper links were introduced in the same unreleased change, so little cleanup is needed.
- A single `@th` option per fragment replaces the Python-name option plus path; it is evaluated at config-load time.

## Implementation Notes
- The unset-`DOTFILES` fallback is `%hidden DOTFILES="$HOME/dotfiles"` inside a `%if`, not `set-environment -g` as first planned: `set-environment` runs after the whole file is parsed, so the `$DOTFILES` in later lines (and in the sourced fragments) stayed empty. `%hidden` is applied at parse time and is visible to the fragments.
- One option replaces two: each fragment defines `@th` (python name + quoted helper path); `@py` is gone. The path is quoted inside the option so a space in `DOTFILES` survives.
- Tests no longer symlink the fragments into the fake `HOME`; they set `DOTFILES` (repo, a symlink with a space, and unset with `$HOME/dotfiles`). The helper command is also run through `sh -c` for the space case.
- Old `~/.tmux.*.conf` / `~/bin/tmux-helper.py` links from the earlier version are not removed by setup.
- Not verified under psmux (no Windows here): `source-file "$DOTFILES/…"`, `%hidden` and the quoted `@th` value need a manual check on Windows.
- Full suite: 68 passed, 0 failed (local, Debian, Arch); two tests were merged into `test-tmux-helper.sh` earlier, which is why the count is lower than the previous 71.
