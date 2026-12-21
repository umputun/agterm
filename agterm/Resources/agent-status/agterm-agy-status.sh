#!/usr/bin/env bash
# Antigravity CLI (agy) status adapter installed by agterm's Help ▸ Install Agent Status Hooks command.
# agy parses every hook's stdout as one JSON object and requires a decision from PreToolUse and Stop,
# so the reply is printed before anything can exit, and the status wrapper's output never reaches it.
# PreToolUse's "allow" leaves the tool to agy's own permission check (measured on 1.5.16). Only the two
# prompt tools route here: PreToolUse fires before that check, so any other tool would read as blocked.
# agy draws statusline stdout, so only the user's command may print there.
set -u

action=${1:-}
case "$action" in
  ask) printf '{"decision":"allow"}\n' ;;
  stop) printf '{"decision":"stop"}\n' ;;
  statusline) ;;
  *) printf '{}\n' ;;
esac

# drained on every action, so agy never writes into a closed pipe; bash 3.2's read returns 1 at EOF and
# on timeout alike, so the payload is tested, not the status
payload=
[ -t 0 ] || IFS= read -r -d '' -t 2 payload || true

# shellcheck disable=SC1007 # CDPATH is emptied for this cd alone
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
status_wrapper=${AGTERM_STATUS_WRAPPER:-"$script_dir/agterm-agent-status.sh"}

# `resumed` outlives an approval because a denial still sends working before its idle, and no hook fires for it
confirm_marker() {
  local key
  key=$(printf '%s-%s' "$AGTERM_SESSION_ID" "${AGTERM_PANE_ID:-${AGTERM_PANE:-left}}" | /usr/bin/tr -c 'A-Za-z0-9._-' '_')
  printf '%s/agterm-agy-confirm-%s-%s' "${TMPDIR:-/tmp}" "${UID:-0}" "$key"
}

report_confirmation() {
  local marker state='' next
  local pending='"tool_confirmation_pending"[[:space:]]*:[[:space:]]*true'
  local working='"agent_state"[[:space:]]*:[[:space:]]*"(working|tool_use)"'
  local idle='"agent_state"[[:space:]]*:[[:space:]]*"idle"'
  marker=$(confirm_marker)
  [ -f "$marker" ] && state=$(cat -- "$marker" 2>/dev/null)
  if [[ $payload =~ $pending ]]; then
    [ "$state" = pending ] && return 0
    next=pending
    set -- blocked
  elif [[ $payload =~ $working ]]; then
    [ "$state" = pending ] || return 0
    next=resumed
    set -- active --blink
  else
    [ "$state" = pending ] || { [ "$state" = resumed ] && [[ $payload =~ $idle ]]; } || return 0
    next=
    set -- idle
  fi
  # shellcheck source=agterm/Resources/agent-status/agent-owner.sh disable=SC1091 # a per-file run does not follow it
  . "$script_dir/agent-owner.sh"
  spawned_by_agent && return 0
  if [ -n "$next" ]; then
    (umask 077; printf '%s\n' "$next" > "$marker") 2>/dev/null || return 0
  else
    rm -f -- "$marker"
  fi
  "$status_wrapper" "$@" >/dev/null 2>&1 || true
}

if [ "$action" = statusline ]; then
  [ -n "${AGTERM_SESSION_ID:-}" ] && report_confirmation
  [ $# -ge 2 ] || exit 0
  printf '%s' "$payload" | sh -c "$2"
  exit $?
fi

[ -n "${AGTERM_SESSION_ID:-}" ] || exit 0

# shellcheck source=agterm/Resources/agent-status/agent-owner.sh disable=SC1091 # a per-file run does not follow it
. "$script_dir/agent-owner.sh"
spawned_by_agent && exit 0

# a subagent's hooks run in the root's process with no parent field; an empty lastUserInput is the one
# sign of a child
subagent='"lastUserInput"[[:space:]]*:[[:space:]]*""'
child=
[[ $payload =~ $subagent ]] && child=1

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
    # nothing refreshes an open dialog's block, so a subagent finishing under it would replace it for good
    [ -n "$child" ] && [ "$(cat -- "$(confirm_marker)" 2>/dev/null)" = pending ] && exit 0
    ;;
  *) exit 0 ;;
esac

# the main agent moving on, or any Stop that posts, supersedes the dialog, so a later idle sample must not replace it
{ [ -z "$child" ] || [ "$action" = stop ]; } && [ "$action" != ask ] && rm -f -- "$(confirm_marker)"
[ "$1" = active ] && [ -n "$child" ] && set -- "$@" --if-idle

"$status_wrapper" "$@" >/dev/null 2>&1 || true
