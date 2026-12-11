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

## Opening and closing

| Key | Does |
|---|---|
| `alt+e`, then `h` or `←` | Open or close the left drawer on this screen |
| `alt+e`, then `l` or `→` | Open or close the right drawer on this screen |
| `alt+h` / `alt+l` (`alt+←` / `alt+→`) | Past the edge of the tiles, focus the open drawer on that side |
| `esc` | Close a drawer drawn over the panes (on a narrow screen, see below) |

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

A drawer has no border and no title row. Its inner edge is one cell in the
status bar's colour, in the signal colour while the drawer has focus, so it
never reads as a split between tiles. Its name is in the top line instead:
`◧ name` at the left end for the left drawer, `name ◨` at the right end for
the right one (see [Status line](status-line.md)). The names stay there on
every workspace, as the drawers do, and a click on one opens or closes that
drawer.

On a screen 100 columns wide or more, an open drawer pushes the tiles aside.
On a narrower one it is drawn over the panes, and `esc` closes it.

## Width

A drawer opened without a width takes `floats.drawers.left_width` or
`floats.drawers.right_width` from your [config](configuration.md#floats), as a
percent of the screen's width (30% by default):

```json
"floats": { "drawers": { "left_width": "25%", "right_width": "35%" } }
```

To change an open drawer's width, focus it and use resize mode (`alt+r`):
`h` and `l` move its inner edge, toward the panes to widen it and toward its
own side to narrow it (`l` widens the left drawer, `h` the right one). With
the mouse, drag the drawer's edge cell. The new width keeps the drawer's unit,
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
