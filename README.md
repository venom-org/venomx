# venomx

A terminal multiplexer and tiling environment that humans and agents drive through the same
verbs. One `venomx` binary serves schema-generated CLI and MCP verbs and negotiated pane streams
on a private Unix socket. The server owns PTYs, sessions, workspaces, topology and the
authoritative terminal state of every pane. State survives client disconnects. A new server
starts empty; checkpoints (on by default) bring the last layout back with `recovery restore`, or
on their own with `recovery.auto`. `venomx attach` is the screen, and `venomx tmux` is a shim for
the tmux subset agents call.

Part of [Venom](https://venom.tools). Status: **alpha**; interfaces may still change.
Documentation: [venom.tools](https://venom.tools) (source in [docs/site/](docs/site/index.md)).

Download a static Linux x86_64 binary or a macOS Apple silicon binary from the
[latest release](https://github.com/venom-org/venomx/releases/latest) (see
[Download](#download)), or build from source with the Zig version in `.zigversion` (see
[Build](#build)).

Licensed under the [MIT License](LICENSE). To report a vulnerability, see
[SECURITY.md](SECURITY.md).

## What it does

With no desktop program and one config file, venomx gives you:

- auto-tiling with numbered workspaces, floats, popups, drawers and stashed panes
  ([Keys](docs/site/keys.md), [Apps](docs/site/apps.md));
- several terminals as the screens of one session, each with its own focus
  ([Screens](docs/site/screens.md));
- direct `alt` keys, a which-key menu that lists them, a leader if you want one, and copy mode
  ([Keys](docs/site/keys.md));
- a status line of segments that programs can fill, with a tray, rules and exec sources
  ([Status line](docs/site/status-line.md));
- notifications with a centre, do-not-disturb and actions
  ([Notifications](docs/site/notifications.md));
- an app menu (`launcher`), a settings popup (`settings`) and themes
  ([Launcher](docs/site/launcher.md), [Themes](docs/site/themes.md));
- placement rules, autostart and layouts applied with `workspace apply`
  ([Configuration](docs/site/configuration.md));
- checkpoints, restore and relaunch of panes after a restart
  ([Server lifetime](docs/site/daemon.md));
- for agents: MCP, trusted commands (`run`, `run wait`), `pane capture-rows`, tags, attention,
  events and a tmux shim ([Agents](docs/site/agents.md), [tmux shim](docs/site/tmux.md));
- for programs that arrange the rest: screens, drawers, key registration and float presets
  ([Build a desktop](docs/site/desktops.md));
- optional isolation, which keeps agents apart with capability grants
  ([Isolation](docs/site/isolation.md)).

Every verb, with its flags and the grant it needs, is in the
[command reference](docs/site/reference/commands.md).

## Download

Each release has a static Linux x86_64 binary, a macOS Apple silicon (arm64)
binary and a `sha256sums.txt`. On Linux:

```sh
curl -fsSLO https://github.com/venom-org/venomx/releases/latest/download/venomx-x86_64-linux.tar.gz
tar -xzf venomx-x86_64-linux.tar.gz
install -m 755 venomx-x86_64-linux/venomx ~/.local/bin/venomx
```

On macOS (M1 and later, macOS 13 or later):

```sh
curl -fsSLO https://github.com/venom-org/venomx/releases/latest/download/venomx-aarch64-macos.tar.gz
tar -xzf venomx-aarch64-macos.tar.gz
mkdir -p ~/.local/bin
install -m 755 venomx-aarch64-macos/venomx ~/.local/bin/venomx
```

The macOS binary is not notarized: if a browser downloaded it, clear the
quarantine flag with `xattr -d com.apple.quarantine ~/.local/bin/venomx`.

Releases are cut by pushing a version tag on `main` (`v0.0.1-alpha.1`, then `v0.0.1`); the release
workflow tests the tagged commit, builds the Linux and macOS binaries, smoke-tests each on its own
platform and publishes them. Tags with a `-` become pre-releases once a stable release exists. There
is no CI on pull requests: run `zig fmt --check .` and `zig build test` locally before opening one.

## Build

Zig 0.17 (see `.zigversion`). `zig build` fetches `venom-std` and `venom-term` at the commits pinned
in `build.zig.zon`; to build against local checkouts instead, add
`--fork=../venom-std --fork=../venom-term` to any `zig build` command:

```sh
zig build
zig build test
zig build test-conformance
zig fmt --check .
```

## Quick start

```sh
venomx
```

In a terminal, the bare command joins the running session as another screen. With no session it
starts an on-demand server if none is running, creates a session named after the working
directory with your login shell, and attaches. `alt+D` (or `alt+s d`) detaches; `venomx attach`
reattaches to the most recently attached session (else the most recently created one). `exit` in
the last shell leaves the session with one empty workspace; `alt+s x` closes the session, and
closing the last one stops a server that `venomx` started. `alt+Q` stops the server.

```console
$ venomx new --name work        # always a new session, with a name
[venomx: detached from s0 (work)]
$ venomx attach                 # most recent session
$ venomx new -A --name work     # attach to "work" if it exists, else create it
$ venomx new -d -- htop         # create detached, running htop instead of the shell
```

Bare `venomx` is `new --join=true`. It joins the session this screen's name showed last, else
the one attached last, else the newest. `new` takes `--name`, `--cwd`, `-A`
(`--attach-existing=true`), `-d` (`--detached=true`) and a trailing `-- program args...`. The
shell is `$SHELL` if it is an absolute executable path, else the password database's login shell,
else `/bin/sh`, started with `-l`. `new` authorizes as the owner through the owner file; it
refuses to run inside a venomx pane (`denied.startup_context`, exit 4) unless `--nested` is given
with the pane's own `VENOMX_TOKEN` against a running server, and needs a terminal
(`unsupported.terminal`, exit 10). With no server running, it and the on-demand `session create`
also refuse below a manager's marker (`denied.startup_context`), and name the marker. Panes it
creates use `on_exit = "remove"` (so do the built-in split and new-workspace bindings), and its
session the default `on_empty = "keep"`. The last-used session is kept in
`$XDG_STATE_HOME/venomx/last-session` with the server's epoch. A first session is walked through
in [Getting started](docs/site/getting-started.md).

### Shell integration

The status line names what runs in the focused pane. A program that sets no
title (`ping`, `codex`) shows by its process name, which the daemon samples.
To show the whole command line (`ping google.com`), load the snippet for
your shell from its rc file:

```sh
eval "$(venomx shell init --shell=zsh)"     # ~/.zshrc
eval "$(venomx shell init --shell=bash)"    # ~/.bashrc (bash 4.4+)
venomx shell init --shell=fish | source     # ~/.config/fish/config.fish
```

Inside a venomx pane it sends OSC 133 marks: a prompt
mark, the percent-encoded command line before each command, and its exit
status. Outside a pane, and on a second load, it does nothing. It adds hooks
and leaves your prompt and existing hooks alone. `--json` prints
`{shell,script}` instead.

Who starts the server decides its lifetime: `venomx`/`new` start
`serve --lifetime on-demand --origin interactive`, which stops when its last session goes; a
supervisor runs `venomx serve` (persistent), which never stops on its own. Exiting the last shell
keeps the session, with one empty workspace; `alt+Q` (`server stop`) stops either kind. With
`daemon.startup = "on-demand"`, a `session create` with `VENOMX_TOKEN=@owner` from your own shell
outside venomx may also start one. Agents, MCP, `attach` and every other command never do. Config:
`daemon.interactive_start` (default `true`; `false` makes `new` fail `unavailable.not_running`
when no server runs) and `attach.on_session_end` (`"exit"` default, or `"next"` to move to the
most recent other session when the attached one ends). `doctor` reports the latched lifetime,
the origin, the startup keys and a stale last-session file. See
[Server lifetime](docs/site/daemon.md).

## Running the foundation

Start a foreground server, then create resources from another shell:

```sh
zig-out/bin/venomx serve
zig-out/bin/venomx session create --name work --json
zig-out/bin/venomx workspace create --session s0 --argv '["/bin/sh"]' --json
zig-out/bin/venomx pane split --pane p0 --axis cols --argv '["/bin/sh"]' --json
zig-out/bin/venomx session get --session s0 --json
zig-out/bin/venomx workspace get --workspace w0 --json
zig-out/bin/venomx pane capture --pane p0 --json
```

With isolation off (the default), these need no token: see [Grants](#grants) below. Commands
other than `venomx`, `new` and an owner's on-demand `session create` never start a missing
server. A persistent `serve` stays alive with no sessions, children or clients. SIGINT/SIGTERM
stops mutations, sends HUP to pane process groups, waits up to two seconds while draining
sockets, then kills surviving groups and reaps children. Linux child subreaping and bound
principals constrain authorization; they do not sandbox escaped descendants.

`workspace create` and `pane split` execute a nonempty argv directly; there is
no implicit shell. By default the child runs in the server's working directory
with the server's environment, minus inherited `*_TOKEN`, `*_PRINCIPAL`,
`VENOMX_*` and token-shaped values. Three optional parameters change that:
`--cwd` (absolute only; use `--cwd "$PWD"`, resolved physically, sets `PWD`),
`--env-unset '["NAME"]'` and `--env '[{"name":"N","value":"V"}]'`, applied in
that order, after which venomx sets `VENOMX_TOKEN`, `VENOMX_PRINCIPAL`,
`VENOMX_PANE` and `VENOMX_SOCKET` (the socket this server listens on). `VENOMX_*`
names are reserved; venomx and owner tokens are rejected; another tool's token
is accepted only alone under its own `<TOOL>_TOKEN` name. The executable is
found on the child's final `PATH`, skipping empty and relative entries, with no
shell fallback; `unavailable.spawn` carries `data.reason` (`not_found`,
`permission`, `exec_format`, `too_large`, `resource`, `other`). New errors:
`invalid_params.cwd`, `invalid_params.env` (`data.param` and `data.reason`,
never a value), `not_found.cwd`, `unavailable.cwd`. Neither cwd nor environment
appears in results, events, errors, doctor or logs, and the server zeroes its
heap on free. Failed spawn/exec or allocation cannot publish a partial workspace,
pane or layout. IDs increase independently as s0, w0 and p0 and may be consumed
by failed creation.

The core verbs are `session create|list|get|remove`, `workspace create|get|remove` and
`pane list|split|send|capture|remove|kill`; the
[command reference](docs/site/reference/commands.md) lists the rest. Every selector and value
uses named flags. `pane send --text` queues exact UTF-8 bytes without adding a newline;
`pane capture` returns the visible active screen, including spaces and physical row separators,
and `pane capture-rows` reads the history. Exited panes retain the terminal, history and
authoritative exit code or symbolic signal. Removal requires an exited pane or an empty
container. Removing a workspace's last tiled pane removes the workspace unless it is its
session's last (floats, popups and stashed panes keep it), and an `on_empty = "remove"` session
goes with its last pane. Checkpoints record `remove`.

`workspace create` and `pane split` take `--on-exit keep|remove`
(default `keep`, as above) and `session create` takes `--on-empty
keep|remove` (default `keep`). With `remove`, the server publishes
`pane.exited`, then removes the pane in a following commit (`pane.removed`
with `reason: "on_exit"`), an emptied workspace (`workspace.removed`, reason
`empty`) and an `on_empty = "remove"` session left without workspaces
(`session.removed`, reason `empty`). Removing the last session this way
stops an on-demand server. `run` panes ignore `on_exit`, restored archives
keep their recorded policy (checkpoints store it), and a pane covered by a
`pane kill` or recursive removal is left to that request. The pane snapshot
entity shows `on_exit`.

Termination is explicit and destructive. `pane kill --pane p0
[--signal SIGHUP|SIGTERM|SIGINT] [--grace-ms 2000] [--remove=true]` sends the
signal and SIGCONT to the pane's process group, SIGKILL at the monotonic
deadline, and answers only after the leader is reaped:
`{pane,outcome,removed,escalated}` plus `exit_code` or `signal`. `workspace remove`
and `session remove` with `--recursive=true` authorize write on every
descendant before any effect, seal the subtree against new children, terminate
every live pane with one shared deadline and remove the subtree in one commit.
Plain removal never signals. A leader still alive 1000 ms after SIGKILL fails
the request `timeout.terminate` (exit 7) and nothing is removed; cancelling or
disconnecting ends the request (`cancelled`) but not the termination. While a
pane terminates, `pane send`, `pane split` and INPUT frames are refused or
discarded. Leaders are pinned (observed with `waitid(WNOWAIT)`) until their
group has been swept, so a reaped or recycled PID is never signalled; see
venom-std `supervisor.Leaders`.

`workspace get` returns a validated flat preorder tree: `nodes=[]` for empty, `{kind:"pane",pane}`
leaves, or `{kind:"split",axis,first,second}` branches. `cols` splits left/right and `rows` splits
top/bottom with equal shares (the first gets any extra cell); `pane resize` moves a split's shared
ratio (see [Keys](#keys)). A split replaces its source leaf with existing pane first, new pane
second. Removal collapses the parent. Revisions start at 1 and advance with topology. Focus, scroll,
selection and host rectangles belong to each screen (see the screen, below).

### Grants

Every call is checked against the caller's grants; `venomx whoami --json` shows yours. With
`grants.isolation` off (the default, as in tmux), a process with no token and every pane you
create hold every right everywhere, so scripts and agents need no token. Only `venomx.*` ids are
reserved, and only the owner principal (`VENOMX_TOKEN=@owner`, from your own shell outside
venomx) adds or changes an exec status source.

With isolation on, callers with no token are read-only (`grants.unknown`), each pane gets
`grants.interactive` (by default: read its own session, write and spawn within its own panes),
and each principal sets ids only in its own namespace. `config set`, `audit` and changing the
layout then need `VENOMX_TOKEN=@owner` or an issued token (`grant issue`). The server reads
`grants.isolation` only when it starts. Scoped reads filter discovery and each pane; container
metadata never substitutes for a pane read grant. See [Isolation](docs/site/isolation.md).

CLI and MCP use the same schema, handlers and grant resolver. `mcp`, `docs`, `completions`,
`skill`, `doctor`, `events`, `audit`, the grant verbs and `config get|set|unset|check|reload|schema`
use the shared venom-std bundles.

### Configuration

Configuration is strict JSON at `$XDG_CONFIG_HOME/venomx/config.json`, otherwise
`$HOME/.config/venomx/config.json`, above a read-only defaults file that a distribution may ship
(the first `venomx/defaults.json` in `$XDG_CONFIG_DIRS`). Its sections are `grants`, `pane_stream`,
`log`, `daemon`, `recovery`, `run`, `attach`, `status`, `attention`, `keys`, `floats`, `screens`,
`theme`, `notify`, `clipboard`, `autostart`, `launcher` and `rules`. `config schema` lists every
field with its default and type, and `config get --json` says which layer each value came from.
`config set` and `config unset` rewrite the user file; `config reload` applies what can change live
without destroying sessions, and reports `restart_required` for the rest (such as `daemon.*` and
`grants.isolation`). [docs/example/config.json](docs/example/config.json) is a complete example that
the tests check, and [Configuration](docs/site/configuration.md) describes each section. `doctor`
reports config, transport and grants, source, retention, resource counts, tree invariants, process
supervision, pane-stream budgets, keys, status sources, recovery and more.

## Attach: the screen

```sh
zig-out/bin/venomx attach --session s0     # lowest-ID workspace first
zig-out/bin/venomx attach --pane p0        # one pane, full screen
zig-out/bin/venomx attach --pane p0 --raw=true  # host terminal passthrough
```

`attach` is the emulating screen in the same binary,
declared as an interactive local command in the generated CLI,
help, docs and completions. MCP and the agent skill omit it. It needs a
terminal on stdin and stdout (`unsupported.terminal`, exit 10 otherwise), exits 6 when no
server is listening and never starts one. Like other human clients it reads
the owner file by default; `VENOMX_TOKEN` overrides that, and
inside a managed pane the pane's own rights apply. `--name` names the screen (default
`$VENOMX_SCREEN`, else the lowest free number), and a name returns to the session and workspace
it showed last; `--take=true` takes a name over from the terminal that has it. See
[Screens](docs/site/screens.md).

`--raw=true` requires `--pane`. It negotiates VT replay, resets the host,
replays retained history and the screen, then forwards live output without
a client VT or status line. The host owns scrolling, selection and subsequent
scrollback. Input retains the host's key/mouse/paste encodings. With a leader
set, leader `d` detaches and leader leader sends a literal leader (Ctrl-B is
the 0x02 byte in raw input); with none, every key goes to the pane.

The raw tokenizer removes terminal queries and clipboard reads, including
sequences split across frames or reconnects. Clipboard writes pass only for
writers when `pane_stream.raw_clipboard` is `"external"` (default); `"off"` removes
them. Write-grant or clipboard-policy changes trigger a new snapshot before more output,
refreshing the screen's input/clipboard permissions. Overlong control strings
(above 64 KiB) are discarded through their terminator with bounded storage.

A host/pane size mismatch immediately stops passthrough and requests an
emulating VT snapshot on the same stream. After READY, that pane is drawn
cropped or letterboxed on an alternate screen. The fallback keeps VT format,
so a different server Ghostty pin is supported. It stays in emulation for the
rest of that attachment. Reconnect preserves partial tokenizer state when
resuming an offset and resets it when a fresh snapshot is required.

Raw attach measurements and reproduction commands are in
[docs/raw-attach.md](docs/raw-attach.md). The 10% throughput budget is not
met yet.

One binary connection carries CONTROL (`session.get`, the `workspace.*` event
subscription staged through its checkpoint, bound verbs) and one odd-ID
stream per displayed pane. Each stream has its own venom-term `Vt` (no query
replies, no OSC side effects), offset check, snapshot decoder and backfill:
the pane paints at `READY`, history rows still in flight show as a loading
band, a PTY gap or misplaced `RESIZE` sends `RESYNC` for that stream only,
and the old screen stays up until the new `READY`. A lost connection
reconnects for up to 5 s and resumes each stream at its applied offset.

Focus, zoom, key map, scroll position and selection belong to each screen: another screen on the
same workspace does not follow them. The server knows each screen's workspace, focused pane, zoom
and map (`screen list`, `screen.*` events) and decides which workspace it shows; scroll position and
selection never leave the screen. Splits get their shared ratio (equal by default) with a one-cell
separator; a pane larger than its rectangle is cropped around the cursor and a smaller one
letterboxed. Empty sessions/workspaces and unreadable panes show a state instead of disappearing.

### Keys

The screen takes the keys it has bound; every other key reaches the focused
pane unchanged, encoded for that pane's modes. There is no prefix: every
default is a direct `mod` chord, and `mod` is `alt` (`keys.mod`). A **bind**
is a key sequence and an action; binds live in **maps**. `root` is always on
and holds the defaults. `resize` (`alt+r`) and `lock` (`alt+escape`) are entered
by a bind: `resize` stays open until `esc` or `enter`, and `lock` passes every key to
the pane but its unlock keys. `main` is what a **leader** opens: none by
default; set `keys.leader` (`"ctrl+b"`, as in tmux) and the leader then one
key runs a `main` bind, and the leader twice sends it to the pane. Keys are
Kitty names joined with `+` (`ctrl+a`, `alt+shift+left`, `%`), and sequences
are separated by spaces.

A sequence such as `alt+w n` is a level. After a pause (`keys.menu_delay_ms`,
600; 0 shows it at once) the which-key menu lists the next keys, in columns.
It takes no focus and changes no pane, and a faster key never sees it. `esc`
cancels and clears this screen's selection, `backspace` goes up one level,
and an unbound key cancels and is swallowed. `alt+/` lists every active bind
of every map, filtered as you type. The default binds, resize mode and copy
mode are in [docs/site/keys.md](docs/site/keys.md).

On a focused float the resize keys don't send `pane.resize`: the screen resizes
the float itself by a cell (right/down grow, left/up shrink, top-left fixed) and
sends `pane.place` with the geometry in cells (`anchor = top_left`, `x`/`y` from
the workspace area's corner). Dragging a float's title line moves it and dragging
a side or bottom border resizes it the same way, previewed locally and placed on
release.

`pane.resize {pane, direction, cells}` moves the divider of the pane's nearest
split on that axis, in that direction. Split ratios are shared, so every screen
follows, and each draws the same share of its own viewport. It needs `write` on
the pane's workspace. It stops at a child's minimum, one cell per pane and separator
it holds, and never moves against the direction; `moved` says how far it went
(0 with no event when nothing can move). `cells` counts on the panes' PTY sizes, so
on a narrower screen a press can draw no change. A split that would leave a child
below its minimum moves that ratio just far enough, taking the cells from the
other side only, which keeps its own minimum; the ratio goes back to equal only
when the viewport can't hold both. Ratios appear as
`ratio` on a split node in `workspace.get` and `workspace.layout_changed`, in 1/10000 of
the split for its first child, and only when not equal. Checkpoints
keep the ratios, so a restored split draws the same shares.

More binds come from config (`keys`) and from programs, which register theirs
at run time with `keys register` (the registered layer). With isolation off (the default) any
process may register under any name but `venomx`:

```console
$ venomx keys register --name ci \
    --binds '[{"map":"main","keys":"v r","label":"rerun","exec":["ci","rerun","--pane","{pane}"],"when":[{"key":"job","value":"build"}]}]' \
    --labels '[{"map":"main","keys":"v","label":"ci"}]' \
    --bind daemon --json
{"name":"ci","layer":"registered","shadowed":[]}
```

`when` uses a tag the program sets itself. The `owner` tag would not do: it is
the namespace of whoever created the pane, such as `venomx` for a pane made with the owner's
credentials or `user` for one made by a script with no token.

With isolation on, registering needs `write` on `keys:root` (`popup:global` for
`floats register`), which a pane does not hold, and the name is checked:

| Caller | Names (`keys register`, `keys unregister`, the `<namespace>.` of `floats register`) |
|---|---|
| The `owner` principal | Any except `venomx` |
| Any other principal | Its own namespace only, else `denied.namespace` |

This tests the principal, not the namespace, so a pane the owner created gains
nothing from the first row. The owner registers a program's binds with
`VENOMX_TOKEN=@owner` from a shell outside venomx, or issues the program a token with a
namespace of its own (`grant issue --namespace ci`).

In config, a map is an object of binds, from key text to an action name,
`false` (unbind), or an object with `do` or `exec`:

```json
"keys": {
  "leader": "ctrl+b",
  "root": { "mod+g": { "exec": ["lazygit-float", "{pane}"], "label": "lazygit" } },
  "main": { "m z": { "do": "zoom", "label": "zoom it" } },
  "maps": {
    "mine": { "c": { "do": "pane.attention", "args": { "pane": "{pane}", "clear": true } } }
  },
  "labels": { "main": { "m": "mine" } }
}
```

[Configuration](docs/site/configuration.md#keys) describes every field. A bind's `do` is a screen
action, a verb (sent with the screen's own identity) or `map <name>`; `exec`
is an argv the screen runs with no shell, stdin and output on the null device,
and no venomx token in its environment (a failure shows in the status line); a registered
bind may instead set `emit: true`, which sends its registrant `keys.invoked`.
`{pane}`, `{workspace}` and `{session}` of the focused pane, and `{ticket}` (a single-use
screen ticket), replace whole argv elements or whole JSON string values; spliced
placeholders are rejected.
`{pane?}`, `{workspace?}` and `{session?}` drop out when there is no value. For
one key in one map, user config beats the defaults file
(`$XDG_CONFIG_DIRS/venomx/defaults.json`), which beats registered
binds, which beat the built-in ones. `config check` fails on two binds of one
map that overlap, and `keys register` fails `conflict.key` on a key another
registrant holds. `keys list --json` shows every bind with its source and
state; `doctor` reports overridden binds and root binds a terminal without
the Kitty keyboard protocol cannot send. Registered binds follow `bind`
(`connection` by default) and emit `keys.changed`; screens reload on it. An
owner-registered `--bind daemon` registration has no expiry: it lasts until
`keys unregister` or until the server stops, and is not checkpointed. One from
any other principal also goes when that principal is revoked or expires.
Registering a name already in use replaces everything it registered. To keep
binds no registrar can change, put them in your config.
Presets from `floats register` follow the same rules.

The built-in binds' verbs are checked against the manifest at compile time. Verb binds are
sent with the screen's own identity, so they get the same authorization as
CLI/MCP calls. Keys are encoded using the focused pane's emulator modes
(legacy, DECCKM, keypad, modifyOtherKeys and kitty keyboard). Host terminals
that support kitty keyboard reporting supply modifiers, repeats and releases;
legacy hosts supply the information available in their ordinary key bytes.
A lone host Escape waits 25 ms for the rest of a possible escape sequence.

Mouse reports go to the pane under the pointer when it enables tracking,
with coordinates relative to that pane. A button gesture stays with its
starting pane. Otherwise the wheel scrolls locally and a left drag selects
and copies with OSC 52. Hold **Shift** at the start to force local scrolling
or selection. Typing and program mouse input return the pane to its live
screen. Pixel mouse mode uses host cell dimensions when available; without
them, the screen reports that mouse encoding is unavailable.

The screen enables bracketed paste on the host. Paste content bypasses
keybindings and stays bound to the pane where the paste began; it is wrapped
only if that pane enables bracketed paste. A paste fits in one INPUT frame
when possible, with larger pastes split at the negotiated frame limit.
Pastes in the local command prompt are discarded. Watchers send no input.
The raw attach path continues to forward the host's original encodings.

`zig build test` runs the screen against the real stream server in memory
(backfill, pending rows, gap and resize resync, resume, removal, topology,
local scroll/selection) and `test/attach.py`, which drives two real attach
processes on PTYs and reads their screens through a test-only Vt helper.

## Status line

Every part of the status line is a segment you can move, hide or re-template in `status`. The
lists set the drawing order on each side. When the line is short, `priority` decides what goes
first, across all three sides:

```json
"status": {
  "position": "top",
  "left": ["venomx.session", "venomx.workspaces", "venomx.panes", "venomx.pane"],
  "center": ["venomx.clock"],
  "right": ["venomx.message", "venomx.notify", "venomx.tray", "venomx.attention"],
  "unlisted": "show",
  "segments": [
    { "id": "venomx.panes", "panes": "focused", "format": "{pane.process} <{pane.id}>" },
    { "id": "venomx.clock", "format": "{clock:%a %d %H:%M}" },
    { "id": "venomx.pane", "format": "{pane.tag.branch|}" },
    { "id": "user.host", "text": "devbox", "side": "left", "priority": 20 },
    { "id": "ci.jobs", "priority": 70, "click": { "do": "zoom" } },
    { "id": "user.battery", "exec": { "argv": ["battery-status", "--short"], "every_ms": 30000 }, "group": "tray" }
  ]
}
```

`"unlisted": "hide"` draws only the listed segments. The `venomx.panes` entry shows only the
focused pane, process then ID; `ci.jobs` changes another program's segment and gives it a click
(a key-bind target, run as the clicking screen). Templates take `{name[:spec][|fallback]}` and
`[...]` groups, dropped when a variable inside is empty. Segments in `"group": "tray"` are drawn
by `venomx.tray`. `:toggle-segment <id>` in the command prompt hides or shows one on this screen.

Programs fill segments in three ways:

- **`status set`** from a connection (`--id <namespace>.<name> --text ..`, with `--side`,
  `--group`, `--icon`, `--click`, `--ttl-ms`, `--pane`). Without `--ttl-ms`, `--pane` or
  `--bind daemon`, the segment goes when the connection closes.
- **Rules** turn events into a segment, so a program doesn't need to keep a connection open. A
  rule only sees events its principal can read, and needs `--ttl-ms`, `--clear-on` or both:

  ```console
  $ venomx status rule set --id ci.failed --on '["command.finished"]' \
      --match '[{"key":"exit_code","op":"ne","value":"0"}]' --clear-on '["command.started"]' \
      --format '✕ {event.command} {event.exit_code}' --style danger --ttl-ms 5000 --json
  {"id":"ci.failed","revision":1}
  ```

  Config rules are `status.segments` entries with a `rule` and a `format`.
- **Exec sources** (`user.battery` above) run a command from the config files and show the last
  line of each run (`every_ms`), or every line while it keeps running. The child runs with no
  shell and **no** venomx token. Only the owner principal may change an exec entry with
  `config set`, whatever the isolation mode.

`status.hide` and `status.priority` are gone: `config check` rejects them with
`invalid_params.config_key`; use a `segments` entry with `"show": false` or `priority`.
[Status line](docs/site/status-line.md) has the variables, styles, the tray and every field.

## Benchmark against tmux, zellij and tuios

```sh
zig build bench-compare -Doptimize=ReleaseFast                  # all installed, 5 trials
zig build bench-compare -Doptimize=ReleaseFast -- --data sgr --report sgr.json
python3 test/muxbench.py --compare old.json new.json            # deltas, >10% regressions marked !
```

`test/muxbench.py` drives each multiplexer the way a user would: its real
client runs on a PTY that the harness owns. The harness acts as the host
terminal: it drains the output and answers DA, CPR, OSC 10/11, size and
DECRQM queries, but draws nothing. Every pane runs the same program through
`$SHELL`, so each tool keeps its default config and layout. tmux runs with
`-f /dev/null`. zellij runs without its one-off screens (tips, release
notes, setup) and without writing session data to disk. tuios uses
`new --detach` followed by `attach`, because an attached `new` opens with
no workspace.

Each trial starts from scratch, in its own HOME and XDG directories. The
first trial is a warmup and isn't counted. The harness reports these
metrics:

- startup time, until the pane's first text shows
- keystroke-to-echo latency (median and p90)
- `--mib` flood throughput, as plain ASCII or as SGR-heavy text (`--data`)
- CPU time (`schedstat`) and PSS, summed over each multiplexer's client and
  server processes

Multiplexers that aren't installed are skipped. `--mux`, `--tmux`,
`--zellij` and `--tuios` choose which ones run and which binaries they use.
The numbers measure the multiplexer, not a terminal emulator. tmux and
venomx keep 2000 lines of history by default, zellij 10000. This command
is timing-based, so `zig build test` doesn't run it.

## Events

`events --json` uses the shared Venom event envelope, source-qualified cursors,
authorized snapshots, replay, checkpoints and cancellation. Filters are exact
resources; a session filter does not subscribe to descendant panes/workspaces.
Use `--types '["workspace.*"]'` with no resource filter to discover new workspaces.
Stage snapshot chunks until the final chunk and checkpoint, then apply live
changes. Current empty containers appear even without retained create events.

The manifest extends the shared event data descriptor without changing any
existing field type. The lifecycle events are:

| Type | Resource | Data | Snapshot entity |
|---|---|---|---|
| `session.created` | session | session, name, tags | session: session, name |
| `session.removed` | session | session, reason (`empty` for an `on_empty` cascade) | disappears |
| `workspace.created` | workspace | workspace, session, name, number, revision, nodes | complete workspace |
| `workspace.layout_changed` | workspace | workspace, session, revision, nodes | complete workspace |
| `workspace.removed` | workspace | workspace, session, reason (`empty`) | disappears |
| `pane.terminating` | pane | pane, requested_signal | pane gains `terminating: true` |

Others report renames, tags, attention, process names, moved and stashed panes, screens, key
binds, status, notifications, runs, principals, recovery and `server.stopping`.
`venomx protocol --json` lists every verb and event of this build by group, and
[Agents](docs/site/agents.md#events) shows how to follow them.

`pane.created` also carries the pane's `tags` (additive) so
attached screens match `when` tables without a resync. Workspace creation
publishes workspace.created then pane.created; splitting
publishes pane.created then workspace.layout_changed. Pane removal publishes
observation cleanup, pane.removed, then workspace.layout_changed. Recursive
removal publishes, per workspace in ascending ID, each pane's cleanup and
pane.removed in ascending ID, then workspace.removed, and session.removed last.
Removed resource metadata stays available for authorization of retained
events and is freed once no retained event refers to it. Root-process
exit finishes the observed command and clears transient program status before
pane.exited, without changing topology. OSC 7501/133 observations come only
from the authoritative Vt, never from attached clients; they cannot grant
rights or establish trusted execution results. Program status retains at
most 64 records per pane with least-recently-updated eviction. Done/error/idle
records survive prompts and process exit; RIS clears all observations.

## Pane-stream component

The `pane-stream` build module implements the daemon side of the pane-stream protocol.
It imports venom-term's headless `vt` module; no renderer is loaded. The
installed daemon embeds it alongside the schema dispatcher.

- `Server.init(allocator, source)` borrows the daemon's lifetime
  `venomx/<uuid>` identity. `createPane(size)` allocates monotonically
  increasing IDs. `pane.spawn(argv)` owns the PTY and child process;
  `pane.vt` is the authoritative terminal for capture and agent queries.
- Install `server.handler()` on `proto.Server`, negotiate
  `venomx.pane_stream`, and set `server.control` to the product's
  `proto.Dispatcher.handler()` to share binary CONTROL and NDJSON traffic.
  Set `authorize` to the product's pane-scoped grant resolver. The default
  grants read only; no client-provided JSON can make a watcher a writer.
- Call `server.pump(monotonic_ms)` around `proto.Server.poll(...)` on one
  reactor thread. Include PTY readability, pending PTY input writability,
  socket work and held resize deadlines in the owner's wait set. A short
  bounded socket poll also works; no threads or hidden timers are created.
  Never block that thread writing a client. Each pump services every PTY,
  then queues at most one frame per empty connection, rotating pane streams.
  Destroy the transport before the component so disconnect callbacks run
  while its borrowed connections and streams are alive.
- `removePane` queues CLOSE after any in-flight frame drains, refuses new
  attaches and releases the pane after its final attachment closes. Process
  exit retains the pane for snapshots until explicit removal.
- `pane.observers` forwards validated OSC 7501 and OSC 133 observations from
  the authoritative parser. Strings are borrowed during the callback;
  observers must not reenter the same Vt. The product owns event publication.

Each pane retains a bounded ring of raw output with ordered resize markers.
Clients have independent cursors into it. Snapshot prefixes and history are
owned per stream and emitted lazily; live bytes take priority over history.
History records too large for the negotiated frame limit, or beyond the
requested row budget, end backfill early with LAST. Epoch changes end it
with LAST|ABORTED. Repeated overflow encodes at most one snapshot per second.
A `vt` snapshot uses a ground-state offset and waits if its unfinished
sequence is older than the retained ring.

`stream.Config` has the protocol defaults and validation. `pane.reconfigure`
changes the policy at the next activity and ring storage at the next PTY
feed. The embedding product exposes these fields through its JSON config
and the config verbs. No-client panes continue to read, emulate and retain output.
Input and terminal query replies enter one bounded, nonblocking queue;
input frames cannot interleave. Host colors come from the active writer,
then the latest writer that reported colors, and never from a watcher.

Tests cover two clients, overflow isolation and resync, offset resume with
resize replay, stale resume fallback, ghostty prefix/history restoration,
epoch aborts, VT continuations, input grants and ordering, size policies,
host colors, config validation/reload, and two real Unix socket clients
sharing a shell PTY through exit. All use `std.testing.allocator`.

`zig build test` also runs the installed binary through headless socket
acceptance (including two clients, detach/reattach, split/removal, scoped
grants, spawn rollback, OSC ordering and shutdown) and the packaged
venom-std agent-contract suite using its event-only stream profile. Resource
creation and layout tests inject allocation failures with the testing
allocator and check for leaked state, PTYs, children and principals.

## Benchmark results

Measured with `test/muxbench.py` (see *Benchmark against tmux, zellij and
tuios* above): 200×50 pane, 16 MiB flood, 5 trials, medians, ReleaseFast
venomx. AMD Ryzen 7 9800X3D (performance governor), Linux 7.3; tmux 3.8,
zellij 0.46.1, tuios 0.13.3. Each tool runs with its default config. Echo latency is ranked
by p50.

**SGR-heavy flood** (256-colour foreground plus bold/dim on every word)

| metric | better | venomx | venomx rank | tmux | zellij | tuios |
|---|---|---|---|---|---|---|
| flood throughput (MiB/s) | higher | 106.7 | 2nd | 25.3 | **113.0** | 87.5 |
| flood CPU (s) | lower | 0.24 | 2nd | 0.45 | **0.18** | 0.46 |
| startup (ms) | lower | **15.8** | best | 21.0 | 105.1 | 68.4 |
| echo latency p50 / p90 (ms) | lower | 0.59 / 0.63 | 2nd | **0.32 / 0.40** | 0.63 / 0.70 | 1.62 / 1.70 |
| idle memory, PSS (MiB) | lower | 15.1 | 2nd | **4.4** | 57.8 | 83.5 |
| memory after flood (MiB) | lower | 22.8 | 2nd | **6.6** | 96.2 | 124.6 |

**Plain ASCII flood**

| metric | better | venomx | venomx rank | tmux | zellij | tuios |
|---|---|---|---|---|---|---|
| flood throughput (MiB/s) | higher | 216.5 | 2nd | 77.9 | **509.7** | 197.7 |
| flood CPU (s) | lower | 0.11 | 2nd | 0.19 | **0.06** | 0.21 |
| startup (ms) | lower | **15.7** | best | 19.4 | 104.7 | 69.0 |
| echo latency p50 / p90 (ms) | lower | 0.60 / 0.65 | 2nd | **0.35 / 0.40** | 0.64 / 0.72 | 1.62 / 1.68 |
| idle memory, PSS (MiB) | lower | 15.1 | 2nd | **4.5** | 58.3 | 85.0 |
| memory after flood (MiB) | lower | 22.4 | 2nd | **5.9** | 78.6 | 109.8 |
