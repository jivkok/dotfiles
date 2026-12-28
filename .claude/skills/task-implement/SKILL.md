---
name: task-implement
description: Implement one task from tasks/ready/ (highest priority first, or the next stage of a staged task) with the engineer role, then close it to done/, failed/, or back to ready/. Use when the user asks to implement the next task.
disable-model-invocation: true
---

Implement one task from `tasks/ready/` by spawning the `engineer` subagent (defined in `.claude/agents/engineer.md`) with the Agent tool (`subagent_type: "engineer"`). It runs with a clean context and does the whole claim → implement → `/simplify` → validate → close cycle itself; do not duplicate its steps here.

## Scope

One task only. Task files are the `*.md` files in each folder.

First, if `tasks/in-progress/` has task files, list them with their status, checked criteria and stage, plus `git status`, and ask the user whether they were abandoned. Leave unconfirmed ones alone, since another session may be working on them. For a confirmed one, move it with `mv -n` once the destination name is free. If its status is already `done`, `failed` or `ready`, the close was interrupted: finish that move. Otherwise it is interrupted work, whatever its notes say: keep its checked criteria and notes, add `Recovered from an abandoned run.` under `## Implementation Notes`, set `**Status**: ready` and move it back to `tasks/ready/`.

If `tasks/ready/` is then empty, print "Nothing to implement. tasks/ready/ is empty." and stop (do not spawn).

Select the highest-priority task (`urgent` → `high` → `medium` → `low`); within a priority, the oldest `**Created**` date. If several were available, note which was selected and why. Pass the selected file path in the subagent prompt, plus: "The user invoked task-implement. Implement this task per your role definition and report in the format below." Wait for its result; if it fails to report, check where the task file ended up (`ready/`, `in-progress/`, `done/`, `failed/`) before reporting.

The engineer's final `/test-run` run satisfies the `AGENTS.md` validation gate: report its result, do not run it again.

## Output

On success:

```
Implemented: tasks/done/<filename>.md      (staged, stages remaining: tasks/ready/<filename>.md)
→ Acceptance criteria: 4/4 met.        (staged: "Stage 2/4 done: 6/6 met. Next: Stage 3 <title>")
→ Tests: 23 passed, 0 failed.          (from the engineer's `/test-run` run; name any skipped tests)
→ Simplify: <one-line summary of what was changed or "no issues raised">
→ Manual checks: <what is left for you to verify, or "none">
→ Notes: <one-line summary of any non-obvious decisions made>
```

On failure:

```
Failed: tasks/failed/<filename>.md
→ Blocked: <specific description of what prevented completion and what is needed to unblock>
```

Do not print full file contents. Do not ask whether to continue to the next task.
