# cc-docker context integrations: Context Mode and CodeGraph

`ai/claude-code/claude-code-docker.sh` (cc-docker) runs Claude Code in a container. Every `claude` session there loads two integrations by default:

| Capability | Mechanism |
|---|---|
| Structural code exploration: symbols, callers/callees, impact | **CodeGraph** (`codegraph_explore` MCP tool; `codegraph` CLI) |
| Processing large command output, logs, structured data | **Context Mode** (`ctx_execute`, `ctx_batch`; its PostToolUse hook indexes oversized Bash/Read output) |
| Selective retrieval of previously captured output | **Context Mode** (`ctx_search`) |
| Direct file inspection and editing | Native Claude Code tools |
| Dev/verification commands that need exact output | Native Bash (exit code and stderr reach the model unchanged; very large output is indexed, and the full text stays on disk, see below) |

Each tool uses its own upstream routing and instructions. No extra agent instructions are added: the live checks below show the division above holds without them.

RTK (Rust Token Killer) is no longer used; see [Migration from RTK](#migration-from-rtk).

## How it is wired

- **Install (image build)**: `ai/claude-code/Dockerfile` installs Node.js 24 (NodeSource) and the pinned npm packages `context-mode@CONTEXT_MODE_VERSION` and `@colbymchenry/codegraph@CODEGRAPH_VERSION`. Node 24 is the only major that satisfies both packages' engine ranges.
- **Plugins**: `/opt/cc-integrations/` holds one Claude Code plugin per integration:
  - `context-mode/` is the npm package itself, which ships as a Claude Code plugin. Its MCP server and its SessionStart, UserPromptSubmit, PreToolUse, PostToolUse and PostToolUseFailure hooks are exactly what `context-mode setup` installs.
  - `codegraph/` comes from `ai/claude-code/plugins/codegraph/`. It holds CodeGraph's MCP server (`codegraph serve --mcp`) and its `codegraph prompt-hook` UserPromptSubmit hook, i.e. what `codegraph install` would write into the global config. Its guidance text (`instructions.md`, injected at SessionStart) is extracted at build time from `codegraph install`'s own CLAUDE.md section, so it tracks the pinned version.
- **Activation (every start)**: `entrypoint.sh` runs `cc-configure-integrations` (`ai/claude-code/configure-integrations.sh`). It migrates old persisted config, then adds `--plugin-dir /opt/cc-integrations/<name>` to the `claude` command line for each enabled integration whose binary actually works.
- **Nothing is written to the persisted `~/.claude`**. Plugins are loaded per session, so repeated starts can't duplicate hooks or MCP registrations. Disabling an integration leaves nothing behind, and unrelated user hooks/settings are never touched.

## Configuration switches

In the project's `.aiproj` / `.aiproj.local` (a later file replaces an earlier one, like `docker:`):

```yaml
context_mode: false   # don't load Context Mode
codegraph: false      # don't load CodeGraph or auto-index the workspace
```

Both default to `true`, and only `true`/`false` are accepted. The launcher passes them to the container as `CC_CONTEXT_MODE` / `CC_CODEGRAPH` (`1`/`0`). For a one-off run, use the CLI:

```sh
ai/claude-code/claude-code-docker.sh -e CC_CONTEXT_MODE=0 -e CC_CODEGRAPH=0
```

## Automatic initialization (CodeGraph)

At every container start, when CodeGraph is enabled, the entrypoint indexes the workspace in the background (`cc-configure-integrations codegraph-init "$PWD"`). `claude` starts immediately.

- **Which directories**: only git working-tree roots are indexed, never `$HOME`, `/`, a repo subdirectory or a non-git directory. Index other trees by hand with `codegraph init <dir>`.
- **Policy**:
  - no index → `codegraph init`
  - index built by an older extractor or left unfinished (`reindexRecommended`, or `state` not `complete`) → full `codegraph index`
  - otherwise → incremental `codegraph sync`, which picks up edits and branch switches made while no container was running
- **Log**: `<repo>/.codegraph/init.log`.
- **During a session**: CodeGraph's MCP server runs a file watcher (2 s debounce) and reconciles on connect. Edits, `git checkout`/branch switches and new files are reflected without a reindex.
- **Git**: `.codegraph/` is added once to `$(git rev-parse --git-common-dir)/info/exclude`, never to a tracked `.gitignore`. CodeGraph also writes its own `.codegraph/.gitignore`.

## Storage and persistence

| Data | Location | Lifetime |
|---|---|---|
| CodeGraph index | `<working tree>/.codegraph/` (SQLite) | Lives in the repo on the host, so it survives `--rm`, restarts and image rebuilds. Every repo and every git worktree has its own, so indexes never mix. |
| Context Mode store | host `$XDG_STATE_HOME/ai-claude-code/context-mode` → container `~/.context-mode` (mounted only while enabled) | One `projects/<hash>/context.db` per project, so stores are isolated per repo. Survives restarts and rebuilds (`--resume`d sessions can still `ctx_search` earlier output). |
| Full, unfiltered tool output | Claude Code's own `~/.claude/projects/<project>/<session>/tool-results/*.txt` (persisted state dir) | When output is too large for the model, Claude Code keeps the original there. Context Mode's replacement message names `ctx_search`, and the agent can also read or grep the saved file. |

Cleanup is manual:

- CodeGraph: `codegraph uninit <dir>`, or delete `.codegraph/`.
- Context Mode: the `ctx_purge` tool, or delete `…/ai-claude-code/context-mode/projects/<hash>`.

## Versions and updates

Versions are pinned in the Dockerfile: `NODE_MAJOR`, `CONTEXT_MODE_VERSION`, `CODEGRAPH_VERSION`. Nothing is installed or upgraded at container start, and the runtime uid can't write to the install anyway. So `ctx_upgrade`, `/ctx-upgrade` and `codegraph upgrade` don't work inside the container.

To update:

1. Edit the ARG.
2. Bump `ai/claude-code/BUILD`.
3. Run the launcher; it rebuilds automatically.
4. Run `ai/claude-code/verify-integrations.sh`.

After a CodeGraph upgrade, the next start rebuilds indexes that CodeGraph flags as made by an older version (`reindexRecommended`).

## Usage examples

Inside a cc-docker session:

- "How does `_mount_extra_dir` get its paths?" → Claude calls `codegraph_explore` (symbols, source and call paths in one call).
- "Run the test suite and summarize the failures" → large output is indexed. Claude sees a short summary plus a `ctx_search` pointer and can drill in with `ctx_search`.
- `/ctx-stats` shows context savings and `/ctx-doctor` runs Context Mode's diagnostics.
- From a shell in the container: `codegraph status`, `codegraph explore "<question>"`, `codegraph callers <symbol>`.

## Troubleshooting

- **Startup warning `cc-integrations: … enabled but not usable`**: the binary or Node is missing or broken. The integration is skipped and Claude Code runs without it. Rebuild by bumping `BUILD`.
- **Turn one or both off**: `-e CC_CONTEXT_MODE=0` / `-e CC_CODEGRAPH=0`, or the `.aiproj` keys. Check what's loaded with `claude mcp list` in the container: `plugin:context-mode:context-mode` and `plugin:codegraph:codegraph` should show `✔ Connected`.
- **CodeGraph answers look stale**: check `<repo>/.codegraph/init.log` and `codegraph status`. If a lock is stuck, run `codegraph unlock`. For a full rebuild, run `codegraph index`.
- **Context Mode hook problems**: run `/ctx-doctor`. Its state is under `~/.context-mode/` (host: `…/ai-claude-code/context-mode`).
- **Check everything end to end**: run `ai/claude-code/verify-integrations.sh` (see below).

## Verification

- **Offline** (part of `tests/run-tests.sh`):
  - `tests/test-cases/test-cc-docker-integrations.sh` covers the migration, the switches, missing or broken binaries, the index policy, worktrees and the entrypoint wiring, using stubs.
  - `tests/test-cases/test-docker-helpers.sh` covers the launcher's switches and the state mount.
- **Functional** (manual; needs Docker, the built image and Claude auth for the live part): `ai/claude-code/verify-integrations.sh [--offline] [--compare] [--keep]`.
  - Install and config checks: versions, no `rtk`, Claude's MCP discovery, disabled and broken integrations, migration, repeated starts.
  - CodeGraph CLI checks: indexing, callers, edits picked up by the watcher, branch switches, worktrees, multiple repos, restarts.
  - Live `claude -p` sessions: large-output indexing, `ctx_search` retrieval across a `--resume`, a failing command's exit code and stderr, both tools in one session, and native Bash with both integrations disabled.
  - Auth comes from `ANTHROPIC_API_KEY`, or else the launcher's persisted login (bind-mounted, not copied).

Comparison from one run (`--compare`, Claude Code 2.1.332, one "which function does X in claude-code-docker.sh" question on a copy of `ai/claude-code/`, about 10 files, mostly shell):

| Mode | Turns | Tool calls | Input tokens | Wall time | Correct |
|---|---|---|---|---|---|
| Integrations off | 2 | 1 | 33,851 | 8 s | yes |
| Integrations on | 3 | 2 | 66,854 | 11 s | yes |

On a small repo with a question that one `grep` answers, the integrations cost more than they save. Their tool definitions, hooks and per-prompt CodeGraph context add input tokens. Also, CodeGraph doesn't parse shell, so its index of this repo was empty and its tool call was wasted. The payoff is in large outputs, which Context Mode cut from 1.8 MB to under 0.5 KB in the live check, and in multi-hop code questions on large repos. Read these numbers as a smoke test, not a benchmark.

## Known limitations

- **Licensing**: Context Mode is Elastic License 2.0 (source-available, not OSI open source); fine for personal and internal use. CodeGraph is MIT.
- **Network and telemetry**: both process everything locally. CodeGraph telemetry is off (`CODEGRAPH_TELEMETRY=0`, `DO_NOT_TRACK=1` in the image). Context Mode has no telemetry. Its only network paths are URL fetches the agent asks `ctx_index` to make and its upgrade command, which is unavailable here.
- **Context Mode intercepts tool calls**: its PreToolUse hook may redirect some commands (e.g. curl/wget, oversized Reads) to its sandbox, and very large Bash/Read output is replaced by an indexed summary. Exit codes and stderr are preserved, and the original output stays on disk (see Storage). Turn it off per project when that gets in the way.
- **What gets auto-indexed**: only the primary workspace (a git root). Extra `volumes:`/CLI mounts and task worktrees exposed by `worktrees: true` are indexed when a session is started inside them, or by hand.
- **Changes while nothing runs**: changes made on the host while no container runs are picked up by the next start's `sync`, not live.
- **Large repos**: the first `codegraph init` runs in the background and can take a while. Queries made before it finishes may be incomplete. CodeGraph skips `.gitignore`d files and `node_modules` (verified). `codegraph.json` (`exclude`/`include`) narrows what gets indexed further.
- **Image size**: Node and the two packages grow the image from about 0.6 GB to 1.1 GB.
- **Languages**: CodeGraph supports TypeScript/JavaScript, Python, Go, Rust, Java, C/C++, C#, Ruby, PHP, Swift, Kotlin and more (see upstream). Shell scripts are not parsed (verified: a shell-only repo indexes 0 files), so CodeGraph adds nothing to repos like this dotfiles repo.

## Migration from RTK

Images up to `BUILD` 5 installed RTK and ran `rtk init -g`. The entrypoint seeded the result once into the host-persisted `~/.claude`, so it outlived the image. From `BUILD` 6, every start removes exactly what RTK left:

- every hook entry whose command mentions `rtk` (`rtk hook claude`, `rtk-rewrite.sh`)
- the `@RTK.md` line in `~/.claude/CLAUDE.md`
- `~/.claude/RTK.md` and `~/.claude/hooks/rtk-rewrite.sh`

Other hooks (e.g. ccmux), settings, MCP servers and CLAUDE.md lines are left as they were. A `settings.json` that isn't valid JSON is left untouched, with a warning. RTK's statistics lived in the image's unpersisted `~/.local/share/rtk`, so there were no persisted statistics to keep or delete. A host-side RTK install, if you have one, is not affected.
