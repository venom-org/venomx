---
description: A terminal multiplexer and tiling environment that humans and agents drive through the same verbs.
---

# venomx

venomx is to terminal programs what a Wayland compositor is to graphical
ones: a server owns the screens and the panes, programs run in panes, and a
desktop may arrange them. A person at the keyboard and an AI agent over MCP
work in the same sessions through the same verbs: `venomx attach` draws the
panes in your terminal, an agent calls `venomx pane send` or the matching MCP
tool, and both see the same state.

Status: alpha. Interfaces may still change.

## Roles

| Role | What it is | Guide |
|---|---|---|
| **server** | `venomx serve`, the long-running process. It owns every PTY, session, workspace, pane and screen, keeps the terminal state of each pane, and checks every call. | [Server lifetime](daemon.md) |
| **screen** | One attached terminal (`venomx attach`), usually one per monitor: it draws a workspace and turns your keys into actions. | [Screens](screens.md) |
| **app** | Any program in a pane. It speaks the terminal, and may ask for more about its own pane: name itself, hint its keys, post notifications, read the theme, open a popup. | [Apps in venomx](apps.md) |
| **desktop** | A trusted program that arranges apps: sessions, layouts, drawers, keys, rules. It uses the same public verbs as every other client. | [Build a desktop](desktops.md) |

You need no desktop: venomx alone is a full tiling environment. From one
config file you get auto-tiling, numbered workspaces, floats and stashed
panes, several terminals as the screens of one session, direct `alt` keys
with a menu that lists them, [rules](configuration.md#placement-rules) that
decide how an app opens, [autostart](configuration.md#autostart), an
[launchpad](launchpad.md), [notifications](notifications.md) and
[themes](themes.md). A desktop only adds to that, and venomx has no desktop
code of its own to replace.

## The model

| Thing | What it is |
|---|---|
| **server** | Owns the PTYs and processes and the terminal state of every pane. Listens on a Unix socket, `$XDG_RUNTIME_DIR/venomx/venomx.sock`. |
| **session** | A named set of workspaces (`s0`, `s1`, ...). The screens that show one session are one multi-screen setup; the session outlives them. |
| **workspace** | A tree of tiled panes (`w0`, ...) with a stable number in its session, plus a layer of floating panes. A screen shows one workspace at a time and, unless `screens.same_workspace` mirrors it, a workspace is on one screen at a time. |
| **pane** | One program on one PTY (`p0`, ...), with its scrollback. An exited pane keeps its last output and exit status until it is removed. |
| **layer** | How a pane is shown: `tile`, `float`, `popup` or `drawer`. Results and events report it as `layer`; a stashed tile or float has `stashed` set. |
| **drawer** | A session's left or right slot holding a pane outside any workspace (`venomx drawer set`). |
| **screen** | One attached terminal (`scr0`, ...), with a name, its own focus and its own key mode. |
| **client** | Anything connected to the socket: a screen, a CLI call, an MCP server, an app or a desktop. |
| **rule** | Config that decides how a matching app opens: its layer, workspace and tags. |

State lives in the server's memory. It survives every client disconnecting
and is lost when the server stops; a new server starts empty, and you bring
the last layout back from a [checkpoint](daemon.md#checkpoints-and-restore),
by hand or on its own with `recovery.auto`.

Focus, scroll position, selection and zoom belong to each screen, so
two people (or a person and an agent) can look at the same workspace without
moving each other. Split ratios and the pane tree are shared.

## One binary, one schema

`venomx` is the server, its CLI, its MCP server and the screen. Every
action is a **verb** in one schema, and that schema generates the CLI flags,
the MCP tools, the [command reference](reference/commands.md), the shell
completions and the agent skill. A key binding that splits a pane sends the
same `pane.split` verb an agent would, with the same permission check.

This follows the ecosystem's [agent contract](https://venom.tools/spec/):
`--json` on every command, stable exit codes, `events --json` for a live
stream, `doctor`, `skill`, and the `config` verbs.

## Your scripts just work; agents can be kept apart

By default venomx trusts your own processes, as tmux does: a script can send
keys, split panes or post to the status line with nothing set. Turn on
**isolation** when agents work in venomx. Then a caller the server does not
know can only read, each pane writes only to what it created, grants only
narrow as they are handed down, and approvals, host files and config stay
yours: you act as the owner through a private owner file next to the socket.
See [Isolation](isolation.md).

## Where to go next

- [Getting started](getting-started.md): build it, open a session, detach and
  come back.
- [Keys and the screen](keys.md): the default `alt` binds, maps, splits,
  scrolling, floats.
- [The launchpad](launchpad.md): `alt+p` opens a popup to start apps.
- [Screens](screens.md): name terminals; each name returns where it was.
- [Apps in venomx](apps.md): the terminal features a program in a pane can
  rely on, and how an app talks to venomx about itself.
- [Build a desktop on venomx](desktops.md): the rights a desktop needs, and
  a whole one in shell.
- [Configuration](configuration.md): the config file, key maps, rules,
  autostart.
- [Themes](themes.md): the theme config, theme files, what apps read.
- [Status line](status-line.md): segments, templates, rules.
- [Notifications](notifications.md): post, tag, dismiss and keep a history.
- [Agents](agents.md): drive venomx from Claude Code, Codex or a script.
- [Isolation, owners and namespaces](isolation.md): who may do what, and
  when to keep agents apart.
- [Server lifetime and recovery](daemon.md): who starts the server, how panes
  end, checkpoints.
- [tmux shim](tmux.md): run agents that only know tmux, such as Claude
  Code's agent teams.
- [Performance](performance.md): measured against tmux, zellij and tuios.
- [Command reference](reference/commands.md): every verb and flag.
