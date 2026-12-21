#!/usr/bin/env bash
# Antigravity CLI (agy) status adapter installed by agterm's Help ▸ Install Agent Status Hooks command.
# agy parses every hook's stdout as one JSON object and requires a decision from PreToolUse and Stop,
# so the reply is printed before anything can exit, and the status wrapper's output never reaches it.
# PreToolUse's "allow" leaves the tool to agy's own permission check (measured on 1.5.16). Only the two
# prompt tools route here: PreToolUse fires before that check, so any other tool would read as blocked.
set -u

action=${1:-}
case "$action" in
  ask) printf '{"decision":"allow"}\n' ;;
  stop) printf '{"decision":"stop"}\n' ;;
  *) printf '{}\n' ;;
esac

# drained on every action, so agy never writes into a closed pipe; bash 3.2's read returns 1 at EOF and
# on timeout alike, so the payload is tested, not the status
payload=
[ -t 0 ] || IFS= read -r -d '' -t 2 payload || true

[ -n "${AGTERM_SESSION_ID:-}" ] || exit 0

# shellcheck disable=SC1007 # CDPATH is emptied for this cd alone
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
status_wrapper=${AGTERM_STATUS_WRAPPER:-"$script_dir/agterm-agent-status.sh"}

# shellcheck source=agterm/Resources/agent-status/agent-owner.sh disable=SC1091 # a per-file run does not follow it
. "$script_dir/agent-owner.sh"
spawned_by_agent && exit 0

case "$action" in
  invocation) set -- active --blink ;;
  ask) set -- blocked ;;
  stop)
    # fullyIdle is false while a background command, subagent or timer still runs. A subagent's own Stop
    # is often the last event agy sends, so it completes even when the root is still mid-turn. A quote
    # inside a JSON string is escaped, so the pattern cannot match text the user typed.
    still_running='"fullyIdle"[[:space:]]*:[[:space:]]*false'
    if [[ $payload =~ $still_running ]] && [ "${AGTERM_AGY_IGNORE_BACKGROUND:-}" != 1 ]; then
      set -- active --blink
    else
      set -- completed --auto-reset
    fi
    ;;
  *) exit 0 ;;
esac

# a subagent's hooks run in the root's process with no parent field; an empty lastUserInput is the one
# sign of a child
subagent='"lastUserInput"[[:space:]]*:[[:space:]]*""'
[ "$1" = active ] && [[ $payload =~ $subagent ]] && set -- "$@" --if-idle

"$status_wrapper" "$@" >/dev/null 2>&1 || true
