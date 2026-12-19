//! A session drawer's chrome: it is docked at its screen edge, with no box.
//! Its top row is a header strip on the status line's ground (the slot's
//! glyph, the pane's state mark and name at the left, a label at the
//! right) and one edge line runs down its inner side, from the strip's row
//! to the panel's last row. The pane below the strip is drawn by the
//! caller. Free of App state so it can be tested on a bare surface.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const Surface = term.Surface;
const Style = term.Style;
const Rect = @import("../core/root.zig").geometry.Rect;
const edges = @import("pane_border.zig");

pub const Input = struct {
    /// The whole panel: the strip is its first row, the edge line its inner column.
    outer: Rect,
    /// A left drawer has its edge line on its right.
    left: bool,
    name: []const u8,
    /// `left drawer`, `right drawer` or `needs you`.
    label: []const u8,
    label_style: ?Style = null,
    /// The pane's state mark.
    mark: ?edges.Mark = null,
    look: edges.Look = .rule,
    /// The label stays while the name is cut (`needs you`); else it goes first.
    keep_label: bool = false,
    styles: edges.Styles,
    /// The strip's ground, the status line's.
    bar: Style,
    /// The ground the edge line sits on below the strip.
    ground: Style,
    /// A focused edge line is heavy.
    heavy: bool = true,
    ascii: bool = false,
};

/// The panel's pane area: below the strip and beside the edge line.
pub fn inside(outer: Rect, left: bool) Rect {
    if (outer.width < 2 or outer.height < 2) return outer;
    return .{
        .x = if (left) outer.x else outer.x + 1,
        .y = outer.y + 1,
        .width = outer.width - 1,
        .height = outer.height - 1,
    };
}

/// The cells of the edge line column of `outer`.
pub fn edgeColumn(outer: Rect, left: bool) u16 {
    return if (left) outer.x + outer.width - 1 else outer.x;
}

fn lineStyle(in: Input) Style {
    return switch (in.look) {
        .rule => in.styles.rule,
        .needs => in.styles.needs,
        .focus => in.styles.focus,
    };
}

fn on(style: Style, ground: Style) Style {
    var s = style;
    s.bg = ground.bg;
    return s;
}

pub fn draw(surface: *Surface, in: Input) !void {
    const o = in.outer;
    if (o.width == 0 or o.height == 0) return;
    try surface.clear(.{ .x = o.x, .y = o.y, .width = o.width, .height = 1 }, in.bar);

    if (o.width >= 2) {
        const x = edgeColumn(o, in.left);
        const glyph = if (in.ascii) "|" else if (in.look == .focus and in.heavy) "┃" else "│";
        const line = lineStyle(in);
        var y: u16 = o.y;
        while (y < o.y + o.height) : (y += 1) {
            const st = on(line, if (y == o.y) in.bar else in.ground);
            try surface.text(.{ .x = x, .y = y, .width = 1, .height = 1 }, glyph, st);
        }
    }

    const avail: u16 = if (o.width >= 2) o.width - 1 else o.width;
    const x0: u16 = if (o.width >= 2 and !in.left) o.x + 1 else o.x;
    const end = x0 + avail;
    var x: u16 = x0;
    const focus = in.look == .focus;
    const glyph_style = on(if (in.look == .rule) in.styles.tag else lineStyle(in), in.bar);

    // ` ◧ ` then the state mark and a space.
    try put(surface, o.y, &x, end, " ", glyph_style);
    try put(surface, o.y, &x, end, if (in.left) "◧" else "◨", glyph_style);
    try put(surface, o.y, &x, end, " ", glyph_style);
    if (in.mark) |m| {
        try put(surface, o.y, &x, end, m.glyph, on(m.style, in.bar));
        try put(surface, o.y, &x, end, " ", glyph_style);
    }

    // The label sits at the right with a space after it and one before.
    const label_w = text_width.width(in.label);
    const name_w = text_width.width(in.name);
    const room: usize = end -| x;
    const label_need = if (label_w > 0) label_w + 2 else 0;
    const show_label = label_w > 0 and
        (name_w + label_need <= room or (in.keep_label and label_need < room));
    // One pad cell stays between the name and the edge line or screen edge.
    const name_room = if (show_label) room - label_need else room -| 1;
    const ell = if (in.ascii) "..." else "…";
    const name_style = on(if (focus) in.styles.title_focus else in.styles.title, in.bar);
    if (name_w <= name_room) {
        try put(surface, o.y, &x, end, in.name, name_style);
    } else if (name_room > text_width.width(ell)) {
        const shown = text_width.fitPrefix(in.name, name_room - text_width.width(ell));
        try put(surface, o.y, &x, end, shown, name_style);
        try put(surface, o.y, &x, end, ell, name_style);
    }

    if (show_label) {
        const at = end - @as(u16, @intCast(label_w)) - 1;
        const st = on(in.label_style orelse in.styles.tag, in.bar);
        try surface.text(.{ .x = at, .y = o.y, .width = @intCast(label_w), .height = 1 }, in.label, st);
    }
}

fn put(surface: *Surface, y: u16, x: *u16, end: u16, s: []const u8, style: Style) !void {
    if (x.* >= end) return;
    try surface.text(.{ .x = x.*, .y = y, .width = end - x.*, .height = 1 }, s, style);
    x.* +|= @intCast(text_width.width(s));
}

fn testInput(w: u16, left: bool, name: []const u8, label: []const u8) Input {
    return .{
        .outer = .{ .x = 0, .y = 0, .width = w, .height = 3 },
        .left = left,
        .name = name,
        .label = label,
        .mark = .{ .glyph = "○", .style = .{} },
        .styles = .{
            .rule = .{ .fg = .{ .index = 8 } },
            .needs = .{ .fg = .{ .index = 3 } },
            .focus = .{ .fg = .{ .index = 11 } },
            .title = .{ .bold = true },
            .title_focus = .{ .bold = true, .fg = .{ .index = 11 } },
            .detail = .{ .dim = true },
            .tag = .{ .dim = true },
        },
        .bar = .{},
        .ground = .{},
    };
}

fn expectStrip(in: Input, want: []const u8) !void {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, in.outer.width, 3);
    defer s.deinit(&sink.writer);
    try draw(&s, in);
    const got = try term.widgets.testing.rowText(a, &s, 0);
    defer a.free(got);
    try std.testing.expectEqualStrings(want, got);
}

test "the strip has the slot glyph, the state mark and the name at the left, the label at the right, the edge line last" {
    try expectStrip(testInput(30, true, "files", "left drawer"), " ◧ ○ files       left drawer │");
    // A right drawer has its edge line first.
    try expectStrip(testInput(30, false, "files", "right drawer"), "│ ◨ ○ files      right drawer");
}

test "the strip shows each state mark after the slot glyph: idle, running, needs you, exited" {
    const marks = [_][]const u8{ "○", "◆", "▲", "✕" };
    for (marks) |glyph| {
        var in = testInput(30, true, "files", "left drawer");
        in.mark = .{ .glyph = glyph, .style = .{} };
        var want: [64]u8 = undefined;
        const line = try std.fmt.bufPrint(&want, " ◧ {s} files       left drawer │", .{glyph});
        try expectStrip(in, line);
    }
}

test "a narrow strip drops the side label before it cuts the name" {
    try expectStrip(testInput(20, true, "files", "left drawer"), " ◧ ○ files         │");
    try expectStrip(testInput(12, true, "longname", "left drawer"), " ◧ ○ long… │");
    try expectStrip(testInput(12, false, "longname", "right drawer"), "│ ◨ ○ long…");
}

test "needs you stays while the name is cut" {
    var in = testInput(22, true, "a-long-name", "needs you");
    in.keep_label = true;
    in.look = .needs;
    try expectStrip(in, " ◧ ○ a-lo… needs you │");
}

test "the edge line runs from the strip to the last row, heavy while focused" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var in = testInput(10, true, "x", "");
    in.look = .focus;
    var s = try Surface.init(a, 10, 3);
    defer s.deinit(&sink.writer);
    try draw(&s, in);
    for (0..3) |y| try std.testing.expectEqualStrings("┃", s.get(9, @intCast(y)).?.text);
    try std.testing.expectEqual(term.Color{ .index = 11 }, s.get(9, 2).?.style.fg);
    in.look = .rule;
    in.ascii = true;
    try draw(&s, in);
    try std.testing.expectEqualStrings("|", s.get(9, 1).?.text);
}
