---
title: Notifications
order: 120
section: Make it yours
---

# Notifications

A notification is a message with a time. venomx keeps it in a history, shows
it on one screen as a toast at the top right of the pane area (see
[Screens](screens.md#one-person-several-screens)), and tells every subscriber
about it with events.

A toast is 44 columns wide and at most two rows inside its border. The top
border names the app and the pane it is about, with its age at the right.
The first row is the level glyph (`✕` error, and every critical one; `▲`
warn; `●` ok; `◆` info) and the summary; the second is the first line of the
body, or the action buttons with the key that opens the notification centre
at the right. A toast about a pane that needs you (the pane shows `▲`) has its border in
the warn colour, and a critical one in the danger colour. Each toast sits in a moat of empty space,
one row and two columns around it, so the toasts never touch each other or
the text behind them. At
most two toasts show; the rest fold into one row, `+1 more  ✕1 · alt+n opens
them`, with the worst glyph among them and how many have it. No toast draws
over a picker, the command prompt, a confirm, which-key or a popup (the
notification centre among them): they wait, their time stopped, and show
when it closes.

```sh
venomx notify post --summary "deploy done"
venomx notify post --summary "tests failed" --body $'3 failures\nsee the log' --urgency critical
venomx notify post --summary "build 41%" --tag build          # a later post with this tag takes this one over
venomx notify post --summary "flaky test" --tag flaky --repeat count
venomx notify list                                            # open ones; --history=true for every kept one
venomx notify read --id n3
venomx notify dismiss --id n3
venomx notify close --id n3                                   # withdraw your own
venomx notify dnd --set on --for 30m                          # do-not-disturb; --set off, --set toggle; no --set reports it
```

## The object

| Field | Meaning |
|---|---|
| `id` | `n0`, `n1`, ... in post order. |
| `app` | Set by the server, never by the poster: the sending pane's `app` tag, else the program the pane runs, else the poster's namespace. `venomx` is the server's own. |
| `source` | Set by the server: the sending `pane` (absent when the poster is no pane) and `principal`. |
| `origin` | How it was posted: `verb` for `notify post`, `osc` and `bell` from a pane's program (see below), `rule` from an event (`notify.on`), `server` for the server's own notices and a fold. |
| `subject` | The pane it is about; `enter` in the history goes there. |
| `summary` | One line, at most 128 bytes. |
| `body` | At most 1024 bytes; line breaks allowed. |
| `urgency` | How much it interrupts: `low` (no toast), `normal` (default) or `critical`. |
| `style` | Colour only: `accent`, `ok`, `warn` or `error`. Absent, it is `error` for critical and `accent` otherwise. |
| `ttl_ms` | How long it stays open and its toast shows (default 8000). `0` keeps it open until it is closed. |
| `namespace` | Set by the server: the poster's namespace, which scopes its `tag`. |
| `tag`, `repeat`, `count` | See below. |
| `posted_at_ms` | Set by the server: when it was posted, in Unix milliseconds. |
| `toast` | Set by the server: it shows as a toast. False for `low`, for a muted one, and while do-not-disturb is on unless it is `critical`. |
| `toast_screen` | Set by the server: the one screen that shows the toast. Absent when no screen was attached; then the first screen that attaches while it is open takes it. |
| `muted` | Set by the server when a rule muted it or notifications are off (see below); absent otherwise. |
| `read` | Read or not, the same for every screen. |
| `actions` | Up to 4 `{id, label}` the person may pick (see below); absent when none. Not kept across a restart of the server. |
| `closed` | Why it closed: `expired`, `dismissed`, `withdrawn`, `action`, `replaced` or `evicted`. A closed notification stays in the history. |

## Tags

A `tag` belongs to the poster's namespace: another namespace with the same tag
posts its own notification and cannot touch yours. A post whose tag is already
kept does what `--repeat` says:

- `replace` (default): it takes that one over, with the same id. The old one
  closes as `replaced`, and the new one is posted under its id.
- `count`: the same, and it counts the repeat (`count`, shown as `×3`).
- `keep`: nothing is posted; the reply names the kept one with
  `existing: true`.

## Closing and reading

- `notify dismiss` is the person dismissing it, for every screen. It needs
  write on `notify:root` (which write on `server:root` includes).
- `notify close` withdraws it. Only the principal that posted it may, and it
  needs no other right.
- `notify read` marks it read for every screen. It needs write on
  `notify:root`.
- An open notification past its `ttl_ms` closes as `expired`.

Events: `notify.posted` (the whole object), `notify.read {id}`,
`notify.closed {id, reason}` and `notify.action_invoked {id, action, screen}`.

## Actions

A post may offer up to four actions as `id=label`. The toast shows the
labels as buttons under the summary, in place of the body.

```sh
choice=$(venomx notify post --summary "deploy to prod?" --action yes=Deploy,no=Cancel --wait)
[ "$choice" = yes ] && ./deploy
```

`notify invoke --id n3 --action yes` picks one: readers of the notification
get `notify.action_invoked {id, action, screen}`, and it closes as
`action`. Every notification about a pane also has the action `open`, the
default: it moves the invoking screen to that pane (its subject, else the
pane that posted it). `--ticket` (a key bind's `{ticket}`) moves that
screen instead, and `--from-pane` every screen viewing that pane: a program
in a popup passes its own pane, with write on it and on those screens. An
action only tells the poster; it runs nothing. `notify invoke` needs write on
`notify:root`.

`--wait` answers only once the notification closes, with `closed` and, when
one was picked, `action`. Without `--json` it prints just the action's id,
or nothing when the notification closed another way.

On a screen, a click on a button invokes its action and a click elsewhere on
the toast opens it. A click on the `+n more` row opens the notification
centre. The key actions `notify-open`, `notify-dismiss` and
`notify-act-1` to `notify-act-4` act on the newest toast; none is bound by
default.

## Who may post

A caller with write on `server:root` posts anything. With
[isolation](isolation.md) on, the program in a pane holds no such right: it
posts as an app, about panes it may write (its own when `--subject` is
absent), at most at `normal` urgency (`critical` is stored as `normal`), and
its tag is stored under its principal's name (`g3.build`), so two apps never
share a tag.

## Limits

Each principal may post `notify.limits.burst` notifications at once (default
5), then `notify.limits.per_minute` (default 20). A post past that is not
lost: it folds into one low-urgency notification, `<app> sent <n> more`,
about the poster's pane, kept until it is closed. The reply says
`folded: true` and names that notification. Its poster cannot withdraw it.
Posts as `owner` (your screen, or a call with `VENOMX_TOKEN=@owner`) are
not limited; with isolation off, a call from your own shell runs as
`unknown` and is. What the server posts from events
(`notify.on` and denied writes) shares one limit of the same size and folds
into `venomx sent <n> more`.

```json
{ "notify": { "limits": { "burst": 5, "per_minute": 20 } } }
```

## From a program in a pane

A program that knows nothing of venomx notifies with an escape sequence:
OSC 9 (`printf '\033]9;done\a'`) or OSC 777 (`printf
'\033]777;notify;tests;3 failed\a'`, a summary and a body). venomx posts it
at `normal` urgency with origin `osc`, with that pane as source and subject
and its app as for a post. Each text is cut to 256 bytes; OSC 9 gives its
first line as the summary. Nothing is posted while a screen whose terminal has
focus shows the pane focused. These have a limit of their own per pane:
`notify.limits.burst` at once, then `notify.limits.inband_per_minute`
(default 6); past it they fold like posts do. `"notify": { "inband": false }`
drops them.

A bell (BEL) marks the pane for attention by default (`"notify": { "bell":
"attention" }`, see `attention.from_bell`). With `"notify"` it posts a
notification instead (origin `bell`, the pane's title as body), under the
same rules; with `"off"` it does nothing.

```json
{ "notify": { "inband": true, "bell": "attention", "limits": { "inband_per_minute": 6 } } }
```

## Turning notifications off

`"notify": { "enabled": false }`, or the `enabled` row under notifications in
the [settings](configuration.md), turns notifications off. A post still
succeeds and the history keeps it, `muted`, but none shows as a toast, is
counted in the status line or is forwarded: critical ones and those a rule
forwards included. It applies to posts from then on, without a restart. Panes
that need you are still marked. To silence all but the critical ones, or
only for a while, use do-not-disturb.

```sh
venomx config set --key notify.enabled --value false
venomx config reload
```

## Do-not-disturb

`notify dnd --set on` holds toasts back: only `critical` notifications show
as toasts or are forwarded. The others are still kept, sent as events and
counted in the status line. `--for 30m` (or `90s`, `2h`, `1d`, at most 30
days) ends it by itself. It is the same for every screen and survives a
restart of the server. Setting it needs write on `notify:root`; without
`--set` it reports `dnd` and, when it ends by itself, `until_ms`. Every
change, a `--for` running out included, sends `notify.dnd_changed {dnd,
until_ms}` (resource `server:root`), and the status line's `venomx.notify`
reads `◌ dnd 3` (muted) while it is on, `◌ dnd` with nothing unread.

## Rules

`notify.rules` is policy applied to each post as it arrives. Every rule
whose `when` matches applies, in order, so a later rule wins where two set
the same effect. `when` matches the post as it arrived:

| Match | Meaning |
|---|---|
| `app` | The notification's app: exact, or a prefix with a trailing `*`. |
| `origin` | `verb`, `osc`, `bell`, `rule` or `server`. |
| `session` | Name or id of the session of the pane it is about (else of the sender's pane). |
| `urgency` | `low`, `normal` or `critical`. |
| `summary_prefix` | The summary starts with this. |

Effects (a rule sets at least one): `urgency`, `ttl_ms`, `style`, `mute`
(kept in the history, but no toast, not counted, not forwarded) and `forward`
(`true` forwards it whatever the urgency, mute or do-not-disturb; `false`
never). A rule may raise an app's post to `critical`.

```json
{ "notify": { "rules": [
  { "when": { "app": "cargo" }, "urgency": "low" },
  { "when": { "session": "scratch" }, "mute": true },
  { "when": { "app": "claude*", "origin": "osc" }, "urgency": "critical", "ttl_ms": 0 }
] } }
```

## From events

`notify.on` turns events into notifications. Each entry names an `event`
type (or a selector such as `pane.*`), conditions in `where` that must all
hold, and templates for the `summary` and `body` (and an optional `tag`), with
`{event.<field>}`, `{pane.id}`, `{pane.title}` (the name its border shows:
its `title` tag, else its title, else what runs in it) and `{session.name}` (a
`|fallback` and `[…]` groups as in status templates). A condition is
`{key, op, value}` on a top-level field: `eq`, `ne` and `prefix` compare text,
`ge` and `lt` compare integers (a missing field fails every op but `ne`).
`unseen: true` posts only when no screen whose terminal has focus shows the
event's pane (for a pane closed on exit: showed it as it exited).
`while_matched: true` closes the notification (as `withdrawn`)
when a later event of the same type on the same resource no longer matches.
`urgency`, `style` and `ttl_ms` set the notification's own. They are posted by
the server (`app` `venomx`, origin `rule`), so `notify.rules` applies to them.
Events about a restored archive pane post nothing. `doctor` warns about an
entry whose `event` names no event venomx sends, or whose `where` key is a
field of none of its events: it never posts.

`command.finished` (with shell integration) carries `duration_ms` and, when
the shell sent it, `cmdline`. The defaults post only about a pane you are not
looking at, and treat exit code 130 (interrupted by ctrl+c) as no failure. The
default list, which a `notify.on` of your own replaces (`[]` for none):

```json
{ "notify": { "on": [
  { "event": "command.finished", "where": [{ "key": "duration_ms", "op": "ge", "value": "30000" }], "unseen": true,
    "summary": "{event.cmdline|a command} finished", "body": "{pane.title}[ · exit {event.exit_code}]" },
  { "event": "command.finished", "where": [{ "key": "exit_code", "op": "ge", "value": "1" }, { "key": "exit_code", "op": "ne", "value": "130" }, { "key": "duration_ms", "op": "lt", "value": "30000" }], "unseen": true,
    "summary": "{event.cmdline|a command} failed", "body": "{pane.title} · exit {event.exit_code}" },
  { "event": "pane.exited", "where": [{ "key": "exit_code", "op": "ge", "value": "1" }, { "key": "exit_code", "op": "ne", "value": "130" }], "unseen": true,
    "summary": "{pane.title} exited with {event.exit_code}" },
  { "event": "pane.attention_changed", "where": [{ "key": "level", "op": "ne", "value": "none" }, { "key": "level", "op": "ne", "value": "info" }],
    "unseen": true, "while_matched": true, "ttl_ms": 0, "tag": "attention.{event.pane}",
    "summary": "{pane.title} needs you", "body": "{event.reason}" }
] } }
```

## The history

The server keeps the newest 256 notifications, open and closed, and at most
32 per app, so a noisy app evicts only its own. Past the total, the app that
keeps the most gives way. An evicted notification closes as `evicted`.

The history, its read marks and dismissals, and the id sequence survive a
restart of the server: it keeps them in
`$XDG_STATE_HOME/venomx/notify/` (one private file per server socket). After
a restart only the owner can still withdraw its own notifications with
`notify close`.

The status line's `venomx.notify` segment counts the unread notifications:
not read, not muted, and open or closed only because their time ran out. It is hidden
at zero.

```json
{ "notify": { "history": 256, "history_per_app": 32 } }
```

The server posts its own notices (origin `server`), whether or not a screen
is attached, so the history keeps them: one for each session a restore brought
back, and one for each write a principal was denied on another pane.

## The notification centre

`alt+n` opens the notification centre, `venomx notify center`, in a global
popup, and closes it again when it is open on that screen; a click on the
notification count opens it too. It is an ordinary program on public verbs,
so you can bind another one in its place. The bind passes it only read on `server:root`, write on
`notify:root` (reading, dismissing and acting on notifications, and
do-not-disturb), its own pane and its screen.

It opens as a shade at the right of the screen, 72 columns wide and two
thirds of the height, over the panes; under 100 columns it takes the whole
area. The right of its border says how many are unread and whether
do-not-disturb is on (`4 unread · dnd off`, or `all read · dnd off`). Inside
are the filter row and the two views, `unread 4   all 9`. Its keys show on
the key line, not in the box.

The notifications are grouped by where they came from: the subject pane's
program and its title or folder (`BASH · ~/proj`), else the app that posted
them (`VENOMX`). The group with the newest one comes first, and the newest
first inside each group. Each one takes two rows: its level glyph, summary
and age, then its body, or its actions while it is open (`1 Allow · 2
Deny`). The selected one adds where `enter` goes.

It opens on the unread view: unread or still open (`tab` shows all of
them). Unread ones are bright and read ones dim; the centre marks the ones
it shows read, while it has focus, but keeps them listed and bright until
you close it, so the list does not empty while you read it. Dismissing one
closes it, and it leaves the unread view. A closed one says why it closed,
such as `(dismissed)` or `(expired)`. The list follows the `notify.*`
events: a new, read or closed notification and a do-not-disturb change show
at once.

Under the notifications, a `TRAY` section lists every
[tray item](status-line.md#the-tray) with its icon and full text, in both
views; `enter` on one clicks it (`status.click`) and closes the centre.

| Key | Does |
|---|---|
| `↑` `↓` (`k` `j`) | Pick a notification |
| `enter` | Go to its pane and close the centre; on a tray item, click it |
| `1`-`4` | Run one of its actions |
| `x` | Dismiss it, or mark a closed one read: it leaves the unread view |
| `X` | The same for its whole group |
| `tab` | The unread view, or all |
| `/` | Type a filter (summary, body, app or group); `enter` keeps it, `esc` clears it |
| `D` | Turn do-not-disturb on or off |
| `esc` | Close |

## Forwarding

A notification you are not looking at leaves venomx. With a screen attached,
one screen writes it to its host terminal, which shows a desktop
notification (a venomx running inside a venomx pane posts it as its own). The
screen is the same one that shows its toast (see
[Screens](screens.md#one-person-several-screens)), so several attached
screens forward it once. With no screen
attached, `notify.forward.exec` runs instead.

```json
{ "notify": { "forward": {
  "when": "unseen", "min_urgency": "normal", "via": "auto",
  "exec": ["notify-send", "-a", "{app}", "-u", "{urgency}", "{summary}", "{body}"]
} } }
```

| Key | Meaning |
|---|---|
| `when` | `unseen` (default): only when no screen whose host terminal has focus shows its pane. `detached`: only by `exec`, when no screen is attached. `always`: on a screen and by `exec`, whatever is seen. `never`. |
| `min_urgency` | The lowest urgency forwarded (default `normal`). Under do-not-disturb only `critical` is forwarded. |
| `via` | What the screen writes: `osc9`, `osc777`, `osc99` (kitty) or `bell`. `auto` (default) picks from the host's `TERM`: OSC 99 on kitty, OSC 777 on foot and rxvt, a bell on the Linux console, else OSC 9. |
| `exec` | An argv (no shell) run when no screen is attached, or with `when` `always`. Empty (default): none. |

`{app}`, `{summary}`, `{body}`, `{urgency}`, `{session}` and `{pane}` are
replaced in each argument (`{session}` and `{pane}` are empty when it is
about no pane). The command gets no venomx token. A run still going after
`notify.forward.exec_timeout_ms` (default 5000) is killed, and at most
`notify.forward.exec_max` (default 4) run at once: a notification past that
runs nothing. `venomx doctor` reports the last failed run under
`notify.forward.exec`.
