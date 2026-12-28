---
title: Apps in venomx
description: What a program in a pane can rely on, and how it talks to venomx about itself.
order: 160
section: Build on it
---

An app is any program in a pane. To a TUI, the terminal is the protocol it
speaks, so this page first says what that terminal does inside venomx,
feature by feature. An app that knows about venomx can also name itself,
name its keys, post notifications and read the theme and its own pane, with
the `venomx` CLI alone and rights on its own pane only: see
[Talking to venomx](#talking-to-venomx).

## How a pane's terminal works

The server runs one terminal emulator per pane. It reads everything the
program writes, keeps the pane's screen, and answers the program's queries
itself. Each attached screen then draws the panes from that state onto its
own host terminal, and turns host input into bytes for the focused pane in
the encoding that pane asked for. Nothing the program writes reaches the host
terminal directly, so a feature works in a pane only when venomx carries it
across.

The layers behave the same: a tiled pane, a float, a popup and a drawer get
the same terminal. The notes below say where one differs. A raw single-pane
attach (`venomx attach --pane p0 --raw=true`) passes output to the host
instead and is not covered here.

## Terminal features

**yes**: works as in a plain terminal. **partial**: works with the limits
noted. **no**: the program gets nothing, or the feature does nothing.
**Checked** says how the row was checked: against the code, or by running
queries in a pane of a throwaway server.

| Feature | Status | In venomx | Checked |
|---|---|---|---|
| Resize (`SIGWINCH`) | yes | The pane's PTY takes the size of its rectangle: on a layout change, a drawer that pushes the tiles aside, a float moved or resized, a host terminal resize, and zoom (the zoomed pane takes the whole workspace area; unzoom gives its tiled size back). Changes within 30 ms are coalesced. When several screens show the pane, it takes the size of the screen that typed into it last. | code, run |
| Focus reports (mode 1004) | yes | A pane has focus while a screen focuses it and that screen's host terminal has focus; with several screens, one is enough. A program that turned the mode on gets `CSI I` when the pane gains focus and `CSI O` when it loses it: focus moves to another pane, the host terminal loses focus or the screen detaches. Nothing is sent when the mode is turned on. | code |
| Mouse (modes 1000, 1002, 1003, 1006) | yes | Encoded for the pane's own modes, with coordinates relative to the pane, in every layer. Shift+mouse is kept for venomx's own selection. SGR pixel mode (1016) works when the host reports its cell size. | code |
| Bracketed paste (mode 2004) | yes | A host paste goes to the focused pane, wrapped in `CSI 200~` and `CSI 201~` when the pane turned the mode on. | code |
| Kitty keyboard protocol | partial | Flags the program pushes are honoured and `CSI ? u` reports them. Full fidelity needs a host terminal with the protocol: venomx asks the host for it, and keys a legacy host cannot tell apart reach the pane as that host sent them. | code, run |
| Title (OSC 0, OSC 2) | partial | Shown in the pane's border and used to name the pane. Passed on as the host terminal's title only with `attach.host_title` on: a screen then sets its host's title to its focused pane's, and puts the host's own back at detach. | code, run |
| Working directory (OSC 7) | yes | Kept per pane and shown in its border. | code |
| Hyperlinks (OSC 8) | yes | Screens draw linked text inside OSC 8, so it is clickable in a host terminal that supports links. The link's URI is passed on, its `id=` is not: two separate links side by side with the same URI become one link on the host. | code, run |
| Clipboard (OSC 52) | partial | While a screen shows the pane, a write reaches the host clipboard through one screen (the one whose terminal has focus, else the most recently active), unless `clipboard.write` is off or it is over `clipboard.max_bytes`. A pane on no screen copies nothing. Reads get no reply. The `DA1` reply lists clipboard support. | code |
| Prompt marks (OSC 133) | yes | Used to jump between prompts in copy mode, and to tell when a command starts and ends, with its exit code. | code |
| Program status (OSC 7501) | yes | `OSC 7501 ; ?` is answered. A report that the program is blocked marks the pane for attention. | code, run |
| Synchronised output (mode 2026) | yes | A screen holds a pane's redraw until the mode turns off, for at most one second. | code, run |
| True colour | partial | RGB cells reach the host unchanged, and `XTGETTCAP RGB` says 8 bits. A screen on a host without true colour shows them as the nearest colour it has. venomx sets `COLORTERM=truecolor` in every pane. | code, run |
| Palette (OSC 4, OSC 21) | partial | A true-colour screen paints indexed colours 0 to 15 in the theme's 16 ANSI colours, and queries for them are answered with those. Any other screen leaves indexed colours to the host terminal's own palette, and queries for 0 to 15 are answered from it when the screen reported it, else not at all. 16 to 255 are painted by the host and answered from built-in defaults. A program's palette changes are kept but not shown. | code, run |
| Foreground, background, cursor colour queries (OSC 10, 11, 12) | partial | Answered with the colours the screen paints the pane in: a true-colour screen reports the theme's, any other screen the host terminal's own when it reported them, else nothing is answered. A theme change reaches the pane at once. No answer while no screen is attached. | code, run |
| Light or dark (`CSI ? 996 n`) | partial | Answered from the luma of the background in the OSC 11 answer, under the same condition. | code, run |
| Light or dark changes (mode 2031) | yes | A program that turned the mode on gets `CSI ? 997 ; 1 n` (dark) or `CSI ? 997 ; 2 n` (light) whenever the answer to `CSI ? 996 n` changes, such as after a theme change. | code |
| Bell (BEL) | partial | Marks the pane for attention when it has none (`attention.from_bell`), or posts a notification with `notify.bell = "notify"`. Not rung on the host terminal. | code |
| Notifications (OSC 9, OSC 777) | yes | Posted as notifications from the pane, unless a focused screen shows it (`notify.inband`). See [Notifications](notifications.md#from-a-program-in-a-pane). | code |
| Notifications (OSC 99) | no | Parsed and dropped. | code |
| Device attributes (`DA1`, `DA2`, `DA3`), `XTVERSION`, `XTGETTCAP` | yes | Answered by the server: `DA1` `CSI ? 62;22;52 c`, `DA2` `CSI > 1;0;0 c`, `XTVERSION` `venomx <version>`, `XTGETTCAP TN` the pane's `TERM` (`xterm-256color`). | run |
| Mode queries (`DECRQM`), `DECRQSS`, `DSR`, size reports (`CSI 14/18 t`) | yes | Answered by the server from the pane's own state. Pixel sizes are 0 until a screen reports its cell size. | run |
| Alternate screen (modes 1049, 47, 1047) | yes | Kept per pane. The host terminal's own screens are not touched. | code |
| Cursor shape (`DECSCUSR`) and visibility | yes | The focused pane's shape and visibility are set on the host cursor. | code |
| Images: sixel | no | Not supported, and not advertised in `DA1`. | code |
| Images: kitty graphics | partial | Screens draw the images a program sends in the escape sequence itself (RGB, RGBA, PNG), up to `images.max_bytes` for each pane, also in history and in copy mode. An image keeps its aspect ratio within its cells. Animations do not play. `attach --raw=true` passes them to the host terminal. Files and shared memory are refused. A program that asks gets an answer while a screen is attached whose terminal can show images (kitty, Ghostty, in true colour), or when the last screen to leave was one. Otherwise, and with `images.show` off, it gets none and sees no support. | code, run |

### Images

A program shows images in a pane with the kitty graphics protocol. It is on by
default, and three things must hold:

- **The terminal you attach from** is kitty or Ghostty, in true colour. In
  WezTerm, iTerm2 and others the pane works and its images are not drawn. A
  [raw attach](keys.md#raw-attach) passes them on to any terminal.
- **The program sends the image itself** (`t=d`, in one escape sequence or in
  parts), as RGB, RGBA or PNG. venomx refuses the name of a file, a temporary
  file or shared memory, and answers such a query with an error, so a program
  that asks first falls back to sending the data.
- **`images.show` is on**, the image fits in `images.max_bytes`
  ([Configuration](configuration.md)), and no side is over 10,000 pixels.
  Screens draw no image over 256 MiB, whatever `max_bytes` is.

An image is part of its pane: it is cut off at the pane's edge, scrolls with
the text, is there in history and copy mode, and goes when the program deletes
it, or the pane closes. It stays in the server when you detach, and is drawn
again when you attach. A [checkpoint](daemon.md#checkpoints-and-restore) holds
no images, so they are lost when the server stops.

Some programs, such as the coding agent pi, do not ask the terminal. They look
for its name in the environment, `TERM_PROGRAM=ghostty` or `KITTY_WINDOW_ID`
for example, which a pane has from the terminal the server was started in (see
[The environment](#the-environment)). When such a program shows no images
because the server was started elsewhere, give the pane the name:

```sh
venomx pane open --session s0 --env '[{"name":"TERM_PROGRAM","value":"ghostty"}]' --argv '["pi"]'
```

If the server was started inside tmux, pi also needs `--env-unset '["TMUX"]'`.

When it sends images that your terminal cannot show, set `images.show` to
`false`, or use the program's own setting (`PI_IMAGE_PROTOCOL=none` for pi).

In kitty, an image can hide the cursor of copy mode while the cursor is on it.

## Talking to venomx

No library is needed: an app runs the `venomx` CLI, which finds the server
and the app's identity in the environment venomx gives every pane. Every
verb takes `--json`, and `venomx <verb> --help` lists its flags.

### The environment

| Variable | What it is |
|---|---|
| `VENOMX_SOCKET` | The server's socket. The CLI uses it. |
| `VENOMX_TOKEN` | The pane's own token: who the app is to the server. The CLI sends it. Keep it to yourself. |
| `VENOMX_PRINCIPAL` | The pane's principal (`g3`): the name the server knows it by. |
| `VENOMX_PANE` | The pane's id (`p2`). Informational: verbs that act on "my pane" find it from the token. |
| `TERM` | `xterm-256color`. |
| `COLORTERM` | `truecolor`: a pane may use 24-bit colour. On a host that shows fewer colours, attach draws each one as the nearest colour the host has. |

A pane also inherits the environment the server was started with, without what
names a terminal whose images panes do not show: `WEZTERM_*`, `ITERM_*`,
`WARP_*`, and `TERM_PROGRAM` with its version when it is one of those three.
The names of Ghostty and kitty stay while `images.show` is on, because some
programs look only at these before they send an image; with it off they go
too, for panes opened from then on: their `TERM_PROGRAM`,
`GHOSTTY_RESOURCES_DIR`, `GHOSTTY_BIN_DIR`, `GHOSTTY_SHELL_FEATURES`,
`KITTY_WINDOW_ID`, `KITTY_PID` and `KITTY_LISTEN_ON`.
`pane open --env` can set any of them.

When `VENOMX_PANE` is unset, the program does not run in a venomx pane. It
should then work as a plain terminal program, or stop and say so.

### Identity

The server knows an app by its token, never by what it claims. `venomx
whoami --json` prints the principal, the pane and its rights. To the person,
an app is its pane's `app` tag: the key line, pickers and notifications show
it. venomx sets it to the program's name (`sh` for a script run by `sh`), so
a script names itself with `pane tag`. A `title` tag names the pane in its
border, over the title the program reports with OSC 0 or 2.

### What an app may do to its own pane

Each of these needs rights on the app's own pane only, which every pane
holds on itself:

| Call | What it does |
|---|---|
| `pane get` | Read the pane: ids, tags, attention, layer, size, the screens viewing it. No `--pane` means its own. |
| `pane tag --pane <self>` | Set its `app`, `title` and other tags (never `owner`). |
| `keys hint` | Name the keys it reads itself, for the key line and the every-key menu. It binds nothing: the keys still reach the app as typed. No hints clears them. |
| `notify post` | Post a notification about itself, with up to four actions; `--wait` answers with the one picked. See [Notifications](notifications.md#actions). |
| `notify close` | Withdraw its own notification. |
| `pane popup --argv '[..]'` | Open a popup of its own, anchored to its pane: see [A popup of its own](#a-popup-of-its-own). |
| `pane attention --pane <self>` | Ask for the person, or clear it. |
| `theme get --from-pane <self>` | The colours the screen showing it paints with; with no screen showing it, the server's theme, and `source` says which (`screen` or `server`). `theme.changed` fires on a change (see [Themes](themes.md#for-apps)). |
| `protocol get` | The server's verbs, events and capabilities, to test for a feature by name before using it. |
| `events --json` | Events about its own pane and session. |

A program that knows nothing of venomx still notifies with OSC 9 or 777 and
asks for the person with a bell: see the table above.

An app does not arrange itself, run your desktop or bind keys for anyone
else: placing, resizing and stashing panes, global popups, drawers and
registered keys belong to you and your desktop.

### A popup of its own

`venomx pane popup --argv '["picker"]'` without `--ticket`, run from a pane,
opens a popup anchored to that pane: a dialog, a picker, a confirmation. No
key press asked for it, so it is limited:

- It opens only while a screen shows the pane. Otherwise the call fails
  with `not_found.viewer`: an app in the background never pops over you.
- Screens show it only while they show the pane: switch to another
  workspace and it hides with its app, come back and it is there. It takes
  the focus only on a screen whose focus is on the pane.
- One at a time: while the pane has a popup open, another call fails with
  `conflict.popup_open`.
- It is always the caller's own pane; there is no way to name another.
- The popup's program is a child of the app: it loses its rights when the
  app's program exits, and the popup is closed when the pane is removed or
  its program exits. The dismiss key closes it as any popup.

Placement takes the usual fields (`--preset`, `--width`, `--height`,
`--anchor`, `--title`), against the pane's rectangle: the popup is drawn
over its pane. A pane smaller than the popup's minimum size gives the
workspace area instead.

### Walk-through: examples/app.sh

`examples/app.sh` in the venomx repository is a complete app in about 80
lines of POSIX sh. Run it in a pane:

```sh
venomx pane open --argv '["sh","examples/app.sh"]'
```

1. It checks `VENOMX_PANE` and stops with a plain message outside venomx.
2. It reads itself with `venomx pane get --json` and takes its pane and
   session ids from the reply (`sed` is enough for these flat fields).
3. It names itself:

   ```sh
   venomx pane tag --pane "$pane" \
       --set '[{"key":"app","value":"example"},{"key":"title","value":"example app"}]'
   ```

4. It checks that the server has `keys.hint`, then names its three keys.
   The key line shows them under `example` while its pane has focus:

   ```sh
   venomx protocol get --json | grep -q '"keys.hint"' &&
       venomx keys hint --hints '[{"key":"n","label":"notify me"},{"key":"p","label":"popup"},{"key":"q","label":"quit"}]'
   ```

5. It reads the theme the pane is painted in with `theme get --from-pane`.
   When no screen shows the pane, the reply is the server's theme (with
   `"source":"server"`), so it needs no fallback of its own.
6. It reads its keys itself from the terminal (`stty -icanon -echo`, then
   one byte at a time). The hints only told the person about them.
7. On `n` it posts a notification with two actions and waits, in the
   background so keys keep working:

   ```sh
   pick=$(venomx notify post --summary "Hello from example" \
       --action ok=OK,flag=Flag --tag hello --wait)
   ```

   The toast shows the buttons. When the person picks Flag, the app marks
   its pane with `pane attention --level info`.
8. On `p` it opens a popup of its own, anchored to its pane, that waits
   for a key (see [A popup of its own](#a-popup-of-its-own)):

   ```sh
   venomx pane popup --width 40 --height 5 --title example \
       --argv '["sh","-c","echo A popup of the example app.; echo Any key closes it.; stty -icanon -echo; dd bs=1 count=1 2>/dev/null"]'
   ```

   A second `p` while it is open is refused with `conflict.popup_open`.
9. On `q`, or when it is killed, it clears its hints with a bare `keys hint`
   and its attention with `pane attention --clear=true`, and puts the
   terminal back.

### With isolation on

The example runs unchanged with [isolation](isolation.md) on: every call
above is on its own pane. What changes:

- The same calls on any other pane fail with `denied.*`. It still reads the
  other panes of its own session, but nothing outside it.
- A notification it posts is at most `normal` urgency, and its tag is
  stored under its principal's name (`g3.hello`), so it never takes over
  another app's notification. It may not invoke, dismiss or mark read any
  notification, its own included: the person does that.
- It cannot raise its own pane, move a screen, open a global popup or
  register keys. A key the person presses can hand it a screen ticket for
  that: see [What only a desktop may do](isolation.md#what-only-a-desktop-may-do).
