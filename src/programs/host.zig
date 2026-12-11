//! The bottom layer the built-in programs (the launchpad, the notification
//! centre, settings) share: blocking requests on their server connection,
//! the event subscription and its pump, the idle wait on the terminal and
//! the server together, the session's signal theme, and the key hints and
//! tags a program sets on its own pane. Each program keeps its own loop:
//! they differ exactly where a shared hook would go. `request` and the
//! reply accessors also serve the client-side commands with no program
//! (the screen's setup calls, the tmux shim).
//!
//! How a program follows its session's signal: it subscribes to the events
//! that can change it, `theme.changed` (the theme or the `theme.signal`
//! key) and `session.tags_changed` (a session's `signal` tag), and reads
//! `theme.get` again after one.

const std = @import("std");
const proto = @import("proto");
const term = @import("venom-term");
const surface_rows = @import("../ui/root.zig").surface_rows;
const Value = std.json.Value;

/// The events after which a program reads its signal again.
pub const signal_events = [_][]const u8{ "theme.changed", "session.tags_changed" };

/// The longest idle wait, in ms: keys and server messages wake a program at
/// once; this wakes it now and then with neither (the centre's ages move on).
const wake_ms = 1000;

/// A blocking request on a ready client: the reply object (`ok` or
/// `error`), copied into `a`. What else comes meanwhile is dropped.
pub fn request(
    a: std.mem.Allocator,
    client: *proto.Client,
    id: i64,
    verb: []const u8,
    params: anytype,
    stopped: ?*const std.atomic.Value(bool),
) !Value {
    var reply = try client.call(id, verb, params, .{ .stopped = stopped });
    defer reply.deinit();
    return dupe(a, reply.parsed.value);
}

/// A reply's error code: null for an `ok` reply, "internal" when its error
/// names none.
pub fn errorCode(v: Value) ?[]const u8 {
    const e = proto.json.get(v, "error") orelse return null;
    return proto.json.str(e, "code") orelse "internal";
}

/// A reply's `ok` value; null for an error.
pub fn okValue(v: Value) ?Value {
    return v.object.get("ok");
}

/// One key a program names on the key line (`keys.hint`).
pub const Hint = struct { key: []const u8, label: []const u8 };

/// A program's connection: requests with fresh ids, and the events that
/// come during one or while the program waits.
pub const Call = struct {
    client: *proto.Client,
    stopped: *const std.atomic.Value(bool),
    next_id: i64 = 1,
    /// A signal event came: `signalTheme` reads the signal again and
    /// clears it.
    signal: bool = false,
    /// Gets every other event's `item`, valid only during the call.
    on_event: ?*const fn (*Call, Value) void = null,

    /// A blocking request; the reply is copied into `a`.
    pub fn request(self: *Call, a: std.mem.Allocator, verb: []const u8, params: anytype) !Value {
        var reply = try self.client.call(self.take(), verb, params, self.wait());
        defer reply.deinit();
        return dupe(a, reply.parsed.value);
    }

    /// A blocking request whose reply is not read: a refusal is ignored.
    fn send(self: *Call, verb: []const u8, params: anytype) !void {
        var reply = try self.client.call(self.take(), verb, params, self.wait());
        reply.deinit();
    }

    fn wait(self: *Call) proto.Client.Wait {
        return .{ .stopped = self.stopped, .other = .init(self) };
    }

    fn take(self: *Call) i64 {
        const id = self.next_id;
        self.next_id += 1;
        return id;
    }

    /// Follows `types` and the signal's events. Before the first read, so
    /// a change between the read and the subscription is not missed.
    pub fn subscribe(self: *Call, comptime types: []const []const u8) !void {
        try self.client.request(self.take(), "events", .{ .types = types ++ signal_events });
    }

    /// For `proto.Client.call`: a message that is not the answer.
    pub fn other(self: *Call, response: *const proto.Response, _: []const u8) anyerror!void {
        if (response.body == .item) self.noteEvent(response.body.item);
    }

    fn noteEvent(self: *Call, item: Value) void {
        const kind = proto.json.str(item, "type") orelse "";
        for (signal_events) |x| if (std.mem.eql(u8, kind, x)) {
            self.signal = true;
            return;
        };
        if (self.on_event) |f| f(self, item);
    }

    /// Takes what the server sent without waiting, the messages the client
    /// already holds included; true when anything came.
    pub fn pump(self: *Call) !bool {
        var any = false;
        while (try self.client.receive(0)) |msg| {
            any = true;
            if (msg != .ndjson) continue;
            const gpa = self.client.connection.gpa;
            var r = proto.Response.parse(gpa, msg.ndjson) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => continue,
            };
            defer r.deinit();
            if (r.body == .item) self.noteEvent(r.body.item);
        }
        return any;
    }

    /// The next terminal event, keys already read first. Null once server
    /// messages were taken (their events noted) or after an idle wake: the
    /// program redraws what they changed and asks again.
    pub fn next(self: *Call, host: *term.Host) !?term.Host.Event {
        if (try host.next(0)) |event| return event;
        if (try self.pump()) return null;
        const event = try host.nextWith(wake_ms, &.{self.client.connection.fd}) orelse return null;
        if (event != .ready) return event;
        _ = try self.pump();
        return null;
    }

    /// The theme with the signal of the session the program's pane `own`
    /// is in, so its marks match the screen's chrome; the default theme
    /// when the server does not say. Clears `signal`.
    pub fn signalTheme(
        self: *Call,
        gpa: std.mem.Allocator,
        own: ?[]const u8,
    ) !term.widgets.Theme {
        self.signal = false;
        var arena = std.heap.ArenaAllocator.init(gpa);
        defer arena.deinit();
        const a = arena.allocator();
        var v = if (own) |id|
            try self.request(a, "theme.get", .{ .from_pane = id })
        else
            try self.request(a, "theme.get", .{});
        if (own != null and okValue(v) == null) v = try self.request(a, "theme.get", .{});
        return surface_rows.signalThemeOf(okValue(v));
    }

    /// Names `hints` on `pane`'s key line; with `capture` a popup asks for
    /// the next key even when the screen binds it. A refusal is ignored:
    /// the program works without.
    pub fn hint(self: *Call, pane: []const u8, hints: []const Hint, capture: bool) !void {
        try self.send("keys.hint", .{ .pane = pane, .hints = hints, .capture = capture });
    }

    /// Sets the tag `key` on `pane` to `value`, or unsets it when null. A
    /// refusal is ignored.
    pub fn tag(self: *Call, pane: []const u8, key: []const u8, value: ?[]const u8) !void {
        const Tag = struct { key: []const u8, value: []const u8 };
        const set = &[_]Tag{.{ .key = key, .value = value orelse "" }};
        if (value != null)
            try self.send("pane.tag", .{ .pane = pane, .set = set })
        else
            try self.send("pane.tag", .{ .pane = pane, .unset = &[_][]const u8{key} });
    }
};

/// A deep copy of `v` in `a`.
fn dupe(a: std.mem.Allocator, v: Value) !Value {
    switch (v) {
        .string => |s| return .{ .string = try a.dupe(u8, s) },
        .number_string => |s| return .{ .number_string = try a.dupe(u8, s) },
        .array => |xs| {
            var out = try std.json.Array.initCapacity(a, xs.items.len);
            for (xs.items) |x| out.appendAssumeCapacity(try dupe(a, x));
            return .{ .array = out };
        },
        .object => |o| {
            var out: std.json.ObjectMap = .empty;
            try out.ensureTotalCapacity(a, o.count());
            var it = o.iterator();
            while (it.next()) |e| out.putAssumeCapacityNoClobber(
                try a.dupe(u8, e.key_ptr.*),
                try dupe(a, e.value_ptr.*),
            );
            return .{ .object = out };
        },
        else => return v,
    }
}

test "a signal event sets signal; another goes to the program" {
    const t = std.testing;
    const Seen = struct {
        var kind: ?[]const u8 = null;
        fn note(_: *Call, item: Value) void {
            kind = proto.json.str(item, "type");
        }
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var call: Call = .{ .client = undefined, .stopped = undefined, .on_event = Seen.note };
    call.noteEvent(try std.json.parseFromSliceLeaky(Value, a, "{\"type\":\"notify.posted\"}", .{}));
    try t.expect(!call.signal);
    try t.expectEqualStrings("notify.posted", Seen.kind.?);
    call.noteEvent(try std.json.parseFromSliceLeaky(Value, a, "{\"type\":\"theme.changed\"}", .{}));
    try t.expect(call.signal);
}
