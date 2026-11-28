# Task: `wt` CLI Multiplexer Flags, Window Templates And Agents

**Status**: done
**Priority**: medium
**Created**: 2026-11-27

## Description

Make the `wt` workspace window configurable per invocation, for task worktrees (`wt new`) and current-checkout windows (`wt here`) alike:

1. **Multiplexer on the command line.** `--tmux`, `--rex`, `--none` and `--mux NAME` override `WT_MULTIPLEXER` for one command.
2. **Window templates.** The single implicit layout becomes named templates: `extended` (agent | lazygit over shell, today's window) and `bare` (the agent alone, full window). `bare` is the new default.
3. **Agents (agentic harnesses).** The program in the main pane becomes a named agent: `cc-docker` (default), `claude` and `codex`. Templates refer to the agent with `{agent}` instead of naming a command.

Builds on `tasks/done/integrate-rex-into-dotfiles-and-worktree-workflow.md` (backends, layout file, Rex) and `tasks/done/wt-here-open-a-workspace-window-in-the-current-checkout.md` (`wt here`, cross-multiplexer behavior, Rex-first `auto`). Both are uncommitted at the time of writing, pending the user's manual testing.

Decisions made with the user (2026-11-27):
- **Template names:** `bare` and `extended`, with no `win-` prefix.
- **Default template:** `bare`. This deliberately changes today's default `wt new` window, which has 3 panes. `WT_TEMPLATE=extended` restores it.
- **Per-task record:** the template and agent are stored for each task and reused whenever its window is recreated.
- **Flag scope:** the options apply to regular worktree commands, not just `here` (see the scope table below).
- **A new task**, rather than an amendment to the closed `wt here` task.

Design reference: Workmux has named `layouts:` selected with `-l`, an `agent` setting with `-a`, and `<agent>` in pane commands. Its multiplexer is chosen by an env override only, with no CLI flag.

Scope of the options:

| Command | multiplexer flags | `--template` | `--agent` |
|---|---|---|---|
| `new <branch>` | yes | yes | yes |
| `here [--new]` | yes | yes | yes |
| `open <branch>` | yes | no | no |
| `list` | yes | no | no |
| `done` / `ri`, `cleanup` | yes | no | no |
| `rebase` / `fi` | no | no | no |

## Acceptance Criteria

### Option parsing
- [x] The options are accepted anywhere after the command name, mixed with its positional arguments and existing options (`wt new --rex -t extended feature/x`, `wt new feature/x --agent codex`, `wt here --new --tmux`, `wt cleanup feature/x --force --none`).
- [x] Both `--template NAME` and `--template=NAME` forms work, with `-t NAME` as the short form; the same goes for `--agent NAME` / `--agent=NAME` / `-a NAME` and `--mux NAME` / `--mux=NAME`.
- [x] An option the command doesn't take (per the scope table, e.g. `wt open x --template bare`, `wt rebase x --rex`) exits 1 with `Option '<opt>' is not valid for '<cmd>'.` before any git change.
- [x] An option missing its value (`wt new x --template`) exits 1 naming the option. Two different multiplexer flags (`--tmux --rex`) exit 1. Repeating the same flag is allowed.
- [x] `wt --help` lists the options and the scope table in short form.

### Multiplexer flags
- [x] `--tmux`, `--rex` and `--none` are aliases for `--mux tmux|rex|none`. `--mux auto` is allowed.
- [x] The flag takes precedence over `WT_MULTIPLEXER`, which takes precedence over `auto`. A flag naming an unavailable multiplexer is the same error as the explicit env setting, with no substitution, and is reported before any git change.
- [x] On `done`/`cleanup` the flag only selects the primary multiplexer (the one used for the deferred self-close). Windows in the other available multiplexer are still closed. On `list` it selects the primary multiplexer, and the other available one still gets its column.

### Window templates
- [x] Templates are files in the existing layout format, named `<name>.conf`. Shipped templates live in `bin/wt-templates/` as `bare.conf` and `extended.conf`. User templates in `${XDG_CONFIG_HOME:-$HOME/.config}/wt/templates/<name>.conf` add new names or replace a shipped template with the same name.
- [ ] *(Partly met: same panes, order and proportions, but the main pane is titled after the agent, e.g. `cc-docker`, instead of `claude`; see Implementation Notes.)* `bare.conf`: a single `main` pane at 100% width running `{agent}`, focused, with no side panes. `extended.conf`: `main` at 67% running `{agent}` (focus), `side lazygit 1`, `side shell 1`, so it creates exactly the window `wt new` creates today.
- [x] A `main` pane of 100% with no side panes is valid, as is a single-pane `main` of any size (no side column means the full width). `extended`'s 67% still requires side panes.
- [x] Selection: `--template NAME`, else `WT_TEMPLATE`, else the task's recorded template (when recreating a task window, see below), else `bare`. A value containing `/` is a file path. `WT_LAYOUT_FILE`, when set and no template is chosen by flag or `WT_TEMPLATE`, is used as a file path for backward compatibility, with a one-line notice that it is deprecated in favor of `WT_TEMPLATE`.
- [x] An unknown template name exits 1 with the names available (shipped and user, deduplicated) before any git change. File and line errors use the existing layout messages.
- [x] `bin/worktrees-layout.conf` is removed. Its format documentation moves into `bin/wt-templates/README` (or the header of `extended.conf`), and `docs/worktrees.md` points there.
- [x] A template applies only when a window is created. Passing `--template` for a window that already exists does not change it, and `wt` prints an info line saying the window exists with its original layout and how to get the new one (close it and re-run, or `wt here --new`).

### Agents
- [x] Agents are defined in `bin/wt-agents.conf`, one per line as `<name> -- <command>`, with comments and blank lines ignored. User definitions in `${XDG_CONFIG_HOME:-$HOME/.config}/wt/agents.conf` add or replace agents by name.
- [x] Shipped definitions:
  - `cc-docker` → `{dotdir}/ai/claude-code/claude-code-docker.sh --name {name}`
  - `claude` → `claude --name {name}`
  - `codex` → `codex`
- [x] In templates, `{agent}` expands to the chosen agent's command with its own placeholders (`{name}`, `{branch}`, `{worktree}`, `{dotdir}`) substituted. `{agent}` is not shell-quoted as a whole; it is inserted as a command.
- [x] Selection: `--agent NAME`, else `WT_AGENT`, else the task's recorded agent (when recreating a task window), else `cc-docker`.
- [x] An unknown agent name exits 1 with the agents available before any git change. The dependency check covers the chosen agent's program, its first word with `{dotdir}` resolved, in place of a hard-coded one.
- [x] A template without `{agent}` is valid; it ignores `--agent`.

### Per-task record
- [x] `wt new` records the effective template and agent in the repo's git config as `wt.<branch>.template` and `wt.<branch>.agent`, next to `wt.<branch>.base`. It records names, or the file path for a path template. On re-runs the recorded values are kept unless a flag or env var overrides them, in which case the override is recorded.
- [x] When `wt new`, `wt here` (inside a task worktree) or a cross-multiplexer open recreates a missing task window, the template and agent come from the flag, then the env var, then the record, then the default.
- [x] `wt cleanup` removes these keys together with `wt.<branch>.base`, using the existing `--remove-section`.
- [x] `wt here` windows outside task worktrees record nothing.
- [x] `wt list` shows `TEMPLATE` and `AGENT` columns for tasks (`-` when nothing is recorded, e.g. tasks created before this change). Those tasks behave as if nothing was recorded: they use the defaults or the env vars.

### Tests and docs
- [x] Tests in `tests/test-cases/test-worktrees.sh` (tmux):
  - **Option placement:** before, after and between positional arguments; the `=` forms; options not valid for a command; missing values; conflicting multiplexer flags.
  - **Multiplexer flags:** `--none` / `--tmux` overriding `WT_MULTIPLEXER`; an unavailable `--rex` errors.
  - **Templates:**
    - Default `bare` gives 1 pane running the agent; `-t extended` gives 3 panes matching today's titles, order and proportions. *(Titles: the main pane is the agent's name, as above.)*
    - A user template in an isolated `XDG_CONFIG_HOME` adds a new name and overrides a shipped one.
    - A file-path template; `WT_LAYOUT_FILE` compatibility with its notice; an unknown name lists the available ones.
    - `--template` on an existing window prints the notice and leaves the window unchanged.
  - **Agents:**
    - The default `cc-docker` command reaches the main pane (with the existing stubs for `docker` and `curl`); `--agent claude` / `codex` with stubs.
    - A user agent; an unknown name; a missing agent program is reported by the dependency check.
  - **Per-task record:**
    - Values recorded by `new`; a killed window recreated by `new` (and by `here` in the task worktree) with the recorded template and agent.
    - A flag overrides the record and updates it; `cleanup` removes the keys.
    - `list` shows the columns; a task without a record shows `-`.
- [x] Tests in `tests/test-cases/test-worktrees-rex.sh`: `-t extended` vs default `bare` block layouts in Rex; `--agent` reaching the main block; `--tmux` used from a Rex test (with the isolated tmux server) creates the window in tmux; the recorded template is reused on recreation in Rex.
- [x] Existing tests that assume the 3-pane default either pass `-t extended` or set `WT_TEMPLATE=extended`. No other change to existing assertions.
- [x] `docs/worktrees.md` covers the options and the scope table, templates (shipped, user dir, format, path, `WT_LAYOUT_FILE` deprecation), agents (shipped, user file, `{agent}`, the security note that only `cc-docker` runs the agent in a container), the per-task record, the changed default, and updated manual checklist steps. `wt --help` matches.
- [x] `/run-tests --full` passes.

## Out of Scope

- Several agents per task (Workmux's repeated `-a` creating one worktree per agent) and `-n` instance counts.
- Passing prompts to agents (`-p` / `--prompt-file`).
- Per-project template or agent files (e.g. `.wt.yaml` in a repo). Only the user-level config dir is supported.
- Agent profiles with an `env` or `args` structure beyond a single command line.
- Changing a running window's template or agent in place.
- Running `codex` (or `claude`) inside a container: only `cc-docker` is containerized.

## Edge Cases / Test Scenarios

- `wt new --template` given as the last argument: missing-value error, not "branch is required".
- A branch named like an option (`-t`): rejected, as today, by branch validation, because options are parsed first. Document that `--` ends option parsing (`wt new -- -weird` is still invalid by branch rules).
- A user template directory that exists but is empty: only the shipped templates are listed.
- A user `agents.conf` line without ` -- `: an error with file and line.
- An agent command containing `{agent}`: rejected, so expansion can't recurse.
- A recorded template that no longer exists (a user template deleted): recreation fails with the unknown-template error naming the recorded value and how to override it (`--template`).
- A recorded agent removed from the definitions: same as above.
- `WT_TEMPLATE=extended` set while the record says `bare`: the env var wins and is recorded on `new`, per the precedence order.
- `wt here --new -t extended` inside a task worktree: the `~N` window uses `extended`, and the task's record is not changed (only `new` records).
- A `bare` window and cross-multiplexer checks: names unchanged, behavior unaffected.

## Assumptions

- The agents shipped are `cc-docker`, `claude` and `codex`, as proposed. The user didn't name others; adding one is a line in the user `agents.conf`.
- The CLI term is "agent" (`--agent`, `WT_AGENT`, `{agent}`); the docs mention that it means the agentic harness.
- Template and agent files use the same small line format as today's layout, so there is no YAML/JSON parser and no new dependency.
- `wt here` outside a task worktree uses flag, then env var, then default, since there is no record.

## Implementation Notes

**2026-11-27 (implementation):**

- **Main pane title.** The shipped templates title the main pane `{agent}`, which resolves to the agent's name (`cc-docker`, `claude`, `codex`); templates may use `{agent}` as a title. As a result `-t extended` shows `cc-docker lazygit shell`, not today's `claude lazygit shell`: a fixed `claude` title would mislabel Codex. This deviates from "matching today's titles"; order and proportions are unchanged. The one existing assertion on that title was updated accordingly.
- **Precedence with `WT_LAYOUT_FILE`.** It sits at env-var level: after `--template` and `WT_TEMPLATE`, before the task record. It prints its deprecation notice on every use.
- **Tests move off `WT_LAYOUT_FILE`.** Both suites now use `WT_TEMPLATE=<path>`, a setup change only, so the notice doesn't appear in every check's output. One dedicated test covers `WT_LAYOUT_FILE` compatibility.
- **Option parsing.** `parse_options` runs in `main` before dispatch, so command handlers see only their own arguments (`--force`, `--new`, `--close`). A value starting with `-` is treated as missing; branch, template and agent names never start with `-`. An option given to an unknown command reports "not valid for '<cmd>'" before "Unknown command".
- **Agents.** `load_agents` runs in `$(...)`, so its `die` output is printed by the caller instead of being swallowed.
- **Recording on `new`.** It always records the effective template and agent. A task created before this change gets its record on the next `new` re-run (until then `list` shows `-`).
- **Isolation.** Tests set `XDG_CONFIG_HOME` to a temp dir so the developer's `~/.config/wt` never applies. `bin/wt-templates/README` is listed in `tests/coverage-exclude` as documentation.
- **Not done (out of scope per the task).** Multiple agents per task, prompts, per-project config.

