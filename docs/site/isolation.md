---
title: Isolation, owners and namespaces
description: Why your scripts just work by default, and how to keep agents apart when you need to.
order: 150
section: Isolation
---

By default venomx trusts your own processes, as tmux does. Any program you
run, in a pane or in a terminal outside venomx, can drive it with nothing
set:

```sh
venomx notify post --summary "deploy done"
venomx status set --id user.build --text "build ok" --style ok --ttl-ms 60000
venomx pane send --pane p0 --text $'make test\r'
```

venomx can also keep its callers apart: every caller is an identity with its
own rights, panes only touch what they created, and each tool sets only its
own status segments and key binds. This is **isolation**, and it is off
until you turn it on. Turn it on when you let AI agents work in venomx panes
next to your own shells.

```sh
venomx config set --key grants.isolation --value true
venomx server stop
venomx
```

The server reads `grants.isolation` only when it starts: `config reload`
leaves the running mode alone and says `restart_required`, and
`venomx doctor` warns that a restart is pending. Stopping the server ends its
panes; `venomx recovery restore` (or `recovery.auto`) brings the layout back,
and relaunched panes get their rights from the new mode.

Once it is on, `config set`, `audit` and answering approvals need
`VENOMX_TOKEN=@owner` from your own shell outside any pane. Turning it back
off is the same: `config set` with that token, then a restart. `venomx doctor`
shows which mode the server is in.

## The pieces

**Principals.** The server gives every caller an identity, a *principal*.
`venomx whoami --json` prints yours.

| Principal | Who it is |
|---|---|
| `owner` | You. Your screen authenticates through a private owner file next to the socket, and `VENOMX_TOKEN=@owner` uses it from a shell outside venomx. |
| `unknown` | A process venomx did not start and that has no token: a script in another terminal, cron, an editor. |
| a pane (`g1`, `g2`, ...) | The program in a pane. venomx hands it a `VENOMX_TOKEN` for its own principal. |
| a token | Rights you issued with `venomx grant issue`, handed to another process as `VENOMX_TOKEN`. |

**Rights.** A principal holds rights (`read`, `write`, `spawn`, `respond`,
`files`, `admin`) on scopes: everything (`*`), a kind (`pane:*`), one
resource and what is inside it (`session:s0`), or `self`, which is the
principal's own pane and the panes it created. [Agents](agents.md#grants-and-tokens) lists what each
right allows.

**Ownership.** Every pane remembers who created it. The `self` scope means
"my own pane, the panes I created, and the panes they created". It is how one agent is kept
from typing into another agent's pane or your shell.

**Namespaces.** Each principal also has a *namespace*, a short name that
prefixes the things it adds to the shared chrome: status segment ids
(`ci.jobs`), key registration names and float preset names. The namespaces
are:

- `venomx`, for venomx's own built-ins and the panes your screen opens;
- `user`, for any principal without a namespace of its own;
- one per tool, such as `ci`, given when its token is issued with
  `venomx grant issue --namespace ci`.

**The `owner` tag.** Every pane carries a read-only `owner` tag: the
namespace of whoever created it (`venomx` for those your screen opens,
`user` for those a script with no token opens, `ci` for the panes a tool with
that namespace starts). It is a label, never a permission. Key binds and
status segments can match on it with `when`, for example to show a segment
only while an agent's pane is focused.

## Isolation off (the default)

- `unknown`, and every pane you create, hold every right everywhere, as in
  tmux: send keys to any pane, split and kill, post notifications, set status
  segments, answer an agent's approval, install skills to your files, run
  `config set`, `config reload` and `audit`. No token is needed, but for one
  thing: adding, changing or removing a status line `exec` source takes
  `VENOMX_TOKEN=@owner` in either mode (see
  [Status line](status-line.md)).
- Namespaces are just names. Any program may set `user.*`, `ci.*` or any
  other prefix. Only `venomx.*` is reserved.
- Issued tokens are exactly as narrow as you issued them, and the panes a
  narrower principal creates are capped by it. Isolation off only widens the
  two defaults.

## Isolation on

- `unknown` can only read, as set by `grants.unknown` (default `read` on
  `*`). A program outside venomx needs a token you issued it to change
  anything.
- A pane you create gets `grants.interactive`. By default it reads itself,
  its own session (the panes in it and their events), and writes and
  spawns only within `self`. The theme needs no grant: `theme get` is open
  to all, and every subscriber gets `theme.changed` (and `server.stopping`,
  so every screen detaches when the server stops). It cannot capture a pane in another
  session or see that session's events. `{session}` in a scope stands for
  the session the pane opens in. Give one pane more with the `grants`
  param when you open it, or set `read` on `*` back in `grants.interactive`
  to let every pane read everything.
- With the default grants, the program in a pane may, on its own pane and
  on the panes it created (and nothing else):
  - read it with `pane.get` (no `pane` param means its own pane) and
    `pane.capture`;
  - tag it with `pane.tag`, for example `app` and `title` (never the
    read-only `owner`);
  - set or clear its attention with `pane.attention`;
  - change its restore mode or relaunch command with `pane.set_restore`;
  - send it keys with `pane.send`, kill or remove it, split it with
    `pane.split`, and run commands in it with `run --pane`;
  - post notifications about it with `notify post` (no `--subject` means
    its own pane). Such a post is at most `normal` urgency (`critical` is
    stored as `normal`), and its tag is stored under its principal's name
    (`g3.build`), so it never takes over another program's notification;
  - withdraw its own notifications with `notify close`;
  - name the keys it reads itself with `keys hint` (no `--pane` means its
    own pane), for the key line and the every-key menu. They are only
    shown: it gets the keys as typed, and binds no key for anyone else;
  - open one popup anchored to its own pane with `pane.popup` and no
    ticket, while a screen shows the pane (see
    [Apps](apps.md#a-popup-of-its-own)).

  The same calls on any other pane fail with `denied.*`. It may still read
  the other panes of its own session, but not change them. It reads the
  notifications about any pane of its own session, its own included, but
  not those about no pane or about another session. It cannot dismiss or
  mark read anyone's: that needs write on `server:root`.
- A pane does not arrange itself. `pane.place`, `pane.raise`,
  `pane.resize`, `pane.swap`, `pane.flip`, `pane.stash` and `pane.show` need write on
  the workspace, which a default pane does not hold, even for its own pane:
  you and your screen decide the layout.
- An app does not run your desktop: it cannot move your screens, open
  global popups or drawers, register keys or change your sessions (see
  [What only a desktop may do](#what-only-a-desktop-may-do)).
- Each principal sets ids only in its own namespace. Status segment and
  status rule ids from you and the panes you create are `user.*`. For key
  registrations, float presets and placement rules the `owner` principal may
  use any name but `venomx`. Anything else fails with `denied.namespace`.

```json
"grants": {
  "isolation": true,
  "unknown": [{ "right": "read", "scope": "*" }],
  "interactive": [
    { "right": "read", "scope": "session:{session}" },
    { "right": "write", "scope": "self" },
    { "right": "spawn", "scope": "self" }
  ]
}
```

`grants.unknown` and `grants.interactive` only apply while isolation is on.
`doctor` warns when you have changed them and isolation is off.

## What only a desktop may do

An app in a pane must not draw over everything, take keys from every pane
or move your screens. With isolation on, these calls need rights that a
pane's default grants never give: write or spawn on the session they name,
or on a desktop's own resources: `keys:root` (registered keys), `status:root`
(the status line's `server` scope), `rules:root` (placement rules) and
`popup:global` (global popups and float presets), which sit inside
`server:root`. A *desktop* is a principal that holds them, issued with
`venomx grant issue` and a namespace of its own (`--namespace`); you, the
`owner`, hold them all. Rights on `keys:root`, `status:root`, `rules:root`
or `popup:global` give none on any session, workspace or pane.

| Call | Needs | A default pane |
|---|---|---|
| `pane.popup --scope global` | spawn on `popup:global` | `denied.spawn` |
| `drawer.set` | spawn on the session | `denied.spawn` |
| `drawer.clear` | write on the session | `denied.write` |
| `drawer.toggle`, `drawer.focus` with `--from-pane` | write on the pane and on each screen viewing it (its session or `server:root`) | `denied.write` |
| `drawer.set`, `drawer.toggle`, `drawer.focus` with `--screen`, or toggle and focus with no ticket, pane or screen | write on that screen (the picked one) | `denied.write` |
| `popup.toggle` with `--from-pane` | read on the popup; write on the pane and on each screen viewing it | `denied.*` |
| `popup.toggle` with `--screen`, or with no ticket, pane or screen | read on the popup; write on that screen (the picked one) | `denied.*` |
| `screen.focus`, `screen.switch`, `screen.show`, `screen.run` with `--from-pane` | write on the pane and on each screen viewing it | `denied.write` |
| `screen.show`, `screen.focus`, `screen.switch`, `screen.run` with `--screen` | write on that screen | `denied.write` |
| `screen.hello` (become a screen, mint tickets) | write on `server:root` | `denied.write` |
| `session.tag`, `session.rename`, `session.remove` | write on the session | `denied.write` |
| `session.env` | write and spawn on the session | `denied.write`, `denied.spawn` |
| `workspace.apply` | spawn on the session (or the workspace it fills) | `denied.spawn` |
| `keys.register`, `keys.unregister` | write on `keys:root`, and the registration name in the caller's namespace | `denied.write` |
| `floats.register` | write on `popup:global`, and the preset in the caller's namespace | `denied.write` |
| `status.rule.set`, `status.rule.clear` | write on the rule's scope (the session, or `status:root` for `server` and `event`), and the id in the caller's namespace | `denied.write` |
| `rule.set`, `rule.clear` | write on `rules:root`, and the id in the caller's namespace | `denied.write` |

Three ways stay open to every app:

- **A ticket.** A key you press hands the program it runs a single-use
  screen ticket (`{ticket}`, or `keys.invoked` for the bind's registrant).
  With it, the app may move that one screen, and show on it a global popup
  or a drawer it can read: you asked for it by pressing the key.
- **A popup of its own.** Without a ticket, a program in a pane opens one
  popup anchored to that pane, only while a screen shows the pane
  (`not_found.viewer` otherwise) and one at a time (`conflict.popup_open`).
  Screens show it only while they show the pane. It cannot name another
  pane.
- **Hiding itself.** A popup or drawer may always hide itself with
  `popup toggle --from-pane <itself> --pane <itself> --show false` (and
  `drawer toggle --from-pane <itself> --show false`).

A popup a key opened on a screen launches for that screen while it runs:
the panes its program opens belong to the screen and outlive the popup.
They get the screen's default pane grants, and only when the popup holds
each of those grants itself (see [The bind](launchpad.md#the-bind)).

Since `screen.hello` needs write on `server:root`, with isolation on
`venomx attach` run inside a pane with that pane's own token is refused it:
it gets no screen, no tickets and no size. To attach from a pane, give it a
token with write on `server:root`. With isolation off a pane may attach.

## When to turn it on

Leave isolation off when venomx is your terminal multiplexer and the
programs in it are yours. Turn it on when agents run in panes: with it off,
a confused or prompt-injected agent can type into your shell, kill another
agent's pane, replace another tool's status segments, answer approvals and
change your config.

Isolation also decides how other daemons that check manager markers see
your panes. With it off, a pane counts as your terminal: such a tool started
in a pane starts its daemon and acts as you, as it would in a terminal tab. With it on, venomx marks
itself as a process manager next to its socket (`manager-<pid>-<start>`),
and those daemons refuse their owner token to everything in its
panes. `venomx doctor` reports this as `grants.manager_marker`. The marker
is decided when the server starts, with the mode.

Grants are not a sandbox in either mode. A process running as your user can
read your files, and one outside venomx can read the owner file and act as
you.
Isolation protects venomx's own channel against mistakes and confused
agents, not against a program that sets out to attack you.
