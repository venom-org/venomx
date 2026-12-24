---
title: Server lifetime and recovery
order: 180
section: Run and look up
---

The server (`venomx serve`) holds everything: every process, every screen, every session. This
page covers when it starts and stops, how panes end, and how to keep a record
of your layout across a restart.

## Who starts the server

| Started by | Lifetime | Stops when |
|---|---|---|
| `venomx` or `venomx new` in a terminal, with no server running | on-demand | you quit (`alt+Q`), or the last session is removed |
| `venomx serve`, by you or a supervisor such as systemd | persistent | it is signalled |

Nothing else starts one, unless `daemon.startup` is `"on-demand"`: then
`VENOMX_TOKEN=@owner venomx session create` starts an on-demand server too.
`attach`, MCP, agents and every other command fail with exit 6
(`unavailable`) when no server is listening.

An on-demand server stays up while any session exists, including empty
sessions and exited panes. Closing the last pane, detaching, or having no
clients at all does not stop it.

```sh
venomx serve                                  # foreground, persistent
```

Set `"interactive_start": false` in the config's `daemon` section if you
want `venomx new` to fail instead of starting a server, for example when a
supervisor always runs one.
`venomx doctor` reports how the running server was started.

At start the server raises its soft open-file limit (`ulimit -n`) to the hard
limit, since each pane holds a few descriptors and the usual default of 1024
would cap the number of panes early. On macOS it stops at
`kern.maxfilesperproc`. Panes inherit the raised limit. If the raise fails,
the server logs a warning and `doctor` warns under `daemon.open_files`;
`doctor --verbose` shows the limit either way.

## The socket

The server listens on `$XDG_RUNTIME_DIR/venomx/venomx.sock` (without
`XDG_RUNTIME_DIR`, `${TMPDIR:-/tmp}/venomx-<uid>/venomx.sock`), in a directory
only you can open, with the owner file and the lock next to it. `--socket <path>` on any command,
or `VENOMX_SOCKET`, picks another server by its socket. Processes in a pane get
`VENOMX_SOCKET` set to the server that started them.

## Several servers

Servers run side by side when each has a name:

```sh
venomx --server work                       # attach to it, start it if needed
venomx pane list --server work             # any command
venomx server list                         # names, sessions, config files
venomx server stop --server work
```

A name is 1 to 64 letters, digits, `-` and `_`, not starting with `-`. The
server listens on `<name>.sock` in the directory above, and plain `venomx` is
the server named `venomx`. The status line shows the name before the session's
(`work/api`) unless it is the default server.

`VENOMX_SERVER=work` picks a server too. `--server` and `--socket` win over
both variables, and `VENOMX_SOCKET` over `VENOMX_SERVER`, so a command in a
pane talks to the pane's own server unless you name another one. Giving
`--server` and `--socket` together is an error.

A pane's token is only good on its own server: another one refuses it with
`denied.token`. To run a command on another server from a pane, leave the token
out: `env -u VENOMX_TOKEN venomx pane list --server work`. `server list` works
from anywhere.

Sessions, checkpoints, notifications and the last attached session are each
server's own. All servers use the same config file, unless you start one with
[its own](configuration.md#another-config-file).

## Stopping

To quit, press `alt+Q` in a screen (or run `venomx server stop`): every screen
detaches, every pane ends, a last checkpoint is written when checkpoints are
on, and the server exits 0. While panes are running the screen asks first
(`y` stops, `esc` keeps).

On SIGINT or SIGTERM the server stops taking changes, sends SIGHUP to every
pane's process group, waits up to two seconds, then kills what is left and
reaps it. All live state is gone after that, unless checkpoints are on.

## How panes end

- **The process exits.** By default the pane stays, showing its last screen
  and its exit code or signal, until something removes it. Panes started from
  the keyboard, and with `--on-exit remove`, are removed at once. A workspace
  left with no pane that way is removed too (floats and stashed panes keep it,
  as tiled panes do), unless a screen shows it: then it stays empty until the
  screen goes to another workspace. A session's last workspace always stays:
  closing the last pane leaves the session with one empty workspace and its
  screens on it, showing `alt+t opens a terminal · alt+Q quits`. A session
  ends only when you close it (`alt+s x`, `session remove`), or with its last
  pane when it was created with `--on-empty remove`. Panes started with `run`
  ignore `--on-exit`: their run decides when they go.
- **Workspace numbers.** Workspaces have stable numbers in their session
  (1, 2, ...), shown in the status line. Going to a number nobody uses
  (`alt+3`, or `workspace create --number=3`) makes an empty workspace
  there; `pane open --workspace=3` opens in it. One made from the CLI that no
  screen ever shows stays until `workspace remove`.
- **`pane kill`** sends a signal (SIGHUP by default) to the pane's process
  group, then SIGKILL after `--grace-ms` (2000), and answers once the process
  is reaped. `--remove=true` removes the pane in the same step. If the
  process is still alive a second after SIGKILL, the call fails with
  `timeout.terminate` (exit 7) and nothing is removed. Cancelling the call
  or disconnecting ends the request, not the termination.
- **Recursive removal**, `workspace remove` or `session remove` with
  `--recursive=true`, terminates every live pane under one shared deadline
  and removes the whole subtree at once. `workspace remove` on a session's
  last workspace removes its panes but leaves the workspace, empty, with its
  screens on it (unless the session was created with `--on-empty remove`).
  A screen that showed a removed workspace goes to one no screen shows, else
  to a new empty one: two such screens never land on the same workspace.

venomx tracks each pane's leader process until its whole group is cleaned up,
so a recycled PID is never signalled. Processes that escape their process
group are not sandboxed.

## Checkpoints and restore

Checkpoints are on by default. The server writes a private file of your
sessions, workspaces, splits and pane states at an interval. A new server
still starts empty, even when checkpoints exist: restore one by hand (below),
or set `recovery.auto` to `true` so that a server starting with no sessions
restores the newest one on its own and a crash or a restart brings back your
layout. To turn restore at start on, or checkpoints off:

```sh
venomx config set --key recovery.auto --value true      # restore the newest checkpoint at start
venomx config set --key recovery.enabled --value false  # no checkpoints at all
venomx config reload
venomx recovery checkpoint      # write one now
venomx recovery list
```

Every `recovery` verb needs `admin`. With isolation off (the default) every
process of yours holds it. With isolation on, run them from your own shell,
outside any pane, with `VENOMX_TOKEN=@owner`.

Checkpoints are stored under `$XDG_STATE_HOME/venomx/recovery/`, one every
`recovery.interval_ms` (30000). The defaults keep 3 of them (`max_checkpoints`),
each up to 16 MiB (`max_checkpoint_bytes`), for a week (`max_age_seconds`,
604800). Screen text is **not** saved unless you set `recovery.terminal_text` to
`"plain"`; that stores whatever was on screen, which can include secrets. Then
each pane keeps at most `text_max_rows` (10000) rows and `text_max_bytes`
(1 MiB) of it, for `text_max_age_seconds` (86400, a day).

With `recovery.auto` off (the default), restore by hand on a server with no
sessions: list the checkpoints, look inside one, and restore it.

```sh
venomx recovery list
venomx recovery inspect --checkpoint <id>
venomx recovery restore --checkpoint <id>
```

Restore brings back the layout with **archive** panes: exited panes with
fresh IDs, showing the saved text if there is any. Only panes marked
`restore=relaunch` start again on their own, each in its archive's place.
Shells a screen opens are marked that way: the first pane of `venomx` or a
new session, and the shells of open-terminal, the splits, new-float and
new-workspace come back as fresh running shells. Panes opened from the CLI
or the launchpad are archives unless you ask:

```sh
venomx pane split --pane p0 --axis cols --argv '["htop"]' --restore relaunch
venomx pane set-restore --pane p4 --restore relaunch --argv '["claude","--resume","<id>"]'
```

A relaunch pane's checkpoint keeps its argv, cwd (for a shell, where it is
after `cd`: the directory it last reported, else its process's on Linux; for
any other program, the one it started in, the server's when none was given),
tags and the values of the `env` variables named in its `restore_env`
(`--restore-env '["PROJECT"]'`, changed later with `pane set-restore`) or in
`recovery.env_keep` (default empty); other variables come from the new server
and from the session's variables, which come back with the session.
To start something in any other archive's place, in the same spot in the
layout:

```sh
venomx pane relaunch --pane p3 --argv '["/bin/zsh","-l"]' --ack-orphans=true
```

That is a new run, not a continuation: nothing about the old process
(command, directory, environment, rights) comes from the checkpoint.
`--ack-orphans=true` says you know processes from the old server may still be
running.

Grants are never saved. A checkpoint only counts, per session, the grants
scoped to the session, its workspaces or its panes, and a restored session
reports `restored` (`panes`, `relaunched`: panes started again,
`grants_dropped`, `captured_at_ms`) in its snapshot entity. The
screen's restore notice shows these counts.

`pane relaunch` also restarts an exited pane kept by `on_exit keep` or
`keep_failed`, in its place: give argv, and cwd, env or `--restore` as needed.
That pane keeps its tags and its restore mode; no `--ack-orphans` is needed.
`recovery forget --checkpoint <id>` deletes a checkpoint.

## Diagnostics

```sh
venomx doctor            # exits 1 if any check fails, 0 with warnings only
venomx doctor --verbose  # every check, ok ones included
venomx doctor --json     # each check has a fix command
venomx audit --limit 20  # recent audited actions
```

`audit` needs the `admin` right. With isolation off (the default) every
process of yours holds it. With isolation on, a plain CLI call from your
shell connects as `unknown`, which does not, so it fails with `denied.admin`
(principal `unknown`); `VENOMX_TOKEN=@owner` makes the call as you. The
audit log is `$XDG_STATE_HOME/venomx/audit.ndjson` (else
`~/.local/state/venomx/audit.ndjson`).

`doctor` checks the config, the socket and grants, the process tree, key
conflicts, status exec sources, float presets, checkpoint retention and
the pane-stream budgets. It groups the checks into DAEMON, CONFIG, PANES,
RECOVERY, GRANTS and EVENTS; a section whose checks all pass folds to one
line, and each warning or failure shows what was found and the `fix` command.

A screen (`venomx`, `attach`, `new`, the launchpad and the notification
centre) owns its terminal, so it writes its warnings to
`$XDG_STATE_HOME/venomx/attach.log` (else `~/.local/state/venomx/attach.log`)
instead of under the frames it draws. When a screen shows something wrong,
look there: a line with `[surface]` means a cell's content could not be drawn
and was shown as `�`. The file is moved to `attach.log.1` once it passes
512 KiB. `doctor --verbose` names it as `attach.log`.
