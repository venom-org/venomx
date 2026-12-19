//! The frame every floating surface draws: pickers, the command prompt,
//! which-key, confirms, rename, popups and floats. A box on the pane
//! ground with a border (rounded unless the theme or the float says
//! otherwise), in the signal while it has focus and in the rule colour
//! otherwise, and one title line in the top border: the surface's name at
//! the left, a count or a state at the right (`╭─ sessions ──── 3 ─╮`).
//! Nothing else goes in the border. Content sits inside one cell of
//! padding on the left and right (`inner`). `place` gives the outer box
//! for the four sizes; `fitTitle` is the pure part of the title.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const edges = @import("pane_border.zig");
const Border = @import("../core/root.zig").float_geometry.Border;
const Rect = @import("../core/root.zig").geometry.Rect;
const Surface = term.Surface;
const Style = term.Style;

/// S: one field (confirm, rename). M: pickers. L: big popups (the
/// notification centre, settings). W: full width above the key line
/// (which-key).
pub const Size = enum { s, m, l, w };
/// The width of an S box, border included.
pub const s_cols: u16 = 48;
/// Under this many columns an M or L box takes the whole area.
pub const full_below: u16 = 100;

/// The outer box of a surface of `size` in `area`. `rows` is the content
/// height (border excluded) for S and W, which fit their content; M is
/// 50% × 50% of the area and L 66% × 66%, centred, whatever `rows` says.
pub fn place(size: Size, area: Rect, rows: u16) Rect {
    const fit_h: u16 = @min(rows +| 2, area.height);
    var w: u16 = undefined;
    var h: u16 = undefined;
    switch (size) {
        .s => {
            w = @min(s_cols, area.width);
            h = fit_h;
        },
        .m, .l => {
            if (area.width < full_below) return area;
            const pct: u32 = if (size == .m) 50 else 66;
            w = @intCast(@as(u32, area.width) * pct / 100);
            h = @intCast(@max(@as(u32, area.height) * pct / 100, @min(area.height, 3)));
        },
        .w => return .{
            .x = area.x,
            .y = area.y + area.height - fit_h,
            .width = area.width,
            .height = fit_h,
        },
    }
    return .{
        .x = area.x + (area.width - w) / 2,
        .y = area.y + (area.height - h) / 2,
        .width = w,
        .height = h,
    };
}

/// The content of `outer`: inside the border and one cell of padding on
/// the left and right.
pub fn inner(outer: Rect) Rect {
    if (outer.width < 4 or outer.height < 2)
        return .{ .x = outer.x, .y = outer.y, .width = 0, .height = 0 };
    return .{
        .x = outer.x + 2,
        .y = outer.y + 1,
        .width = outer.width - 4,
        .height = outer.height - 2,
    };
}

/// How much of a title fits a top border `width` cells wide: the name's
/// cells (with `…` after it when cut) and whether the right part shows.
pub const Title = struct { name: usize, ellipsis: bool = false, right: bool = false };

/// `╭─ name ─` then `─ right ─╮`: the name after the corner, a line cell
/// and a space; the right part before a space, a line cell and the corner,
/// with at least one line cell between the two. The right part goes first
/// when they do not both fit; the name is cut with `…` before it vanishes.
pub fn fitTitle(width: usize, name_w: usize, right_w: usize) Title {
    // `╭─ ` before the name, ` ` and `╮` after it.
    const lead: usize = 3;
    const tail: usize = 2;
    if (name_w == 0 or width < lead + tail + 1)
        return .{ .name = 0, .right = right_w > 0 and width >= right_w + 6 };
    if (lead + name_w + tail > width) return .{ .name = width - lead - tail - 1, .ellipsis = true };
    // A space and a line cell after the name, then ` right ─╮`.
    return .{ .name = name_w, .right = right_w > 0 and lead + name_w + 2 + right_w + 4 <= width };
}

/// A list's count for the right of its title: `3`, or `2 of 3` while a
/// filter leaves some out.
pub fn count(buf: []u8, shown: usize, total: usize) []const u8 {
    if (shown == total) return std.fmt.bufPrint(buf, "{d}", .{total}) catch "";
    return std.fmt.bufPrint(buf, "{d} of {d}", .{ shown, total }) catch "";
}

/// The styles of one frame.
pub const Look = struct {
    border: Border = .rounded,
    /// The border: the signal while focused, the rule colour otherwise.
    edge: Style,
    /// The surface's name: signal when focused, otherwise fg, bold.
    name: Style,
    /// The count or state at the right: muted.
    right: Style,
    /// The fill of the whole box: the raised ground.
    ground: Style,
};

/// Clears `outer` to the ground and draws its border and title. A box
/// under 3 × 3 cells is only cleared.
pub fn draw(surface: *Surface, outer: Rect, look: Look, name: []const u8, right: []const u8) !void {
    try surface.clear(outer.region(), look.ground);
    if (outer.width < 3 or outer.height < 3 or look.border == .none) return;
    try border(surface, outer, look.border, look.edge);
    try title(surface, outer, look, name, right);
}

/// One styled piece of a title's left side.
pub const Part = struct { text: []const u8, style: Style };

/// The title alone, over a top border already drawn.
pub fn title(
    surface: *Surface,
    outer: Rect,
    look: Look,
    name: []const u8,
    right: []const u8,
) !void {
    try titleParts(surface, outer, look, &.{.{ .text = name, .style = look.name }}, right);
}

/// Like `draw`, with the left of the title in styled parts (a state mark,
/// the name, a muted detail) that are cut together as one name.
pub fn drawParts(
    surface: *Surface,
    outer: Rect,
    look: Look,
    parts: []const Part,
    right: []const u8,
) !void {
    try surface.clear(outer.region(), look.ground);
    if (outer.width < 3 or outer.height < 3 or look.border == .none) return;
    try border(surface, outer, look.border, look.edge);
    try titleParts(surface, outer, look, parts, right);
}

/// `title` for a left side of several parts: they are fitted as one run
/// and cut with `…` in the style of the last part shown.
pub fn titleParts(
    surface: *Surface,
    outer: Rect,
    look: Look,
    parts: []const Part,
    right: []const u8,
) !void {
    if (outer.width < 3) return;
    var name_w: usize = 0;
    for (parts) |part| name_w += text_width.width(part.text);
    const f = fitTitle(outer.width, name_w, text_width.width(right));
    const end = outer.x + outer.width - 1;
    if (f.name > 0) {
        var x = outer.x + 2;
        try surface.text(.{ .x = x, .y = outer.y, .width = 1, .height = 1 }, " ", look.edge);
        x += 1;
        var left = f.name;
        var last = look.name;
        for (parts) |part| {
            if (left == 0) break;
            const shown = text_width.fitPrefix(part.text, left);
            if (shown.len == 0) continue;
            try surface.text(
                .{ .x = x, .y = outer.y, .width = end - x, .height = 1 },
                shown,
                part.style,
            );
            const w = text_width.width(shown);
            x += @intCast(w);
            left -= w;
            last = part.style;
        }
        if (f.ellipsis) {
            try surface.text(
                .{ .x = x, .y = outer.y, .width = end - x, .height = 1 },
                "…",
                last,
            );
            x += 1;
        }
        if (x < end)
            try surface.text(.{ .x = x, .y = outer.y, .width = 1, .height = 1 }, " ", look.edge);
    }

    if (f.right) {
        const w: u16 = @intCast(text_width.width(right));
        const x = end - 2 - w;
        try surface.text(.{ .x = x - 1, .y = outer.y, .width = 1, .height = 1 }, " ", look.edge);
        try surface.text(.{ .x = x, .y = outer.y, .width = w, .height = 1 }, right, look.right);
        try surface.text(.{ .x = x + w, .y = outer.y, .width = 1, .height = 1 }, " ", look.edge);
    }
}

/// Columns of empty space an overlay keeps on each side.
pub const moat_cols: u16 = 2;
/// Rows of empty space an overlay keeps above and below.
pub const moat_rows: u16 = 1;

/// The moat of `outer`: the box grown by `moat_rows` / `moat_cols` on every
/// side, cut to `area`. It never changes with the screen size.
pub fn moatRect(outer: Rect, area: Rect) Rect {
    const x0 = @max(@as(i32, outer.x) - moat_cols, area.x);
    const y0 = @max(@as(i32, outer.y) - moat_rows, area.y);
    const x1 = @min(@as(i32, outer.x) + outer.width + moat_cols, @as(i32, area.x) + area.width);
    const y1 = @min(@as(i32, outer.y) + outer.height + moat_rows, @as(i32, area.y) + area.height);
    if (x1 <= x0 or y1 <= y0) return .{};
    return .{
        .x = @intCast(x0),
        .y = @intCast(y0),
        .width = @intCast(x1 - x0),
        .height = @intCast(y1 - y0),
    };
}

/// Clears the moat of `outer` within `area` to `ground`.
pub fn moat(surface: *Surface, outer: Rect, area: Rect, ground: Style) !void {
    const r = moatRect(outer, area);
    if (r.width == 0 or r.height == 0) return;
    try surface.clear(r.region(), ground);
}

/// A box border of `kind` around `r` in `style`.
pub fn border(surface: *Surface, r: Rect, kind: Border, style: Style) !void {
    const glyphs: [6][]const u8 = switch (kind) {
        .none => return,
        .single => .{ "┌", "┐", "└", "┘", "─", "│" },
        .rounded => .{ "╭", "╮", "╰", "╯", "─", "│" },
        .heavy => .{ "┏", "┓", "┗", "┛", "━", "┃" },
    };
    if (r.width < 2 or r.height < 2) return;
    const right = r.x + r.width - 1;
    const bottom = r.y + r.height - 1;
    for (r.x + 1..right) |x| {
        try surface.put(@intCast(x), r.y, .{ .text = glyphs[4], .style = style });
        try surface.put(@intCast(x), bottom, .{ .text = glyphs[4], .style = style });
    }
    for (r.y + 1..bottom) |y| {
        try surface.put(r.x, @intCast(y), .{ .text = glyphs[5], .style = style });
        try surface.put(right, @intCast(y), .{ .text = glyphs[5], .style = style });
    }
    try surface.put(r.x, r.y, .{ .text = glyphs[0], .style = style });
    try surface.put(right, r.y, .{ .text = glyphs[1], .style = style });
    try surface.put(r.x, bottom, .{ .text = glyphs[2], .style = style });
    try surface.put(right, bottom, .{ .text = glyphs[3], .style = style });
}

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

test "sizes at 190x50: S 48 columns, M half, L two thirds, W full width at the bottom" {
    const area: Rect = .{ .x = 0, .y = 1, .width = 190, .height = 48 };
    try expectEqual(Rect{ .x = 71, .y = 23, .width = 48, .height = 4 }, place(.s, area, 2));
    try expectEqual(Rect{ .x = 47, .y = 13, .width = 95, .height = 24 }, place(.m, area, 3));
    try expectEqual(Rect{ .x = 32, .y = 9, .width = 125, .height = 31 }, place(.l, area, 3));
    try expectEqual(Rect{ .x = 0, .y = 39, .width = 190, .height = 10 }, place(.w, area, 8));
    // Under 100 columns M and L take the whole area; S and W still fit.
    const narrow: Rect = .{ .x = 0, .y = 1, .width = 80, .height = 22 };
    try expectEqual(narrow, place(.m, narrow, 3));
    try expectEqual(narrow, place(.l, narrow, 3));
    try expectEqual(Rect{ .x = 16, .y = 10, .width = 48, .height = 3 }, place(.s, narrow, 1));
    // Content taller than the area is cut to it.
    try expectEqual(@as(u16, 22), place(.w, narrow, 40).height);
    // Inside: the border and one cell of padding at each side.
    try expectEqual(Rect{ .x = 73, .y = 24, .width = 44, .height = 2 }, inner(place(.s, area, 2)));
}

test "title: the name left, the count right, the count drops first, then the name is cut" {
    try expectEqual(Title{ .name = 8, .right = true }, fitTitle(30, 8, 1));
    // `╭─ sessions ─ 3 ─╮` is 18 cells; one fewer drops the count.
    try expectEqual(Title{ .name = 8, .right = true }, fitTitle(18, 8, 1));
    try expectEqual(Title{ .name = 8 }, fitTitle(17, 8, 1));
    try expectEqual(Title{ .name = 4, .ellipsis = true }, fitTitle(10, 8, 1));
    try expectEqual(Title{ .name = 0 }, fitTitle(4, 8, 0));
    try expectEqual(Title{ .name = 0, .right = true }, fitTitle(10, 0, 3));
}

test "a list count: the total, or shown of total while filtered" {
    var buf: [32]u8 = undefined;
    try expectEqualStrings("3", count(&buf, 3, 3));
    try expectEqualStrings("1 of 3", count(&buf, 1, 3));
}

test "a frame: rounded border, name left, count right, ground inside" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 20, 4);
    defer s.deinit(&sink.writer);
    const look: Look = .{
        .edge = .{ .fg = .{ .index = 3 } },
        .name = .{ .bold = true },
        .right = .{ .fg = .{ .index = 8 } },
        .ground = .{ .bg = .{ .index = 0 } },
    };
    try draw(&s, .{ .width = 20, .height = 4 }, look, "sessions", "3");
    var buf: [4][80]u8 = undefined;
    var rows: [4][]const u8 = undefined;
    for (0..4) |y| {
        var w: std.Io.Writer = .fixed(&buf[y]);
        for (0..20) |x| {
            const c = s.get(@intCast(x), @intCast(y)).?;
            try w.writeAll(if (c.text.len == 0) " " else c.text);
        }
        rows[y] = w.buffered();
    }
    try expectEqualStrings("╭─ sessions ─── 3 ─╮", rows[0]);
    try expectEqualStrings("│                  │", rows[1]);
    try expectEqualStrings("╰──────────────────╯", rows[3]);
    try expectEqual(look.name, s.get(3, 0).?.style);
    try expectEqual(look.right, s.get(16, 0).?.style);
    try expectEqual(look.edge, s.get(0, 0).?.style);
    try expectEqual(look.ground, s.get(5, 2).?.style);
}

test "the moat is one row and two columns around the box, cut to the area" {
    const area: Rect = .{ .x = 0, .y = 1, .width = 100, .height = 30 };
    try expectEqual(
        Rect{ .x = 8, .y = 9, .width = 24, .height = 12 },
        moatRect(.{ .x = 10, .y = 10, .width = 20, .height = 10 }, area),
    );
    // At the edges it stops at the area; a box against the edge has none there.
    try expectEqual(
        Rect{ .x = 0, .y = 1, .width = 22, .height = 11 },
        moatRect(.{ .x = 0, .y = 1, .width = 20, .height = 10 }, area),
    );
    try expectEqual(
        Rect{ .x = 78, .y = 20, .width = 22, .height = 11 },
        moatRect(.{ .x = 80, .y = 21, .width = 20, .height = 10 }, area),
    );
    // A box filling the area leaves no moat outside it.
    try expectEqual(area, moatRect(area, area));
}
