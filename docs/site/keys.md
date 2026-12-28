---
title: Keys and the screen
order: 20
section: Use it
---

`venomx attach` (and the bare `venomx`) draws a session in your terminal: it
is a **screen**, one client of the server among many. What it shows comes
from the server, and what you change locally (focus, scroll, zoom,
selection) stays on this screen.

```sh
venomx attach                       # most recently attached session
venomx attach --session s0          # a session, its lowest-ID workspace first
venomx attach --pane p0             # one pane, full screen
venomx attach --pane p0 --raw=true  # one pane, host terminal passthrough
```

`attach` never starts a server or creates anything. If the connection drops,
it reconnects for up to five seconds and resumes each pane where it left off.

## Binds and maps

venomx takes the keys it has bound; every other key goes to the focused pane.
There is no prefix: every default is a direct **`mod`** chord, and `mod` is
`alt`. `alt` keys reach venomx in every terminal; on macOS set Option to act
as Meta (or Alt) in your terminal.

In Ghostty on macOS, Option is Alt by default only with a US keyboard
layout. With any other layout, Option types your layout's characters and
venomx never sees the `mod` keys (`ctrl+alt` ones included). Add this to
Ghostty's config:

```text
macos-option-as-alt = true
```

`true` takes both Option keys. Use `macos-option-as-alt = left` instead to
make only the left one Alt, so the right one still types your layout's
characters (`@`, `[`, `{`).

Ghostty on macOS also binds `alt+←` and `alt+→` to word moves by default:
it sends `esc b` and `esc f` for them, so venomx sees `alt+b` and `alt+f`
and `alt+←` / `alt+→` don't move focus. `macos-option-as-alt` doesn't change
this. Unbind them in Ghostty's config too:

```text
keybind = alt+left=unbind
keybind = alt+right=unbind
```

Outside venomx, `alt+←` and `alt+→` then no longer move by word at a shell
prompt; bind your shell's word moves to them if you want that back.

A **bind** is a key sequence and an action. Binds live in **maps**:

- `root` is always on and holds the defaults below.
- `resize` (`alt+r`) and `lock` (`alt+escape`) are entered by a bind. `resize`
  stays open until `esc`; `lock` passes every key to the pane but its unlock
  keys. While any map but `root` is open, the key line shows its keys over
  the bottom row (see [Status line](status-line.md#key-line)).
- `main` is what a **leader** opens: there is no leader by default, and the
  defaults leave `main` empty. Set `keys.leader` (`"ctrl+b"`, as in tmux)
  and write the `main` binds you want: the leader then one key runs one
  (`ctrl+b |` splits); the leader twice sends it to the pane. See
  [A leader](#a-leader).

A sequence such as `alt+w n` is a level: after `alt+w` the screen waits for
the next key, with no timeout by default (`keys.timeout_ms`). If you pause for
600 ms (`keys.menu_delay_ms`), the **which-key menu** opens above the key line
with the keys you can press next, in columns (MOVE, PANES, GO, SYSTEM, then
columns other programs name). A key that opens a level is marked `›`. `esc`
cancels and clears this screen's selection, `backspace` goes up one level, and
an unbound key cancels and is swallowed. While the menu is open the key line
shows only the keys typed so far (`LEADER alt+w › workspaces`) and
`esc cancel`: the menu lists the rest.

`alt+/` lists every active bind of every map a key can reach (`root`, the
maps a bind enters, and `main` only with a leader) in a list you can type
to filter; `enter` runs the selected one. Binds of one map with one label
fold into one row the way the key line writes them (`alt+1-9 workspace n`,
`alt+shift+1-9 move to workspace n`): `→` (or `enter`) opens the folded
rows and `←` closes them. A query that matches one key of a closed fold
(`alt+3`) lists that key on its own.

For one key in one map, your config beats a registered bind, which beats a
built-in one. A level another program declares stays in the menu with its
label, dimmed while none of its keys works for the focused pane.

## Default keys

All in `root`, shown with `mod` as `alt`:

| Key | Action | What it does |
|---|---|---|
| `alt+h j k l`, `alt+←↓↑→` | `focus-left` ... `focus-right` | Move focus; `alt+h` / `alt+l` (`alt+←` / `alt+→`) past the edge focus the session's [drawer](drawers.md) on that side |
| `alt+H J K L`, `alt+shift+←↓↑→` | `swap-left` ... `swap-right` | Swap the focused pane with its neighbour |
| `alt+1`-`9` | `workspace-1` ... | Switch [workspace](sessions.md#workspaces) (an unused number starts it empty) |
| `alt+shift+1`-`9` | `pane-to-workspace` | Move the focused pane to that workspace; the screen stays unless it [follows](sessions.md#moving-a-pane-to-a-workspace) |
| `` alt+` `` | `workspace-last` | Back to the workspace this screen showed before |
| `alt+a` | `focus-attention` | Jump to the next pane that needs attention, in any session, most urgent first; a minimized one comes back |
| `alt+<` / `alt+>` | `pane-to-prev-screen` / `pane-to-next-screen` | Move the focused pane to the workspace the previous / next [screen](screens.md#moving-across-screens) shows (`alt+.` stays with the pane: readline's last argument) |
| `alt+t` | `open-terminal` | A shell at the end of the focus cycle (`pane.open` splitting the last tiled pane, far right), started where the focused pane's program is |
| `alt+\` / `alt+-` | `split-right` / `split-down` | Split the focused pane |
| `alt+q` | `close-pane` | Kill the focused pane and remove it (a pane tagged `confirm_close` asks first); focus goes to the pane before it in the focus cycle |
| `alt+z` | `zoom` | Zoom the focused pane (this screen only): `⤢` after the workspace name; moving focus ends it |
| `alt+m` | `minimize-pane` | Put the focused tile or float away; it keeps running and the status line lists it (see [Minimizing a pane](layout.md#minimizing-a-pane)) |
| `alt+M` | `restore-pane` | Bring back the pane of this workspace minimized last, with the focus on it. With a pane (`restore-pane p7`), that one, from any workspace or session |
| `alt+v` | `toggle-pane-float` | Float the focused pane, or put a float back in the tiles (see [Floats and popups](floats.md)) |
| `alt+V` | `toggle-floats` | Show or hide floats on this screen |
| `alt+o` | `focus-float` | Focus the next float |
| `alt+T` | `new-float` | A new shell in a float |
| `alt+r` | `map resize` | [Resize mode](#resize-mode) |
| `alt+y` | `copy-mode` | [Copy mode](copy.md#copy-mode): select and copy with vi keys |
| `alt+page_up` / `alt+page_down` | `scroll-page-up` / `-down` | Scroll a page (see [Copy, scroll and paste](copy.md)) |
| `alt+w`, then `w` / `r` / `n` / `x` | `workspace-picker` / `rename-workspace` / `new-workspace` / `close-workspace` | Pick, rename, make or close a [workspace](sessions.md#workspaces) |
| `alt+w`, then `s` / `1`-`9` | `swap-screens` / `workspace-here` | Exchange workspaces with the next screen; bring workspace n to this screen |
| `alt+s`, then `s` / `r` / `n` / `x` / `d` | `session-picker` / `rename-session` / `new-session` / `close-session` / `detach` | Pick, rename, make or close a [session](sessions.md#sessions), or detach |
| `alt+s`, then `N` | `new-session-options` | A new session, after a box asks for its name and directory (see [Sessions](sessions.md#sessions)) |
| `alt+e`, then `h` / `l` (or `←` / `→`) | `toggle-left-drawer` / `toggle-right-drawer` | Open or close the session's left / right [drawer](drawers.md) on this screen; an empty slot gets your shell |
| `alt+D` | `detach` | Detach this screen in one key, as `alt+s d` does; also in a [raw attach](#raw-attach) |
| `alt+n` | `pane.popup` | The [notification centre](notifications.md#the-notification-centre) |
| `alt+,` | `pane.popup` | [Settings](configuration.md#the-settings-popup): every config key, changed live |
| `alt+;` | `command-prompt` | Type a command name |
| `alt+Q` | `quit` | Stop venomx: every pane ends and every screen detaches. While panes run it asks first (`y` stops, `esc` keeps). Needs admin: every screen has it unless [isolation](isolation.md) is on, then only the owner's |
| `alt+escape` | `map lock pass` | [Lock mode](#lock-mode) |
| `alt+p` | `pane.popup` | The [command palette](palette.md): go to anything, run any action |
| `alt+d` | `pane.popup` | The [launchpad](launchpad.md): start an app |
| `alt+/` | `all-keys` | Searchable list of every key |

A default key no longer reaches the pane. If your shell or editor needs
`alt+←` and `alt+→` (word moves, say), unbind them with `false` and they go
to the pane again: `"keys": { "root": { "mod+left": false, "mod+right": false } }`.

The four popup keys (`alt+p`, `alt+d`, `alt+n`, `alt+,`) run the venomx the server
itself runs (`"program": "{venomx}"` in their args), not the first `venomx`
on your `PATH`, so a dev build or an upgrade you have not restarted yet
opens its own popups. A popup whose program fails stays open with what it
printed (`"on_exit": "keep_failed"`); press its key again to close it. A
`pane.popup` bind of your own can use `{venomx}` the same way.

Kept out on purpose, so shells and agent CLIs get them: `alt+enter` (a
newline in several agent CLIs), `alt+b`, `alt+f`, `alt+.` and
`alt+backspace` (readline word keys and last argument). `alt+d` does take
readline's delete-word from shells; to give it back, unbind it with `false`
and bind the launchpad to another key. `alt+1`-`9` do take
readline's digit argument from shells; if you use it, unbind them with
`false` (`"mod+1": false`, and so on). Other `alt` keys can still collide with
a program; see [Changing the keys](#changing-the-keys).

Each popup key and `alt+r` also has an action name, for a key of your own, the
command prompt or `screen run`: `open-palette`, `open-launchpad`,
`open-notifications`, `open-settings` and `resize-mode`. An action does what
your bind of that popup does, else what the built-in one does.

The [toast](notifications.md) actions `notify-open`, `notify-dismiss` and
`notify-act-1` to `notify-act-4` (on the newest toast) have no default key:
`alt+a` already goes to the pane that needs attention and `alt+n` opens the
centre. Bind them if you want them:

```json
"keys": { "root": { "mod+N": "notify-open", "mod+X": "notify-dismiss" } }
```

Shells started from the keyboard run your login shell and are removed when
they exit. `alt+q` sends SIGHUP to the pane's process group, escalates to
SIGKILL after two seconds, and removes the pane.

A pane tagged `confirm_close=<text>` asks before `alt+q` closes it: a box over
the pane shows the text, `x` closes it now and `esc` keeps it. A
`close_stop=<argv>` tag adds `s`, which runs that command and keeps the pane,
and `close_archive=<argv>` adds `A`, which runs that one and leaves the close
to it. The argv is words split on spaces, run with no shell, and a word
`{pane}`, `{workspace}` or `{session}` becomes the pane's. `pane kill` never
asks.

### Shifted keys and keyboard layouts

With the Kitty keyboard protocol (venomx turns it on wherever the host
supports it), a shifted key is matched by its `shift+` spelling first, then
by the character it typed. A digit key that types a symbol without shift
(French AZERTY: `&` on 1) counts as its digit. So `alt+1`-`9` and
`alt+shift+1`-`9` work on any layout.

A terminal without the protocol sends only the character. For it,
`alt+shift+1` is also bound as `alt+!` (and so on to `alt+(`); likewise
`alt+<` / `alt+>` are bound both as the characters and as `alt+shift+,` /
`alt+shift+.`, their keys on a US layout. These aliases are the characters
of a US layout. On another layout, bind the characters your
shifted digits type (`alt+"` for `alt+shift+2` on a German one) in
`keys.root`. On a German layout without the protocol, `alt+shift+6` types
`alt+&` and moves the pane to workspace 7, and `alt+shift+8` types `alt+(`
and moves it to workspace 9. Without the protocol an `alt` chord and many
other keys arrive as an Escape byte and more, so a lone Escape byte from the
terminal waits 25 ms for the rest of a possible sequence before it counts as
the `escape` key.

The `shift+` spelling coming first has a cost on a non-US layout with the
protocol: a key typed with shift runs the `shift+` bind of its key, not the
default bound to its character. On a German layout `alt+/` (shift+7) moves
the pane to workspace 7 instead of opening `all-keys`, and `alt+;`
(shift+,) moves the pane to the previous screen instead of opening the
command prompt. Without the protocol, a layout whose digit keys type
symbols without shift (French AZERTY: `&` on 1) reaches the `alt+!`-style
aliases unshifted: `alt+&` there moves the pane to workspace 7. With the
protocol, its `alt+1` switches to workspace 1 and `alt+shift+1` moves the
pane there, as on a US layout.

Your own binds win these ties: a bind of the character in your config
(`"mod+/": "all-keys"`, or anything else) beats a default `shift+` bind of
the same key, and a bind in the active map beats one in `root`. Between two
defaults, the `shift+` spelling wins. A default alias you don't want can be
unbound with `false` (`"mod+&": false`). A digit key's digit is the
exception: with the protocol, AZERTY's 1 key runs `alt+1` even if your
config binds `alt+&`; unbind `mod+1` to reach it. And with shift it runs
`alt+shift+1` even if your config binds `alt+1`, which is the unshifted key.

### A leader

For tmux-style keys, set a leader and write `main`, the map it opens for
one key. `docs/example/leader.json` in the venomx repository is a full
recipe with venomx's actions after `ctrl+b`: `h j k l` and the arrows,
`H J K L`, `1`-`9`, `tab`, `!`, `t`, `e`, `|` / `-`, `x`, `z`, `r`, `[`,
`f f` / `f n` / `f c` (floats), `w w` / `r` / `n` / `x`, `s s` / `r` / `n` /
`x`, `:`, `Q` (lock), `d` and `?`. A shorter one:

```json
"keys": {
  "leader": "ctrl+b",
  "main": { "|": "split-right", "-": "split-down", "z": "zoom", "d": "detach", "Q": "map lock pass" }
}
```

With a leader, the leader then `Q` also unlocks [lock mode](#lock-mode).

## Changing the keys

Binds are written in the `keys` section of your
[config](configuration.md#maps-and-binds), as maps of keys to actions:

```json
"keys": {
  "mod": "super",
  "root": {
    "mod+g": { "exec": ["lazygit-float", "{pane}"], "label": "lazygit" },
    "mod+l": false
  },
  "app": { "htop": { "pass": ["mod+p"], "hints": { "q": "quit" } } }
}
```

- `keys.mod` changes what `mod` means for every default at once (`alt`,
  `ctrl+alt`, `super`).
- A bind of the same keys replaces the default; `false` unbinds it, so the
  key reaches the pane.
- `keys.app.<id>.pass` gives a program (by its app id, the pane's `app`
  tag) the root keys it needs while it has focus: one key each.
- `keys.app.<id>.hints` names keys the program reads itself. While it has
  focus the key line shows them under its name, and the every-key menu
  (`mod+/`) lists them. They are only shown: the keys still reach the
  program.
- [Lock mode](#lock-mode) passes every key for a while.

`config check` reports binds that clash: the same keys twice in one map, or a
key that begins another (`g` and `g g`).

### Placeholders

An `exec` argv element, or a string value in a `do` bind's `args`, that is
exactly `{pane}`, `{workspace}` or `{session}` becomes the focused pane, its
workspace or its session; `{ticket}` becomes a ticket the screen mints for
the keypress. With no pane focused (an empty workspace), `{workspace}` and
`{session}` are the workspace the screen shows and its session. A
placeholder spliced into longer text (`--pane={pane}`) is refused.

A bind whose placeholder has no value does not run, and the status line says
which one. Add `?` to make one optional: `{pane?}`, `{workspace?}`,
`{session?}`. Without a value, an argv element that is the placeholder, or
`--flag={pane?}`, is dropped, and so is an `args` member whose value is one;
with a value it is filled in (`--near=p3`). The launchpad's `mod+d` passes
`--near={pane?}`, so on an empty workspace it opens the app as the
workspace's first pane.

Action names also work at the command prompt (`alt+;`). `:toggle-segment
<id>` hides or shows one [status line](status-line.md) segment on this
screen. `:pane-to-workspace 3` moves the focused pane to workspace 3
(`--follow` or `--follow=false` in place of `args.follow`), and
`:workspace-here 3` shows workspace 3 on this screen.

The prompt opens as a box at the top of the screen. As you type it lists the
matching command names, then venomx verbs under a `verbs` heading, each with
its description and, at the right, the key that runs it (for an action with
one) or the grant it needs. A verb that only one action sends (`pane.flip` for
`pane-flip`) is not listed beside that action; it shows when the action does
not match what you typed, and runs when typed. Use `↑` and `↓` to pick one and
`tab` to complete it, then `tab` again after `--` to complete a flag. The box
lists the picked verb's flags. `--pane`, `--workspace` and `--session` default
to the focused pane's, and other flags show their default when they have one.
A verb takes `--flag value` or `--flag=value`. A boolean flag can stand alone,
a value with spaces goes in double quotes, and arrays and objects are JSON:
`:pane.split --axis cols --argv ["htop"]`. `enter` runs the line, `esc`
cancels, and `ctrl+p` / `ctrl+n` step through the lines you ran before.

### Actions without a default key

These have no key until you bind one. They also run from the
[command palette](palette.md) (all but the last six) and at the prompt:

| Action | What it does |
|---|---|
| `focus-next` / `focus-prev` | Focus the next / previous pane |
| `workspace-next` / `workspace-prev` | Go to the next / previous workspace |
| `session-next` / `session-prev` | Go to the next / previous session, with every screen of this one |
| `session-next-here` / `session-prev-here` | The same for this screen only |
| `scroll-prev-command` / `scroll-next-command` | Scroll to the previous / next prompt (needs [shell integration](getting-started.md#shell-integration)) |
| `scroll-bottom` | Scroll back to the bottom |
| `clear-selection` | Clear this screen's selection |
| `notify-open` / `notify-dismiss` | Open / dismiss the newest toast |
| `scroll-line-up` / `scroll-line-down` | Scroll a line |
| `notify-act-1` to `notify-act-4` | Run an action of the newest toast |
| `dismiss-popup` | Close the focused popup |
| `send-leader` | Send the leader key to the pane |
| `focus --when`, `stash-toggle --when` | Find panes by their tags (below) |
| `toggle-segment` | Hide or show a status line segment |

The resize mode keys have action names too, such as `even-out` (`=`),
`pane-flip` (`f`) and `toggle-gaps` (`g`).

### Actions by tag

Two actions find panes by [tags](configuration.md) instead of position, in a
bind (`{"do": "stash-toggle", "args": {"when": {"app": "tasks"}}}`) or at
the prompt:

- `focus --when k=v` focuses the first pane of the session with those tags,
  showing it first if it is stashed.
- `stash-toggle --when k=v` stashes the matching tiled and floating panes of the active
  workspace (or of the session, when the workspace has none), or shows them again
  when all are stashed.

Several pairs (`--when a=b,c=d`, or more `--when` flags) must all match.

venomx cannot move the keyboard focus to another host terminal; that is
the host desktop's job.

## Keys of other programs

Another program (a desktop, for example) adds binds with `keys register
--name <name> --binds '[...]'`. Each bind names its `map` (`root` by
default), its `keys`, a `label`, and one of `do` (an action, with `args`),
`exec` or `emit`; `when` scopes it to panes with those tags (e.g.
`[{"key":"role","value":"git"}]`). `--labels '[{"keys":"g","label":"git"}]'`
names a level. A registered bind beats a built-in one, and your config beats
both. A key another registrant already holds, in the same map for a pane both
binds could match, is refused with `conflict.key`, which names the holder.
`keys list` shows every bind in one list with its state: `active`,
`overridden` (and by which bind) or, with `--pane`, `dimmed` when that pane's
tags rule it out. A bind in a map no key enters with your config (a `main`
bind with no `leader`, say) is marked `unreachable` (`"reachable": false` in
`--json`).

A program in a pane that reads its own keys names them with `keys hint
--hints '[{"key":"tab","label":"next field","short":"next"}]'`: the key line
shows them under the program's name (its pane's `app` tag) while the pane has
focus, and the every-key menu lists them. This binds nothing: the program gets
the keys as typed. It needs no right but write on its own pane, and replaces
what it set before; `keys hint` with no hints clears them. A program in a
popup lists its keys this way instead of in its box: the key line then shows
the popup's title, or the pane's `mode` tag when set, and only those keys. `keys list --pane`
lists a pane's hints, and every `keys list` the `keys.app` entries and the
fixed keys of venomx's own surfaces (copy mode and its search line, the
command prompt, the pickers, the rename and new-session boxes, the new-session box's directory
list and the confirms), which the every-key menu lists too.

A popup that asks for a key to record (the settings popup rebinding one)
adds `--capture`: while it has the screen's focus, the next key goes to it
even when the screen binds that key (`alt+n`), and the key line says
`press a key · esc cancels`. One key per request, then the wait ends; `esc`
ends it too. The keys that lock, unlock or quit still do so and are never
handed over. Only the program of a popup a key opened (a screen's own
binding, or a global popup) may ask, for its own pane (`denied.capture`).

A bind `{"keys":"j","emit":true}` runs nothing in the screen: it emits a
`keys.invoked` event (`name`, `keys`, `pane`, `workspace`, `session`,
`ticket`) on the session, that the program reads from `venomx events --json`.
On an empty workspace it still fires, without `pane`. The screen sends it as
`keys.emit`, which needs write access to the pane (with no pane, to the
workspace); a `ticket` in `keys.invoked` means the key was pressed in a
screen, since only the screen that minted a ticket can pass it on.

A **screen ticket** lets a product move the human who pressed a key. An `exec`
binding gets one through the `{ticket}` placeholder, and an emit binding
passes one in `keys.invoked`'s `ticket`. The ticket is single use and valid
for 10 seconds. Only the program that registered the key gets the ticket:
every other reader of the session sees `keys.invoked` without it, whether
`grants.isolation` is on or off. Only that program (or the pressing screen)
can spend the ticket, whatever its bind runs. A ticket from a bind in your own
config is tied to no program: whatever the bind runs can spend it.
`screen focus --ticket <t> --pane <p>` moves that screen to the pane,
switching session and workspace as needed.
`screen switch --ticket <t> --session <s>` moves it to another session. Only
that screen moves, unless `--all` is given: then every screen of its session
moves too, which needs write on them.

A command run in a pane has no ticket. It can pass `--from-pane <p>` instead
(for example `--from-pane $VENOMX_PANE`): every screen viewing that pane
moves. This needs write access to the pane and to each of those screens
(their session or the server). With isolation on, an app's own grants do
not give that: it needs a ticket, or a desktop's grants
([Isolation](isolation.md#what-only-a-desktop-may-do)). A popup may always hide
itself with `popup toggle --from-pane <itself> --pane <itself> --show false`.

`screen run` makes a screen run one of its actions, named as a bind's `do`
names it (`zoom`, `copy-mode`, `workspace-picker`), with `--args` as a
bind's `args` (`--command pane-to-workspace --args '{"workspace":3}'`). It
picks the screen as `screen focus` does, with the same rights: `--ticket`,
`--from-pane` or `--screen`. The screen runs it as if its key were pressed;
when a popup has the focus, it runs on the pane behind the popup. Verbs are
not actions: call them directly.

An `exec` bind's program gets no token of its own: with isolation on it may
only read. To act on the screen that ran it, pass it `{ticket}` and have it
call `venomx screen run --ticket <t> --command <action>` (or `screen focus`,
`screen switch` with the ticket).

A screen that `screen switch` moves keeps its screen id in the new session,
and for 5 seconds it still counts as viewing the global popups it showed, even
while it reconnects. So `popup toggle --from-pane <popup>` right after the
switch (to hide a popup that switched the session) reaches the moved screen.

## Resize mode

`alt+r` keeps the `resize` map open until `esc` or `enter`. Each pane's size
shows on its border.

| Keys | What they do |
|---|---|
| `h l`, `←` `→` | The focused pane narrower / wider |
| `j k`, `↓` `↑` | Taller / shorter |
| `H L J K` | The same by five cells |
| `=` | Every split of the workspace even |
| `f` | `pane-flip`: turn the focused pane's split between side by side and stacked |
| `g` | `toggle-gaps`: turn the [gaps](layout.md#gaps) between and around the tiles off or on, on every screen |
| `tab` | Next pane |

The `root` keys still work in resize mode.

With a float focused, resize mode resizes the float itself (see
[Floats and popups](floats.md#moving-and-resizing-a-float)); with a drawer
focused, `h` and `l` move its edge line (see [Drawers](drawers.md#width)).

## Lock mode

`alt+escape` sends every key to the pane, the `root` keys included, until you
press `alt+escape` again or `ctrl+alt+b` (with a leader, the leader then `Q`
too). `alt+escape` needs a terminal that reports it unambiguously, with the
Kitty keyboard protocol (venomx turns it on wherever the host supports it);
elsewhere two `esc` presses stay two `esc` presses. Lock mode is also on the
command prompt: `alt+;` then `lock`.
The status line shows `LOCKED` and the key line says so; the panes get no
frame. Use it for a nested multiplexer or a program that needs the `alt`
keys.

## Raw attach

`--raw=true` with `--pane` hands one pane straight to your terminal: venomx
replays the pane's history and screen, then forwards output without drawing
anything itself, so your terminal's own scrollback and selection work.
`alt+D` detaches (your one-key bind of `detach`, if you moved it): in its
legacy form `ESC D` (an `alt` bind only), or in its Kitty keyboard protocol
form when the pane's program turned the protocol on (`CSI 100;4u`). With a
leader set, the leader
then `d` detaches too and the leader twice sends it to the pane. Every other
key goes to the pane.

venomx strips from the stream what your terminal would answer, clipboard reads,
kitty file transfers, and control strings it does not know. Kitty graphics pass
while `images.show` is on, except those that name a file or shared memory;
sixel and iTerm2 images always pass. Images sent before you attached are not
replayed. Clipboard
writes pass for panes you can write to, unless `pane_stream.raw_clipboard` is
`"off"`. If your terminal's size differs from the pane's, raw mode switches to
the normal emulated view for the rest of the attachment.
