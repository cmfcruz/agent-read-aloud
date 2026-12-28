---
name: read-aloud
description: Read the last Claude Code response aloud, or read every new response automatically
disable-model-invocation: true
argument-hint: "[auto|off|status]"
model: claude-haiku-4-5-20251001
effort: low
---

The read-aloud hook did not handle this command, so the `UserPromptExpansion` hook for
`read-aloud` is not registered. Tell the user in one sentence to run `install.sh` from the
agent-read-aloud repository again and to answer yes if it asks to replace the existing
read-aloud hooks.
Do nothing else.
