# Autonomous Multi-Agent Orchestration

## The Core Pattern: Specialized Role Agents (Analyst + Engineer)

Claude Code supports this via skills (slash commands) and subagents for spawning sub-agents. The design uses a **file-based task queue** (the `tasks/` directory) as the message bus, and **role-specific skills** in `.claude/skills/` as each agent's entry point and system prompt.

Each "agent" is the same Claude Code instance running under a different role — this keeps costs low while preserving clear separation of concerns. This is a multi-role design, not true multi-process orchestration.

### Architecture

```
.claude/
  skills/
    task-create/SKILL.md     # submit a task to the inbox
    task-clarify/SKILL.md    # analyst entry point (readiness gate + requirements)
    task-implement/SKILL.md  # engineer entry point (includes /simplify review step)
    test-run/SKILL.md        # test runner (not part of the pipeline)
    test-envs-setup/SKILL.md # test environment builder
  agents/
    analyst.md         # analyst role (subagent frontmatter + prompt)
    engineer.md        # engineer role (subagent frontmatter + prompt)
.agents/
  skills/<name>/         # Codex / OpenCode wrappers for the skills above
tasks/
  inbox/               # new tasks land here
  clarifying/          # needs requirements work
  ready/               # cleared for implementation
  in-progress/         # claimed by a dev agent (prevents double-pickup)
  done/                # completed
  failed/              # agent hit an unresolvable blocker
  templates/
    task.md            # blank task template
```

### Task State Machine

```
inbox ──► ready ──► in-progress ──► done
  │         ▲            │
  │         │            ├──► ready    (stage finished, stages remain; or abandoned run)
  └──► clarifying        └──► failed
```

`inbox → ready` covers tasks the analyst can complete itself, using documented assumptions; `clarifying/` is only for questions that block on the user.

**Failed tasks** are re-queued by hand. Move the file to `clarifying/` if the requirements must change, or to `ready/` once the blocker is resolved, set `**Status**` to match, and keep `## Failure Reason` as history.

**Abandoned tasks** left in `in-progress/` are handled by `/task-implement`, after asking you.

### Task Schema

Each task is a markdown file. Required fields are enforced by the analyst — a task is only moved to `ready/` once all required fields pass its readiness check.

```md
# Task: Add retry logic to HTTP client

**Status**: inbox
**Priority**: medium
**Created**: 2026-05-03

## Description
(required) What needs to be done and why.

## Acceptance Criteria
(required) Specific, testable conditions that define "done".
The analyst fills these in (or asks the user) before a task reaches ready/.

## Out of Scope
(optional — analyst fills this in if missing)

## Edge Cases / Test Scenarios
(optional — analyst fills this in if missing)
```

**Staged tasks** (optional): one file with a `## Stages` section holding `### Stage N` subsections, one stage per `/task-implement` run. Format: `analyst.md` → Staged Tasks; execution: `engineer.md`.

**Priority values**: `urgent` / `high` / `medium` / `low`.
**Tiebreaker**: among same-priority tasks, the agent picks the oldest file (by creation date in the `**Created**` field).

### How It Works

1. `/task-create <description>` writes a task file to `tasks/inbox/`. Tasks can also be added by hand from `tasks/templates/task.md`.
2. `/task-clarify` spawns the analyst (`.claude/agents/analyst.md`), which moves tasks to `ready/`, or leaves them in `clarifying/`, which means "waiting on you".
3. `/task-implement` spawns the engineer (`.claude/agents/engineer.md`) on one ready task, which ends in `done/` or `failed/`.

There is no full-auto mode and no separate triage step: reviewing the analyst's assumptions before the engineer acts is the pipeline's safety point.

---

### Key Design Decisions

**Multi-role, not multi-process** — the analyst and the engineer are subagents with clean contexts. This avoids the cost of true multi-process orchestration.

**File system as the message bus** — `tasks/` is the queue: simple, inspectable, git-tracked, and correctable by editing files. Moving a file from `ready/` to `in-progress/` is a single operation that claims it.

**One workflow, three tools** — Claude Code reads `.claude/skills/` directly. Codex and OpenCode read thin wrappers in `.agents/skills/` that point at the same workflows and roles. When adding a skill, add its wrapper (and, for explicit-only skills, `disable-model-invocation: true` plus `agents/openai.yaml`).
