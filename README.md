# venomx

A terminal multiplexer and tiling environment that humans and agents drive through the same
verbs. One `venomx` binary is the server, its CLI, its MCP server and the screen you attach with.
The server owns the PTYs, sessions, workspaces and the terminal state of every pane, so your work
survives every client disconnecting, and checkpoints bring the last layout back after a restart.
`venomx tmux` is a shim for the tmux commands agents call.

Part of [Venom](https://venom.tools). Status: **alpha**; interfaces may still change.

**Documentation:** [venom.tools](https://venom.tools), with its source in
[docs/site/](docs/site/index.md). Start with [Getting started](docs/site/getting-started.md).

## What it does

With no desktop program and one config file, venomx gives you:

- auto-tiling with gaps, numbered workspaces, floats, popups, drawers and stashed panes
  ([Panes and layout](docs/site/layout.md), [Keys](docs/site/keys.md), [Apps](docs/site/apps.md));
- several terminals as the screens of one session, each with its own focus
  ([Screens](docs/site/screens.md));
- direct `alt` keys, a which-key menu that lists them, a leader if you want one, and copy mode
  ([Keys](docs/site/keys.md));
- a status line of segments that programs can fill, with a tray, rules and exec sources
  ([Status line](docs/site/status-line.md));
- notifications with a centre, do-not-disturb and actions
  ([Notifications](docs/site/notifications.md));
- a command palette (`alt+p`) that goes to anything and runs any action
  ([The command palette](docs/site/palette.md));
- named servers side by side, each with its own config file if you like
  ([Several servers](docs/site/daemon.md#several-servers));
- a launchpad (`launchpad`), a settings popup (`settings`) and themes
  ([Launchpad](docs/site/launchpad.md), [Themes](docs/site/themes.md));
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
[command reference](docs/site/reference/commands.md). How it compares with tmux, zellij and tuios
is in [Performance](docs/site/performance.md).

## Install

Each [release](https://github.com/venom-org/venomx/releases/latest) has static Linux binaries
(x86_64 and arm64), macOS binaries (Apple silicon and Intel, macOS 15 or later) and a
`sha256sums.txt`. On Linux x86_64 (on arm64, use `venomx-aarch64-linux`):

```sh
curl -fsSLO https://github.com/venom-org/venomx/releases/latest/download/venomx-x86_64-linux.tar.gz
tar -xzf venomx-x86_64-linux.tar.gz
mkdir -p ~/.local/bin
install -m 755 venomx-x86_64-linux/venomx ~/.local/bin/venomx
```

With Homebrew on Linux, `brew install venom-org/tap/venomx` works too.

On macOS, install it with [Homebrew](https://brew.sh):

```sh
brew install venom-org/tap/venomx
```

`brew upgrade` picks up new releases. Without Homebrew, on Apple silicon (on an Intel Mac, use
`venomx-x86_64-macos`):

```sh
curl -fsSLO https://github.com/venom-org/venomx/releases/latest/download/venomx-aarch64-macos.tar.gz
tar -xzf venomx-aarch64-macos.tar.gz
mkdir -p ~/.local/bin
install -m 755 venomx-aarch64-macos/venomx ~/.local/bin/venomx
```

[Getting started](docs/site/getting-started.md#install) shows how to check the download against
`sha256sums.txt`, and what to do when macOS blocks a binary a browser downloaded.

## Quick start

```sh
venomx
```

The bare command starts a server if none is running, creates a session named after the working
directory with your login shell in it, and attaches. Run it in a second terminal and that one
joins the same session as another screen. Every key is an `alt` chord with no prefix: `alt+t`
opens a shell, `alt+p` the command palette, `alt+D` detaches (`venomx` brings you back), `alt+Q`
stops the server and `alt+/` searches every key.

[Getting started](docs/site/getting-started.md) walks through a first session, `venomx new`,
shell integration and completions. [Keys and the screen](docs/site/keys.md) has every default
key, and [Configuration](docs/site/configuration.md) the config file
(`~/.config/venomx/config.json`; [docs/example/config.json](docs/example/config.json) is a
complete example).

## Build from source

Zig 0.17 (the exact version is in `.zigversion`). `zig build` fetches `venom-std` and
`venom-term` at the commits pinned in `build.zig.zon`; to build against local checkouts instead,
add `--fork=../venom-std --fork=../venom-term` to any `zig build` command:

```sh
zig build -Doptimize=ReleaseFast    # zig-out/bin/venomx
zig build test
zig build test-conformance
zig fmt --check .
```

`zig build test` is Linux-only (some tests read `/proc`). `zig build bench-compare` runs the
[performance](docs/site/performance.md) comparison.

## Contributing

There is no CI on pull requests: run `zig fmt --check .` and `zig build test` locally before
opening one. When a change is user-visible, update the page in [docs/site/](docs/site/index.md)
it touches. [docs/site/reference/commands.md](docs/site/reference/commands.md) is generated: after
changing a verb, run `zig build site-docs` and commit the result (`zig build test` fails while it
is stale).

Releases are cut by pushing a version tag on `main` (`v0.0.1-alpha.1`, then `v0.0.1`); the release
workflow tests the tagged commit, builds the Linux and macOS binaries, smoke-tests each on its own
platform and publishes them. Tags with a `-` become pre-releases once a stable release exists.

Notes on the internals:

- [docs/pane-stream.md](docs/pane-stream.md): the pane-stream component, the screen's side of
  the stream, and what the tests cover.
- [docs/pane-stream-defaults.md](docs/pane-stream-defaults.md): how the pane-stream defaults were
  measured.
- [docs/raw-attach.md](docs/raw-attach.md): raw single-pane attach and its throughput budget.
- [docs/checkpoint-writer.md](docs/checkpoint-writer.md): why checkpoints are written off the
  reactor.

## License

[MIT](LICENSE). To report a vulnerability, see [SECURITY.md](SECURITY.md).
