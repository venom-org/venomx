---
title: Panes and layout
description: Open, split, move, resize and zoom tiled panes, and set the gaps and frames around them.
order: 25
section: Use it
---

The panes of a workspace are **tiles**: they share the screen and never
overlap. Opening one makes room by splitting another, and closing one gives
its space back. [Floats](floats.md) lie above the tiles and
[drawers](drawers.md) at the screen's edges.

## Opening and closing

| Key | Does |
|---|---|
| `alt+t` | A new shell at the end of the tiling, far right |
| `alt+\` | A new shell to the right of the focused pane |
| `alt+-` | A new shell below the focused pane |
| `alt+d` | Start an app beside the focused pane, from the [launchpad](launchpad.md) |
| `alt+q` | Close the focused pane |

A new shell starts in the directory of the focused pane's program. After
`alt+q` the focus goes to the pane before the closed one.

## Moving around

| Key | Does |
|---|---|
| `alt+h j k l`, `alt+arrows` | Focus the pane in that direction |
| `alt+H J K L`, `alt+shift+arrows` | Swap the focused pane with its neighbour |
| `alt+shift+1`-`9` | Move the pane to [another workspace](sessions.md#moving-a-pane-to-a-workspace) |
| `alt+m` / `alt+M` | [Minimize the pane](#minimizing-a-pane) / bring back the last minimized one |
| `alt+z` | Zoom the pane to the whole workspace, on this screen only; again to go back |

Focus and zoom are your screen's own. The tiles and their sizes are the
workspace's, the same for every screen that shows it.

## Resizing

`alt+r` starts resize mode and `esc` ends it. Each pane shows its size
meanwhile.

| Key | Does |
|---|---|
| `h l`, `←` `→` | Narrower / wider |
| `j k`, `↓` `↑` | Taller / shorter |
| `H L J K` | The same by five cells |
| `=` | Give every split equal shares |
| `f` | Turn the pane's split between side by side and stacked |
| `g` | Turn the gaps off or on |
| `tab` | The next pane |

With the mouse, drag the gap between two tiles, or the line between them
when there is no gap.

## Gaps

Every tile is a framed box, with empty space between the boxes and around
them. `alt+r` then `g` turns the gaps off and on, for every screen, and so do
"Gaps on or off" in the [command palette](palette.md) and the `toggle-gaps`
action on a key of your own:

```json
"keys": { "root": { "mod+g": "toggle-gaps" } }
```

The choice is written to your config file, so it survives a restart.

With the gaps off, panes lie edge to edge under one title row, as in tmux
with pane titles on top. A single line parts neighbours, a pane's title is on
the line above it, and nothing is drawn at the screen's edges.

![The same workspace with the gaps off: panes edge to edge, parted by single lines](img/gaps-off.png)

The sizes are in the [config](configuration.md) or the settings popup
(`alt+,`, under *appearance*):

```json
"layout": {
  "frames": "thin",
  "gaps": {
    "enabled": true,
    "inner": { "rows": 1, "cols": 2 },
    "outer": { "rows": 1, "cols": 2 }
  }
}
```

- `inner` is the gap between two neighbouring frames: `rows` between stacked
  tiles, `cols` between tiles side by side. At 0, the two frames share one
  line.
- `outer` is the gap between the frames and the edges of the workspace area.
- Each value is 0 to 16 cells. A cell is about twice as tall as wide, so 1
  row by 2 columns looks even.
- `enabled` set to `false` keeps the sizes for when you turn the gaps on
  again.

A change applies at once and resizes the panes. A pane's size is the inside
of its frame, so gaps and frames cost the programs in the panes some room:
the defaults take 3 columns off every side-by-side split and 2 rows off every
stacked one, and 6 columns and 3 rows off the workspace.

### On a narrow screen

While the gaps are on, a screen narrower than 100 columns folds them to 0,
whatever their sizes. Neighbouring frames share their lines, the outer frame
sits at the edge of the screen, and the status line and key line span its
full width. This is per screen: a wider screen on the same workspace keeps its
gaps, and the split ratios stay the same. Floats, popups and toasts keep their
margin.

`pane resize` counts the configured gaps between the panes it moves, folded
or not (none while they are off).

## Frames

`layout.frames` is `"thin"` (the default) or `"lines"`. The focused frame is in
the signal colour in both.

- **`thin`** is a fine line on the outer edge of the frame's cells, so the
  space around a frame looks as wide as its gap. Its corners (`🭽 🭾 🭼 🭿`) come
  from Unicode's Symbols for Legacy Computing, which most current terminals
  draw themselves (ghostty, kitty, WezTerm, foot, iTerm2). If yours shows
  boxes, use `"lines"`.
- **`lines`** draws box-drawing lines through the middle of the cells, heavy
  on the focused frame.

Frames that share a line (an inner gap of 0, or a narrow screen) are always
drawn with lines. On the Linux console and in a non-UTF-8 locale the frames
are ASCII (`+`, `-`, `|`). With the gaps off there are no frames, so `frames`
does not apply. What a frame's title says is in
[Status line](status-line.md#pane-borders).

## Minimizing a pane

`alt+m` minimizes the focused pane, a tile or a float: it leaves the layout and
keeps running, for every screen. With the mouse, click an open pane in the
status line, focused or not. The [status line](status-line.md#minimized-panes)
lists it after the open panes, as `▁ ○ title`, and turns it to the warning colour
while it needs you. To bring it back where it was, with the focus on it:

| What you do | What comes back |
|---|---|
| `alt+M` | The pane of this workspace you minimized last; again, the one before it |
| Click it in the status line | That pane |
| `alt+p`, then pick it | That pane, from any workspace or session |
| `alt+a` | It, when it is the next pane that needs attention |

Popups and drawers do not minimize: they have their own keys to hide them.

From the CLI, and in the API, a minimized pane is **stashed**. `pane open` can
start one that way:

```sh
venomx pane open --stashed=true --argv '["make"]'
venomx pane stash --pane p2
venomx pane show --pane p2
```

The launchpad's `ctrl+g` starts an app minimized, and the
[`stash-toggle` action](keys.md#actions-by-tag) hides or shows panes by their
tags with one key.

## From the CLI

```sh
venomx pane split --pane p0 --axis cols --argv '["htop"]'   # right of p0; rows: below
venomx pane flip --pane p0
venomx workspace even --workspace w0
```

`venomx workspace apply` builds a whole workspace from a split tree in one
call: see [Agents](agents.md#a-session-for-an-agent). To have one ready when
the server starts, use [autostart](configuration.md#autostart).
