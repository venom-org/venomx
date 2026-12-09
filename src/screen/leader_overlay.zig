//! The which-key menu: the keys that may follow what was typed, in columns
//! by section (MOVE, PANES, GO, SYSTEM), then other columns: a bind's
//! column is its `section`, else its level's label. A key that opens a
//! level is one row marked `›`; a named level with no active bind under it
//! shows dimmed, so letters never move. Pure: the screen draws the result.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const keys = @import("../core/root.zig").keys;
const key_line = @import("key_line.zig");
const popup_chrome = @import("term_chrome").leader_popup;

pub const Row = struct {
    keys: []const u8,
    label: []const u8,
    /// Opens a level: drawn with `›`.
    more: bool = false,
    /// A group with nothing to act on.
    dim: bool = false,
};

pub const Group = struct {
    /// Upper case: `MOVE`, `GIT`.
    name: []const u8,
    rows: []const Row,

    pub fn header(self: Group, a: std.mem.Allocator) ![]const u8 {
        _ = a;
        return self.name;
    }
};

pub const Model = struct {
    /// The path so far: `ctrl+b › git`.
    title: []const u8,
    groups: []const Group,
};

const Next = keys.Next;
const n_sections = std.enums.values(keys.Section).len;

fn upper(a: std.mem.Allocator, s: []const u8) ![]const u8 {
    const out = try a.dupe(u8, s);
    for (out) |*ch| ch.* = std.ascii.toUpper(ch.*);
    return out;
}

/// Rows of one group: rows with the same label share one (`h ←`, `1-9`).
fn rows(a: std.mem.Allocator, nexts: []const Next) ![]Row {
    var out: std.ArrayList(Row) = .empty;
    var firsts: std.ArrayList(usize) = .empty;
    outer: for (nexts, 0..) |n, i| {
        const text = try popup_chrome.keyText(a, n.key);
        for (out.items, firsts.items) |*row, first| if (key_line.sameLabel(nexts[first], n)) {
            row.keys = try std.fmt.allocPrint(a, "{s} {s}", .{ row.keys, text });
            continue :outer;
        };
        const label = if (std.unicode.utf8ValidateSlice(n.label)) n.label else "�";
        try out.append(a, .{ .keys = text, .label = label, .more = n.more });
        try firsts.append(a, i);
    }
    for (out.items) |*row| row.keys = key_line.digitRun(row.keys);
    return out.items;
}

/// The built-in section a name names, ignoring case.
fn builtinSection(name: []const u8) ?keys.Section {
    for (std.enums.values(keys.Section)) |s| if (std.ascii.eqlIgnoreCase(
        name,
        @tagName(s),
    )) return s;
    return null;
}

/// The named level of `map` at `seq`.
fn level(km: *const keys.Keymap, map: []const u8, seq: []const keys.Chord) ?*const keys.Level {
    for (km.levels) |*l| if (std.mem.eql(u8, l.map, map) and sameKeys(l.seq.slice(), seq)) return l;
    return null;
}

fn sameKeys(x: []const keys.Chord, y: []const keys.Chord) bool {
    if (x.len != y.len) return false;
    for (x, y) |p, q| if (!p.eql(q)) return false;
    return true;
}

/// The column a row is listed under. A level: its section, else its
/// label. A bind: its `section`, else the label of the level its first
/// key opens (one a registrant or the config names), else `other`.
fn sectionName(
    km: *const keys.Keymap,
    map: []const u8,
    pending: []const keys.Chord,
    n: Next,
) []const u8 {
    var buf: [keys.max_sequence]keys.Chord = undefined;
    @memcpy(buf[0..pending.len], pending);
    buf[pending.len] = n.key;
    if (n.more) {
        // A level named twice (by a registrant and by the config): the
        // section wins.
        for (km.levels) |*l| if (std.mem.eql(u8, l.map, map) and
            sameKeys(l.seq.slice(), buf[0 .. pending.len + 1])) if (l.section) |sec| return sec;
        if (level(km, map, buf[0 .. pending.len + 1])) |l| return l.label;
    }
    if (!n.more) if (n.bind.section) |s| return s;
    if (level(km, map, n.bind.seq.keys[0..1])) |l| return l.label;
    return "other";
}

/// This frame's menu from the screen's router: the map's (or the pending
/// level's) keys. A level is one `›` row; named levels with nothing bound
/// show dimmed. Allocates in `a` (an arena).
pub fn model(
    a: std.mem.Allocator,
    router: *const keys.Router,
    km: *const keys.Keymap,
    active: ?keys.Active,
    leader: ?keys.Chord,
) !Model {
    const nexts = try router.next(a, km, active);
    // The keys typed so far, and the map they are matched in.
    const typed = router.seq.slice();
    const level_map = if (nexts.len > 0) nexts[0].bind.map else router.activeMap();
    var by_section: [n_sections]std.ArrayList(Row) = @splat(.empty);
    var section_nexts: [n_sections]std.ArrayList(Next) = @splat(.empty);
    const Other = struct { name: []const u8, nexts: std.ArrayList(Next) = .empty };
    var others: std.ArrayList(Other) = .empty;
    for (nexts) |n| {
        const name = sectionName(km, level_map, typed, n);
        if (builtinSection(name)) |s| {
            try section_nexts[@backingInt(s)].append(a, n);
            continue;
        }
        const o = for (others.items) |*o| {
            if (std.ascii.eqlIgnoreCase(o.name, name)) break o;
        } else blk: {
            try others.append(a, .{ .name = name });
            break :blk &others.items[others.items.len - 1];
        };
        try o.nexts.append(a, n);
    }

    for (&by_section, section_nexts) |*list, ns| try list.appendSlice(a, try rows(a, ns.items));
    var other_rows: std.ArrayList(std.ArrayList(Row)) = .empty;
    for (others.items) |o| {
        var list: std.ArrayList(Row) = .empty;
        try list.appendSlice(a, try rows(a, o.nexts.items));
        try other_rows.append(a, list);
    }

    // Named levels right after the typed keys with no active bind under
    // them: dimmed, in their section's column, else one named by the label.
    for (km.levels) |*l| {
        if (!std.mem.eql(u8, l.map, level_map) or
            l.seq.len != typed.len + 1 or
            !l.seq.startsWith(typed)) continue;
        const key = l.seq.keys[typed.len];
        const bound = for (nexts) |n| {
            if (n.key.eql(key)) break true;
        } else false;
        if (bound) continue;
        const row: Row = .{
            .keys = try popup_chrome.keyText(a, key),
            .label = l.label,
            .more = true,
            .dim = true,
        };
        const name = l.section orelse l.label;
        if (builtinSection(name)) |s| {
            try by_section[@backingInt(s)].append(a, row);
            continue;
        }
        const at = for (others.items, 0..) |o, i| {
            if (std.ascii.eqlIgnoreCase(o.name, name)) break i;
        } else blk: {
            try others.append(a, .{ .name = name });
            try other_rows.append(a, .empty);
            break :blk others.items.len - 1;
        };
        try other_rows.items[at].append(a, row);
    }

    var groups: std.ArrayList(Group) = .empty;
    for (std.enums.values(keys.Section), by_section) |s, list| {
        if (list.items.len > 0)
            try groups.append(a, .{ .name = try upper(a, @tagName(s)), .rows = list.items });
    }

    for (others.items, other_rows.items) |o, r| try groups.append(
        a,
        .{ .name = try upper(a, o.name), .rows = r.items },
    );

    return .{ .title = try pathTitle(a, router, km, leader), .groups = groups.items };
}

/// The path typed so far, as the menu's title and the key line show it:
/// `ctrl+b › git`. Allocates in `a` (an arena).
pub fn pathTitle(
    a: std.mem.Allocator,
    router: *const keys.Router,
    km: *const keys.Keymap,
    leader: ?keys.Chord,
) ![]const u8 {
    const client = if (leader) |l| try popup_chrome.keyText(a, l) else "venomx";
    // The leader stands for `main`: the title does not repeat it.
    var path = try router.path(a, km);
    if (path.len > 0 and std.mem.eql(u8, path[0], keys.main)) path = path[1..];
    return popup_chrome.title(a, client, path);
}

// ------------------------------------------------------------------ layout

/// Cells between columns.
pub const gap = 3;

/// One group's place, relative to the overlay's outer corner.
pub const Placed = struct {
    x: u16,
    y: u16,
    width: u16,
    /// Width of the key column; labels start one cell after it.
    key_width: u16,
};

pub const Layout = struct {
    /// Outer size, border included.
    width: u16,
    height: u16,
    groups: []Placed,
};

/// Columns of groups, top to bottom then left to right, with the fewest rows
/// that fit `max_width`; groups keep their order. A group taller than the
/// room is cut off by the caller. Allocates in `a`.
pub fn layout(
    a: std.mem.Allocator,
    groups: []const Group,
    title: []const u8,
    max_width: u16,
    max_height: u16,
) !Layout {
    const placed = try a.alloc(Placed, groups.len);
    const heights = try a.alloc(usize, groups.len);
    var tallest: usize = 1;
    for (groups, placed, heights) |g, *p, *h| {
        var kw: usize = 0;
        for (g.rows) |r| kw = @max(kw, text_width.width(r.keys));
        var w = text_width.width(try g.header(a));
        for (g.rows) |r| {
            const more: usize = if (r.more) 2 else 0;
            w = @max(w, kw + 1 + text_width.width(r.label) + more);
        }
        p.* = .{
            .x = 0,
            .y = 0,
            .width = @intCast(@min(w, std.math.maxInt(u16))),
            .key_width = @intCast(@min(kw, std.math.maxInt(u16))),
        };
        h.* = 1 + g.rows.len;
        tallest = @max(tallest, h.*);
    }

    // Border plus one cell of padding on each side.
    const room_h: usize = @max(@as(usize, max_height) -| 2, 1);
    var limit = @min(tallest, room_h);
    var width: usize = 0;
    var height: usize = 0;
    while (true) : (limit += 1) {
        width = 0;
        height = 0;
        var col_x: usize = 2;
        var col_w: usize = 0;
        var y: usize = 0;
        for (placed, heights) |*p, h| {
            if (y > 0 and y + 1 + h > limit) {
                col_x += col_w + gap;
                col_w = 0;
                y = 0;
            }
            if (y > 0) y += 1;
            p.x = @intCast(@min(col_x, std.math.maxInt(u16)));
            p.y = @intCast(@min(1 + y, std.math.maxInt(u16)));
            y += h;
            col_w = @max(col_w, p.width);
            height = @max(height, y);
        }
        width = col_x + col_w + 2;
        if (width <= max_width or limit >= room_h) break;
    }

    width = @max(width, text_width.width(title) + 6);
    return .{
        .width = @intCast(@min(width, max_width)),
        .height = @intCast(@min(height + 2, max_height)),
        .groups = placed,
    };
}

// ------------------------------------------------------------------- tests

const testing = std.testing;

test "which-key menu: columns by section, levels as one row, levels with no active bind dimmed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const scoped: []const keys.Tag = &.{.{ .key = "role", .value = "git" }};
    const desk = [_]keys.Registration{.{ .name = "desk", .binds = &.{
        .{ .map = keys.main, .keys = "g y", .label = "answer yes", .exec = &.{"desk"} },
        .{
            .map = keys.main,
            .keys = "g s",
            .label = "stop turn",
            .section = "control",
            .exec = &.{"desk"},
        },
        .{ .map = keys.main, .keys = "o c", .label = "commit", .exec = &.{"desk"}, .when = scoped },
    }, .labels = &.{
        .{ .map = keys.main, .keys = "g", .label = "git", .section = "tools" },
        .{ .map = keys.main, .keys = "o", .label = "other", .section = "tools" },
    } }};

    const all = try keys.collect(
        a,
        try @import("../testing/root.zig").harness.leaderLayers(a),
        &desk,
    );

    const settings = all.config.settings();
    // Nothing focused has the role tag: `o` has no active bind.
    const none = keys.Active{ .ctx = undefined, .f = struct {
        fn f(_: *const anyopaque, when: []const keys.Tag) bool {
            return when.len == 0;
        }
    }.f };

    var router: keys.Router = .{};
    _ = router.feed(settings, &all.keymap, none, settings.leader.?, 0);
    const m = try model(a, &router, &all.keymap, none, settings.leader);
    try testing.expectEqualStrings("ctrl+b", m.title);
    // The config names its levels with no section: a column each.
    const want = [_][]const u8{
        "MOVE",
        "PANES",
        "SYSTEM",
        "FLOATS",
        "WORKSPACES",
        "SESSIONS",
        "TOOLS",
    };

    try testing.expectEqual(want.len, m.groups.len);
    for (want, m.groups) |w, g| try testing.expectEqualStrings(w, g.name);
    try testing.expectEqualStrings("h ←", m.groups[0].rows[0].keys);
    // venomx alone names no other program's level.
    for (m.groups[0..6]) |g| for (g.rows) |r| try testing.expect(!r.dim);
    // TOOLS: `g ›` git bound, `o ›` other dimmed.
    const tools = m.groups[6];
    try testing.expect(tools.rows.len == 2);
    try testing.expectEqualStrings("g", tools.rows[0].keys);
    try testing.expect(tools.rows[0].more and !tools.rows[0].dim);
    try testing.expectEqualStrings("git", tools.rows[0].label);
    try testing.expectEqualStrings("other", tools.rows[1].label);
    try testing.expect(tools.rows[1].dim);
    const digits = for (m.groups[0].rows) |r| {
        if (std.mem.eql(u8, r.label, "workspace n")) break r;
    } else unreachable;

    try testing.expectEqualStrings("1-9", digits.keys);
    // Inside the level: by section, else the level's label.
    _ = router.feed(settings, &all.keymap, none, keys.parseChord("g").?, 0);
    const inside = try model(a, &router, &all.keymap, none, settings.leader);
    try testing.expectEqualStrings("ctrl+b › git", inside.title);
    try testing.expectEqual(@as(usize, 2), inside.groups.len);
    try testing.expectEqualStrings("GIT", inside.groups[0].name);
    try testing.expectEqualStrings("CONTROL", inside.groups[1].name);
}

test "leader overlay: layout fits the width with as few rows as it can" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = [_]Row{ .{ .keys = "a", .label = "one" }, .{ .keys = "b", .label = "two" } };
    const groups = [_]Group{
        .{ .name = "AAAAAA", .rows = &r },
        .{ .name = "BBBBBB", .rows = &r },
        .{ .name = "CCCCCC", .rows = &r },
    };
    // Wide: one row of three columns, 6 wide each.
    const wide = try layout(a, &groups, "venomx", 100, 40);
    try testing.expectEqual(@as(u16, 2 + 6 * 3 + gap * 2 + 2), wide.width);
    try testing.expectEqual(@as(u16, 3 + 2), wide.height);
    try testing.expectEqual(wide.groups[0].y, wide.groups[2].y);
    // Narrow: groups stack into fewer columns.
    const narrow = try layout(a, &groups, "venomx", 20, 40);
    try testing.expect(narrow.width <= 20);
    try testing.expectEqual(narrow.groups[0].x, narrow.groups[1].x);
}
