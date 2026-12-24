---
title: Sessions and workspaces
description: Numbered workspaces of tiled panes, grouped in named sessions, and how to move between them.
order: 30
section: Use it
---

A **session** is a named set of workspaces, one per project or task. A
**workspace** is a tree of tiled panes with a number in its session, plus a
layer of [floats](floats.md). A screen shows one workspace at a time, and the
session outlives every screen: detach, and it keeps running in the server.

`venomx` with no arguments makes a session named after the current
directory, tagged `root` with it, so the session list shows where it
started. A pane started in a session without a directory of its own (a
shell in an empty workspace, a new workspace, a drawer) starts in the
directory its `root` tag names; with no `root` tag, or one that is not an
existing directory, it starts in the server's working directory. From the
shell, `venomx new` makes others (see
[Getting started](getting-started.md#detach-and-come-back)); from the
keyboard, `alt+s` does.

## Workspaces

| Key | Does |
|---|---|
| `alt+1`-`9` | Go to workspace n; an unused number starts it empty |
| `` alt+` `` | Back to the workspace this screen showed before |
| `alt+shift+1`-`9` | Move the focused pane to workspace n (see [below](#moving-a-pane-to-a-workspace)) |
| `alt+w w` | Pick a workspace from a list |
| `alt+w r` | Rename this workspace (`enter` renames, `esc` cancels) |
| `alt+w n` | A new workspace |
| `alt+w x` | Close this workspace |

In the picker, `1`-`9` go to a workspace, `ctrl+r` renames the selected one
and `ctrl+x` twice closes it. The status line lists the session's
workspaces; a click on one shows it on this screen.

With more than one screen, a workspace is on one screen at a time: asking
for one another screen shows swaps the two, unless `screens.same_workspace`
is `"mirror"`. `alt+w s` exchanges workspaces with the next screen and
`alt+w 1`-`9` brings workspace n to this one. See
[Screens](screens.md#one-workspace-one-screen).

### Moving a pane to a workspace

`alt+shift+1`-`9` (`pane-to-workspace`) moves the focused pane to that
workspace (an unused number starts it). By default the screen stays where it
is. With `screens.follow_move` set to `true` in the config (it applies at
once on reload), the screen follows the pane: once the move succeeds it shows
that workspace with the moved pane focused, as `alt+<n>` would, so a
workspace another screen shows swaps or mirrors by `screens.same_workspace`.
`args.follow` (`true` or `false`) on one bind overrides the config for that
bind, so some move keys can show the workspace and others stay. This one
moves the pane to workspace 1 and shows it:

```json
"keys": {
  "root": {
    "mod+shift+1": { "do": "pane-to-workspace", "label": "move and show", "args": { "workspace": 1, "follow": true } }
  }
}
```

No default key moves and shows: `alt+shift+1`-`9` stay put unless the
config follows, and a bind or two with `args.follow` covers the other way.

Only moves this screen starts follow. A pane moved by another screen, the
CLI or a program never moves a screen, and `pane-to-next-screen` /
`pane-to-prev-screen` (`alt+<` / `alt+>`) keep focus where it is.

At the command prompt, `:pane-to-workspace 3` moves the focused pane to
workspace 3 (`--follow` or `--follow=false` in place of `args.follow`).

## Sessions

| Key | Does |
|---|---|
| `alt+s s` | Pick a session from a list |
| `alt+s n` | A new session with a shell; this screen switches to it |
| `alt+s N` | A new session, after asking for its name and directory |
| `alt+s r` | Rename this session |
| `alt+s x` | Close this session (one with panes asks first: `y` closes, `esc` keeps) |
| `alt+s d`, `alt+D` | Detach this screen |

The picker lists each session's name, its `kind` and `root` tags (the
directory it started in) and its attention. A long name keeps up to 32
cells; in a narrow box the directory is cut first.

In the picker, `enter` switches every screen of this session to the picked
one, and `alt+enter` this screen only. `ctrl+r` renames the selected session,
`ctrl+x` closes it and `ctrl+n` makes a new one. See
[Switching session](screens.md#switching-session) for how the other screens
follow.

A click on the session name at the left of the status line opens the same
list under it, with the other sessions only: click one to switch to it. See
[Status line](status-line.md#switching-session-from-the-top-line).

`alt+s N` opens a box with two lines: the session's name, and the working
directory of its shell. The directory starts as the focused pane's, and `~`
starts at your home. `tab` (or `up` / `down`) moves between the two lines,
`enter` makes the session and switches this screen to it, `esc` cancels. A
directory that is not absolute is refused in the box. One the server cannot
enter is refused too, and no session is made. The session is tagged `root`
with the directory, as the launchpad's
[folder sessions](launchpad.md#folders) are. An empty name or directory keeps
the `alt+s n` defaults.

Typing a directory that starts with `/` or `~` lists the directories that
complete it under the line, from the second key you type on it: type `~/`
to see your home's. While the list is
open, `up` / `down` (or `ctrl+p` / `ctrl+n`) pick one and `tab` takes it,
or first fills in what all of them start with. A taken directory ends in `/`
and lists its own directories, so `tab` steps down the tree. `esc` closes the
list and a second `esc` the box; with the list closed, `tab` moves between the
lines again. `enter` makes the session with the line as typed, list open or
not.

Sessions share one server. To keep some apart, with their own config if you
like, run [several servers](daemon.md#several-servers).

A session can also be made for you when the server starts: see
[Autostart](configuration.md#autostart).

## Panes that need you

`alt+a` jumps to the next pane that needs attention, in any session and
workspace, most urgent first, switching session when it has to. A pane asks
for you with a bell, or when its program or an agent marks it with
`venomx pane attention`. The status line marks those panes with `▲`; see
[Attention](status-line.md#attention).
