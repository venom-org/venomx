---
title: The command palette
order: 45
section: Use it
---

`alt+p` (`mod+p`) opens the command palette in a popup on your screen: one box
to go to anything and run anything. Pressed again while it is open on that
screen, it closes it. To start an app, use the [launchpad](launchpad.md)
(`alt+d`); opening one of the two closes the other.

It is `venomx palette`, a small program in the venomx binary that uses only
public verbs, so you can bind the key to another one instead.

![The command palette over a workspace, with an action picked and its key and name at the right](img/palette.png)

## What it lists

With nothing typed:

- **On** the pane you opened it from: split, zoom, float, minimize, move,
  copy mode, resize, close. On an empty workspace there is none of this.
- **Go to:** the panes that need attention, the session's
  [minimized panes](layout.md#minimizing-a-pane), its other workspaces, and the
  other sessions.
- **venomx:** a new terminal, workspace or session, the launchpad, the
  notifications, the settings, every key, detach and quit, and bringing back the
  last minimized pane when the workspace has one.

Typing finds the rest: every session, workspace and pane, by name, title,
directory or number (`minimized` finds every minimized pane), and every action, by its title or its name. The part with
the best match comes first. Each action shows the key it is bound to in your
config, so the palette also teaches the keys.

The right side says what the picked row is: what an action does and is named,
where a pane runs, which panes a workspace has. Under 96 columns the palette
shows one side at a time.

venomx's verbs (`pane.kill --pane p3`) and actions that take arguments are not
in it: type those at the [command prompt](keys.md) (`alt+;`) or in the
launchpad's [command mode](launchpad.md#commands).

## Keys

| Key | Does |
|---|---|
| typing | filters the list |
| `up` `down`, `ctrl+p` `ctrl+n`, `ctrl+k` `ctrl+j` | pick a row |
| `enter` | go there (a minimized pane comes back), or run it on the pane you came from |
| `tab`, `ctrl+l` | go to the right side, for what else can be done with a place |
| `ctrl+h`, `esc` | back to the list |
| `esc` | close the palette |

On the right side a workspace takes the pane you came from ("Move … here"), and
a session, workspace or pane can be closed. "Move to a workspace…" and "Bring a
workspace here…" ask for the workspace in the same box, by number or name.

Closing a pane or a workspace asks first, and only `y` closes it. An action that
cannot be sent keeps the palette open with the reason.

## The bind

The built-in bind is a `pane.popup` with the `venomx.palette` float preset
(120x26 cells, one row below the top) and only the grants the palette needs:

```json
"root": {
  "mod+p": { "do": "pane.popup", "args": {
    "preset": "venomx.palette", "argv": ["venomx", "palette", "--near={pane?}"],
    "grants": [{ "right": "read", "scope": "server:root" }, { "right": "read", "scope": "keys:root" },
      { "right": "write", "scope": "self" }, { "right": "write", "scope": "screen:{popup_screen}" },
      { "right": "write", "scope": "session:{popup_session}" }] } }
}
```

- `read` on `server:root`: list every session, workspace and pane.
- `read` on `keys:root`: the keys as you have bound them.
- `write` on `self` and on its screen: move that screen, and run an action
  there.
- `write` on its session: close what is in it, and move its other screens along
  when you go to another session. Things in other sessions can be gone to, not
  closed.

Bind `mod+p` to `false` to drop it.
