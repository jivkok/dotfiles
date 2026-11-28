# Task: Integrate Rex Into Dotfiles And Worktree Workflow

**Status**: done
**Priority**: medium
**Created**: 2026-11-27

## Description

<!-- Submitted verbatim; section headings demoted to avoid clashing with task-file sections. -->

#### Objective

Extend the existing development environment to support Rex as an alternative to SSH/tmux for remote development and parallel agentic development workflows.

Retain `wt` as the unified worktree management interface and `cc-docker` as the Claude Code execution environment.

Rex and tmux must be first-class, independently supported multiplexer backends. Neither is considered a fallback for the other.

#### References

- Rex: https://rex.sh/
- Workmux: https://github.com/raine/workmux
- Workmux Rex integration: https://workmux.dev/guide/rex/

Use Workmux as inspiration and an implementation reference, particularly for multiplexer abstraction, Rex API usage, workspace lifecycle management and integration testing. Do not introduce Workmux as a dependency or replace the existing `wt` implementation with it.

#### Current environment

- Rex client is already installed on my MacBook.
- Rex server is already installed on my development VM.
- Dotfiles contain an established tmux configuration and worktree management workflow (`wt`).
- Claude Code runs inside Docker through `cc-docker`.
- The existing worktree workflow creates a dedicated tmux window with four panes: Claude Code, lazygit, ranger and shell.

#### 1. Discovery and design

Review the existing dotfiles implementation, particularly:

- `wt` commands and worktree lifecycle management.
- tmux integration and workspace layout.
- `cc-docker` execution and container lifecycle.
- Dotfiles installation, configuration and update conventions.
- Existing testing and verification infrastructure.

Review the installed Rex version, its official documentation, CLI, Lua API, environment variables and configuration mechanisms.

Review the Workmux implementation for relevant integration patterns.

Identify which parts of `wt` are multiplexer-independent and which are coupled to tmux.

Prepare a concise implementation plan before making changes. Raise material architectural decisions or compatibility concerns requiring discussion.

#### 2. Multiplexer abstraction

Refactor the existing `wt` implementation as necessary to separate worktree lifecycle management from multiplexer-specific operations.

Maintain shared logic for:

- Worktree creation and discovery.
- Branch and repository management.
- Worktree naming and directory conventions.
- Worktree switching and reopening.
- Worktree removal and cleanup.

Encapsulate multiplexer-specific operations behind a lightweight abstraction with two implementations:

- tmux backend.
- Rex backend.

Determine the appropriate abstraction based on existing functionality. Avoid overengineering or duplicating worktree management logic.

Preserve the existing `wt` command interface and behavior.

#### 3. Backend selection

Introduce an environment variable for selecting the multiplexer backend:

`WT_MULTIPLEXER=auto|tmux|rex|none`

Expected behavior:

| Value | Behavior |
|---|---|
| `auto` | Detect the current multiplexer environment |
| `tmux` | Explicitly select tmux |
| `rex` | Explicitly select Rex |
| `none` | Perform worktree operations without creating or managing multiplexer workspaces |

Default to `auto`.

For automatic detection:

- Detect Rex using its officially supported environment variables or mechanisms.
- Detect tmux using its existing environment variables.
- Define predictable behavior when neither or both environments are detected.
- Preserve existing behavior outside a multiplexer where applicable.

Explicit selection must take precedence over automatic detection.

If an explicitly selected backend is unavailable or cannot perform an operation, report a clear error. Do not silently switch to another backend.

Do not introduce additional configuration mechanisms unless justified.

#### 4. Rex workspace integration

Implement the Rex backend using its supported CLI and Lua APIs.

When `wt` creates or opens a worktree, create or activate a dedicated Rex window associated with that worktree.

Reproduce the existing tmux layout as closely as possible:

```
┌───────────────────────┬─────────────────┐
│                       │                 │
│                       │    lazygit      │
│                       │                 │
│                       ├─────────────────┤
│     Claude Code       │                 │
│     (cc-docker)       │     ranger      │
│                       │                 │
│                       ├─────────────────┤
│                       │                 │
│                       │     shell       │
│                       │                 │
└───────────────────────┴─────────────────┘
```

Requirements:

- Claude Code occupies the full-height left pane.
- lazygit, ranger and shell occupy three vertically stacked panes on the right.
- Preserve existing pane proportions where practical.
- All four panes use the corresponding worktree directory.
- Claude Code launches using the existing `cc-docker` mechanism.
- Preserve existing window naming conventions.
- Preserve existing startup and focus behavior where practical.

Prefer a declarative Lua layout over a sequence of imperative pane-splitting commands if supported by Rex.

Implement reliable workspace identification. Do not depend solely on window titles if that could cause ambiguity across repositories or branches.

#### 5. Workspace lifecycle

Provide behavioral parity between the Rex and tmux backends for the applicable existing `wt` operations.

Support:

- Creating a workspace for a newly created worktree.
- Opening an existing worktree.
- Activating an existing workspace instead of creating duplicates.
- Switching between worktree workspaces.
- Multiple worktrees within the same repository.
- Worktrees across multiple repositories.
- Closing and cleaning up workspaces when removing worktrees, consistent with existing behavior.
- Recovering from manually closed windows or panes.
- Recovering from partially created workspaces.

Preserve existing safeguards around destructive worktree operations and uncommitted changes.

Distinguish Git worktree lifecycle from terminal workspace lifecycle. Closing a Rex window must not inadvertently remove a Git worktree.

#### 6. Claude Code in Docker

Ensure `cc-docker` works correctly when launched from a Rex terminal.

Verify:

- Interactive terminal operation.
- Correct TTY allocation and input/output handling.
- Terminal resizing.
- Color and terminal capability compatibility.
- Proper repository and worktree mounting.
- Existing Claude Code configuration and credentials.
- Container and Claude Code session lifecycle.
- Continued execution when the Rex desktop client disconnects.
- Reconnection to the running Claude Code session.
- Existing Claude Code session resumption functionality.

Make changes to `cc-docker` only where required for compatibility.

Preserve compatibility with tmux and ordinary shell execution.

Do not expose the host Rex server, its control socket or host execution capabilities to the Claude Code container as part of this task.

Investigate native Rex agent awareness and agent status reporting across the Docker boundary. Document possible integration approaches, security implications and recommended next steps, but defer implementation requiring additional container-to-host privileges.

#### 7. Rex provisioning and configuration

Integrate Rex support into the existing dotfiles provisioning and configuration conventions.

Requirements:

- Detect and reuse an existing Rex installation.
- Provide reproducible provisioning for new supported development hosts.
- Manage custom Rex configuration and Lua scripts through dotfiles.
- Preserve unrelated existing Rex configuration.
- Support future Rex updates.
- Make provisioning idempotent.
- Ensure machines without Rex installed can continue using tmux normally.

Keep shared workflow configuration multiplexer-independent where practical.

The MacBook client and development VM server are already installed; use the existing installation for functional verification. Do not reinstall or upgrade them unnecessarily.

#### 8. Verification

Implement automated tests following existing repository conventions.

Prefer isolated test repositories, Git worktrees and multiplexer sessions so verification does not interfere with active development sessions.

Where supported, use isolated Rex and tmux servers for integration testing. Review Workmux's testing approach for inspiration.

At minimum, cover:

| Scenario | Expected outcome |
|---|---|
| Automatic detection inside tmux | tmux backend selected |
| Automatic detection inside Rex | Rex backend selected |
| Explicit backend selection | Requested backend selected |
| Selected backend unavailable | Clear error without silent substitution |
| No multiplexer mode | Worktree operations without workspace creation |
| New worktree in Rex | Correct four-pane workspace |
| New worktree in tmux | Existing behavior preserved |
| Open existing worktree | Existing workspace activated |
| Repeated workspace creation | No duplicate workspaces |
| Multiple worktrees | Correct directory and workspace isolation |
| Multiple repositories | No workspace identity collisions |
| Manually closed workspace | Can be recreated |
| Partial workspace creation failure | Recoverable state |
| Worktree removal | Appropriate workspace cleanup |
| Claude Code in Rex | Interactive Docker-based Claude session |
| Terminal resizing | Claude Code and other applications render correctly |
| Rex client disconnect/reconnect | Running terminal processes remain available |
| Repeated dotfiles provisioning | No duplicate configuration or unintended changes |
| Existing tmux workflow | No regressions |

Distinguish automated verification from manual desktop-client verification.

Provide a short manual acceptance checklist for testing from my MacBook against the development VM.

#### 9. Documentation

Update relevant dotfiles documentation to cover:

- Supported multiplexers and backend selection.
- Rex installation and configuration.
- `WT_MULTIPLEXER` usage.
- Worktree workspace layout.
- Existing `wt` commands and their multiplexer-specific behavior.
- Running `cc-docker` through Rex.
- Reconnection and session persistence behavior.
- Troubleshooting and recovery.
- Known limitations and differences between Rex and tmux.
- References to Workmux and relevant upstream documentation.

#### Non-goals

- Replacing `wt` with Workmux.
- Removing or deprecating tmux.
- Redesigning Git worktree management.
- Replacing `cc-docker`.
- Implementing a new agent orchestration framework.
- Granting Claude Code containers control over host Rex terminals.
- Implementing unrelated Rex customizations.

#### Acceptance criteria (as submitted)

- Rex and tmux are equally supported multiplexer backends.
- Existing `wt` commands work with either backend.
- Backend selection supports automatic detection and explicit override.
- Rex reproduces the existing four-pane development workspace.
- Claude Code runs inside Docker through Rex without losing existing `cc-docker` capabilities.
- Workspace creation, discovery, activation and cleanup work reliably.
- Multiple repositories and worktrees are correctly isolated.
- Existing tmux workflows are not regressed.
- Rex configuration is managed through dotfiles.
- Provisioning is reproducible and idempotent.
- Automated verification and a manual acceptance checklist are provided.
- Documentation is updated.

#### Execution approach

1. Review the existing implementation and upstream documentation.
2. Produce a concise implementation plan and identify material decisions.
3. Implement the multiplexer abstraction and preserve the tmux backend.
4. Implement the Rex backend and workspace layout.
5. Verify `cc-docker` compatibility.
6. Integrate provisioning and configuration.
7. Execute automated and functional verification.
8. Update documentation.
9. Report implementation changes, verification results, limitations and follow-up recommendations.

Follow the repository's established task management, coding, testing and Definition of Done conventions. Keep changes focused and maintainable.

#### Amendment (2026-11-27, user request) — supersedes §4 layout and "four panes" wording above

- **Remove the ranger pane.** The left pane stays the Claude pane (cc-docker). The right column has two panes: lazygit (top), shell (bottom). This applies to both backends: the tmux layout changes too.
- **Pane layout must be configurable in one place.** Changing which app runs in which pane, or adding/removing panes, must mean editing one layout definition. It must not mean editing the tmux backend, the Rex backend/Lua, dependency checks, tests and docs separately.

#### Amendment 2 (2026-11-27, user request): `wt open` switches the Rex app

`wt open` (and `wt new`) must bring the task window up in the Rex desktop app even when the app shows another repo's session, like tmux `switch-client`. This was a documented follow-up in the first implementation. It is now in scope.

## Acceptance Criteria

### Phase 0 — Plan checkpoint
- [ ] *(Partly met. The discovery was done before any code change, but the plan below was written into Implementation Notes afterwards.)* Before code changes, `## Implementation Notes` contains a short plan: the function list split into shared vs backend-specific in `bin/worktrees.sh`, the Rex commands/Lua used per backend operation, and any deviation from the Assumptions below.

### Backend abstraction and selection (`bin/worktrees.sh`)
- [x] Worktree/branch/base-record/lock logic (`cmd_new`, `cmd_list`, `cmd_open`, `cmd_done`, `cmd_cleanup`, `cmd_rebase` git parts) is not duplicated per backend; multiplexer work goes through a small set of backend functions (at minimum: `mux_available`, `mux_window_exists`, `mux_create_task_window`, `mux_activate`, `mux_close_window`, `mux_list_windows`) dispatched on the resolved backend.
- [x] Rex-specific code lives in a separate sourced file (e.g. `bin/worktrees-rex.sh`) or clearly delimited section; tmux code keeps its current functions/behavior.
- [x] `WT_MULTIPLEXER` unset or `auto`: `$TMUX` non-empty → `tmux`; else `$REX_SESSION` (or `$REX_BLOCK`) non-empty → `rex`; else → `tmux` if `tmux` is on PATH (current behavior: detached session + attach), else `none`.
- [x] `WT_MULTIPLEXER=tmux|rex|none` overrides detection regardless of `$TMUX`/`$REX_*`.
- [x] Invalid value (e.g. `WT_MULTIPLEXER=screen`) exits non-zero with `Invalid WT_MULTIPLEXER 'screen' (expected auto, tmux, rex or none)` before any git change.
- [x] `WT_MULTIPLEXER=rex` with `rex` not on PATH, or with no reachable Rex server, exits non-zero naming Rex and the cause, before any git change; tmux is never used instead. Same for `WT_MULTIPLEXER=tmux` without tmux.
- [x] `WT_MULTIPLEXER=none`: `new` creates branch/worktree/base record/lock and prints the worktree path; no tmux or rex command is invoked (verified with failing stubs on PATH). `open` prints the worktree path and exits 0. `done`/`cleanup` do their git work and skip window closing. `check_dependencies` requires only `git` in this mode.
- [x] `check_dependencies` for `tmux`/`rex` requires `git`, the backend binary, and the executables named by the active layout (first word of each pane command, with `{dotdir}` placeholders resolved). There is no hard-coded tool list; native `claude` is no longer required (see Claude pane). With the default layout this means `claude-code-docker.sh`, `docker` (checked by cc-docker itself) and `lazygit`; `ranger` is not required.
- [x] `wt` command names, arguments, aliases (`fi`, `ri`), exit codes and safeguards (dirty/unmerged checks, `--force`, lock handling, close-after-remove ordering) are unchanged; all existing `tests/test-cases/test-worktrees.sh` scenarios pass, updated only where the Claude pane command changed.
- [x] `wt list` keeps its columns; the third column header is the resolved backend name in upper case (`TMUX`, `REX`; `-` values under `none`) with values `running`/`stopped`.

### Pane layout definition (single source of truth, both backends)
- [x] One layout file, `bin/worktrees-layout.conf` (name may differ; record it in Implementation Notes), defines the task window. Nothing else in the repo hard-codes pane commands, pane count, order, titles or sizes.
- [x] The layout model is a **main pane** (left, full height, width %) plus a **side column** on the right holding **0..N stacked panes** (top→bottom, each with a relative height). Each pane has a `title` and a `command` (empty = interactive shell). One pane is marked as the focused pane. Arbitrary nested split trees are not supported.
- [x] Pane commands support the placeholders `{branch}`, `{worktree}` and `{dotdir}`. They are substituted with shell-quoted values before the command is sent.
- [x] The default layout file is: main `claude` 67% running `{dotdir}/ai/claude-code/claude-code-docker.sh --name {branch}` (focused), then side panes `lazygit` (`lazygit`, height 1) and `shell` (empty command, height 1).
- [x] `WT_LAYOUT_FILE` (default: the repo file above) selects another layout file. If it is missing or unparsable, `new` exits non-zero with the file path and the offending line number, before any git change.
- [x] The tmux backend builds its splits from the parsed layout. With the default layout, `wt new` in tmux creates exactly 3 panes: left `claude` ≈67% width; right `lazygit` above `shell`, ≈50/50. It no longer creates a ranger pane.
- [x] The Rex backend gets the same parsed layout (passed to the Lua script as data, e.g. JSON on stdin or a temp file). The Lua script contains no pane names or commands of its own, and produces the same pane set, order, titles, proportions and focus as tmux.
- [x] Adding a pane is a one-line change to the layout file and needs no code changes. So is removing a pane, or swapping a pane's command. This is proved by tests with a custom `WT_LAYOUT_FILE` (see Tests).
- [x] A side column with 0 panes produces a single full-width main pane in both backends.

### Claude pane (both backends)
- [x] The left pane command comes from the layout file (default above). It is the same for both backends and runs in the worktree directory, with the branch passed as the Claude session name.
- [x] If `claude-code-docker.sh` has no way to pass `--name`, add a minimal `--name NAME` (and `--name=NAME`) option that is forwarded to the inner `claude`; existing arguments (`-e`, `-r`, positional mounts) keep working, covered by `test-cc-docker-integrations.sh` or a new test.

### Rex backend
- [x] One Rex session per repository, named `<repo_name>-<first 8 hex of sha256(repo_root)>` (dots/colons replaced like `tmux_session_name`); two repos both named `app` in different directories get different sessions.
- [x] One Rex window per task, labelled with the branch name, inside that session.
- [x] A window is treated as the task's workspace only if its label equals the branch and (where `rex window inspect --json` exposes a cwd) its first block's cwd equals the worktree path; a same-label window with a different cwd makes `new`/`open` fail with a message naming both paths, without creating a duplicate.
- [x] With the default layout, `new` creates the window with 3 terminal blocks: the Claude block on the left, full height, ≈67% width; on the right, `lazygit` above an interactive shell, ≈50/50. All blocks start with cwd = worktree path. Focus ends on the Claude block.
- [x] Layout is created by a dotfiles-managed Lua script (declarative layout if the installed Rex API supports it, else `rex.*` split calls inside one script), invoked via `rex do <path>.lua` with branch, worktree path, session and the parsed layout passed in; not a sequence of separate shell `rex split` calls, unless the Lua API cannot do it — then documented in Implementation Notes.
- [x] Re-running `new` (or `open`) for a task whose window exists focuses it; `rex window ls --json` for the session still shows exactly one window with that label.
- [x] `open <branch>` with an existing window focuses it (`rex window focus`); with no window it fails like tmux today ("No Rex window for task '<branch>'. Run 'new <branch>' to recreate it."), exit 1.
- [x] If layout creation fails after the window was created, `new` closes that window before exiting non-zero, so a re-run creates it cleanly.
- [x] `done` and `cleanup` close the task's Rex window after the successful git step (same ordering as tmux). If `wt` is running in a block of that window (`$REX_BLOCK` among its blocks), the close is deferred to a successful script exit, mirroring `close_tmux_window_if_exists`.
- [x] Closing a Rex window or block manually never changes git state: worktree, branch, `wt.<branch>.base` and lock remain; `wt list` shows `stopped`; `wt new <branch>` recreates the workspace.

### Switching the Rex app (`wt open` / `wt new`), amendment 2
- [x] After focusing the window, `wt` asks one connected Rex app client to perform `session.select` with the task's session and window IDs (`client.perform`), via `rex/wt.lua` op `show`.
- [x] Client choice: `REX_CLIENT` (ID or label) if set; else an app client (`info.kind == "app"`, not `lost`) attached to the caller's session (`$REX_BLOCK`); else one attached to the target session; else the first app client.
- [x] Outcomes, all exit 0 with the window left active in its session: switched → info `Showing Rex window ... in the Rex app.`; no app → info `no Rex app connected to switch`; refused or no answer within 5s → warning with a Remote Control (Settings > Rex Server) hint and the session to open by hand; unknown `REX_CLIENT` → warning naming it.
- [x] `REX_CLIENT` doesn't leak into `wt`'s other `rex` calls (the CLI would apply it as `-C` and fail them when it isn't connected).
- [x] `test-worktrees-rex.sh` covers all four outcomes with a `rex do` stand-in app (labelled, declares `session.select`, accepts or refuses), checks the exact `session.select <session_id> <window_id>` request for both `open` and `new`, and checks the unknown-`REX_CLIENT` case doesn't break other calls.
- [x] `docs/worktrees.md` documents the switch, the Remote Control requirement, client choice and outcomes, a troubleshooting row and a manual checklist step.

### Provisioning (`rex/configure_rex.sh`, invoked from `setup/setup.sh`)
- [x] With `rex` on PATH: does not reinstall or upgrade; installs dotfiles-managed Lua (e.g. `rex/wt-layout.lua`, any `rex/wt.lua` module) by symlink into the Rex config dir (`$REX_CONFIG`'s dir, else `${XDG_CONFIG_HOME:-$HOME/.config}/rex`).
- [x] An existing user `init.lua` is never replaced; if a hook is needed, exactly one marked line (e.g. `-- managed by dotfiles: wt`) is appended; running setup twice leaves `init.lua` byte-identical after the first run.
- [x] `rex config check` succeeds after provisioning on a host with Rex.
- [x] Without `rex` on PATH: prints one info line with the upstream install pointer and exits 0; tmux config and `wt` (tmux backend) are unaffected.
- [x] Installing Rex on new hosts is opt-in and documented (upstream install command per OS from rex.sh), not run by default `setup.sh`.

### Tests
- [x] `tests/test-cases/test-worktrees.sh` (REQUIRES `git tmux`) covers: auto→tmux with `$TMUX` set; auto→rex with `$REX_SESSION` set and `$TMUX` unset; both set → tmux; neither → tmux; explicit override in each direction; invalid value; `rex` explicitly selected but missing → error and no git change; `none` mode for new/open/done/cleanup with failing tmux/rex stubs.
- [x] New `tests/test-cases/test-worktrees-rex.sh` (REQUIRES `git rex`, `# COVERS:` the Rex backend file, Lua script(s) and `bin/worktrees.sh`) runs against an isolated server (`rex server run --listen <tmp socket> --state-dir <tmp> --config <tmp>/init.lua --restore=false` in background, all calls via `-S`/`REX_SERVER`), with `lazygit`, `docker`/cc-docker stubbed on PATH, and covers: default 3-block layout (order, titles, per-block cwd, focus); a custom `WT_LAYOUT_FILE` with 3 side panes → 4 blocks in that order; a custom layout with 0 side panes → 1 block; repeated `new` → one window; `open` focuses existing; two worktrees in one repo; two same-basename repos → distinct sessions; manually closed window → `new` recreates; injected layout failure → no leftover window; `done`/`cleanup` close the window; running blocks survive with no client attached (`rex capture` still shows output). Server is stopped and temp dirs removed on exit.
- [x] Test for `rex/configure_rex.sh`: run twice with a temp `XDG_CONFIG_HOME` and pre-existing `init.lua` → content preserved, one marker line, symlinks correct; without `rex` on PATH → exit 0, no files created.
- [x] Rex tests are skipped (not failed) via the `REQUIRES` mechanism in Docker test images without Rex.
- [x] `test-worktrees.sh` covers the layout for tmux: the default layout gives 3 panes (titles `claude`/`lazygit`/`shell`, left width ≈67%, no ranger); a custom `WT_LAYOUT_FILE` adding a pane, and one removing all side panes, give the matching pane count, order and titles; `{branch}`/`{worktree}` substitution is visible in the command sent to the main pane; a missing or malformed layout file errors before any git change.
- [x] `/run-tests --full` passes.

### Documentation
- [x] A doc (e.g. `docs/worktrees.md`, linked from `docs/structure.md`) covers: backends and `WT_MULTIPLEXER` detection table; the layout file (format, placeholders, `WT_LAYOUT_FILE`, worked example adding/removing a pane); per-command behavior per backend; Rex provisioning/config paths; cc-docker via Rex (TTY, TERM, resize, disconnect/reconnect, `-r` resume); troubleshooting/recovery (stale window, wrong-cwd label clash, partial layout); Rex vs tmux differences; agent-awareness investigation (options, security implications, recommended next step, explicitly not implemented); links to rex.sh docs, Workmux and its Rex guide.
- [x] The doc includes a manual acceptance checklist for MacBook client → dev VM: connect, `wt new` in Rex, check layout, Claude interactive, resize, disconnect client and reconnect with Claude still running, `wt done`/`cleanup` closes window, tmux workflow still works over SSH.

## Out of Scope

- Installing or upgrading Rex on the existing MacBook or dev VM.
- Windows (`windows/` setup, PowerShell) support for Rex or `wt`.
- Changing tmux session naming (still repo basename); same-basename repo collision in tmux is documented as a known limitation, not fixed.
- Adding Rex to Docker test images.
- Exposing the Rex socket, `REX_*` server access or host execution to the cc-docker container; implementing Rex agent-status reporting.
- Automatic recreation of individual manually closed panes/blocks inside an existing window.
- Workmux as a dependency; new `wt` commands; PR-based `done`.
- Unrelated Rex keybindings/themes.
- Layout shapes other than main pane + one side column; per-repo layout files; a layout editor/command.

## Edge Cases / Test Scenarios

- `wt` run inside a Rex block whose window is the one being closed by `done`/`cleanup` (deferred close; failure leaves window open with the error visible).
- tmux started inside a Rex block (`$TMUX` and `$REX_SESSION` both set) → tmux.
- `$REX_SESSION` set but the server is unreachable (stale env after server restart) → clear error, no git change, no fallback to tmux.
- Branch names with `/` (`feat/x`) as Rex window labels and in Lua argument passing; branch containing characters needing Lua/shell quoting (allowed set is `[A-Za-z0-9_/-]`).
- Repo directory name containing `.` or `:` (session name sanitizing).
- Symlinked `$HOME`/`WORKTREES_DIR` — cwd comparison must use the canonical (`abs_physical_path`) form.
- A user-created Rex window that happens to have the branch label but another cwd.
- `rex window inspect --json` not exposing cwd in this Rex version — fall back to label within the repo-hashed session and document it.
- Rex API revision changes on update (installed: `rex 0.1.0-preview.25`, API revision 24) — Lua script should fail with a clear message if a required function is missing.
- `REX_CONFIG` set to a custom path; `init.lua` absent; `init.lua` is itself a symlink.
- `TERM` from Rex blocks (Rex-specific terminfo) not present in the cc-docker image → colors/keys degrade.
- Terminal resize while Claude runs in docker (SIGWINCH propagated by `docker run -it`).
- `none` mode run from inside tmux/Rex must not touch the current session.
- Layout file edge cases: blank lines and `#` comments; command containing `|`, quotes or `--`; title with spaces (reject or quote — document which); no `main` line or two `main` lines (error); no/two focus markers (default focus = main / error); zero or non-numeric size (error with line number); side panes with sizes not summing to anything special (sizes are relative weights).
- Existing tmux task windows created before this change (4 panes incl. ranger) keep working for `open`/`done`/`cleanup`; they are not rebuilt.

## Assumptions

- User decision (2026-11-27): the Claude pane runs cc-docker (`ai/claude-code/claude-code-docker.sh`) for **both** backends, replacing native `claude --name <branch>` in tmux; `wt` then requires `docker` instead of native `claude` for tmux/rex modes.
- Rex detection uses `REX_SESSION`/`REX_BLOCK`, which the installed `rex` binary (0.1.0-preview.25) references; the implementer confirms these are set inside Rex blocks on the VM and records the result.
- Auto precedence: `$TMUX` wins over `$REX_*` (tmux started inside Rex is the innermost multiplexer); neither set → tmux if installed (preserves current behavior outside a multiplexer), else none.
- Rex workspace identity = repo-hashed session name + branch-labelled window (+ cwd check when available), because Rex windows have no obvious user metadata field; tmux keeps its current repo-basename session naming to avoid changing existing behavior.
- User decision (2026-11-27): ranger is removed. The right column is lazygit (top) then shell (bottom) in both backends, split 67/33 left/right with the right column 50/50. This intentionally changes the current tmux layout.
- User decision (2026-11-27): pane layout lives in one layout file, read by both backends. `WT_LAYOUT_FILE` is the one additional config mechanism. It is justified because it makes per-machine/custom layouts possible without editing the repo, and gives tests isolated layouts.
- The layout format is a simple line-based file parsed in bash (e.g. `main|side <title> <size> [focus] -- <command>`; exact syntax is the implementer's choice, documented at the top of the file). It is not JSON/YAML, so bash needs no `jq`. The Rex side receives it already parsed.
- A main pane plus one side column covers "more/less panes and which app where". Other shapes (bottom row, nested splits, multiple columns) are out of scope.
- "Removal consistent with existing behavior" = close the window on `done` and on `cleanup`, after the git step succeeds, as tmux does today.
- `open` keeps failing (not auto-recreating) when the window is missing; recreation is via idempotent `wt new <branch>`.
- Partial-creation recovery = rollback of the half-built window inside `new`; manually closed single panes are recovered by closing the window and re-running `new`.
- Isolated Rex test server via `rex server run --listen ... --state-dir ... --config ... --restore=false` is assumed feasible (flags exist in the installed CLI); if it needs a login or account, Rex integration tests become manual-checklist items and this is recorded in Implementation Notes.
- Rex install on new hosts is opt-in/documented, not part of default `setup.sh`, because Rex is a preview release needing account login; dotfiles only manage config/Lua.
- Managed Lua is loaded by path from `rex do` (no `init.lua` hook) unless an `init.lua` hook is required; then a single marked line is appended.
- Rex blocks keep running when the desktop client disconnects (server-side sessions); automated check = no-client isolated server, real disconnect = manual checklist.
- Single task (not split), implemented in the listed phases; the Phase 0 plan in Implementation Notes is the design checkpoint, and the implementer only stops for user input if a Phase 0 finding contradicts these assumptions.
- No new config mechanism beyond `WT_MULTIPLEXER` and `WT_LAYOUT_FILE` (plus the existing `REX_CONFIG`/`WORKTREES_DIR`).

## Implementation Notes

**2026-11-27 (implementation):**

*Plan / backend split (Phase 0, recorded after the fact).* Shared code in `bin/worktrees.sh`: validation, repo/task context, base records, worktree locks, layout parsing (`load_layout`, `layout_command`, `layout_program`), backend selection (`resolve_multiplexer`), and every command. The backend interface is `<mux>_{require,session_name,window_exists,list_windows,create_task_window,activate,close_window_if_exists}` for `tmux` (same file), `none` (same file) and `rex` (`bin/worktrees-rex.sh`, which drives `rex/wt.lua` through `rex do --args -`). Lua ops: `find`, `list`, `create` (`session.create` or `session.new_window`, with a declarative layout tree built from the layout file), `focus` (`session.focus_window`) and `close` (`session.close_window`, deferred when `REX_BLOCK` is in the window).

*Findings that changed the assumptions:*
- **Rex detection:** a Rex block sets `REX_BLOCK` (plus `TERM=xterm-rex`, `TERM_PROGRAM=rex`, `COLORTERM=truecolor`), but **not** `REX_SESSION`. Auto-detection uses `REX_BLOCK` only, as Workmux does.
- **No working-directory check:** the block `pwd` method returns `{}` without shell integration, and `window inspect` exposes no cwd. Identity is therefore the repo-hashed session label plus the window label, with windows acted on by ID. Duplicate labels are an error, not a guess. This is the fallback the edge-case list allowed for.
- **Atomic creation:** `session.new_window` / `session.create` build a whole layout or nothing. Partial creation can't leave a half-built window; `rex_create_task_window` still closes the window if anything after creation fails. The failure test forces it with the server's `--max-blocks`.
- **Isolated test server:** works without login, using `REX_RUNTIME_DIR` + `REX_HOME` + `rex server run --state-dir --config --restore=false`. A custom `--listen unix:` endpoint is refused as anonymous, so the default socket under a temp `REX_RUNTIME_DIR` is used instead.
- **Session attach:** `rex.call` returns `(nil, err)` rather than raising, and mutations need `session.attach` first. Both are handled in `wt.lua`.
- **No autostart:** every `rex` call uses `--autostart=false`, so `wt` never starts a server and a stale environment gives a clear error.

*Decisions:*
- **Pane commands:** typed into an interactive shell (`initial_input`), not used as the block's command. This matches tmux `send-keys`, so a pane stays a shell after the program exits.
- **Deferred self-close:** in Rex it closes the whole window at exit. tmux still stops the other panes immediately.
- **cc-docker:** new `--name NAME` / `--name=NAME`, forwarded to the inner `claude`. `TERM=xterm-rex*` is mapped to `xterm-256color` because the image has no `xterm-rex` terminfo, and `COLORTERM` is now forwarded when set (this also applies under tmux and plain shells). Nothing Rex-related reaches the container. These are covered in `test-docker-helpers.sh`, which is the test that covers the launcher, not `test-cc-docker-integrations.sh`.
- **Missing window message:** `open` with a missing window now also says "Run 'new <branch>' to recreate it." in tmux; the existing "No tmux window" text is kept.
- **Layout and failure tests:** `test-worktrees.sh` uses its own `WT_LAYOUT_FILE` (default shape, `claude` stub). The real default layout is tested separately with stub `docker` and `curl`, because cc-docker looks up the latest Claude version with curl.
- **Provisioning:** `rex/configure_rex.sh` added to `setup/setup.sh` and to the setup-hash file list in `tests/create-test-envs.sh` (and `docs/testing.md`). It is not added to `setup-remote-vm.sh`: if the dev VM is provisioned with the minimal profile, run `rex/configure_rex.sh` by hand. It only links `wt.lua`, and the `wt` backend itself doesn't need it.

*Amendment 2 (app switching):*
- **Mechanism:** a Rex app performs `session.select` itself; the server only relays `client.perform`. Arguments follow Workmux (`session_id`, `window_id`, both IDs). The app accepts requests from other connections only with Remote Control on, so every failure mode is a warning, not an error: the window is already active in its session.
- **Test stand-in:** a `rex do` script declares the action (`client.keymap`), sets a label (`client.set_label`), handles `client_perform_requested` (the event is the handler's 2nd argument) and answers with `client.reply`. Its reply needs a non-null `result`. It connects as kind `cli`, so tests address it through `REX_CLIENT`; the automatic app-kind choice can only be checked with the real app (manual step 6). The server's `--max-blocks` in the test went from 24 to 64 for the extra windows.
- **Not verified:** the real Rex app's `session.select` argument names come from Workmux's source, not from a live app here. A mismatch would surface as the refused/Remote Control warning, not a failure.

*Not done / follow-ups:*
- **Agent status / resume across Docker:** documented in `docs/worktrees.md`. The recommendation is OSC 7501 status from Claude Code hooks inside the image; an OSC 7577 trust rule needs a separate review.
- **Not verified here:** the desktop-client steps (Mac client → VM, resizing, disconnect/reconnect, cc-docker against a real container under Rex). They are in the manual checklist in `docs/worktrees.md`. Rex was only exercised headless on the VM.

