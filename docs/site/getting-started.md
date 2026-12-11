---
title: Getting started
order: 1
---

## Download

venomx is in alpha. Each release ships four binaries:

| Platform | Download |
|---|---|
| Linux x86_64 (static, any distribution) | [venomx-x86_64-linux.tar.gz](https://github.com/venom-org/venomx/releases/latest/download/venomx-x86_64-linux.tar.gz) |
| Linux arm64 (static, any distribution) | [venomx-aarch64-linux.tar.gz](https://github.com/venom-org/venomx/releases/latest/download/venomx-aarch64-linux.tar.gz) |
| macOS on Apple silicon (macOS 15 or later) | [venomx-aarch64-macos.tar.gz](https://github.com/venom-org/venomx/releases/latest/download/venomx-aarch64-macos.tar.gz) |
| macOS on Intel (macOS 15 or later) | [venomx-x86_64-macos.tar.gz](https://github.com/venom-org/venomx/releases/latest/download/venomx-x86_64-macos.tar.gz) |

All four are listed in
[sha256sums.txt](https://github.com/venom-org/venomx/releases/latest/download/sha256sums.txt).
Every release, with its notes, is on the
[releases page](https://github.com/venom-org/venomx/releases).

On Linux x86_64 (on arm64, replace `x86_64` with `aarch64` throughout):

```sh
curl -fsSLO https://github.com/venom-org/venomx/releases/latest/download/venomx-x86_64-linux.tar.gz
curl -fsSLO https://github.com/venom-org/venomx/releases/latest/download/sha256sums.txt
sha256sum --check --ignore-missing sha256sums.txt
tar -xzf venomx-x86_64-linux.tar.gz
mkdir -p ~/.local/bin
install -m 755 venomx-x86_64-linux/venomx ~/.local/bin/venomx
```

With Homebrew on Linux, `brew install venom-org/tap/venomx` works too (see below).

On macOS, install it with [Homebrew](https://brew.sh):

```sh
brew install venom-org/tap/venomx
```

Homebrew checks the download against the release's sha256, puts `venomx` on your
`PATH`, and `brew upgrade` picks up new releases. Use the full name
`venom-org/tap/venomx`, so a different formula named `venomx` can never take its
place. Without Homebrew, on Apple silicon (on an Intel Mac, replace `aarch64`
with `x86_64` throughout):

```sh
curl -fsSLO https://github.com/venom-org/venomx/releases/latest/download/venomx-aarch64-macos.tar.gz
curl -fsSLO https://github.com/venom-org/venomx/releases/latest/download/sha256sums.txt
grep venomx-aarch64-macos.tar.gz sha256sums.txt | shasum -a 256 --check
tar -xzf venomx-aarch64-macos.tar.gz
mkdir -p ~/.local/bin
install -m 755 venomx-aarch64-macos/venomx ~/.local/bin/venomx
```

The macOS binaries are not notarized. Homebrew and `curl` don't mark what they
download, so both ways just work. If you download the tarball with a browser
instead, macOS blocks the binary the first time it runs; clear the quarantine
flag with `xattr -d com.apple.quarantine ~/.local/bin/venomx`.

If `~/.local/bin` isn't on your `PATH`, add it to your shell's startup file
(for zsh, the macOS default: `echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc`).

## Build from source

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
| `alt+p` | the launchpad |
| `alt+D` | detach (also `alt+s d`) |
| `alt+Q` | quit: stop the server and every pane |
| `alt+/` | search every key |

The full table is in [Keys and the screen](keys.md).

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

## Next

- Make it yours: [Configuration](configuration.md).
- Let an agent in: [Agents](agents.md).
