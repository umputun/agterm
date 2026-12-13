#!/usr/bin/env bash
# Codex lifecycle hook installed by elis.
#
# Codex fires PermissionRequest before Auto Review decides whether a person must approve. Treating
# that raw event as blocked therefore false-flags automatically reviewed tools. This hook keeps the
# agent-specific workaround inside the installed hook package: one watcher per elis pane reads the
# live visible footer for dialogs, while Stop checks the final assistant message for a question.
set -u

[ -n "${ELIS_SESSION_ID:-}" ] || exit 0

# A codex attached to the shared app-server daemon runs its hooks in the daemon, whose ELIS_* belong to the pane that
# started it, so they would report on that session; elis reads such a pane's status from its title instead.
pid=$PPID
for _ in 1 2; do
  args=$(ps -o args= -p "$pid" 2>/dev/null) || break
  case " $args " in *" --managed-daemon "*) exit 0 ;; esac
  pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ') || break
  [ -n "$pid" ] || break
done

action=${1:-}
[ -n "$action" ] || exit 0
shift

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
status_wrapper=${ELIS_STATUS_WRAPPER:-"$script_dir/elis-agent-status.sh"}

pane_args=()
[ -n "${ELIS_PANE_ID:-}" ] && pane_args+=(--pane-id "$ELIS_PANE_ID")
[ -n "${ELIS_PANE:-}" ] && pane_args+=(--pane "$ELIS_PANE")
socket_args=()
[ -n "${ELIS_SOCKET:-}" ] && socket_args=(--socket "$ELIS_SOCKET")

report_status() {
  "$status_wrapper" "$@" >/dev/null 2>&1 || true
}

# macOS 14 ships plutil but no jq. A Linux plutil, swift-corelibs' port, has no -type, so the platform picks the
# tool: jq on Linux (the server installer requires it), else python3 (a Linux desktop without jq).
# json_string prints a top-level string field of the JSON on stdin and fails when it is absent or not a string.
json_string() {
  if [[ $OSTYPE == darwin* ]]; then
    /usr/bin/plutil -extract "$1" raw -o - - 2>/dev/null
    return
  fi
  if command -v jq >/dev/null 2>&1; then
    jq -er --arg key "$1" '.[$key] | strings' 2>/dev/null
    return
  fi
  python3 -c 'import json, sys; v = json.load(sys.stdin).get(sys.argv[1]); sys.exit(1) if not isinstance(v, str) else print(v)' \
    "$1" 2>/dev/null
}

# json_null succeeds when the JSON on stdin has the field and it is null.
json_null() {
  if [[ $OSTYPE == darwin* ]]; then
    [ "$(/usr/bin/plutil -type "$1" - 2>/dev/null)" = "(any)" ]
    return
  fi
  if command -v jq >/dev/null 2>&1; then
    jq -e --arg key "$1" 'has($key) and .[$key] == null' >/dev/null 2>&1
    return
  fi
  python3 -c 'import json, sys; d = json.load(sys.stdin); sys.exit(0 if isinstance(d, dict) and sys.argv[1] in d and d[sys.argv[1]] is None else 1)' \
    "$1" >/dev/null 2>&1
}

assistant_message_contains_question() {
  local message prose question quoted_mark
  message=$(json_string last_assistant_message) || return 1
  # a ? that opens quoted text ("? for shortcuts") ends no word, yet its opener would pass as one
  quoted_mark=$'s/(^|[[:space:]])([“‘"\'([*_]+)\\?/\\1\\2/g'
  # a span becomes a word rather than nothing so "run `make test`?" keeps its ? attached
  prose=$(printf '%s\n' "$message" \
    | /usr/bin/awk '/^[[:space:]]*```/ { fenced = !fenced; next } !fenced' \
    | /usr/bin/sed -E -e 's/`[^`]*`/code/g' -e "$quoted_mark")
  # bash 3.2 cannot parse this bracket set inline in [[ ]]
  question=$'[^[:space:]]\\?[]"\')*_!’”]*([[:space:]]|$)'
  [[ "$prose" =~ $question ]]
}

read_visible_screen() {
  "${ELISCTL:-elisctl}" session text \
    --target "$ELIS_SESSION_ID" \
    "${socket_args[@]+"${socket_args[@]}"}" \
    "${pane_args[@]+"${pane_args[@]}"}" 2>/dev/null
}

watch_file_path() {
  if [ -n "${ELIS_CODEX_WATCH_FILE:-}" ]; then
    printf '%s' "$ELIS_CODEX_WATCH_FILE"
    return
  fi
  local key pane_key
  pane_key=${ELIS_PANE_ID:-${ELIS_PANE:-left}}
  key=$(printf '%s-%s' "$ELIS_SESSION_ID" "$pane_key" | /usr/bin/tr -c 'A-Za-z0-9._-' '_')
  printf '%s/elis-codex-watch-%s-%s' "${TMPDIR:-/tmp}" "${UID:-0}" "$key"
}

stop_watcher() {
  rm -f -- "$(watch_file_path)" >/dev/null 2>&1 || true
}

start_watcher() {
  local token token_file
  token_file=$(watch_file_path)
  token="$$-${RANDOM:-0}"
  (umask 077; printf '%s\n' "$token" > "$token_file") 2>/dev/null || return 0
  "$0" __watch-blocked "$token" "$token_file" </dev/null >/dev/null 2>&1 &
}

watch_for_blocker() {
  local token=${1:-} token_file=${2:-}
  [ -n "$token" ] && [ -n "$token_file" ] || return 0

  local max_checks=${ELIS_CODEX_WATCH_MAX_CHECKS:-5400}
  local interval=${ELIS_CODEX_WATCH_INTERVAL:-2}
  case "$max_checks" in ''|*[!0-9]*) max_checks=5400 ;; esac

  local checks=0 prompt_was_visible=0 current_token screen footer
  while [ "$checks" -lt "$max_checks" ]; do
    current_token=$(cat "$token_file" 2>/dev/null) || break
    [ "$current_token" = "$token" ] || break
    screen=$(read_visible_screen) || break
    footer=$(printf '%s\n' "$screen" | /usr/bin/tail -n 12 | /usr/bin/tr '[:upper:]' '[:lower:]')

    case "$footer" in
      *"press enter to confirm"*|*"enter to submit answer"*|*"enter to submit all"*|*"allow command?"*)
        if [ "$prompt_was_visible" -eq 0 ]; then
          # Re-check the token right before writing: a superseding lifecycle event (stop /
          # pre-tool-use / post-tool-use) may have fired during read_visible_screen, and its
          # status must not be clobbered by a late blocked from this now-stale pane read.
          current_token=$(cat "$token_file" 2>/dev/null) || break
          [ "$current_token" = "$token" ] || break
          report_status blocked
          prompt_was_visible=1
        fi
        ;;
      *)
        # The prompt cleared: restore active so a resolved dialog — especially a denied
        # request that fires no follow-up tool event — doesn't linger blocked until the
        # next lifecycle hook lands.
        [ "$prompt_was_visible" -eq 1 ] && report_status active --blink
        prompt_was_visible=0
        ;;
    esac

    checks=$((checks + 1))
    [ "$checks" -ge "$max_checks" ] && break
    [ "$interval" = "0" ] || sleep "$interval"
  done
}

if [ "$action" = "__watch-blocked" ]; then
  watch_for_blocker "${1:-}" "${2:-}"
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
    stop_watcher
    report_status idle
    ;;
  user-prompt-submit)
    report_status active --blink
    start_watcher
    ;;
  pre-tool-use|post-tool-use)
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
