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

/// What the screen paints `.default` colours in, the ground under panes'
/// default cells and the inside of every frame: the theme's `fg` and
/// `bg_pane` on a truecolor screen, the host terminal's own on any other.
/// The gaps and margins are cleared in `bg` explicitly (`App.groundStyle`).
/// A `transparent` ground is the host's background on every screen; text
/// stays the theme's.
pub fn groundDefaults(c: Chrome, transparent: bool) term.Surface.Defaults {
    if (c.mode != .truecolor) return .{};
    return .{
        .fg = .{ .rgb = c.theme.roles.fg.rgb },
        .bg = if (transparent) .default else .{ .rgb = c.theme.roles.pane().rgb },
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
pub fn rowLook(c: Chrome) surface_rows.RowLook {
    var ground = c.text(c.theme.roles.fg_dim);
    ground.bg = floatGround(c).bg;
    var bar = c.text(c.signalSwatch());
    bar.bg = selectedRow(c).bg;
    return .{ .ground = ground, .selected = selectedRow(c), .bar = bar };
}

/// The drawing theme of a list venom-term draws over a floating surface
/// (the new-session box's directories): rows as `rowLook`'s, the typed
/// part of each in the signal.
pub fn listTheme(c: Chrome) term.widgets.Theme {
    const rows = rowLook(c);
    var t = term.widgets.Theme.default;
    t.normal = rows.ground;
    t.selection = rows.selected;
    t.accent = c.text(c.signalSwatch());
    t.accent.bg = rows.ground.bg;
    return t;
}

/// The input row of a floating surface: `›` in the signal, the text in
/// `fg`, the placeholder in `faint`, on the raised ground.
pub fn inputLook(c: Chrome) surface_rows.InputLook {
    const bg = floatGround(c).bg;
    var mark = c.text(c.signalSwatch());
    mark.bg = bg;
    var text = c.text(c.theme.roles.fg);
    text.bg = bg;
    var placeholder = c.faintText();
    placeholder.bg = bg;
    return .{ .mark = mark, .text = text, .placeholder = placeholder };
}

/// Floating surfaces are drawn on `bg_pane`, like the inside of a tile.
pub fn floatGround(c: Chrome) Style {
    return .{ .bg = c.color(c.theme.roles.pane()) };
}

/// A session drawer's inner edge: one cell of the bar's ground, the
/// signal while the drawer has focus. Splits between tiles stay a rule.
pub fn drawerGutter(c: Chrome, focused: bool) Style {
    return .{ .bg = c.color(if (focused) c.signalSwatch() else c.theme.roles.bg_bar) };
}

pub fn floatEdge(c: Chrome) Style {
    var st = c.text(c.theme.roles.border_strong);
    st.bg = floatGround(c).bg;
    return st;
}

/// The frame of a floating surface: `border` (as the theme draws a
/// rounded one) in the signal while `focused`, else in `rule`; the name
/// in bone, the count or state in muted, all on `bg_pane`.
pub fn frameLook(
    c: Chrome,
    look: chrome_theme.Look,
    border: float_geometry.Border,
    has_focus: bool,
) surface_frame.Look {
    const bg = floatGround(c).bg;
    var edge = if (has_focus) c.focusedBorder() else c.inactiveBorder();
    edge.bg = bg;
    var name = c.text(c.theme.roles.fg);
    name.bold = true;
    name.bg = bg;
    var right = c.mutedText();
    right.bg = bg;
    return .{
        .border = look.box(border),
        .edge = edge,
        .name = name,
        .right = right,
        .ground = floatGround(c),
    };
}

pub fn floatTitle(c: Chrome) Style {
    var st = c.text(c.theme.roles.fg);
    st.bold = true;
    st.bg = floatGround(c).bg;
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
    // Without truecolor the host paints the ground either way.
    for ([_]bool{ false, true }) |transparent|
        try std.testing.expectEqual(
            term.Surface.Defaults{},
            groundDefaults(.{ .theme = t, .mode = .ansi16 }, transparent),
        );
    // Floating surfaces share the inside of a frame.
    try std.testing.expectEqual(
        term.Color{ .rgb = t.roles.pane().rgb },
        floatGround(truecolor).bg,
    );
}
