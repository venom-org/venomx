//! Themes in venomx: the `theme` config object (the dark and the
//! light theme, which one is active, the default signal), the chrome
//! options a theme file adds (`Look`), the screen's chrome in a theme, and
//! the colours a screen paints panes in. Roles come from venom-term's
//! `theme` module; nothing here hard-codes a colour. User theme files are
//! read by `theme_files.zig`.

const std = @import("std");
const term = @import("venom-term");
const pane_stream = @import("pane_stream");
const theme = term.theme;

/// The brand built-ins the chrome starts in before a theme loads: `trve`
/// (dark) and `bone` (light). Config names every built-in by its name.
pub const Name = enum { trve, bone };

/// Which of `theme.dark` and `theme.light` is active: one of them, or
/// `auto`, the one the host terminal's colour scheme picks (dark when the
/// host gives none).
pub const Mode = enum { dark, light, auto };

/// A host terminal's colour scheme, as it reports it (`CSI ? 997 ; n n`)
/// or its background shows.
pub const Scheme = enum { dark, light };

/// The `theme` config object.
pub const Settings = struct {
    /// The theme in dark mode: a built-in or a user theme file's name.
    dark: []const u8 = "trve",
    /// The theme in light mode.
    light: []const u8 = "bone",
    /// Dark by default, whatever the host terminal reports.
    mode: Mode = .dark,
    /// The chrome's signal colour where a session has no `signal` tag: a
    /// role, a hue or `#rrggbb`.
    signal: []const u8 = "orange",
    /// Leave the ground (the theme's `bg`) to the host terminal, so its own
    /// background, translucent or an image, shows through.
    transparent: bool = false,

    /// The name of the active theme; `host` is the host terminal's scheme,
    /// which `auto` follows (null: none known, so dark).
    pub fn active(self: Settings, host: ?Scheme) []const u8 {
        const scheme: Scheme = switch (self.mode) {
            .dark => .dark,
            .light => .light,
            .auto => host orelse .dark,
        };
        return switch (scheme) {
            .dark => self.dark,
            .light => self.light,
        };
    }

    /// The first key that is invalid: a theme name that is not one, or a
    /// signal that is no colour.
    pub fn failure(self: Settings) ?[]const u8 {
        if (!validName(self.dark)) return "theme.dark";
        if (!validName(self.light)) return "theme.light";
        if (!validColour(self.signal)) return "theme.signal";
        return null;
    }
};

/// A theme name: 1 to 64 letters, digits, `-` and `_` (a user theme is the
/// file `<name>.json`).
pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64) return false;
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '_') return false;
    return true;
}

/// A public colour name: a role, a hue or `#rrggbb`. Every theme has the
/// same roles and hues.
pub fn validColour(text: []const u8) bool {
    return text.len <= Signal.max and theme.trve.lookup(text) != null;
}

/// How a theme's pane borders look: its file's `chrome` object.
pub const FloatBorder = enum { rounded, single };
pub const FocusBorder = enum { heavy, light };

/// What venomx draws beside the theme's colours: the default signal
/// (`theme.signal`), whether the ground is the host's (`theme.transparent`)
/// and the theme's border options.
pub const Look = struct {
    signal: Signal = Signal.parse("orange"),
    /// The ground is the host terminal's own background, not the theme's
    /// `bg`.
    transparent: bool = false,
    /// Floats and the chrome's boxes: rounded corners or square ones.
    float_border: FloatBorder = .rounded,
    /// The focused pane's border: heavy lines or light ones.
    focus_border: FocusBorder = .heavy,

    /// The default signal in theme `t`; the `orange` hue when it names no
    /// colour.
    pub fn defaultSignal(self: *const Look, t: *const theme.Theme) theme.Swatch {
        return colour(t, self.signal.text(), t.hues.orange);
    }

    /// A float's or a box's border in this look: a rounded one follows
    /// `float_border`.
    pub fn box(
        self: Look,
        border: @import("float_geometry.zig").Border,
    ) @import("float_geometry.zig").Border {
        return if (border == .rounded and self.float_border == .single) .single else border;
    }
};

/// venomx's default signal in theme `t` with no `theme.signal`: its
/// `orange` hue.
pub fn defaultSignal(t: *const theme.Theme) theme.Swatch {
    return t.hues.orange;
}

pub fn resolve(name: Name) *const theme.Theme {
    return theme.byName(@tagName(name)).?;
}

/// The screen's chrome: the named theme with venomx's default signal, in the
/// colour mode the host terminal supports.
pub fn chrome(name: Name, mode: theme.Mode) theme.Chrome {
    const t = resolve(name);
    return .{ .theme = t, .mode = mode, .signal_swatch = defaultSignal(t) };
}

/// A public colour name (a role, a hue or `#rrggbb`) in theme `t`, through
/// `Theme.named`, or `default` for no name or any other text.
pub fn colour(t: *const theme.Theme, name: ?[]const u8, default: theme.Swatch) theme.Swatch {
    const text = name orelse return default;
    return t.lookup(text) orelse default;
}

/// A colour depth as the protocol writes it (`screen.hello`, `theme.get`).
pub fn depthName(mode: theme.Mode) []const u8 {
    return switch (mode) {
        .none => "none",
        .ansi16 => "16",
        .ansi256 => "256",
        .truecolor => "truecolor",
    };
}

/// A session's `signal` tag: a public colour name (a role, a hue or
/// `#rrggbb`), kept as text so it resolves against whichever theme the
/// screen has. No tag, an empty or over-wide value: the default signal.
pub const Signal = struct {
    buf: [max]u8 = undefined,
    len: u8 = 0,

    /// Longer than any role, hue or `#rrggbb`.
    pub const max = 16;

    pub fn parse(tag: ?[]const u8) Signal {
        const v = tag orelse return .{};
        if (v.len > max) return .{};
        var out: Signal = .{ .len = @intCast(v.len) };
        @memcpy(out.buf[0..v.len], v);
        return out;
    }

    pub fn text(self: *const Signal) []const u8 {
        return self.buf[0..self.len];
    }

    /// Whether the tag reads `name` (`""` for no tag).
    pub fn is(self: Signal, name: []const u8) bool {
        return std.mem.eql(u8, self.buf[0..self.len], name);
    }

    /// The colour in theme `t`; `default` (the default signal) for no tag
    /// or an unknown name. This is `Chrome.signal_swatch`.
    pub fn swatch(self: *const Signal, t: *const theme.Theme, default: theme.Swatch) theme.Swatch {
        return colour(t, if (self.len == 0) null else self.text(), default);
    }
};

/// `#rrggbb`.
pub fn hex(rgb: theme.Rgb) [7]u8 {
    var out: [7]u8 = undefined;
    _ = std.fmt.bufPrint(
        &out,
        "#{x:0>2}{x:0>2}{x:0>2}",
        .{ rgb[0], rgb[1], rgb[2] },
    ) catch unreachable;
    return out;
}

/// The colours a truecolor screen paints panes in, which it reports to the
/// server for OSC 10/11/12 and OSC 4: the theme's `fg`, `bg_pane` (a pane's
/// default background is the ground inside its frame) and `cursor` roles
/// and its ANSI 0 to 15.
pub fn paneColors(t: *const theme.Theme) pane_stream.Colors {
    const r = t.roles;
    return .{ .fg = r.fg.rgb, .bg = r.pane().rgb, .cursor = r.cursor.rgb, .palette = t.ansi };
}

/// The RGB of entry `i` of the xterm 256-colour palette (16 to 255).
pub fn paletteRgb(i: u8) [3]u8 {
    if (i >= 232) {
        const v: u8 = 8 + 10 * (i - 232);
        return .{ v, v, v };
    }
    const levels = [6]u8{ 0, 95, 135, 175, 215, 255 };
    const n = i -| 16;
    return .{ levels[n / 36], levels[(n / 6) % 6], levels[n % 6] };
}

/// `rgb` as the nearest entry of the 256-colour palette, as the RGB it is
/// painted in.
pub fn nearestPaletteRgb(rgb: [3]u8) [3]u8 {
    return switch (term.theme.Mode.ansi256.downsample(.{ .rgb = rgb })) {
        .index => |i| paletteRgb(i),
        else => rgb,
    };
}

/// The colours a 256-colour screen that paints the theme reports for OSC
/// 10/11 (and `CSI ? 996 n`): `fg` and `bg_pane` as the palette entries it
/// paints them in. The cursor and the ANSI 16 stay the host's.
pub fn paneColors256(t: *const theme.Theme, host: ?pane_stream.Colors) pane_stream.Colors {
    var out: pane_stream.Colors = if (host) |h| h else .{};
    out.fg = nearestPaletteRgb(t.roles.fg.rgb);
    out.bg = nearestPaletteRgb(t.roles.pane().rgb);
    return out;
}

test "the 256-colour grounds trve paints are entries 232 and 255" {
    const c = paneColors256(resolve(.trve), null);
    try std.testing.expectEqual([3]u8{ 0xee, 0xee, 0xee }, c.fg.?);
    try std.testing.expectEqual([3]u8{ 0x08, 0x08, 0x08 }, c.bg.?);
    try std.testing.expectEqual([3]u8{ 0, 0, 0 }, nearestPaletteRgb(.{ 0, 0, 0 }));
}

test "both themes hand panes their own ground, text, cursor and ANSI 16" {
    const trve = paneColors(resolve(.trve));
    const bone = paneColors(resolve(.bone));
    try std.testing.expectEqual([3]u8{ 0xf1, 0xf1, 0xf1 }, trve.fg.?);
    try std.testing.expectEqual([3]u8{ 0x0c, 0x09, 0x08 }, trve.bg.?);
    try std.testing.expectEqual([3]u8{ 0xf1, 0xf1, 0xf1 }, trve.cursor.?);
    try std.testing.expectEqual([3]u8{ 0x21, 0x12, 0x12 }, bone.fg.?);
    try std.testing.expectEqual([3]u8{ 0xeb, 0xe7, 0xe6 }, bone.bg.?);
    try std.testing.expectEqual([3]u8{ 0x21, 0x12, 0x12 }, bone.cursor.?);
    try std.testing.expectEqual(resolve(.trve).ansi, trve.palette.?);
    try std.testing.expectEqual(resolve(.bone).ansi, bone.palette.?);
}

test "a signal tag names a role, a hue or #rrggbb; anything else is the default" {
    const t = resolve(.trve);
    const d = defaultSignal(t);
    try std.testing.expectEqual(t.hues.blue, Signal.parse("blue").swatch(t, d));
    try std.testing.expectEqual(t.roles.accent, Signal.parse("accent").swatch(t, d));
    try std.testing.expectEqual(t.roles.border_strong, Signal.parse("border_strong").swatch(t, d));
    try std.testing.expectEqual(
        [3]u8{ 0x12, 0xab, 0xef },
        Signal.parse("#12ABef").swatch(t, d).rgb,
    );
    // No tag, an unknown name, a brand palette name: the default.
    for ([_]?[]const u8{ null, "", "nope", "blood", "#12345", "bluebluebluebluebluex" }) |tag|
        try std.testing.expectEqual(t.hues.orange, Signal.parse(tag).swatch(t, d));
    // The same tag follows the theme.
    try std.testing.expectEqual(
        resolve(.bone).hues.blue,
        Signal.parse("blue").swatch(resolve(.bone), d),
    );
    // `theme.signal` replaces the default; a bad one falls back to orange.
    const green: Look = .{ .signal = Signal.parse("green") };
    try std.testing.expectEqual(t.hues.green, Signal.parse(null).swatch(t, green.defaultSignal(t)));
    const bad: Look = .{ .signal = Signal.parse("nope") };
    try std.testing.expectEqual(t.hues.orange, bad.defaultSignal(t));
}

test "a colour name resolves through the theme; an unknown one gives the default" {
    const t = resolve(.bone);
    try std.testing.expectEqual(t.roles.muted, colour(t, null, t.roles.muted));
    try std.testing.expectEqual(t.roles.muted, colour(t, "grave", t.roles.muted));
    try std.testing.expectEqual(t.roles.ok, colour(t, "ok", t.roles.muted));
    try std.testing.expectEqual(t.hues.purple, colour(t, "purple", t.roles.muted));
}

test "the default signal is the orange hue in both themes" {
    for ([_]Name{ .trve, .bone }) |name| {
        const c = chrome(name, .truecolor);
        try std.testing.expectEqual(term.Color{ .rgb = resolve(name).hues.orange.rgb }, c.signal());
    }
    try std.testing.expectEqual(
        term.Color{ .rgb = .{ 0xe7, 0x8a, 0x43 } },
        chrome(.trve, .truecolor).signal(),
    );
    try std.testing.expectEqual(
        term.Color{ .rgb = .{ 0x8a, 0x3f, 0x0e } },
        chrome(.bone, .truecolor).signal(),
    );
}

test "the theme settings name themes and a colour" {
    try std.testing.expectEqualStrings("trve", (Settings{}).active(null));
    try std.testing.expectEqualStrings(
        "mine",
        (Settings{ .light = "mine", .mode = .light }).active(.dark),
    );
    // The default is dark, even on a light host.
    try std.testing.expectEqualStrings("trve", (Settings{ .light = "mine" }).active(.light));
    // auto follows the host's scheme, dark when it gives none.
    try std.testing.expectEqualStrings(
        "mine",
        (Settings{ .light = "mine", .mode = .auto }).active(.light),
    );
    try std.testing.expectEqualStrings("trve", (Settings{ .mode = .auto }).active(null));
    try std.testing.expectEqualStrings(
        "trve",
        (Settings{ .light = "mine", .mode = .dark }).active(.light),
    );
    try std.testing.expectEqual(
        @as(?[]const u8, null),
        (Settings{ .dark = "my-theme_2", .signal = "#00ff88" }).failure(),
    );
    try std.testing.expectEqualStrings("theme.dark", (Settings{ .dark = "../x" }).failure().?);
    try std.testing.expectEqualStrings("theme.light", (Settings{ .light = "" }).failure().?);
    try std.testing.expectEqualStrings("theme.signal", (Settings{ .signal = "blood" }).failure().?);
}

test "every colour depth has its own protocol name" {
    try std.testing.expectEqualStrings("none", depthName(.none));
    try std.testing.expectEqualStrings("16", depthName(.ansi16));
    try std.testing.expectEqualStrings("256", depthName(.ansi256));
    try std.testing.expectEqualStrings("truecolor", depthName(.truecolor));
    try std.testing.expectEqualStrings("#e78a43", &hex(resolve(.trve).hues.orange.rgb));
}
