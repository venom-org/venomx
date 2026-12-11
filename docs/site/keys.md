---
title: Keys and the screen
order: 2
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
| `alt+h j k l`, `alt+←↓↑→` | `focus-left` ... `focus-right` | Move focus; `alt+h` / `alt+l` (`alt+←` / `alt+→`) past the edge focus the session's [drawer](desktops.md) on that side |
| `alt+H J K L`, `alt+shift+←↓↑→` | `swap-left` ... `swap-right` | Swap the focused pane with its neighbour |
| `alt+1`-`9` | `workspace-1` ... | Switch workspace (an unused number starts it empty) |
| `alt+shift+1`-`9` | `pane-to-workspace` | Move the focused pane to that workspace; the screen stays unless it [follows](#moving-a-pane-to-a-workspace) |
| `` alt+` `` | `workspace-last` | Back to the workspace this screen showed before |
| `alt+a` | `focus-attention` | Jump to the next pane that needs attention, in any session, most urgent first |
| `alt+<` / `alt+>` | `pane-to-prev-screen` / `pane-to-next-screen` | Move the focused pane to the workspace the previous / next [screen](screens.md#moving-across-screens) shows (`alt+.` stays with the pane: readline's last argument) |
| `alt+t` | `open-terminal` | A shell at the end of the focus cycle (`pane.open` splitting the last tiled pane, far right), started where the focused pane's program is |
| `alt+\` / `alt+-` | `split-right` / `split-down` | Split the focused pane |
| `alt+q` | `close-pane` | Kill the focused pane and remove it (a pane tagged `confirm_close` asks first); focus goes to the pane before it in the focus cycle |
| `alt+z` | `zoom` | Zoom the focused pane (this screen only): `⤢` after the workspace name; moving focus ends it |
| `alt+v` | `toggle-pane-float` | Float the focused pane, or put a float back in the tiles |
| `alt+V` | `toggle-floats` | Show or hide floats on this screen |
| `alt+o` | `focus-float` | Focus the next float |
| `alt+T` | `new-float` | A new shell in a float |
| `alt+r` | `map resize` | [Resize mode](#resize-mode) |
| `alt+y` | `copy-mode` | [Copy mode](#copy-mode): select and copy with vi keys |
| `alt+page_up` / `alt+page_down` | `scroll-page-up` / `-down` | Scroll a page |
| `alt+w`, then `w` / `r` / `n` / `x` | `workspace-picker` / `rename-workspace` / `new-workspace` / `close-workspace` | Pick a workspace from a list (`1`-`9` go to one, `ctrl+r` renames the selected one, `ctrl+x` twice closes it), rename the current one (`enter` renames, `esc` cancels), new workspace, close the workspace |
| `alt+w`, then `s` / `1`-`9` | `swap-screens` / `workspace-here` | Exchange workspaces with the next screen; bring workspace n to this screen |
| `alt+s`, then `s` / `r` / `n` / `x` / `d` | `session-picker` / `rename-session` / `new-session` / `close-session` / `detach` | Pick a session from a list and switch every screen of this session to it (`alt+enter`: this screen only; `ctrl+r` renames the selected one, `ctrl+x` closes it, `ctrl+n` makes a new one), rename the current session, a new session with a shell that this screen switches to, close the session (one with panes asks first: `y` closes, `esc` keeps), detach |
| `alt+s`, then `N` | `new-session-options` | A new session, after a box asks for its name and the working directory of its shell. The directory starts as the focused pane's, and `~` starts at your home. `tab` (or `up` / `down`) moves between the two lines, `enter` makes the session and switches this screen to it, `esc` cancels. A directory that is not absolute is refused in the box. One the server cannot enter is refused too, and no session is made. The session is tagged `root` with the directory, as the launchpad's folder sessions are. An empty name or directory keeps the `new-session` defaults |
| `alt+e`, then `h` / `l` (or `←` / `→`) | `toggle-left-drawer` / `toggle-right-drawer` | Open or close the session's left / right [drawer](desktops.md#drawers-and-popups) on this screen: opened it takes the focus, closed the focus goes back. With no drawer on that side, your shell starts in one, where the focused pane's program is; `exit` empties the slot again. A drawer a program set there is opened and closed, never replaced |
| `alt+D` | `detach` | Detach this screen in one key, as `alt+s d` does; also in a [raw attach](#raw-attach) |
| `alt+n` | `pane.popup` | The [notification centre](notifications.md#the-notification-centre) |
| `alt+,` | `pane.popup` | [Settings](configuration.md#the-settings-popup): every config key, changed live |
| `alt+;` | `command-prompt` | Type a command name |
| `alt+Q` | `quit` | Stop venomx: every pane ends and every screen detaches. While panes run it asks first (`y` stops, `esc` keeps). Needs admin: every screen has it unless [isolation](isolation.md) is on, then only the owner's |
| `alt+escape` | `map lock pass` | [Lock mode](#lock-mode) |
| `alt+p` | `pane.popup` | The [launchpad](launchpad.md) |
| `alt+/` | `all-keys` | Searchable list of every key |

A default key no longer reaches the pane. If your shell or editor needs
`alt+←` and `alt+→` (word moves, say), unbind them with `false` and they go
to the pane again: `"keys": { "root": { "mod+left": false, "mod+right": false } }`.

The three popup keys (`alt+p`, `alt+n`, `alt+,`) run the venomx the server
itself runs (`"program": "{venomx}"` in their args), not the first `venomx`
on your `PATH`, so a dev build or an upgrade you have not restarted yet
opens its own popups. A popup whose program fails stays open with what it
printed (`"on_exit": "keep_failed"`); press its key again to close it. A
`pane.popup` bind of your own can use `{venomx}` the same way.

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

### Moving a pane to a workspace

`pane-to-workspace` moves the focused pane to the workspace numbered in
`args.workspace` (an unused number starts it). By default the screen stays
where it is. With `screens.follow_move` set to `true` in the config (it
applies at once on reload), the screen follows the pane: once the move
succeeds it shows that workspace with the moved pane focused, as `alt+<n>`
would, so a workspace another screen shows swaps or mirrors by
`screens.same_workspace`. `args.follow` (`true` or `false`) on one bind
overrides the config for that bind, so some move keys can show the workspace
and others stay. This one moves the pane to workspace 1 and shows it:

```json
"keys": {
  "root": {
    "mod+shift+1": { "do": "pane-to-workspace", "label": "move and show", "args": { "workspace": 1, "follow": true } }
  }
}
```

No default key moves and shows: `alt+shift+1`-`9` stay put unless the
config follows, and a bind or two with `args.follow` covers the other way.

Only moves this screen starts follow. A pane moved by another screen, the
CLI or a program never moves a screen, and `pane-to-next-screen` /
`pane-to-prev-screen` keep focus where it is.

Kept out on purpose, so shells and agent CLIs get them: `alt+enter` (a
newline in several agent CLIs), `alt+b`, `alt+f`, `alt+d`, `alt+.` and
`alt+backspace` (readline word keys and last argument). `alt+1`-`9` do take
readline's digit argument from shells; if you use it, unbind them with
`false` (`"mod+1": false`, and so on). Other `alt` keys can still collide with
a program; see [Changing the keys](#changing-the-keys).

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
with a value it is filled in (`--near=p3`). The launchpad's `mod+p` passes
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
command prompt, the pickers, the rename and new-session boxes and the confirms), which the
every-key menu lists too.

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
| `tab` | Next pane |

The `root` keys still work in resize mode.

## Copy mode

`alt+y` starts copy mode on the focused pane: a block cursor you move over the
pane's screen and history with vi keys, to select text and copy it with OSC
52. The status line shows `COPY`, the right of the pane's top border shows
where the cursor is (`line n of m · p% · following off`, and `match i of n`
after a search), and the view scrolls to keep the cursor on screen. The
selection is drawn on the theme's `selection` role, search matches on its
`yellow` hue. Copy mode is this screen's own, like scrolling.

| Keys | What they do |
|---|---|
| `h j k l`, arrows | Move by a cell or a row |
| `w b e`, `W B E` | Next word, previous word, end of word (`W B E`: words split by blanks only) |
| `0` / `^` / `$`, `home` / `end` | Start of the row, first character, last character |
| `gg` / `G` | Oldest row of the history / the last row; `5G` goes to row 5 |
| `H` / `M` / `L` | Top, middle, bottom of the view |
| `ctrl+u` / `ctrl+d`, `ctrl+b` / `ctrl+f`, `pgup` / `pgdn` | Half a page, a page |
| `{` / `}` | Previous / next command (OSC 133 prompt marks) |
| `/` / `?`, then text and `enter` | Search forward / backward through the history, wrapping around |
| `n` / `N` | Repeat the search the same / the other way |
| `v` / `V` | Start or stop a character / line selection |
| `o` | Jump to the other end of the selection |
| `y`, `enter` | Copy the selection and leave; `y` with nothing selected copies the row |
| `Y` | Copy the cursor's row and leave |
| `esc` | Drop the selection; a second `esc` leaves |
| `q`, `ctrl+c` | Leave without copying |

The search line takes the pane's last row while you type it (the key line
folds meanwhile), with `match i of n` at its right (`backspace`, `ctrl+u` to
clear, `esc` to cancel). Search is plain text with smart case: lowercase
matches either case, and an uppercase letter makes it exact. The cursor lands
on the start of the match, so `v` and a motion select from there, and the
matches in view stay highlighted. `enter` on an empty line searches for the
last text again.

A number before a motion repeats it (`5j`, `3w`). A mouse selection replaces
the keyboard one. Leaving returns the pane to its live screen.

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

## Mouse

- The wheel scrolls the pane under the pointer.
- A left drag selects text and copies it with OSC 52, so it reaches your
  system clipboard if your terminal allows OSC 52.
- If the program in the pane asks for mouse events (vim, htop), they go to it,
  with coordinates relative to the pane. Hold `shift` at the start of a
  gesture to scroll or select locally anyway.
- `ctrl+shift+c` copies the selection again, as your terminal's own copy key
  would; it does not reach the pane. With no selection it does reach it.
- Typing returns a scrolled pane to its live screen and drops the selection.
  `ctrl` or `shift` pressed alone does neither.
- A left click on a status line segment runs that segment's click action, if
  it has one.
- Drag a float by its top border (the title line) to move it, or by its left,
  right or bottom border to resize it. While a key sequence waits for its next
  key (after `alt+w`, or the leader), a drag anywhere inside a float moves it.
  See [Floats and popups](#floats-and-popups).

## Paste

The screen turns on bracketed paste in your terminal. A paste skips the key
bindings and goes to the pane where it started, wrapped in bracketed-paste
markers only if that pane asked for them.

## Floats and popups

Each workspace has a layer of **floating panes** above its tiles. A float is
drawn by every screen showing the workspace, at a size and place resolved
against that screen's own workspace area, and it never takes focus on its own.
Nothing behind a float is dimmed. Its border is in the signal colour on the
focused float and in the rule colour on the others, with its title at the
left; at the right end are its size in resize mode, copy mode's state or its
note, else which float it is (`2 of 3`) and the float keys. While the
workspace has floats, the top line shows `◰ n floats` before the clock, also
while they are hidden.

| Key | Does |
|---|---|
| `alt+V` | Show or hide floats on this screen |
| `alt+o` | Focus the next float |
| `alt+T` | A new shell in a float |
| `alt+v` | Float the focused pane, or put a float back in the tiles |
| `alt+q` | Close the focused pane or popup |

Floats are created with `venomx pane float`, usually from a named preset:

```sh
venomx pane float --workspace w0 --argv '["htop"]' --preset user.monitor
venomx pane float --workspace w0 --argv '["htop"]' \
    --width 60% --height 40% --anchor bottom_right --border rounded
```

`alt+v` floats the focused pane at the `floats.default` size and keeps your
focus on it, showing floats again if you had hidden them. On a float it does
the opposite: the pane splits the largest tile of the workspace, side by side
when that tile is wide and stacked when it is tall. Popups stay popups.

**Moving and resizing a float.** With a float focused, resize mode (`alt+r`,
then `h j k l` or the arrows) resizes the float itself rather than a divider:
`l` and `j` grow it by one cell, `h` and `k` shrink it, and its top-left
corner stays put. With the mouse, drag the title line to move it, or a side
or bottom border (or a bottom corner) to resize it. A float stays inside the
workspace and never gets smaller than its `min_cols` and `min_rows`. When you
let go, the new size and place are saved for the workspace, in cells, so every
screen shows it there. Popups do not move.

**Resizing a drawer.** With a drawer focused, resize mode's `h` and `l` move
its inner edge: toward the panes widens it, toward its own side narrows it
(`l` widens the left drawer, `h` the right one). With the mouse, drag the
drawer's edge cell. The new width keeps the drawer's unit, cells or a percent
of the screen's width, and goes to every screen of the session; the drawer's
`min_width` and `max_width` still bound it.

**Hidden floats in the status line.** The status line's pane blocks list the
workspace's floats after its tiles. While `alt+V` hides floats on your screen,
their blocks stay, drawn dimmed and marked `⊘`, so you can still see what
runs in them.

`pane place` moves a pane between the tiled and floating layers, and
`pane raise` puts a float on top. Presets live in
[configuration](configuration.md#floats).

A **popup** is a float that appears on one screen only, takes its focus, and
closes when its process exits, when you dismiss it, or when the screen
detaches. A key binding opens one by passing the screen's `{ticket}` to
`pane popup`. An app may also open one of its own, anchored to its pane,
which shows wherever that pane is shown (see
[Apps](apps.md#a-popup-of-its-own)).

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

venomx strips terminal queries and clipboard reads from the stream. Clipboard
writes pass for panes you can write to, unless `pane_stream.raw_clipboard` is
`"off"`. If your terminal's size differs from the pane's, raw mode switches to
the normal emulated view for the rest of the attachment.
