#!/usr/bin/env bash
# Codex lifecycle hook installed by agterm's Help ▸ Install Agent Status Hooks command.
#
# Codex fires PermissionRequest before Auto Review decides whether a person must approve. Treating
# that raw event as blocked therefore false-flags automatically reviewed tools. This hook keeps the
# agent-specific workaround inside the installed hook package: one watcher per agterm pane reads the
# live visible footer for dialogs, while Stop checks the final assistant message for a question.
set -u

[ -n "${AGTERM_SESSION_ID:-}" ] || exit 0

action=${1:-}
[ -n "$action" ] || exit 0
shift

# shellcheck disable=SC1007 # CDPATH is emptied for this cd alone
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
status_wrapper=${AGTERM_STATUS_WRAPPER:-"$script_dir/agterm-agent-status.sh"}

pane_args=()
[ -n "${AGTERM_PANE_ID:-}" ] && pane_args+=(--pane-id "$AGTERM_PANE_ID")
[ -n "${AGTERM_PANE:-}" ] && pane_args+=(--pane "$AGTERM_PANE")
socket_args=()
[ -n "${AGTERM_SOCKET:-}" ] && socket_args=(--socket "$AGTERM_SOCKET")

report_status() {
  "$status_wrapper" "$@" >/dev/null 2>&1 || true
}

# macOS 14 ships plutil but no jq. A Linux plutil, swift-corelibs' port, has no -type, so the platform picks the
# tool, and the server installer requires jq there.
# json_string prints a top-level string field of $payload and fails when it is absent or not a string.
json_string() {
  [ -n "${payload:-}" ] || return 1
  if [[ $OSTYPE == darwin* ]]; then
    printf '%s' "$payload" | /usr/bin/plutil -extract "$1" raw -expect string -o - - 2>/dev/null
    return
  fi
  printf '%s' "$payload" | jq -er --arg key "$1" '.[$key] | strings' 2>/dev/null
}

# json_null succeeds when $payload has the field and it is null.
json_null() {
  [ -n "${payload:-}" ] || return 1
  if [[ $OSTYPE == darwin* ]]; then
    [ "$(printf '%s' "$payload" | /usr/bin/plutil -type "$1" - 2>/dev/null)" = "(any)" ]
    return
  fi
  printf '%s' "$payload" | jq -e --arg key "$1" 'has($key) and .[$key] == null' >/dev/null 2>&1
}

assistant_message_contains_question() {
  local message prose question quoted_mark
  message=$(json_string last_assistant_message) || return 1
  # a ? that opens quoted text ("? for shortcuts") ends no word, yet its opener would pass as one
  quoted_mark=$'s/(^|[[:space:]])([“‘"\'([*_]+)\\?/\\1\\2/g'
  # a block ends only at a bare fence of its own character, at least as long as the opening one, and
  # a line of inline ```code``` opens none.
  # a span becomes a word rather than nothing so "run `make test`?" keeps its ? attached
  # shellcheck disable=SC2016 # the backticks are literal markdown
  prose=$(printf '%s\n' "$message" \
    | /usr/bin/awk '
      match($0, /^[[:space:]]*(```+|~~~+)/) {
        mark = substr($0, 1, RLENGTH); rest = substr($0, RLENGTH + 1); sub(/^[[:space:]]+/, "", mark)
        if (fence == "") {
          if (mark ~ /^~/ || rest !~ /`/) { fence = mark; next }
        } else if (index(mark, fence) == 1 && rest !~ /[^[:space:]]/) { fence = ""; next }
      }
      fence == ""' \
    | /usr/bin/sed -E -e 's/`[^`]*`/code/g' -e "$quoted_mark")
  # bash 3.2 cannot parse this bracket set inline in [[ ]]
  question=$'[^[:space:]]\\?[]"\')*_!’”]*([[:space:]]|$)'
  [[ "$prose" =~ $question ]]
}

# read_footer prints the last lines of the pane, lowercased. It reads the visible screen, or what the
# arguments select, and fails when the read does.
read_footer() {
  local screen
  screen=$("${AGTERMCTL:-agtermctl}" session text "$@" \
    --target "$AGTERM_SESSION_ID" \
    "${socket_args[@]+"${socket_args[@]}"}" \
    "${pane_args[@]+"${pane_args[@]}"}" 2>/dev/null) || return 1
  printf '%s\n' "$screen" | /usr/bin/tail -n 12 | /usr/bin/tr '[:upper:]' '[:lower:]'
}

shows_prompt() {
  case "$1" in
    *"press enter to confirm"*|*"enter to submit answer"*|*"enter to submit all"*|*"allow command?"*) return 0 ;;
  esac
  return 1
}

# The watch file is missing when no main turn runs and empty when one runs without a watcher. Otherwise it holds
# the running watcher's token: completed-* clears an answered prompt to completed, any other token to active.
watch_file_path() {
  if [ -n "${AGTERM_CODEX_WATCH_FILE:-}" ]; then
    printf '%s' "$AGTERM_CODEX_WATCH_FILE"
    return
  fi
  local key pane_key
  pane_key=${AGTERM_PANE_ID:-${AGTERM_PANE:-left}}
  key=$(printf '%s-%s' "$AGTERM_SESSION_ID" "$pane_key" | /usr/bin/tr -c 'A-Za-z0-9._-' '_')
  printf '%s/agterm-codex-watch-%s-%s' "${TMPDIR:-/tmp}" "${UID:-0}" "$key"
}

stop_watcher() {
  rm -f -- "$(watch_file_path)" >/dev/null 2>&1 || true
}

start_watcher() {
  local clear_mode=${1:-active} token token_file
  token_file=$(watch_file_path)
  if [ "$clear_mode" = "completed" ]; then
    token="completed-$$-${RANDOM:-0}"
  else
    token="$$-${RANDOM:-0}"
  fi
  (umask 077; printf '%s\n' "$token" > "$token_file") 2>/dev/null || return 0
  "$0" __watch-blocked "$token" "$token_file" "$clear_mode" </dev/null >/dev/null 2>&1 &
}

watch_for_blocker() {
  local token=${1:-} token_file=${2:-} clear_mode=${3:-active}
  [ -n "$token" ] && [ -n "$token_file" ] || return 0

  local max_checks=${AGTERM_CODEX_WATCH_MAX_CHECKS:-5400}
  local interval=${AGTERM_CODEX_WATCH_INTERVAL:-2}
  case "$max_checks" in ''|*[!0-9]*) max_checks=5400 ;; esac

  local checks=0 prompt_was_visible=0 current_token footer
  while [ "$checks" -lt "$max_checks" ]; do
    current_token=$(cat "$token_file" 2>/dev/null) || break
    [ "$current_token" = "$token" ] || break
    footer=$(read_footer) || break
    # Re-check the token after every screen read: a superseding lifecycle event (stop /
    # session-start / a newer watcher) may have fired during it, and its status must not be
    # clobbered from this now-stale pane read.
    current_token=$(cat "$token_file" 2>/dev/null) || break
    [ "$current_token" = "$token" ] || break

    if shows_prompt "$footer"; then
      if [ "$prompt_was_visible" -eq 0 ]; then
        report_status blocked
        prompt_was_visible=1
        # a prompt that opens near the end of the watch still gets a full one, or it would stay blocked once answered
        checks=0
      fi
    elif [ "$prompt_was_visible" -eq 1 ]; then
      # A scrolled pane hides an open prompt, so confirm on the end of the buffer. Not on every check: that read
      # copies the whole scrollback.
      footer=$(read_footer --lines 12) || break
      current_token=$(cat "$token_file" 2>/dev/null) || break
      [ "$current_token" = "$token" ] || break
      if ! shows_prompt "$footer"; then
        # restore active for a main turn, or completed for a post-Stop subagent approval, so a resolved
        # dialog doesn't linger blocked
        if [ "$clear_mode" = "completed" ]; then
          report_status completed --auto-reset
        else
          report_status active --blink
        fi
        prompt_was_visible=0
      fi
    fi

    checks=$((checks + 1))
    [ "$checks" -ge "$max_checks" ] && break
    [ "$interval" = "0" ] || sleep "$interval"
  done

  current_token=$(cat "$token_file" 2>/dev/null || true)
  if [ "$current_token" = "$token" ]; then
    if [ "$clear_mode" = "completed" ]; then
      rm -f -- "$token_file" >/dev/null 2>&1 || true
    else
      (umask 077; : > "$token_file") 2>/dev/null || true
    fi
  fi
}

if [ "$action" = "__watch-blocked" ]; then
  watch_for_blocker "${1:-}" "${2:-}" "${3:-active}"
  exit 0
fi

# shellcheck source=agterm/Resources/agent-status/agent-owner.sh disable=SC1091 # a per-file run does not follow it
. "$script_dir/agent-owner.sh"
spawned_by_agent && exit 0

payload=
[ -t 0 ] || payload=$(cat)

# Drop subagent events, not --if-idle: a visited completed session goes idle, so the next tool call would leave it active.
agent_id=$(json_string agent_id) || agent_id=
if [ -n "$agent_id" ]; then
  if [ "$action" = "permission-request" ]; then
    if current_token=$(cat "$(watch_file_path)" 2>/dev/null); then
      [ -n "$current_token" ] || start_watcher active
    else
      start_watcher completed
    fi
  fi
  exit 0
fi

case "$action" in
  session-start|user-prompt-submit|pre-tool-use|post-tool-use)
    # codex's memory consolidation thread reaches these hooks but no user Stop handler, so its
    # events would leave the pane active and replace the foreground watcher. it is ephemeral, so its
    # transcript_path is null. foreground ephemeral sessions lose these updates too.
    json_null transcript_path && exit 0
    ;;
esac

case "$action" in
  session-start)
    [ "$(json_string source)" = compact ] && exit 0
    stop_watcher
    report_status idle
    ;;
  user-prompt-submit)
    start_watcher
    report_status active --blink
    ;;
  pre-tool-use|post-tool-use)
    # a structured question fires no permission request, so a turn that lost its watcher gets one here
    case "$(cat "$(watch_file_path)" 2>/dev/null)" in
      ''|completed-*) start_watcher ;;
    esac
    report_status active --blink
    ;;
  permission-request)
    # Candidate only: keep watching while Auto Review decides. The watcher reports blocked only if
    # Codex subsequently leaves a real approval prompt visible for the user.
    start_watcher
    ;;
  stop)
    stop_watcher
    if assistant_message_contains_question; then
      report_status blocked
    else
      report_status completed --auto-reset
    fi
    ;;
esac
exit 0
