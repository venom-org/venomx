---
title: The launchpad
order: 50
section: Use it
---

`alt+d` (`mod+d`) opens the launchpad in a popup on your screen: a line to
type in, the apps best first, and a line that says where the app will open.
Pressed again while the menu is open on that screen, it closes it. To run an
action or go somewhere, use the [command palette](palette.md) (`alt+p`).
It is `venomx launchpad`, a small program in the venomx binary that uses only
public verbs, so you can bind the key to another menu instead (an fzf script
over `venomx launchpad list --json` and `venomx launchpad run`).

![The launchpad over a workspace, with a list of apps](img/launchpad.png)

## What it lists

The apps of the `launchpad` config section (see
[Configuration](configuration.md)): your `launchpad.entries`, ranked by how
often and how lately you launched them, and a few well-known terminal apps
when they are on your `PATH` (the catalogue, below). Between the two come the terminal
apps of your installed desktop entries (below). Typing filters them: every space-separated word
must match the name, a keyword or the program, and the matched letters are
bold. An app whose program is not on `PATH` is listed last, marked
`not installed`. The right end of a row says when an entry opens as a float
or in a named workspace. Under 60 columns rows drop their description; under
60x14 cells the popup fills the workspace. When nothing matches what you
typed, `enter` runs it in a shell, as the run mode does.

The desktop entries are the `*.desktop` files with `Terminal=true` in the
`applications` directory of each XDG data directory, then of the `share`
directory next to each `bin` directory on your `PATH` (so Homebrew, MacPorts
and Nix apps are found too, on every OS). An app's name is the entry's `Name`,
its description the `Comment`, its keywords the `Keywords`, `GenericName` and
`Categories`, and it starts in `Path` when that is an absolute directory. `Exec`
is split into arguments with the field codes dropped; it is never run through a
shell. An entry whose program is not on `PATH`, that is hidden, or whose command
has an empty argument, one that is not valid UTF-8 or one with a control
character is left out (any other argument is passed as written, blanks
included), and text taken from a file has its control
characters (so any escape sequence) removed before it is drawn. The files are
read when the launchpad lists, not when you attach. An app with the name of a
`launchpad.entries` item is not listed twice (your entry wins), and the
catalogue skips apps a desktop entry already runs. Leave `desktop` out of
`launchpad.sources` to hide them.

The catalogue is a JSON file. The first one found is used whole:
`$XDG_CONFIG_HOME/venomx/launchpad-catalogue.json` (else
`~/.config/venomx/launchpad-catalogue.json`), then
`venomx/launchpad-catalogue.json` in `$XDG_CONFIG_DIRS` (default `/etc/xdg`),
then the one built in. Write your own to replace it, `{ "apps": [] }` to
empty it, or leave `catalogue` out of `launchpad.sources` to turn it off:

```json
{ "apps": [
  { "name": "lazygit", "description": "git", "keywords": ["git"], "categories": ["Development"] },
  { "name": "notes", "argv": ["nvim", "~/notes"], "description": "my notes" }
] }
```

An app may list `categories`, freedesktop category names such as `TextEditor`,
`Monitor` or `Development`. They choose the glyph the top line shows in front
of a pane running the app (see [Status line](status-line.md#app-glyphs)), so
apps on a host without desktop entries still get one. The built-in catalogue
has them for every app. An entry of `launchpad.entries` can name its own glyph
with `icon`.

`argv` defaults to the name; an app is listed only when its program is on
`PATH` and no `launchpad.entries` has its name. A file that does not parse
makes the menu and `launchpad list` fail with `invalid_params.config`, naming
the file.

## Keys

| Key | Does |
|---|---|
| typing | filters the list |
| `up` `down`, `ctrl+p` `ctrl+n` | pick an app |
| `enter` | open it beside the pane you came from (along its longer side) and focus it; on an empty workspace, as its first pane |
| `ctrl+v` / `ctrl+s` | open it to the right of / below that pane |
| `ctrl+f` | open it as a float |
| `ctrl+t` | open it in a new workspace |
| `ctrl+g` | start it [minimized](layout.md#minimizing-a-pane): it runs, and the status line lists it |
| `ctrl+o` | open it and keep the menu open |
| `shift+delete` | forget the picked app's launches |
| `tab` | the next mode: apps, switch, run, folders, commands |
| `esc`, `ctrl+c` | close the menu |

The popup's frame is titled with the mode the menu is in: `apps`, `switch`,
`run`, `folders` or `commands`. The menu's bottom line says where the app
opens, then the modified enters that open it elsewhere (`opens beside p0 · ^v right ^s down ^f float …`); in
a narrow menu the labels go first, then keys from the right. The key line at
the bottom of the screen lists the other keys under `APPS` while the menu has
focus, the switching keys under `SWITCH` in the switch mode, the run keys
under `RUN` in the run mode, the folder keys under `FOLDERS` in the folder
mode and the command keys under `COMMANDS` in the command mode.

An entry's own `layer` and `workspace` come before the side, and so does a
matching [placement rule](configuration.md#placement-rules), whose `on_exit`
beats the launchpad's. It starts in the entry's `cwd`, else `launchpad.cwd`: by
default the directory the pane you came from reported, else the session's
`root` tag, else your home. A launch that
fails (a program that is not installed, a refused spawn) starts nothing and
keeps the menu open with the reason.

## Running a command

Start the query with `$` (or press `tab` twice; `venomx launchpad --mode run`
starts there) to run a command line:
`$ ls -la` and `enter` runs `ls -la` through your shell (`$SHELL -c`) beside
the pane you came from, in a pane that stays when the command exits, so you
can read its output (close it as any pane). It starts where apps start
(`launchpad.cwd`). The list offers the programs on your `PATH` that match the
first word: pick one to run it with the rest of the line. The modified
enters (`ctrl+v`, `ctrl+s`, `ctrl+f`, `ctrl+t`, `ctrl+o`) work as for apps.
Runs are not recorded in the launch history. `tab` goes on to the folder
mode.

## Folders

Start the query with `/` (or press `tab` three times; `venomx launchpad --mode
folders` starts there) to list project
folders: those of `launchpad.folders` (a `*` or `?` in the last part lists
every directory that matches, `~/src/*` say; hidden ones only for a pattern
that starts with `.`), then the `root` tags of your sessions. Typing filters
them by name and path. A folder that has a session says `session` at the
right end: the session whose `root` tag is that folder, else one named after
it that has no `root` tag.

| Key | Does |
|---|---|
| `enter` | open your login shell in that folder, beside the pane you came from; the pane goes when the shell exits |
| `ctrl+v` / `ctrl+s` / `ctrl+f` | the shell to the right, below, or as a float |
| `ctrl+r` | pick an app for that folder: the apps list opens, its bottom line says `opens on <folder>`, and `enter` (or `ctrl+v`, `ctrl+s`, `ctrl+f`, `ctrl+t`, `ctrl+g`, `ctrl+o`) starts the app there. The app's working directory is the folder; a desktop app whose `Exec` takes a file or URL (`%f`, `%F`, `%u`, `%U`) also gets the folder as its argument (`%u` and `%U` as a `file://` URL), through the same expansion as for any `Exec`, never a shell. An app without such a field code just starts in the folder. Not recorded in the launch history; `tab` or editing the query to a mode prefix leaves it |
| `ctrl+t` | go to the folder's session: make it when there is none (named after the folder, tagged `root` with it, one workspace with a login shell there), then move your session's screens to it, as switching does |
| `tab` | on to the command mode |

Making a session needs `write` on `server:root`, which the built-in bind does
not grant, so `ctrl+t` goes only to a session that exists. Add that grant to
the bind in your config to let it make one. A popup holds only the grants
its bind gives it, with isolation on or off.

## Commands

Start the query with `>` (or press `tab` four times; `venomx launchpad --mode
commands` starts there) to list the screen's actions and venomx's verbs, the
list the `:` command prompt offers, with the same names. `enter` runs the
picked one and closes the menu; a failure keeps it open with the reason.

- An action (`zoom`, `copy-mode`, `workspace-picker`, `pane-to-workspace 3`,
  `focus --when app=tasks`, `stash-toggle --when app=tasks`) runs in the
  screen you opened the menu on, on the pane you came from, as if you had
  pressed its key. The menu asks for it with `screen run
  --from-pane <its own pane>`, which its `write` on `self` and on its screen
  allows.
- A verb line (`pane.kill`, `session.rename --name work`) takes `--flag
  value` params; `pane`, `workspace` and `session` default to the pane you
  came from. The menu sends it itself, with its own grants: only what the
  bind grants it.

`tab` goes back to the apps.

## Switching

Start the query with `@` (or press `tab`; `venomx launchpad --mode switch`
starts there) to list every session instead, each followed by its workspaces
in number order and their panes: the app, its title and the directory it
reported. Sessions show what needs attention, workspaces the screens that
show them. Typing filters as in the app list, and also matches a workspace's
number and a session's name.

| Key | Does |
|---|---|
| `enter` | go there: the screen you opened the menu on shows that workspace, or focuses that pane |
| `ctrl+x` | close the picked session, workspace (with every pane in it) or pane; `y` confirms. Only in the session the menu opened on |
| `tab` | on to the run mode |

Going to another session moves every screen of your session, as the session
picker does: the other screens show the workspace they showed there last, and
yours shows the one you picked (an empty one too). It is one call:
`screen switch --workspace <w> --all`, or `screen focus --pane <p> --all` for
a pane. `venomx launchpad list --mode switch --json` lists the same rows, so a
replacement menu can do the same.

With the built-in bind, `ctrl+x` closes only in the session the menu opened
on (the session, its workspaces and its panes); elsewhere the menu says it is
not allowed. To close anywhere, add `write` grants to the bind in your config,
for example on `session:*`, `workspace:*` and `pane:*` (a `kind:*` scope
covers only resources of that kind, not what they hold).

## The bind

The built-in bind is a `pane.popup` with the `venomx.launchpad` float preset
(76x18 cells, two rows below the top) and only the grants the menu needs:

```json
"root": {
  "mod+d": { "do": "pane.popup", "args": {
    "preset": "venomx.launchpad", "argv": ["venomx", "launchpad", "--near={pane?}"],
    "grants": [{ "right": "read", "scope": "config:launchpad" }, { "right": "read", "scope": "server:root" },
      { "right": "spawn", "scope": "session:{popup_session}" }, { "right": "write", "scope": "self" },
      { "right": "write", "scope": "screen:{popup_screen}" }, { "right": "write", "scope": "session:{popup_session}" }] } }
}
```

- `read` on `config:launchpad`: the `launchpad` section of the config, and no
  other (`config:root` would read all of it).
- `read` on `server:root`: list every session, workspace, pane and screen
  for the switch mode, and the sessions' `root` tags for the folder mode.
- `spawn` on its session: start apps there.
- `write` on `self` and on its screen: move that one screen to the app it
  opened, or to the workspace or pane picked in the switch mode, and run an
  action there in the command mode.
- `write` on its session: move the other screens of the session along when
  the switch mode goes to another session, and close the session, its
  workspaces or its panes with `ctrl+x`.

In a popup's grants, `{popup_session}` and `{popup_screen}` stand for the
session and the screen the popup opens on; the server fills them in. (A
bind's own `{session}` fills only a whole value, never part of a scope.)

**Apps outlive the menu.** A popup opened by a key on a screen launches for
that screen: the panes its program opens with `pane.open`, `pane.split`,
`pane.float`, `workspace.create` or `run` belong to the screen, as if you
had opened them there, and keep running with a valid token after the menu
closes. (A `run` keeps its record and key with the popup: it may wait on
the run while it lives.) No new ticket is made for this. It holds only
while the popup runs, only for the screen whose key opened it, and only for
calls made with the popup's own token. Every process in the popup pane
inherits that token, so a launchpad written as a script that calls
`venomx` from child processes launches the same way; that gives nothing
the token does not already carry. A token the popup issued is not its own
and launches for no one. A drawer or a popup whose screen has detached
launches for no one, and neither does a global popup, even one a key
opened with a ticket: it is shown on many screens and stays after the key
press, so it belongs to no one screen. Such an app gets the screen's default pane grants
(`grants.interactive`) and no others: the call may not pass `grants`, and
with isolation on the popup must itself hold every grant the app would get,
else the launch fails with `denied.delegation`. So the launchpad never gives
an app more than it holds. If you widen `grants.interactive`, widen the
bind's grants to match.

`venomx` must be on the server's `PATH`. Bind `mod+d` to `false` to drop it.
