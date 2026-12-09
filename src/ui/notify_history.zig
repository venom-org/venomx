//! What screens and the notification centre read from a `notify.list`
//! reply with `history=true`: whether a notification is unread, the bar's
//! counts (`venomx.notify`), and a repeat count on its text. Pure.

const std = @import("std");
const json = @import("proto").json;
const Value = std.json.Value;

/// `text` with `count` marked at the end of its first line (`… ×3`), for
/// a notification that repeats; a copy of `text` when `count` is 1 or less.
/// Caller frees.
pub fn withCount(a: std.mem.Allocator, text: []const u8, count: i64) ![]u8 {
    if (count <= 1) return a.dupe(u8, text);
    const end = std.mem.indexOfScalar(u8, text, '\n') orelse text.len;
    return std.fmt.allocPrint(a, "{s} ×{d}{s}", .{ text[0..end], count, text[end..] });
}

/// Not read, not muted, and open or closed only because its time ran out:
/// one the person has not dealt with yet.
pub fn unread(v: Value) bool {
    if (json.flag(v, "read") or json.flag(v, "muted")) return false;
    const closed = filled(v, "closed") orelse return true;
    return std.mem.eql(u8, closed, "expired");
}

/// A string member of a notification; null when absent or empty.
pub fn filled(v: ?Value, key: []const u8) ?[]const u8 {
    const s = json.str(v, key) orelse return null;
    return if (s.len > 0) s else null;
}

/// A notification's level, least to worst: what its glyph shows.
pub const Level = enum(u8) {
    none,
    ok,
    info,
    warn,
    err,

    /// `●` ok, `◆` info, `▲` warn, `✕` error; empty for none.
    pub fn glyph(self: Level) []const u8 {
        return switch (self) {
            .none => "",
            .ok => "●",
            .info => "◆",
            .warn => "▲",
            .err => "✕",
        };
    }

    /// The status style of its colour.
    pub fn style(self: Level) []const u8 {
        return switch (self) {
            .none => "",
            .ok => "ok",
            .info => "info",
            .warn => "warn",
            .err => "danger",
        };
    }

    /// A critical one is an error whatever its style; else by its style
    /// (`accent` is info).
    pub fn of(critical: bool, style_name: []const u8) Level {
        if (critical) return .err;
        if (std.mem.eql(u8, style_name, "error")) return .err;
        if (std.mem.eql(u8, style_name, "warn")) return .warn;
        if (std.mem.eql(u8, style_name, "ok")) return .ok;
        return .info;
    }

    pub fn worse(self: Level, other: Level) Level {
        return if (@backingInt(other) > @backingInt(self)) other else self;
    }
};

/// The bar's counts: unread notifications, and the worst level among them.
pub const Counts = struct { unread: u32 = 0, worst: Level = .none };

/// The counts of `ok` (a `notify.list` result with `history=true`).
pub fn counts(ok: Value) Counts {
    var out: Counts = .{};
    const list = if (ok == .object)
        ok.object.get("notifications") orelse return out
    else
        return out;
    if (list != .array) return out;
    for (list.array.items) |item| {
        if (item != .object or !unread(item)) continue;
        out.unread += 1;
        const critical = std.mem.eql(u8, filled(item, "urgency") orelse "", "critical");
        out.worst = out.worst.worse(
            Level.of(critical, filled(item, "style") orelse "accent"),
        );
    }
    return out;
}

/// The bar's `venomx.notify` text: the worst glyph and the unread count
/// (`✕ 3`), `◌ dnd 3` while do-not-disturb is on (`◌ dnd` at zero), and
/// empty when all is read with it off.
pub fn countText(buf: []u8, c: Counts, dnd: bool) []const u8 {
    if (dnd) {
        if (c.unread == 0) return "◌ dnd";
        return std.fmt.bufPrint(buf, "◌ dnd {d}", .{c.unread}) catch "";
    }
    if (c.unread == 0) return "";
    return std.fmt.bufPrint(buf, "{s} {d}", .{ c.worst.glyph(), c.unread }) catch "";
}

/// The style of `countText`: muted while do-not-disturb is on, else the
/// worst level's colour.
pub fn countStyle(c: Counts, dnd: bool) []const u8 {
    return if (dnd) "muted" else c.worst.style();
}

const testing = std.testing;

test "the bar shows the worst glyph and the unread count, nothing at zero" {
    const reply =
        \\{"notifications":[
        \\{"id":"n0","summary":"a","urgency":"low","read":false,"closed":"expired"},
        \\{"id":"n1","summary":"b","urgency":"normal","style":"warn","read":false},
        \\{"id":"n2","summary":"c","urgency":"critical","read":true},
        \\{"id":"n3","summary":"d","urgency":"normal","read":false,"closed":"dismissed"},
        \\{"id":"n4","summary":"e","urgency":"normal","read":false,"closed":"withdrawn"}]}
    ;
    var parsed = try std.json.parseFromSlice(Value, testing.allocator, reply, .{});
    defer parsed.deinit();
    const c = counts(parsed.value);
    try testing.expectEqual(Counts{ .unread = 2, .worst = .warn }, c);
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings("▲ 2", countText(&buf, c, false));
    try testing.expectEqualStrings("warn", countStyle(c, false));
    // A critical one is an error, whatever its style.
    try testing.expectEqualStrings(
        "✕ 3",
        countText(&buf, .{ .unread = 3, .worst = Level.of(true, "ok") }, false),
    );
    try testing.expectEqualStrings("◆ 3", countText(&buf, .{ .unread = 3, .worst = .info }, false));
    try testing.expectEqualStrings("", countText(&buf, .{}, false));
    // Do-not-disturb: a muted mark, shown even at zero.
    try testing.expectEqualStrings("◌ dnd 2", countText(&buf, c, true));
    try testing.expectEqualStrings("◌ dnd", countText(&buf, .{}, true));
    try testing.expectEqualStrings("muted", countStyle(c, true));
}

test "a repeat count marks the first line" {
    const one = try withCount(testing.allocator, "denied\nmore", 1);
    defer testing.allocator.free(one);
    try testing.expectEqualStrings("denied\nmore", one);
    const three = try withCount(testing.allocator, "denied\nmore", 3);
    defer testing.allocator.free(three);
    try testing.expectEqualStrings("denied ×3\nmore", three);
    const flat = try withCount(testing.allocator, "x", 2);
    defer testing.allocator.free(flat);
    try testing.expectEqualStrings("x ×2", flat);
}
