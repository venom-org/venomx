---
title: Screens
order: 70
section: Use it
---

A screen is one attached terminal, usually full-screen on one monitor. Every
screen has a name:

- `venomx attach --name left` names it `left`;
- else the `VENOMX_SCREEN` environment variable names it;
- else it gets the lowest number no attached screen uses: `1`, `2`, ...

So two plain attaches are `1` and `2`, and never collide.

```sh
venomx screen list --json
```

lists the attached screens: id (`scr0`), name, session, workspace, terminal
size, the focused pane (`pane`) and whether the host terminal has focus
(`host_focused`, from the terminal's focus reports). `screen.focus_changed`
(`screen`, `session`, `workspace`, `pane`, `host_focused`) reports a change
of either, once per move rather than per key, and `pane list` marks a pane
with the screens focused on it (`focused_by`). `zoom` is the pane the screen
zooms, if any; `screen.zoom_changed` (`screen`, `session`, `workspace`,
`pane`) reports zooming and unzooming. `map` is the key map the screen is
in (`resize`, `lock`, the leader's `main`, ...), if any; `screen.map_changed`
(`screen`, `session`, `workspace`, `map`) reports entering and leaving one. A pane has focus while a
screen focuses it and that screen's host terminal has focus; a program in it
that turned on focus reports (mode 1004) hears `CSI I` and `CSI O` as that
changes. `pane open` without a pane of its own opens on the screen whose host
terminal has focus.

Each screen draws every tile of its workspace as its own framed box, with
gaps between the boxes and around them ([`layout.gaps`](configuration.md)),
in thin lines on the boxes' outer edges or in box-drawing lines
([`layout.frames`](configuration.md)). `alt+r` then `g` turns the gaps off and
on; while they are off the panes lie edge to edge, with no boxes.
A pane's size is the inside of its frame. Under 100 columns the gaps fold and
neighbouring boxes share their lines.

## Putting a workspace on a screen

The server decides what each screen shows. Put a workspace of its session on
a screen, by id or name:

```sh
venomx screen show --screen 2 --workspace w3
```

The workspace is an id or a number: a number nobody uses makes an empty
workspace (`--workspace 7`). The terminal switches in place, with no
reconnect, and `screen.workspace_changed` (`screen`, `session`, `workspace`)
reports it. A screen's own workspace keys go the same way. A key bind can do
it for the screen that pressed it, through its ticket (here in `keys.root`):

```json
"mod+3": { "do": "screen.show", "args": { "ticket": "{ticket}", "workspace": "w3" } }
```

and a program in a pane can move every screen viewing it with
`--from-pane $VENOMX_PANE` (with isolation on, only with write on those
screens, which an app's own grants do not give). The workspace must be in the screen's session:
`screen switch` changes session. The status line marks a workspace another
screen shows with `⧉`.

A desktop can also move a screen to a pane, switching session and workspace as
needed, with no keypress: `venomx screen focus --screen left --pane p4`. Each
of `screen show`, `screen focus` and `screen switch` takes exactly one of
`--screen`, `--ticket` or `--from-pane`; `--screen` needs write on that screen.

## One workspace, one screen

A workspace is on one screen of its session at a time. A screen that asks for
a workspace another screen of the session shows swaps with it: the other
screen takes the workspace this one leaves. That holds however the screen
gets there: a workspace key, `screen show`, focusing a pane there or a
notification's open action. With `--from-pane` and several screens viewing the
pane, one gets the workspace: one that shows it already, else the one whose
host terminal has focus, else the latest active. Screens of other sessions
never move.

To have two screens show the same workspace instead (each pane then takes
the size of the screen that typed last), set

```json
"screens": { "same_workspace": "mirror" }
```

A screen draws a pane larger than its rectangle cropped around the cursor,
and a smaller one letterboxed. An empty session or workspace, and a pane the
screen may not read, show as a state instead of disappearing.

## Pinning workspaces to screens

Config can pin workspaces to screens, by screen name, as
`workspace = 1, monitor:DP-1` does on Hyprland:

```json
"screens": {
  "pins": {
    "left": { "workspaces": ["1", "2", "3"], "default": "1" },
    "right": { "workspaces": ["4", "5"], "default": "4" }
  }
}
```

A pinned workspace is shown only on its screen. Asking for workspace 4 on
`left` (a workspace key, `screen show`, `workspace-here`, `screen focus` on
one of its panes, opening a notification about one, or focusing such a
pane from `left`) puts it on `right`
instead, and `left` stays where it is. A swap never hands a pinned
workspace to another screen: when `left` leaves workspace 1 for the one
`right` shows, `right` goes to a workspace nobody shows (its own
`default`, else the lowest-numbered one not pinned elsewhere, else a new
empty one). A screen with a `default` starts on it when it attaches (made
empty if missing, unless another screen shows it), and when it switches
to a session it has not shown before; in one it has, it returns to the
workspace it showed there last. Other screens never start on a workspace
pinned to another screen. A pin holds only while its screen is attached
to the session: with `right` gone, workspace 4 goes wherever it is asked. `config check` refuses a
workspace pinned twice, a workspace that is not a number, and a default
outside its screen's list.

`pane open --screen right` opens on the workspace `right` shows, and a
placement rule can do the same with `"screen": "right"` (see
[Placement rules](configuration.md#placement-rules)). Both are ignored when
that screen is not attached to the session.

Autostart cannot name a screen: it runs when the server starts, before any
screen attaches. Pin the workspace's number instead: `autostart.sessions`
gives each workspace the lowest free number, in order (1, 2, ... in a new
session), so a pin, with `default` if the screen should start there, puts
it on its screen once that screen attaches.

## One person, several screens

The screens are one person's, so what is meant for that person appears
once, on one screen:

- a toast, and the notification forwarded to the host terminal;
- the command palette (`mod+p`), the launchpad (`mod+d`), the notification centre (`mod+n`) and any popup a
  key opens;
- a session drawer a desktop opens without naming a screen.

The screen is the one whose key opened it (or whose screen posted the
notification), else the one whose host terminal has focus, else the most
recently active. `notify.posted` names it in `toast_screen`. A desktop picks
the screen for a drawer itself with `--screen`:

```sh
venomx drawer toggle --session s0 --slot left --screen right
```

Read marks and do-not-disturb are shared by every screen; the status line is
per screen.

## Moving across screens

The screens of a session have an order: the names in `screens.order` first,
in that order, then the rest in attach order. `screen list` lists them in it.

```json
"screens": { "order": ["left", "right"] }
```

Four actions use it, in a key bind or at the `:` prompt. Their default
keys, in `keys.root`:

```json
"mod+>": { "do": "pane-to-next-screen" },
"mod+<": { "do": "pane-to-prev-screen" },
"mod+w s": { "do": "swap-screens" },
"mod+w 3": { "do": "workspace-here", "args": { "workspace": 3 } }
```

- `pane-to-next-screen` / `pane-to-prev-screen` move the focused pane to the
  workspace the next / previous screen shows (`pane.move`), placed there as
  a new pane would be. Focus stays on this screen.
- `swap-screens` exchanges this screen's workspace with the next screen's.
- `workspace-here` brings the workspace with that number to this screen
  (`screen.show`); a screen that showed it takes this one's.

Next and previous wrap around. With one screen they do nothing and the key
line says so.

venomx cannot give another host terminal the keyboard focus: moving
between monitors is the host desktop's job.

## Switching session

The screens of a session switch session together. The session picker's
`enter`, `session-next` / `session-prev` and a click on a session in the
list under the status line's session name move every screen of the session to the other one. Each
reconnects there and shows the workspace its name showed there last (unless
another screen shows it), else one no screen shows, as a new screen would.
To move only the screen you are on, press `alt+enter` in the picker, or bind
`session-next-here` / `session-prev-here`.

From a script, `screen switch --screen 2 --session s1` moves one screen and
`--all` every screen of its session:

```sh
venomx screen switch --screen left --session s1 --all
```

With `--workspace <id>` instead of `--session`, the screen lands on that
workspace of the other session, an empty one too; with `--all` the others go
as before.

## Joining the session

Plain `venomx` in another terminal joins the running session as another
screen; `venomx new` makes a new session instead. Which session a screen
joins, first match wins:

1. `--session` (with `venomx attach`): a session ID, or the name of exactly
   one session (`venomx attach --session work`);
2. the session its name showed last, if it is still there (see below);
3. the session a screen of yours attached to last;
4. the newest session.

The session of step 3 is kept in a `last-session-<key>.json` file in
`$XDG_STATE_HOME/venomx/` (else `~/.local/state/venomx/`), one for each
[server](daemon.md#several-servers); `venomx doctor` warns when the file is
from an earlier run of the server or names a removed session.

With no session at all (or no server), plain `venomx` makes one, starting
the server if needed; `venomx attach` fails instead. Both need a
terminal on stdin and stdout, and fail with `unsupported.terminal` (exit 10)
without one.

A screen starts on a workspace no other screen of the session shows: the one
its name showed there last, else the lowest-numbered one, else a new empty
workspace with the lowest free number. The server picks it, so two screens
that join at once never start on the same one. It draws that workspace
first, never another one before it. A workspace key goes anywhere else.

## A name remembers where it was

The server remembers, per name, the session the screen showed last and the
workspace it showed in each session. Attaching again with the same name
starts there:

- without `--session`, in the session it showed last, on the workspace it
  showed there;
- with `--session`, on the workspace it showed last in that session.

The memory is kept in a file in `$XDG_STATE_HOME/venomx/` (else
`~/.local/state/venomx/`), so it holds across server restarts when the
session comes back by [recovery](daemon.md): sessions are matched by name,
workspaces by number. Numbered names keep their memory too.

## Taking a name over

A name another attached terminal has is refused. When that terminal is gone
for good (closed without detaching, or on a machine you left), take the name
over:

```sh
venomx attach --name left --take
```

The other terminal detaches and says so: `[venomx: screen left was taken
over by another terminal; detached from <session>]`. A terminal whose connection already closed
holds no name.

Verbs that name a screen, such as `theme get --screen`, take its id or its
name.
