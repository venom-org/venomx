//! Status segment and notification cases: segments on every screen and
//! their limits, scope and namespaces; posting, toasting, closing and
//! evicting notifications, and the posts a pane or a restore makes. A real
//! `Product` and dispatcher run in process; every screen is an `attach` App
//! fed the daemon's own event log. The harness is `testing/harness.zig`.

const std = @import("std");
const proto = @import("proto");
const g = proto.grants;
const attention = @import("attention.zig");
const segments = @import("../status/root.zig").segments;
const notify = @import("../notify/root.zig").notify;
const restore_notice = @import("../notify/root.zig").restore_notice;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Value = std.json.Value;

const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const topology = harness.topology;

/// venom's three segments (agents, a long left log, a daemon-bound mode) on
/// the topology, with a 160-column and an 80-column screen that have seen
/// them. Set up in place: the server knows venom's connection by address.
const SegmentScene = struct {
    d: *Daemon,
    conn: proto.Connection,
    wide: Screen,
    narrow: Screen,

    fn init(self: *SegmentScene) !void {
        const d = try Daemon.create();
        errdefer d.destroy();
        try topology(d);
        const venom = try d.principal(
            &.{ .{ .right = .write, .scope = "server:root" }, .{ .right = .read, .scope = "*" } },
            "venom",
        );

        self.conn = d.connection(venom);
        errdefer self.conn.deinit();
        const conn = &self.conn;
        try d.ok(
            conn,
            "status.set",
            "{\"id\":\"venom.agents\",\"text\":\"2 running · 1 waiting\",\"priority\":50," ++
                "\"style\":\"warn\"}",
        );

        try d.ok(
            conn,
            "status.set",
            "{\"id\":\"venom.log\",\"text\":\"thread-7: running tests in packages/core, 412 of " ++
                "980 done\",\"priority\":20,\"side\":\"left\"}",
        );

        // A daemon-bound segment outlives the connection.
        try d.ok(
            conn,
            "status.set",
            "{\"id\":\"venom.mode\",\"text\":\"host\",\"priority\":40,\"bind\":\"daemon\"}",
        );

        self.wide = try Screen.init(160, 10);
        errdefer self.wide.deinit();
        self.narrow = try Screen.init(80, 10);
        errdefer self.narrow.deinit();
        try self.wide.sync(d);
        try self.narrow.sync(d);
        self.d = d;
    }

    fn deinit(self: *SegmentScene) void {
        self.narrow.deinit();
        self.wide.deinit();
        self.conn.deinit();
        self.d.destroy();
    }
};

test "a segment shows on both screens and is truncated by priority at 80 columns" {
    var scene: SegmentScene = undefined;
    try scene.init();
    defer scene.deinit();
    const w = try scene.wide.status();
    defer a.free(w);
    const n = try scene.narrow.status();
    defer a.free(n);
    // Both show it.
    try expect(std.mem.indexOf(u8, w, "2 running · 1 waiting") != null);
    try expect(std.mem.indexOf(u8, n, "2 running · 1 waiting") != null);
    // 160 columns fit everything whole, the clock included.
    try expect(std.mem.indexOf(u8, w, "412 of 980 done") != null);
    try expect(std.mem.indexOf(u8, w, "14:02") != null);
    // 80 columns: the lowest-priority segments go first; the last one
    // placed (venom.log, 20) is truncated and the clock (10) is dropped.
    try expect(std.mem.indexOf(u8, n, "thread-7") != null);
    try expect(std.mem.indexOf(u8, n, "412 of 980 done") == null);
    try expect(std.mem.indexOf(u8, n, "14:02") == null);
    try expect(std.mem.indexOf(u8, n, " s0 ") != null);
}

test "a connection's segments go when it closes; a daemon-bound one stays" {
    var scene: SegmentScene = undefined;
    try scene.init();
    defer scene.deinit();
    const d = scene.d;
    d.server.closed(&scene.conn);
    try scene.wide.sync(d);
    try scene.narrow.sync(d);
    for ([_]*Screen{ &scene.wide, &scene.narrow }) |c| {
        const s = try c.status();
        defer a.free(s);
        try expect(std.mem.indexOf(u8, s, "running") == null);
        try expect(std.mem.indexOf(u8, s, "thread-7") == null);
        try expect(std.mem.indexOf(u8, s, "host") != null);
    }

    const tail = d.events.entries.items[d.events.entries.items.len - 1];
    try expect(std.mem.indexOf(u8, tail.bytes, "\"reason\":\"disconnect\"") != null);
    // A late screen's snapshot has only the surviving segment.
    var r = try d.call(&d.owner, "status.list", "{}");
    defer r.deinit();
    try expectEqual(
        @as(usize, 1),
        r.value.object.get("ok").?.object.get("segments").?.array.items.len,
    );
}

/// The last `notify.closed` event's reason; null when the newest event is
/// another.
fn closedReason(d: *Daemon, back: usize) ?[]const u8 {
    const items = d.events.entries.items;
    const bytes = items[items.len - 1 - back].bytes;
    if (std.mem.indexOf(u8, bytes, "\"notify.closed\"") == null) return null;
    inline for (.{
        "expired",
        "dismissed",
        "withdrawn",
        "action",
        "replaced",
        "evicted",
    }) |r| if (std.mem.indexOf(u8, bytes, "\"reason\":\"" ++ r ++ "\"") != null) return r;
    return null;
}

fn okField(r: std.json.Parsed(Value), key: []const u8) Value {
    return r.value.object.get("ok").?.object.get(key).?;
}

const poster_grants = [_]g.Grant{
    .{ .right = .write, .scope = "server:root" },
    .{ .right = .read, .scope = "*" },
};

test "a post returns the app and source the server sets" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    // The owner, from no pane: the reserved app.
    var own = try d.call(&d.owner, "notify.post", "{\"summary\":\"deploy done\"}");
    defer own.deinit();
    try expectEqualStrings("venomx", okField(own, "app").string);
    try expectEqualStrings("owner", okField(own, "source").object.get("principal").?.string);
    try expect(okField(own, "source").object.get("pane") == null);
    // Another principal from no pane: its namespace.
    var venom = d.connection(try d.principal(&poster_grants, "venom"));
    defer venom.deinit();
    var theirs = try d.call(&venom, "notify.post", "{\"summary\":\"agent done\"}");
    defer theirs.deinit();
    try expectEqualStrings("venom", okField(theirs, "app").string);
    // From a pane: its app tag, else what it runs; the pane is the source.
    try d.ok(
        &d.owner,
        "pane.tag",
        "{\"pane\":\"p1\",\"set\":[{\"key\":\"app\",\"value\":\"cargo\"}]}",
    );

    const p0 = d.product.pane("p0").?;
    const plain = try notify.post(
        &d.product,
        .{ .principal = p0.principal, .namespace = "user", .summary = "x" },
    );

    try expectEqualStrings("true", plain.n.app);
    try expectEqualStrings("p0", plain.n.source_pane.?);
    const tagged = try notify.post(
        &d.product,
        .{ .principal = d.product.pane("p1").?.principal, .namespace = "user", .summary = "x" },
    );

    try expectEqualStrings("cargo", tagged.n.app);
    try expectEqualStrings("p1", tagged.n.source_pane.?);
    const tail = d.events.entries.items[d.events.entries.items.len - 1].bytes;
    try expect(std.mem.indexOf(u8, tail, "\"app\":\"cargo\"") != null);
}

test "a post toasts on one screen: the posting one, else the one whose host terminal has focus" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    const at = "{\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22";
    try d.ok(&left, "screen.size", at ++ ",\"workspace\":\"w0\",\"host_focused\":true}");
    try d.ok(&right, "screen.size", at ++ ",\"workspace\":\"w1\",\"host_focused\":false}");
    const left_id = d.product.screens.of(&left).?.id;
    const right_id = d.product.screens.of(&right).?.id;
    var want: [64]u8 = undefined;
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"build done\"}");
    var tail = d.events.entries.items[d.events.entries.items.len - 1].bytes;
    try expect(
        std.mem.indexOf(
            u8,
            tail,
            try std.fmt.bufPrint(&want, "\"toast_screen\":\"{s}\"", .{left_id}),
        ) != null,
    );

    try d.ok(&right, "notify.post", "{\"summary\":\"restored\"}");
    tail = d.events.entries.items[d.events.entries.items.len - 1].bytes;
    try expect(
        std.mem.indexOf(
            u8,
            tail,
            try std.fmt.bufPrint(&want, "\"toast_screen\":\"{s}\"", .{right_id}),
        ) != null,
    );

    d.server.closed(&left);
    d.server.closed(&right);
}

test "a post with no screen attached toasts on the first screen that attaches" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"while away\",\"ttl_ms\":0}");
    const n = d.product.notices.list.items[d.product.notices.list.items.len - 1];
    try expect(n.toast_screen == null);
    var first = d.connection(g.owner);
    defer first.deinit();
    var second = d.connection(g.owner);
    defer second.deinit();
    try d.ok(&first, "screen.hello", "{\"session\":\"s0\"}");
    try d.ok(&second, "screen.hello", "{\"session\":\"s0\"}");
    try expectEqualStrings(d.product.screens.of(&first).?.id, n.toast_screen.?);
    d.server.closed(&first);
    d.server.closed(&second);
}

test "do-not-disturb lets only critical toast and toggles off" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "notify.dnd", "{\"set\":\"on\"}");
    try expect(
        std.mem.indexOf(
            u8,
            d.events.entries.items[d.events.entries.items.len - 1].bytes,
            "\"notify.dnd_changed\",\"data\":{\"dnd\":true}",
        ) != null,
    );
    const normal = try notify.post(
        &d.product,
        .{ .principal = g.owner, .namespace = "venomx", .summary = "normal" },
    );
    try expect(!normal.n.toast and !normal.n.muted);
    const critical = try notify.post(
        &d.product,
        .{
            .principal = g.owner,
            .namespace = "venomx",
            .summary = "critical",
            .urgency = .critical,
        },
    );
    try expect(critical.n.toast);
    var state = try d.call(&d.owner, "notify.dnd", "{}");
    defer state.deinit();
    try expect(okField(state, "dnd").bool);
    try expectEqualStrings(
        "invalid_params.notification",
        try d.code(&d.owner, "notify.dnd", "{\"set\":\"off\",\"for\":\"30m\"}"),
    );
    try d.ok(&d.owner, "notify.dnd", "{\"set\":\"toggle\"}");
    try expect(!d.product.notices.quiet(std.math.maxInt(i64) - 1));
}

test "a do-not-disturb `for` that ran out turns it off with an event" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "notify.dnd", "{\"set\":\"on\",\"for\":\"1m\"}");
    d.product.notices.dnd_until_ms = 1;
    const before = d.events.entries.items.len;
    notify.tick(&d.product);
    try expectEqual(before + 1, d.events.entries.items.len);
    try expect(
        std.mem.indexOf(
            u8,
            d.events.entries.items[before].bytes,
            "\"notify.dnd_changed\",\"data\":{\"dnd\":false}",
        ) != null,
    );
    try expect(!d.product.notices.dnd);
}

test "a mute rule keeps a post out of toasts and counts; a rule can raise a post" {
    const d = try Daemon.create();
    defer d.destroy();
    const rules = [_]@import("../notify/root.zig").rules.Rule{
        .{ .when = .{ .summary_prefix = "noisy" }, .mute = true },
        .{ .when = .{ .app = "venomx", .urgency = .low }, .urgency = .critical, .ttl_ms = 0 },
    };
    d.product.notify.rules = &rules;
    const muted = try notify.post(
        &d.product,
        .{
            .principal = g.owner,
            .namespace = "venomx",
            .summary = "noisy build",
            .urgency = .critical,
        },
    );
    try expect(muted.n.muted and !muted.n.toast);
    const raised = try notify.post(
        &d.product,
        .{ .principal = g.owner, .namespace = "venomx", .summary = "quiet", .urgency = .low },
    );
    try expect(raised.n.toast and raised.n.urgency == .critical and raised.n.ttl_ms == 0);
    var listed = try d.call(&d.owner, "notify.list", "{\"history\":true}");
    defer listed.deinit();
    // The raised one counts; the muted one does not.
    const counts = @import("../ui/root.zig").notify_history.counts(listed.value.object.get("ok").?);
    try expectEqual(@as(u32, 1), counts.unread);
    try expectEqual(@import("../ui/root.zig").notify_history.Level.err, counts.worst);
}

test "with notifications off every post is kept muted, whatever its urgency or a rule says" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const rules = [_]@import("../notify/root.zig").rules.Rule{
        .{ .mute = false, .forward = true },
    };
    d.product.notify = .{ .enabled = false, .rules = &rules, .forward = .{ .when = .always } };
    var screen = d.connection(g.owner);
    defer screen.deinit();
    try d.ok(&screen, "screen.hello", "{\"session\":\"s0\"}");
    const critical: notify.Post = .{
        .principal = g.owner,
        .namespace = "venomx",
        .summary = "disk full",
        .urgency = .critical,
    };

    const off = try notify.post(&d.product, critical);
    try expect(off.n.muted and !off.n.toast);
    try expect(!lastEventHas(d, "\"forward\""));

    d.product.notify.enabled = true;
    const on = try notify.post(&d.product, critical);
    try expect(!on.n.muted and on.n.toast);
    try expect(lastEventHas(d, "\"forward\""));
    d.server.closed(&screen);
}

test "a tag is its namespace's: replace keeps the id, count counts, keep names the kept one" {
    const d = try Daemon.create();
    defer d.destroy();
    var venom = d.connection(try d.principal(&poster_grants, "venom"));
    defer venom.deinit();
    var other = d.connection(try d.principal(&poster_grants, "other"));
    defer other.deinit();
    var first = try d.call(&venom, "notify.post", "{\"summary\":\"build 1\",\"tag\":\"ci\"}");
    defer first.deinit();
    try expectEqualStrings("n0", okField(first, "id").string);
    // A second namespace with the same tag posts its own.
    var theirs = try d.call(&other, "notify.post", "{\"summary\":\"mine\",\"tag\":\"ci\"}");
    defer theirs.deinit();
    try expectEqualStrings("n1", okField(theirs, "id").string);
    try expectEqualStrings("build 1", d.product.notices.find("n0").?.summary);
    // Nor can it withdraw the first.
    try expectEqualStrings("denied.write", try d.code(&other, "notify.close", "{\"id\":\"n0\"}"));
    try expect(d.product.notices.find("n0").?.closed == null);
    // Replace keeps the id; the old one closes as replaced.
    var again = try d.call(&venom, "notify.post", "{\"summary\":\"build 2\",\"tag\":\"ci\"}");
    defer again.deinit();
    try expectEqualStrings("n0", okField(again, "id").string);
    try expectEqualStrings("replaced", closedReason(d, 1).?);
    try expectEqualStrings("build 2", d.product.notices.find("n0").?.summary);
    try expectEqual(@as(usize, 2), d.product.notices.list.items.len);
    var counted = try d.call(
        &venom,
        "notify.post",
        "{\"summary\":\"build 3\",\"tag\":\"ci\",\"repeat\":\"count\"}",
    );

    defer counted.deinit();
    try expectEqualStrings("n0", okField(counted, "id").string);
    try expectEqual(@as(i64, 2), okField(counted, "count").integer);
    var kept = try d.call(
        &venom,
        "notify.post",
        "{\"summary\":\"build 4\",\"tag\":\"ci\",\"repeat\":\"keep\"}",
    );

    defer kept.deinit();
    try expect(okField(kept, "existing").bool);
    try expectEqualStrings("build 3", d.product.notices.find("n0").?.summary);
    try expectEqualStrings(
        "invalid_params.notification",
        try d.code(&venom, "notify.post", "{\"summary\":\"two\\nlines\"}"),
    );
}

test "every close reason fires notify.closed, once" {
    const d = try Daemon.create();
    defer d.destroy();
    const st = &d.product.notices;
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"a\",\"ttl_ms\":1000}");
    st.find("n0").?.posted -= 2000;
    notify.tick(&d.product);
    try expectEqualStrings("expired", closedReason(d, 0).?);
    // A closed one stays in the history; closing it again fires nothing.
    const seen = d.events.entries.items.len;
    try d.ok(&d.owner, "notify.dismiss", "{\"id\":\"n0\"}");
    try expectEqual(seen, d.events.entries.items.len);
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"b\"}");
    try d.ok(&d.owner, "notify.dismiss", "{\"id\":\"n1\"}");
    try expectEqualStrings("dismissed", closedReason(d, 0).?);
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"c\"}");
    try d.ok(&d.owner, "notify.close", "{\"id\":\"n2\"}");
    try expectEqualStrings("withdrawn", closedReason(d, 0).?);
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"d\"}");
    try notify.close(&d.product, st.find("n3").?, .action);
    try expectEqualStrings("action", closedReason(d, 0).?);
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"e\",\"tag\":\"t\"}");
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"f\",\"tag\":\"t\"}");
    try expectEqualStrings("replaced", closedReason(d, 1).?);
    d.product.notify.history = 5;
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"g\"}");
    try expectEqualStrings("evicted", closedReason(d, 1).?);
    try expect(st.find("n0") == null);
    var listed = try d.call(&d.owner, "notify.list", "{\"history\":true}");
    defer listed.deinit();
    const all = okField(listed, "notifications").array.items;
    try expectEqual(@as(usize, 5), all.len);
    try expectEqualStrings("dismissed", all[0].object.get("closed").?.string);
    var open = try d.call(&d.owner, "notify.list", "{}");
    defer open.deinit();
    try expectEqual(@as(usize, 2), okField(open, "notifications").array.items.len);
    try d.ok(&d.owner, "notify.read", "{\"id\":\"n5\"}");
    try expect(st.find("n5").?.read);
}

test "a poster withdraws its own post without server rights" {
    const d = try Daemon.create();
    defer d.destroy();
    const reader = try d.principal(&.{.{ .right = .read, .scope = "*" }}, "venom");
    var conn = d.connection(reader);
    defer conn.deinit();
    // Posted the way a pane's in-band notification will be: no verb, no right.
    _ = try notify.post(
        &d.product,
        .{ .principal = reader, .namespace = "venom", .summary = "mine" },
    );
    try expectEqualStrings("denied.write", try d.code(&conn, "notify.dismiss", "{\"id\":\"n0\"}"));
    // The owner holds every right but is not its poster.
    try expectEqualStrings("denied.write", try d.code(&d.owner, "notify.close", "{\"id\":\"n0\"}"));
    try d.ok(&conn, "notify.close", "{\"id\":\"n0\"}");
    try expect(d.product.notices.find("n0").?.closed.? == .withdrawn);
}

test "eviction is per app: a noisy app evicts its own" {
    const d = try Daemon.create();
    defer d.destroy();
    d.product.notify.history = 4;
    d.product.notify.history_per_app = 3;
    var noisy = d.connection(try d.principal(&poster_grants, "noisy"));
    defer noisy.deinit();
    var quiet = d.connection(try d.principal(&poster_grants, "quiet"));
    defer quiet.deinit();
    try d.ok(&quiet, "notify.post", "{\"summary\":\"q0\"}");
    for (0..4) |_| try d.ok(&noisy, "notify.post", "{\"summary\":\"x\"}");
    // Past its quota of 3, the noisy app's oldest goes; the quiet one stays.
    const st = &d.product.notices;
    try expect(st.find("n0") != null and st.find("n1") == null);
    try expectEqualStrings("evicted", closedReason(d, 1).?);
    // Past the history of 4, the app keeping the most gives way.
    try d.ok(&quiet, "notify.post", "{\"summary\":\"q1\"}");
    try expect(st.find("n0") != null and st.find("n2") == null);
    try expectEqual(@as(usize, 4), st.list.items.len);
}

test "the daemon posts a restored session's notice itself, once per session" {
    const d = try Daemon.create();
    defer d.destroy();
    var created = try d.call(&d.owner, "session.create", "{}");
    defer created.deinit();
    const sid = created.value.object.get("ok").?.object.get("session").?.string;
    const s = d.product.session(sid).?;
    s.restored = .{ .panes = 2, .relaunched = 1 };
    const on = @import("../notify/root.zig").on;
    try on.restored(&d.product, s);
    try on.restored(&d.product, s);
    const list = d.product.notices.list.items;
    try expectEqual(@as(usize, 1), list.len);
    const summary = try restore_notice.format(a, .{ .panes = 2, .relaunched = 1 });
    defer a.free(summary);
    try expectEqualStrings(summary, list[0].summary);
    try expectEqualStrings("venomx", list[0].app);
    try expect(list[0].origin == .server);
}

test "a principal cannot set venomx.* or another namespace's segment" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{}");
    const grants = [_]g.Grant{
        .{ .right = .write, .scope = "*" },
        .{ .right = .read, .scope = "*" },
    };

    var venom = d.connection(try d.principal(&grants, "venom"));
    defer venom.deinit();
    var other = d.connection(try d.principal(&grants, "venom-os"));
    defer other.deinit();
    var plain = d.connection(try d.principal(&grants, null));
    defer plain.deinit();
    const set = "status.set";
    const Case = struct { *proto.Connection, []const u8, []const u8, []const u8 };
    const cases = [_]Case{
        .{ &venom, set, "{\"id\":\"venomx.clock\",\"text\":\"x\"}", "denied.namespace" },
        .{ &venom, set, "{\"id\":\"venom-os.launchpad\",\"text\":\"x\"}", "denied.namespace" },
        .{ &venom, set, "{\"id\":\"user.x\",\"text\":\"x\"}", "denied.namespace" },
        .{ &venom, set, "{\"id\":\"venom.agents\",\"text\":\"x\",\"bind\":\"daemon\"}", "ok" },
        // Another namespace can neither replace nor clear it.
        .{ &other, set, "{\"id\":\"venom.agents\",\"text\":\"mine now\"}", "denied.namespace" },
        .{ &other, "status.clear", "{\"id\":\"venom.agents\"}", "denied.namespace" },
        .{ &other, set, "{\"id\":\"venom-os.launchpad\",\"text\":\"x\"}", "ok" },
        // The owner's namespace is venomx: built-ins stay reserved, user.* is its own.
        .{ &d.owner, set, "{\"id\":\"venomx.attention\",\"text\":\"x\"}", "denied.namespace" },
        .{ &d.owner, set, "{\"id\":\"venom.agents\",\"text\":\"x\"}", "denied.namespace" },
        .{ &d.owner, set, "{\"id\":\"user.note\",\"text\":\"x\"}", "ok" },
        // A principal with no namespace is `user`.
        .{ &plain, set, "{\"id\":\"user.other\",\"text\":\"x\"}", "ok" },
        .{ &plain, set, "{\"id\":\"venom.agents\",\"text\":\"x\"}", "denied.namespace" },
        // Bad ids and text are invalid_params.segment, never a namespace hit.
        .{ &venom, set, "{\"id\":\"agents\",\"text\":\"x\"}", "invalid_params.segment" },
        .{ &venom, set, "{\"id\":\"venom.a\",\"text\":\"a\\u001bb\"}", "invalid_params.segment" },
    };
    for (cases) |c| try d.expectCode(c[0], c[1], c[2], c[3]);

    // The segment kept venom's content.
    var r = try d.call(&d.owner, "status.list", "{}");
    defer r.deinit();
    for (r.value.object.get("ok").?.object.get("segments").?.array.items) |s| if (std.mem.eql(
        u8,
        s.object.get("id").?.string,
        "venom.agents",
    )) try expectEqualStrings("x", s.object.get("text").?.string);

    // A principal without write on the scope is denied before anything else.
    var reader = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "venom"));
    defer reader.deinit();
    try d.expectCode(&reader, set, "{\"id\":\"venom.agents\",\"text\":\"y\"}", "denied.write");
}

test "three toasts: two show and one folds, none over a modal surface; the bar reads the worst glyph" {
    var scene = try harness.Scene.init(120, 24);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    var buf: [96]u8 = undefined;
    for (0..3) |i| try d.ok(
        &d.owner,
        "notify.post",
        try std.fmt.bufPrint(&buf, "{{\"summary\":\"note {d}\",\"urgency\":\"critical\"}}", .{i}),
    );

    try c.sync(d);
    const shown = try c.drawn();
    defer a.free(shown);
    try expect(std.mem.indexOf(u8, shown, "note 2") != null);
    try expect(std.mem.indexOf(u8, shown, "note 1") != null);
    try expect(std.mem.indexOf(u8, shown, "note 0") == null);
    // The third folds into one row.
    try expect(c.app.toasts.fold != null);
    var listed = try d.call(&d.owner, "notify.list", "{\"history\":true}");
    defer listed.deinit();
    c.app.notify_counts = @import("../ui/root.zig").notify_history.counts(
        listed.value.object.get("ok").?,
    );

    try expectEqual(@as(u32, 3), c.app.notify_counts.unread);
    // A modal surface: the toasts wait.
    try c.app.run(.{ .local = .command_prompt });
    const held = try c.drawn();
    defer a.free(held);
    try expect(std.mem.indexOf(u8, held, "note 2") == null);
    try expect(c.app.toasts.fold == null);
}

/// Write and read everywhere, as a product that sets segments has.
const segment_grants = [_]g.Grant{
    .{ .right = .write, .scope = "*" },
    .{ .right = .read, .scope = "*" },
};

/// Whether the newest event's bytes hold `text`.
fn lastEventHas(d: *Daemon, text: []const u8) bool {
    const bytes = d.events.entries.items[d.events.entries.items.len - 1].bytes;
    return std.mem.indexOf(u8, bytes, text) != null;
}

test "a namespace's segments are capped; replacing one is no new one, and a cleared one is gone" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    var conn = d.connection(try d.principal(&segment_grants, "venom"));
    defer conn.deinit();
    var buf: [128]u8 = undefined;
    for (0..segments.max_segments_per_namespace) |i| try d.ok(
        &conn,
        "status.set",
        try std.fmt.bufPrint(&buf, "{{\"id\":\"venom.s{d}\",\"text\":\"x\"}}", .{i}),
    );

    try d.expectCode(
        &conn,
        "status.set",
        "{\"id\":\"venom.more\",\"text\":\"x\"}",
        "conflict.segment_limit",
    );

    // Replacing an existing id is not a new segment.
    try d.expectCode(&conn, "status.set", "{\"id\":\"venom.s0\",\"text\":\"y\"}", "ok");
    try d.ok(&conn, "status.clear", "{\"id\":\"venom.s1\"}");
    try d.expectCode(&conn, "status.clear", "{\"id\":\"venom.s1\"}", "not_found.segment");
}

test "a session-scoped segment needs write on its session, shows there, and goes at its ttl" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 6 }, .sync = false });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const session_only = try d.principal(
        &.{ .{ .right = .write, .scope = "session:s0" }, .{ .right = .read, .scope = "*" } },
        "venom-os",
    );

    var scoped = d.connection(session_only);
    defer scoped.deinit();
    try d.expectCode(
        &scoped,
        "status.set",
        "{\"id\":\"venom-os.x\",\"text\":\"x\"}",
        "denied.write",
    );

    try d.ok(
        &scoped,
        "status.set",
        "{\"id\":\"venom-os.x\",\"text\":\"s0 only\",\"scope\":\"s0\",\"ttl_ms\":1000}",
    );

    try c.sync(d);
    const shown = try c.status();
    defer a.free(shown);
    try expect(std.mem.indexOf(u8, shown, "s0 only") != null);
    // ttl: the daemon drops it once it expires.
    d.product.status.segment("venom-os.x").?.expires = 0;
    segments.tick(&d.product);
    try expect(d.product.status.segment("venom-os.x") == null);
    try expect(lastEventHas(d, "\"reason\":\"ttl\""));
}

test "revoking a segment's setter drops its daemon-bound segments" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const id = try d.principal(&segment_grants, "venom");
    var conn = d.connection(id);
    defer conn.deinit();
    try d.ok(&conn, "status.set", "{\"id\":\"venom.kept\",\"text\":\"x\",\"bind\":\"daemon\"}");
    try d.registry.revoke(.{ .principal = g.owner }, id, g.nowSeconds());
    segments.tick(&d.product);
    try expect(d.product.status.segment("venom.kept") == null);
    try expect(lastEventHas(d, "\"reason\":\"revoked\""));
}

test "notifications toast until their ttl; a dismissal needs write and closes one everywhere" {
    var scene = try harness.Scene.init(120, 6);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    var poster = d.connection(try d.principal(&poster_grants, "venom"));
    defer poster.deinit();
    try d.ok(&poster, "notify.post", "{\"summary\":\"note 1\"}");
    try d.ok(&poster, "notify.post", "{\"summary\":\"note 2\",\"body\":\"more\"}");
    var reader = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, null));
    defer reader.deinit();
    try d.expectCode(&reader, "notify.dismiss", "{\"id\":\"n0\"}", "denied.write");
    try d.ok(&poster, "notify.dismiss", "{\"id\":\"n0\"}");
    try d.expectCode(&d.owner, "notify.dismiss", "{\"id\":\"n9\"}", "not_found.notification");
    try c.sync(d);
    const noted = try c.drawn();
    defer a.free(noted);
    try expect(std.mem.indexOf(u8, noted, "note 2") != null);
    try expect(std.mem.indexOf(u8, noted, "more") != null);
    try expect(std.mem.indexOf(u8, noted, "note 1") == null);
    c.app.fixed_now = 1000 + 8000;
    const expired = try c.drawn();
    defer a.free(expired);
    try expect(std.mem.indexOf(u8, expired, "note") == null);
}

test "pane.attention takes exactly one of level or clear" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    try d.expectCode(&d.owner, "pane.attention", "{\"pane\":\"p0\"}", "invalid_params.attention");
    try d.expectCode(
        &d.owner,
        "pane.attention",
        "{\"pane\":\"p0\",\"level\":\"info\",\"clear\":true}",
        "invalid_params.attention",
    );
}

test "OSC 9 and OSC 777 post a notification from the pane; notify.bell" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const p0 = d.product.pane("p0").?;
    const p1 = d.product.pane("p1").?;
    const st = &d.product.notices;
    try p0.pane.vt.feed("\x1b]9;build done\x07");
    try attention.observe(&d.product, p0);
    const n = st.list.items[st.list.items.len - 1];
    try expectEqualStrings("build done", n.summary);
    try expectEqualStrings("", n.body);
    try expectEqualStrings("p0", n.source_pane.?);
    try expectEqualStrings("p0", n.subject.?);
    try expectEqualStrings("true", n.app);
    try expectEqual(notify.Origin.osc, n.origin);
    try expectEqual(notify.Urgency.normal, n.urgency);
    try p0.pane.vt.feed("\x1b]777;notify;tests;3 failed\x07");
    try attention.observe(&d.product, p0);
    try expectEqualStrings("tests", st.list.items[st.list.items.len - 1].summary);
    try expectEqualStrings("3 failed", st.list.items[st.list.items.len - 1].body);
    // Past the in-band limit they fold into one.
    for (0..10) |_| try p0.pane.vt.feed("\x1b]9;again\x07");
    try attention.observe(&d.product, p0);
    const folded = st.list.items[st.list.items.len - 1];
    try expectEqual(notify.Origin.server, folded.origin);
    // A burst of 5: two posted above, three more, and seven fold.
    try expect(harness.inOrder(folded.summary, &.{ "true", "7" }));
    // notify.inband = false: none, and nothing is left to fire later.
    const kept = st.list.items.len;
    d.product.notify.inband = false;
    try p1.pane.vt.feed("\x1b]9;quiet\x07");
    try attention.observe(&d.product, p1);
    d.product.notify.inband = true;
    try attention.observe(&d.product, p1);
    try expectEqual(kept, st.list.items.len);
    // notify.bell = notify posts instead of raising attention; off does neither.
    d.product.notify.bell = .notify;
    try p1.pane.vt.feed("\x07");
    try attention.observe(&d.product, p1);
    try expectEqual(attention.Level.none, p1.attention.level);
    try expectEqual(notify.Origin.bell, st.list.items[st.list.items.len - 1].origin);
    d.product.notify.bell = .off;
    try p1.pane.vt.feed("\x07");
    try attention.observe(&d.product, p1);
    try expectEqual(attention.Level.none, p1.attention.level);
    try expectEqual(kept + 1, st.list.items.len);
}
