# Task: `wt here` (Workspace Window In The Current Checkout), Cross-Multiplexer Awareness, Rex-First Auto Selection

**Status**: done
**Priority**: medium
**Created**: 2026-11-27

## Description

Add a `wt here` subcommand to `bin/worktrees.sh`. It opens the standard task window (the layout from `bin/worktrees-layout.conf`: Claude in cc-docker, lazygit, shell) in the **current checkout**, for example a new Claude session on an existing branch, without creating a branch or worktree. It works with every backend (tmux, Rex, none), selected by `WT_MULTIPLEXER` as for the other commands.

Builds on `tasks/done/integrate-rex-into-dotfiles-and-worktree-workflow.md`: the backend interface, layout file, Rex backend and app switching. Those are uncommitted at the time of writing; the user is testing them manually first.

Decisions already made with the user (2026-11-27):
1. **Session and name.** The window goes in the same repo session `wt` uses for that repo's tasks. Its name defaults to the current branch.
2. **Running it twice** brings up the existing window. Additional windows for the same branch only on explicit request, with a numeric suffix `~N` (`feature/x~2`, `~3`, …). Git forbids `~` in branch names, so a suffixed name never clashes with a real branch.
3. **Claude session name.** The layout placeholder `{name}` (the window name) is added; `{branch}` stays as an alias so existing layout files keep working. The default layout switches to `--name {name}`.
4. **Config.** `WT_MULTIPLEXER` and `WT_LAYOUT_FILE` apply unchanged, and are not renamed.
5. **`wt here`, not a separate `ws` command.** Chosen over splitting the window code into a separate tool. Revisit only if workspace windows outside git repos or more window commands are needed.

#### Amendment (2026-11-27, user request): cross-multiplexer awareness and Rex-first `auto`

Scenario: a task already has a tmux window. Rex gets installed, and the user opens the same task again. Today, the second backend creates its own window without knowing about the first. That leaves two Claude sessions in one worktree, `wt list` showing only one backend, and `done`/`cleanup` leaving the other backend's window running in a deleted worktree.

6. **Fix A, cross-multiplexer awareness.** Commands that open a window warn when the same window exists in the other available backend. `done`/`cleanup` close the task's window in every available backend. `wt list` shows every available backend's state.
7. **Fix B, Rex preferred over tmux in `auto`.** In a plain shell (neither `$TMUX` nor `$REX_BLOCK` set), `auto` picks Rex when a Rex server is reachable, else tmux if installed, else none. Reasoning (user): tmux is installed everywhere by the dotfiles, while Rex is installed by hand, so an installed Rex signals the intent to use it. This deliberately changes the earlier "tmux outside any multiplexer" rule.

## Acceptance Criteria

### Command
- [x] `wt here` inside a git repo opens a window in the repo's session (the same session name `wt` computes for that repo, per backend). The window is named after the current branch, uses the layout file with every pane's cwd = the current checkout's top-level directory (`git rev-parse --show-toplevel`), and makes no git change (no branch, worktree, `wt.*` config or lock).
- [x] Running `wt here` again with the window present creates nothing and brings it up the way `wt open` does (tmux switch/attach, Rex focus + app switch). The output says the window already exists.
- [x] `wt here --new` creates an additional window named `<branch>~N` with the lowest free N ≥ 2, and brings it up. Repeated `--new` gives `~2`, `~3`, …; after `~2` is closed, the next `--new` reuses `~2`.
- [x] `wt here --close` closes the current branch's window. `wt here --close ~N` closes `<branch>~N`. With no such window it exits 0 with an info line. It makes no git change, and closing from inside that window is deferred like `done`/`cleanup`.
- [x] Unknown options exit 1 with usage. `--new` and `--close` together exit 1.
- [x] Detached HEAD: the window name is `<repo-basename>@<7-char short commit>`; `--new`/`--close` work on that name.
- [x] Outside a git repo it exits 1 with the existing "Not inside a Git repository." error.
- [x] `WT_MULTIPLEXER=none`: `wt here` prints the checkout path and exits 0; `--new` does the same; `--close` is a no-op exiting 0. No tmux/rex command runs (verified with failing stubs, as in the existing none tests).
- [x] An unavailable explicitly selected backend errors as for the other commands, with no substitution.
- [x] Missing layout dependencies are reported like `wt new`. Only layout programs and the backend binary are checked, since `git` already ran.

### Rex-first `auto` selection (decision 7)
- [x] `WT_MULTIPLEXER` unset/`auto`, in priority order:
  1. `$TMUX` set → tmux.
  2. Else `$REX_BLOCK` set → Rex. An unreachable server is still an error here, since the caller is inside Rex.
  3. Else `rex` on PATH and a server reachable (`rex --autostart=false server status` succeeds, so `wt` never starts one) → Rex.
  4. Else tmux if installed.
  5. Else none.
- [x] In step 3, Rex installed but no server reachable falls through to tmux without a warning, because that is the defined auto rule, not a substitution. Explicit `WT_MULTIPLEXER=rex|tmux` is unchanged: an error if unavailable, never a substitution.
- [x] The reachability probe in step 3 adds at most one `rex server status` call per `wt` invocation, bounded by a short timeout (`--timeout 2s`), so a hung server can't stall `wt`.
- [x] The `wt` header comment, `wt --help` (Environment section) and `docs/worktrees.md` (selection table and the `auto` explanation) state the new order and the reasoning.

### Cross-multiplexer awareness (decision 6)
- [x] "Available backends" means: tmux if `tmux` is installed; Rex if `rex` is installed and a server is reachable (same probe and timeout as above). The none backend is never "available" for this purpose. Each backend is probed at most once per invocation.
- [x] `wt new`, `wt open` and `wt here`: after resolving the backend, if a window with the same session/window name exists in **another** available backend, `wt` prints a warning naming that backend, session and window, e.g. `Task 'feature/x' also has a tmux window (session 'app'): two Claude sessions may be editing this worktree.` It then proceeds normally in the selected backend. The exit code is unchanged and the other window is never closed or modified.
- [x] `wt done` and `wt cleanup`: after the git step succeeds (same ordering rule as today), the task's window is closed in **every** available backend, each logged as today ("Closed tmux window …" / "Closed Rex window …"). A backend that isn't available is skipped silently. The deferred self-close still applies to the backend `wt` runs in; windows in the other backend are closed immediately.
- [x] `wt here --close` closes the named window in every available backend, with the same rules as `cleanup`.
- [x] `wt list` shows one state column per available backend (`TMUX`, `REX`, in that order; `running`/`stopped`), instead of a single column for the selected backend. With one available backend the output is unchanged from today. The "Other windows" section lists each window with its backend.
- [x] Cross-backend checks use the session-name rule of the backend being checked (tmux: repo basename; Rex: basename plus path hash), so the same task is found in both.
- [x] `WT_MULTIPLEXER=none`: no cross-backend checks, warnings or closes. `none` keeps "no multiplexer is touched" (verified by the existing failing-stub test).

### Inside a `wt` task worktree
- [x] Run from a worktree that `wt` manages (path under `$WORKTREES_DIR/<repo>/` and branch with a `wt.<branch>.base` record), `wt here` behaves like `wt open <branch>`; if the task window is gone, it recreates it like `wt new <branch>`. It never creates a second, unsuffixed window for the task. `--new` and `--close` still apply, using the task branch name.

### Layout placeholder
- [x] The layout file supports `{name}` (window name: branch, `branch~N`, or detached name). `{branch}` keeps working, substituted with the plain branch: the task branch for `wt new`, and for `here` the current branch (or the detached name). The default `bin/worktrees-layout.conf` uses `--name {name}`, so each `~N` window's Claude session has its own name. The format comment in the file documents `{name}`.

### `wt list`
- [x] `wt list` keeps its task table unchanged, then prints a second section, "Other windows in this repo's session", listing each window in the session that is not a task window of a listed worktree (name, `running`), or nothing when there are none. Under `WT_MULTIPLEXER=none` the section is omitted.

### Help and docs
- [x] `wt --help` lists `here [--new | --close [~N]]` with the description "Open a workspace window in the current checkout (window only: no branch or worktree)".
- [x] `docs/worktrees.md` gets a `wt here` row in the commands table, a short section covering naming, `~N`, close, and behavior inside a task worktree, and one manual checklist step (Rex and tmux).

### Tests
- [x] `tests/test-cases/test-worktrees.sh` (tmux, isolated server) covers: create (window name, session, pane cwd = checkout, no git changes), idempotent re-run, `--new` → `~2`, `~3` and reuse after closing `~2`, `--close` and `--close ~N`, `--close` with no window, detached HEAD name, inside a task worktree (open, recreate, no duplicate), `{name}` substitution in the main pane, `{branch}` still working, the `wt list` section, `none` mode with failing stubs, and the bad-option errors.
- [x] `tests/test-cases/test-worktrees-rex.sh` (isolated Rex server) covers: create in the repo's Rex session, idempotent re-run, `--new` suffixes, `--close`, and the app switch (stand-in app) for `here`.
- [x] Rex-first `auto` tests in `test-worktrees-rex.sh` (needs a real reachable server):
  - Plain shell with a reachable isolated server → Rex (`list` header / window created in Rex).
  - Same with the server stopped or `REX_RUNTIME_DIR` pointing nowhere → tmux.
  - `$TMUX` set → tmux even with Rex reachable.
  - `$REX_BLOCK` set with an unreachable server → error.
- [x] `test-worktrees.sh` keeps working where Rex isn't installed (Docker images) and also on hosts with Rex: its isolation unsets `$REX_BLOCK` and points `REX_RUNTIME_DIR` at an empty temp dir, so `auto` never finds the developer's real Rex server.
- [x] Cross-backend tests in `test-worktrees-rex.sh`, using an isolated tmux server **and** an isolated Rex server in the same test:
  - Task window in tmux, then `wt open`/`new` with Rex selected → warning naming tmux, and a Rex window created.
  - The reverse direction warns as well.
  - `done` closes both windows.
  - `cleanup` closes both windows.
  - `wt here --close` closes both windows.
  - `wt list` shows `TMUX` and `REX` columns with the right states.
  - With Rex unreachable, `list` shows only `TMUX` and `done` touches only tmux.
  - `WT_MULTIPLEXER=none` touches neither.
- [x] The existing backend-selection test "auto outside any multiplexer, tmux installed: tmux backend" is kept, with Rex made unreachable in that test. A new one covers Rex winning when it is reachable.
- [x] All existing `wt` tests pass unchanged except where the default layout's `{branch}` → `{name}` change alters an expected string.
- [x] `/run-tests --full` passes.

## Out of Scope

- A separate `ws` command or moving the window code out of `bin/worktrees.sh`.
- Workspace windows outside git repositories.
- Per-window layouts (`--layout`) and custom names (`--name`). The window name is always derived.
- Renaming `WT_MULTIPLEXER` / `WT_LAYOUT_FILE`.
- Listing windows across repositories.
- Any change to `new`/`open`/`rebase`/`done`/`cleanup` behavior beyond the `{name}` placeholder, the cross-backend warning, the close-in-every-backend rule and the Rex-first `auto` order.
- Moving a task between multiplexers (closing the old backend's window on `open`): it would kill a running Claude session, so it stays manual.
- Detecting windows in a multiplexer server other than the default one per backend (e.g. a second tmux socket via `-L`).

## Edge Cases / Test Scenarios

- Branch names with `/` (`feature/x`) and the suffix: `feature/x~2` as a tmux window name and Rex label; tmux exact-match targeting (`=session:window`) must not confuse `feature/x` with `feature/x~2`.
- A window named `<branch>~N` that was renamed or created by hand counts as taken for the next free N.
- Running from a subdirectory: the cwd is the checkout's top level, and the session is the repo's (same as from the root).
- Running from a linked worktree that `wt` does **not** manage (created by hand elsewhere): treated as a plain checkout; window named after its branch in the repo's session.
- Submodule checkout: session named after the submodule, matching `wt`'s existing rule.
- Run inside a `here` window and `--close` that window: deferred close, after which the script finishes.
- tmux window present but the tmux server isn't running for this user: treated as "no window" (as today); no error.
- Rex reachable but slow: the probe's `--timeout 2s` applies; past it, Rex is treated as unavailable for `auto` step 3 and for cross-backend checks, with a trace-level log line.
- `cleanup` run from inside the task's tmux pane while the task also has a Rex window: the Rex window is closed immediately; the tmux window close is deferred to exit (and vice versa from a Rex block).
- A task window in the other backend that was renamed by hand isn't found (identity is the name); documented.
- Rex: two `here` windows on the same branch from different checkouts of the same repo (main checkout + unmanaged worktree) share the name. The second `wt here` brings up the first. Documented as a known limitation (names are per repo session, not per checkout).

## Assumptions

- The window's identity is its name within the repo session (like `wt`'s task windows); no per-checkout identity.
- `--close` without `~N` closes only the unsuffixed window.
- Suffix numbering scans the windows in the repo session for `<name>~<digits>`.
- Help text and docs call it a "workspace window"; the term "task" stays reserved for `wt`-managed branches.
- The cross-backend warning goes to stderr through `log_warning`, like other warnings; it does not prompt.
- A Rex server reachable over `-S`/`REX_SERVER` (another host) counts as reachable, since `wt` uses whatever server the `rex` CLI resolves.

## Implementation Notes

**2026-11-27 (implementation):**

- **Cross-backend design.** `backend_available`, `other_backends`, `available_backends`, `backend_session`, `warn_other_backends`, `close_window_everywhere` and `window_in_any_backend` sit in `bin/worktrees.sh` on top of the existing per-backend functions. No backend file changed shape: each backend is called with its own session name.
- **Rex probe.** `rex_reachable` (`bin/worktrees-rex.sh`) caches its result for the run and uses `rex --autostart=false --timeout 2s server status`. `rex_require` reuses it, so the error text is unchanged ("'rex' is not installed" / "no Rex server is reachable: …").
- **One deferred-close trap.** `run_deferred_closes` replaces the two backend-specific EXIT traps, which overwrote each other once one run could defer in both backends. It closes the Rex window first, because closing it ends at most a tmux client, while closing the tmux window ends the script.
- **tmux exact names (bug found while building `~N`).** A plain-name target in tmux falls back to prefix matching: verified with tmux 3.4, `s:feature/x` resolved to `feature/x~2`. Lookups now go through `tmux_window_id` (exact name → `@id`), and close, switch and attach target the ID. `tmux_window_id` also treats a missing session as "no window": with `pipefail`/`set -e`, a failing `list-windows` had aborted `done`/`cleanup` after the last window of a session was closed.
- **`wt here` in a task worktree** needed no special case: the current branch is the task branch and the checkout is the task worktree, so the shared `ensure_window` opens or recreates the task window by name.
- **`{name}`.** Both create functions take an optional 4th argument (`branch` for `{branch}`), defaulting to the window name, so `new` is unchanged.
- **Tests.**
  - The tmux suite now points `REX_RUNTIME_DIR` at an empty dir. Otherwise the developer's real Rex server would win `auto` on this VM.
  - The Rex suite runs its own tmux server (`TMUX_TMPDIR`), because `wt` now also checks and closes tmux windows.
  - A tmux server keeps the environment it was started with. The cross-backend self-cleanup test therefore passes `REX_RUNTIME_DIR` explicitly into the pane: the server was first started by the "Rex unreachable" scenario.
- **Not tested automatically.** The 2s probe timeout with a hung server; the trace-level line on a slow probe. Both are code-level only.

