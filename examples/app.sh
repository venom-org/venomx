#!/bin/sh
# A venomx app in plain POSIX sh. It uses nothing but the venomx CLI and
# needs rights on its own pane only, so it runs the same with isolation on.
#
#   venomx pane open --argv '["sh","examples/app.sh"]'
#
# What it does:
#   1. Outside venomx (VENOMX_PANE unset) it says so and stops.
#   2. It reads its own pane with `venomx pane get --json`.
#   3. It sets its app tag and its title tag.
#   4. It names the three keys it reads itself with `venomx keys hint`, after
#      checking with `venomx protocol get` that the server has the verb.
#   5. It shows the theme it is painted in, from `venomx theme get --json`.
#   6. n posts a notification with two actions and waits for the pick
#      (`notify post --wait`); "Flag" raises attention on its own pane.
#   7. p opens a popup of its own, anchored to its pane (no ticket needed
#      while a screen shows the pane; one at a time).
#   8. q quits; on the way out it clears its hints and its attention.

if [ -z "$VENOMX_PANE" ]; then
	echo "app.sh: not in a venomx pane; run it with venomx pane open." >&2
	exit 1
fi

# One string field from a flat JSON reply; enough for these replies.
field() { sed -n "s/.*\"$1\":\"\([^\"]*\)\".*/\1/p"; }

me=$(venomx pane get --json) || exit 1
pane=$(printf '%s' "$me" | field pane)
session=$(printf '%s' "$me" | field session)

venomx pane tag --pane "$pane" \
	--set '[{"key":"app","value":"example"},{"key":"title","value":"example app"}]' >/dev/null

if venomx protocol get --json | grep -q '"keys.hint"'; then
	venomx keys hint --hints '[{"key":"n","label":"notify me"},{"key":"p","label":"popup"},{"key":"q","label":"quit"}]' >/dev/null
fi

# As the screen showing this pane paints it; with none, the server's theme.
theme=$(venomx theme get --from-pane "$pane" --json) || exit 1
name=$(printf '%s' "$theme" | field name)
kind=$(printf '%s' "$theme" | field kind)

saved=$(stty -g)
cleanup() {
	stty "$saved"
	venomx keys hint >/dev/null
	venomx pane attention --pane "$pane" --clear=true >/dev/null
}
trap cleanup EXIT
trap 'exit 0' INT TERM HUP
stty -icanon -echo min 1

printf 'example app in pane %s of session %s, theme %s (%s)\n' "$pane" "$session" "$name" "$kind"
printf 'n: notify me   p: popup   q: quit\n'

while key=$(dd bs=1 count=1 2>/dev/null) && [ -n "$key" ]; do
	case $key in
	n)
		# --wait answers when the notification closes: the picked action's
		# id, or nothing. Run in the background so keys keep working.
		(
			pick=$(venomx notify post --summary "Hello from example" \
				--body "Pick an action on the toast." \
				--action ok=OK,flag=Flag --tag hello --wait)
			printf 'notification closed, action: %s\n' "${pick:-none}"
			if [ "$pick" = flag ]; then
				venomx pane attention --pane "$pane" --level info --reason "flagged" >/dev/null
			fi
		) &
		;;
	p)
		# Anchored to this pane: shown where the pane is, closed by any key.
		venomx pane popup --width 40 --height 5 --title example \
			--argv '["sh","-c","echo A popup of the example app.; echo Any key closes it.; stty -icanon -echo; dd bs=1 count=1 2>/dev/null"]' \
			>/dev/null || printf 'no popup: is another one open, or no screen showing this pane?\n'
		;;
	q) exit 0 ;;
	esac
done
