#!/usr/bin/env bash
set -euo pipefail

AGTERMCTL=${AGTERMCTL:-agtermctl}
JQ=${JQ:-jq}
RECENT_MINUTES=${RECENT_MINUTES:-30}
RECENT_REFRESH=${RECENT_REFRESH:-60}
NAME=recent

socket=${AGT_SOCKET:?run this as an agterm custom command, which supplies AGT_SOCKET}
win=${AGT_WINDOW_ID:?run this as an agterm custom command, which supplies AGT_WINDOW_ID}
ctl() { "$AGTERMCTL" "$@" --socket "$socket"; }
pidfile="${TMPDIR:-/tmp}/agt-recent-projection-$(printf '%s %s' "$socket" "$win" | cksum | cut -d' ' -f1).pid"

# a HUD over the session the chord fired in (or $2), or a desktop notification when that session or window is gone
report() {
	local target=${2:-${AGT_SESSION_ID:-}}
	if [ -n "$target" ] &&
		ctl session hud open "$1" --hide-after 6 --target "$target" --window "$win" >/dev/null 2>&1; then
		return 0
	fi
	/usr/bin/osascript - "Recent sessions" "$1" <<'AS' >/dev/null 2>&1 || true
on run argv
    display notification (item 2 of argv) with title (item 1 of argv)
end run
AS
}

# publish replaces the projection's sessions with the recent ones in the tree JSON on stdin
publish() {
	local ids err
	ids=$(CUTOFF=$(($(date +%s) - RECENT_MINUTES * 60)) "$JQ" -r '
		.result.tree.workspaces[].sessions[]
		| select((.status // "idle") != "idle" or (.statusSince // 0) >= (env.CUTOFF | tonumber))
		| .id') || {
		report "Recent sessions not updated: jq could not read the session list"
		return 1
	}
	# shellcheck disable=SC2086 # session ids hold no spaces, and none is a valid empty projection
	err=$(ctl sidebar projection set "$NAME" $ids --window "$win" 2>&1 >/dev/null) || {
		report "Recent sessions not updated: ${err:-agtermctl failed}"
		return 1
	}
}

# refresh fails once the window is closed, the socket refuses, or the projection was deleted. a refused set,
# such as a session closing between the read and the write, is reported and retried on the next refresh
refresh() {
	local tree
	tree=$(ctl tree --json --window "$win" 2>/dev/null) || return 1
	printf '%s' "$tree" | NAME=$NAME "$JQ" -e '(.result.tree.projections // []) | any(.name == env.NAME)' >/dev/null ||
		return 1
	printf '%s' "$tree" | publish || true
}

# fifo and events stay global: the EXIT trap runs after update has returned
update() {
	fifo=$(mktemp -u "${TMPDIR:-/tmp}/agt-recent-projection.XXXXXX")
	mkfifo "$fifo"
	# the binary itself, not ctl: a backgrounded function is a subshell, and killing it leaves the reader running
	"$AGTERMCTL" events --kind status --socket "$socket" >"$fifo" 2>/dev/null &
	events=$!
	trap 'kill "$events" 2>/dev/null || true; rm -f "$fifo"; [ "$(cat "$pidfile" 2>/dev/null)" = "$$" ] && rm -f "$pidfile"' EXIT
	exec 3<"$fifo"
	# a status event or the timer refreshes; the reader exiting means the app is gone. bash 3.2 (/bin/bash) returns 1
	# for a timeout as for end of file, so the reader's own state tells the two apart
	while refresh; do
		read -r -t "$RECENT_REFRESH" _ <&3 || kill -0 "$events" 2>/dev/null || break
	done
}

case $RECENT_REFRESH in
'' | *[!0-9]* | 0*)
	report "Recent sessions refused: RECENT_REFRESH must be a whole number of seconds above 0, got '$RECENT_REFRESH'"
	exit 0
	;;
esac

if [ "${1:-}" = update ]; then
	update
	exit 0
fi

tree=$(ctl tree --json --window "$win" 2>&1) || {
	report "Recent sessions refused: $(printf '%s' "$tree" | "$JQ" -er '.error' 2>/dev/null || printf '%s' "$tree")"
	exit 0
}
if printf '%s' "$tree" | NAME=$NAME "$JQ" -e '.result.tree.activeProjection == env.NAME' >/dev/null; then
	ctl sidebar mode tree --window "$win" >/dev/null 2>&1 || true
	if [ -f "$pidfile" ]; then
		pid=$(cat "$pidfile" 2>/dev/null || true)
		[ -n "$pid" ] && kill "$pid" 2>/dev/null || true
		rm -f "$pidfile"
	fi
	ctl sidebar projection delete "$NAME" --window "$win" >/dev/null 2>&1 || true
	exit 0
fi
printf '%s' "$tree" | publish || exit 0
if ! err=$(ctl sidebar projection show "$NAME" --window "$win" 2>&1 >/dev/null); then
	report "Recent sessions refused: $err"
	exit 0
fi
if [ -f "$pidfile" ] && kill -0 "$(cat "$pidfile")" 2>/dev/null; then
	exit 0
fi
nohup "$0" update >/dev/null 2>&1 &
echo $! >"$pidfile"
report "Showing sessions with a status in the last $RECENT_MINUTES minutes. The list follows status changes." active
