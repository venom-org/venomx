---
title: Drawers
description: A pane at the left or right edge of the screen that stays with you on every workspace of a session.
order: 60
section: Use it
---

A **drawer** is a pane that slides in at the left or right edge of the
screen. Each session has two slots, left and right, and a drawer stays put
while you switch workspaces: a shell for quick commands, a file tree, a git
tool or an agent's log, kept one key away on every workspace.

![A left drawer pushing the tiles aside](img/drawer.png)

## Opening and closing

| Key | Does |
|---|---|
| `alt+e`, then `h` or `←` | Open or close the left drawer on this screen |
| `alt+e`, then `l` or `→` | Open or close the right drawer on this screen |
| `alt+h` / `alt+l` (`alt+←` / `alt+→`) | Past the edge of the tiles, focus the open drawer on that side |
| `esc` | Close a drawer drawn over the panes (on a narrow screen or as a second drawer, see below) |

Opened, a drawer takes the focus; closed, the focus goes back to the pane
you came from. Each screen opens and closes the session's drawers on its
own, so a drawer open on your laptop's screen stays closed on the big one
until you open it there too.

With nothing in the slot, `alt+e h` starts your shell in a new drawer, in
the directory of the focused pane's program. `exit` in that shell empties the
slot again, and the next `alt+e h` starts a fresh one. A drawer that a
program put there (see [Your own drawer](#your-own-drawer)) is only opened
and closed, never replaced.

## How a drawer looks

A drawer is docked at its edge of the screen, so that it reads as the
session's and not as one more tile: the tiles float in their gaps, the drawer
is pulled out of the edge. It has no box. Its top row is a header strip on
the status line's ground: `◧` (left) or `◨` (right), the state mark of its
program and its name at the left, and `left drawer` or `right drawer` at the
right. One edge line runs down its inner side, light in the border colour,
heavy in the signal colour while the drawer has focus (its name too). While
its program needs you, the edge line and the label are in the warning colour
and the label reads `needs you`; with focus the edge stays in the signal
colour. In a narrow strip the side label goes first, then the name is cut
with `…`; the glyphs and `needs you` stay. The top line keeps the drawer's
name too (see [Status line](status-line.md)): the names stay there on every
workspace, as the drawers do, and a click on one opens or closes that drawer.

On a screen 100 columns wide or more, an open drawer pushes the tiles aside.
It lies flush against the screen edge, from the row of the tiles' top frames
to the bottom of the workspace area (above the key line while that shows),
and the tiles lie one inner gap away from its edge line. The status line
keeps its margins. On a narrower screen the same panel is drawn over the
panes at its edge, with a moat of empty space on its inner side like a popup,
and `esc` closes it; the panes keep their size.

With both drawers open, the one opened earlier pushes. The other pushes too
only if every tile of every workspace of the session keeps at least 40
columns inside its frame with both pushing; otherwise it is drawn over the
panes like a drawer on a narrow screen (the panes keep their size, it takes
the focus and `esc` closes it). With two tiles side by side on a 157-column
screen, a left drawer at 30% leaves them 50 columns each, and a right drawer
at 30% would leave 26 and 27, so it opens over them. The 40-column check
applies only to a second drawer: a drawer alone pushes whenever the screen
is 100 columns or more. It is decided again when a drawer opens or closes,
when a drawer's width changes and when the screen resizes, not when you
split a tile: close the first drawer and the other, now alone, pushes.

## Width

A drawer opened without a width takes `floats.drawers.left_width` or
`floats.drawers.right_width` from your [config](configuration.md#floats), as a
percent of the screen's width (30% by default), the edge line counted:

```json
"floats": { "drawers": { "left_width": "25%", "right_width": "35%" } }
```

To change an open drawer's width, focus it and use resize mode (`alt+r`):
`h` and `l` move its edge line, toward the panes to widen it and toward its
own side to narrow it (`l` widens the left drawer, `h` the right one). With
the mouse, drag the drawer's edge line. The new width keeps the drawer's unit,
cells or a percent of the screen's width, and goes to every screen of the
session.

## Your own drawer

`venomx drawer set` puts any program in a slot, in place of whatever was
there. It starts closed unless you pass `--screen` (or a key's `{ticket}`):

```sh
venomx drawer set --session s0 --slot right --argv '["lazygit"]' --screen 1
venomx drawer set --session s0 --slot left --width 32 --argv '["yazi"]'
```

`--width` is columns (`32`) or a percent of the screen's width (`40%`);
`--min-width` and `--max-width` bound a percent on very narrow or very wide
screens. The rest of the flags are those of a new pane: `--cwd`, `--env`,
`--tags`, `--on-exit`. With `--restore relaunch`, restoring a checkpoint
starts the program again in its slot (see
[Server lifetime and recovery](daemon.md#checkpoints-and-restore)); the shell
`alt+e` starts is restored that way.

The other drawer verbs, for scripts and key binds:

```sh
venomx drawer toggle --session s0 --slot right --screen 1   # open or close; --show true|false forces it
venomx drawer focus  --session s0 --slot right --screen 1   # open it and focus it
venomx drawer resize --session s0 --slot right --width 40%  # on every screen of the session
venomx drawer clear  --session s0 --slot right              # kill its program, empty the slot
```

A key that opens your own drawer passes the pressing screen's ticket:

```json
"keys": { "root": { "mod+g": { "exec": ["venomx", "drawer", "toggle", "--session", "{session}", "--slot", "right", "--ticket", "{ticket}"], "label": "git drawer" } } }
```

A drawer belongs to its session, in no workspace: `pane list` shows it with
the session, and it goes when the session is removed. A desktop fills the
drawers for you; see [Build a desktop](desktops.md#drawers-and-popups). Every
flag is in the [command reference](reference/commands.md).
