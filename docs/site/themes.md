---
title: Themes
order: 100
section: Make it yours
---

venomx draws its chrome (the status line, borders, floats and popups) by
**role**, never by a fixed colour. A theme gives every role, hue and ANSI
colour a value. Fifteen themes are built in: venomx's own `trve` (dark, the
default) and `bone` (light), and ports of four popular families. You can add
your own as small JSON files.

## Built-in themes

| Name | Kind | Family |
|---|---|---|
| `trve` | dark | venomx |
| `bone` | light | venomx |
| `catppuccin-mocha` | dark | Catppuccin |
| `catppuccin-macchiato` | dark | Catppuccin |
| `catppuccin-frappe` | dark | Catppuccin |
| `catppuccin-latte` | light | Catppuccin |
| `tokyonight-night` | dark | Tokyo Night |
| `tokyonight-storm` | dark | Tokyo Night |
| `tokyonight-moon` | dark | Tokyo Night |
| `tokyonight-day` | light | Tokyo Night |
| `gruvbox-dark` | dark | gruvbox |
| `gruvbox-light` | light | gruvbox |
| `rose-pine` | dark | Rosé Pine |
| `rose-pine-moon` | dark | Rosé Pine |
| `rose-pine-dawn` | light | Rosé Pine |

The ported themes take their colours from each project's own palette and
terminal colours, mapped to venomx's roles by the project's style guide.
gruvbox is its medium contrast. With thanks to their authors:

- [Catppuccin](https://github.com/catppuccin/catppuccin): MIT, the
  Catppuccin organisation.
- [Tokyo Night](https://github.com/folke/tokyonight.nvim): Apache-2.0,
  Folke Lemaitre; its terminal ports are MIT.
- [gruvbox](https://github.com/morhetz/gruvbox): MIT/X11, morhetz.
- [Rosé Pine](https://github.com/rose-pine): MIT, mvllow and Rosé Pine.

`venomx theme list` prints the same list, then your theme files.

## Picking a theme

The `theme` object in your config file picks one theme for dark mode, one
for light mode, and which mode is on:

```json
{ "theme": { "dark": "trve", "light": "bone", "mode": "dark", "signal": "orange" } }
```

| Key | Default | Meaning |
|---|---|---|
| `dark` | `"trve"` | The theme in dark mode: a built-in or a theme file's name |
| `light` | `"bone"` | The theme in light mode |
| `mode` | `"dark"` | `"dark"` or `"light"`: which of the two is active. `"auto"` follows your terminal: dark or light as it reports, and dark when it doesn't say |
| `signal` | `"orange"` | The chrome's signal colour (the session block, the focused border): a role, a hue or `#rrggbb` |
| `transparent` | `false` | Leave the background to your terminal (see below) |

A change applies at once, even from `config set` without a reload:

```sh
venomx config set --key theme.mode --value light
venomx config set --key theme.dark --value mine
```

In the settings popup (`mod+,`), `h` and `l` on `dark` and `light` step
through the themes of that kind, built-ins then your files, and each step
applies at once. The slot the active theme comes from says `in use`.

With `"auto"`, `venomx` asks your terminal whether it is dark or light when
it attaches, and turns on its scheme reports (mode 2031), so switching your
terminal or desktop between dark and light switches the theme at once. A
terminal that doesn't answer the question is judged by its background
colour. Programs in panes that turned on mode 2031 hear of each change
too.

Two grounds step down from the terminal to the inside of a frame. `bg` is
the ground of the terminal: the gaps between tiles, the margins around the
workspace and the bars, the space around a float or popup, and an empty
workspace. `bg_pane` is the ground inside every frame: tiles, drawers,
floats, popups and toasts, and a pane's default background. A program in a
pane that asks for the background (OSC 11) is told `bg_pane`, so the colours
it picks to match it match the inside of its frame. Every built-in sets
`bg_pane`, and a theme file that doesn't name it keeps its base theme's.
`trve` is flat: its `bg_pane` is black like its `bg`. For a flat look in
another theme, with no step between the two, set `bg_pane` to `bg`:

```json
{ "inherits": "catppuccin-mocha", "roles": { "bg_pane": "#11111b" } }
```

With `"transparent": true`, venomx paints neither `bg` nor `bg_pane`:
the gaps and margins and the inside of every pane's frame (panes' default
background and the empty workspace) take your terminal's own
background (SGR 49), so a translucent or image background shows through, on
every colour depth. Popups, floats, the top line and the key line, the
selection and filled labels keep their fill, and text and the ANSI colours
still come from the theme. Programs in panes are told your terminal's
background (OSC 11, and dark or light from it), as venomx found it when it
attached; when the terminal didn't say, they get no answer. Behind a popup
only the text dims. It is a toggle in the settings popup's appearance
section.

A session tagged `signal=<colour>` draws its signal in that colour instead
(`venomx session tag`).

The chrome keeps its colours for a few jobs. The signal marks focus, the
selected row's bar, the mode chip (`LEADER`, `RESIZE`, `COPY`, `LOCKED`, the
open surface's name on the key line: capitals on the signal) and nothing
else; the launchpad, settings and the notification centre take the
session's signal too, and follow a change to it while open.
Status colours go only on glyphs: `●` ok, `▲` warn, `✕` error, `◆`
info, `○` idle. `danger` means an error, and a critical notification is a
`✕`.

## Theme files

A theme file is `<name>.json` in `$XDG_CONFIG_HOME/venomx/themes/`, else
`~/.config/venomx/themes/`, for every server and
[config file](configuration.md#another-config-file). The name is the file name: 1 to 64 letters, digits, `-` and `_`. A built-in's name
wins over a file of the same name.

Every key is optional. A file starts from the theme it `inherits`, a
built-in or another theme file, and changes only what it names, so a theme
can be five lines:

```json
{
  "inherits": "trve",
  "roles": { "accent": "#ff8800", "border": "#333333" },
  "chrome": { "float_border": "single" }
}
```

| Key | Meaning |
|---|---|
| `inherits` | The theme to start from. Without it: the built-in of `kind` (`trve` for dark, `bone` for light) |
| `kind` | `"dark"` or `"light"`; apps read it to pick their own colours |
| `roles` | Any of `bg`, `bg_pane`, `bg_raised`, `bg_bar`, `selection`, `border`, `border_strong`, `fg`, `fg_dim`, `muted`, `faint`, `accent`, `on_accent`, `ok`, `warn`, `danger`, `info`, `cursor`, as `#rrggbb` |
| `hues` | Any of `red`, `orange`, `yellow`, `green`, `cyan`, `blue`, `purple`, as `#rrggbb` |
| `ansi` | All 16 ANSI colours, as `#rrggbb`; a truecolor screen paints programs' colours 0 to 15 in them |
| `chrome` | `float_border`: `"rounded"` (default) or `"single"` corners on floats and boxes; `focus_border`: `"heavy"` (default) or `"light"` lines on the focused pane when [`layout.frames`](configuration.md) is `"lines"` |

On a terminal without truecolor, a colour you set falls back to the ANSI
colour the built-in theme at the root of its `inherits` chain uses for that role.

After you edit a theme file, run `venomx config reload` to apply it.
`venomx config check` loads the dark and the light theme and reports a bad
file with `invalid_params.theme_file`: the theme, the file's path, the key
in it (`roles.accent`) and why. A theme that does not load never replaces
the one on screen.

## For apps

- `venomx theme list --json`: the built-in themes, then your theme files,
  with their kind, and the active theme. A file that does not load says why.
- `venomx theme get --json`: the active theme as a screen paints it: name,
  kind, colour depth, the session's signal, `transparent`, every role and
  hue, the 16 ANSI colours, and the `chrome` object. `roles.bg` and
  `roles.bg_pane` stay the theme's even when `transparent` leaves the
  grounds to the terminal.
- The `theme.changed` event fires when the active theme, its colours, its
  chrome or any `theme` setting change (also the slot not in use), and, with
  `screen`, when that screen's colour depth changes
  (the host terminal said after attach that it takes 24-bit colour). It is
  public: every subscriber gets it, whatever its grants, so any pane can
  follow the theme.
