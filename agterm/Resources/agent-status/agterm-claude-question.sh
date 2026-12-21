#!/usr/bin/env bash
# Claude Code AskUserQuestion adapter installed by agterm's Help ▸ Install Agent Status Hooks command.
# It hands the hook payload to `agtermctl agent-question`, whose stdout is the hook's decision; no output
# leaves the question to Claude. agterm-agent-status.sh says how the agtermctl path is resolved.
set -u

[ -n "${AGTERM_SESSION_ID:-}" ] && [ -n "${AGTERM_PANE_ID:-}" ] || exit 0
# a question is held only for a paired phone, so without agterm's phone marker the hook does no other work;
# agtermctl parses the file again before it reads the payload
grep -Fqs 'agterm-phone:' "${HOME:-}/.ssh/authorized_keys" || exit 0

# shellcheck disable=SC1007 # CDPATH is emptied for this cd alone
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" 2>/dev/null && pwd)
# shellcheck source=agterm/Resources/agent-status/agent-owner.sh disable=SC1091 # a per-file run does not follow it
. "$script_dir/agent-owner.sh"
spawned_by_agent && exit 0

cli=${AGTERMCTL:-agtermctl}
command -v "$cli" >/dev/null 2>&1 || exit 0

socket=()
[ -n "${AGTERM_SOCKET:-}" ] && socket=(--socket "$AGTERM_SOCKET")
exec "$cli" agent-question "${socket[@]+"${socket[@]}"}" 2>/dev/null
