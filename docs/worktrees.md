# Worktree tasks: `wt`, tmux and Rex

`wt` (`bin/worktrees.sh`, aliased in `sh/setenv.sh`) gives every concurrent dev or Claude Code task its own branch, its own Git worktree under `$WORKTREES_DIR/<repo>/<branch>` (default `~/worktrees`), and its own terminal workspace: a window built from a template (by default `bare`: the agent, cc-docker, in one pane; `extended` adds lazygit and a shell), all started in the worktree.

Two multiplexers are supported on equal terms: **tmux** and **[Rex](https://rex.sh)**. Neither is a fallback for the other. Git worktree management is the same code for both; only window creation, lookup, focus and closing differ, behind a small backend interface (`<backend>_require`, `_session_name`, `_window_exists`, `_list_windows`, `_create_task_window`, `_activate`, `_close_window_if_exists`).

| File | Role |
|---|---|
| `bin/worktrees.sh` | Commands, Git/worktree lifecycle, layout parsing, backend selection, tmux and `none` backends |
| `bin/worktrees-rex.sh` | Rex backend (sourced) |
| `rex/wt.lua` | Rex API work (`rex do`): find, list, create, focus and close windows |
| `bin/wt-templates/` | Window templates (`bare`, `extended`) and their format (`README`), shared by both backends |
| `bin/wt-agents.conf` | Agents a template's `{agent}` can run (`cc-docker`, `claude`, `codex`, `opencode`) |
| `rex/configure_rex.sh` | Rex configuration (run by hand; not part of `setup/setup.sh`) |

## Commands

| Command | Git / worktree | tmux | Rex | `none` |
|---|---|---|---|---|
| `wt new <branch>` | Creates branch (from the current branch, recorded as `wt.<branch>.base`), worktree, lock. Idempotent | Creates the window if missing, then switches to it (inside tmux) or attaches (in a terminal) | Creates the window if missing, then brings it up in the Rex app (see below) | Prints the worktree path |
| `wt open <branch>` | Requires the worktree | Switches/attaches; error if the window is gone | Brings the window up in the Rex app, across repo sessions; error if the window is gone | Prints the worktree path |
| `wt here [--new \| --close [~N]]` | None: window only, no branch, worktree or record | Opens or brings up a window in the current checkout (see `wt here`) | Same, plus the app switch | Prints the checkout path |
| `wt list` | Tasks of this repo: base, git state, commits ahead, then "Other windows in this repo's session" (`here` windows and windows opened by hand) | `TMUX` column: `running`/`stopped` | `REX` column: `running`/`stopped` | One `NONE` column: `-`; no "other windows" |
| `wt rebase` / `fi` | Rebases onto the recorded base | — | — | — |
| `wt done` / `ri` | Rebase + fast-forward into base; keeps worktree and branch | Closes the window, in every available backend | Closes the window, in every available backend | — |
| `wt cleanup <branch> [--force]` | Refuses dirty/unmerged without `--force`; removes worktree, branch, base record | Closes the window after the worktree is gone, in every available backend | Same | — |

A window is closed only **after** the git step succeeds, so a refused or failed `done`/`cleanup` leaves the workspace alone. When `wt` runs in a pane of the window it is closing, the close is deferred until it exits successfully (tmux also stops the other panes right away). The worktree and window lifecycles are separate: closing a window by hand never touches the worktree, branch, base record or lock; `wt list` then shows `stopped`, and `wt new <branch>` recreates the window.

## Choosing the backend: `WT_MULTIPLEXER`

| Value | Behavior |
|---|---|
| `auto` (default) | In order: `$TMUX` set → tmux; `$REX_BLOCK` set (inside a Rex terminal) → Rex; a Rex server reachable → Rex; tmux installed → tmux (detached session + attach); else `none` |
| `tmux` | tmux. Error if tmux isn't installed |
| `rex` | Rex. Error if `rex` isn't installed or no Rex server is reachable |
| `none` | Worktrees only: no window is ever created, focused or closed |

- **Rex before tmux outside any multiplexer.** In a plain shell (e.g. SSH without tmux), a reachable Rex server wins over tmux. The dotfiles install tmux everywhere, but Rex is installed by hand, so an installed and running Rex means you want to use it. Rex installed but not running falls back to tmux silently: that is the auto rule, not a substitution. The probe is one `rex server status` with a 2s timeout, and never starts a server.
- tmux started inside a Rex terminal has both `$TMUX` and `$REX_BLOCK`: the innermost multiplexer, tmux, wins.
- An explicitly chosen (or auto-detected) backend that can't be used is an error, reported before any git change. `wt` never silently switches to another backend.
- `wt` never starts a Rex server (`rex --autostart=false` everywhere): a stale `$REX_BLOCK` after a server restart gives "no Rex server is reachable" instead of an empty new server.
- `rebase` doesn't use a workspace and ignores `WT_MULTIPLEXER`.

## Both tmux and Rex in use: cross-multiplexer awareness

A task can end up with a window in each multiplexer, for example a tmux window from before Rex was installed and a Rex window opened later. "Available" means tmux installed, and Rex installed with a reachable server. For the backend `wt` didn't select:

- **Warning.** `new`, `open` and `here` warn when the other available backend has a window with the same name: `'<b>' also has a tmux window (session '<s>'): two Claude sessions may be editing this worktree.` They proceed in the selected backend and never touch the other window.
- **Closing.** `done`, `cleanup` and `here --close` close the window in **every** available backend, so no window is left running in a deleted worktree. Each is logged. The backend `wt` runs in still defers its own window to exit; the other is closed right away.
- **`wt list`** shows one column per available backend (`TMUX`, `REX`). With only one available, it shows one column as before.
- **Not covered.** A backend that isn't available (Rex not running, tmux not installed) is skipped. `WT_MULTIPLEXER=none` touches neither. Moving a task from tmux to Rex is manual: close the old window yourself, since closing it ends whatever Claude is doing there.

## `wt here`: a window in the current checkout

`wt here` opens a workspace window (template and agent as for `wt new`) in the checkout you're in, without creating a branch, worktree or `wt` record. Use it for a Claude session on an existing branch.

- **Name.** The window goes in this repo's session and is named after the current branch. On a detached HEAD it is `<repo>@<short commit>`. Every pane starts at the checkout's top level, even when you run it from a subdirectory.
- **Again.** Running `wt here` when the window exists brings it up, like `wt open`.
- **More windows.** `wt here --new` adds `<branch>~2`, `~3`, … (lowest free number). `~` can't appear in a git branch name, so these never collide with a real branch. Each gets its own Claude session name through the layout's `{name}`. Two Claude sessions in one checkout can step on each other: that's what `wt new` worktrees avoid.
- **Close.** `wt here --close` closes the branch's window; `wt here --close ~N` closes `<branch>~N`. No git change.
- **In a `wt` task worktree.** The current branch is the task's branch, so `wt here` acts on the task's own window: it brings it up, or recreates it if it's gone. It never makes a duplicate.
- **`WT_MULTIPLEXER=none`.** Prints the checkout path.
- **Limitation.** Windows are named per repo session, not per checkout: the same branch checked out in two places (main checkout and a worktree `wt` doesn't manage) maps to one window.

## Options: multiplexer, template, agent

Options go anywhere after the command (`--` ends them):

| Option | Meaning | Commands |
|---|---|---|
| `--tmux`, `--rex`, `--none`, `--mux NAME` | The multiplexer for this command, over `WT_MULTIPLEXER` | `new`, `open`, `here`, `list`, `done`/`ri`, `cleanup` |
| `-t`, `--template NAME\|PATH` | Window template | `new`, `here` |
| `-a`, `--agent NAME` | Agent in the template's `{agent}` pane | `new`, `here` |

An option a command doesn't take is an error, before any git change. On `done`/`cleanup` the multiplexer flag picks the primary one; windows in the other available multiplexer are still closed. On `list`, the other available multiplexer still gets its column.

Examples: `wt new feature/x -t extended`, `wt new feature/y --agent codex --rex`, `wt here --new -t extended`, `wt cleanup feature/x --force --tmux`.

## Window templates and agents

A **template** says which panes a window has; an **agent** (the agentic harness) is what the template's `{agent}` pane runs. Shipped:

| Template | Window |
|---|---|
| `bare` (default) | The agent alone, full window |
| `extended` | The agent at 2/3 width; lazygit above a shell on the right (the window `wt new` made before templates) |

```
extended:                                    bare:
┌───────────────────────┬─────────────────┐  ┌─────────────────────────────────────────┐
│                       │     lazygit     │  │                                         │
│     agent             ├─────────────────┤  │                  agent                  │
│     (cc-docker)       │     shell       │  │               (cc-docker)               │
└───────────────────────┴─────────────────┘  └─────────────────────────────────────────┘
```

| Agent | Runs | Isolation |
|---|---|---|
| `cc-docker` (default) | `ai/claude-code/claude-code-docker.sh --name <window>` | Container |
| `claude` | `claude --name <window>` | **None**: runs on the host with your permissions |
| `codex` | `codex` | **None**: runs on the host with your permissions |
| `opencode` | `opencode` | **None**: runs on the host with your permissions |

**Choosing** (first match wins):
- Template: `--template`, then `WT_TEMPLATE`, then `WT_LAYOUT_FILE` (deprecated, with a notice), then the task's record, then `bare`.
- Agent: `--agent`, then `WT_AGENT`, then the task's record, then `cc-docker`.

A template value containing `/` is a file path. To get the pre-template 3-pane default back, put `export WT_TEMPLATE=extended` in your profile.

**Per task.** `wt new` records the template and agent in git config (`wt.<branch>.template`, `wt.<branch>.agent`, next to `wt.<branch>.base`), and `wt list` shows them (`-` for tasks created before templates). When the task's window is recreated (`wt new` again, or `wt here` in the task worktree), the recorded values are used unless a flag or env var says otherwise, in which case `new` records the new choice. `cleanup` removes the record. `wt here` windows outside task worktrees record nothing.

**Applies at creation only.** A window keeps the layout and agent it was created with. Passing `--template`/`--agent` for an existing window prints a notice and changes nothing. Close the window and run the command again, or use `wt here --new -t ...` for an extra window.

**Your own.**
- Templates: `~/.config/wt/templates/<name>.conf` (`$XDG_CONFIG_HOME` respected) adds a template, or replaces a shipped one with the same name.
- Agents: `~/.config/wt/agents.conf` adds agents or replaces shipped ones by name, one per line as `<name> -- <command>`. Its command may use `{name}`, `{branch}`, `{worktree}` and `{dotdir}`, but not `{agent}`.

**Template format** (full reference: `bin/wt-templates/README`), one pane per line:

```
<main|side> <title> <size> [focus] -- <command>
```

- One `main` pane: left, full height, `size` = width in percent (1-99 with side panes; up to 100 without, where it fills the window anyway).
- Zero or more `side` panes: stacked top to bottom on the right, in file order; `size` is a relative height weight (`1 1` = halves, `2 1 1` = half, quarter, quarter).
- `focus` on at most one line picks the pane focused after creation (default: main).
- `title`: letters, digits, `.`, `_`, `-`, or `{agent}` for the agent's name.
- `command`: typed into the pane's interactive shell, so the pane stays a shell in the directory when the program exits. A bare trailing `--` gives a plain shell. Placeholders:
  - `{agent}` is the agent's command, inserted as a command.
  - `{name}` (the window name), `{branch}`, `{worktree}` (the directory) and `{dotdir}` become shell-quoted values.
- Errors name the file and line, and `wt` stops before any git change. The first word of each command must be installed; it is checked up front.

Examples: a pane `side logs 1 -- tail -f {worktree}/app.log`; a template without `{agent}` (it then ignores `--agent`); an agent line `gemini -- gemini`.

Only "main pane + one right column" is supported; other shapes (bottom rows, nested splits) are not.

## Workspace identity

| | tmux | Rex |
|---|---|---|
| Session | One per repo: repo basename (`.`/`:` → `_`) | One per repo: `<basename>-<first 8 hex of sha256(canonical repo path)>` |
| Window | Labelled with the branch | Labelled with the branch; acted on by window ID once found |

Rex sessions embed a hash of the repository path, so two repos with the same basename never share a session or collide on a branch name. tmux keeps its existing basename-only naming (unchanged behavior); two same-basename repos share a tmux session there. Rex `pwd` reporting needs shell integration, so `wt` does not check a Rex window's working directory; the hashed session label plus the window label is the identity. Two Rex sessions with the same label, or two windows with the branch's label in one session, are reported as an error rather than guessed between.

## Claude Code (cc-docker) in Rex

The main pane runs `ai/claude-code/claude-code-docker.sh --name <branch>` in both backends (`--name` is forwarded to the container's `claude`). For Rex terminals:

- **TTY**: `docker run -it` when stdin and stdout are terminals, as in any Rex block; input, output and `SIGWINCH` (resizing) pass straight through Docker's TTY.
- **TERM / colors**: Rex sets `TERM=xterm-rex`, a terminfo entry the container doesn't have. cc-docker maps `xterm-rex*` to `xterm-256color` and forwards `COLORTERM` (Rex sets `truecolor`).
- **Mounts, config and credentials**: unchanged: the worktree is mounted at its own path, and `~/.claude` state persists across runs as before.
- **Mouse**: tmux gets its socket bridged into the container for copy-mode; Rex does not (see Agent awareness), so cc-docker disables Claude Code's mouse clicks there, as it does outside tmux. Native terminal selection works.
- **Resume**: `cc-docker -r <session-id>` works the same from any terminal.
- **Isolation**: nothing from Rex crosses into the container: no `REX_*` variables, no Rex socket, no host execution.

## Reconnecting and persistence

Rex blocks, like tmux panes, live in the server on the development VM. Closing the Rex desktop client, or losing the connection, leaves every block and its process (Claude Code in Docker included) running. Reconnecting shows the same sessions and windows with their output. The `rex server stop` command, or rebooting the VM, does end them. Rex saves sessions on a clean stop and can restart them; Claude Code's own `--resume` (via `cc-docker -r <id>`) is the way back into a conversation after that.

## Switching the Rex app: `wt open` / `wt new`

Like tmux's `switch-client`, `wt open <branch>` (and `wt new`) brings the task window up in the Rex desktop app, even when the app is showing another repo's session:

1. The window becomes the active window of its repo's session (`session.focus_window`).
2. `wt` asks a connected Rex app to perform its own `session.select` action with the session and window IDs (`client.perform`), the same call Workmux uses.

Which app is asked: the one named by `REX_CLIENT` (an ID or label, as for `rex -C`). Otherwise, the app showing the session `wt` runs in (from `$REX_BLOCK`), then an app already showing the target session, then the first connected app.

The Rex app only accepts actions from other connections when **Remote Control** is on (Rex app: Settings > Rex Server; off by default). The outcomes:

| Situation | `wt` says | Exit |
|---|---|---|
| App switched | `Showing Rex window '<b>' ... in the Rex app.` | 0 |
| No app connected (e.g. headless) | `... (no Rex app connected to switch)` | 0 |
| App refused (Remote Control off) or didn't answer within 5s | warning plus `Switching the app's view needs Remote Control on ...; or open session '<s>' there.` | 0 |
| `REX_CLIENT` names no connected client | warning naming it | 0 |

In each case the window is already active in its session, so opening that session in the app shows it. `wt` reads `REX_CLIENT` itself and clears it for its own `rex` calls, so a stale value can't break them.

## Rex installation and configuration

- Rex is not installed by `setup.sh`: it is a preview release that needs an account login. Install it from <https://rex.sh> (client on the Mac, server on the VM), then run `rex/configure_rex.sh`.
- `rex/configure_rex.sh` is not run by `setup/setup.sh`; run it by hand. On macOS it first symlinks the app-bundle `rex` into `~/.local/bin` (the app only puts it on PATH inside Rex terminals, so `wt` would not find it elsewhere). Without `rex` it logs one line and changes nothing; tmux is unaffected. With `rex` it links `rex/wt.lua` into Rex's config directory (`dirname $REX_CONFIG`, else `${XDG_CONFIG_HOME:-~/.config}/rex`) and runs `rex config check`. It never installs, upgrades or reconfigures Rex and never edits `init.lua`: the `wt` backend runs `rex/wt.lua` by path, so no `init.lua` hook is needed. Rerunning it changes nothing.
- Rex updates: `wt` uses the documented CLI (`rex do`, `rex server status`) and server API methods (`session.list/view/create/new_window/focus_window/focus_block/close_window`), verified with `rex 0.1.0-preview.25` (API revision 24). After an update, `tests/test-cases/test-worktrees-rex.sh` checks them against an isolated server.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `no Rex server is reachable` | Start it (`rex server start`), or check `REX_RUNTIME_DIR`/`-S`. Use `WT_MULTIPLEXER=tmux` or `none` meanwhile |
| `No Rex window for task '<b>'` / `No tmux window ...` | The window was closed. `wt new <b>` recreates it (worktree untouched) |
| `... also has a tmux/Rex window` warning | The task is open in both multiplexers. Keep one: close the other window by hand. `done`/`cleanup` close both |
| `wt` picks Rex in a plain shell, but you want tmux | Rex is preferred when its server is reachable. Run inside tmux, set `WT_MULTIPLEXER=tmux`, or stop the Rex server |
| `wt open` doesn't switch the Rex app (Remote Control hint) | Turn on Remote Control in the Rex app (Settings > Rex Server), or open the named session in the app. With several apps connected, set `REX_CLIENT` to the one to switch |
| A pane was closed by hand | Close the whole window, then `wt new <b>` |
| `Could not create Rex window` | Nothing was created (Rex builds a window atomically); fix the cause (often a server limit such as `--max-blocks`) and rerun `wt new` |
| `more than one window labelled '<b>'` | A window was created or renamed by hand with the branch's label; close or rename one |
| `Layout file ...:N: ...` / `<file>:N: ...` | Fix line N of that template or `agents.conf` |
| `Unknown template` / `Unknown agent` | Use one of the names listed in the message. For a task whose recorded template/agent was deleted, pass `--template`/`--agent` |
| Window has the wrong layout after `--template` | Templates apply at creation: close the window and run again, or `wt here --new -t NAME` |
| `Missing required command(s): ...` | Install them, or change the layout |
| Colors look wrong in cc-docker under Rex | Check `TERM`/`COLORTERM` in the pane; cc-docker maps `xterm-rex` |

## Known differences between Rex and tmux

- Session names: tmux uses the repo basename; Rex adds a path hash.
- `open`/`new` activation: tmux switches the client or attaches; Rex asks the connected app to select the window, which needs Remote Control on in the app (see Switching the Rex app). Outside any terminal, tmux only warns; Rex works from anywhere (even plain SSH) as long as an app is connected.
- Deferred self-close: tmux stops the other panes immediately; Rex closes the whole window at exit.
- Mouse support for Claude Code: tmux's socket bridge enables it; under Rex clicks are disabled in favor of native selection.

## Agent awareness across the Docker boundary (investigation, not implemented)

Rex shows agent state per block and can restart programs after a server restart. Options for cc-docker, without giving the container control over the host:

1. **In-band escape sequences (recommended).** Programs report status by writing OSC 7501 (`idle`, `working`, `done`, `blocked`, `error`, with `permission`/`question`/`auth` kinds) and a restart command with OSC 7577 to their terminal. A Claude Code hook inside the image (`Notification`, `Stop`, `UserPromptSubmit`) can write these to its controlling TTY, and they reach the Rex block through `docker run -it` like any output. The container gets no socket and no new privilege; the worst a compromised container can do is display a misleading status in its own block, which it could already fake with ordinary output. OSC 7577 restart commands are subject to Rex's trust rules (built in: `claude --resume <uuid>`, which matches native Claude, not `cc-docker -r <uuid>`); a user rule in `init.lua` would be needed, and it should be reviewed because a restart runs that command on the host.
2. **`rex skill setup` inside the container.** The skill and hooks call the `rex` CLI, which needs the Rex socket: this grants full control of every session on the host. Rejected for this repo's threat model.
3. **Host-side watcher.** A host process follows `program_status`/Docker events and maps containers to blocks. No container privilege, but more moving parts and a fragile container↔block mapping.

Recommended next step: a follow-up task for option 1, OSC 7501 status from Claude Code hooks in the cc-docker image (status only), then a separately reviewed decision on an OSC 7577 trust rule for `claude-code-docker.sh -r <uuid>`.

## Testing

Automated (`/run-tests`):

- `tests/test-cases/test-worktrees.sh` (tmux, real isolated server, Rex made unreachable): backend selection (auto in tmux, in Rex, both, neither; explicit overrides; invalid value; unavailable backend without substitution), `none` mode with failing tmux/rex stubs, the default and custom layouts (pane count, order, titles, proportions, focus, placeholders, zero side panes), layout file errors, `wt here` (naming, `~N`, close, detached HEAD, subdirectory, inside a task worktree, `{name}`/`{branch}`, `none`, bad options), the `list` "other windows" section, and the existing lifecycle scenarios.
- `tests/test-cases/test-worktrees-rex.sh` (requires `rex`; skipped where it's missing): an isolated Rex server (`REX_RUNTIME_DIR`, `--state-dir`, `--restore=false`), covering layout and per-block directories, no duplicates, `open` activation, switching the app's view (a `rex do` stand-in app that accepts or refuses `session.select`, plus no app and an unknown `REX_CLIENT`), two worktrees, same-basename repos, manually closed window, atomic creation failure and recovery, headless running, `done`/`cleanup` closing, self-cleanup from inside the window, and an unreachable server. With an isolated tmux server alongside it, it also covers `wt here` in Rex, Rex-first `auto` (reachable, unreachable, inside tmux, inside Rex with the server down) and cross-multiplexer behavior (warnings both ways, `list` columns, `done`/`cleanup`/`here --close` closing in both, Rex unreachable, `none`).
- `tests/test-cases/test-rex-configure.sh`: provisioning with and without Rex, `init.lua` preserved, idempotent reruns, `REX_CONFIG`.
- `tests/test-cases/test-docker-helpers.sh`: cc-docker `--name`, `TERM` mapping and `COLORTERM`.

Manual acceptance (MacBook Rex client → development VM):

1. Connect the Rex client to the VM. In a Rex terminal: `echo $REX_BLOCK` is set; `cd` into a repo.
2. `wt new feature/rex-check -t extended`: one window labelled `feature/rex-check`, Claude (cc-docker) left at about 2/3 width, lazygit above shell on the right, all in the worktree; Claude focused. A plain `wt new feature/rex-bare` gives one full-window cc-docker pane (`bare`).
3. Claude is interactive: type, use `/` commands and arrows; colors look right (`echo $TERM` inside Claude's shell tool shows `xterm-256color`).
4. Resize the client window and split sizes: Claude, lazygit and the shell redraw correctly.
5. `wt new feature/rex-check` again: no second window. `wt open` from another task's shell focuses it.
6. Remote Control on in the Rex app (Settings > Rex Server): from a terminal in **another repo's** session, `wt open feature/rex-check` switches the app to this repo's session and window. With Remote Control off, `wt` prints the Remote Control hint and the window is waiting as the session's active window.
7. Start a long task in Claude, quit the Rex client, wait, reconnect: Claude is still running with its output.
8. Close the window by hand; `wt list` shows `stopped`; `wt new feature/rex-check` brings it back.
9. Commit something, `wt done feature/rex-check`: the window closes; `wt cleanup feature/rex-check` removes the worktree.
10. In the main checkout: `wt here` opens a window named after the branch; `wt here --new` adds `<branch>~2`; `wt list` lists both under "Other windows"; `wt here --close ~2` closes it. Same over SSH in tmux.
11. With the Rex server running, from a plain SSH shell (no tmux): `wt here` creates a Rex window, not a tmux one. With a task open in tmux too, `wt open` warns about the tmux window, and `wt done` closes both.
12. Over plain SSH with tmux (`WT_MULTIPLEXER` unset, inside tmux): `wt new -t extended` still creates the tmux window with the same layout.
13. Templates and agents:
    - `wt new feature/a -a claude` gives a bare window running native Claude.
    - `wt list` shows `bare` / `claude` for that task.
    - Close the window and run `wt new feature/a` again: it comes back with the same template and agent.
    - `wt here --new -t extended` adds an extended window.
    - `wt new feature/b --tmux` from a Rex terminal creates the window in tmux.

## References

- Rex: <https://rex.sh>; `rex help`, `rex api list`, `rex api describe <method>`, `rex do --help`
- Workmux: <https://github.com/raine/workmux>, and its Rex guide <https://workmux.dev/guide/rex/>. Not a dependency. Reviewed for patterns, and the same choices hold here: detection via `$REX_BLOCK`, windows created with `session.new_window` and a declarative layout, identity by window label plus Rex IDs, one private Rex server per test run. Workmux's app switch (`session.select` with `session_id`/`window_id` on an app client, preferring the one showing the caller's session, with a Remote Control hint on failure) is mirrored here. Difference: Workmux calls `rex api call` per method from its own code, while `wt` keeps the Rex logic in one Lua script.
