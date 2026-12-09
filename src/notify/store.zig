//! The notification history on disk, so that it, the read marks, the
//! dismissals and the id sequence outlive the daemon:
//! `<state>/venomx/notify/<socket key>.json`, one file per server socket,
//! private (0700 directories, a 0600 file). It is written whole to a
//! temporary file and renamed over the old one, at most every
//! `min_interval_ms` and once more when the server stops. A file that is
//! missing, unreadable or malformed reads as an empty history; entries that
//! do not check out are skipped.

const std = @import("std");
const omitNull = @import("proto").json.omitNull;
const g = @import("proto").grants;
const notify = @import("notify.zig");
const validText = @import("../server/root.zig").tags.validText;
const Notification = notify.Notification;

/// A larger file is not read.
pub const max_bytes = 8 << 20;
/// The fewest ms between two writes.
pub const min_interval_ms = 500;
const format_version = 1;

/// `<dir>/notify/<key>.json`, `dir` being the state directory. Caller frees.
pub fn path(a: std.mem.Allocator, dir: []const u8, key: []const u8) ![]u8 {
    const name = try std.fmt.allocPrint(a, "{s}.json", .{key});
    defer a.free(name);
    return std.fs.path.join(a, &.{ dir, "notify", name });
}

/// One kept notification as the file holds it.
const Entry = struct {
    id: []const u8,
    app: []const u8,
    source_pane: ?[]const u8 = null,
    principal: []const u8,
    namespace: []const u8,
    origin: notify.Origin,
    subject: ?[]const u8 = null,
    summary: []const u8,
    body: []const u8 = "",
    urgency: notify.Urgency,
    style: @import("../core/root.zig").notification.Style,
    ttl_ms: u64,
    tag: []const u8 = "",
    count: u32 = 1,
    read: bool = false,
    closed: ?notify.Reason = null,
    toast: bool = true,
    muted: bool = false,
    posted_at_ms: i64,
};

const File = struct {
    version: u32,
    /// The next id's number.
    next: u64,
    /// Do-not-disturb, and when it ends by itself (wall-clock ms).
    dnd: bool = false,
    dnd_until_ms: ?i64 = null,
    /// Oldest first.
    notifications: []const Entry,
};

/// The history as the file holds it. Caller frees.
pub fn encode(a: std.mem.Allocator, st: *const notify.State) ![]u8 {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const entries = try arena.allocator().alloc(Entry, st.list.items.len);
    for (st.list.items, entries) |n, *e| e.* = .{
        .id = n.id,
        .app = n.app,
        .source_pane = n.source_pane,
        .principal = n.principal_name,
        .namespace = n.namespace,
        .origin = n.origin,
        .subject = n.subject,
        .summary = n.summary,
        .body = n.body,
        .urgency = n.urgency,
        .style = n.style,
        .ttl_ms = n.ttl_ms,
        .tag = n.tag,
        .count = n.count,
        .read = n.read,
        .closed = n.closed,
        .toast = n.toast,
        .muted = n.muted,
        .posted_at_ms = n.posted_at_ms,
    };

    return omitNull(a, File{
        .version = format_version,
        .next = st.next,
        .dnd = st.dnd,
        .dnd_until_ms = st.dnd_until_ms,
        .notifications = entries,
    });
}

/// The number of an id `n<digits>`.
fn idNumber(id: []const u8) ?u64 {
    if (id.len < 2 or id[0] != 'n') return null;
    for (id[1..]) |ch| if (!std.ascii.isDigit(ch)) return null;
    return std.fmt.parseInt(u64, id[1..], 10) catch null;
}

fn valid(e: Entry) bool {
    return idNumber(e.id) != null and
        validText(e.app, 1, 128) and
        validText(e.namespace, 1, 128) and
        validText(e.principal, 1, 24) and
        validText(e.summary, 1, notify.max_summary) and
        e.body.len <= notify.max_body and
        e.tag.len <= notify.max_tag and
        (e.source_pane == null or validText(e.source_pane.?, 1, 128)) and
        (e.subject == null or validText(e.subject.?, 1, 128)) and
        e.count > 0;
}

/// Fills the empty `st` from `bytes`, keeping at most `history` (the
/// newest). `mono_ms` and `wall_ms` are now on each clock: a notification's
/// TTL runs on from its wall-clock post time. The poster of a kept
/// notification is gone after a restart, unless it was the owner.
pub fn decode(
    a: std.mem.Allocator,
    st: *notify.State,
    bytes: []const u8,
    history: usize,
    mono_ms: i64,
    wall_ms: i64,
) !void {
    std.debug.assert(st.list.items.len == 0);
    const parsed = std.json.parseFromSlice(
        File,
        a,
        bytes,
        .{ .ignore_unknown_fields = true },
    ) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return,
    };

    defer parsed.deinit();
    const file = parsed.value;
    if (file.version != format_version) return;
    var next = file.next;
    const all = file.notifications;
    const from = all.len -| history;
    errdefer {
        for (st.list.items) |n| n.destroy(a);
        st.list.clearRetainingCapacity();
    }

    try st.list.ensureTotalCapacity(a, all.len - from);
    for (all[from..]) |e| {
        if (!valid(e) or st.find(e.id) != null) continue;
        next = @max(next, idNumber(e.id).? +| 1);
        st.list.appendAssumeCapacity(
            try restore(a, e, mono_ms - @max(0, wall_ms - e.posted_at_ms)),
        );
    }

    st.next = next;
    st.dnd = file.dnd;
    st.dnd_until_ms = file.dnd_until_ms;
}

fn restore(a: std.mem.Allocator, e: Entry, posted: i64) !*Notification {
    const n = try a.create(Notification);
    errdefer a.destroy(n);
    const id = try a.dupe(u8, e.id);
    errdefer a.free(id);
    const app = try a.dupe(u8, e.app);
    errdefer a.free(app);
    const source_pane: ?[]const u8 = if (e.source_pane) |x| try a.dupe(u8, x) else null;
    errdefer if (source_pane) |x| a.free(x);
    const principal_name = try a.dupe(u8, e.principal);
    errdefer a.free(principal_name);
    const namespace = try a.dupe(u8, e.namespace);
    errdefer a.free(namespace);
    const subject: ?[]const u8 = if (e.subject) |x| try a.dupe(u8, x) else null;
    errdefer if (subject) |x| a.free(x);
    const summary = try a.dupe(u8, e.summary);
    errdefer a.free(summary);
    const body = try a.dupe(u8, e.body);
    errdefer a.free(body);
    const tag = try a.dupe(u8, e.tag);
    n.* = .{
        .id = id,
        .app = app,
        .source_pane = source_pane,
        .principal = if (std.mem.eql(u8, e.principal, "owner")) g.owner else notify.gone_principal,
        .principal_name = principal_name,
        .namespace = namespace,
        .origin = e.origin,
        .subject = subject,
        .summary = summary,
        .body = body,
        .urgency = e.urgency,
        .style = e.style,
        .ttl_ms = e.ttl_ms,
        .tag = tag,
        .count = e.count,
        .read = e.read,
        .closed = e.closed,
        .toast = e.toast,
        .muted = e.muted,
        .posted = posted,
        .posted_at_ms = e.posted_at_ms,
    };

    return n;
}

const testing = std.testing;

test "the history, read marks, closes and the id sequence round-trip" {
    const a = testing.allocator;
    var st: notify.State = .{};
    defer st.deinit(a);
    try st.list.append(
        a,
        try restore(
            a,
            .{
                .id = "n3",
                .app = "cargo",
                .principal = "g4",
                .namespace = "ns",
                .origin = .verb,
                .summary = "built",
                .urgency = .normal,
                .style = .accent,
                .ttl_ms = 0,
                .read = true,
                .posted_at_ms = 1000,
            },
            0,
        ),
    );
    try st.list.append(
        a,
        try restore(
            a,
            .{
                .id = "n5",
                .app = "venomx",
                .principal = "owner",
                .namespace = "venomx",
                .origin = .verb,
                .subject = "p1",
                .summary = "done",
                .body = "a\nb",
                .urgency = .critical,
                .style = .@"error",
                .ttl_ms = 8000,
                .tag = "t",
                .count = 2,
                .closed = .dismissed,
                .toast = false,
                .muted = true,
                .posted_at_ms = 2000,
            },
            0,
        ),
    );
    st.next = 6;
    st.dnd = true;
    st.dnd_until_ms = 99;
    const bytes = try encode(a, &st);
    defer a.free(bytes);

    var back: notify.State = .{};
    defer back.deinit(a);
    try decode(a, &back, bytes, 256, 50_000, 10_000);
    try testing.expectEqual(@as(u64, 6), back.next);
    try testing.expectEqual(@as(usize, 2), back.list.items.len);
    const x = back.list.items[0];
    try testing.expect(x.read and x.closed == null);
    try testing.expectEqual(notify.gone_principal, x.principal);
    // Posted 9 s ago by the wall clock.
    try testing.expectEqual(@as(i64, 41_000), x.posted);
    const y = back.list.items[1];
    try testing.expectEqual(g.owner, y.principal);
    try testing.expectEqual(notify.Reason.dismissed, y.closed.?);
    try testing.expectEqualStrings("a\nb", y.body);
    try testing.expectEqualStrings("p1", y.subject.?);
    try testing.expectEqual(@as(u32, 2), y.count);
    try testing.expect(!y.toast and y.muted and x.toast and !x.muted);
    try testing.expect(back.dnd);
    try testing.expectEqual(@as(?i64, 99), back.dnd_until_ms);

    // Only the newest fit; the sequence never goes back.
    var one: notify.State = .{};
    defer one.deinit(a);
    try decode(a, &one, bytes, 1, 0, 0);
    try testing.expectEqual(@as(usize, 1), one.list.items.len);
    try testing.expectEqualStrings("n5", one.list.items[0].id);
    try testing.expectEqual(@as(u64, 6), one.next);
}

test "a malformed file is an empty history" {
    var st: notify.State = .{};
    defer st.deinit(testing.allocator);
    try decode(testing.allocator, &st, "{not json", 256, 0, 0);
    try decode(
        testing.allocator,
        &st,
        "{\"version\":1,\"next\":2,\"notifications\":[{\"id\":\"x\"}]}",
        256,
        0,
        0,
    );
    try testing.expectEqual(@as(usize, 0), st.list.items.len);
}
