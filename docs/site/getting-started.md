---
title: Getting started
order: 10
---

## Install

venomx is in alpha. It is one binary for Linux and macOS 15 or later, on
x86_64 and arm64.

### With Homebrew

```sh
brew install venom-org/tap/venomx
```

Homebrew checks the download against the release's sha256, puts `venomx` on
your `PATH`, and `brew upgrade` picks up new releases. It works on macOS and on
Linux. Use the full name `venom-org/tap/venomx`, so a different formula named
`venomx` can never take its place.

### With curl

Open the block for your platform. Each one downloads the archive from the
[latest release](https://github.com/venom-org/venomx/releases/latest), checks
it against the release's `sha256sums.txt`, and installs `venomx` into
`~/.local/bin`:

<details>
<summary>Linux x86_64</summary>

```sh
url=https://github.com/venom-org/venomx/releases/latest/download
curl -fsSLO $url/venomx-x86_64-linux.tar.gz -O $url/sha256sums.txt
sha256sum --check --ignore-missing sha256sums.txt
tar -xzf venomx-x86_64-linux.tar.gz
mkdir -p ~/.local/bin
install -m 755 venomx-x86_64-linux/venomx ~/.local/bin/
```

</details>

<details>
<summary>Linux arm64</summary>

```sh
url=https://github.com/venom-org/venomx/releases/latest/download
curl -fsSLO $url/venomx-aarch64-linux.tar.gz -O $url/sha256sums.txt
sha256sum --check --ignore-missing sha256sums.txt
tar -xzf venomx-aarch64-linux.tar.gz
mkdir -p ~/.local/bin
install -m 755 venomx-aarch64-linux/venomx ~/.local/bin/
```

</details>

<details>
<summary>macOS on Apple silicon</summary>

```sh
url=https://github.com/venom-org/venomx/releases/latest/download
curl -fsSLO $url/venomx-aarch64-macos.tar.gz -O $url/sha256sums.txt
grep venomx-aarch64-macos.tar.gz sha256sums.txt | shasum -a 256 --check
tar -xzf venomx-aarch64-macos.tar.gz
mkdir -p ~/.local/bin
install -m 755 venomx-aarch64-macos/venomx ~/.local/bin/
```

</details>

<details>
<summary>macOS on Intel</summary>

```sh
url=https://github.com/venom-org/venomx/releases/latest/download
curl -fsSLO $url/venomx-x86_64-macos.tar.gz -O $url/sha256sums.txt
grep venomx-x86_64-macos.tar.gz sha256sums.txt | shasum -a 256 --check
tar -xzf venomx-x86_64-macos.tar.gz
mkdir -p ~/.local/bin
install -m 755 venomx-x86_64-macos/venomx ~/.local/bin/
```

</details>

The Linux binaries are static and run on any distribution. If
`~/.local/bin` isn't on your `PATH`, add it to your shell's startup file (for
zsh, the macOS default: `echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc`).

The macOS binaries are not notarized. Homebrew and `curl` don't mark what they
download, so both ways just work. If you download the archive with a browser
instead, macOS blocks the binary the first time it runs; clear the quarantine
flag with `xattr -d com.apple.quarantine ~/.local/bin/venomx`.

Every release, with its notes, is on the
[releases page](https://github.com/venom-org/venomx/releases).

### Build from source

venomx is written in Zig 0.17 (the exact version is in `.zigversion`).
`zig build` fetches `venom-std` and `venom-term` at the commits pinned in
`build.zig.zon`:

```sh
git clone https://github.com/venom-org/venomx
cd venomx
zig build -Doptimize=ReleaseFast
install -m 755 zig-out/bin/venomx ~/.local/bin/venomx
```

Once a server is running (next section), `venomx doctor` checks the config,
the socket, the key binds and the process tree, and prints a `fix` command
for each check that warns or fails.

## Your first session

```sh
venomx
```

The first time, the bare command does three things: it starts a server if none
is running, creates a session named after the current directory with your
login shell in it, and attaches. Run it again in a second terminal (on a
second monitor, say) and that terminal joins the same session as another
[screen](screens.md), showing a workspace the first one does not show. The
status line at the top shows the session, its workspaces and the focused pane.

Every key is an `alt` chord, with no prefix. A few to start with:

| Keys | Does |
|---|---|
| `alt+t` | a new shell at the end of the tiling (far right) |
| `alt+h j k l` or `alt+arrows` | move focus |
| `alt+1`-`9` | go to workspace 1-9 (an unused number starts it empty) |
| `alt+q` | close the focused pane |
| `alt+p` | the command palette: go to anything, run anything |
| `alt+d` | the launchpad: start an app |
| `alt+D` | detach (also `alt+s d`) |
| `alt+Q` | quit: stop the server and every pane |
| `alt+/` | search every key |

The full table is in [Keys and the screen](keys.md).

![Opening panes, moving the focus, swapping and zooming](img/first-session.gif)

`alt+r` then `g` turns the [gaps](layout.md#gaps) between the panes off, if you
want every cell for your programs.

## Detach and come back

`alt+D` (or `alt+s d`) detaches. Your shells keep running in the server.

```console
$ venomx                        # back to the running session
$ venomx attach                 # the same, but never starts or creates anything
$ venomx new --name work        # a second session, named
$ venomx new -A --name work     # attach to "work" if it exists, else create it
$ venomx new -d -- htop         # create one in the background, running htop
```

`venomx new` takes `--name`, `--cwd`, `-A`, `-d` and a trailing
`-- program args...`. Without a program it runs your login shell: `$SHELL` if
it is an absolute executable path, else the shell from the password database,
else `/bin/sh`. Inside a venomx pane it refuses unless you add `--nested`: then
it uses the pane's own rights on the running server and never starts one.

Typing `exit` in the last shell of a session removes the pane but keeps the
session, with one empty workspace: `alt+t` opens a new shell there. To quit,
press `alt+Q`: it stops the server and every pane, and asks first while panes
are running. `alt+s x` closes just the session. The next `venomx` starts a
fresh, empty server. The old one's checkpoints are kept:
`venomx recovery list` and `venomx recovery restore --checkpoint <id>` bring
one back (see [Checkpoints and restore](daemon.md#checkpoints-and-restore)).
See [Server lifetime](daemon.md).

To keep two sets of sessions apart, work and home say, give each a server of
its own: `venomx --server work` starts one, or attaches to it. See
[Several servers](daemon.md#several-servers).

## Shell integration

The status line names what runs in the focused pane. Without help it can only
see the process name (`ping`). Load the snippet for your shell and it shows
the whole command line (`ping example.com`), and the server learns where each
prompt and command starts, which powers jumping between commands in
scrollback and the `command.started` / `command.finished` events:

```sh
eval "$(venomx shell init --shell=zsh)"     # ~/.zshrc
eval "$(venomx shell init --shell=bash)"    # ~/.bashrc (bash 4.4+)
venomx shell init --shell=fish | source     # ~/.config/fish/config.fish
```

The snippet sends OSC 133 marks only inside a venomx pane, does nothing on a
second load, and leaves your prompt and existing hooks alone.

## Shell completions

Completions are generated from the verb schema:

```sh
venomx completions --shell zsh  > ~/.zfunc/_venomx
venomx completions --shell bash > ~/.local/share/bash-completion/completions/venomx
venomx completions --shell fish > ~/.config/fish/completions/venomx.fish
```

## Where to go next

**Use it**

- [Keys and the screen](keys.md): the default `alt` binds, maps, modes, and
  how to change them.
- [Panes and layout](layout.md): split, move, resize and zoom, and the gaps
  between panes.
- [Sessions and workspaces](sessions.md): numbered workspaces, named
  sessions, moving panes between them.
- [Floats and popups](floats.md): panes above the tiles, and popups on one
  screen.
- [The command palette](palette.md): `alt+p` goes to anything and runs any
  action.
- [The launchpad](launchpad.md): `alt+d` opens a popup to start apps.
- [Drawers](drawers.md): a pane at the screen's edge on every workspace,
  `alt+e h` / `alt+e l`.
- [Screens](screens.md): name terminals; each name returns where it was.
- [Copy, scroll and paste](copy.md): copy mode with vi keys, the mouse,
  bracketed paste.

**Make it yours**

- [Configuration](configuration.md): the config file, key maps, rules,
  autostart.
- [Themes](themes.md): the theme config, theme files, what apps read.
- [Status line](status-line.md): segments, templates, rules.
- [Notifications](notifications.md): post, tag, dismiss and keep a history.

**Agents**

- [Agents](agents.md): drive venomx from Claude Code, Codex or a script.
- [tmux shim](tmux.md): run agents that only know tmux, such as Claude
  Code's agent teams.

**Isolation**

- [Isolation, owners and namespaces](isolation.md): who may do what, and
  when to keep agents apart.

**Build on it**

- [Apps in venomx](apps.md): the terminal features a program in a pane can
  rely on, and how an app talks to venomx about itself.
- [Build a desktop on venomx](desktops.md): the rights a desktop needs, and
  a whole one in shell.

**Run and look up**

- [Server lifetime and recovery](daemon.md): who starts the server, how panes
  end, checkpoints, several servers.
- [Performance](performance.md): measured against tmux, zellij and tuios.
- [Command reference](reference/commands.md): every verb and flag.
