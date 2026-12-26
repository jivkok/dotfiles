---
name: task-clarify
description: Triage inbox and clarifying tasks using the dotfiles analyst role.
disable-model-invocation: true
---

Proceed only if the user explicitly invoked this skill in the current request.

Read and follow `.claude/skills/task-clarify/SKILL.md` from the repository root with the following adjustments.

If you can spawn a subagent, delegate once, with independent context if supported. Tell it that the user invoked `task-clarify`, give it the scope and output format, and tell it to follow `.claude/agents/analyst.md` itself without delegating further. Otherwise follow that file inline.
