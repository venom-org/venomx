#!/bin/sh
# minidesk: a small desktop for venomx in plain POSIX sh. It uses nothing
# but the venomx CLI: a desktop needs no code inside venomx. Start it from
# the autostart section of the config (see the Desktops guide):
#
#   { "argv": ["sh", "/path/to/examples/minidesk.sh"], "namespace": "minidesk",
#     "grants": [{ "right": "read", "scope": "*" },
#       { "right": "write", "scope": "server:root" },
#       { "right": "spawn", "scope": "server:root" }] }
#
# The grants and the namespace matter only with grants.isolation on.
#
# What it does:
#   1. It makes a session "desk" with two shells side by side
#      (`workspace apply`), tagged with its own signal colour, when missing.
#   2. It puts a list of the session's panes in the left drawer
#      (`drawer set`); the list redraws itself from `events --json`.
#   3. It registers the level alt+m (`keys register`): t opens a shell,
#      d shows or hides the drawer, p opens its app menu.
#   4. It sets one placement rule: htop always floats (`rule set`).
#   5. It follows `events --json`: it answers its keys, and posts a
#      notification when a pane exits with a non-zero code.
# The same file is the drawer (`minidesk.sh drawer <session>`) and the app
# menu (`minidesk.sh menu <pane>`).

ns=minidesk
case $0 in /*) self=$0 ;; *) self=$PWD/$0 ;; esac

# A string or number field of a flat JSON object; enough for these replies.
field() { sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p"; }
num() { sed -n "s/.*\"$1\":\([0-9]*\).*/\1/p"; }
apptag() { sed -n 's/.*"key":"app","value":"\([^"]*\)".*/\1/p'; }
# One object of a JSON list per line.
rows() { sed 's/},{"'"$1"'":/}\
{"'"$1"'":/g'; }

# The drawer: the session's panes, redrawn on every pane event.
drawer() {
	show() {
		printf '\033[H\033[2J panes of %s\n\n' "$1"
		venomx pane list --session "$1" --json | rows pane | while IFS= read -r p; do
			id=$(printf '%s' "$p" | field pane)
			app=$(printf '%s' "$p" | apptag)
			case $p in *'"exited":true'*) state=' (exited)' ;; *) state= ;; esac
			[ -n "$id" ] && printf ' %-4s %s%s\n' "$id" "$app" "$state"
		done
	}
	show "$1"
	venomx events --json --types '["pane.created","pane.exited","pane.removed","pane.tags_changed"]' |
		while IFS= read -r _; do show "$1"; done
}

# The app menu: the first nine installed apps; a digit opens one.
menu() {
	apps=$(venomx launchpad list --json | rows id | grep '"installed":true' | head -n 9 | field id)
	printf '%s\n' "$apps" | awk '{ printf " %d  %s\n", NR, $0 }'
	printf '\n 1-9 open, any other key closes '
	stty -icanon -echo min 1
	key=$(dd bs=1 count=1 2>/dev/null)
	case $key in [1-9]) id=$(printf '%s\n' "$apps" | sed -n "${key}p") ;; *) exit 0 ;; esac
	[ -n "$id" ] && venomx launchpad run --id "$id" --near "$1" >/dev/null
}

case $1 in
drawer) drawer "$2"; exit ;;
menu) menu "$2"; exit ;;
esac

if ! venomx ping >/dev/null 2>&1; then
	echo "minidesk.sh: no venomx server; start it from venomx autostart." >&2
	exit 1
fi
sh=${SHELL:-/bin/sh}

# 1. The session, once: an existing one (a restore, a second start) is kept.
session=$(venomx session list --json | rows session | grep '"name":"desk"' | field session)
if [ -z "$session" ]; then
	session=$(venomx session create --name desk --on-empty keep --json | field session) || exit 1
	venomx session tag --session "$session" --set '[{"key":"signal","value":"cyan"}]' >/dev/null
	leaf="{\"argv\":[\"$sh\"],\"restore\":\"relaunch\"}"
	venomx workspace apply --session "$session" --name main \
		--tree "{\"axis\":\"cols\",\"children\":[$leaf,$leaf]}" >/dev/null || exit 1
fi

# 2. The drawer, on every start: it replaces one an earlier run left.
venomx drawer set --session "$session" --slot left --width 24 \
	--argv "[\"sh\",\"$self\",\"drawer\",\"$session\"]" \
	--tags '[{"key":"app","value":"panes"}]' >/dev/null

# 3. Keys: they emit keys.invoked, which only this program reads with a ticket.
venomx keys register --name "$ns" --bind daemon \
	--labels '[{"map":"root","keys":"mod+m","label":"minidesk","section":"desktop"}]' \
	--binds '[{"map":"root","keys":"mod+m t","label":"shell","emit":true},
		{"map":"root","keys":"mod+m d","label":"pane list","emit":true},
		{"map":"root","keys":"mod+m p","label":"apps","emit":true}]' >/dev/null || exit 1

# 4. One placement rule, matched after the user's own rules.
venomx rule set --id "$ns.htop" --when '{"app":"htop"}' --layer float >/dev/null

# 5. The event loop, fed through a FIFO so that a signal stops it at once.
tmp=$(mktemp -d) || exit 1
mkfifo "$tmp/events" || exit 1
venomx events --json --types '["keys.invoked","pane.exited"]' >"$tmp/events" &
events=$!
cleanup() {
	kill "$events" 2>/dev/null
	rm -r "${tmp:?}"
	venomx keys unregister --name "$ns" >/dev/null 2>&1
	venomx rule clear --id "$ns.htop" >/dev/null 2>&1
}
trap cleanup EXIT
trap 'exit 0' INT TERM HUP

while IFS= read -r ev; do
	case $ev in
	*'"type":"keys.invoked"'*)
		[ "$(printf '%s' "$ev" | field name)" = "$ns" ] || continue
		pane=$(printf '%s' "$ev" | field pane)
		ticket=$(printf '%s' "$ev" | field ticket)
		# A key pressed on a screen comes with a ticket for that screen.
		# Without one (`keys emit` from a script) the shell opens beside
		# the pane, the drawer opens on the latest active screen, and
		# the menu, a popup on the pressing screen, does not open.
		case $(printf '%s' "$ev" | field keys) in
		*t) venomx pane open --pane "$pane" ${ticket:+--ticket "$ticket"} --argv "[\"$sh\"]" ;;
		*d) venomx drawer toggle --session "$session" --slot left ${ticket:+--ticket "$ticket"} ;;
		*p) venomx pane popup ${ticket:+--ticket "$ticket"} --width 32 --height 14 --title apps \
			--argv "[\"sh\",\"$self\",\"menu\",\"$pane\"]" ;;
		esac >/dev/null
		;;
	*'"type":"pane.exited"'*)
		code=$(printf '%s' "$ev" | num exit_code)
		[ -n "$code" ] && [ "$code" != 0 ] || continue
		pane=$(printf '%s' "$ev" | field pane)
		app=$(venomx pane get --pane "$pane" --json | apptag)
		venomx notify post --summary "$app in $pane exited with code $code" --subject "$pane" \
			--style error --tag "exit.$pane" >/dev/null
		;;
	esac
done <"$tmp/events"
