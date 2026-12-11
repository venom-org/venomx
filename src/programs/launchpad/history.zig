//! The launchpad's launch history: how often and how recently each entry
//! was launched, in `$XDG_STATE_HOME/venomx/launchpad-history` (else
//! `~/.local/state/venomx/launchpad-history`). The launchpad owns it, not the
//! server. One line per entry: `<last unix seconds> <count> <id>`; a
//! malformed line is skipped, a missing or unreadable file is empty. A
//! history kept under the program's earlier name is taken over once.

const std = @import("std");
const state_file = @import("../../core/root.zig").state_file;

pub const Record = struct { id: []const u8, count: u32, last: i64 };

/// The largest file read; a bigger one reads as empty.
const max_bytes = 1 << 20;

pub const History = struct {
    /// Most recent first after `trim`; ids are owned.
    records: std.ArrayList(Record) = .empty,

    pub fn deinit(self: *History, a: std.mem.Allocator) void {
        for (self.records.items) |r| a.free(r.id);
        self.records.deinit(a);
    }

    pub fn parse(a: std.mem.Allocator, text: []const u8) !History {
        var h: History = .{};
        errdefer h.deinit(a);
        var lines = std.mem.splitScalar(u8, text, '\n');
        while (lines.next()) |line| {
            var parts = std.mem.splitScalar(u8, line, ' ');
            const last = std.fmt.parseInt(i64, parts.next() orelse continue, 10) catch continue;
            const count = std.fmt.parseInt(u32, parts.next() orelse continue, 10) catch continue;
            const id = parts.rest();
            if (id.len == 0 or count == 0 or h.find(id) != null) continue;
            try h.records.ensureUnusedCapacity(a, 1);
            h.records.appendAssumeCapacity(
                .{ .id = try a.dupe(u8, id), .count = count, .last = last },
            );
        }
        return h;
    }

    pub fn write(self: History, w: *std.Io.Writer) !void {
        for (self.records.items) |r| try w.print("{d} {d} {s}\n", .{ r.last, r.count, r.id });
    }

    pub fn find(self: History, id: []const u8) ?*Record {
        for (self.records.items) |*r| if (std.mem.eql(u8, r.id, id)) return r;
        return null;
    }

    /// One more launch of `id`, at `now`.
    pub fn record(self: *History, a: std.mem.Allocator, id: []const u8, now: i64) !void {
        if (self.find(id)) |r| {
            r.count +|= 1;
            r.last = now;
            return;
        }
        try self.records.ensureUnusedCapacity(a, 1);
        self.records.appendAssumeCapacity(.{ .id = try a.dupe(u8, id), .count = 1, .last = now });
    }

    /// Drops `id`; false when it had no record.
    pub fn forget(self: *History, a: std.mem.Allocator, id: []const u8) bool {
        for (self.records.items, 0..) |r, i| if (std.mem.eql(u8, r.id, id)) {
            a.free(r.id);
            _ = self.records.orderedRemove(i);
            return true;
        };
        return false;
    }

    /// Most recent first, at most `max` records.
    pub fn trim(self: *History, a: std.mem.Allocator, max: usize) void {
        std.sort.insertion(Record, self.records.items, {}, struct {
            fn newer(_: void, x: Record, y: Record) bool {
                return x.last > y.last;
            }
        }.newer);
        if (self.records.items.len <= max) return;
        for (self.records.items[max..]) |r| a.free(r.id);
        self.records.shrinkRetainingCapacity(max);
    }

    /// How much `id` is used: launches weighted by how recent the last
    /// one is; 0 when never launched.
    pub fn frecency(self: History, id: []const u8, now: i64) u32 {
        const r = self.find(id) orelse return 0;
        const age = now - r.last;
        const weight: u32 = if (age < std.time.s_per_hour)
            16
        else if (age < std.time.s_per_day)
            8
        else if (age < std.time.s_per_week)
            4
        else if (age < 30 * std.time.s_per_day)
            2
        else
            1;
        return @min(r.count, 1000) * weight;
    }
};

/// The history file's name, and the one it had when the program was
/// called the launcher.
const file_name = "launchpad-history";
const old_file_name = "launcher-history";

/// The history file's path; null without an absolute XDG_STATE_HOME or HOME.
pub fn path(a: std.mem.Allocator, environ: std.process.Environ) !?[]u8 {
    return state_file.path(a, environ, file_name);
}

/// Renames the old history file to `file` when `file` is missing and the
/// old one is there; anything else leaves both as they are.
fn takeOver(a: std.mem.Allocator, environ: std.process.Environ, file: []const u8) !void {
    const new_z = try a.dupeSentinel(u8, file, 0);
    defer a.free(new_z);
    const nofollow = std.c.AT.SYMLINK_NOFOLLOW;
    if (std.c.faccessat(std.c.AT.FDCWD, new_z, std.c.F_OK, nofollow) == 0) return;
    const old = (try state_file.path(a, environ, old_file_name)) orelse return;
    defer a.free(old);
    const old_z = try a.dupeSentinel(u8, old, 0);
    defer a.free(old_z);
    _ = std.c.rename(old_z, new_z);
}

/// The saved history; empty when there is none or it cannot be read.
pub fn load(a: std.mem.Allocator, environ: std.process.Environ) !History {
    const file = (try path(a, environ)) orelse return .{};
    defer a.free(file);
    try takeOver(a, environ, file);
    const text = try state_file.read(a, file, max_bytes) orelse return .{};
    defer a.free(text);
    return History.parse(a, text);
}

/// Writes the history whole, private, then renames it into place.
pub fn save(a: std.mem.Allocator, environ: std.process.Environ, h: History) !void {
    const file = (try path(a, environ)) orelse return error.NoStateDir;
    defer a.free(file);
    var body: std.Io.Writer.Allocating = .init(a);
    defer body.deinit();
    try h.write(&body.writer);
    try state_file.write(file, body.written());
}

const testing = std.testing;

test "a history round-trips through its text, skipping bad lines" {
    const a = testing.allocator;
    var h: History = .{};
    defer h.deinit(a);
    try h.record(a, "lazygit", 100);
    try h.record(a, "api logs", 200);
    try h.record(a, "lazygit", 300);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    try h.write(&out.writer);
    try out.writer.writeAll("garbage\n12 x id\n5 0 zero\n");
    var back = try History.parse(a, out.written());
    defer back.deinit(a);
    try testing.expectEqual(@as(usize, 2), back.records.items.len);
    try testing.expectEqual(@as(u32, 2), back.find("lazygit").?.count);
    try testing.expectEqual(@as(i64, 300), back.find("lazygit").?.last);
    try testing.expectEqualStrings("api logs", back.find("api logs").?.id);
}

test "trim keeps the most recent; forget drops one" {
    const a = testing.allocator;
    var h: History = .{};
    defer h.deinit(a);
    try h.record(a, "old", 1);
    try h.record(a, "new", 3);
    try h.record(a, "mid", 2);
    h.trim(a, 2);
    try testing.expectEqual(@as(usize, 2), h.records.items.len);
    try testing.expectEqualStrings("new", h.records.items[0].id);
    try testing.expect(h.find("old") == null);
    try testing.expect(h.forget(a, "mid"));
    try testing.expect(!h.forget(a, "mid"));
}

test "frecency weighs recent launches above old ones" {
    const a = testing.allocator;
    var h: History = .{};
    defer h.deinit(a);
    const now: i64 = 100 * std.time.s_per_day;
    try h.record(a, "today", now - 60);
    for (0..3) |_| try h.record(a, "lastmonth", now - 40 * std.time.s_per_day);
    try testing.expect(h.frecency("today", now) > h.frecency("lastmonth", now));
    try testing.expectEqual(@as(u32, 0), h.frecency("never", now));
}

test "load takes over the old history file once, and never over a new one" {
    const a = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", a);
    defer a.free(base);
    const state_var = try std.fmt.allocPrintSentinel(a, "XDG_STATE_HOME={s}", .{base}, 0);
    defer a.free(state_var);
    const env = [_:null]?[*:0]const u8{state_var};
    const environ: std.process.Environ = .{ .block = .{ .slice = &env } };
    try tmp.dir.createDirPath(testing.io, "venomx");
    const old = "venomx/" ++ old_file_name;

    // Only the old file: it becomes the new one.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = old, .data = "5 2 htop\n" });
    var h = try load(a, environ);
    defer h.deinit(a);
    try testing.expectEqual(@as(u32, 2), h.find("htop").?.count);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, old, .{}));

    // Both: the new one wins and the old one stays where it is.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = old, .data = "9 7 vim\n" });
    var again = try load(a, environ);
    defer again.deinit(a);
    try testing.expect(again.find("vim") == null);
    try testing.expectEqual(@as(u32, 2), again.find("htop").?.count);
    try tmp.dir.access(testing.io, old, .{});
}
