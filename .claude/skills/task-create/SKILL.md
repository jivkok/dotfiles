---
name: task-create
description: "Create a task file in tasks/inbox/ from a one-line description. Optional leading priority tag: [urgent], [high], [medium], [low]."
argument-hint: "[priority] <description>"
disable-model-invocation: true
---

Create a new task in the inbox.

## Input

Arguments: $ARGUMENTS

Parse the arguments as follows:
- Normalize the first word to lowercase before matching.
- If the normalized first word is a priority tag — `[urgent]`, `[high]`, `[medium]`, or `[low]` — extract it as the priority (without brackets). The remainder is the description.
- Otherwise, priority is `medium` and the entire argument string is the description.
- If the first word looks like a tag (wrapped in `[` and `]`) but is not one of the four valid values, stop and tell the user: "Unknown priority '<value>'. Valid values: urgent, high, medium, low."

If the description is empty once the priority tag is removed, or has no letters or digits, tell the user: "Usage: /task-create [priority?] <description>" and stop.

## Step 1: Generate the task file

Slug the description into a filename:
- Lowercase
- Replace spaces with hyphens
- Strip punctuation except hyphens
- Truncate to 50 characters
- Append `.md`
- If any folder under `tasks/` already has a file with that name, add `-2`, `-3`, ... before `.md` until it is unique. Never overwrite a task file.

Example: "Add retry logic to the HTTP client" → `add-retry-logic-to-the-http-client.md`

Read `tasks/templates/task.md`. Fill in the following fields:
- Title: the description (title-cased)
- Status: `inbox`
- Priority: extracted priority
- Created: today's date (YYYY-MM-DD)
- Description: the description as provided — do not expand or interpret it yet

Leave Acceptance Criteria, Out of Scope, Edge Cases, and all agent-populated sections blank.

Write the file to `tasks/inbox/<slug>.md`.

## Step 2: Report

Do not triage or clarify — the analyst does that when you run `/task-clarify`. Print:

```
Task created: tasks/inbox/<slug>.md
→ Priority: <priority>. Run /task-clarify to specify it, then /task-implement.
```

Do not print the full file contents. Do not ask any follow-up questions.
