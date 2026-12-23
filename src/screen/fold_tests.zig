//! The narrow-screen fold: under 100 columns the gaps fold to nothing, tiles
//! share their lines with junctions, and the frames fall back to ASCII where
//! the terminal cannot draw box lines. And the gaps turned off, where tiles
//! have no frames at any width.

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

/// Feeds the reply to the screen's queued `config.get` of `layout`.
fn answerLayout(c: *Screen, content: []const u8) !void {
    const id = for (c.app.pending.items) |p| {
        if (p.reply == .config and p.reply.config == .layout) break p.id;
    } else return error.NoLayoutRequest;
    const line = try std.json.Stringify.valueAlloc(
        a,
        .{ .id = id, .ok = .{ .content = content } },
        .{},
    );
    defer a.free(line);
    try c.app.control(line);
}

/// The value the screen's queued `config.set` asks for, which it drops.
fn takeToggle(c: *Screen) !bool {
    defer {
        for (c.app.requests.items) |r| a.free(r.params);
        c.app.requests.clearRetainingCapacity();
    }
    for (c.app.requests.items) |r| if (std.mem.eql(u8, r.verb, "config.set")) {
        const Set = struct { key: []const u8, value: []const u8 };
        const set = try std.json.parseFromSlice(Set, a, r.params, .{});
        defer set.deinit();
        try expectEqualStrings("layout.gaps.enabled", set.value.key);
        return std.mem.eql(u8, set.value.value, "true");
    };
    return error.NoToggle;
}

test "toggle-gaps turns the gaps off and brings the same sizes back" {
    var c = try folded(120, 30);
    defer c.deinit();
    const changed = "{\"id\":2,\"item\":{\"type\":\"config.changed\"," ++
        "\"data\":{\"key\":\"layout.gaps.enabled\"}}}";
    const sizes = "\"inner\":{\"rows\":2,\"cols\":4},\"outer\":{\"rows\":1,\"cols\":3}";

    try c.app.control(changed);
    try answerLayout(&c, "{\"gaps\":{\"enabled\":true," ++ sizes ++ "}}");
    const wide = c.app.pane("p0").?.rect;
    try expectEqual(@as(u32, 6), c.app.liveGaps().separator(.cols));

    try c.app.run(.{ .local = .toggle_gaps });
    try expect(!try takeToggle(&c));
    // A screen that shows gaps needs no word about it.
    try expectEqual(@as(usize, 0), c.app.message.items.len);
    try c.app.control(changed);
    try answerLayout(&c, "{\"gaps\":{\"enabled\":false," ++ sizes ++ "}}");
    // No frames: the panes start at the screen's edge, under the title row,
    // also where the screen counts as the server does.
    try expectEqual(layout.Gaps.none, c.app.liveGaps());
    try expectEqual(layout.Gaps.none, c.app.gaps);
    try expectEqual(@as(u16, 0), c.app.pane("p0").?.rect.x);
    try expectEqual(@as(u16, 2), c.app.pane("p0").?.rect.y);
    try expect(!c.app.thinFrames());

    try c.app.run(.{ .local = .toggle_gaps });
    try expect(try takeToggle(&c));
    try c.app.control(changed);
    try answerLayout(&c, "{\"gaps\":{\"enabled\":true," ++ sizes ++ "}}");
    try expectEqual(wide, c.app.pane("p0").?.rect);
}

test "gaps of size 0 turned off: the frames go though the gaps stay the same" {
    var c = try folded(120, 30);
    defer c.deinit();
    const changed = "{\"id\":2,\"item\":{\"type\":\"config.changed\"," ++
        "\"data\":{\"key\":\"layout.gaps.enabled\"}}}";
    const sizes = "\"inner\":{\"rows\":0,\"cols\":0},\"outer\":{\"rows\":0,\"cols\":0}";
    for ([_][]const u8{ "true", "false" }, [_]u16{ 1, 0 }) |on, x| {
        const content = try std.fmt.allocPrint(a, "{{\"gaps\":{{\"enabled\":{s},{s}}}}}", .{ on, sizes });
        defer a.free(content);
        try c.app.control(changed);
        try answerLayout(&c, content);
        try expectEqual(x, c.app.pane("p0").?.rect.x);
    }
}

test "gaps off: panes fill the screen under one title row, with no outer box" {
    // The same at a width that folds the gaps and at one that does not.
    for ([_]u16{ 72, 120 }) |cols| {
        var c = try folded(cols, 12);
        defer c.deinit();
        c.app.gaps_on = false;
        c.app.gaps = .none;
        try c.app.place();
        const p0 = c.app.pane("p0").?.rect;
        const p1 = c.app.pane("p1").?.rect;
        const p2 = c.app.pane("p2").?.rect;
        // The status line, the title row, then panes to the last row and column.
        try expectEqual(@as(u16, 0), p0.x);
        try expectEqual(@as(u16, 2), p0.y);
        try expectEqual(@as(u16, 10), p0.height);
        try expectEqual(p0.width + 1, p1.x);
        try expectEqual(cols, p1.x + p1.width);
        try expectEqual(p1.y + p1.height + 1, p2.y);
        try expectEqual(@as(u16, 12), p2.y + p2.height);

        var s = try render(&c);
        defer drop(&s);
        for ([_]u16{ 0, cols - 1 }) |x| for (2..12) |y| {
            if (x > 0 and y == p2.y - 1) continue;
            try expectEqualStrings(" ", at(&s, x, @intCast(y)));
        };
        // The separator runs down to the last row, on the panes' own ground.
        const line = s.get(p0.width, 11).?;
        try expect(!std.mem.eql(u8, line.text, " "));
        try expect(std.meta.eql(line.style.bg, term.Color.default));

        // A zoomed pane takes everything under the title row.
        c.app.zoom = try a.dupe(u8, "p1");
        try c.app.place();
        const z = c.app.pane("p1").?.rect;
        try expectEqual(@as(u16, 0), z.x);
        try expectEqual(cols, z.width);
        try expectEqual(@as(u16, 10), z.height);
    }
}

test "gaps off: the key line covers the panes' last row and no more" {
    var c = try folded(120, 30);
    defer c.deinit();
    c.app.gaps_on = false;
    c.app.gaps = .none;
    try c.app.place();
    const p0 = c.app.pane("p0").?;
    try expectEqual(@as(u16, 0), c.app.frameLift(p0.rect));
    try c.app.run(.{ .local = .command_prompt });
    try expect(c.app.keyLineRow() != null);
    try expectEqual(@as(u16, 1), c.app.frameLift(p0.rect));
    try expectEqual(@as(u16, 0), c.app.frameLift(c.app.pane("p1").?.rect));
}

test "toggle-gaps on a screen too narrow for gaps says why it shows none" {
    var c = try folded(80, 24);
    defer c.deinit();
    // Turning them off drops the frames, which needs no word.
    try c.app.run(.{ .local = .toggle_gaps });
    try expect(!try takeToggle(&c));
    try expectEqual(@as(usize, 0), c.app.message.items.len);
    c.app.gaps_on = false;
    try c.app.run(.{ .local = .toggle_gaps });
    try expect(try takeToggle(&c));
    try expect(std.mem.indexOf(u8, c.app.message.items, "under 100 columns") != null);
}
