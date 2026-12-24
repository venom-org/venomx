//! What the palette lists for a query: actions and places under headings,
//! and what can be done with a place. No drawing and no I/O.

const std = @import("std");
const fuzzy = @import("../../core/root.zig").fuzzy;
const switcher = @import("../launchpad/root.zig").switch_mode;
const Action = @import("actions.zig").Action;
const eq = std.mem.eql;

/// The headings, in the order they stand in with nothing typed.
pub const Section = enum { pane, places, venomx, numbers };

/// One row to pick, by its index in what it comes from.
pub const Item = struct {
    section: Section,
    what: union(enum) {
        action: usize,
        place: usize,
        /// A workspace's number, for an action that needs one.
        number: u32,
    },
    score: i32 = 0,
};

pub const Source = struct {
    actions: []const Action,
    rows: []const switcher.Row = &.{},
    here: switcher.Here = .{},
    /// The pane the actions are for.
    near: ?[]const u8 = null,
};

/// The best score of each section.
const Best = [std.enums.values(Section).len]i32;

/// The rows for `query`. With none: the pane's actions, the places worth
/// going to and venomx's own. Else all that match, each section by how
/// well, the section of the best match first.
pub fn list(a: std.mem.Allocator, from: Source, query: []const u8) ![]Item {
    const typed = std.mem.trim(u8, query, " ").len > 0;
    var out: std.ArrayList(Item) = .empty;
    for (from.actions, 0..) |x, i| {
        if (x.on == .pane and from.near == null) continue;
        if (!typed and !x.first) continue;
        if (eq(u8, x.name, "restore-pane") and !anyMinimizedHere(from)) continue;
        const score = fuzzy.scoreFields(&.{ x.title, x.name }, query) orelse continue;
        try out.append(a, .{
            .section = if (x.on == .pane) .pane else .venomx,
            .what = .{ .action = i },
            .score = score,
        });
    }
    for (from.rows, 0..) |r, i| {
        const score = if (typed)
            scorePlace(r, query) orelse continue
        else
            worth(from, r) orelse continue;
        try out.append(a, .{ .section = .places, .what = .{ .place = i }, .score = score });
    }

    var best: Best = @splat(0);
    if (typed) {
        best = @splat(std.math.minInt(i32));
        for (out.items) |x| {
            const b = &best[@backingInt(x.section)];
            b.* = @max(b.*, x.score);
        }
    }
    // Stable: what ties keeps its order.
    std.sort.insertion(Item, out.items, best, struct {
        fn before(top: Best, x: Item, y: Item) bool {
            const sx = @backingInt(x.section);
            const sy = @backingInt(y.section);
            if (sx != sy) return if (top[sx] != top[sy]) top[sx] > top[sy] else sx < sy;
            return x.score > y.score;
        }
    }.before);
    return out.toOwnedSlice(a);
}

/// How well a place matches: by what it is too, as its row says
/// (`workspace 3`, `session work`, `minimized`).
fn scorePlace(r: switcher.Row, query: []const u8) ?i32 {
    return fuzzy.scoreFields(switch (r.kind) {
        .session => &.{ r.name, "session" },
        .workspace => &.{ r.name, r.number_text, r.session_name, "workspace" },
        .pane => {
            const own = switcher.score(r, query);
            if (!r.stashed) return own;
            const minimized = fuzzy.scoreFields(&.{"minimized"}, query) orelse return own;
            return @max(own orelse minimized, minimized);
        },
    }, query);
}

/// Whether the shown workspace has a minimized pane, for `restore-pane`.
fn anyMinimizedHere(from: Source) bool {
    const shown = from.here.workspace orelse return false;
    for (from.rows) |r| if (r.stashed and eq(u8, shown, r.workspace orelse "")) return true;
    return false;
}

/// Whether a place is listed with nothing typed, the higher the earlier:
/// panes that need attention, this session's minimized panes (the shown
/// workspace's first), its other workspaces, the other sessions. Not where
/// the screen is.
fn worth(from: Source, r: switcher.Row) ?i32 {
    const same = if (from.here.session) |s| eq(u8, s, r.session) else false;
    switch (r.kind) {
        .pane => {
            if (from.near) |n| if (eq(u8, n, r.id orelse "")) return null;
            if (r.attention.urgent > 0) return 6;
            if (r.attention.warn > 0) return 5;
            if (!same or !r.stashed) return null;
            const shown = from.here.workspace orelse "";
            return if (eq(u8, shown, r.workspace orelse "")) 4 else 3;
        },
        .workspace => {
            if (!same) return null;
            const shown = from.here.workspace orelse "";
            return if (eq(u8, shown, r.workspace orelse "")) null else 2;
        },
        .session => return if (same) null else 1,
    }
}

/// Workspaces 1 to 9 for an action that needs one, by number or name.
pub fn numbers(a: std.mem.Allocator, from: Source, query: []const u8) ![]Item {
    var out: std.ArrayList(Item) = .empty;
    for (1..10) |n| {
        const number: u32 = @intCast(n);
        const text = try std.fmt.allocPrint(a, "{d}", .{n});
        const name = if (workspaceAt(from, number)) |r| r.name else "";
        const score = fuzzy.scoreFields(&.{ text, name }, query) orelse continue;
        try out.append(a, .{ .section = .numbers, .what = .{ .number = number }, .score = score });
    }
    return out.toOwnedSlice(a);
}

/// The workspace with that number in the session of the screen.
pub fn workspaceAt(from: Source, number: u32) ?switcher.Row {
    const session = from.here.session orelse return null;
    for (from.rows) |r| if (r.kind == .workspace and r.number == number and
        eq(u8, r.session, session)) return r;
    return null;
}

/// What can be done with a place.
pub const Deed = enum { go, move_pane, close };

/// The deeds of `r`, the one `enter` does first. The built-in bind lets the
/// palette change only the session it is in.
pub fn deeds(from: Source, r: switcher.Row, buf: *[3]Deed) []const Deed {
    buf[0] = .go;
    const session = from.here.session orelse return buf[0..1];
    if (!eq(u8, session, r.session)) return buf[0..1];
    var n: usize = 1;
    const shown = eq(u8, from.here.workspace orelse "", r.workspace orelse "");
    if (r.kind == .workspace and from.near != null and !shown) {
        buf[n] = .move_pane;
        n += 1;
    }
    buf[n] = .close;
    return buf[0 .. n + 1];
}

/// One line of the list: a heading, the free line above it, or a row.
pub const Line = union(enum) { heading: Section, blank, item: usize };

pub fn lines(a: std.mem.Allocator, items: []const Item) ![]Line {
    var out: std.ArrayList(Line) = .empty;
    for (items, 0..) |x, i| {
        if (i == 0 or items[i - 1].section != x.section) {
            if (i > 0) try out.append(a, .blank);
            try out.append(a, .{ .heading = x.section });
        }
        try out.append(a, .{ .item = i });
    }
    return out.toOwnedSlice(a);
}

const testing = std.testing;

const test_actions = [_]Action{
    .{ .name = "zoom", .title = "Zoom", .on = .pane, .first = true, .asks = false },
    .{ .name = "pane-flip", .title = "Flip the split", .on = .pane, .first = false, .asks = false },
    .{ .name = "quit", .title = "Quit venomx", .on = .venomx, .first = true, .asks = false },
};

const test_rows = [_]switcher.Row{
    .{ .kind = .session, .session = "s0", .session_name = "main", .name = "main" },
    .{ .kind = .workspace, .session = "s0", .session_name = "main", .workspace = "w0", .number = 1, .name = "", .number_text = "1" },
    .{ .kind = .pane, .session = "s0", .session_name = "main", .workspace = "w0", .number = 1, .name = "zsh", .id = "p0", .pane = "p0" },
    .{ .kind = .workspace, .session = "s0", .session_name = "main", .workspace = "w1", .number = 2, .name = "docs", .number_text = "2" },
    .{ .kind = .pane, .session = "s0", .session_name = "main", .workspace = "w1", .number = 2, .name = "nvim", .id = "p1", .pane = "p1", .attention = .{ .urgent = 1 } },
    .{ .kind = .session, .session = "s1", .session_name = "work", .name = "work" },
};

const test_source: Source = .{
    .actions = &test_actions,
    .rows = &test_rows,
    .here = .{ .session = "s0", .workspace = "w0" },
    .near = "p0",
};

/// `items` as text: `a0` an action, `p4` a place, `n2` a number.
fn expectItems(want: []const u8, items: []const Item) !void {
    var buf: [128]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (items, 0..) |x, i| {
        if (i > 0) try w.writeByte(' ');
        switch (x.what) {
            .action => |n| try w.print("a{d}", .{n}),
            .place => |n| try w.print("p{d}", .{n}),
            .number => |n| try w.print("n{d}", .{n}),
        }
    }
    try testing.expectEqualStrings(want, w.buffered());
}

test "nothing typed lists the pane's actions, places worth going to, and venomx's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The pane that needs attention, the other workspace, the other session.
    try expectItems("a0 p4 p3 p5 a2", try list(a, test_source, ""));
    try expectItems("a0 p4 p3 p5 a2", try list(a, test_source, "  "));
    // On an empty workspace there is no pane to act on.
    var empty = test_source;
    empty.near = null;
    try expectItems("p4 p3 p5 a2", try list(a, empty, ""));
    try expectItems("", try list(a, empty, "flip"));
}

test "minimized panes stand before the workspaces, the shown workspace's first" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const minimized = struct {
        fn row(session: []const u8, workspace: []const u8, id: []const u8) switcher.Row {
            return .{
                .kind = .pane,
                .session = session,
                .session_name = session,
                .workspace = workspace,
                .name = "make",
                .id = id,
                .stashed = true,
            };
        }
    }.row;
    const actions = [_]Action{
        .{ .name = "restore-pane", .title = "Restore", .on = .venomx, .first = true, .asks = false },
    };
    var from = test_source;
    from.actions = &actions;
    // Nothing is minimized: no action to bring it back.
    try expectItems("p4 p3 p5", try list(a, from, ""));

    // Another session's is found only by typing.
    from.rows = &(test_rows ++ [_]switcher.Row{
        minimized("s0", "w1", "p7"),
        minimized("s0", "w0", "p8"),
        minimized("s1", "w9", "p9"),
    });
    try expectItems("p4 p7 p6 p3 p5 a0", try list(a, from, ""));
    try expectItems("p6 p7 p8", try list(a, from, "minimized"));
}

test "typing finds everything, the best match's section first" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectItems("a1", try list(a, test_source, "flip"));
    try expectItems("p4", try list(a, test_source, "nvim"));
    try expectItems("a2", try list(a, test_source, "quit"));
    try expectItems("p3", try list(a, test_source, "docs"));
    try expectItems("p3", try list(a, test_source, "workspace 2"));
    try expectItems("p5", try list(a, test_source, "session work"));
    try testing.expectEqual(Section.places, (try list(a, test_source, "work"))[0].section);
}

test "a workspace is asked for by number or name, used or not" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(@as(usize, 9), (try numbers(a, test_source, "")).len);
    try expectItems("n2", try numbers(a, test_source, "docs"));
    try expectItems("n7", try numbers(a, test_source, "7"));
}

test "only the screen's own session can be changed" {
    var buf: [3]Deed = undefined;
    const Case = struct { row: usize, want: []const Deed };
    for ([_]Case{
        .{ .row = 1, .want = &.{ .go, .close } },
        .{ .row = 3, .want = &.{ .go, .move_pane, .close } },
        .{ .row = 4, .want = &.{ .go, .close } },
        .{ .row = 5, .want = &.{.go} },
    }) |c| try testing.expectEqualSlices(Deed, c.want, deeds(test_source, test_rows[c.row], &buf));
}

test "a heading stands over each section, with a free line between" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try lines(a, try list(a, test_source, ""));
    try testing.expectEqual(Section.pane, got[0].heading);
    try testing.expectEqual(@as(usize, 0), got[1].item);
    try testing.expect(got[2] == .blank);
    try testing.expectEqual(Section.places, got[3].heading);
    try testing.expectEqual(@as(usize, 10), got.len);
}
