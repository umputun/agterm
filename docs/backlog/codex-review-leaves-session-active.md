---
worth: later
where: agterm/Resources/agent-status/agterm-codex-status.sh
added: 2026-12-23
---
# Codex /review leaves the session blinking active

After `/review` finishes, the session stays active until the next normal prompt completes. The review runs in a
thread of its own: its UserPromptSubmit, PreToolUse and PostToolUse reach the hook without an `agent_id`, so the
subagent filter passes them, and it never sends Stop.

Confirmed live on Codex 0.180.0 with a payload logger: a review of one uncommitted change sent one prompt event
and two tool calls, then nothing after it finished.

The payloads carry one difference. The review's `transcript_path` ends in its own thread id, while `session_id`
is the main thread's; in a normal turn the two ids match. Dropping events where they differ would fix it, and the
session would then not show active while a review runs. Check resumed and forked sessions first, where the ids
may differ in the main thread too.

Found while reviewing #1350, which does not change it.
