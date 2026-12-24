---
title: Configuration
order: 90
section: Make it yours
---

venomx reads strict JSON: no comments and no trailing commas. There is no
scripting: config is data, checked against a schema before anything uses it.
A mistake is reported with its file, line, column and key. A file holds one
JSON object with a key per section; the examples on this page show one section
each. `docs/example/config.json` in the venomx repository is a complete
example that the tests check. Since JSON has no comments, this page says what
each section means, and `venomx config schema` lists every field.

## Files and layers

| Layer | Where |
|---|---|
| built-in | compiled in; `venomx config schema` lists every default |
| defaults | `$XDG_CONFIG_DIRS/venomx/defaults.json`, for a distribution |
| user | `$XDG_CONFIG_HOME/venomx/config.json`, else `~/.config/venomx/config.json` |

A later layer wins field by field. `venomx config get` prints the effective
config and says which layer each value came from. It needs `read` on
`config:root`, or on `config:<section>` to read one top-level section
(such as `config:launchpad`).

## Another config file

A server started with `--config` uses that file as its user layer, instead of
the one in the table:

```sh
venomx --server work --config ~/work.json
```

`venomx`, `venomx new` and `venomx serve` take `--config`; `VENOMX_CONFIG` does
the same from the environment, below the flag. If the file does not exist, the
server says so and runs with the default settings (not with those of your usual
config file), and the first setting you change creates it. Themes and the
launchpad catalogue still come from `~/.config/venomx/`.

The file belongs to the server for as long as it runs, and a stopped server
does not remember it: pass `--config` again at the next start. Joining a
running server with a `--config` other than its own fails with
`conflict.config`. `venomx server get` and the settings popup name the file in
use.

## Changing config

Edit the file, or let the verbs do it. The server watches your file and
applies a valid edit within a second, as `config reload` would; an edit that
does not validate is logged and the running config stays.

```sh
venomx config set --key theme.mode --value light
venomx config set --key keys.leader --value ctrl+a
venomx config check            # validate every layer, change nothing
venomx config reload           # apply to the running server
```

`--value` is one JSON value (`600`, `true`, `["a","b"]`); for a string or
enum key plain text works too. `config set` validates the value and rewrites
your file whole and atomically, in a canonical layout, but does not reload.
`config reload` applies every setting that can change live without touching
your sessions. The `daemon.*` values and `grants.isolation` only apply when the
server restarts; the reply says `restart_required` when that is the case.

`config set`, `config unset` and `config reload` need `admin` on
`config:root`. With isolation off (the default) every process of yours holds
it. With isolation on, set `VENOMX_TOKEN=@owner` for the call at your own
terminal, outside any pane. One change needs that token in either mode: adding,
changing or removing a status segment's `exec` source, since it runs a program
as you (`denied.owner` otherwise). Editing the file needs no token. The
settings popup holds `admin` on `config:root`, `read` on `keys:root` (for
`keys list`) and `write` on itself, nothing more: it cannot kill a pane or
create a session.

## The settings popup

`alt+,` opens settings in a popup: every key `venomx config schema` lists,
grouped on a rail (appearance, keys, status line, notifications, screens and
attach, floats and apps, recovery, advanced). Each row shows the key, its
value and where the value comes from: `user` (your file) or `default`. The
selected row says what the key does under it.

- `j` `k` move, `tab` and `shift+tab` step to the next and the previous
  section, `/` filters every section by name and description. Pasted text
  goes into the filter (or into the value you are editing), never in as keys.
- `space` toggles a switch (`● on` / `○ off`), `h` `l` step through choices
  (`‹ auto ›`), `enter` edits a number or text in place, and on a key
  (`keys.leader`) takes the next key you press. A key the screen binds itself
  (`alt+n`) never reaches the popup: press `e` instead and type it
  (`alt+n`).
- `enter` on a list or map (`3 rules ›`) opens its entries: `enter` edits one
  as JSON, `a` adds one (in a map, as `name = JSON`), `x` removes one. The
  `keys` maps list the other binds `venomx keys list` reports too, dimmed,
  after yours: the built-in ones (the leader's among them, when you set
  one) and the ones an app or desktop registered, with who registered them.
  One your file binds the same keys of says so. `enter` on a built-in one
  copies it into your file to edit; it can't be removed, but adding
  `alt+t = false` frees `alt+t`. A registered one can't be edited here.
- `u` puts the key back to its default (removes it from your file).

Each change goes through `config set` and then `config reload`, so it applies
at once; the frame's title says `saved` and names your file. A key that only
applies when the server restarts says `◌ after the server restarts`. A value
`config set` refuses shows its reason under the key, and nothing is saved.
The popup is `venomx settings` with the `venomx.settings` float preset, and
uses only these public verbs, so another program can replace it.

## A starting config

```json
{
  "keys": {
    "leader": "ctrl+b",
    "menu_delay_ms": 600
  },
  "attach": { "on_session_end": "next" },
  "attention": { "from_bell": true },
  "status": { "position": "top" }
}
```

## Top-level sections

Every section is optional, and so is every field in it: what you leave out
keeps its default.

**`theme`** picks the dark and the light theme, which one is on, the
signal colour, and whether the background is your terminal's: `{ "dark":
"trve", "light": "bone", "mode": "dark", "signal": "orange", "transparent":
false }`: dark `trve` by default, whatever your terminal shows; `"mode":
"auto"` follows your terminal's dark or light instead. Either theme can be
any built-in (Catppuccin, Tokyo Night, gruvbox and Rosé Pine among them) or
one of your own theme files in `~/.config/venomx/themes/`. See
[Themes](themes.md).

**`layout`** sets the empty space around the tiles and how their frames are
drawn: `{ "frames": "thin", "gaps": { "enabled": true,
"inner": { "rows": 1, "cols": 2 }, "outer": { "rows": 1, "cols": 2 } } }`. Every tile is a framed box. `inner` is the gap between two neighbouring frames
(`rows` between tiles stacked on each other, `cols` between tiles side by
side) and `outer` is the gap between the frames and the edges of the
workspace area. Each value is a whole number of cells from 0 to 16; a cell
is about twice as tall as wide, so 1 row by 2 columns looks even. With an
inner gap of 0 on an axis, two neighbouring frames share one line. A pane's
size is the inside of its frame, so the gaps and the frame lines cost the
programs in the panes columns and rows: the defaults take 3 columns off
every side-by-side split and 2 rows off every stacked one, and 6 columns and
3 rows off the workspace. A change applies at once and resizes the panes.

`"enabled": false` turns all the gaps off, on every screen, and keeps the
sizes for when you turn them on again. Tiles then have no frames, as in tmux
with pane titles on top: panes lie edge to edge and fill the workspace under
one title row, a single line parts neighbours, and nothing is drawn at the
screen's edges. A pane's title is on the line above it. That is the same at
any width, and `frames` does not apply. `g` in [resize mode](keys.md#resize-mode) switches it,
as does `toggle-gaps` at the command prompt or on a key of your own
(`"mod+g": "toggle-gaps"` in `keys.root`); it is written to your config file,
so it survives a restart.

While the gaps are on, a screen narrower than 100 columns folds both to 0,
whatever their sizes: neighbouring frames share their lines, drawn with junctions
(`┬ ┴ ├ ┤ ┼`, heavy where the focused frame runs), the outer frame sits at
the edge of the screen, and the status line and key line span its full width.
Folding is per screen: another, wider screen on the same workspace keeps its
gaps, and the panes keep the same split ratios. Floats, popups and toasts keep
their margin. On the Linux console and in a non-UTF-8 locale the lines are
ASCII (`+`, `-`, `|`). `pane resize` counts the configured gaps between the
panes it moves, folded or not (none while they are off). The settings popup shows these values under *appearance*.

`frames` is `"thin"` (the default) or `"lines"`. A thin frame is a fine
line on the outer edge of its cells (`▔` on top, `▁` below, `▏` and `▕` at
the sides, with the corners `🭽 🭾 🭼 🭿`), so the space around a frame looks
as wide as its gap: a gap of one row looks like one row, not one and a half.
The frame's cells, the title among them, are on the pane's ground. The
focused frame is in the signal colour; a thin line has no heavy weight. The
corners come from Unicode's Symbols for Legacy Computing, which most current
terminals draw themselves (ghostty, kitty, WezTerm, foot, iTerm2); if yours
shows boxes, use `"lines"`. `"lines"` draws box-drawing lines through the
middle of the cells, heavy on the focused frame. Frames that share a line
(an inner gap of 0, or a narrow screen that folds the gaps) are always drawn
with lines, and so is the ASCII fallback. A change applies at once.

With the mouse, a left drag on the gap between two tiles moves the divider
of that split, as the resize keys do; with an inner gap of 0, or the gaps
off, the line between the two tiles is the grip. The frame lines belong to the tiles, and
a float, popup or drawer over a gap takes the click.

**`keys`** holds `mod`, the leader, the menu delay and your key maps. See
[Keys](#keys) below.

**`status`** lays out the status line: its position, the segments on each
side, your own segments, the key line and the glyph before each pane's app
(`app_glyphs`). See [Status line](status-line.md).

**`floats`** sets the default float geometry and named presets. See
[Floats](#floats) below.

**`screens`** decides how the screens of one session share workspaces.
`same_workspace` is what a screen asking for a workspace another screen of
its session shows does: `"swap"` (the default; the other screen takes the
workspace this one leaves) or `"mirror"` (both show it). `order` lists screen
names in the screen order: the named screens first, then attach order.
`follow_move` (default `false`) makes a screen that moves a pane to another
workspace (`pane-to-workspace`) show that workspace, the pane focused; see
[Moving a pane to a workspace](sessions.md#moving-a-pane-to-a-workspace). `pins`
pins workspaces to screens by name and gives each screen the workspace it
starts on; see [Pinning workspaces to screens](screens.md#pinning-workspaces-to-screens).
See [Screens](screens.md#one-workspace-one-screen).

**`attach`** has `on_session_end`: `"exit"` (the default) leaves the screen
when its session ends, `"next"` moves it to the most recent other session.
`host_title` (default `false`) makes each screen set its host terminal's
title (OSC 2) to its focused pane's title, the one its border shows; the
host's own title comes back when the screen detaches.

**`attention`** has `from_bell` (default `true`: a bell, or an agent reporting
that it is blocked, marks a pane that has no attention yet) and `sticky`
(default `false`: focusing a pane clears its attention; `true` keeps it until
it is cleared on purpose).

**`notify`** sets how notifications are kept and delivered: how many the
history keeps (`history`, and `history_per_app` so a noisy app evicts only
its own), how fast each program may post (`limits`), whether a pane's program
may post with escape sequences (`inband`), what a bell does (`bell`), when
a notification nobody sees is passed on to the host terminal or a command
(`forward`: `when`, `min_urgency`, `via`, `exec`, `exec_timeout_ms`,
`exec_max`), `rules` that change or mute posts as they arrive, and `on`:
the events that become notifications. See [Notifications](notifications.md).

**`clipboard`** decides whether a pane's clipboard write (OSC 52) reaches
your terminal's clipboard: `write` (default `true`) and `max_bytes` (default
100000; a larger write is dropped). Only a pane some screen shows copies, through
one screen. A pane can never read your clipboard.

**`daemon`** holds `startup` (`"explicit"` or `"on-demand"`),
`interactive_start` (whether `venomx` and `venomx new` may start a server)
and `startup_timeout_ms`. These apply only when the server restarts. See
[Server lifetime](daemon.md).

**`recovery`** controls checkpoints, on by default (`enabled`), and restore
at server start, off by default (`auto`: a server starts empty unless you set
it to `true`; otherwise restore by hand with `venomx recovery list` and
`venomx recovery restore --checkpoint <id>`): how often a checkpoint is
written (`interval_ms`), how many are kept and for how long, whether screen
text is saved (`terminal_text`, `"off"` or `"plain"`), and which environment
entries a relaunched pane keeps (`env_keep`). See
[Server lifetime](daemon.md#checkpoints-and-restore).

**`run`** limits `venomx run`: `max_active` (64) runs at once, and how many
finished runs are kept (`retain_count`), for how long (`retain_ms`) and with
how much output (`retain_bytes`).

**`pane_stream`** sizes each pane's output: the ring (`ring_bytes`), the
backlog a slow client may fall behind (`client_backlog_bytes`), and the
scrollback each new pane keeps at least (`max_history_rows`, 2000 rows; panes
that exist keep theirs). History is dropped in whole pages, so a full pane
holds up to about a tenth more, plus two pages (a few hundred rows each, more
in narrow panes), and a screen that attaches gets all of it. `size_policy` decides the size of a pane shown at several
sizes: `"latest"` (the screen that last typed in it), `"smallest"` or
`"fixed"` (`fixed_size`, 120x40). Under `"latest"`, a screen that typed keeps
its size for `latest_hold_ms` (1000) before another's takes over. Resizes
closer together than `resize_coalesce_ms` (30) apply as one. `raw_clipboard`
(`"external"` or `"off"`) decides whether clipboard writes reach your terminal
in raw mode.

**`grants`** holds `isolation` (default `false`, read when the server
starts), what unknown callers (`unknown`) and interactive panes
(`interactive`) may do while it is on, and the longest token lifetime
(`max_token_ttl`, in seconds); those three reload live. See
[Isolation](isolation.md).

**`log`** sets the log levels: `level` for every sink (default `"info"`) and
`stderr_level` for standard error (default `"warn"`), plus `stderr_format`
and `file_format` (`"text"` or `"json"`).

**`autostart`** lists programs the server starts once when it starts, and
sessions it creates then. See [Autostart](#autostart) below.

**`launchpad`** holds the launchpad's apps, history and defaults. See
[Launchpad](#launchpad) below.

**`rules`** is a list of placement rules: which apps float, start stashed or
go to a workspace, and the tags they get. See
[Placement rules](#placement-rules) below.

`venomx config schema --json` has every field with its type, default and
whether it needs a restart.

## Keys

```json
"keys": {
  "mod": "alt",
  "leader": "ctrl+b",
  "start": "root",
  "menu_delay_ms": 600,
  "timeout_ms": 0,
  "root": {
    "mod+g": { "exec": ["lazygit-float", "{pane}"], "label": "lazygit" },
    "mod+r": "map resize",
    "mod+l": false
  },
  "main": { "u z": "zoom" },
  "maps": {
    "git": { "s": { "do": "pane.popup", "args": { "argv": ["gitui"] }, "label": "status" } }
  },
  "labels": { "main": { "u": "mine" } },
  "app": {
    "htop": { "pass": ["mod+p"], "hints": { "q": "quit" } }
  }
}
```

Keys are written as Kitty key names joined with `+` (`ctrl+a`,
`alt+shift+left`, `%`), and sequences are separated by spaces (`"w n"`).
`mod` stands for the modifiers in `keys.mod` (default `alt`), and `leader`
for the leader key.

- `mod`: the modifiers `mod` means in key text (`alt`, `ctrl+alt`, `super`).
- `leader`: optional, none by default. Pressed, it opens `main` for one
  bind; pressed twice, it reaches the pane. `ctrl+b`, `ctrl+a` and
  `ctrl+space` work in any terminal.
- `start`: the map a screen starts in: `root` (the default), or a map it
  keeps open until `esc`.
- `menu_delay_ms`: how long after a key the which-key menu appears; 0 shows
  it at once. `timeout_ms`: how long a sequence waits for its next key; 0
  waits forever.

### Maps and binds

A **map** is an object of binds. `root` is always on. `main` is what the
leader opens. `maps.<name>` are the maps a bind enters with `map <name>`:
`resize`, `lock` (its binds end lock mode) and your own. A bind's value is
one of:

- an action name: a screen action from the [default keys](keys.md#default-keys)
  (`"zoom"`), a verb (`"pane.open"`: a name with a dot, sent with this
  screen's own identity, so it gets exactly the permission a CLI call
  would), `"map <name>"` to enter a map until `esc` (`map <name> once` for
  one bind; `map <name> pass` sends every other key to the pane, `esc` too,
  as lock mode does), or `"send"` to pass the key to the pane;
- `false`: unbind. The built-in bind of those keys is gone, and the key
  reaches the pane;
- an object: `do` (an action name, as above) or `exec` (a program the screen
  runs directly, with no shell, no input or output, and no venomx token in
  its environment), plus `args` (a verb's params, a JSON object), `label`
  (what the which-key menu shows), `short` (the label for the key line under
  100 columns) and `section` (the menu column).

`{pane}`, `{workspace}` and `{session}` stand for the focused pane's IDs
(with no pane focused, `{workspace}` and `{session}` are the shown
workspace and its session). They must fill a whole argv element or a whole
JSON string value. `{pane?}`, `{workspace?}` and `{session?}` are optional:
without a value they drop out, along with a `--flag={pane?}` element, instead
of stopping the bind. See [Keys](keys.md#placeholders). `focus` and
`stash-toggle` take the tags of their panes as `"args": { "when": { "role":
"agent" } }`.

`labels.<map>` names levels of keys: with `"labels": { "main": { "u":
"mine" } }` the menu shows `u › mine` for every bind under `u`.

`app.<id>` is for one program, by its app id: `pass` lists root binds it
keeps (they reach it as typed), and `hints` names its own keys for the key
line and the menu.

### What wins

For one key in one map, your config beats the defaults file, which beats
registered binds (`keys register`), which beat the built-in binds. Your
`root` and `main` binds merge with the defaults file's bind by bind, and a
bind of yours hides a defaults bind it overlaps (`g g` over `g`); a map under
`maps` is one value, so yours replaces the defaults file's map of that name.
`config check` fails on a bind that does not parse, an unknown action, a key
written twice in one map, and two binds of one map in one file where one's
keys begin the other's (`g` and `g g`): the error's `key` names one and its
`why` the other (`overlaps "g"`). `venomx keys list` shows every bind, where
it came from and its state (active, overridden by another, or dimmed for the
pane given with `--pane`); `doctor` reports binds a higher source overrides, and
root binds that need the Kitty keyboard protocol.

## Floats

```json
"floats": {
  "default": { "width": "70%", "height": "70%", "anchor": "center", "border": "rounded" },
  "presets": {
    "user.monitor": { "width": "50%", "height": "40%", "anchor": "bottom_right", "title": "monitor" }
  },
  "drawers": { "left_width": "25%", "right_width": "35%" }
}
```

Sizes are cells (`"80"`) or a percent of the workspace area (`"60%"`). Anchors
are `center`, `top`, `bottom`, `left`, `right` and the four corners, with
`x` and `y` offsets. Below `min_cols` or `min_rows` a screen shows the float
full-workspace, and so it does under `full_below` columns (`0`, the default:
never), whatever the float's own size. The built-in `venomx.notify` and
`venomx.settings` presets go full-workspace under 100 columns. Borders are
`none`, `single`, `rounded` or `heavy`.

`drawers.left_width` and `drawers.right_width` are the width a session's
left and right drawer get when they are set without one, as a percent of the
screen's width (`"30%"` by default; `config check` refuses cells). A drawer
already open keeps its width; drag its edge to change it.

Preset names are `<namespace>.<name>`. Programs can ship presets with
`floats register`; a preset of the same name in your config wins field by
field.

## Placement rules

```json
"rules": [
  { "when": { "app": "lazygit" }, "layer": "float", "float": "user.big" },
  { "when": { "app": "htop" }, "workspace": "monitor", "tags": { "kind": "monitor" } },
  { "when": { "app": "claude*", "tags": { "role": "agent" } }, "on_exit": "keep" }
]
```

A rule decides how a matching app opens. `when` matches the pane's `app` tag
(the program's name unless the caller set one; a trailing `*` matches a
prefix) and tags the pane is given when it starts; a rule without `when`
matches every app. The effects are `layer` (`tile` or `float`), `float` (a
preset; it implies `float`), `workspace` (a number or name in the target
session, created when missing), `screen` (a screen's name: the workspace that
screen shows; it beats `workspace` while the screen is attached to the target
session, else it is ignored), `stashed`, `tags` and `on_exit`. Rules are
read in order, and for each effect the first matching rule that sets it wins.

Rules place only the panes `pane.open` places by itself: a pane you split or
float yourself goes where you asked. A `layer`, `float`, `workspace`,
`screen`, `near` or `stashed` param given to `pane.open` beats the rule's.
`tags` (each key the pane lacks) and `on_exit` (when the caller gave none)
apply to every new pane, popups included: a popup takes a matching rule's
`on_exit`, else it is removed when its program exits. `config reload` applies
changed rules to panes started afterwards.

Apps you start from the launchpad follow your rules too. The launchpad opens
them with `pane.open` and `rules_first`, so a matching rule's layer, float,
workspace, screen and `on_exit` beat its own defaults (beside the focused
pane, `launchpad.on_exit` and the entry's `on_exit`). The entry's `layer`,
`float` and `workspace` and the keys you press (float, stash) still beat
the rule. `pane get` and `pane list` show each pane's `on_exit` and float
preset.

A desktop adds rules at runtime without touching your config: `rule set
--id <namespace>.<name>` takes the same fields (tag maps as
`[{key,value}]`), in the caller's namespace, and needs write on
`rules:root` (inside `server:root`). Its rules come after yours, so yours win field by field; they
last as long as the server and come back with a checkpoint. `rule list`
shows every rule in match order (`origin` `config` or `runtime`), `rule
clear --id` removes one, and `rule.changed` and `rule.cleared` events report
both.

These are placement rules (`rules`, `rule set`). Status rules
(`status.segments`, `status rule set`) turn events into status segments, and
notification rules (`notify.rules`) decide which notifications reach you;
neither moves a pane.

## Autostart

```json
"autostart": {
  "exec": [
    { "argv": ["my-desktop", "serve"], "cwd": "~" }
  ]
}
```

Each `exec` entry starts once per server start, after the socket listens and
after any automatic restore: a plain process with no terminal and no pane.
`argv[0]` is looked up in `PATH` (no shell). `cwd` is absolute, `~` or
`~/...`, and defaults to your home directory. The program's stdout and
stderr go to the server's log, and it gets `VENOMX_SOCKET`.

With isolation off it needs no token. With `grants.isolation` on it also gets
`VENOMX_TOKEN` and `VENOMX_PRINCIPAL` for a token with the entry's `grants`
(default: `grants.interactive` without its `{session}` grants, since the
program has no session) and its optional `namespace`. The token lives as
long as the program: it is bound to the program's process, so
`grants.max_token_ttl` does not apply, and it is revoked when the program
exits. Helpers the program leaves running lose access then; they keep
running until the server stops.

An exit is logged and the program is not restarted. The server stops the
programs still running when it stops. `doctor` lists each entry and what
became of it (running, exited, could not start). Changes apply at the next
server start.

```json
"autostart": {
  "sessions": [
    { "name": "main", "tags": { "signal": "blue" }, "workspaces": [
      { "name": "code", "tree": { "axis": "cols", "ratio": 6000, "children": [
        { "argv": ["nvim"], "cwd": "~/src" },
        { "axis": "rows", "children": [ { "argv": ["zsh"] }, { "argv": ["htop"] } ] }
      ] } }
    ] }
  ]
}
```

Each `sessions` entry is a session the server creates when it starts, after
any automatic restore and before the `exec` programs, unless a session of
that name already exists: a restored session of the same name is left as
it is. Each workspace is built from its `tree` the way `workspace apply`
builds one: a split is `{axis, ratio?, children}` (`cols` side by side,
`rows` one above the other, `ratio` the first child's share in 1/10000), a
leaf is `{argv, program?, cwd?, env?, env_unset?, tags?, on_exit?, stash?,
restore?, restore_env?}`. Here `env` and `tags` are objects, and `cwd` may
be `~` or `~/...`. A tree holds at most 5 splits in depth and 32 leaves;
`config check` rejects a malformed one, and a leaf's `env`, `env_unset`,
`restore_env` and `tags` that a pane spawn would refuse. Session names are
unique among the entries. An entry's optional `tags` are set on the session
when it is created, by the `session tag` rules. A workspace that fails to
start is logged and the others are still built. `doctor` lists each entry
as created, already there or failed, with why. Changes apply at the next
server start.

## Launchpad

```json
"launchpad": {
  "cwd": "focused",
  "on_exit": "keep_failed",
  "history": 500,
  "entries": [
    { "name": "lazygit", "argv": ["lazygit"], "layer": "float", "keywords": ["git"] },
    { "name": "api logs", "cmd": "journalctl -fu api", "cwd": "~", "workspace": "logs" }
  ],
  "folders": ["~/notes", "~/src/*"]
}
```

The apps of the launchpad. An entry has a unique `name` and exactly one of
`argv` (run directly, no shell) or `cmd` (a string run with `/bin/sh -c`).
It may add `description`, `keywords` (more words a query matches), `icon` (the
glyph the top line shows before a pane running this app, up to 16 bytes of
printable characters), `cwd`,
`env`, `tags`, `layer` (`tile` or `float`), `float` (a preset), `workspace`
(a number or name), `on_exit` and `restore`.

`cwd` (per entry, else the section's) is `focused` (the working directory the
focused pane's program reports, else the session's `root` tag, else your home
directory), `session` (the `root` tag, else home), `home`, or a path (absolute,
`~` or `~/...`). An app never starts in the server's directory. `on_exit`
defaults to `keep_failed`: an app's pane goes away when it exits cleanly and
stays when it fails.

`sources` picks what is listed: `entries`, `recent` (rank by how often and how
lately you launched each app; the history keeps `history` records in
`$XDG_STATE_HOME/venomx/launchpad-history`), `desktop` (the terminal apps of
your installed desktop entries, on every OS; see [Launchpad](launchpad.md)) and `catalogue` (a few well-known
terminal apps, listed only when they are on your `PATH`).

`folders` lists project folders for the menu's folder mode, in order: each is
an absolute path, `~` or `~/...`. Its last part may be a glob, where `*`
matches any run of characters and `?` any one: `~/src/*` lists every
directory in `~/src`, sorted by name. A glob skips hidden directories unless
it starts with `.`, and only the last part may hold one. A path that is not a
directory is left out.

`venomx launchpad list --json` prints the apps best first, with their rank and
whether their program is installed (`--query` filters and ranks them).
`venomx launchpad run <id>` opens one beside the reference pane
(`--near <pane>`, else the pane you run it from; `--split beside|right|down|none`
picks the side, `beside` along its longer side by default), records the launch
and moves your screen to it. `--layer`, `--workspace` and `--stashed` override the
entry. `launchpad list --mode switch` lists sessions, workspaces and panes
instead. Another menu, such as an fzf script, can use both. The built-in menu is described in
[The launchpad](launchpad.md).
