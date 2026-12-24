---
title: Agents
description: Drive venomx from Claude Code, Codex, opencode or a script, over the CLI or MCP.
order: 130
section: Agents
---

Everything you can do from the keyboard, an agent can do with a verb. The CLI
and MCP share one schema, one set of handlers and one permission check, so
pick whichever the agent speaks.

Claude Code, Codex and opencode appear on this page as third-party agents
venomx works with; the commands shown for them are their own. Any program
that runs a command or speaks MCP drives venomx the same way.

## Connecting an agent

### Over MCP

`venomx mcp` serves every verb as an MCP tool on stdin and stdout. For Claude
Code:

```sh
claude mcp add venomx -- venomx mcp
```

For any other client, the command is `venomx mcp` with no arguments. Tool
names are the wire names with the dots encoded (`pane.send` is `pane_dsend`);
the [command reference](reference/commands.md) lists each one.

MCP calls never start a server. Streams such as `events` are buffered to 1024
items (or 1 MiB) through MCP; use the CLI for a long-running stream.

### Over the CLI

`venomx --help` lists the groups a person types. The groups agents and
clients use (`events`, `floats`, `popup`, `keys`, `screen`, `grant`,
`whoami`, `audit`, `mcp`, `skill`) are left out of that list but work the
same: `venomx keys --help` shows their commands, and the
[command reference](reference/commands.md) lists every one.

Every command takes `--json`: stdout then holds only the result, or
`{"error":{"code":...}}`, and the exit status tells the error class. Match
`error.code` and the exit status, never the English message.

| Exit | Meaning | Exit | Meaning |
|---|---|---|---|
| 0 | success | 6 | `unavailable` |
| 1 | `failed` | 7 | `timeout` |
| 2 | `invalid_params` | 8 | `cancelled` |
| 3 | `not_found` | 9 | `protocol` |
| 4 | `denied` | 10 | `unsupported` |
| 5 | `conflict` | 11 | `internal` |

Every parameter is a named flag (`--pane p0`). A boolean takes `--name` alone
(true), `--name=true` or `--name=false`; arrays and objects take one JSON
value; a value that starts with `-` needs `=`.

### The skill

`venomx skill` prints a SKILL.md generated from the schema: how to call
venomx, the rules about grants, and every verb. Install it where your agent
looks for skills:

```sh
venomx skill install --target claude-code     # or codex, opencode
```

## A session for an agent

```console
$ venomx session create --name agents --json
{"session":"s0","name":"agents"}
$ venomx workspace create --session s0 --name build --cwd "$PWD" --argv '["/bin/sh"]' --json
{"pane":"p0","workspace":"w0","session":"s0","number":1,"principal":"g1","pid":41200}
$ venomx pane split --pane p0 --axis cols --argv '["/bin/sh"]' --json
{"pane":"p1","workspace":"w0","session":"s0","principal":"g2","pid":41202}
```

`workspace create` and `pane split` run their argv directly: there is no
implicit shell. `--axis cols` puts the new pane on the right, `rows` below.
A new process starts in the directory its session's `root` tag names,
when that is an existing directory, else in the server's working directory
(a global popup, in no session, always starts there). It gets the server's
environment, minus anything that looks like a token; set `--cwd` (absolute),
`--env '[{"name":"N","value":"V"}]'` and `--env-unset '["NAME"]'` to change
that. venomx then sets `VENOMX_TOKEN`, `VENOMX_PRINCIPAL`, `VENOMX_PANE` and
`VENOMX_SOCKET` in the child.

A session can hold variables of its own, which every pane later started in
it gets, the shells you open by hand and its drawers included:

```console
$ venomx session env --session s0 --env '[{"name":"PROJECT","value":"payments"}]' --json
{"session":"s0","env_names":["PROJECT"]}
$ venomx session env --session s0 --env-unset '["PROJECT"]' --json
{"session":"s0","env_names":[]}
```

They go on top of the server's environment, and a start command's own
`--env-unset` and `--env` come after them, so the command wins. Panes already
running keep their environment. Setting them needs write and spawn on the
session.

Session variables are written to disk in checkpoints (mode 0600) with their
session, so they come back on restore and reach the panes relaunched then.
Keep secrets out of them: a name ending in `_TOKEN` or `_PRINCIPAL`, or a
value that looks like a token, is refused (`invalid_params.env`, reason
`credential`). Because they reach every later pane, a session can't set the
names that change what a program loads or runs: `LD_*`, `DYLD_*`, `PATH`,
`BASH_ENV`, `ENV`, `PROMPT_COMMAND`, `SHELLOPTS`, `BASHOPTS`, `ZDOTDIR`,
`BASH_FUNC_*`, `NODE_OPTIONS`, `PYTHONPATH`, `PYTHONSTARTUP`, `PYTHONHOME`,
`PERL5OPT`, `PERL5LIB`, `RUBYOPT`, `RUBYLIB`, `GIT_SSH`, `GIT_SSH_COMMAND`,
`GIT_CONFIG*`, `GIT_EXEC_PATH`, `GIT_DIR`, `GIT_ASKPASS`, `SSH_ASKPASS` and
`SUDO_ASKPASS` are refused with reason `reserved` (a start command's own
`--env` may still set them, and `--env-unset` on the session may remove
them). A session holds at most 64 variables of at most 262144 bytes in all
(name + value + 2 each). A start command's own `--env` has the same bound of
its own, so a pane's environment can carry up to twice that on top of the
server's; one too large for the system to start fails with
`unavailable.spawn`, reason `too_large`, and starts nothing. `session get`
lists their names (`env_names`) and `session.env_changed` announces a
change, never a value.

`pane list` shows a pane's `cwd` when its program reports one with OSC 7
(most shells can) and the report names this host. `--cwd-from p1` on any
command that starts a pane starts it there instead; without a report it
uses, for a shell, its process's working directory, else the directory `p1`
started in, else the session's `root` tag, else the server's directory. It
needs read on `p1` and can't be combined with `--cwd`. The new-pane keys of `venomx attach` pass the
focused pane.

A program asks about its own pane with `pane get`: inside a pane it needs no
`--pane`. It prints that pane's `pane list` entry (ids, `layer`, tags,
title, attention, `cwd`, and `focused_by`: the screens whose focused pane it
is) plus its size in cells and the screens viewing it.
Outside a pane, `--pane` is required.

```console
$ venomx pane get --json
{"pane":"p1","workspace":"w0","session":"s0","title":"","argv0":"sh","process":"sh","title_current":false,"exited":false,"tags":[{"key":"app","value":"sh"},{"key":"owner","value":"user"}],"attention":"none","layer":"tile","on_exit":"keep","pid":41202,"start":2179534,"cols":80,"rows":24,"screens":["scr0"]}
```

`workspace apply` builds a whole workspace in one call from a split tree. A split
is `{"axis":"cols"|"rows","ratio":N,"children":[first,second]}`, with `ratio`
the first child's share in 1/10000; a leaf takes the same fields as
`pane split` (`argv`, `cwd`, `env`, `tags`, `on_exit`) plus `"stash":true` to
start it hidden:

```console
$ venomx workspace apply --session s0 --name build --json --tree '{"axis":"cols","ratio":6000,"children":[{"argv":["/bin/sh"]},{"axis":"rows","children":[{"argv":["/bin/sh"]},{"argv":["/bin/sh"],"stash":true}]}]}'
{"workspace":"w1","session":"s0","panes":[{"path":"0","pane":"p2"},{"path":"1.0","pane":"p3"},{"path":"1.1","pane":"p4","stashed":true}]}
```

`workspace get` returns the tree the other way round, as a flat preorder list
of `nodes`: `{"kind":"pane","pane":"p2"}` leaves and
`{"kind":"split","axis":"cols","first":1,"second":2}` branches, whose `first`
and `second` index into the list. A split carries `ratio` only when its
shares are not equal. A split puts the existing pane first and the new pane
second; removing a pane collapses its parent. The workspace's `revision`
starts at 1 and goes up with every change to its tree, and
`workspace.layout_changed` events carry the same `nodes`.

`pane open` starts an app without saying where, and venomx places it:

```console
$ venomx pane open --session s0 --argv '["htop"]' --json
{"pane":"p5","workspace":"w0","session":"s0","principal":"g6","pid":41230,"layer":"tile"}
```

Run from inside a pane, it needs no `--session`: it opens in the caller's
workspace. Otherwise it uses the workspace that the session's most recently
active screen shows, else the session's lowest one, or starts a workspace
when the session has none. In that workspace it splits the largest tiled pane
along its longer side (a cell counts as twice as tall as wide), the new pane
second; `--axis cols` or `--axis rows` picks the side instead. `--near`
(tags) splits the largest matching pane instead, `--pane p1` splits `p1`,
and `--screen right` opens on the workspace that screen shows.
A [placement rule](configuration.md#placement-rules) in the config may pick
the layer, float, workspace or screen the call leaves out.
`--workspace` names a workspace by ID or by name (a missing name is created),
`--layer float` or `--float <preset>` opens it as a float, and
`--stashed=true` starts it [minimized](layout.md#minimizing-a-pane): it runs, takes
no focus, and the status line lists it until someone brings it back. The result names the pane's `layer`.

A launchpad started from a key passes the key's screen ticket with
`--ticket`. The new pane then belongs to that screen, not to the launchpad: it
opens in the ticket's session and workspace, it is checked against the
screen's rights and gets the grants of a pane opened from the screen's keys,
and it keeps running with its token after the launchpad exits. A ticket is
spent once and lasts 10 seconds.

`pane split --ratio` sets the source pane's share of a new split,
`pane swap --pane p0 --with p1` exchanges two panes of a workspace, and
`pane flip --pane p0` turns the split holding a pane between side by side and
stacked, keeping its ratio unless a side would then be too small for its
panes.

`pane move --pane p1 --workspace w2` moves a pane to another workspace, given
by ID or by number (`--workspace 3`, in the pane's session or in `--session`;
an unused number is created). A tiled pane is tiled there like a new pane of
`pane open`, a float keeps its geometry. The workspace it leaves goes when it
is empty and no screen shows it, unless it is the last of a session the pane
leaves. The move fires `pane.moved` with
`from_workspace` and `to_workspace`. In a key bind,
`{"do": "pane-to-workspace", "args": {"workspace": 3}}` moves the focused
pane; `pane-to-next-screen` moves it to the workspace the next screen shows
([Screens](screens.md#moving-across-screens)).

By default an exited pane stays, with its screen and exit status, so you can
read what happened. `--on-exit remove` removes it instead, and
`--on-exit keep_failed` removes it only after exit code 0, so a crash stays
visible and a clean quit closes the pane. A session stays when its last pane
goes, with one empty workspace, unless it was created with
`session create --on-empty remove`: then it is removed with its last pane.

## Type and read

```console
$ venomx pane send --pane p0 --text $'make test\n' --json
{"bytes":10}
$ venomx pane capture --pane p0 --json
{"text":"$ make test\n..."}
$ venomx pane capture-rows --pane p0 --tail 50 --json
```

`pane send` writes exactly the bytes you give it; add the newline yourself.
`pane capture` returns the visible screen. `pane capture-rows` reads
scrollback as plain lines, paged: `--tail N` for the newest rows, or
`--epoch`, `--start` and `--end` to walk the whole history. A resize or clear
starts a new epoch, and a page from an old one fails `conflict.epoch`.

## Run a command and wait for it

For a command whose result matters, use `run` instead of typing into a shell.
The exit status comes from the server's wait on the process, not from parsing
a screen:

```console
$ venomx run --key build-1 --session s0 --shell 'zig build test' --json
{"run":"r0","pane":"p2","workspace":"w1","session":"s0","reused":false,...}
$ venomx run wait --run r0 --timeout-ms 60000 --json
{"run":"r0","state":"completed","outcome":"failed","exit_code":3,"output":{"lines":[...]},...}
```

- `--key` makes retries safe: the same key with the same parameters returns
  the same run (`"reused": true`) instead of starting it twice.
- `--argv` runs a program directly; `--shell` runs `/bin/sh -c` explicitly.
- `--session` runs it in a new workspace; `--pane` with `--axis` splits it next
  to a live pane.
- `run wait` exits with the command's own status (128 plus the signal, 124
  for a deadline, 125 for any other end). Keep `--timeout-ms` at or
  below 60000 and loop on `timeout.wait`: a wait that times out never stops
  the command.
- `--deadline-ms` kills the command after that long. `run cancel` stops it
  now.
- The result keeps the last 100 rows of output (`--output-rows`); read more
  with `pane capture-rows`.

## Grants and tokens

Each pane gets its own principal, and its process receives a `VENOMX_TOKEN`
for it. What a caller may do depends on
[isolation](isolation.md):

- **Off (the default):** your processes, in a pane or outside venomx, hold
  every right everywhere, as in tmux, `respond`, `files` and `admin`
  included.
- **On:** a caller venomx does not know can only read, and a pane may read
  its own session but write and spawn only within itself and what it
  created.

Turn isolation on before you let agents work next to your own shells.

| Right | Allows |
|---|---|
| `read` | Queries, events, pane contents |
| `write` | Changing resources, sending input, killing panes |
| `respond` | Answering other principals' approvals |
| `files` | Host files outside venomx, such as `skill install` |
| `spawn` | Starting processes, issuing tokens |
| `admin` | Everything, including `config set` and `audit`. On one resource (`config:root`), everything on it only |

A grant is a right on a scope: `*`, a kind (`pane:*`), one resource and
everything inside it (`session:s0`), `self`, or `path:<dir>` for `files`.
Grants only narrow: a pane can give the panes it creates, and the tokens it
issues, at most what it holds.

```console
$ venomx grant issue --grants '[{"right":"read","scope":"session:s0"}]' --ttl 600 --label watcher --json
{"principal":"g4","token":"vnt1.venomx.g4.…","expires":"2026-11-12T16:36:02Z"}
$ venomx whoami --json
$ venomx grant list --json
$ venomx grant revoke --principal g4
```

The token is shown once. Hand it to another process as `VENOMX_TOKEN`.
Revoking a principal revokes everything it issued.

You are the **owner**. Your screen authenticates through a private
owner file next to the socket. With isolation off a CLI call needs no token.
With it on, `VENOMX_TOKEN=@owner` makes a call from your own shell, outside
any pane, as you. Agents must never use `@owner`: they work with the token
of the pane they run in, or one you issued them.

## Events

```sh
venomx events --json                                  # snapshot, then follow
venomx events --types '["workspace.*"]' --json           # new workspaces anywhere
venomx events --resources '["pane:p0"]' --follow=false --json
```

The stream starts with a snapshot of current state, then a checkpoint, then
live changes, as NDJSON. Each item has a cursor; pass it back with `--after`
to resume. You only see events for resources you can read.

Session, workspace and pane lifecycle events (`session.created`,
`workspace.layout_changed`, `pane.exited`, `pane.removed`, ...) come from the
server. With [shell integration](getting-started.md#shell-integration) or a
program that speaks OSC 133, panes also report `command.started` and
`command.finished` with the exit code. Programs can report their own status
with OSC 7501.

Filters match resources exactly: a session filter does not include that
session's workspaces and panes. To see new workspaces, filter on
`--types '["workspace.*"]'` with no resource filter. Lifecycle events come in
a fixed order:

- `workspace create`: `workspace.created`, then `pane.created`.
- `pane split`: `pane.created`, then `workspace.layout_changed`.
- Removing a pane: `pane.removed`, then `workspace.layout_changed`.
- Recursive removal: for each workspace in ID order, each pane's
  `pane.removed` in ID order, then `workspace.removed`; `session.removed`
  last.
- A pane being killed fires `pane.terminating` first. A pane removed by its
  `on_exit` policy fires `pane.exited`, then `pane.removed` with
  `reason: "on_exit"`; a workspace or session that empties and goes with it
  fires its `*.removed` with `reason: "empty"`.

`pane.created` carries the pane's tags. `venomx protocol --json` lists every
verb and event of the build you run, without a server; `venomx protocol get
--json` asks the running server.

A screen is one attached terminal. `venomx screen list --json` lists the
screens you can read: id (`scr0`), name (`venomx attach --name left`, else
`1`, `2`, ...; see [Screens](screens.md)), session, workspace, terminal
size, focused pane, whether its host terminal has focus, the pane it
zooms (`zoom`) and the key map it is in (`map`, e.g. `resize`; omitted when
none). `screen.attached` and `screen.detached` report screens coming and going,
`screen.workspace_changed` a screen showing another workspace (`screen show`
puts one on a screen), `screen.focus_changed` (`screen`, `session`,
`workspace`, `pane`, `host_focused`) a screen's focused pane or host focus
changing, `screen.zoom_changed` (`screen`, `session`, `workspace`, `pane`)
a screen zooming a pane or unzooming, `screen.map_changed` (`screen`,
`session`, `workspace`, `map`) a screen entering or leaving a key map, and the
snapshot holds one `screen` entity per screen. A screen moved to
another session keeps its id and fires `screen.moved`, not a detach.

`venomx workspace list --json` lists the workspaces of your session (the one
your pane or screen is in, else the one the most recently active screen
shows; `--session` picks another) in number order: id, name, stable number,
pane count and the screens showing each (id and name).

## Tags

Tags describe a pane for key binds and status segments:

```sh
venomx pane tag --pane p1 --set '[{"key":"role","value":"agent"}]'
```

A pane holds up to 16. The `owner` tag (the namespace of whoever created the
pane) is set by the server and is read-only.

Every pane has an `app` tag: the app it runs. Give it in the creation
call's `tags` (`{"key":"app","value":"notes"}`); without one, the server
sets it to the basename of `argv[0]` without a login shell's leading `-`
(`/usr/bin/nvim` gives `nvim`, `-zsh` gives `zsh`), cut to 128 bytes. It is an
ordinary tag afterwards: `pane tag` may change it, and a relaunched kept pane
keeps it. So a creation call takes at most 14 other tags without `app`, 15
with it. The workspace picker lists a workspace's panes by `app`.

Sessions take tags by the same rules, and can be renamed:

```sh
venomx session tag --session s0 --set '[{"key":"area","value":"home"}]'
venomx session rename --session s0 --name home
```

## Ask for the human

```sh
venomx pane attention --pane p1 --level warn --reason "needs review"
venomx pane attention --pane p1 --clear=true
venomx notify post --summary "tests are green"
```

Attention marks the pane on every screen and never moves anyone's
focus; the person jumps there with `alt+a`. Levels are `info`, `warn` and
`urgent`. A bell, or an OSC 7501 report that the program is blocked, sets
`info` on a pane that has none (`attention.from_bell`).

`session list` and `session get` count each session's panes by attention
level (`attention: {urgent, warn, info}`), and `session.attention_changed`
reports a change in those counts.

## Termination

```sh
venomx pane kill --pane p1 --signal SIGTERM --grace-ms 2000 --remove=true
venomx workspace remove --workspace w1 --recursive=true
venomx session remove --session s0 --recursive=true
```

`pane kill` signals the pane's whole process group, sends SIGKILL at the
deadline, and answers only once the process is reaped. Recursive removal
checks `write` on everything first, then terminates every live pane under one
deadline and removes the lot in one step. Plain `remove` never signals: it
needs an exited pane or an empty container.

## tmux compatibility

Some agents only know tmux. Claude Code's agent teams, for example, drive
panes with tmux commands. venomx answers the subset they use when you run it
as `venomx tmux <command>`, or link it under the name `tmux` on the pane's
`PATH`:

```sh
mkdir -p ~/.local/venomx-shim && ln -s "$(command -v venomx)" ~/.local/venomx-shim/tmux
```

It runs every command as the calling pane's own principal and never
elevates. Anything else fails with exit 1 and names what it does not support.
[tmux shim](tmux.md) lists the supported commands and walks through running
Claude Code teammates in venomx panes.
