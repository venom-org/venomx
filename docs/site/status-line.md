---
title: Status line
order: 110
section: Make it yours
---

The status line is a row of **segments** on three sides: left, center and
right. venomx draws its own (`venomx.session`, `venomx.workspaces`, ...), and
anything with the right grant can add more: an orchestrator can show its
agents there, a script can show a build result, and your config can run a command for the
battery level.

## Layout

```json
"status": {
  "position": "top",
  "left": ["venomx.drawer-left", "venomx.session", "venomx.nested", "venomx.mode", "venomx.workspaces", "venomx.panes", "venomx.pane"],
  "center": [],
  "right": ["venomx.message", "venomx.notify", "venomx.tray", "venomx.floats", "venomx.clock", "venomx.drawer-right"],
  "unlisted": "show"
}
```

The line is a bar inset by the outer gap of [`layout.gaps`](layout.md#gaps):
two columns of the terminal's ground at each end by default, with its own
ground between them. Its row of the outer gap is the one gap row between the
line and the tiles: under it with `position` `top`, above it with `bottom`.
With no outer gap the bar spans the screen.

These are the defaults. `position` is `top` or `bottom`. The lists set the
drawing order on each side. A segment someone else publishes and you did not
list goes on the side it asks for, unless `"unlisted": "hide"`, which draws
only the segments listed. `venomx.panes`, `venomx.attention` and
`venomx.sessions` are drawn only when listed (or given `"show": true` in
`segments`): a `left` list of your own without `venomx.panes` leaves the
panes out, `venomx.attention` is off by default, since a workspace with a
pane that needs you is marked, and `venomx.sessions` is off by default,
since the session block lists the other sessions.

## Zones

With the default lists, the left side reads as three zones whose grounds
step down:

- **Session.** The session name in the session's signal colour, closed by a
  `◤` cut. In a special mode (`LOCKED`, `RESIZE`, `COPY`, `LEADER` or another
  kept-open map) the mode chip sits in this zone, a cell after the name, and
  the cut closes the zone after the chip. At the root map there is no chip.
  When another session has a pane that needs you, the name is followed by
  the glyph of its highest attention level and how many panes need you over
  all the other sessions (`home ▲2`). Click the name to switch session (see
  [below](#switching-session-from-the-top-line)).
- **Workspaces.** The workspace list on a lighter ground (`ash`), closed by
  a quieter `◤` in that colour.
- **Panes.** The panes of the workspace on the line's own ground, the
  focused one bold, then its [minimized panes](#minimized-panes).

Opening a popup changes nothing in the top line: popups never appear among
the panes, and the line keeps showing the pane the popup took the focus
from.

When the line is too short, it gives way in this order: the minimized panes
fold to a count (`▁ 2`); the other panes fold to
the focused pane and `+n`; then the clock goes; then, with `venomx.sessions`
listed, the other sessions fold and become one count; then the panes go, the
count of minimized ones last; then the workspace names are cut
with `…`; last, the mode chip shrinks to one letter. The session block and
every `▲` never drop.

## Minimized panes

A pane [minimized](layout.md#minimizing-a-pane) with `alt+m` stays in the line,
after the open ones, in the order they were minimized: `▁`, its state mark
(`○` idle, `◆` busy, `●` done, `✕` failed, `▲` needs you), then what it showed
while it was open, dimmed: its [app glyph](#app-glyphs) and its title, which
keeps following what the program sets. A `format` on `venomx.panes` applies too,
with `{pane.cwd}` empty and `{pane.label}` only the process.
While it needs you it is in the warning colour, and its workspace has the `▲`.
Click it to bring it back.

A click on an open pane minimizes it, focused or not, so a second click brings
it back. A pane this screen hides (a float marked `⊘`, a tile behind a zoomed
pane) comes into view instead.

On a short line they become one count, `▁ 2`, or `▁ 2 ▲` while one of them
needs you. Click it for a list of them: type to filter, and `enter` or a click
brings one back.

## Switching session from the top line

A click on the session name drops a list of the other sessions under it
(above it with the status line at the bottom): each with the glyph of its
attention, its name, its `kind` and `root` tags and how many of its panes
need you. Click a session, or select it with the arrows and press `enter`,
to switch to it: as with the session picker (`alt+s s`), every screen of
this session moves there, and `alt+enter` moves this screen only. Typing
filters the list; `ctrl+r` renames the selected session, `ctrl+x` closes it
and `ctrl+n` makes a new one. `esc`, a click outside the list or another
click on the name closes it. With no other session the list says so, and
`ctrl+n` still makes one. A `click` of your own on `venomx.session` replaces
the list.

## Key line

The key line lists the keys that work right now for the focused pane, with
the leader (`ctrl+b menu`) at the right when you set one. It shows only when
it helps: while a map other than `root` is open (resize, lock, your own maps,
a pending sequence), in copy mode, while the which-key menu, a picker, the
command prompt or a confirm box is open, and while the focused pane is a
popup or names its keys. At the `root` map with nothing open there is none
and the panes keep that row. It is a bar like the status line, inset by the
same outer gap, and takes the bottom row of the workspace area (the row above
a bottom status line). Where that leaves fewer than one gap row between it and
the lower frame lines of the bottom tiles, those lines are drawn higher, over
the tiles' last rows, until one gap row remains (with the default gaps, one row
over each bottom tile; with no outer gap the frame line sits right above the
bar, and with the gaps off, where tiles have no frames, the bar covers the
panes' last row). No pane is resized when the line comes or goes, and copy mode does not
visit the rows the frame covers; it folds while copy mode's search line is
typed. A float or popup that reaches the bottom row moves up one row while
the line shows; one as tall as the workspace folds it. A drawer, pushing
or drawn over the panes, ends above the line. Clicks on the line
do nothing. While a
map is kept open it lists that map's first level for the pane, the most
specific bind (one with a `when` filter) first. When the program in the focused
pane names the keys it reads itself (`keys hint`, or `keys.app.<id>.hints`
in the config), those come first, under its name (the pane's `app` tag).
Both end with the `root` keys, the most used first (`alt+t terminal`,
`alt+p palette`, `alt+d launchpad`, `alt+q close pane`, `alt+/ every key`). While the which-key
menu, copy mode, the command prompt, a picker or a confirm box is open, it
shows that one's name in capitals and its keys instead (`SESSIONS enter go ·
…`, `STOP y stop · esc keep`). The which-key menu already lists its keys,
so there the line shows only the keys typed so far and `esc cancel`
(`LEADER alt+w › workspaces`). A focused popup is named by its title (`APPS`,
`NOTIFICATIONS`), or by its `mode` tag when the program in it sets one
(`SWITCH`), and lists only the keys that program names: never the `root`
keys behind it. No floating box prints its own keys. Give a
binding a `label` to list it; keys of one map with the same label share a
hint (`h j k l focus`, `alt+shift+1-9`), and a key that does the same as
one already listed (`alt+!` beside `alt+shift+1`) is left out; the every-key
menu still has it. Hints that do not fit drop from the right.
`"keys_line": false` in `status` turns it off everywhere; with a status line
at the `bottom` it is drawn on the row above it.

## App glyphs

Each pane block in `venomx.panes` can start with a glyph for the app running in
the pane. The program is the one the daemon sees in the pane's foreground. Its
glyph comes from the first of these that knows it:

1. a `launchpad.entries` entry that runs the program and has an `icon`;
2. the installed desktop entry that starts the program (the `applications/`
   directories of `$XDG_DATA_HOME` and `$XDG_DATA_DIRS`), by its `Categories`:
   `TextEditor`, `FileManager`, `Monitor`, `Development`, `Network`, `Game`,
   `AudioVideo` and a few related ones each have their own glyph, any other
   desktop entry gets a default one;
3. the launchpad catalogue's app of that program, by its `categories`, so a
   host without desktop entries (a server, a container, macOS without them)
   still gets glyphs.

A program none of them knows has no glyph. The glyph is part of its block: it
counts in the block's width, and it folds and is cut with the block when the
line is narrow. Text from a desktop file or an icon never reaches the screen
with control characters in it: they are dropped before drawing.

`status.app_glyphs` picks the set: `"unicode"` (the default) uses plain symbols
that draw in any font, `"nerd"` uses Nerd Font glyphs (it needs one in your
terminal), `"off"` draws none. Where the terminal cannot draw the plain symbols
(a non-UTF-8 locale, the Linux console) `"unicode"` draws none.

```json
"status": { "app_glyphs": "nerd" }
```

## Pane borders

Each tiled pane is its own framed box, with the empty space of the
[`layout.gaps`](layout.md#gaps) between the boxes and around them; the
frame is drawn on the cells around the pane, so it never covers what the
program draws. With the gaps off (`layout.gaps.enabled` `false`) tiles have no
frames: a pane's title is on the line above it, the first one a title row
under the status line, and single lines part the panes.

By default ([`layout.frames`](layout.md#frames) `"thin"`) a frame is a fine
line on the outer edge of its cells (`🭽▔▔🭾`, `▏ ▕`, `🭼▁▁🭿`), with the title
on the pane's ground under its top line; the focused pane's frame and name
are in the session's signal colour, the others' frames in `border`. With
`"lines"`, where frames share a line, on a screen without colour and in the
ASCII fallback, frames are box-drawing lines, as in the example below: the
focused pane has a heavy frame (`┏━┓`) in the signal, and its name in the
signal; with `chrome.focus_border` set to `light`, or on a screen that cannot
draw heavy lines, it is a light frame in the signal. Other panes have a light
frame in the `border` colour. In both styles, a pane that needs you
(attention `warn` or `urgent`, or its program reports waiting) has a frame
in `warn`, `▲` and `needs you` at the right, unless it has focus: the focused
frame stays in the signal and the mark and label still show it. An exited pane
keeps its `border` frame, shows `✕` in `danger` (non-zero exit or a signal) or
`●` (exit 0), `exited <code>` after its name, and its close key at the right
(`alt+q close`). On the Linux console and in a non-UTF-8 locale the frames are
ASCII (`+`, `-` and `|`), with the colours and the bold name kept.

The top line reads, from the left: the state mark (venomx's own: attention,
exit, the program's report), the name (the pane's `title` tag when set, else
what runs in it), the pane's `mark` tag, and ` · ` with the detail (`exited 1`,
else the `group` tag). A `mark` tag is one glyph, drawn in its `mark_color`
tag (a theme role, a hue or `#rrggbb`, such as `info`, `warn`, `blue`,
`faint`; no tag or an unknown name is `muted`). The workspace list shows that
glyph after the workspace's name too, unless a pane there needs you (`▲`). At
the right is one label, the first that applies: the focused pane's size in
resize mode, copy mode's position, `zoomed`, an exited pane's close key,
`needs you`, the pane's `note` tag (set by an app with `pane.tag`), else the
cwd the program reported with OSC 7.

```text
┏━ ◆ claude-code · venomx-201 ━━━━━━━━━━━━ ~/venom-org/venomx ━┓  focused
┌─ ▲ codex · demo-88 ────────────────────────────── needs you ─┐  needs you
┌─ ✕ zig · exited 1 ───────────────────────────── alt+q close ─┐  exited
```

A title that does not fit is cut from the end of its left side with `…`, the
detail first, then the name down to its first cell. Then the right label goes,
then everything after the state mark, which always stays; a pane one column wide
shows only its mark.

Every floating surface (the which-key menu, pickers, the command prompt,
confirms, the rename and new-session boxes, popups and floats) has one frame: a rounded border
on the raised ground, in the signal colour while it has the focus and in the
rule colour otherwise, with one cell of padding inside. Its top line holds
only the surface's name on the left and a count or a state on the right:
`╭─ sessions ──── 3 ─╮`, `2 of 3` while a filter leaves some out. A popup is
named by its preset or `--title`, else by the mode its program sets in its
`mode` tag (the launchpad's `apps`, `switch`, `run`, `folders` or
`commands`), else by its pane's title, never by a pane ID, and shows its
`note` tag on the right. The
menu, pickers, the prompt, confirms, rename and popups dim what is behind
them; floats and toasts do not. Pickers take half the width and height of
the pane area (all of it under 100 columns); confirms and the rename and new-session boxes are
48 columns wide; the which-key menu spans the width above the key line.

| Segment | Shows |
|---|---|
| `venomx.session` | The session name, and the other sessions' attention (`home ▲2`). Click it for a list of the other sessions to switch to |
| `venomx.nested` | A mark when this screen runs inside another venomx pane |
| `venomx.mode` | The key state when it is not the root map: `LEADER` while keys are pending, `RESIZE`, `LOCKED`, `NORMAL`, `COPY` or another kept-open map's name, in the session zone when `venomx.session` is on the same side. At the root map there is no chip |
| `venomx.workspaces` | The workspace list, `1 shell  2 logs ▲`, on its own ground: the current one bold, `▲` on a workspace with a pane that needs you (the current one then filled). Click a workspace to show it on this screen, as its `mod+<n>` key does |
| `venomx.sessions` | Off unless listed. Every session, only with more than one: `home · scratch ▲2 · on-call ✕1`, the current one bold, each with the glyph of its highest attention level and how many of its panes need you. Click a session to switch to it. While it is drawn, the session block leaves the other sessions' attention to it |
| `venomx.panes` | The panes of the workspace, like a taskbar: each pane's border title, tiles then floats, the focused one bold; a float hidden on this screen is dimmed and marked `⊘`, and the [minimized panes](#minimized-panes) come last, marked `▁`; with `"panes": "focused"` they are left out. Popups never show here. Click a pane to minimize it, or to bring a minimized one back. A glyph for the app in the pane starts the block ([app glyphs](#app-glyphs)). A title is shown whole when it fits; one too wide that looks like a shell prompt (`user@host:path`, or a bare path) is cut from the left, keeping the directory's end, and other titles are cut from the right. On a narrow line the minimized panes fold to a count, then the others fold to the focused one and `+n` first, then the clock and the other sessions give way, then the title is cut with `…`, then the panes go before the workspace names are cut. `"format": "{pane.label}"` shows `cwd › process` instead |
| `venomx.pane` | Notes on the focused pane: watching only, an archive, its attention reason |
| `venomx.message` | Messages from this screen, such as a binding that failed |
| `venomx.notify` | The worst level's glyph and the unread count, in that level's colour (`✕ 3` when one is an error or critical, `◆ 3` when the worst is info); `◌ dnd 3` (muted) while do-not-disturb is on; hidden at zero with it off. A click opens the notification centre |
| `venomx.tray` | Small icons from segments in the `tray` group |
| `venomx.attention` | How many panes need attention |
| `venomx.floats` | `◰ n floats` while the workspace has floats, also while they are hidden on this screen |
| `venomx.clock` | The time |
| `venomx.drawer-left`, `venomx.drawer-right` | The session's [drawer](drawers.md) on that side, while the slot holds one: `◧ name` and `name ◨`: its pane's `title` tag, else what runs in it, cut at 16 cells. Bright while open, the signal in bold while it has focus, dim while closed (its program still runs), `▲` in the warning colour while it needs you. Click to open or close it on this screen, as `alt+e h` / `alt+e l` do |

When the line is too short, segments with a lower `priority` (0 to 100) go
first, across all three sides.

## Segments in config

`status.segments` changes any segment, yours or another product's, by id:

```json
"status": {
  "segments": [
    { "id": "venomx.panes", "panes": "focused", "format": "{pane.process} <{pane.id}>" },
    {
      "id": "venomx.clock",
      "format": "{clock:%a %d %H:%M}",
      "click": { "exec": ["gnome-calendar"], "label": "calendar" }
    },
    { "id": "venomx.pane", "format": "{pane.tag.branch|}" },
    { "id": "user.host", "text": "devbox", "side": "left", "priority": 20 },
    { "id": "venomx.attention", "show": false },
    { "id": "ci.jobs", "priority": 70, "click": "zoom" }
  ]
}
```

In order, these entries: show only the focused pane in `venomx.panes`, its
process then its ID (`panes` is `all` or `focused`); change the clock's
format and make a click on it open a calendar; show the git branch, if
something tagged the pane with it; add a fixed segment of your own; hide a
segment; and give another product's segment a click.

The older `status.hide` and `status.priority` keys are gone: `config check`
rejects them with `invalid_params.config_key`. Use a `segments` entry with
`"show": false` or `priority` instead.

### Styles

`style` (and `--style`) is a theme colour name: a role (`ok`, `warn`,
`danger`, `info`, `muted`, `accent`, `fg_dim`, ...), a hue (`orange`,
`blue`, ...) or `#rrggbb`, at most 32 bytes. `ok` starts the text with `●`,
`warn` with `▲`, `danger` (also bold) with `✕`, `info` with `◆` and `muted`
with `○`, so state never depends on colour alone. No style, or a name the
theme doesn't know, draws in the bar's own text colour.

Your own segment ids start with `user.`. A `click` is written as a
[key bind](configuration.md#maps-and-binds) is: an action name (`"zoom"`, a
verb when it has a dot), or `{"do": ..., "args": {...}}` or
`{"exec": [...]}`, with an optional `label`. A left click runs it as the
clicking screen; `"click": false` makes a click do nothing, even on a
built-in. An `exec` click gets no venomx token, so with isolation on its
program can only read. `:toggle-segment <id>` at the command prompt hides or
shows a segment on one screen until it detaches.

### Templates

`format` takes `{name}`, `{name:spec}` and `{name|fallback}`. Text in
`[...]` is dropped when any variable inside it is empty, so
`"[{pane.tag.branch}] "` draws nothing on a pane with no branch tag.

Variables: `session.*`, `workspace.*`, `pane.*` (including `pane.tag.<key>`
and `pane.border_title`, the pane's border title as the taskbar shows it),
`attention.count`, `host`, `user` and `clock`.

### The tray

`venomx.tray` draws every segment with `"group": "tray"` as its icon, or its
text when it has none, and disappears while it has no members. Its members
go by priority, the highest first; when the line is short of room the
lowest go first and a `+n` says how many went (a click on it opens the
notification centre, which lists every tray item with its full text).

A group of your own works the same way. A `user.*` entry with `group_of` draws every segment
whose `group` is that name, as `venomx.tray` does for `tray`. A group name is lowercase letters,
digits and `-`, at most 32 bytes. Any segment moves into a group by its `group` key in
`status.segments`:

```json
{ "id": "user.sys", "group_of": "sys", "side": "left" },
{ "id": "ci.jobs", "group": "sys", "icon": "C" }
```

A program in a pane owns one tray item of its own with only `write` on its
pane, so it works with isolation on:

```sh
venomx status set --id user.build --pane "$VENOMX_PANE" --icon B --text "ok"
```

It shows on screens of the pane's session and goes when the pane's program
exits. Its text is at most 8 cells, and it has no `--click`: a click focuses
the pane on the clicking screen, or with `--on-click event` only sends the
owner `status.clicked`. A second item for the same pane, or a click target, fails
with `denied.tray_item`; more items, the server scope and click targets need
write on the session or `status:root`.

`venomx status click --id <id>` clicks a segment or tray item as a screen
(a ticket's, every screen viewing `--from-pane`, the one `--screen` names, else
the caller's own): the keyboard path to a click.

## Publishing from a program

A program with `write` on `status:root` (or on the server, which includes
it) publishes a segment with `status set`.
With isolation off (the default, see [Isolation](isolation.md)) that is any
program you run. With `--ttl-ms` the segment lasts until it expires or is
cleared. Without it, it lasts until the program's connection closes
(`--bind daemon` keeps it until cleared):

```sh
venomx status set --id user.build --text "build ok" --style ok --ttl-ms 60000
venomx status clear --id user.build
venomx status list
```

`status set` also takes `--side`, `--priority`, `--group`, `--icon` and
`--click`. On the command line, as with `keys register`, a click is an object
and its `args` are JSON object text:
`--click '{"do":"pane.split","args":"{\"axis\":\"cols\"}"}'`. As with a
registered key bind, the `{ticket}` a click hands out is bound to the
program that set the segment: only it and the clicking screen may spend it. Any
namespace but `venomx` is yours to use. With isolation on, a program can only
touch ids in its own namespace.

## Rules: segments from events

A **rule** turns [events](agents.md#events) into a segment inside the
server, so nothing has to stay connected and push updates. A rule only sees
events its owner can read, and needs `--ttl-ms`, `--clear-on`, or both:

```sh
venomx status rule set --id user.failed --on '["command.finished"]' \
    --match '[{"key":"exit_code","op":"ne","value":"0"}]' \
    --clear-on '["command.started"]' \
    --format 'failed ({event.exit_code})' --style danger --ttl-ms 5000 --bind daemon
```

This shows the last failure for five seconds, or until the next command
starts. A rule goes when the connection that set it closes, so from a shell
pass `--bind daemon` to keep it until `status rule clear`. `command.*` events
need [shell integration](getting-started.md#shell-integration).
`command.finished` carries the exit code and a command ID (`p0/c3`), not the
command line: only `command.started` has `cmdline`, so a rule can't pick out
one command by name when it ends (see [Test results](#test-results) for that).
`--scope event` puts the segment only in the session of the pane the event
came from. `status rule list` and `status rule clear` manage rules.

Rules can live in config too, as a `segments` entry with a `rule` and a
`format`, as in the recipes below.

## Exec sources

An exec source runs a command from your config and shows what it prints:

```json
"status": {
  "segments": [
    { "id": "user.battery", "exec": { "argv": ["battery-status", "--short"], "every_ms": 30000 }, "group": "tray" }
  ]
}
```

With `every_ms`, the command runs on that interval and the last line it
prints is the segment. Without it, the command keeps running and every line
replaces the segment (restarted with a backoff from 1 to 60 seconds if it
exits). A line starting with `{` is read as JSON `{"text","style","icon"}`.

The command runs with no shell, stdin from `/dev/null`, in `$HOME`, with
`VENOMX_SEGMENT` set to the segment id and no venomx token. Exec entries
live only in `user.*`. Only the owner adds, removes or changes one with
`config set`, with isolation on or off: from a shell, pass
`VENOMX_TOKEN=@owner`; any other caller gets `denied.owner`. `doctor` lists
the ones that fail.

## Notifications

Notifications show as toasts over the pane area, not in the status line. See
[Notifications](notifications.md).

## Attention

A pane can ask for you.
`venomx pane attention --pane p1 --level warn --reason "needs review"` marks
it on every screen and adds it to the count in `venomx.attention`. Nothing
moves anyone's focus: `alt+a` jumps to the next pane that needs attention in
any session, most urgent first, switching session when it has to. A bell in a
pane marks it too, unless `attention.from_bell` is `false` or `notify.bell` is
not `"attention"`.

## Recipes

Each of these works on its own. To combine them, merge the `segments`
entries into one `status.segments` list with one entry per id: two recipes that both
change `venomx.panes` become one entry. `venomx config check` rejects
anything else it can't use.

### Git branch

Let your shell tag the pane with its branch before each prompt, and show the
tag next to the pane:

```zsh
# ~/.zshrc, after the shell integration line
_venomx_branch() {
  [[ -n $VENOMX_PANE ]] || return
  local b
  b=$(git branch --show-current 2>/dev/null)
  if [[ -n $b ]]; then
    venomx pane tag --pane "$VENOMX_PANE" --set "[{\"key\":\"branch\",\"value\":\"$b\"}]" >/dev/null
  else
    venomx pane tag --pane "$VENOMX_PANE" --unset '["branch"]' >/dev/null
  fi
}
precmd_functions+=(_venomx_branch)
```

```json
{ "id": "venomx.pane", "format": "[ {pane.tag.branch}]" }
```

Outside a repository the tag goes away and the brackets drop the segment.

### What each agent is doing

An agent that reports its state with OSC 7501 (`working`, `blocked`, `done`,
...) sets `pane.program`. Put it in every pane block:

```json
{ "id": "venomx.panes", "format": "{pane.border_title}[ ·{pane.program}]" }
```

A pane with no state draws as before.

### ✓ or ✗ for the last command

Two rules on `command.finished`, one per outcome. Each clears when the next
command starts, and `"scope": "event"` keeps it to the session it came from:

```json
{ "id": "user.last_ok", "format": "✓", "style": "ok", "scope": "event", "ttl_ms": 30000,
  "rule": { "on": ["command.finished"], "clear_on": ["command.started"],
            "match": [{ "key": "exit_code", "op": "eq", "value": "0" }] } },
{ "id": "user.last_fail", "format": "✗ {event.exit_code}", "style": "danger", "scope": "event", "ttl_ms": 30000,
  "rule": { "on": ["command.finished"], "clear_on": ["command.started"],
            "match": [{ "key": "exit_code", "op": "ne", "value": "0" }] } }
```

### Test results

To name one command, wrap it and push the result with `status set`:

```zsh
t() {
  zig build test "$@"
  local rc=$?
  if (( rc == 0 )); then
    venomx status set --id user.tests --text "tests ok" --style ok --ttl-ms 600000 >/dev/null
  else
    venomx status set --id user.tests --text "tests failed" --style danger --ttl-ms 600000 >/dev/null
  fi
  return rc
}
```

With `--ttl-ms` the result outlives the shell and stays for ten minutes.

### Battery in the tray

An exec source that prints JSON picks its own icon and style. This one turns
`warn` under 20%:

```sh
#!/bin/sh
# battery-status, somewhere on the server's PATH
cap=$(cat /sys/class/power_supply/BAT0/capacity)
if [ "$cap" -lt 20 ]; then style=warn; else style=''; fi
printf '{"text":"%s%%","icon":"🔋","style":"%s"}\n' "$cap" "$style"
```

```json
{ "id": "user.battery", "exec": { "argv": ["battery-status"], "every_ms": 30000 }, "group": "tray" }
```

### A loud PROD marker

`when` shows a segment only while the focused pane has those tags:

```json
{ "id": "user.prod", "text": " PROD ", "style": "danger", "side": "center", "priority": 98,
  "when": [{ "key": "env", "value": "prod" }] }
```

Tag the pane from whatever opens the connection, for example an ssh wrapper:

```sh
venomx pane tag --pane "$VENOMX_PANE" --set '[{"key":"env","value":"prod"}]'
ssh prod-db "$@"
venomx pane tag --pane "$VENOMX_PANE" --unset '["env"]'
```

### A minimal line

Only what you list, at the bottom, with `user@host` in front:

```json
"status": {
  "position": "bottom",
  "left": ["venomx.mode", "user.where", "venomx.panes"],
  "center": ["venomx.workspaces"],
  "right": ["venomx.attention", "venomx.clock"],
  "unlisted": "hide",
  "segments": [
    { "id": "user.where", "format": "{user}@{host}", "style": "info", "priority": 99 },
    { "id": "venomx.panes", "panes": "focused", "format": "{pane.cwd}" },
    { "id": "venomx.clock", "format": "{clock:%a %H:%M}" }
  ]
}
```

With `"unlisted": "hide"`, segments other programs publish don't show up
until you add their ids to a list.
