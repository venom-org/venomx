//! What each named screen last showed: the session, and the workspace
//! (by number) it showed in each session. The server keeps it in a small
//! state file so an attach with a known name starts where that screen
//! was, also after a restart (sessions are matched by name, since a
//! restore gives them new IDs). A change is written by `flush`, at most
//! every `min_interval_ms`, and once more when the store goes.

const std = @import("std");
const state_file = @import("../core/root.zig").state_file;
const eq = std.mem.eql;

/// At most this many names are kept; the least recently used goes first.
pub const max_names = 64;
/// At most this many sessions are remembered per name.
pub const max_sessions = 16;
/// A larger file reads as empty.
pub const max_bytes = 256 * 1024;
/// The fewest ms between two writes.
pub const min_interval_ms = 500;

/// The workspace number a screen last showed in the session named `session`.
pub const Seen = struct { session: []u8, number: u32 };

pub const Entry = struct {
    name: []u8,
    /// The session it showed last: its ID (valid while the server that
    /// wrote it runs) and its name.
    session_id: []u8,
    session: []u8,
    /// Most recent last.
    seen: std.ArrayList(Seen) = .empty,

    fn deinit(self: *Entry, a: std.mem.Allocator) void {
        a.free(self.name);
        a.free(self.session_id);
        a.free(self.session);
        for (self.seen.items) |x| a.free(x.session);
        self.seen.deinit(a);
    }

    /// The workspace number it showed in the session named `session`.
    pub fn numberIn(self: *const Entry, session: []const u8) ?u32 {
        for (self.seen.items) |x| if (eq(u8, x.session, session)) return x.number;
        return null;
    }
};

pub const Store = struct {
    /// Most recently used last.
    entries: std.ArrayList(Entry) = .empty,
    /// The state file; null keeps the memory in this process only.
    path: ?[:0]u8 = null,
    /// Changed since the last write.
    dirty: bool = false,
    /// Monotonic ms of the last write attempt.
    saved_ms: ?i64 = null,

    pub fn deinit(self: *Store, a: std.mem.Allocator) void {
        if (self.dirty) self.save(a);
        for (self.entries.items) |*e| e.deinit(a);
        self.entries.deinit(a);
        if (self.path) |x| a.free(x);
        self.* = .{};
    }

    pub fn get(self: *const Store, name: []const u8) ?*const Entry {
        for (self.entries.items) |*e| if (eq(u8, e.name, name)) return e;
        return null;
    }

    /// `name` shows workspace `number` of session `session_id` named
    /// `session`. False when that is what it already remembered.
    pub fn note(
        self: *Store,
        a: std.mem.Allocator,
        name: []const u8,
        session_id: []const u8,
        session: []const u8,
        number: u32,
    ) !bool {
        const at = for (self.entries.items, 0..) |e, i| {
            if (eq(u8, e.name, name)) break i;
        } else null;

        if (at) |i| {
            const e = &self.entries.items[i];
            const last = e.seen.items.len > 0 and
                eq(u8, e.seen.items[e.seen.items.len - 1].session, session) and
                e.seen.items[e.seen.items.len - 1].number == number;
            if (last and
                eq(u8, e.session_id, session_id) and
                eq(u8, e.session, session) and
                i + 1 == self.entries.items.len) return false;
        }

        var e: Entry = if (at) |i|
            self.entries.orderedRemove(i)
        else
            .{ .name = try a.dupe(u8, name), .session_id = &.{}, .session = &.{} };

        errdefer e.deinit(a);
        try replace(a, &e.session_id, session_id);
        try replace(a, &e.session, session);
        for (e.seen.items, 0..) |x, i| if (eq(u8, x.session, session)) {
            a.free(x.session);
            _ = e.seen.orderedRemove(i);
            break;
        };

        if (e.seen.items.len >= max_sessions) a.free(e.seen.orderedRemove(0).session);
        try e.seen.ensureUnusedCapacity(a, 1);
        e.seen.appendAssumeCapacity(.{ .session = try a.dupe(u8, session), .number = number });
        if (self.entries.items.len >= max_names) {
            var old = self.entries.orderedRemove(0);
            old.deinit(a);
        }

        try self.entries.append(a, e);
        return true;
    }

    fn replace(a: std.mem.Allocator, slot: *[]u8, value: []const u8) !void {
        if (eq(u8, slot.*, value)) return;
        const owned = try a.dupe(u8, value);
        a.free(slot.*);
        slot.* = owned;
    }

    const Wire = struct {
        screens: []const struct {
            name: []const u8,
            session_id: []const u8,
            session: []const u8,
            seen: []const struct { session: []const u8, number: u32 },
        },
    };

    pub fn encode(self: *const Store, a: std.mem.Allocator) ![]u8 {
        var out: std.Io.Writer.Allocating = .init(a);
        errdefer out.deinit();
        var jw: std.json.Stringify = .{ .writer = &out.writer };
        try jw.beginObject();
        try jw.objectField("screens");
        try jw.beginArray();
        for (self.entries.items) |e| {
            try jw.beginObject();
            try jw.objectField("name");
            try jw.write(e.name);
            try jw.objectField("session_id");
            try jw.write(e.session_id);
            try jw.objectField("session");
            try jw.write(e.session);
            try jw.objectField("seen");
            try jw.beginArray();
            for (e.seen.items) |x| try jw.write(.{ .session = x.session, .number = x.number });
            try jw.endArray();
            try jw.endObject();
        }
        try jw.endArray();
        try jw.endObject();
        try out.writer.writeByte('\n');
        return out.toOwnedSlice();
    }

    /// Adds what `bytes` holds; anything malformed adds nothing.
    pub fn decode(self: *Store, a: std.mem.Allocator, bytes: []const u8) !void {
        const parsed = std.json.parseFromSlice(
            Wire,
            a,
            bytes,
            .{ .ignore_unknown_fields = true },
        ) catch return;
        defer parsed.deinit();
        for (parsed.value.screens) |e| {
            if (e.name.len == 0 or self.get(e.name) != null) continue;
            for (e.seen) |x| _ = try self.note(a, e.name, "", x.session, x.number);
            if (e.seen.len > 0)
                _ = try self.note(
                    a,
                    e.name,
                    e.session_id,
                    e.session,
                    self.get(e.name).?.numberIn(e.session) orelse continue,
                );
        }
    }

    /// Use `<dir>/screens-<key>.json` (`dir` is the state directory) and
    /// read what it holds.
    pub fn open(self: *Store, a: std.mem.Allocator, dir: []const u8, key: []const u8) !void {
        self.path = try std.fmt.allocPrintSentinel(
            a,
            "{s}/screens-{s}.json",
            .{ dir, key[0..@min(key.len, 16)] },
            0,
        );
        const bytes = try state_file.read(a, self.path.?, max_bytes) orelse return;
        defer a.free(bytes);
        try self.decode(a, bytes);
    }

    /// Writes a change at monotonic ms `now`, unless the last write was
    /// under `min_interval_ms` ago. True when it wrote (or tried to).
    pub fn flush(self: *Store, a: std.mem.Allocator, now: i64) bool {
        if (!self.dirty) return false;
        if (self.saved_ms) |last| if (now - last < min_interval_ms) return false;
        self.saved_ms = now;
        self.save(a);
        return true;
    }

    /// Best effort: a private file, written whole then renamed. A failed
    /// write stays dirty and is tried again by the next `flush`.
    pub fn save(self: *Store, a: std.mem.Allocator) void {
        self.saveFallible(a) catch return;
        self.dirty = false;
    }

    fn saveFallible(self: *const Store, a: std.mem.Allocator) !void {
        const path = self.path orelse return;
        const body = try self.encode(a);
        defer a.free(body);
        try state_file.write(path, body);
    }
};

const testing = std.testing;

test "note remembers the session and the workspace per session, most recent last" {
    const a = testing.allocator;
    var s: Store = .{};
    defer s.deinit(a);
    try testing.expect(try s.note(a, "left", "s1", "work", 2));
    try testing.expect(!try s.note(a, "left", "s1", "work", 2));
    try testing.expect(try s.note(a, "left", "s2", "play", 1));
    try testing.expect(try s.note(a, "right", "s1", "work", 4));
    const e = s.get("left").?;
    try testing.expectEqualStrings("play", e.session);
    try testing.expectEqualStrings("s2", e.session_id);
    try testing.expectEqual(@as(?u32, 2), e.numberIn("work"));
    try testing.expectEqual(@as(?u32, 1), e.numberIn("play"));
    try testing.expectEqual(@as(?u32, null), e.numberIn("other"));
    // Back to work: work becomes the last session, with its new number.
    try testing.expect(try s.note(a, "left", "s1", "work", 3));
    try testing.expectEqualStrings("work", s.get("left").?.session);
    try testing.expectEqual(@as(?u32, 3), s.get("left").?.numberIn("work"));
    try testing.expectEqualStrings("left", s.entries.items[s.entries.items.len - 1].name);
}

test "flush writes a change at most every min_interval_ms" {
    const a = testing.allocator;
    var s: Store = .{};
    defer s.deinit(a);
    try testing.expect(!s.flush(a, 0));
    s.dirty = true;
    try testing.expect(s.flush(a, 1000));
    try testing.expect(!s.dirty);
    s.dirty = true;
    try testing.expect(!s.flush(a, 1000 + min_interval_ms - 1));
    try testing.expect(s.dirty);
    try testing.expect(s.flush(a, 1000 + min_interval_ms));
    try testing.expect(!s.dirty);
}

test "the store round-trips through its file format and drops the oldest past its bounds" {
    const a = testing.allocator;
    var s: Store = .{};
    defer s.deinit(a);
    _ = try s.note(a, "left", "s1", "work", 2);
    _ = try s.note(a, "left", "s2", "play", 5);
    _ = try s.note(a, "1", "s1", "work", 1);
    const bytes = try s.encode(a);
    defer a.free(bytes);
    var back: Store = .{};
    defer back.deinit(a);
    try back.decode(a, bytes);
    const e = back.get("left").?;
    try testing.expectEqualStrings("play", e.session);
    try testing.expectEqualStrings("s2", e.session_id);
    try testing.expectEqual(@as(?u32, 2), e.numberIn("work"));
    try testing.expectEqual(@as(?u32, 5), e.numberIn("play"));
    try testing.expectEqual(@as(?u32, 1), back.get("1").?.numberIn("work"));
    // Malformed input adds nothing.
    try back.decode(a, "{\"screens\":7}");
    try testing.expectEqual(@as(usize, 2), back.entries.items.len);

    var many: Store = .{};
    defer many.deinit(a);
    for (0..max_names + 1) |i| {
        var buf: [8]u8 = undefined;
        _ = try many.note(a, try std.fmt.bufPrint(&buf, "{d}", .{i}), "s1", "work", 1);
    }
    try testing.expectEqual(@as(usize, max_names), many.entries.items.len);
    try testing.expect(many.get("0") == null);
    for (0..max_sessions + 1) |i| {
        var buf: [8]u8 = undefined;
        _ = try many.note(a, "1", "s1", try std.fmt.bufPrint(&buf, "w{d}", .{i}), 1);
    }
    try testing.expectEqual(@as(usize, max_sessions), many.get("1").?.seen.items.len);
    try testing.expectEqual(@as(?u32, null), many.get("1").?.numberIn("w0"));
}
