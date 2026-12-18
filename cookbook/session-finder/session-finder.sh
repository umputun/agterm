#!/bin/sh
# session-finder.sh - find a session by what was in it rather than by its name.
set -eu

AGTERMCTL=${AGTERMCTL:-agtermctl}
LINES=${AGT_FIND_LINES:-300}
# the control request is capped at 1 MiB; this leaves room for the rest of the request
LIMIT=900000
TAB=$(printf '\t')

agt() {
	if [ -n "${AGT_SOCKET:-}" ]; then
		"$AGTERMCTL" "$@" --socket "$AGT_SOCKET"
	else
		"$AGTERMCTL" "$@"
	fi
}

# the custom-command runner posts its own banner for a non-zero exit, so exit 1 only when notify cannot
# post (it needs a session to report to)
fail() {
	if [ -n "${AGT_SESSION_ID:-}" ]; then
		agt notify "$1" --title "Find Session" --target "$AGT_SESSION_ID" >/dev/null 2>&1 || exit 1
	else
		agt notify "$1" --title "Find Session" >/dev/null 2>&1 || exit 1
	fi
	exit 0
}

command -v jq >/dev/null 2>&1 || fail "jq is not on PATH"
case $LINES in
	'' | *[!0-9]*) fail "AGT_FIND_LINES must be a positive number, got '$LINES'" ;;
esac
[ "$LINES" -gt 0 ] || fail "AGT_FIND_LINES must be a positive number, got '$LINES'"

work=$(mktemp -d "${TMPDIR:-/tmp}/session-finder.XXXXXX")
trap 'rm -rf "$work"' EXIT
rows="$work/rows"

# one record per pane. the text goes through stdin so scrollback never appears in a process's
# arguments, and an unreadable pane still yields a record carrying the session's metadata. whitespace
# is collapsed by tr: jq's gsub is quadratic in its match count.
add_pane() {
	{ agt session text --target "$2" --window "$1" --lines "$LINES" --pane "$3" 2>/dev/null || true; } |
		LC_ALL=C tr -s '[:cntrl:][:space:]' ' ' |
		jq -Rsc --argjson meta "$4" '$meta + {text: .}' >>"$rows"
}

windows=$(agt window list --json | jq -r '.result.windows[] | select(.open) | .id') ||
	fail "cannot list windows"
for win in $windows; do
	agt tree --window "$win" --json | jq -r --arg win "$win" '
		.result.tree.workspaces[]? | .name as $ws | .sessions[]?
		| [.id, (.hasSplit // false | tostring), (any(.surfaces[]?; .kind == "scratch") | tostring),
		   ({win: $win, id, name, ws: $ws, context: (.context // ""), cwd: (.cwd // ""),
		     status: (.status // "idle")} | tojson)]
		| join("\t")' |
		while IFS="$TAB" read -r id split scratch meta; do
			add_pane "$win" "$id" left "$meta"
			if [ "$split" = true ]; then
				add_pane "$win" "$id" right "$meta"
			fi
			if [ "$scratch" = true ]; then
				add_pane "$win" "$id" scratch "$meta"
			fi
		done
done
[ -s "$rows" ] || fail "no sessions to search"

# each pane keeps the same number of its most recent characters, shrunk until the request encodes
# under the limit; the CLI escapes every "/" too
items=$(jq -s -c --argjson limit "$LIMIT" '
	def clean: gsub("[[:cntrl:][:space:]]+"; " ");
	def tail($n): if $n > 0 then .[-$n:] else "" end;
	def build($cap): map({
		id: "\(.win) \(.id)",
		label: .name,
		subtitle: ([.ws, .context] | map(select(. != "")) | join(" · ")),
		status,
		search: (([.ws, .context, .cwd] | map(clean)) + (.texts | map(tail($cap))) | join(" "))
	});
	def bytes: tojson | utf8bytelength + (split("/") | length - 1);
	def fit($cap): build($cap) as $items | ($items | bytes) as $n
		| if $n <= $limit or $cap == 0 then $items
		  else fit(($cap * $limit / $n * 0.9) | floor) end;
	reduce .[] as $p ({}; .["\($p.win) \($p.id)"] |=
		((. // ($p | del(.text) + {texts: []})) | .texts += [$p.text]))
	| [.[]] | fit([.[].texts[] | length] | max // 0)' "$rows")
rm -rf "$work"

set -- --prompt "Find a session by name or by what it showed"
if [ -n "${AGT_WINDOW_ID:-}" ]; then
	set -- "$@" --window "$AGT_WINDOW_ID"
fi
choice=$(printf '%s' "$items" | agt pick "$@") || {
	[ $? -eq 2 ] && exit 0
	fail "the picker could not open; with many sessions, lower AGT_FIND_LINES"
}
pick=$(printf '%s' "$choice" | jq -r 'select(.result == "picked") | .id')
[ -n "$pick" ] || exit 0

win=${pick%% *}
sid=${pick#* }
agt window select "$win" >/dev/null 2>&1 || fail "that window is closed"
agt session select --target "$sid" --window "$win" >/dev/null 2>&1 || fail "that session is gone"
