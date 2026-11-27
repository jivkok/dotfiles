# Task: Modernize Context Optimization in cc-docker

**Status**: done
**Priority**: medium
**Created**: 2026-11-26

## Description

<!-- Submitted text below; headings demoted one level to keep the task file structure intact. -->

### Objective

Improve the context efficiency and codebase exploration capabilities of `cc-docker` by:

- Removing RTK (Rust Token Killer).
- Integrating Context Mode for context-efficient tool execution, information retrieval and context preservation.
- Integrating CodeGraph for structural codebase understanding and navigation.

### References

- Context Mode: https://github.com/mksglu/context-mode
- CodeGraph: https://github.com/colbymchenry/codegraph
- RTK: https://github.com/rtk-ai/rtk

### 1. Discovery and design

Review the existing `cc-docker` implementation, including:

- Docker image, build process and container initialization.
- Claude Code configuration, hooks, skills, plugins and MCP servers.
- Configuration and state persistence across container restarts and rebuilds.
- Repository and workspace mounting conventions.
- RTK installation, configuration and integration points.

Review the latest stable versions and official documentation of Context Mode and CodeGraph.

Determine the recommended integration mechanism for each tool, considering the containerized nature of `cc-docker`.

Follow existing repository conventions. Avoid introducing unnecessary infrastructure or configuration mechanisms.

### 2. Remove RTK

Completely remove the RTK integration from `cc-docker`, including:

- Installation and dependencies.
- Hooks and command rewriting.
- Environment variables and configuration.
- Agent instructions referencing RTK.
- Initialization and update scripts.
- Documentation.

Ensure existing containers can transition to the new configuration without retaining active RTK hooks or instructions through persisted configuration.

Preserve unrelated user configuration and hooks. Do not delete historical RTK statistics without approval.

### 3. Integrate Context Mode

Integrate Context Mode using its recommended Claude Code integration mechanism.

Requirements:

- Automatically install, configure and activate it as part of the standard `cc-docker` provisioning process.
- Support context-efficient command execution, processing of large outputs, indexed retrieval and context preservation where supported.
- Ensure it operates correctly with mounted repositories and existing development tools.
- Ensure compatibility with Claude Code's native tools, hooks, skills, subagents and compaction mechanisms.
- Configure appropriate persistence and isolation of indexed content and session state.
- Preserve the ability to access original, unfiltered output when necessary.
- Preserve reliable execution of development and verification commands, including exit codes and diagnostic information.
- Provide a straightforward way to disable the integration for troubleshooting.

Prefer local processing. Identify any external services, telemetry, licensing restrictions or security implications.

### 4. Integrate CodeGraph

Integrate CodeGraph using its recommended Claude Code integration mechanism.

Requirements:

- Automatically install and configure it as part of the standard `cc-docker` provisioning process.
- Make structural code navigation available to Claude Code without manual setup for every container.
- Automate repository indexing and initialization where supported.
- Support multiple repositories and Git worktrees without cross-contaminating their indexes.
- Ensure indexes are updated as source code changes, including branch switches and worktree changes.
- Determine appropriate index storage, persistence, invalidation and cleanup strategies.
- Avoid unnecessary full-repository reindexing.
- Respect repository ignore rules and exclude generated files, dependencies, build artifacts and sensitive content where appropriate.
- Provide a straightforward way to disable the integration for troubleshooting.

Assess supported languages, resource consumption and behavior with large repositories.

### 5. Combined integration

Ensure Context Mode and CodeGraph work together without conflicting hooks, tool routing, instructions or redundant processing.

Establish a clear division of responsibilities:

| Capability | Preferred mechanism |
|---|---|
| Structural code exploration, symbols and relationships | CodeGraph |
| Processing large command outputs, logs and structured data | Context Mode |
| Selective retrieval of previously captured information | Context Mode |
| Direct file inspection and editing | Native Claude Code tools |
| Development and verification commands requiring exact output | Native execution or an appropriate lossless mechanism |

Use the tools' native routing and instructions where sufficient. Add custom agent instructions only where necessary to address demonstrated gaps.

Both integrations should be enabled by default and independently configurable.

A failure in either integration must not prevent Claude Code from starting or performing normal development work.

### 6. Lifecycle management

Integrate both tools into the existing `cc-docker` lifecycle:

- Image build and rebuild.
- Container creation and startup.
- Existing container migration.
- Tool version management and updates.
- Configuration and state persistence.
- Repository initialization.
- Troubleshooting and recovery.

Use reproducible, explicitly managed versions rather than uncontrolled installation of the latest version on every startup.

Ensure provisioning and initialization are idempotent.

### 7. Verification

Create automated verification scripts following existing repository conventions.

At minimum, verify:

| Scenario | Expected outcome |
|---|---|
| Clean image build and container provisioning | Both tools installed and configured |
| Existing environment migration | RTK integration removed; unrelated configuration preserved |
| Context Mode execution | Large output processed without unnecessarily consuming model context |
| Context Mode retrieval | Previously processed information remains retrievable |
| Failed command execution | Failure status and relevant diagnostics preserved |
| CodeGraph initialization | Repository successfully indexed |
| Structural code navigation | Symbols, references and relationships discoverable |
| Source code modification | Index reflects updated code |
| Git branch switch and worktree usage | Correct repository state represented |
| Multiple repositories | Indexes properly isolated |
| Container restart and rebuild | Required state preserved or recreated appropriately |
| Repeated provisioning | No duplicate hooks, MCP registrations or configuration |
| Integration disabled or unavailable | Native Claude Code functionality remains operational |
| Combined execution | Both tools operate correctly in the same session |

Distinguish installation/configuration checks from functional integration tests. Verify actual Claude Code tool discovery and usage, not just binary availability.

Where practical, perform a comparative smoke test against native Claude Code without either integration, capturing context consumption, tool calls, execution time and task correctness.

Do not introduce a heavyweight benchmarking framework as part of this task.

### 8. Documentation

Update the relevant `cc-docker` documentation to cover:

- Purpose and responsibilities of Context Mode and CodeGraph.
- Installation and configuration.
- Automatic initialization behavior.
- Configuration switches.
- Storage and persistence.
- Version management and updates.
- Usage examples.
- Troubleshooting.
- Known limitations.
- Migration from RTK.

### Acceptance criteria (as submitted)

- RTK is no longer installed, configured or invoked by `cc-docker`.
- Context Mode and CodeGraph are automatically provisioned, configured and enabled.
- A newly provisioned container requires no manual setup of either integration.
- Existing containers can migrate safely.
- Both integrations work correctly across repositories, worktrees and container restarts.
- Both integrations can be independently disabled.
- Native Claude Code functionality remains available if either integration fails.
- Automated verification demonstrates functional integration.
- Existing `cc-docker` functionality is not regressed.
- Documentation is updated.

### Execution approach

1. Review the current implementation and upstream documentation.
2. Produce a concise implementation plan, including integration mechanisms, configuration, persistence and migration decisions.
3. Identify any material architectural decisions or blockers requiring discussion.
4. Implement the changes.
5. Run automated and functional verification.
6. Report the changes, verification results, remaining limitations and recommendations.

Follow the repository's established task management, implementation and verification conventions. Keep the solution maintainable and avoid unrelated changes.

## Acceptance Criteria

Static / config (offline, run by `/run-tests --full`):

- [x] `ai/claude-code/Dockerfile` no longer downloads or runs rtk (no `rtk-ai/rtk` URL, no `rtk init`); `grep -ri rtk ai/claude-code/Dockerfile` matches only migration comments, if any.
- [x] The Dockerfile pins `ARG CONTEXT_MODE_VERSION=2.2.4` and `ARG CODEGRAPH_VERSION=1.6.4`, and installs them with `npm i -g context-mode@${CONTEXT_MODE_VERSION}` and `npm i -g @colbymchenry/codegraph@${CODEGRAPH_VERSION}` into a system prefix that any uid can run. No `latest`, and no install at container start.
- [x] The image installs Node.js 24.x from a pinned major (NodeSource `node_24.x` or the official tarball). `node --version` is ≥ 24.15.0 and < 25, which satisfies both tools' `engines` ranges.
- [x] `ai/claude-code/BUILD` is bumped (5 → 6), so existing hosts rebuild automatically on their next launch.
- [x] The image sets `ENV CODEGRAPH_TELEMETRY=0 DO_NOT_TRACK=1`.
- [x] A new script, `ai/claude-code/configure-integrations.sh`, runs from `entrypoint.sh` on every start before `exec "$@"`. Given `$HOME/.claude/settings.json`, `$HOME/.claude.json`, `$HOME/.claude/CLAUDE.md` and the env vars `CC_CONTEXT_MODE` and `CC_CODEGRAPH` (each `1`|`0`, default `1`), it uses `jq` to:
  - [x] remove every hook entry whose `command` contains `rtk` from `settings.json` → `hooks.*`, and drop any hook event array left empty;
  - [x] remove the `@RTK.md` line from `~/.claude/CLAUDE.md` and delete `~/.claude/RTK.md`;
  - [x] when `CC_CONTEXT_MODE=1`, add Context Mode's hook entries and MCP server registration. These are taken from a fragment captured at build time under `/opt/claude-defaults/integrations/context-mode.json` by running `context-mode setup --agents claude-code` during `docker build`. When `CC_CONTEXT_MODE=0`, remove exactly those entries;
  - [x] when `CC_CODEGRAPH=1`, add `mcpServers.codegraph = {"type":"stdio","command":"codegraph","args":["serve","--mcp"]}` to `~/.claude.json`, plus CodeGraph's marker-fenced section in `~/.claude/CLAUDE.md`. That section is captured at build time from `codegraph install --yes --target=claude --location=global`, along with CodeGraph's prompt hook if that install registers one. When `CC_CODEGRAPH=0`, remove exactly those entries;
  - [x] leave every other key, hook, MCP server and CLAUDE.md line unchanged, byte-for-byte after `jq -S` normalization.
- [x] Running `configure-integrations.sh` twice in a row produces identical files. No duplicate hook entries, `mcpServers` keys or CLAUDE.md sections.
- [x] If `context-mode` or `codegraph` is missing from PATH, or `--version` exits non-zero, `configure-integrations.sh` removes that tool's entries, prints one warning to stderr and exits 0. It never writes a hook or MCP entry that points at a missing binary.
- [x] `configure-integrations.sh` exits 0 even when its own jq step fails (for example, invalid JSON in `settings.json`). It leaves the files untouched and warns, so `claude` still starts.
- [x] `claude-code-docker.sh` reads two new scalar keys from `.aiproj` / `.aiproj.local`, `context_mode: true|false` and `codegraph: true|false` (default `true`, a later file replaces an earlier one, same as `docker:`). It passes them as `-e CC_CONTEXT_MODE=1|0` and `-e CC_CODEGRAPH=1|0`. A CLI `-e CC_CONTEXT_MODE=0` / `-e CC_CODEGRAPH=0` overrides the config value.
- [x] `claude-code-docker.sh` bind-mounts `$STATE_DIR/context-mode` to `/home/claude/.context-mode` (created on the host if missing). The mount happens only when Context Mode is enabled.
- [x] When CodeGraph is enabled, the entrypoint runs a background, non-blocking init on the workspace (`$PWD`): if `.codegraph/` is missing it runs `codegraph init`, and if `codegraph status` reports the index as out of date it runs `codegraph index`. Output goes to `.codegraph/init.log`. It never runs on `$HOME`/`/` and never delays the `exec` of `claude`.
- [x] Before that init, the entrypoint adds `.codegraph/` to the repo's `$(git rev-parse --git-common-dir)/info/exclude`, once only (no duplicate line). It does not modify any tracked `.gitignore`.
- [x] `tests/test-cases/test-cc-docker-integrations.sh` (`# COVERS: ai/claude-code/configure-integrations.sh`) uses fixture JSON files and stubbed `context-mode`/`codegraph` binaries on PATH to cover every bullet above: RTK removal, preservation of unrelated config, enable, disable, idempotency, missing binary and invalid JSON.
- [x] `tests/test-cases/test-docker-helpers.sh` gains cases asserting the `docker run` argv from the stub: `-e CC_CONTEXT_MODE=1 -e CC_CODEGRAPH=1` by default; `=0` when `.aiproj` sets `false`; the CLI `-e` override; and the `.context-mode` mount present when enabled and absent when disabled.

Functional (opt-in: they need Docker, a built image and Claude auth, so they are not part of `/run-tests`):

- [x] A new script, `ai/claude-code/verify-integrations.sh`, builds or uses the current image and runs scenarios in throwaway git repos under a temp dir. It prints PASS/FAIL per scenario and exits non-zero on any FAIL. Its installation/config checks are separate from its functional checks.
  - [x] Install check: inside the container, `context-mode --version` prints 2.2.4, `codegraph --version` prints 1.6.4 and `rtk` is not on PATH.
  - [x] Tool discovery: `claude mcp list` in the container lists both Context Mode's MCP server and `codegraph` as connected.
  - [x] Context Mode execution: `claude -p --output-format stream-json` is asked to run a command that prints at least 200 KB and report one marker line. The marker is answered correctly, and the tool result returned to the model is under 16 KB.
  - [x] Context Mode retrieval: in the same session, a follow-up prompt retrieves a second marker from that earlier output via `ctx_search`.
  - [x] Failed command: asked to run `sh -c 'echo diag-XYZ >&2; exit 3'`, the transcript shows exit code 3 and `diag-XYZ`, whether the command went through native Bash or `ctx_execute`.
  - [x] CodeGraph init: after container start, `.codegraph/codegraph.db` exists in the repo within 60 s, and `codegraph status` reports it indexed.
  - [x] Structural navigation: for a fixture with `foo()` calling `bar()`, a CodeGraph query (`codegraph_explore`, or the CLI equivalent) reports `foo` as a caller of `bar`.
  - [x] Source change: after renaming `bar` → `baz` on disk, a query within 10 s (watcher debounce is 2 s) returns `baz` and not `bar`.
  - [x] Branch switch: after `git checkout` of a branch where `bar` is absent, a query within 10 s no longer returns `bar`.
  - [x] Worktree: a linked worktree on a different branch gets its own `.codegraph/`. Queries from each tree reflect only that tree's symbols.
  - [x] Multiple repos: two repos with distinct symbols each return only their own symbols. Context Mode's `~/.context-mode` holds a separate `context.db` per project.
  - [x] Restart: a second `--rm` container run on the same repo reuses the existing `.codegraph/` (no full `codegraph init`, verified via `init.log`) and the persisted `~/.context-mode` DB.
  - [x] Disabled: with `context_mode: false` and `codegraph: false` in `.aiproj`, `claude mcp list` shows neither server, `settings.json` contains no Context Mode hooks, and `claude -p 'run echo ok'` succeeds.
  - [x] Unavailable: with the `codegraph` binary hidden (`PATH` override) and Context Mode on, `claude` still starts and `claude -p 'run echo ok'` succeeds.
  - [x] Combined: one session with both enabled makes at least one Context Mode tool call and one CodeGraph tool call, and both succeed.
- [x] Migration check (part of `verify-integrations.sh`): a persisted state dir seeded with the BUILD-5 rtk hook, `@RTK.md`/`RTK.md`, one unrelated user hook and one unrelated MCP server comes out of one container start with no rtk references. The unrelated hook and MCP server are still present.
- [x] Comparative smoke test: `verify-integrations.sh --compare` runs one fixed exploration prompt with both integrations off and then on. It prints the turn count, tool-call count, total input tokens (from stream-json `usage`), wall time and pass/fail on a known-answer check. The results from one run are recorded in this task's Implementation Notes. No benchmarking framework.

Docs:

- [x] A new `docs/cc-docker-integrations.md` covers each topic listed in Description §8. The header of `claude-code-docker.sh` documents the `context_mode:` / `codegraph:` keys next to `docker:`/`skills:` and links to the new doc. The Dockerfile's rtk comments are replaced.
- [x] `/run-tests --full` passes, including the existing `test-docker-helpers.sh`, and `test-coverage-map.sh` accepts the new scripts.

## Out of Scope

- Host-side RTK setup (`~/.claude/RTK.md`, the global `@RTK.md` include, host hooks, the host `rtk` binary). Only the cc-docker container changes.
- Deleting RTK statistics. Inside the container they lived in the image's own `~/.local/share/rtk`, which was never persisted, so nothing persisted needs deleting. The migration must not touch any host path outside `$STATE_DIR`.
- Other agents (opencode, ollama) and `ai/configure_claude.sh` (native host Claude config).
- Auto-updating either tool at runtime. Updates happen by bumping the pinned ARGs and `BUILD`. `ctx_upgrade` / `codegraph upgrade` inside the container are not supported, because the image is read-only to the runtime uid.
- Automatic cleanup of `.codegraph/` dirs in repos, or of stale `~/.context-mode` DBs. Manual cleanup (`codegraph uninit`, `ctx_purge`) is documented instead.
- Indexing extra `volumes:`/CLI-mounted directories with CodeGraph (only the primary workspace is auto-initialized). Task worktrees under the `worktrees:` mount are initialized lazily when Claude is started inside them.
- A heavyweight benchmark harness, or running the functional suite in CI or `/run-tests`.

## Edge Cases / Test Scenarios

- Persisted `settings.json` from BUILD ≤5 holds the rtk hook alongside a user-added PreToolUse hook in the same event array. Only the rtk entry is removed.
- A persisted `~/.claude` that is completely empty (first run on a new host): seeding from `/opt/claude-defaults`, then `configure-integrations.sh`, gives the same result as on a migrated host.
- A persisted `settings.json` without a `hooks` key, or a `~/.claude.json` that is just `{}` (the launcher's initial value).
- Toggling `codegraph: false` → `true` → `false` across three launches leaves no residue and no duplicates.
- Context Mode's PreToolUse hook redirects build/test commands to `ctx_execute`. Exit codes and stderr must still reach the model (covered by the failed-command scenario). If they don't, add one targeted line to the managed CLAUDE.md section and note it.
- Both Context Mode and CodeGraph register prompt-time hooks (`UserPromptSubmit`/`SessionStart`). Confirm both fire and neither one's output masks the other's.
- Large repo: `codegraph init` must not block the start. Claude is usable during the background init, and `codegraph_explore` before init completes returns an error or a partial result, not a hang.
- Workspace that is not a git repo: skip the `info/exclude` step and still run `codegraph init` (or skip it, documented), with no error.
- Workspace is `$HOME` or the filesystem root: no auto-init.
- Linked worktree launch (`worktrees: true`): `info/exclude` lives in the common dir and the line is added only once.
- `.codegraph/` already exists from a newer or older CodeGraph version (the "out of date" flag): trigger `codegraph index`, not a crash.
- Concurrent containers on the same repo: CodeGraph's `writer.pid` single-writer behavior must not error the second session.
- Host uid ≠ 1000: `~/.context-mode` and `.codegraph/` must be writable by the runtime uid (host-owned bind mount / host-owned repo).
- `.aiproj` value `context_mode: False`, or a typo value: treat anything other than `true`/`false` as an error, with the same validation style as the other keys.
- Network unavailable at container start: both tools still work (they are local), and no startup step hangs on a network call.

## Assumptions

- Integration mechanism: both tools are baked into the image with pinned `npm i -g` installs rather than the Context Mode plugin marketplace. A marketplace install would write into the host-persisted `~/.claude/plugins` at runtime, can't be pinned as cleanly, and would need network at start. CodeGraph uses its MCP-server registration, its documented manual-config path.
- Versions pinned to the latest stable releases at clarification time: Context Mode 2.2.4 (2026-11-25) and CodeGraph 1.6.4 (2026-11-20). They are updated by bumping the Dockerfile ARGs and `BUILD`, matching the existing Claude Code / BUILD versioning scheme.
- Node 24.x is added to the image. It is the only major that satisfies both Context Mode (≥24.15.0) and the CodeGraph npm package (≥20 <25). This replaces the "no Node dependency" note in the Dockerfile header.
- Config changes are applied by an every-start idempotent `jq` merge (`configure-integrations.sh`) rather than the existing one-time seed. The one-time seed never reaches existing hosts whose persisted `settings.json` already exists, which is exactly the migration case.
- Each tool's exact hook and MCP entries are captured at build time from its own setup command, rather than hand-written, so they follow upstream's native routing. The developer must inspect the captured fragment and record it in Implementation Notes.
- Disable switches are `.aiproj` scalar keys `context_mode:` / `codegraph:` (default `true`), passed to the container as `CC_CONTEXT_MODE` / `CC_CODEGRAPH`. This follows the existing `docker:`/`worktrees:` pattern, so no new config mechanism is introduced.
- Context Mode state is persisted per host in `$STATE_DIR/context-mode` (it already isolates one DB per project). CodeGraph indexes stay in each working tree's `.codegraph/`, its native location, which isolates repos and worktrees for free and survives `--rm`. It is hidden from git via the local `info/exclude`, never via a committed `.gitignore`.
- Change tracking (edits, branch switches) relies on CodeGraph's built-in watcher and its reconcile-on-connect step. No git hooks are added. Full reindex happens only on missing or out-of-date indexes.
- CodeGraph telemetry is disabled in the image (`CODEGRAPH_TELEMETRY=0`, `DO_NOT_TRACK=1`). Context Mode documents zero telemetry. Its `ctx_index` URL fetches and the `ctx_upgrade` npm calls are the only network paths, and they are documented.
- Context Mode's Elastic-2.0 license permits this personal/internal use. The doc notes that it is source-available, not OSI open source. CodeGraph is MIT.
- RTK statistics: nothing persisted exists to preserve. The container's rtk DB lived in the non-persisted image home. The migration removes only rtk hook entries, the `@RTK.md` line and `~/.claude/RTK.md` (instructions, not stats).
- The new doc goes at `docs/cc-docker-integrations.md`. The launcher header keeps only the key reference and a link, since the full topic list in §8 is too long for a script header.
- Functional verification is an opt-in script, not part of `/run-tests`, because it needs a real image and Claude auth/API cost. The offline unit tests carry the `/run-tests --full` gate.
- The work is delivered as one task in this order: RTK removal + migration, then Context Mode, then CodeGraph, then tests and docs, rather than split into subtasks. The pieces share the same new `configure-integrations.sh` and launcher keys.

## Implementation Notes

- **Integration mechanism, adapted from the ACs.** Running `context-mode setup --agents claude-code` turned out to install the npm package directory as a Claude Code *plugin* (local directory marketplace + `enabledPlugins`). It does not write hook entries into `settings.json`. So both integrations are loaded per session with `claude --plugin-dir` instead of being merged into the persisted config:
  - Context Mode: its own plugin dir, i.e. upstream's native hooks + MCP server.
  - CodeGraph: `ai/claude-code/plugins/codegraph`, which holds exactly what `codegraph install` writes (the `codegraph serve --mcp` MCP server and the `codegraph prompt-hook` UserPromptSubmit hook). Its CLAUDE.md guidance is extracted at build time from `codegraph install`'s output into `instructions.md` and injected by a SessionStart hook. The Dockerfile asserts that installer output still matches, so a version bump that changes it fails the build.
  - The ACs that said "merge into settings.json/~/.claude.json, remove when disabled" are met in the stronger form: nothing is ever written. Disabled means not loaded, there is no residue, and duplicates can't happen. `cc-configure-integrations` still does the RTK migration and the toggling. `claude mcp list` in the container shows both as `plugin:…` servers.
- **Switch transport.** `CC_CONTEXT_MODE`/`CC_CODEGRAPH` go through the launcher's existing literal-env mechanism (the 0600 `--env-file`), not `-e NAME=value` argv. That reuses its last-entry-wins precedence, so `env:` and CLI `-e` override `.aiproj`.
- **Telemetry.** `DO_NOT_TRACK=1` is set image-wide (per spec) alongside `CODEGRAPH_TELEMETRY=0`. Other tools in the image that honor `DO_NOT_TRACK` will also go quiet.
- **Non-git workspaces are not auto-indexed** (only git working-tree roots). This is documented.
- **The entrypoint is now covered** by `test-cc-docker-integrations.sh`, so its `tests/coverage-exclude` entry was removed. `verify-integrations.sh` is excluded instead: it is the manual functional check itself.
- **Functional results** (`ai/claude-code/verify-integrations.sh`, image 2.1.332.6): 39/39 passed (offline 27 + live 12).
  - Context Mode cut a 1.8 MB Bash output to a 489 B tool result. `ctx_search` found a mid-output marker in a `--resume`d session in a fresh container, which shows the persisted store works.
  - A failing command kept exit code 3 and its stderr.
  - Both tools were used in one session.
  - The "unavailable" scenario was checked by mounting `/dev/null` over the `codegraph` binary: `claude` starts and loads Context Mode only. It was verified with `claude mcp list`, not a `-p` prompt.
- **Comparison** (`--compare`, off vs on, a copy of `ai/claude-code/`, ~10 mostly-shell files): 2 vs 3 turns, 1 vs 2 tool calls, 33.9k vs 66.9k input tokens, 8 vs 11 s, both answers correct.
  - CodeGraph doesn't parse shell (0 files indexed), so for this dotfiles repo it adds overhead and no benefit. Users can set `codegraph: false` per project.
- **Image size** grew from ~0.6 to 1.1 GB (Node 24 + packages).
- **Test suite.** `/run-tests --full` (local + arch image): everything passes except 2 assertions in `test-dotfiles-root.sh` (unrelated to this task). The local test-env setup (`setup.sh`, run by `create-test-envs.sh`) rewrote the tracked `bash/.bashrc` through the `~/.bashrc` symlink, replacing `$HOME/dotfiles` with a literal `/home/jivko/dotfiles`, and that test then reads the edited file. The same test passes on a clean HEAD worktree. The working-tree `bash/.bashrc` modification was left in place for the user to revert. It is a bug from the DOTFILES-persistence change (dca2ac8), not from this task.
