---
name: task-implement
description: Implement one ready dotfiles task or one stage using the engineer role.
disable-model-invocation: true
---

Proceed only if the user explicitly invoked this skill in the current request.

Read and follow `.claude/skills/task-implement/SKILL.md` from the repository root with the following adjustments.

If you can spawn a subagent, delegate once, with independent context if supported. Tell it that the user invoked `task-implement`, give it the task path and output format, and tell it to follow `.claude/agents/engineer.md` itself without delegating further. Otherwise follow that file inline.
