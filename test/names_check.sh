#!/usr/bin/env bash
# Fails when a retired object name is used outside its allowlist, so a
# leftover after a rename cannot hide. Retired: "window" (now "workspace");
# the attached terminal as a "client" (now "screen": "client" means any
# connection to the socket); "screen" for a pane's primary or alternate
# buffer (now "buffer"; `server/screens.zig` holds the screens themselves);
# "surface" for a session drawer (now "drawer": drawer.* verbs, drawers.zig)
# and the hidden "_surfaces" session; the hidden "_system" session that
# followed it (drawers and global popups are now in no workspace). venom-term's
# drawing Surface and the attach UI's overlay surfaces keep the word.
# Usage: test/names_check.sh [repo root]
set -euo pipefail
cd "${1:-$(dirname "$0")/..}"

mapfile -d '' files < <(find src test docs conformance README.md build.zig -type f \( -name '*.zig' -o -name '*.py' -o -name '*.sh' -o -name '*.md' -o -name '*.json' -o -name '*.bash' -o -name '*.fish' -o -name '*.zsh' \) ! -path test/names_check.sh -print0)

status=0
# check <what> <grep -E flags> <pattern> <allowed files regex> <allowed words regex> <hint>
check() {
    local what=$1 flags=$2 pattern=$3 allow_files=$4 allow_words=$5 hint=$6 failed=0 f hits
    for f in "${files[@]}"; do
        f=${f#./}
        [[ -n $allow_files && $f =~ $allow_files ]] && continue
        if hits=$(sed -E "s/${allow_words:-^\$^}//g" "$f" | grep -n $flags -- "$pattern"); then
            printf '%s\n' "$hits" | sed "s|^|$f:|" >&2
            failed=1
        fi
    done
    if [ "$failed" -ne 0 ]; then
        echo "names check: $what is retired, $hint" >&2
        status=1
    fi
}

# The tmux shim speaks tmux's words on its own interface, and the stream
# measurements talk about time windows. KITTY_WINDOW_ID is kitty's variable.
check '"window"' '-iE' 'window' \
    '^(src/cli/tmux_shim\.zig|test/tmux\.py|test/tmux_calls\.json|docs/site/tmux\.md|docs/measurements/.*|docs/pane-stream-defaults\.md|test/pane_stream_bench\.py|test/muxbench\.py)$' \
    'window_ms|predicted_window_s|KITTY_WINDOW_ID' \
    'say "workspace" (or allowlist a tmux or time-window use in test/names_check.sh)'

# Wire names of the attached terminal: client.* verbs and events (quoted or
# in backticks, and the old verbs anywhere), its ticket, error and verb.
# A proto.Client's own calls (client.request, client.receive) stay, and
# the benchmark's log of another multiplexer's client.
check 'the attached terminal as "client"' '-E' \
    "[\"'\`]client\.[a-z_*]+|\bclient\.(hello|size|focus|switch|moved|popup)\b|client[_ ](ticket|switch|focus|hello)\b|not_found\.client\b|popup\.ticket" \
    '^test/muxbench\.py$' '' 'say "screen" (screen.*, screen.ticket, {screen_ticket}, not_found.screen, denied.screen_ticket)'
check 'the phrase "presentation client" (or "attach client")' '-iE' 'presentation client|attach client' \
    '' '' 'say "screen"'

# A pane's primary or alternate buffer.
check '"screen" for a primary or alternate buffer' '-E' \
    "screen\b.{0,100}[\"'](primary|alternate)[\"']|[\"'](primary|alternate)[\"'].{0,40}\bscreen\b" \
    '' '' 'say "buffer" (the capture_rows field)'

# Session drawers and the hidden session that holds them and global popups.
check '"surface" for a drawer' '-E' \
    "[\"'\`]surface\.[a-z_*]+|\bsurface[. ](set|toggle|focus|clear)([^A-Za-z0-9_(]|$)|surface_d(set|toggle|focus|clear)|_surfaces\b|surfaces\.zig|surface_verbs|shown_surfaces|surface_focus|[Ss]urfaces?Session|(seed|reseed|show|shown|focused)Surfaces?\b|global surfaces?\b" \
    '' '' 'say "drawer" (drawer.*, drawers.zig), or "global popup or drawer"'
check 'the hidden "_system" session' '-E' '_system\b|[Ss]ystem ?[Ss]ession|isSystem' \
    '' '' 'a drawer or global popup is in no workspace (Pane.workspace null; Pane.session() is a drawer'"'"'s session)'

# Product words: venomx names no other program of its family, nor that
# family's concepts, in what describes venomx itself: non-test source (test
# blocks and *_tests.zig may use them as example data), the shell scripts,
# the docs (user pages, example config, design notes and measurements),
# and the README.
mapfile -d '' product_files < <(find src docs README.md build.zig -type f \( -name '*.zig' -o -name '*.md' -o -name '*.json' -o -name '*.bash' -o -name '*.fish' -o -name '*.zsh' \) ! -name '*_tests.zig' -print0)

# product <what> <grep -iE pattern> <allowed words regex, case ignored> <hint> [allow file:regex ...]
# A .zig file is read without its top-level test blocks.
product() {
    local what=$1 pattern=$2 allow_words=$3 hint=$4 failed=0 f hits a skip
    shift 4
    for f in "${product_files[@]}"; do
        f=${f#./}
        skip=0
        for a in "$@"; do [[ $f =~ ${a%%:*} ]] && skip=1; done
        [ "$skip" -eq 1 ] && continue
        if hits=$(if [[ $f == *.zig ]]; then awk '/^test[ "{]/ { t = 1 } { print (t ? "" : $0) } t && /^}/ { t = 0 }' "$f"; else cat "$f"; fi |
            sed -E "s#${allow_words:-^\$^}##gI" | grep -n -iE -- "$pattern"); then
            printf '%s\n' "$hits" | sed "s|^|$f:|" >&2
            failed=1
        fi
    done
    if [ "$failed" -ne 0 ]; then
        echo "names check: $what, $hint" >&2
        status=1
    fi
}

# Allowed: venomx itself, its libraries venom-std and venom-term and
# venom-std's test program venom-echo, the release URLs under the venom-org
# organisation, the family's website (venom.tools) and its name in the
# README's first line and event envelope, and venom-std's config schema
# extensions (`x-venom-restart-required`).
product 'another product of the family is named' 'venom' \
    'venomx|venom[-_](std|term)|venom-echo|x-venom-[a-z-]+|venom-org/|venom\.tools|\[Venom\]|Venom event envelope' \
    'describe the behaviour, or use a neutral example (ci, demo)'

# Words of one product's model, not venomx's: sessions are not lanes, a
# program in a pane is not a widget (venom-term's text-width module is
# `term.widgets`).
product 'a word from another product is used' '\blanes?\b|cockpit|explorer|widget' \
    'term\.widgets' 'say session, program or app'

# Brand colour names belong to the built-in theme data in venom-term; venomx
# speaks of roles and the signal.
product 'a brand colour or edition is named' '\b(blood|ember|lichen|grave|crypt|verdigris|frost|edition)\b' \
    '' 'say the role or "the signal"'

# The tmux shim serves any agent that drives panes through tmux.
product 'one agent is named in the source' 'claude|codex|opencode' \
    '' 'describe what the program does, not which one' '^docs/' '^README\.md$'

exit "$status"
