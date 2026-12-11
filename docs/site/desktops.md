---
title: Build a desktop on venomx
description: What a desktop is, the rights it needs, and a whole one in 140 lines of shell.
order: 13
---

A desktop is a program that arranges apps: it makes sessions and their
layouts, fills the drawers, opens global popups, adds keys and placement
rules, and reacts to what happens. venomx has no desktop code of its own to
replace. A desktop is an ordinary program on the same public verbs as every
other client, so you can write one in any language, shell included.
`examples/minidesk.sh` in the venomx repository is a complete one in about
140 lines of POSIX sh: see the [walk-through](#walk-through-examplesminidesksh).

## Roles

| Role | What it is | Talks to venomx with |
|---|---|---|
| **server** | The venomx server (`venomx serve`). It owns every pane, session and workspace, and checks every call. | |
| **screen** | One attached terminal (`venomx attach`): it draws a session and turns your keys into actions. | the owner's rights |
| **app** | A program in a pane. It speaks the terminal, and may name itself, hint its keys and post notifications about its own pane: see [Apps in venomx](apps.md). | its pane's token |
| **desktop** | A trusted program that arranges apps and screens. It usually runs outside any pane, started by `autostart`. | a token you issue it |

An app never arranges itself, and a desktop is not an app with more rights:
it is a principal of its own, with a namespace of its own for the keys,
rules and presets it adds.

## The rights a desktop needs

With `grants.isolation` off (the default) every process of yours may do
everything a desktop does, and a namespace is only a name. The rest of this
section matters once you turn isolation on: see
[Isolation](isolation.md#what-only-a-desktop-may-do) for the table of calls
only a desktop may make.

A desktop needs:

- `read` on `*`: list sessions and panes, follow their events;
- `write` on `server:root`: post notifications, change sessions and
  screens; it includes the narrower resources below;
- `spawn` on `server:root`: make sessions and workspaces, open panes,
  drawers and global popups;
- or, for a desktop that only adds keys, a status segment, placement
  rules, float presets or global popups, just those: `write` on `keys:root`
  (`keys register`), `write` on `status:root` (`status set` and `status
  rule set` with the `server` scope), `write` on `rules:root` (`rule set`),
  `write` on `popup:global` (`floats register`) and `spawn` on it (`pane
  popup --scope global`). They give no right on any session or pane;
- a **namespace** of its own (`minidesk`): its key registration name, its
  rule ids (`minidesk.htop`) and its float presets must be in it.

A desktop that `autostart` starts gets them from its config entry:

```json
"autostart": {
  "exec": [
    { "argv": ["sh", "/path/to/examples/minidesk.sh"], "namespace": "minidesk",
      "grants": [
        { "right": "read", "scope": "*" },
        { "right": "write", "scope": "server:root" },
        { "right": "spawn", "scope": "server:root" }
      ] }
  ]
}
```

With isolation off, run it by hand as it is: `sh examples/minidesk.sh`. With
isolation on, issue it a token as the owner and pass it on:

```sh
VENOMX_TOKEN=$(VENOMX_TOKEN=@owner venomx grant issue --namespace minidesk \
  --grants '[{"right":"read","scope":"*"},{"right":"write","scope":"server:root"},{"right":"spawn","scope":"server:root"}]' \
  --ttl 86400 --json | sed -n 's/.*"token":"\([^"]*\)".*/\1/p') sh examples/minidesk.sh
```

With isolation on, a desktop cannot run in a pane you open with your keys:
such a pane's namespace is `venomx`, which may never register keys or
presets, whatever its grants. The panes a desktop opens inherit its namespace and, unless it
passes `grants`, a copy of its rights.

## Sessions and layouts

```sh
venomx session create --name desk --on-empty keep --json
venomx session tag --session s0 --set '[{"key":"signal","value":"cyan"}]'
venomx workspace apply --session s0 --name main \
  --tree '{"axis":"cols","children":[{"argv":["zsh"]},{"argv":["zsh"]}]}'
```

`workspace apply` builds a whole split tree in one call; each leaf is a
program, with its own `cwd`, `env`, `tags`, `on_exit` and `restore`. The
`signal` tag paints the session's chrome (the session block, the focused
border) in a role, a hue or `#rrggbb` (see [Themes](themes.md)): a desktop
marks its sessions with it, never by changing the theme. `pane open` adds a
pane later and lets the server place it.

Look before you make: the server may already hold the session from a
restore, or from the desktop's last run. `session list --json` answers.

## Drawers and popups

**Drawers** are a session's left and right slots, beside the tiled area on
every screen of the session (over it below 100 columns). `drawer set` puts a
program in one, `drawer toggle` opens or closes it on one screen, `drawer
clear` empties it. On a screen, `alt+e h` and `alt+e l` toggle the left and
right drawer (an empty slot gets a shell; see [Keys](keys.md#default-keys)):

```sh
venomx drawer set --session s0 --slot left --width 24 --argv '["sh","/path/panes.sh"]'
venomx drawer toggle --session s0 --slot left --ticket <ticket>
```

A drawer has no border or title row. Its inner edge is one cell in the
status bar's colour, in the signal while the drawer has focus, so it never
reads as a split between tiles. Its name is in the top line instead: `◧ name`
at the left end for the left drawer, `name ◨` at the right end for the right
one (see [Status line](status-line.md)). They stay there on every workspace,
as the drawers do, and a click on one opens or closes that drawer.

A drawer set without `--width` takes `floats.drawers.left_width` or
`right_width` from your [config](configuration.md#floats) (30% of the
screen's width by default). Drag its edge, or use resize mode, to change it
(see [Keys](keys.md#resize-mode)); `drawer resize` does the
same from a script:

```sh
venomx drawer resize --session s0 --slot left --width 40%
```

**Popups** are floats over a screen. A popup opened with a screen's ticket
shows on that screen and closes when its program exits; while it runs, the
panes it opens belong to that screen and outlive it (see
[The launchpad](launchpad.md#the-bind)). With `--scope global` a popup belongs
to no session: every screen can show or hide it (`popup toggle`), and it
runs while hidden. A menu that opens apps should be a screen popup; a
long-lived tool you summon from anywhere, a global one.

`floats register --name minidesk.menu --width 40 --height 14 --bind daemon`
adds a named float size in the desktop's namespace, for `--preset
minidesk.menu`; your `floats.presets` win field by field.

## Keys and groups

`keys register` adds binds under the desktop's namespace. A label with a
`section` names a level and gives it a column in the which-key menu:

```sh
venomx keys register --name minidesk --bind daemon \
  --labels '[{"map":"root","keys":"mod+m","label":"minidesk","section":"desktop"}]' \
  --binds '[{"map":"root","keys":"mod+m t","label":"shell","emit":true}]'
```

A bind runs an action (`do`), a program (`exec`) or, best for a desktop,
nothing on the screen: with `emit` the server sends a `keys.invoked` event
(`name`, `keys`, `pane`, `workspace`, `session`, `ticket`) that the desktop
reads from `venomx events --json`. Only the registrant sees the `ticket`: a
single-use pass, valid 10 seconds, for the screen that pressed the key. With
it the desktop opens a popup on that screen (`pane popup --ticket`), opens a
drawer there (`drawer toggle --ticket`), moves it (`screen focus --ticket`)
or opens a pane that belongs to it (`pane open --ticket`).

Registering or removing binds sends a `keys.changed` event, and every
attached screen reloads its keys on it, so a new bind works at once.

`--bind connection` (the default) drops the binds when the registering
connection closes, which for a CLI call is at once: a desktop driven from
the shell uses `--bind daemon`. Its binds then go when its token is revoked,
which for an `autostart` program is when it exits. With isolation off it
has no token, so it unregisters them itself on the way out. Your own config binds
always win over a desktop's for the same key; `keys list` shows which is
active. See [Keys of other programs](keys.md#keys-of-other-programs).

## Rules

A placement rule decides how a matching app opens: as a float, stashed, in
a named workspace, with extra tags. Yours live in the config's
`rules` (see [Placement rules](configuration.md#placement-rules)); a
desktop adds its own at runtime:

```sh
venomx rule set --id minidesk.htop --when '{"app":"htop"}' --layer float
venomx rule list --json
venomx rule clear --id minidesk.htop
```

A desktop's rules are matched after yours, so yours win field by field.
They last as long as the server and come back with a checkpoint;
`rule.changed` and `rule.cleared` events report them.

## Events

`venomx events --json` streams one JSON object per line. It starts with a
`state.snapshot` of everything the caller may read, then follows changes;
`--types` narrows it:

```sh
venomx events --json --types '["keys.invoked","pane.exited"]'
```

`pane.created`, `pane.exited` (`exit_code`, none after a signal),
`pane.removed`, `pane.tags_changed`, `session.created`, `workspace.created`
and `keys.invoked` cover most of what a desktop reacts to. `venomx protocol
get --json` lists every event and verb the server has.

## Autostart

`autostart.exec` entries start once per server start, after the socket
listens and after an automatic restore, as plain processes with no terminal
(see [Autostart](configuration.md#autostart)). The program's output goes to
the server's log, it gets `VENOMX_SOCKET`, and with isolation on a token
for the entry's grants and namespace that lives exactly as long as the
program. It is not restarted when it exits; `venomx doctor` shows what
became of each entry. The server stops it when the server stops.

## Restore

A checkpoint keeps sessions, their tags, workspaces and layouts, and runtime
rules. A restore brings panes back as exited archives, except those opened
with `restore=relaunch`: they start again in their place, with their argv,
cwd and tags, and the values of the variables named in `restore_env`:

```sh
venomx pane open --session s0 --argv '["npm","run","dev"]' --restore relaunch \
  --env '[{"name":"PORT","value":"3000"}]' --restore-env '["PORT"]'
```

Drawers and global popups opened with `restore=relaunch` come back in their
slot. Grants, registered keys and float presets are not saved: they
belong to the running program. So a desktop should be safe to start again
on a server that already holds its work: look for its session, set its
drawers, keys and rules again (each replaces the old one), and change
nothing else. See
[Server lifetime and recovery](daemon.md).

## Walk-through: examples/minidesk.sh

Add the `autostart` entry above, with the path to the script, and start the
server. The script, from the top:

1. **Its own parts.** One file is three programs: the desktop, the drawer's
   pane list (`minidesk.sh drawer <session>`) and the app menu
   (`minidesk.sh menu <pane>`). It reads replies with `sed`, which is
   enough for these flat fields.
2. **The session.** When `session list` has no session named `desk`, it
   makes one, tags it `signal=cyan`, and fills it with two shells side by
   side (`workspace apply`, each leaf `restore=relaunch`). After a restore
   it finds the session and leaves it as it is.
3. **The drawer.** `drawer set` puts the pane list in the left slot. The
   list draws `pane list --session` and redraws on every `pane.*` event it
   follows.
4. **The keys.** `keys register --bind daemon` adds the level `alt+m`
   (labelled `minidesk`, in its own column of the which-key menu) with
   three emit binds: `t` a shell, `d` the drawer, `p` the app menu.
5. **The rule.** `rule set --id minidesk.htop` makes htop open as a float,
   however it is opened, unless your own rules say otherwise.
6. **The loop.** It follows `events --json --types
   '["keys.invoked","pane.exited"]'`:
   - on its own `keys.invoked`, it opens a shell beside the pane
     (`pane open --ticket`), flips the drawer on the pressing screen
     (`drawer toggle --ticket`), or opens the app menu in a popup on that
     screen (`pane popup --ticket`);
   - on a `pane.exited` with a non-zero `exit_code`, it posts a
     notification that names the app and points at the pane
     (`notify post --subject`).
7. **The app menu.** The popup lists the first nine installed apps from
   `launchpad list --json` and opens the one whose digit you press with
   `launchpad run`. The popup launches for your screen, so the app outlives
   it; htop opens as a float through the rule.
8. **On the way out** (an exit or a signal) it unregisters its keys and
   clears its rule. With isolation on the server drops its keys anyway
   when its token goes with it. Its event stream runs through a FIFO, so a
   signal stops the loop at once instead of after the next event.

Everything is the venomx CLI: replace any part (a drawer in another
language, an fzf menu, a status line of your own) without touching the
rest, or venomx.
