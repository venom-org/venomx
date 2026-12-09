//! Event rules: the matcher shared by status rules and notification
//! rules (`notify.on`). A rule selects event types and holds a list of
//! conditions on the event's top-level fields; it is data, never code.
//! Also the template variables an event offers (`event.*`, `host`, `user`).

const std = @import("std");
const proto = @import("proto");
const template = @import("term_chrome").status.template;
const Value = std.json.Value;
const eq = std.mem.eql;

/// `eq`, `ne` and `prefix` compare text; `ge` and `lt` compare integers
/// (a field or value that is not one fails them).
pub const Op = enum { eq, ne, prefix, ge, lt };
pub const Match = struct { key: []const u8 = "", op: Op = .eq, value: []const u8 = "" };

/// A match key: a top-level data field, or the envelope's `type` and `resource`.
pub fn validKey(key: []const u8) bool {
    if (key.len == 0 or key.len > 64) return false;
    if (!(std.ascii.isLower(key[0]) or key[0] == '_')) return false;
    for (key) |ch| if (!(std.ascii.isLower(ch) or std.ascii.isDigit(ch) or ch == '_')) return false;
    return true;
}

/// Some selector of `selectors` takes `kind`.
pub fn selected(selectors: []const []const u8, kind: []const u8) bool {
    for (selectors) |x| if (proto.events.matchesType(x, kind)) return true;
    return false;
}

/// A top-level string or integer field as text; anything else is missing.
pub fn fieldText(a: std.mem.Allocator, v: Value) ?[]const u8 {
    return switch (v) {
        .string => |x| x,
        .integer => |x| std.fmt.allocPrint(a, "{d}", .{x}) catch null,
        .number_string => |x| x,
        else => null,
    };
}

/// One condition on `actual` (null: the field is missing). A missing field
/// equals no value, so `ne` holds and every other op fails.
pub fn holds(op: Op, actual: ?[]const u8, value: []const u8) bool {
    const x = actual orelse return op == .ne;
    return switch (op) {
        .eq => eq(u8, x, value),
        .ne => !eq(u8, x, value),
        .prefix => std.mem.startsWith(u8, x, value),
        .ge, .lt => {
            const l = std.fmt.parseInt(i64, x, 10) catch return false;
            const r = std.fmt.parseInt(i64, value, 10) catch return false;
            return if (op == .ge) l >= r else l < r;
        },
    };
}

/// Every condition holds. `conds` is any slice of structs with `key`,
/// `op` (an enum whose tags are a subset of `Op`) and `value`.
pub fn matches(
    conds: anytype,
    kind: []const u8,
    resource: []const u8,
    data: ?std.json.ObjectMap,
) bool {
    var buf: [32]u8 = undefined;
    for (conds) |m| {
        const actual: ?[]const u8 = if (eq(u8, m.key, "type"))
            kind
        else if (eq(u8, m.key, "resource"))
            resource
        else blk: {
            const d = data orelse break :blk null;
            const v = d.get(m.key) orelse break :blk null;
            break :blk switch (v) {
                .string => |x| x,
                .integer => |x| std.fmt.bufPrint(&buf, "{d}", .{x}) catch null,
                .number_string => |x| x,
                else => null,
            };
        };
        const op = std.meta.stringToEnum(Op, @tagName(m.op)).?;
        if (!holds(op, actual, m.value)) return false;
    }
    return true;
}

/// The template variables of one event: its envelope, its top-level
/// string and integer fields, and the server's host and user. `extra`
/// comes first.
pub fn vars(
    a: std.mem.Allocator,
    kind: []const u8,
    resource: []const u8,
    data: ?std.json.ObjectMap,
    user: []const u8,
    extra: []const template.Pair,
) ![]const template.Pair {
    var out: std.ArrayList(template.Pair) = .empty;
    try out.appendSlice(a, extra);
    try out.appendSlice(
        a,
        &.{
            .{ "event.type", kind },
            .{ "event.resource", resource },
            .{ "host", hostName() },
            .{ "user", user },
        },
    );
    if (data) |d| {
        var it = d.iterator();
        while (it.next()) |kv| if (fieldText(a, kv.value_ptr.*)) |text| try out.append(
            a,
            .{ try std.fmt.allocPrint(a, "event.{s}", .{kv.key_ptr.*}), text },
        );
    }
    return out.items;
}

/// Renders `source` with `list` and the local clock; null when it does not
/// parse, empty when it renders nothing.
pub fn render(
    a: std.mem.Allocator,
    source: []const u8,
    list: []const template.Pair,
    now_s: i64,
) !?[]const u8 {
    const l = list;
    return template.renderSource(
        a,
        source,
        .rule,
        template.pairs(&l, template.Clock.fromEpoch(now_s, utcOffset(now_s))),
    );
}

const Tm = extern struct {
    sec: c_int,
    min: c_int,
    hour: c_int,
    mday: c_int,
    mon: c_int,
    year: c_int,
    wday: c_int,
    yday: c_int,
    isdst: c_int,
    gmtoff: c_long,
    zone: ?[*:0]const u8,
};

extern "c" fn localtime_r(t: *const i64, out: *Tm) ?*Tm;

/// The C library's local UTC offset at `t`, for `clock`.
pub fn utcOffset(t: i64) i32 {
    var tm: Tm = undefined;
    if (localtime_r(&t, &tm) == null) return 0;
    return @intCast(std.math.clamp(tm.gmtoff, -86400, 86400));
}

var host_buf: [64]u8 = undefined;
var host_len: ?usize = null;

/// The short hostname of the server's host.
pub fn hostName() []const u8 {
    if (host_len == null) {
        var full: [std.posix.HOST_NAME_MAX]u8 = undefined;
        const name = std.posix.gethostname(&full) catch "";
        const short = name[0 .. std.mem.indexOfScalar(u8, name, '.') orelse name.len];
        const n = @min(short.len, host_buf.len);
        @memcpy(host_buf[0..n], short[0..n]);
        host_len = n;
    }
    return host_buf[0..host_len.?];
}

test "conditions: text ops, integer ops, missing fields" {
    try std.testing.expect(holds(.ge, "30000", "30000"));
    try std.testing.expect(!holds(.ge, "29999", "30000"));
    try std.testing.expect(holds(.lt, "-1", "0"));
    try std.testing.expect(!holds(.lt, "abc", "10"));
    try std.testing.expect(!holds(.ge, null, "0"));
    try std.testing.expect(holds(.ne, null, "0"));
    try std.testing.expect(!holds(.eq, null, ""));
    try std.testing.expect(holds(.prefix, "pane:p1", "pane:"));
}

test "matches reads the envelope and top-level fields" {
    const a = std.testing.allocator;
    const parsed = try std.json.parseFromSlice(
        Value,
        a,
        "{\"exit_code\":2,\"duration_ms\":31000,\"pane\":\"p1\"}",
        .{},
    );
    defer parsed.deinit();
    const d = parsed.value.object;
    const conds = [_]Match{
        .{ .key = "exit_code", .op = .ge, .value = "1" },
        .{ .key = "duration_ms", .op = .ge, .value = "30000" },
        .{ .key = "type", .value = "command.finished" },
    };
    try std.testing.expect(matches(&conds, "command.finished", "pane:p1", d));
    const late = [_]Match{.{ .key = "duration_ms", .op = .lt, .value = "30000" }};
    try std.testing.expect(!matches(&late, "command.finished", "pane:p1", d));
}
