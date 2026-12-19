//! The narrow-screen fold: under 100 columns the gaps fold to nothing, tiles
//! share their lines with junctions, and the frames fall back to ASCII where
//! the terminal cannot draw box lines.

const std = @import("std");
const term = @import("venom-term");
const harness = @import("../testing/root.zig").harness;
const events = @import("../testing/root.zig").events;
const layout = @import("../core/root.zig").layout;
const Screen = harness.Screen;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

/// p0 | (p1 / p2)
const three = events.workspaceCreated(.{
    .workspace = "w0",
    .nodes = "[{\"kind\":\"split\",\"axis\":\"cols\",\"first\":1,\"second\":2}," ++
        "{\"kind\":\"pane\",\"pane\":\"p0\"}," ++
        "{\"kind\":\"split\",\"axis\":\"rows\",\"first\":3,\"second\":4}," ++
        "{\"kind\":\"pane\",\"pane\":\"p1\"},{\"kind\":\"pane\",\"pane\":\"p2\"}]",
});

fn folded(cols: u16, rows: u16) !Screen {
    var c = try Screen.init(cols, rows);
    errdefer c.deinit();
    c.app.gaps = .{};
    try c.app.control(three);
    try c.app.place();
    return c;
}

fn render(c: *Screen) !term.Surface {
    var surface = try term.Surface.init(a, c.app.cols, c.app.rows);
    errdefer {
        var out: std.Io.Writer.Allocating = .init(a);
        defer out.deinit();
        surface.deinit(&out.writer);
    }
    try c.app.render(&surface);
    return surface;
}

fn drop(surface: *term.Surface) void {
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    surface.deinit(&out.writer);
}

fn at(s: *const term.Surface, x: i32, y: i32) []const u8 {
    return s.get(@intCast(x), @intCast(y)).?.text;
}

test "the gaps fold below 100 columns and come back at 100" {
    var narrow = try folded(99, 24);
    defer narrow.deinit();
    try expectEqual(layout.Gaps.none, narrow.app.liveGaps());
    var wide = try folded(100, 24);
    defer wide.deinit();
    try expectEqual(layout.Gaps{}, wide.app.liveGaps());

    // Resizing across the threshold lays the panes out again.
    try narrow.app.resize(100, 24);
    try expectEqual(layout.Gaps{}, narrow.app.liveGaps());
    try expectEqual(wide.app.pane("p0").?.rect, narrow.app.pane("p0").?.rect);
    try narrow.app.resize(99, 24);
    try expectEqual(layout.Gaps.none, narrow.app.liveGaps());
}

test "folded at 72x12: the outer frame is at the edge and tiles share one line" {
    var c = try folded(72, 12);
    defer c.deinit();
    if (c.app.focus) |f| a.free(f);
    c.app.focus = null;
    // 11 rows below the status line, less a frame line each side: 70x9.
    const tiled = c.app.tiledArea();
    try expectEqual(@as(u16, 1), tiled.x);
    try expectEqual(@as(u16, 70), tiled.width);
    try expectEqual(@as(u16, 9), tiled.height);
    try expectEqual(@as(u16, 35), c.app.pane("p0").?.rect.width);
    try expectEqual(@as(u16, 34), c.app.pane("p1").?.rect.width);
    try expectEqual(@as(u16, 4), c.app.pane("p1").?.rect.height);
    try expectEqual(@as(u16, 4), c.app.pane("p2").?.rect.height);

    // The status line spans the full width.
    const bar = c.app.barRect(0);
    try expectEqual(@as(u16, 0), bar.x);
    try expectEqual(@as(u16, 72), bar.width);

    var s = try render(&c);
    defer drop(&s);
    const p0 = c.app.pane("p0").?.rect;
    const p1 = c.app.pane("p1").?.rect;
    const p2 = c.app.pane("p2").?.rect;
    const top: i32 = p0.y - 1;
    const bottom: i32 = p0.y + p0.height;
    const share: i32 = p0.x + p0.width;
    try expectEqual(@as(i32, p1.x - 1), share);
    // Corners at the screen edge, junctions on the shared line.
    try expectEqualStrings("┌", at(&s, 0, top));
    try expectEqualStrings("┐", at(&s, 71, top));
    try expectEqualStrings("└", at(&s, 0, bottom));
    try expectEqualStrings("┘", at(&s, 71, bottom));
    try expectEqualStrings("┬", at(&s, share, top));
    try expectEqualStrings("┴", at(&s, share, bottom));
    try expectEqualStrings("│", at(&s, share, top + 1));
    // The line between p1 and p2 is drawn once, ending in ├ and ┤.
    const mid: i32 = p1.y + p1.height;
    try expectEqual(@as(i32, p2.y - 1), mid);
    try expectEqualStrings("├", at(&s, share, mid));
    try expectEqualStrings("┤", at(&s, 71, mid));
    try expectEqualStrings("─", at(&s, share + 5, mid));
}

test "folded: the shared line is the focused tile's where its frame runs" {
    var c = try folded(72, 12);
    defer c.deinit();
    if (c.app.focus) |f| a.free(f);
    c.app.focus = try a.dupe(u8, "p0");
    var s = try render(&c);
    defer drop(&s);
    const p0 = c.app.pane("p0").?.rect;
    const p1 = c.app.pane("p1").?.rect;
    const share: i32 = p0.x + p0.width;
    const mid: i32 = p1.y + p1.height;
    const heavy = c.app.chrome.focusedBorder();
    // The whole shared line, junctions included, is heavy and in the signal.
    var y: i32 = p0.y;
    while (y < p0.y + p0.height) : (y += 1) {
        if (y == mid) continue;
        try expectEqualStrings("┃", at(&s, share, y));
        try expect(std.meta.eql(s.get(@intCast(share), @intCast(y)).?.style.fg, heavy.fg));
    }
    // Where the line between p1 and p2 meets it, the junction is the heavy
    // glyph in the focused tile's colour.
    try expectEqualStrings("┣", at(&s, share, mid));
    try expect(std.meta.eql(s.get(@intCast(share), @intCast(mid)).?.style.fg, heavy.fg));
    // The line between p1 and p2 beyond the junction is light, in the rule colour.
    try expectEqualStrings("─", at(&s, share + 5, mid));
    try expect(!std.meta.eql(s.get(@intCast(share + 5), @intCast(mid)).?.style.fg, heavy.fg));
}

test "folded without box lines: ASCII junctions" {
    var c = try folded(72, 12);
    defer c.deinit();
    c.app.support = .{ .heavy = false, .fang = false };
    if (c.app.focus) |f| a.free(f);
    c.app.focus = null;
    var s = try render(&c);
    defer drop(&s);
    const p0 = c.app.pane("p0").?.rect;
    const p1 = c.app.pane("p1").?.rect;
    const top: i32 = p0.y - 1;
    const bottom: i32 = p0.y + p0.height;
    const share: i32 = p0.x + p0.width;
    const mid: i32 = p1.y + p1.height;
    for ([_][3]i32{
        .{ 0, top, '+' },
        .{ 71, top, '+' },
        .{ share, top, '+' },
        .{ share, bottom, '+' },
        .{ share, mid, '+' },
        .{ 71, mid, '+' },
        .{ share, top + 1, '|' },
        .{ 0, top + 1, '|' },
        .{ share + 5, mid, '-' },
        .{ 5, bottom, '-' },
    }) |cell| {
        const text = at(&s, cell[0], cell[1]);
        try expectEqual(@as(usize, 1), text.len);
        try expectEqual(@as(u8, @intCast(cell[2])), text[0]);
    }
}

test "the server keeps measuring with the configured gaps" {
    var c = try folded(72, 12);
    defer c.deinit();
    // The screen's layout folds; the configured gaps stay what the server uses.
    try expectEqual(layout.Gaps{}, c.app.gaps);
    try expectEqual(@as(u32, 1), c.app.liveGaps().separator(.cols));
    try expectEqual(@as(u32, 4), c.app.gaps.separator(.cols));
}
