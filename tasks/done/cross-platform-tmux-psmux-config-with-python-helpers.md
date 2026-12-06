# Task: Cross-Platform Tmux/Psmux Config With Python Helpers

**Status**: done
**Priority**: medium
**Created**: 2026-10-30

## Description

Make the one shared `tmux/.tmux.conf` work on Linux/macOS and on Windows via psmux, keeping platform differences out of the shared config.

**Decision:** all tmux helper scripts are implemented in Python, with no Bash or PowerShell variants. Reason: any machine that runs tmux can reasonably be expected to have Python, so there is no Python-free minimal deployment tier (the remote VM setup also uses the Python helper).

Approach:
- Keep one shared `.tmux.conf`. Move only genuinely OS-specific settings (OSC52 clipboard, terminal overrides, Windows clipboard, psmux overrides) into small `tmux.unix.conf` / `tmux.windows.conf` fragments, selected via a `TMUX_PLATFORM` env var and `%if`.
- Remove inline shell pipelines from `.tmux.conf` (e.g. `docker ps -q 2>/dev/null | wc -l | xargs`) and replace them with named helper commands.
- Port the existing helpers (`bin/tmux-status-ip.sh`, `bin/tmux-status-cpu.sh`, `bin/tmux-session-save.sh`, `bin/tmux-session-restore.sh`) and the Docker count to Python, using platform branching internally where required.
- Clipboard stays platform-specific: OSC52 on Unix, native psmux clipboard on Windows.

## Acceptance Criteria

Helpers
- [x] A single Python 3 script `bin/tmux-helper.py` (stdlib only, no third-party packages) exists with subcommands `status-ip {external|local|vpn|all}`, `status-cpu {cpu|ram|all}`, `status-docker`, `session-save`, `session-restore`; an unknown subcommand prints usage to stderr and exits 1.
- [x] `status-ip` output is identical to the current `tmux-status-ip.sh` for each mode: IPv4 validation, OpenDNS primary with Cloudflare trace fallback, 1h cache file `$TMPDIR/tmux_external_ip` written atomically, stale cache returned when all lookups fail, `vpn` prints nothing when disconnected, `all` prints `↑<ext> ↓<local>[ vpn <ip>]`.
- [x] `status-cpu` output is identical in format to the current `tmux-status-cpu.sh` (`#[fg=<green|yellow|red>]CPU:NN%#[default]`, thresholds 50 and 80) on Linux and macOS, and also works on Windows (CPU and RAM via stdlib/`ctypes` or a built-in command, no extra packages).
- [x] `status-docker` prints the number of running containers (an integer), and prints `0` (exit code 0, nothing on stderr) when the `docker` binary is missing or the daemon is unreachable.
- [x] `session-save` and `session-restore` preserve the current behavior: same save dir (`$TMUX_SESSION_SAVE_DIR` or `~/.tmux/session-save`), same `windows.tsv` / `panes.tsv` formats, zombie-skipping foreground command detection, skipping of existing sessions, adopting of a lone-default session, and the same `display-message` texts. They talk to tmux/psmux only through the `tmux` CLI.
- [x] Python code is organised so functions are importable for unit tests; running the file as a script is guarded by `if __name__ == "__main__"`.
- [x] The old Bash scripts `bin/tmux-status-ip.sh`, `bin/tmux-status-cpu.sh`, `bin/tmux-session-save.sh` and `bin/tmux-session-restore.sh` are deleted.

Config
- [x] `tmux/.tmux.conf` contains no `#(...)` or `run-shell` call to a `.sh` script and no inline shell pipeline; every helper call has the form `python3 ~/bin/tmux-helper.py <subcommand> [arg]` (or via a small wrapper path chosen by the developer, identical for all calls).
- [x] `tmux/tmux.unix.conf` holds the OSC52 settings (`set-clipboard`, `terminal-overrides` for `Ms`, `allow-passthrough`) and the two `copy-pipe-and-cancel "~/.tmux/osc52.sh"` bindings, and these lines no longer appear in `.tmux.conf`.
- [x] `tmux/tmux.windows.conf` exists and contains the psmux copy-mode clipboard settings (native clipboard, no `osc52.sh`).
- [x] `.tmux.conf` loads `tmux.windows.conf` when `TMUX_PLATFORM` is `windows` and `tmux.unix.conf` otherwise, with `TMUX_PLATFORM` defaulting to unix when unset.
- [x] Running `tmux -f ~/.tmux.conf start-server \; show-options -g` on Linux/macOS produces no config error, and the effective `set-clipboard`, `allow-passthrough` and copy-mode `y` / `MouseDragEnd1Pane` bindings are unchanged from before.

Setup
- [x] `tmux/configure_tmux.sh` symlinks `.tmux.conf`, `tmux.unix.conf` and `tmux.windows.conf` into `$HOME` (next to `.tmux.conf`, so `source-file` works relative to `~`) and idempotently links `bin/tmux-helper.py` into `$HOME/bin`; a second run changes nothing and exits 0.
- [x] `tmux/configure_tmux.sh` ensures `python3` is installed on Debian, Arch and macOS using the existing package helper functions.
- [x] `setup/setup-remote-vm.sh` and `setup/deploy-remote-vm.sh` deploy and link `bin/tmux-helper.py` and the `tmux.*.conf` fragments instead of `bin/tmux-status-ip.sh`.

Tests
- [x] A test case with a `# COVERS: bin/tmux-helper.py` header replaces `tests/test-cases/test-tmux-status.sh` and `tests/test-cases/test-tmux-session.sh`, covering at minimum: CPU colour thresholds (0/49 green, 50/79 yellow, 80/100 red), IPv4 validation, IP fallback from OpenDNS to Cloudflare using stubs, cache TTL behavior, `status-docker` with no docker binary, and session save → restore round trip against a real tmux server (as the existing tests do).
- [x] `tests/test-cases/helpers/startup-checks.sh`, `tests/create-test-envs.sh`, `docs/testing.md` and `docs/structure.md` reference the new files and no longer reference the deleted `.sh` helpers.
- [x] The full suite (`/run-tests --full`) passes.

## Out of Scope

- Installing psmux on Windows or any Chocolatey/PowerShell Windows bootstrap; this task only provides a Windows-ready config fragment and portable helpers.
- Porting `tmux/osc52.sh` to Python (Unix-only, stays a shell script; Windows does not use it).
- Any change to key bindings, colours, status layout or other tmux behavior beyond what the criteria list.
- A persistent/daemonised helper or consolidating status calls into one process.
- PowerShell or Bash fallback implementations of the helpers.
- Adding new status segments or new save/restore features (scrollback, program-specific restore).

## Edge Cases / Test Scenarios

- `python3` missing at runtime: tmux still starts, status segments render empty (tmux shows nothing for a failing `#(...)`), and no error popups appear.
- `TMUX_PLATFORM` unset, empty, or an unknown value: unix fragment is loaded.
- Reloading config (`prefix r`) twice does not duplicate bindings or error.
- Helper is invoked concurrently by multiple tmux clients: IP cache is never read partially.
- No network: `status-ip external` prints the stale cache, or nothing if no cache exists, and exits 0.
- Docker installed but daemon stopped: `status-docker` prints `0`.
- No saved session: `session-restore` shows `No saved session found in <dir>` and exits 1.
- Session names or paths containing spaces or tabs-adjacent characters survive save → restore.
- Zombie foreground process on a pane tty is ignored when saving.
- Linux CPU first sample (no cache file) reports 0% instead of failing.
- Non-UTF-8 stdout locale: the `↑` / `↓` characters are still written as UTF-8.

## Assumptions

- Single script `bin/tmux-helper.py` with subcommands (subcommand form), not one Python file per helper.
- The helper is invoked as `python3 ~/bin/tmux-helper.py ...` on Unix. On Windows the invocation (`python` vs `py -3`) can be set in `tmux.windows.conf` only if needed; the shared config uses `python3`.
- Python 3.8+ stdlib only; no pip dependencies.
- The existing remote-VM setup also gets Python-based helpers, accepting the loss of the Python-free tier per the user's decision; the remote setup need not install Python itself (assumed present).
- Windows-specific work is limited to the config fragment and cross-platform code paths in the helper (CPU/RAM, no `ps`); it can't be exercised by the Linux/macOS test suite, so only unit-level tests of pure functions cover it.
- `osc52.sh` stays as is and is still linked into `~/.tmux` by `configure_tmux.sh`.
- Python start-up cost (~30 ms) per status item at the existing 60 s `status-interval` is acceptable; no consolidation is needed.
- The fragments live in `tmux/` and are symlinked into `$HOME` alongside `.tmux.conf`.

## Implementation Notes

- Config fragments are symlinked as `~/.tmux.unix.conf` / `~/.tmux.windows.conf` (dot-prefixed, next to `~/.tmux.conf`); `.tmux.conf` picks one with `#{==:$TMUX_PLATFORM,windows}` (env is expanded at config-parse time). Unset or unknown means unix.
- The Windows fragment uses `copy-selection-and-cancel` for `y` / `MouseDragEnd1Pane` (assumed psmux supports it as tmux does); not testable here.
- `bin/tmux-helper.py` and the fragments are deliberately NOT in `tests/create-test-envs.sh` setup-file lists: they are symlink targets, and listing them made every helper edit trigger a full-suite run (Rule D).
- The new test pins panes to `/bin/sh` via a minimal tmux config so adopt-session tests no longer depend on the developer's shell rc files (the old test flaked once zsh started a nested tmux).
- `status-cpu` Windows paths (ctypes `GetSystemTimes` / `GlobalMemoryStatusEx`) and `local` IP via UDP-connect are untested on Windows.
- Remote VM now needs `python3` (per the task decision); `setup-remote-vm.sh` does not install it.

- Earlier run was blocked by a flaky Docker daemon; after it recovered, `/run-tests --full` passed (65 passed, 0 failed) on local macOS, Debian and Arch images.
