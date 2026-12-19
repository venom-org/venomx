---
title: Copy, scroll and paste
description: Scroll a pane's history, select and copy with vi keys or the mouse, and paste.
order: 80
section: Use it
---

Every pane keeps its history in the server. Scrolling it, selecting and
copying are this screen's own: another screen on the same pane keeps its live
view, and nothing you do here reaches the pane's program.

## Scrolling

| Input | Does |
|---|---|
| `alt+page_up` / `alt+page_down` | Scroll the focused pane a page |
| Mouse wheel | Scroll the pane under the pointer |
| `alt+y` | [Copy mode](#copy-mode): move through the history with vi keys |

Typing returns a scrolled pane to its live screen and drops the selection.
`ctrl` or `shift` pressed alone does neither.

## Copy mode

`alt+y` starts copy mode on the focused pane: a block cursor you move over the
pane's screen and history with vi keys, to select text and copy it with OSC
52. The status line shows `COPY`, the right of the pane's top border shows
where the cursor is (`line n of m · p% · following off`, and `match i of n`
after a search), and the view scrolls to keep the cursor on screen. The
selection is drawn on the theme's `selection` role, search matches on its
`yellow` hue.

| Keys | What they do |
|---|---|
| `h j k l`, arrows | Move by a cell or a row |
| `w b e`, `W B E` | Next word, previous word, end of word (`W B E`: words split by blanks only) |
| `0` / `^` / `$`, `home` / `end` | Start of the row, first character, last character |
| `gg` / `G` | Oldest row of the history / the last row; `5G` goes to row 5 |
| `H` / `M` / `L` | Top, middle, bottom of the view |
| `ctrl+u` / `ctrl+d`, `ctrl+b` / `ctrl+f`, `pgup` / `pgdn` | Half a page, a page |
| `{` / `}` | Previous / next command (OSC 133 prompt marks) |
| `/` / `?`, then text and `enter` | Search forward / backward through the history, wrapping around |
| `n` / `N` | Repeat the search the same / the other way |
| `v` / `V` | Start or stop a character / line selection |
| `o` | Jump to the other end of the selection |
| `y`, `enter` | Copy the selection and leave; `y` with nothing selected copies the row |
| `Y` | Copy the cursor's row and leave |
| `esc` | Drop the selection; a second `esc` leaves |
| `q`, `ctrl+c` | Leave without copying |

The search line takes the pane's last row while you type it (the key line
folds meanwhile), with `match i of n` at its right (`backspace`, `ctrl+u` to
clear, `esc` to cancel). Search is plain text with smart case: lowercase
matches either case, and an uppercase letter makes it exact. The cursor lands
on the start of the match, so `v` and a motion select from there, and the
matches in view stay highlighted. `enter` on an empty line searches for the
last text again.

A number before a motion repeats it (`5j`, `3w`). A mouse selection replaces
the keyboard one. Leaving returns the pane to its live screen.

`{` and `}` need a shell that marks its prompts; see
[Shell integration](getting-started.md#shell-integration).

## The mouse

- A left drag selects text and copies it with OSC 52, so it reaches your
  system clipboard if your terminal allows OSC 52.
- `ctrl+shift+c` copies the selection again, as your terminal's own copy key
  would; it does not reach the pane. With no selection it does reach it.
- If the program in the pane asks for mouse events (vim, htop), they go to it,
  with coordinates relative to the pane. Hold `shift` at the start of a
  gesture to scroll or select locally anyway.
- A left click on a status line segment runs that segment's click action, if
  it has one.
- Drag a float by its title line to move it, or by a border to resize it; see
  [Floats and popups](floats.md#moving-and-resizing-a-float). Drag a drawer's
  inner frame line to resize it; see [Drawers](drawers.md#width).

## Paste

The screen turns on bracketed paste in your terminal. A paste skips the key
bindings and goes to the pane where it started, wrapped in bracketed-paste
markers only if that pane asked for them.

While one of the screen's own input lines is open (the `:` command prompt,
a picker's filter, the rename box or the new-session box), the paste goes
into that line instead, as text: line breaks and tabs become spaces, so a
paste never runs or submits anything, control characters are dropped, and
the line keeps its length limit.

For your terminal's own scrollback and selection on one pane, attach to it
raw; see [Raw attach](keys.md#raw-attach).
