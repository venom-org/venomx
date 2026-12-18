//! The `venomx.sessions` status segment and the cross-session order of
//! `focus-attention`. Pure: the screen feeds them its shared state.

const std = @import("std");
const ac = @import("shared_state.zig");
const cs = @import("term_chrome").status;
const edges = @import("pane_border.zig");
const term = @import("venom-term");
const text_width = term.widgets.text;
const Level = cs.Level;
const eq = std.mem.eql;

pub const separator = " · ";
/// A session name is cut to this many cells.
pub const name_cells = 16;

/// One session of the segment: its short name and, with attention, the
/// glyph of its highest level and the count over all levels.
pub const Part = struct {
    session: []const u8,
    label: []const u8,
    mark: []const u8,
    level: Level,
    current: bool,
};

/// How much of the segment a narrow top line keeps.
pub const Form = enum {
    /// Every session.
    all,
    /// The current session and those with attention; the rest fold into
    /// one dim `+n`.
    folded,
    /// One `sessions ▲n` part: the highest level's glyph and the count over
    /// every session.
    count,
};

/// The sessions by ID, `here` marked current, shown as `form` says. A
/// part that stands for no one session (`+n`, `sessions`) has an empty
/// `session`. Allocates in `a` (an arena).
pub fn parts(
    a: std.mem.Allocator,
    sessions: []const ac.SessionInfo,
    here: []const u8,
    form: Form,
) ![]Part {
    const sorted = try a.dupe(ac.SessionInfo, sessions);
    std.mem.sort(ac.SessionInfo, sorted, {}, struct {
        fn lt(_: void, x: ac.SessionInfo, y: ac.SessionInfo) bool {
            return idLess(x.id, y.id);
        }
    }.lt);

    const out = try a.alloc(Part, sorted.len);
    for (sorted, out) |s, *p| {
        const buf = try a.alloc(u8, s.name.len);
        const name = text_width.fitPrefix(edges.clean(buf, s.name), name_cells);
        const level = s.level();
        p.* = .{
            .session = s.id,
            .label = if (name.len > 0) name else s.id,
            .mark = if (level == .none)
                ""
            else
                try std.fmt.allocPrint(a, "{s}{d}", .{ cs.glyph(cs.levelStyle(level)), s.total() }),
            .level = level,
            .current = eq(u8, s.id, here),
        };
    }

    switch (form) {
        .all => return out,
        .folded => {
            var n: usize = 0;
            for (out) |p| if (p.current or p.level != .none) {
                out[n] = p;
                n += 1;
            };
            const folded = out.len - n;
            if (folded == 0) return out[0..n];
            out[n] = .{
                .session = "",
                .label = try std.fmt.allocPrint(a, "+{d}", .{folded}),
                .mark = "",
                .level = .none,
                .current = false,
            };
            return out[0 .. n + 1];
        },
        .count => {
            var top: Level = .none;
            var total: u32 = 0;
            for (sorted) |s| {
                if (@backingInt(s.level()) > @backingInt(top)) top = s.level();
                total += s.total();
            }
            const one = try a.alloc(Part, 1);
            one[0] = .{
                .session = "",
                .label = "sessions",
                .mark = if (top == .none)
                    ""
                else
                    try std.fmt.allocPrint(a, "{s}{d}", .{ cs.glyph(cs.levelStyle(top)), total }),
                .level = top,
                .current = false,
            };
            return one;
        },
    }
}

/// `home · scratch ▲2 · on-call ▲1`.
pub fn text(a: std.mem.Allocator, ps: []const Part) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (ps, 0..) |p, i| {
        if (i > 0) try out.appendSlice(a, separator);
        try out.appendSlice(a, p.label);
        if (p.mark.len > 0) try out.print(a, " {s}", .{p.mark});
    }
    return out.items;
}

/// The session block's mark for the other sessions than `here`: the
/// glyph of their highest attention level and their count over all levels
/// (`▲3`), or empty when none of them needs you. Allocates in `a`.
pub fn elsewhere(
    a: std.mem.Allocator,
    sessions: []const ac.SessionInfo,
    here: []const u8,
) ![]const u8 {
    var top: Level = .none;
    var total: u32 = 0;
    for (sessions) |s| {
        if (eq(u8, s.id, here)) continue;
        if (@backingInt(s.level()) > @backingInt(top)) top = s.level();
        total += s.total();
    }
    if (top == .none) return "";
    return std.fmt.allocPrint(a, "{s}{d}", .{ cs.glyph(cs.levelStyle(top)), total });
}

/// The part drawn at `col` cells into the segment, if any.
pub fn at(ps: []const Part, col: usize) ?usize {
    var x: usize = 0;
    for (ps, 0..) |p, i| {
        if (i > 0) x += cs.width(separator);
        var w = cs.width(p.label);
        if (p.mark.len > 0) w += 1 + cs.width(p.mark);
        if (col >= x and col < x + w) return i;
        x += w;
    }
    return null;
}

/// A pane with attention, for `focus-attention`.
pub const Spot = struct {
    pane: []const u8,
    session: []const u8,
    level: Level,
};

/// Sorts `spots` most urgent first, this session's (`here`) before
/// others', then by session and pane ID; returns the index after the
/// focused pane, or the first.
pub fn pick(spots: []Spot, here: []const u8, focus: ?[]const u8) ?usize {
    if (spots.len == 0) return null;
    std.mem.sort(Spot, spots, here, struct {
        fn lt(h: []const u8, x: Spot, y: Spot) bool {
            if (x.level != y.level) return @backingInt(x.level) > @backingInt(y.level);
            const xh = eq(u8, x.session, h);
            const yh = eq(u8, y.session, h);
            if (xh != yh) return xh;
            if (!eq(u8, x.session, y.session)) return idLess(x.session, y.session);
            return idLess(x.pane, y.pane);
        }
    }.lt);
    const f = focus orelse return 0;
    for (spots, 0..) |s, i| if (eq(u8, s.pane, f) and
        eq(u8, s.session, here)) return (i + 1) % spots.len;
    return 0;
}

fn idLess(x: []const u8, y: []const u8) bool {
    const nx = std.fmt.parseInt(
        u64,
        if (x.len > 1) x[1..] else "",
        10,
    ) catch return std.mem.lessThan(u8, x, y);
    const ny = std.fmt.parseInt(
        u64,
        if (y.len > 1) y[1..] else "",
        10,
    ) catch return std.mem.lessThan(u8, x, y);
    return nx < ny;
}

const testing = std.testing;

test "sessions text marks attention by the highest level and counts all levels" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ss = [_]ac.SessionInfo{
        .{ .id = @constCast("s10"), .name = @constCast("on-call"), .urgent = 1 },
        .{ .id = @constCast("s0"), .name = @constCast("home") },
        .{ .id = @constCast("s2"), .name = @constCast("scratch"), .warn = 1, .info = 1 },
        .{ .id = @constCast("s3"), .name = @constCast("") },
    };
    const ps = try parts(a, &ss, "s2", .all);
    try testing.expectEqualStrings("home · scratch ▲2 · s3 · on-call ✕1", try text(a, ps));
    try testing.expect(ps[1].current and !ps[0].current);
    try testing.expectEqual(@as(?usize, 0), at(ps, 0));
    try testing.expectEqual(@as(?usize, null), at(ps, 5));
    try testing.expectEqual(@as(?usize, 1), at(ps, 7));
    try testing.expectEqual(@as(?usize, 3), at(ps, 30));
}

test "sessions text folds idle sessions, then becomes one count" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ss = [_]ac.SessionInfo{
        .{ .id = @constCast("s0"), .name = @constCast("home") },
        .{ .id = @constCast("s1"), .name = @constCast("redesign"), .warn = 2 },
        .{ .id = @constCast("s2"), .name = @constCast("scratch") },
        .{ .id = @constCast("s3"), .name = @constCast("on-call"), .warn = 1 },
    };
    const folded = try parts(a, &ss, "s0", .folded);
    try testing.expectEqualStrings("home · redesign ▲2 · on-call ▲1 · +1", try text(a, folded));
    try testing.expectEqualStrings("", folded[3].session);
    try testing.expectEqualStrings("sessions ▲3", try text(a, try parts(a, &ss, "s0", .count)));
    ss[1].warn = 0;
    ss[3].warn = 0;
    try testing.expectEqualStrings("home · +3", try text(a, try parts(a, &ss, "s0", .folded)));
    try testing.expectEqualStrings("sessions", try text(a, try parts(a, &ss, "s0", .count)));
}

test "pick orders most urgent first, this session first, and cycles past the focus" {
    var spots = [_]Spot{
        .{ .pane = "p1", .session = "s0", .level = .info },
        .{ .pane = "p7", .session = "s1", .level = .urgent },
        .{ .pane = "p3", .session = "s0", .level = .urgent },
        .{ .pane = "p9", .session = "s2", .level = .info },
    };
    try testing.expectEqual(@as(?usize, 0), pick(&spots, "s0", "p2"));
    try testing.expectEqualStrings("p3", spots[0].pane);
    try testing.expectEqualStrings("p7", spots[1].pane);
    try testing.expectEqualStrings("p1", spots[2].pane);
    try testing.expectEqual(@as(?usize, 1), pick(&spots, "s0", "p3"));
    try testing.expectEqual(@as(?usize, 0), pick(&spots, "s0", "p9"));
}

test "the session block's mark counts the other sessions only, by their highest level" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ss = [_]ac.SessionInfo{
        .{ .id = @constCast("s0"), .name = @constCast("home"), .urgent = 4 },
        .{ .id = @constCast("s1"), .name = @constCast("scratch"), .warn = 1, .info = 1 },
        .{ .id = @constCast("s2"), .name = @constCast("on-call"), .info = 1 },
    };
    const cases = [_]struct { []const ac.SessionInfo, []const u8, []const u8 }{
        .{ &ss, "s0", "▲3" },
        .{ &ss, "s1", "✕5" },
        .{ ss[0..1], "s0", "" },
        .{ ss[2..], "s0", "◆1" },
        .{ &.{}, "s0", "" },
    };
    for (cases) |c| try testing.expectEqualStrings(c[2], try elsewhere(a, c[0], c[1]));
}
