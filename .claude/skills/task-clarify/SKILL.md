---
name: task-clarify
description: "Process the task inbox and clarifying folder with the analyst role: check readiness, fill in acceptance criteria, scope, edge cases and documented assumptions, and move tasks to tasks/ready/ (or leave them in tasks/clarifying/ with questions for the user). Use when the user asks to clarify or triage tasks."
disable-model-invocation: true
---

Process the task files by spawning the `analyst` subagent (defined in `.claude/agents/analyst.md`) with the Agent tool (`subagent_type: "analyst"`). Do not duplicate its steps here.

## Scope

Process every task file (`*.md`) in `tasks/inbox/` and `tasks/clarifying/`. If neither has any, print "Nothing to clarify. tasks/inbox/ and tasks/clarifying/ are empty." and stop.

Process tasks in priority order across both folders: `urgent` → `high` → `medium` → `low`. Within the same priority, `inbox/` before `clarifying/`, then oldest `**Created**` date first.

Spawn one analyst for the whole run. Tell it the user invoked `task-clarify`, give it this Scope section and the Output format, and wait for its result. If it fails to report, check where the task files ended up before reporting. Relay its summary, including any blocking questions; the user answers them in the task file or in chat, then runs `/task-clarify` again. If they answer in chat, add the answers under the task's `## Questions` first.

## Output

After processing all tasks, print a summary:

```
Clarify complete. N tasks processed → N ready, N blocked.

→ ready/  filename.md
   Assumptions: <one-line summary of key assumptions made, or "none">
```

If any task required escalating a question to the user, list it separately:

```
Blocked (N):
→ filename.md — <what information is needed to proceed>
```

Keep each entry to two lines. Do not print full file contents.
