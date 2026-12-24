---
title: Floats and popups
description: Panes that float above the tiles of a workspace, and popups that open on one screen.
order: 40
section: Use it
---

Each workspace has a layer of **floating panes** above its tiles: a monitor
in a corner, a scratch shell over your editor. A **popup** is a float that
opens on one screen only, takes its focus and goes away when you are done
with it; the launchpad, the settings and the notification centre are popups.

## Floats

| Key | Does |
|---|---|
| `alt+T` | A new shell in a float |
| `alt+v` | Float the focused pane, or put a float back in the tiles |
| `alt+o` | Focus the next float |
| `alt+m` / `alt+M` | [Minimize](layout.md#minimizing-a-pane) the focused float / bring back the pane minimized last |
| `alt+V` | Show or hide floats on this screen |
| `alt+q` | Close the focused pane or popup |

A float is drawn by every screen showing the workspace, at a size and place
resolved against that screen's own workspace area, and it never takes focus
on its own. Nothing behind a float is dimmed. It sits in a moat: one row of
empty space above and below it and two columns at each side, so text behind
it never runs up to its edge. The moat is outside the float's size, is cut off
at the edges of the workspace area and never covers the status line or the key
line. Its rounded border is in the signal
colour on the focused float and in the rule colour on the others. Its title is
a tile's: the pane's state mark (`○` idle, `◆` running, `▲` needs you, `●`
done or exited 0, `✕` failed or exited non-zero), its name, then `float 1 of 2` in muted text, or `exited 1` once the
pane has exited. At the right end are its size in resize mode, copy mode's
state, the close key once it has exited, `needs you` in the warning colour
while it needs you, else its note or the directory it reported. The title has
no key hints: the key line shows the float keys. When the title is too
narrow, the detail is cut first, then the name down to one cell and `…`, and
the right label last, as on a tile.
While the workspace has floats, the top line shows `◰ n floats` before the
clock, also while they are hidden.

`alt+v` floats the focused pane at the `floats.default` size and keeps your
focus on it, showing floats again if you had hidden them. On a float it does
the opposite: the pane splits the largest tile of the workspace, side by side
when that tile is wide and stacked when it is tall. Popups stay popups.

**Hidden floats in the status line.** The status line's pane blocks list the
workspace's floats after its tiles. While `alt+V` hides floats on your screen,
their blocks stay, drawn dimmed and marked `⊘`, so you can still see what
runs in them.

## Moving and resizing a float

With a float focused, resize mode (`alt+r`, then `h j k l` or the arrows)
resizes the float itself rather than a divider: `l` and `j` grow it by one
cell, `h` and `k` shrink it, and its top-left corner stays put. With the
mouse, drag the title line to move it, or a side or bottom border (or a
bottom corner) to resize it. While a key sequence waits for its next key
(after `alt+w`, or the leader), a drag anywhere inside a float moves it.

A float stays inside the workspace and never gets smaller than its
`min_cols` and `min_rows`. When you let go, the new size and place are saved
for the workspace, in cells, so every screen shows it there. Popups do not
move.

## Floats from the CLI

`venomx pane float` starts a program in a float, usually from a named preset:

```sh
venomx pane float --workspace w0 --argv '["htop"]' --preset user.monitor
venomx pane float --workspace w0 --argv '["htop"]' \
    --width 60% --height 40% --anchor bottom_right --border rounded
```

`pane place` moves a pane between the tiled and floating layers, and
`pane raise` puts a float on top. The default size and the presets live in
your [configuration](configuration.md#floats).

## Popups

A popup appears on one screen only, takes its focus, and closes when its
process exits, when you dismiss it, or when the screen detaches. Unlike a
float, a popup dims everything behind it except the status line, the key line
and toasts: text goes to the faint colour and grounds to the background (with
a transparent theme only the text dims). It has the same moat as a float. `alt+p`
(the [command palette](palette.md)), `alt+d` (the
[launchpad](launchpad.md)), `alt+n` (the
[notification centre](notifications.md#the-notification-centre)) and `alt+,`
([settings](configuration.md#the-settings-popup)) each open one; press the
key again to close it.

A key bind of your own opens one by passing the screen's `{ticket}` to
`pane popup`. An app may also open one of its own, anchored to its pane,
which shows wherever that pane is shown (see
[Apps](apps.md#a-popup-of-its-own)). A desktop can open global popups that
belong to no session (see [Build a desktop](desktops.md#drawers-and-popups)).
