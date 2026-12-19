//! The screen's chrome styles, each a function of the theme's chrome (and,
//! for a frame, the theme's border look): the mode chip, filled labels, the
//! rows and frames of floating surfaces. Nothing here draws.

const std = @import("std");
const term = @import("venom-term");
const chrome_theme = @import("../core/root.zig").theme;
const float_geometry = @import("../core/root.zig").float_geometry;
const cs = @import("term_chrome").status;
const surface_rows = @import("../ui/root.zig").surface_rows;
const surface_frame = @import("surface_frame.zig");

const Style = term.Style;
const Chrome = term.theme.Chrome;

/// Whether a screen of this colour depth paints the grounds itself:
/// truecolor always, 256 colours unless the theme is transparent. Other
/// depths leave them to the host.
pub fn paintsGrounds(c: Chrome, transparent: bool) bool {
    return switch (c.mode) {
        .truecolor => true,
        .ansi256 => !transparent,
        .ansi16, .none => false,
    };
}

/// `s` as a ground: its RGB on truecolor, its nearest palette entry in 256
/// colours (never the host's 16), else as the chrome draws it.
fn groundOf(c: Chrome, s: term.theme.Swatch) term.Color {
    return switch (c.mode) {
        .truecolor => .{ .rgb = s.rgb },
        .ansi256 => term.theme.Mode.ansi256.downsample(.{ .rgb = s.rgb }),
        .ansi16, .none => c.color(s),
    };
}

/// The ground inside a frame (`bg_pane`) in this screen's colour depth. A
/// transparent 256-colour screen leaves it to the host, as the chrome
/// draws it.
pub fn paneGround(c: Chrome, transparent: bool) term.Color {
    const s = c.theme.roles.pane();
    if (c.mode == .ansi256 and transparent) return c.color(s);
    return groundOf(c, s);
}

/// The ground outside the frames (`bg`) in this screen's colour depth.
pub fn outerGround(c: Chrome) term.Color {
    return groundOf(c, c.theme.roles.bg);
}

/// What the screen paints `.default` colours in, the ground under panes'
/// default cells and the inside of every frame: the theme's `fg` and
/// `bg_pane`, as RGB on a truecolor screen and as palette entries in 256
/// colours; the host terminal's own on a 16-colour or plain screen. The
/// gaps and margins are cleared in `bg` explicitly (`App.groundStyle`).
/// A `transparent` ground is the host's background on every screen, and a
/// transparent 256-colour screen leaves the foreground to the host too; on
/// truecolor the text stays the theme's.
pub fn groundDefaults(c: Chrome, transparent: bool) term.Surface.Defaults {
    if (c.mode == .ansi256 and !transparent) return .{
        .fg = groundOf(c, c.theme.roles.fg),
        .bg = paneGround(c, false),
    };
    if (c.mode != .truecolor) return .{};
    return .{
        .fg = .{ .rgb = c.theme.roles.fg.rgb },
        .bg = if (transparent) .default else paneGround(c, false),
    };
}

/// The mode chip, one style for every mode (`LEADER`, `RESIZE`,
/// `COPY`, `LOCKED`, other maps) and the surface's name on the key
/// line: bold `on_accent` text on the signal.
pub fn modeChip(c: Chrome) Style {
    var st = c.fill(c.signalSwatch(), c.onSignalSwatch());
    st.bold = true;
    return st;
}

/// A label filled in the session's signal (the `RESIZE` chip,
/// the focused pane's size in resize mode).
pub fn signalFill(c: Chrome) Style {
    var st = c.fill(c.signalSwatch(), c.theme.roles.bg);
    st.bold = true;
    return st;
}

/// The `NESTED` label: `fg` bold on `selection`, never the signal.
pub fn modeLabel(c: Chrome) Style {
    var st = c.text(c.theme.roles.fg);
    st.bg = c.color(c.theme.roles.selection);
    st.bold = true;
    return st;
}

/// A status item's style (a role, a hue or `#rrggbb`) as text on the
/// bar's ground (`bg_bar`).
pub fn barStyle(c: Chrome, role: cs.Style) Style {
    return c.statusSegment(role);
}

/// A style name (a role, a hue or `#rrggbb`) as text; `fg` for `""`
/// or a name the theme doesn't know. `danger` is bold as well.
pub fn roleStyle(c: Chrome, role: cs.Style) Style {
    var st = c.text(c.theme.lookup(role) orelse c.theme.roles.fg);
    st.bold = std.mem.eql(u8, role, "danger");
    return st;
}

/// A role as a filled label: the role's colour as the ground, with its
/// `on_accent` text on the strong ones, the ground (`bg`) on the rest.
pub fn roleFill(c: Chrome, role: enum { ok, warn, danger }) Style {
    const r = c.theme.roles;
    return switch (role) {
        .ok => c.fill(r.ok, r.on_accent),
        .warn => c.fill(r.warn, r.bg),
        .danger => c.fill(r.danger, r.on_accent),
    };
}

/// A selected row: `fg` on `bg_bar`; its first cell is the
/// bar in the signal.
pub fn selectedRow(c: Chrome) Style {
    var st = c.text(c.theme.roles.fg);
    st.bg = c.color(c.theme.roles.bg_bar);
    return st;
}

/// The rows of a floating surface's list: `fg_dim` on the raised ground,
/// the selected one on `bg_bar` with the signal bar.
pub fn rowLook(c: Chrome, transparent: bool) surface_rows.RowLook {
    var ground = c.text(c.theme.roles.fg_dim);
    ground.bg = floatGround(c, transparent).bg;
    var bar = c.text(c.signalSwatch());
    bar.bg = selectedRow(c).bg;
    return .{ .ground = ground, .selected = selectedRow(c), .bar = bar };
}

/// The drawing theme of a list venom-term draws over a floating surface
/// (the new-session box's directories): rows as `rowLook`'s, the typed
/// part of each in the signal.
pub fn listTheme(c: Chrome, transparent: bool) term.widgets.Theme {
    const rows = rowLook(c, transparent);
    var t = term.widgets.Theme.default;
    t.normal = rows.ground;
    t.selection = rows.selected;
    t.accent = c.text(c.signalSwatch());
    t.accent.bg = rows.ground.bg;
    return t;
}

/// The input row of a floating surface: `›` in the signal, the text in
/// `fg`, the placeholder in `faint`, on the raised ground.
pub fn inputLook(c: Chrome, transparent: bool) surface_rows.InputLook {
    const bg = floatGround(c, transparent).bg;
    var mark = c.text(c.signalSwatch());
    mark.bg = bg;
    var text = c.text(c.theme.roles.fg);
    text.bg = bg;
    var placeholder = c.faintText();
    placeholder.bg = bg;
    return .{ .mark = mark, .text = text, .placeholder = placeholder };
}

/// Floating surfaces are drawn on `bg_pane`, like the inside of a tile.
pub fn floatGround(c: Chrome, transparent: bool) Style {
    return .{ .bg = paneGround(c, transparent) };
}

pub fn floatEdge(c: Chrome, transparent: bool) Style {
    var st = c.text(c.theme.roles.border_strong);
    st.bg = floatGround(c, transparent).bg;
    return st;
}

/// The frame of a floating surface: `border` (as the theme draws a
/// rounded one) in the signal while `focused`, else in `rule`; the name
/// in the signal while focused, else in `fg`, the count or state in muted,
/// all on `bg_pane`.
pub fn frameLook(
    c: Chrome,
    look: chrome_theme.Look,
    border: float_geometry.Border,
    has_focus: bool,
) surface_frame.Look {
    const bg = floatGround(c, look.transparent).bg;
    var edge = if (has_focus) c.focusedBorder() else c.inactiveBorder();
    edge.bg = bg;
    var name = c.text(c.theme.roles.fg);
    if (has_focus) name.fg = c.focusedBorder().fg;
    name.bold = true;
    name.bg = bg;
    var right = c.mutedText();
    right.bg = bg;
    return .{
        .border = look.box(border),
        .edge = edge,
        .name = name,
        .right = right,
        .ground = floatGround(c, look.transparent),
    };
}

pub fn floatTitle(c: Chrome, transparent: bool) Style {
    var st = c.text(c.theme.roles.fg);
    st.bold = true;
    st.bg = floatGround(c, transparent).bg;
    return st;
}

test "a transparent ground leaves the background to the host, text stays the theme's" {
    const t = &term.theme.trve;
    const fg: term.Color = .{ .rgb = t.roles.fg.rgb };
    const truecolor: Chrome = .{ .theme = t, .mode = .truecolor };
    try std.testing.expectEqual(
        term.Surface.Defaults{ .fg = fg, .bg = .{ .rgb = t.roles.pane().rgb } },
        groundDefaults(truecolor, false),
    );
    try std.testing.expectEqual(term.Surface.Defaults{ .fg = fg }, groundDefaults(truecolor, true));
    try std.testing.expectEqual(
        term.Surface.Defaults{ .fg = .{ .index = 255 }, .bg = .{ .index = 232 } },
        groundDefaults(.{ .theme = t, .mode = .ansi256 }, false),
    );
    for ([_]Chrome{ .{ .theme = t, .mode = .ansi16 }, .{ .theme = t, .mode = .none } }) |c|
        try std.testing.expectEqual(term.Surface.Defaults{}, groundDefaults(c, false));
    for ([_]Chrome{ .{ .theme = t, .mode = .ansi256 }, .{ .theme = t, .mode = .ansi16 } }) |c|
        try std.testing.expectEqual(term.Surface.Defaults{}, groundDefaults(c, true));
    // Floating surfaces share the inside of a frame.
    try std.testing.expectEqual(
        term.Color{ .rgb = t.roles.pane().rgb },
        floatGround(truecolor, false).bg,
    );
    try std.testing.expectEqual(
        term.Color{ .index = 232 },
        floatGround(.{ .theme = t, .mode = .ansi256 }, false).bg,
    );
    // A transparent 256-colour screen leaves the float's ground to the
    // host, as on a 16-colour one; truecolor keeps painting it.
    try std.testing.expectEqual(
        (Chrome{ .theme = t, .mode = .ansi256 }).color(t.roles.pane()),
        floatGround(.{ .theme = t, .mode = .ansi256 }, true).bg,
    );
    try std.testing.expectEqual(
        term.Color{ .rgb = t.roles.pane().rgb },
        floatGround(truecolor, true).bg,
    );
    try std.testing.expectEqual(term.Color{ .index = 16 }, outerGround(.{ .theme = t, .mode = .ansi256 }));
    // 16 colours keep the ANSI fallback of bg_pane.
    try std.testing.expectEqual(
        (Chrome{ .theme = t, .mode = .ansi16 }).color(t.roles.pane()),
        floatGround(.{ .theme = t, .mode = .ansi16 }, false).bg,
    );
    try std.testing.expect(paintsGrounds(.{ .theme = t, .mode = .ansi256 }, false));
    try std.testing.expect(!paintsGrounds(.{ .theme = t, .mode = .ansi256 }, true));
    try std.testing.expect(!paintsGrounds(.{ .theme = t, .mode = .ansi16 }, false));
}
