# Dotfiles (macOS / Linux / Windows) — AI Agents Entry Point

## Purpose

This repository bootstraps macOS, Linux, and Windows machines by installing core CLI/dev tools (Homebrew / apt / pacman / Chocolatey), configuring shell environments (bash/zsh), git, vim/neovim, tmux, fzf, and linking dotfiles in a way that preserves local overrides. Changes involve editing setup/configure scripts; validate with `/test-run` before reporting done.

### Codex and OpenCode

For skills listed below as `/name` in Claude Code, use `$name` in Codex and
`@name` in OpenCode. Both use wrappers in `.agents/skills/` that reuse the
workflows in `.claude/skills/` and roles in `.claude/agents/`. Resolve paths
from the repository root. Claude's tool permissions and model settings apply
only in Claude.

In all three tools, run `task-create`, `task-clarify`, or `task-implement` only
when the user explicitly invokes that skill. Never start the next step automatically,
and do not delegate to the `analyst` or `engineer` agents on your own.

## Agent Validation Steps

After any code change:
1. Run `/test-run` (runs `tests/run-tests.sh --changed`: only the tests covering the changed files). It builds the test environments itself; `/test-envs-setup` only pre-builds them. A green `--changed` run is enough to report done: changes to shared infrastructure (test runner, `tests/docker/*`, setup-hash files) already select every test.
2. Run the full suite (`/test-run --full`) only when the user asks, or for a broad or risky change you cannot map to specific tests (e.g. a refactor touching many components).
3. New scripts need a covering test (`# COVERS:` header) or a `tests/coverage-exclude` entry with a reason — `test-coverage-map.sh` enforces this.
4. Scripts must be idempotent — safe to run multiple times on an already-configured system.

## Docs for when working in the repo (read next)

- `docs/structure.md` — repo layout, flows, invariants
- `docs/os-matrix.md` — cross-platform differences and mappings
- `docs/development.md` — conventions, rules, refactoring playbook, and validation checklists
- `docs/testing.md` — testing approach, workflow, environments, and scripts reference
- `docs/coding-conventions.md` — coding conventions (detail files in `docs/coding-conventions/`)
- `docs/starship-prompt.md` — Starship prompt architecture, profiles, fonts, performance
- `docs/worktrees.md` — `wt` worktree tasks, tmux/Rex backends (`WT_MULTIPLEXER`), task window layout

## Task Pipeline

File-based task pipeline: `tasks/inbox/ → clarifying/ → ready/ → in-progress/ → done/` (`clarifying/` = blocked on a user answer; `failed/` is re-queued by hand). Skills: `/task-create`, `/task-clarify`, `/task-implement`; roles in `.claude/agents/` (analyst, engineer).

ONLY if you are working on the pipeline itself (skills, agents, task schema), read `docs/autonomous-multi-agent-orchestration.md`.
