//! The input row and the list rows every floating surface draws inside its
//! frame (`screen/surface_frame.zig`): pickers, the command prompt, rename, and the
//! programs in popups (the launchpad, the notification centre).
//!
//! - Input: `› query▏`. The `›` in the signal, the text, the blinking bar
//!   cursor, and the placeholder in faint while the text is empty.
//! - Selected row: the `bg_bar` fill and a one-cell bar in the signal on its
//!   left. Every row's content starts one cell in (`content_x`), so selected
//!   and plain rows line up.
//! - Details: cut at a word with `…` (`cutWord`), never mid-word.
//!
//! Free of App state, so the attach app and the programs share it.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const Surface = term.Surface;
const Style = term.Style;
const Region = term.Region;

/// The cursor of every text input: a blinking bar.
pub const cursor_shape: @FieldType(Surface.Cursor, "shape") = .{ .kind = .bar, .blink = true };
/// The input row's mark.
pub const input_mark = "›";
/// The selected row's bar.
pub const bar = "▌";
/// Where a row's content starts: after the bar's cell.
pub const content_x: u16 = 1;

/// The styles of an input row.
pub const InputLook = struct {
    /// `›`: the signal, on the ground.
    mark: Style,
    /// The typed text, on the ground. Its background clears the row.
    text: Style,
    /// The placeholder: faint, on the ground.
    placeholder: Style,
};

/// Which bytes of `text` an input `room` cells wide shows, with the cursor
/// at byte `at`: the cursor always shows, with a cell for it after the
/// text before it.
pub const Shown = struct { start: usize, end: usize, cursor: usize };

pub fn shown(text: []const u8, at: usize, room: usize) Shown {
    const cur = @min(at, text.len);
    if (room == 0) return .{ .start = cur, .end = cur, .cursor = 0 };
    var start: usize = 0;
    while (start < cur and
        text_width.width(text[start..cur]) > room - 1) start = text_width.nextGrapheme(text, start);
    const before = text_width.width(text[start..cur]);
    const end = cur + text_width.fitPrefix(text[cur..], room - before).len;
    return .{ .start = start, .end = end, .cursor = before };
}

/// Draws the input row in `line` (one row): `› ` then the text with the
/// cursor at byte `at`, or the placeholder while the text is empty. Puts
/// the terminal's cursor there as a blinking bar.
pub fn input(
    surface: *Surface,
    line: Region,
    look: InputLook,
    text: []const u8,
    at: usize,
    placeholder: []const u8,
) !void {
    if (line.width == 0 or line.height == 0) return;
    try surface.clear(.{ .x = line.x, .y = line.y, .width = line.width, .height = 1 }, look.text);
    const end = line.x +| line.width;
    try surface.text(.{ .x = line.x, .y = line.y, .width = 1, .height = 1 }, input_mark, look.mark);
    const x = @min(end, line.x + 2);
    const room = end - x;
    if (room == 0) return;
    if (text.len == 0) {
        if (placeholder.len > 0)
            try surface.text(
                .{ .x = x, .y = line.y, .width = room, .height = 1 },
                text_width.fitPrefix(placeholder, room),
                look.placeholder,
            );
        surface.setCursor(.{ .x = x, .y = line.y, .shape = cursor_shape });
        return;
    }

    const w = shown(text, at, room);
    try surface.text(
        .{ .x = x, .y = line.y, .width = room, .height = 1 },
        text[w.start..w.end],
        look.text,
    );

    surface.setCursor(
        .{
            .x = x + @as(u16, @intCast(@min(w.cursor, room - 1))),
            .y = line.y,
            .shape = cursor_shape,
        },
    );
}

/// The styles of a list row.
pub const RowLook = struct {
    /// A plain row's fill: the surface's ground.
    ground: Style,
    /// A selected row's fill: `bg_bar`.
    selected: Style,
    /// The selected row's bar: the signal on `bg_bar`.
    bar: Style,
};

/// Clears `row` to its fill, and draws the bar when `selected`. Returns
/// the fill, for the row's text to take its background from. The content
/// goes from `row.x + content_x`.
pub fn row(surface: *Surface, r: Region, look: RowLook, selected: bool) !Style {
    const fill = if (selected) look.selected else look.ground;
    if (r.width == 0 or r.height == 0) return fill;
    try surface.clear(r, fill);
    if (selected) for (0..r.height) |dy| {
        try surface.text(
            .{ .x = r.x, .y = r.y + @as(u16, @intCast(dy)), .width = 1, .height = 1 },
            bar,
            look.bar,
        );
    };
    return fill;
}

/// `text` cut to `limit` cells at a word: the longest run of whole words
/// (split at spaces, or after a `/`) that fits with `…` after it. A first
/// word longer than that is cut where it must. `ellipsis` says whether
/// `…` goes after it.
pub const Cut = struct { text: []const u8, ellipsis: bool };

pub fn cutWord(text: []const u8, limit: usize) Cut {
    if (text_width.width(text) <= limit) return .{ .text = text, .ellipsis = false };
    if (limit == 0) return .{ .text = "", .ellipsis = false };
    const fit = text_width.fitPrefix(text, limit - 1);
    // Up to the last break inside what fits, or what fits when the next
    // byte starts a space.
    var end: usize = if (fit.len < text.len and text[fit.len] == ' ') fit.len else 0;
    if (end == 0) {
        var i = fit.len;
        while (i > 0) : (i -= 1) {
            if (fit[i - 1] == ' ') {
                end = i - 1;
                break;
            }
            if (fit[i - 1] == '/' and i < fit.len) {
                end = i;
                break;
            }
        }
    }
    var kept = std.mem.trimEnd(u8, fit[0..end], " ,;:·-");
    if (kept.len == 0) kept = fit;
    return .{ .text = kept, .ellipsis = true };
}

/// `cutWord` as one string, `…` included, in `buf`; the plain cut when
/// `buf` is short.
pub fn fitWord(buf: []u8, text: []const u8, limit: usize) []const u8 {
    const c = cutWord(text, limit);
    if (!c.ellipsis) return c.text;
    return std.fmt.bufPrint(buf, "{s}…", .{c.text}) catch c.text;
}

/// Draws `text` cut at a word to `r`'s width, in `style`.
pub fn detail(surface: *Surface, r: Region, text: []const u8, style: Style) !void {
    if (r.width == 0) return;
    const c = cutWord(text, r.width);
    try surface.text(r, c.text, style);
    if (c.ellipsis) {
        const x = r.x + @as(u16, @intCast(text_width.width(c.text)));
        if (x < r.x + r.width)
            try surface.text(.{ .x = x, .y = r.y, .width = 1, .height = 1 }, "…", style);
    }
}

/// The default drawing theme with the session's signal as its `accent`,
/// for the programs in popups (the launchpad, the notification centre),
/// so their input mark and selection bar match the screen's chrome.
/// `signal` is `#rrggbb` and `depth` the screen's colour depth, as
/// `theme.get` gives them (`16`, `256`, `truecolor` or `none`; truecolor
/// when not given). The default theme when `signal` is no colour.
pub fn signalTheme(signal: ?[]const u8, depth: ?[]const u8) term.widgets.Theme {
    var t = term.widgets.Theme.default;
    const swatch = term.theme.parseColor(signal orelse return t) orelse return t;
    const d = depth orelse "truecolor";
    const mode: term.theme.Mode = if (std.mem.eql(u8, d, "16"))
        .ansi16
    else if (std.mem.eql(u8, d, "256"))
        .ansi256
    else if (std.mem.eql(u8, d, "none"))
        .none
    else
        .truecolor;
    t.accent.fg = (term.theme.Chrome{ .mode = mode }).color(swatch);
    return t;
}

/// `signalTheme` from a `theme.get` result (its `ok` object); the
/// default theme for none or a failure.
pub fn signalThemeOf(ok: ?std.json.Value) term.widgets.Theme {
    const o = ok orelse return term.widgets.Theme.default;
    if (o != .object) return term.widgets.Theme.default;
    return signalTheme(jsonString(o.object.get("signal")), jsonString(o.object.get("depth")));
}

fn jsonString(v: ?std.json.Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

/// The input row's look in a drawing theme: the mark in its `accent`.
pub fn inputLook(t: *const term.widgets.Theme) InputLook {
    return .{ .mark = t.style(.accent), .text = t.style(.normal), .placeholder = t.style(.faint) };
}

/// The list rows' look in a drawing theme: the bar in its `accent`.
pub fn rowLook(t: *const term.widgets.Theme) RowLook {
    return .{
        .ground = t.style(.normal),
        .selected = t.style(.selection),
        .bar = .{ .fg = t.style(.accent).fg, .bg = t.style(.selection).bg },
    };
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

test "a detail is cut at a word, with an ellipsis" {
    try expectEqualStrings("split the focused pane", fitWord(&.{}, "split the focused pane", 40));
    var buf: [64]u8 = undefined;
    // 14 cells: 13 for words and one for `…`; `focused` would be cut.
    try expectEqualStrings("split the…", fitWord(&buf, "split the focused pane", 14));
    // A break right after what fits keeps the whole word.
    try expectEqualStrings("split the focused…", fitWord(&buf, "split the focused pane", 18));
    // Trailing punctuation goes with the cut.
    try expectEqualStrings("one…", fitWord(&buf, "one, two three", 8));
    // A path is cut after a `/`.
    try expectEqualStrings("~/src/…", fitWord(&buf, "~/src/venom-org", 10));
    // One long word is cut where it must.
    try expectEqualStrings("abcd…", fitWord(&buf, "abcdefghij", 5));
    try expectEqual(Cut{ .text = "", .ellipsis = false }, cutWord("abc", 0));
}

test "the input shows the cursor in view" {
    // Fits: everything, the cursor after the text.
    try expectEqual(Shown{ .start = 0, .end = 3, .cursor = 3 }, shown("abc", 3, 10));
    // Too long, cursor at the end: the tail, a cell left for the cursor.
    try expectEqual(Shown{ .start = 6, .end = 10, .cursor = 4 }, shown("abcdefghij", 10, 5));
    // Cursor at the start: the head.
    try expectEqual(Shown{ .start = 0, .end = 5, .cursor = 0 }, shown("abcdefghij", 0, 5));
    try expectEqual(Shown{ .start = 2, .end = 2, .cursor = 0 }, shown("abc", 2, 0));
}

test "input row: the mark, the text or the placeholder, a bar cursor" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 16, 1);
    defer s.deinit(&sink.writer);
    const look: InputLook = .{
        .mark = .{ .fg = .{ .index = 3 } },
        .text = .{ .bg = .{ .index = 0 } },
        .placeholder = .{ .fg = .{ .index = 8 } },
    };
    try input(&s, .{ .width = 16, .height = 1 }, look, "", 0, "type to filter");
    const placeholder = try term.widgets.testing.rowText(a, &s, 0);
    defer a.free(placeholder);
    try expectEqualStrings("› type to filter", placeholder);
    try expectEqual(look.mark, s.get(0, 0).?.style);
    try expectEqual(look.placeholder, s.get(2, 0).?.style);
    try expectEqual(@as(u16, 2), s.cursor.?.x);
    try expectEqual(cursor_shape, s.cursor.?.shape);
    try input(&s, .{ .width = 16, .height = 1 }, look, "pro", 3, "type to filter");
    const typed = try term.widgets.testing.rowText(a, &s, 0);
    defer a.free(typed);
    try expectEqualStrings("› pro", typed);
    try expectEqual(@as(u16, 5), s.cursor.?.x);
}

test "selected row: bg_bar fill and the signal bar; plain rows the ground" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 8, 2);
    defer s.deinit(&sink.writer);
    const look: RowLook = .{
        .ground = .{ .bg = .{ .index = 0 } },
        .selected = .{ .bg = .{ .index = 1 } },
        .bar = .{ .fg = .{ .index = 3 }, .bg = .{ .index = 1 } },
    };
    try expectEqual(look.selected, try row(&s, .{ .width = 8, .height = 1 }, look, true));
    try expectEqual(look.ground, try row(&s, .{ .y = 1, .width = 8, .height = 1 }, look, false));
    try expectEqualStrings(bar, s.get(0, 0).?.text);
    try expectEqual(look.bar, s.get(0, 0).?.style);
    try expectEqual(look.selected, s.get(4, 0).?.style);
    try expectEqual(look.ground, s.get(0, 1).?.style);
}

test "popup programs take the session's signal as their accent" {
    const plain = term.widgets.Theme.default;
    try expectEqual(plain, signalTheme(null, null));
    try expectEqual(plain, signalTheme("orange", "truecolor"));
    const t = signalTheme("#ff8800", "truecolor");
    try expectEqual(term.Color{ .rgb = .{ 0xff, 0x88, 0x00 } }, t.accent.fg);
    try expect(t.accent.bold);
    try expectEqual(plain.err, t.err);
    try expectEqual(
        term.theme.parseColor("#ff8800").?.ansi,
        signalTheme("#ff8800", "16").accent.fg,
    );
}
