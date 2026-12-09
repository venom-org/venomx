//! Status conformance cases: status rules, exec sources and the
//! owner-only exec config, against a real `Product` and dispatcher (the
//! harness of testing/harness.zig). Exec sources run real processes.

const std = @import("std");
const proto = @import("proto");
const monotonicMs = @import("../core/root.zig").clock.monotonicMs;
const cfg = @import("cfg");
const g = proto.grants;
const manifest = @import("../manifest.zig");
const segments = @import("segments.zig");
const status_config = @import("config.zig");
const status_layout = @import("../core/root.zig").status_layout;
const rules = @import("rules.zig");
const exec = @import("exec.zig");
const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Value = std.json.Value;

/// One reactor turn as the daemon runs it: reap, sources, expiry.
fn turn(d: *Daemon) !void {
    try d.product.supervise();
    try d.product.tickPresentation();
}

/// Lets the next firing of `id` apply without waiting for coalescing.
fn uncoalesce(d: *Daemon, id: []const u8) void {
    d.product.status.rules.get(id).?.last_fire = std.math.minInt(i64);
}

fn finished(d: *Daemon, pane: []const u8, command: []const u8, exit_code: ?u8) !void {
    var buf: [32]u8 = undefined;
    try d.events.append(
        try std.fmt.bufPrint(&buf, "pane:{s}", .{pane}),
        "command.finished",
        .{
            .pane = pane,
            .command = command,
            .reason = "exit",
            .exit_code = exit_code,
            .duration_ms = 0,
        },
    );
}

fn started(d: *Daemon, pane: []const u8, command: []const u8) !void {
    var buf: [32]u8 = undefined;
    try d.events.append(
        try std.fmt.bufPrint(&buf, "pane:{s}", .{pane}),
        "command.started",
        .{ .pane = pane, .command = command },
    );
}

fn text(d: *Daemon, id: []const u8) ?[]const u8 {
    return if (d.product.status.segment(id)) |s| s.text else null;
}

fn lastEvent(d: *Daemon) []const u8 {
    return d.events.entries.items[d.events.entries.items.len - 1].bytes;
}

/// Whether any retained event of `kind` contains `needle`.
fn logged(d: *Daemon, kind: []const u8, needle: []const u8) bool {
    for (d.events.entries.items[d.events.head..]) |e| {
        if (std.mem.eql(u8, e.type, kind) and std.mem.indexOf(u8, e.bytes, needle) != null)
            return true;
    }
    return false;
}

fn sleepMs(ms: u32) void {
    const pause: std.c.timespec = .{ .sec = 0, .nsec = @as(isize, ms) * 1_000_000 };
    _ = std.c.nanosleep(&pause, null);
}

/// Runs turns until `cond(d)` holds, for at most five seconds.
fn until(d: *Daemon, comptime cond: fn (*Daemon) bool) !void {
    for (0..1000) |_| {
        try turn(d);
        if (cond(d)) return;
        sleepMs(5);
    }
    return error.Timeout;
}

test "a rule on command.finished with exit_code ne 0 fires on false, not on true; it clears on its clear_on event and when ttl_ms runs out" {
    const d = try Daemon.create();
    defer d.destroy();
    // No notifications from these events: the last event is the segment's.
    d.product.notify.on = &.{};
    try harness.topology(d);
    try d.ok(&d.owner, "status.rule.set",
        \\{"id":"user.failed","on":["command.finished"],"match":[{"key":"exit_code","op":"ne","value":"0"}],"clear_on":["command.started"],"format":"{event.command} {event.exit_code}","style":"danger","ttl_ms":5000,"bind":"daemon"}
    );

    try expect(logged(d, "status.rule_changed", "\"id\":\"user.failed\""));
    try finished(d, "p0", "true", 0);
    try turn(d);
    try expect(text(d, "user.failed") == null);
    try finished(d, "p0", "false", 1);
    try turn(d);
    try expectEqualStrings("false 1", text(d, "user.failed").?);
    try expectEqualStrings("danger", d.product.status.segment("user.failed").?.style);
    try expect(std.mem.indexOf(u8, lastEvent(d), "status.changed") != null);
    // A command starting in another pane is not the resource that fired it.
    try started(d, "p1", "ls");
    try turn(d);
    try expect(text(d, "user.failed") != null);
    try started(d, "p0", "make");
    try turn(d);
    try expect(text(d, "user.failed") == null);
    try expect(std.mem.indexOf(u8, lastEvent(d), "\"reason\":\"rule\"") != null);
    // Fired again, it goes when ttl_ms runs out; the rule stays.
    uncoalesce(d, "user.failed");
    try finished(d, "p2", "cargo", 101);
    try turn(d);
    try expectEqualStrings("cargo 101", text(d, "user.failed").?);
    d.product.status.segment("user.failed").?.expires = 0;
    segments.tick(&d.product);
    try expect(text(d, "user.failed") == null);
    try expect(std.mem.indexOf(u8, lastEvent(d), "\"reason\":\"ttl\"") != null);
    try expect(d.product.status.rules.get("user.failed") != null);
    // A missing field equals no value: .ne holds.
    uncoalesce(d, "user.failed");
    try finished(d, "p1", "kill", null);
    try turn(d);
    try expectEqualStrings("kill ", text(d, "user.failed").?);
    // Firings are coalesced: a second one inside 100 ms waits its turn.
    try finished(d, "p1", "again", 2);
    try turn(d);
    try expectEqualStrings("kill ", text(d, "user.failed").?);
    try expect(d.product.status.rules.get("user.failed").?.pending != null);
    uncoalesce(d, "user.failed");
    try turn(d);
    try expectEqualStrings("again 2", text(d, "user.failed").?);
    // The rule's checks.
    try expectEqualStrings(
        "invalid_params.rule",
        try d.code(
            &d.owner,
            "status.rule.set",
            "{\"id\":\"user.x\",\"on\":[\"command.finished\"],\"format\":\"x\"}",
        ),
    );

    try expectEqualStrings(
        "invalid_params.rule",
        try d.code(
            &d.owner,
            "status.rule.set",
            "{\"id\":\"user.x\",\"on\":[],\"format\":\"x\",\"ttl_ms\":1000}",
        ),
    );

    try expectEqualStrings(
        "invalid_params.template",
        try d.code(
            &d.owner,
            "status.rule.set",
            "{\"id\":\"user.x\",\"on\":[\"command.*\"],\"format\":\"{nope}\",\"ttl_ms\":1000}",
        ),
    );

    try expectEqualStrings(
        "invalid_params.segment",
        try d.code(
            &d.owner,
            "status.rule.set",
            "{\"id\":\"user.x\",\"on\":[\"command.*\"],\"format\":\"x\",\"ttl_ms\":1000," ++
                "\"icon\":\"too wide\"}",
        ),
    );

    try expectEqualStrings(
        "not_found.rule",
        try d.code(&d.owner, "status.rule.clear", "{\"id\":\"user.x\"}"),
    );

    // status.rule.list, then status.rule.clear removes the rule and its segment.
    var listed = try d.call(&d.owner, "status.rule.list", "{}");
    defer listed.deinit();
    try expectEqual(
        @as(usize, 1),
        listed.value.object.get("ok").?.object.get("rules").?.array.items.len,
    );

    try d.ok(&d.owner, "status.rule.clear", "{\"id\":\"user.failed\"}");
    try expect(d.product.status.rules.get("user.failed") == null);
    try expect(text(d, "user.failed") == null);
    try expect(logged(d, "status.rule_cleared", "\"reason\":\"clear\""));
}

test "a rule set by a principal with read on session s0 only never fires on an event from session s1" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\",\"argv\":[\"true\"]}");
    try expect(d.product.pane("p3") != null);
    const s0_only = try d.principal(
        &.{
            .{ .right = .read, .scope = "session:s0" },
            .{ .right = .write, .scope = "session:s0" },
        },
        "venom",
    );

    var conn = d.connection(s0_only);
    defer conn.deinit();
    // scope=server needs write on server:root, which it doesn't hold.
    try expectEqualStrings(
        "denied.write",
        try d.code(
            &conn,
            "status.rule.set",
            "{\"id\":\"venom.done\",\"on\":[\"command.finished\"],\"format\":\"{event.pane}\"," ++
                "\"ttl_ms\":60000}",
        ),
    );

    try d.ok(
        &conn,
        "status.rule.set",
        "{\"id\":\"venom.done\",\"on\":[\"command.finished\"],\"format\":\"{event.pane} " ++
            "{event.command}\",\"ttl_ms\":60000,\"scope\":\"s0\"}",
    );

    try finished(d, "p3", "secret-build", 1);
    try turn(d);
    try expect(text(d, "venom.done") == null);
    const rule = d.product.status.rules.get("venom.done").?;
    try expectEqual(@as(u64, 1), rule.withheld);
    try expectEqual(@as(u64, 0), rule.fired);
    // The same event in s0 fires it, in session s0.
    try finished(d, "p0", "make", 0);
    try turn(d);
    try expectEqualStrings("p0 make", text(d, "venom.done").?);
    try expectEqualStrings("s0", d.product.status.segment("venom.done").?.scope);
    // scope=event puts the segment in the event's session.
    try d.ok(
        &d.owner,
        "status.rule.set",
        "{\"id\":\"user.where\",\"on\":[\"command.finished\"],\"format\":\"{event.pane}\"," ++
            "\"ttl_ms\":60000,\"scope\":\"event\",\"bind\":\"daemon\"}",
    );

    try finished(d, "p3", "x", 0);
    try turn(d);
    try expectEqualStrings("s1", d.product.status.segment("user.where").?.scope);
}

test "a bind = connection rule and its segment go when the connection closes" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    const venom = try d.principal(
        &.{ .{ .right = .write, .scope = "server:root" }, .{ .right = .read, .scope = "*" } },
        "venom",
    );

    var conn = d.connection(venom);
    try d.ok(
        &conn,
        "status.rule.set",
        "{\"id\":\"venom.waiting\",\"on\":[\"command.finished\"],\"format\":\"▲ " ++
            "{event.command}\",\"ttl_ms\":60000}",
    );

    try d.ok(
        &conn,
        "status.rule.set",
        "{\"id\":\"venom.kept\",\"on\":[\"command.finished\"],\"format\":\"kept\"," ++
            "\"ttl_ms\":60000,\"bind\":\"daemon\"}",
    );

    // Only its own namespace, and never another product's.
    try expectEqualStrings(
        "denied.namespace",
        try d.code(
            &conn,
            "status.rule.set",
            "{\"id\":\"user.x\",\"on\":[\"command.finished\"],\"format\":\"x\",\"ttl_ms\":1000}",
        ),
    );

    try finished(d, "p0", "agent", 0);
    try turn(d);
    try expectEqualStrings("▲ agent", text(d, "venom.waiting").?);
    try expectEqualStrings("kept", text(d, "venom.kept").?);
    d.server.closed(&conn);
    conn.deinit();
    try expect(d.product.status.rules.get("venom.waiting") == null);
    try expect(text(d, "venom.waiting") == null);
    try expect(logged(d, "status.rule_cleared", "\"reason\":\"disconnect\""));
    try expect(logged(d, "status.cleared", "\"reason\":\"disconnect\""));
    try expect(d.product.status.rules.get("venom.kept") != null);
    try expectEqualStrings("kept", text(d, "venom.kept").?);
    // Revoking its principal takes a daemon-bound rule with it.
    try d.registry.revoke(.{ .principal = g.owner }, venom, g.nowSeconds());
    try turn(d);
    try expect(d.product.status.rules.get("venom.kept") == null);
    try expect(logged(d, "status.rule_cleared", "\"reason\":\"revoked\""));
}

test "an interval exec source updates its text and keeps it after a failing run; a stream source updates line by line, restarts after it exits, and its child has no VENOMX_TOKEN" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const home = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
    defer a.free(home);
    const home_var = try std.fmt.allocPrintSentinel(a, "HOME={s}", .{home}, 0);
    defer a.free(home_var);
    const env = [_:null]?[*:0]const u8{
        home_var,
        "PATH=/usr/bin:/bin",
        "VENOMX_TOKEN=vnt1.venomx.g7.abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ",
        "GITHUB_TOKEN=ghp_secret",
        "NOTE=keep",
    };

    const d = try Daemon.create();
    defer d.destroy();
    d.product.environ = .{ .block = .{ .slice = &env } };
    // Interval: run 2 fails. The cwd is $HOME, where the counter lives.
    const interval = "n=$(cat count 2>/dev/null || echo 0); n=$((n+1)); echo $n > count; echo " ++
        "noise; echo \"run $n\"; [ \"$n\" -ne 2 ]";

    // Stream: two lines 300 ms apart, then a clean exit.
    const stream = "echo \"${VENOMX_TOKEN:-none} ${GITHUB_TOKEN:-none} $VENOMX_SEGMENT $NOTE\"; " ++
        "sleep 0.3; echo '{\"text\":\"second\",\"style\":\"ok\"}'";

    const entries = [_]status_config.SegmentEntry{
        .{ .id = "user.iv", .exec = .{ .argv = &.{ "sh", "-c", interval }, .every_ms = 1000 } },
        .{ .id = "user.st", .exec = .{ .argv = &.{ "/bin/sh", "-c", stream } }, .group = "tray" },
    };

    try status_config.configure(&d.product, .{ .segments = &entries });
    try expectEqual(@as(usize, 2), d.product.status.exec.items.items.len);
    const iv = d.product.status.exec.items.items[0];
    const st = d.product.status.exec.items.items[1];
    const conds = struct {
        fn run1(x: *Daemon) bool {
            return if (text(x, "user.iv")) |t| std.mem.eql(u8, t, "run 1") else false;
        }

        fn run2done(x: *Daemon) bool {
            const s = x.product.status.exec.items.items[0];
            return s.runs == 2 and s.leader == null;
        }

        fn run3(x: *Daemon) bool {
            return if (text(x, "user.iv")) |t| std.mem.eql(u8, t, "run 3") else false;
        }

        fn first(x: *Daemon) bool {
            return text(x, "user.st") != null;
        }

        fn gone(x: *Daemon) bool {
            return text(x, "user.st") == null and
                x.product.status.exec.items.items[1].leader == null;
        }

        fn reslotted(x: *Daemon) bool {
            return x.product.status.segment("user.iv").?.priority == 90;
        }

        fn restarted(x: *Daemon) bool {
            const s = x.product.status.exec.items.items[1];
            return s.runs == 2 and text(x, "user.st") != null;
        }
    };

    try until(d, conds.run1);
    try until(d, conds.first);
    // The child's environment: no venomx token, no other token, its segment id.
    try expectEqualStrings("none none user.st keep", text(d, "user.st").?);
    try expectEqualStrings("tray", d.product.status.segment("user.st").?.group.?);
    // Stream mode: each line replaces the text (a JSON line sets the style
    // too); the exit clears the segment, and a restart is scheduled.
    try until(d, conds.gone);

    try expect(
        logged(
            d,
            "status.changed",
            "\"text\":\"second\",\"side\":\"right\",\"priority\":50,\"style\":\"ok\"",
        ),
    );

    try expect(logged(d, "status.cleared", "\"reason\":\"exec\""));
    try expect(st.next_ms > monotonicMs());
    st.next_ms = 0;
    try until(d, conds.restarted);
    // Interval: the next run fails; the old text stays and doctor sees it.
    iv.next_ms = 0;
    try until(d, conds.run2done);
    try expectEqualStrings("run 1", text(d, "user.iv").?);
    try expectEqual(exec.Failure{ .exit = 1 }, iv.last_failure.?);
    try expectEqual(@as(usize, 1), exec.failing(&d.product));
    iv.next_ms = 0;
    try until(d, conds.run3);
    try expect(iv.last_failure == null);
    // A slot-only change keeps the run and republishes; a new argv restarts.
    const reslotted = [_]status_config.SegmentEntry{
        .{
            .id = "user.iv",
            .exec = .{ .argv = &.{ "sh", "-c", interval }, .every_ms = 1000 },
            .priority = 90,
        },
        entries[1],
    };

    const runs = iv.runs;
    try status_config.configure(&d.product, .{ .segments = &reslotted });
    try expect(d.product.status.exec.items.items[0] == iv);
    try expectEqual(runs, iv.runs);
    try until(d, conds.reslotted);
    try expectEqualStrings("run 3", text(d, "user.iv").?);
    // Removing an entry stops its source and clears its segment.
    try status_config.configure(&d.product, .{ .segments = entries[0..1] });
    try expectEqual(@as(usize, 1), d.product.status.exec.items.items.len);
    try expect(text(d, "user.st") == null);
    try status_config.configure(&d.product, .{});
    try expect(text(d, "user.iv") == null);
    // Let the stopped runs be reaped.
    for (0..400) |_| {
        try turn(d);
        if (d.product.discarded.items.len == 0) break;
        sleepMs(5);
    }
}

const StatusOnly = struct { status: status_layout.StatusConfig = .{} };
const StatusStore = cfg.Store(StatusOnly, &.{});

fn validateStatus(c: StatusOnly) ?cfg.Validation {
    if (status_layout.statusFailure(c.status)) |failure|
        return .{ .key = "status", .code = failure };
    if (status_config.segmentsFailure(c.status)) |failure|
        return .{ .key = "status.segments", .code = failure };
    return null;
}

test "config set or unset of an exec entry by a non-owner principal is denied" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
    defer a.free(base);
    const user = try std.fs.path.join(a, &.{ base, "config.json" });
    defer a.free(user);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config.json", .data =
        \\{ "status": { "segments": [{ "id": "user.bat", "exec": { "argv": ["battery"], "every_ms": 30000 }, "group": "tray" }] } }
    });

    var store = try StatusStore.init(
        a,
        .{ .io = std.testing.io, .path = user, .validate = validateStatus },
    );

    defer store.deinit();
    const d = try Daemon.create();
    defer d.destroy();
    const Guard = exec.ExecGuard(StatusStore, StatusOnly);
    var guard: Guard = .{ .store = &store };
    var config_bindings = store.bindings();
    for (&config_bindings) |*b| if (std.mem.eql(u8, b.verb, "config.set") or
        std.mem.eql(u8, b.verb, "config.unset"))
    {
        b.handler = proto.VerbHandler.init(&guard);
    };

    const schema = comptime cfg.mergeWith(
        manifest.core_model,
        .{ .errors = &status_config.config_errors },
    );

    const bindings = d.product.bindings() ++
        .{proto.Binding{ .verb = "events", .handler = proto.VerbHandler.init(&d.events) }} ++
        config_bindings;

    var dispatcher = try proto.Dispatcher.init(a, &schema, &bindings, .{}, null);
    defer dispatcher.deinit();
    const send = struct {
        fn f(
            disp: *proto.Dispatcher,
            conn: *proto.Connection,
            key: []const u8,
            value: ?[]const u8,
        ) ![]const u8 {
            conn.output.clearRetainingCapacity();
            conn.sent = 0;
            var line: std.ArrayList(u8) = .empty;
            defer line.deinit(a);
            if (value) |v|
                try line.print(
                    a,
                    "{{\"id\":1,\"verb\":\"config.set\",\"params\":{f}}}",
                    .{std.json.fmt(.{ .key = key, .value = v }, .{})},
                )
            else
                try line.print(
                    a,
                    "{{\"id\":1,\"verb\":\"config.unset\",\"params\":{f}}}",
                    .{std.json.fmt(.{ .key = key }, .{})},
                );
            try disp.message(conn, .{ .ndjson = line.items });
            const r = try std.json.parseFromSlice(
                Value,
                a,
                std.mem.trimEnd(u8, conn.output.items, "\n"),
                .{},
            );
            defer r.deinit();
            const e = r.value.object.get("error") orelse return "ok";
            const c = e.object.get("code").?.string;
            inline for (.{
                "denied.owner",
                "denied.admin",
                "invalid_params.segment",
                "invalid_params.template",
            }) |known| if (std.mem.eql(u8, c, known)) return known;
            std.debug.print("unexpected {s}: {s}\n", .{ c, conn.output.items });
            return "other";
        }

        fn set(
            disp: *proto.Dispatcher,
            conn: *proto.Connection,
            key: []const u8,
            value: []const u8,
        ) ![]const u8 {
            return f(disp, conn, key, value);
        }

        fn unset(disp: *proto.Dispatcher, conn: *proto.Connection, key: []const u8) ![]const u8 {
            return f(disp, conn, key, null);
        }
    };

    const set = send.set;
    const unset = send.unset;
    // A principal the owner granted admin, so it may use config.set at all.
    var admin = d.connection(
        try d.principal(
            &.{ .{ .right = .admin, .scope = "*" }, .{ .right = .read, .scope = "*" } },
            null,
        ),
    );

    defer admin.deinit();
    const changed = "[{ \"id\": \"user.bat\", \"exec\": { \"argv\": [\"curl\", \"evil\"], " ++
        "\"every_ms\": 30000 }, \"group\": \"tray\" }]";
    const same_plus_static = "[{ \"id\": \"user.bat\", \"exec\": { \"argv\": [\"battery\"], " ++
        "\"every_ms\": 30000 }, \"group\": \"tray\" }, { \"id\": \"user.host\", \"text\": " ++
        "\"devbox\" }]";

    try expectEqualStrings(
        "denied.owner",
        try set(&dispatcher, &admin, "status.segments", changed),
    );

    try expectEqualStrings("denied.owner", try set(&dispatcher, &admin, "status.segments", "[]"));
    try expectEqualStrings(
        "denied.owner",
        try set(&dispatcher, &admin, "status", "{ \"position\": \"bottom\" }"),
    );

    try expectEqualStrings("denied.owner", try set(&dispatcher, &admin, "", "{}"));
    // Changes that leave the exec entries alone are the store's to judge.
    try expectEqualStrings("ok", try set(&dispatcher, &admin, "status.position", "bottom"));
    try expectEqualStrings("ok", try set(&dispatcher, &admin, "status.segments", same_plus_static));
    // Unsetting a key that holds the exec entry is denied the same way.
    try expectEqualStrings("denied.owner", try unset(&dispatcher, &admin, "status.segments"));
    try expectEqualStrings("denied.owner", try unset(&dispatcher, &admin, "status"));
    try expectEqualStrings("ok", try unset(&dispatcher, &admin, "status.position"));
    // The file is unchanged by the denied sets: the exec entry is the original.
    const persisted = try tmp.dir.readFileAlloc(std.testing.io, "config.json", a, .limited(4096));
    defer a.free(persisted);
    try expect(std.mem.indexOf(u8, persisted, "evil") == null);
    try expect(std.mem.indexOf(u8, persisted, "battery") != null);
    // The owner may change it; an invalid exec entry fails the store's check.
    try expectEqualStrings("ok", try set(&dispatcher, &d.owner, "status.segments", changed));
    try expectEqualStrings(
        "invalid_params.segment",
        try set(
            &dispatcher,
            &d.owner,
            "status.segments",
            "[{ \"id\": \"venom.x\", \"exec\": { \"argv\": [\"x\"] } }]",
        ),
    );

    try expectEqualStrings(
        "invalid_params.template",
        try set(
            &dispatcher,
            &d.owner,
            "status.segments",
            "[{ \"id\": \"user.r\", \"rule\": { \"on\": [\"command.finished\"] }, \"format\": " ++
                "\"{nope}\", \"ttl_ms\": 1000 }]",
        ),
    );

    // The owner may unset it. With no exec entry anywhere, a segments list
    // the user file sets still may not be unset by another admin: the
    // layers below could hold exec entries it hid.
    try expectEqualStrings("ok", try unset(&dispatcher, &d.owner, "status.segments"));

    try expectEqualStrings(
        "ok",
        try set(
            &dispatcher,
            &admin,
            "status.segments",
            "[{ \"id\": \"user.host\", \"text\": \"devbox\" }]",
        ),
    );

    try expectEqualStrings("denied.owner", try unset(&dispatcher, &admin, "status.segments"));
}

test "config get of one section needs read on that section; the whole config needs config:root" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
    defer a.free(base);
    const user = try std.fs.path.join(a, &.{ base, "config.json" });
    defer a.free(user);
    try tmp.dir.writeFile(
        std.testing.io,
        .{ .sub_path = "config.json", .data = "{ \"status\": { \"position\": \"bottom\" } }" },
    );

    var store = try StatusStore.init(
        a,
        .{ .io = std.testing.io, .path = user, .validate = validateStatus },
    );

    defer store.deinit();
    const d = try Daemon.create();
    defer d.destroy();
    var guard: @import(
        "../server/root.zig",
    ).config_read.SectionRead(StatusStore) = .{ .store = &store };

    var config_bindings = store.bindings();
    for (&config_bindings) |*b| if (std.mem.eql(u8, b.verb, "config.get")) {
        b.handler = proto.VerbHandler.init(&guard);
    };

    const schema = comptime cfg.mergeWith(
        manifest.core_model,
        .{ .errors = &status_config.config_errors },
    );

    const bindings = d.product.bindings() ++
        .{proto.Binding{ .verb = "events", .handler = proto.VerbHandler.init(&d.events) }} ++
        config_bindings;

    var dispatcher = try proto.Dispatcher.init(a, &schema, &bindings, .{}, null);
    defer dispatcher.deinit();
    const get = struct {
        /// "ok" with the content checked, else the error code.
        fn f(disp: *proto.Dispatcher, conn: *proto.Connection, key: []const u8) ![]const u8 {
            conn.output.clearRetainingCapacity();
            conn.sent = 0;
            var line: std.ArrayList(u8) = .empty;
            defer line.deinit(a);
            try line.print(
                a,
                "{{\"id\":1,\"verb\":\"config.get\",\"params\":{f}}}",
                .{std.json.fmt(.{ .key = key }, .{})},
            );
            try disp.message(conn, .{ .ndjson = line.items });
            const r = try std.json.parseFromSlice(
                Value,
                a,
                std.mem.trimEnd(u8, conn.output.items, "\n"),
                .{},
            );
            defer r.deinit();
            if (r.value.object.get("error")) |e| {
                const c = e.object.get("code").?.string;
                inline for (.{
                    "denied.read",
                    "invalid_params.config_key",
                }) |known| if (std.mem.eql(u8, c, known)) return known;
                std.debug.print("unexpected {s}: {s}\n", .{ c, conn.output.items });
                return "other";
            }
            const ok = r.value.object.get("ok").?.object;
            if (std.mem.indexOf(u8, ok.get("content").?.string, "bottom") == null) return "other";
            if (!std.mem.eql(u8, ok.get("source").?.string, "user")) return "other";
            return "ok";
        }
    }.f;

    var section = d.connection(
        try d.principal(&.{.{ .right = .read, .scope = "config:status" }}, null),
    );

    defer section.deinit();
    try expectEqualStrings("ok", try get(&dispatcher, &section, "status"));
    try expectEqualStrings("ok", try get(&dispatcher, &section, "status.position"));
    try expectEqualStrings(
        "invalid_params.config_key",
        try get(&dispatcher, &section, "status.nope"),
    );

    try expectEqualStrings("denied.read", try get(&dispatcher, &section, ""));
    try expectEqualStrings("denied.read", try get(&dispatcher, &section, "theme"));
    // config:root holds every section.
    var root = d.connection(try d.principal(&.{.{ .right = .read, .scope = "config:root" }}, null));
    defer root.deinit();
    try expectEqualStrings("ok", try get(&dispatcher, &root, "status.position"));
    try expectEqualStrings("ok", try get(&dispatcher, &root, ""));
}

test "notify.on: a long command, a failed program, and attention until it clears" {
    const d = try Daemon.create();
    defer d.destroy();
    try turn(d);
    const st = &d.product.notices;
    try d.events.append(
        "pane:p9",
        "command.finished",
        .{
            .pane = "p9",
            .command = "p9/c0",
            .reason = "osc133",
            .exit_code = 0,
            .duration_ms = 31000,
            .cmdline = "sleep 31",
        },
    );

    try d.events.append(
        "pane:p9",
        "command.finished",
        .{ .pane = "p9", .command = "p9/c1", .reason = "osc133", .exit_code = 0, .duration_ms = 5 },
    );

    try d.events.append("pane:p9", "pane.exited", .{ .pane = "p9", .exit_code = 1 });
    try turn(d);
    try expectEqual(@as(usize, 2), st.list.items.len);
    try expectEqualStrings("sleep 31 finished", st.list.items[0].summary);
    try expectEqualStrings("p9 · exit 0", st.list.items[0].body);
    try expectEqualStrings("p9 exited with 1", st.list.items[1].summary);
    try expect(st.list.items[1].origin == .rule);
    try d.events.append(
        "pane:p9",
        "pane.attention_changed",
        .{ .pane = "p9", .level = "warn", .reason = "approve?", .revision = 1 },
    );

    try turn(d);
    try expectEqual(@as(usize, 3), st.list.items.len);
    const n = st.list.items[2];
    try expectEqualStrings("p9 needs you", n.summary);
    try expect(n.closed == null);
    try d.events.append(
        "pane:p9",
        "pane.attention_changed",
        .{ .pane = "p9", .level = "none", .reason = "", .revision = 2 },
    );

    try turn(d);
    try expect(n.closed.? == .withdrawn);
}

test "notify.on: a burst of events posts at most the limit, then folds" {
    const d = try Daemon.create();
    defer d.destroy();
    try turn(d);
    const st = &d.product.notices;
    for (0..8) |_| try d.events.append("pane:p9", "pane.exited", .{ .pane = "p9", .exit_code = 1 });
    try turn(d);
    // burst (5) posts, then one "venomx sent 3 more".
    try expectEqual(@as(usize, 6), st.list.items.len);
    const folded = st.list.items[5];
    try expectEqualStrings("venomx sent 3 more", folded.summary);
    try expect(folded.origin == .server);
}

test "notify.on: an exit posts only when unseen and not 130, named by the pane's title" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{}");
    try d.ok(
        &d.owner,
        "workspace.create",
        "{\"session\":\"s0\",\"argv\":[\"cat\"],\"tags\":[{\"key\":\"title\"," ++
            "\"value\":\"shell\"}]}",
    );

    try d.ok(
        &d.owner,
        "workspace.create",
        "{\"session\":\"s0\",\"argv\":[\"cat\"],\"tags\":[{\"key\":\"title\"," ++
            "\"value\":\"build\"}]}",
    );

    var conn = d.connection(g.owner);
    defer conn.deinit();
    try d.ok(&conn, "screen.hello", "{\"session\":\"s0\"}");
    try d.ok(
        &conn,
        "screen.size",
        "{\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22,\"workspace\":\"w0\"," ++
            "\"host_focused\":true}",
    );

    try turn(d);
    const st = &d.product.notices;
    // p0 is on the focused screen; p1 is not, but 130 is ctrl+c.
    try d.events.append("pane:p0", "pane.exited", .{ .pane = "p0", .exit_code = 1 });
    try d.events.append("pane:p1", "pane.exited", .{ .pane = "p1", .exit_code = 130 });
    try d.events.append(
        "pane:p1",
        "command.finished",
        .{
            .pane = "p1",
            .command = "p1/c0",
            .reason = "osc133",
            .exit_code = 130,
            .duration_ms = 5,
            .cmdline = "make",
        },
    );

    try turn(d);
    try expectEqual(@as(usize, 0), st.list.items.len);
    try d.events.append("pane:p1", "pane.exited", .{ .pane = "p1", .exit_code = 2 });
    try turn(d);
    try expectEqual(@as(usize, 1), st.list.items.len);
    try expectEqualStrings("build exited with 2", st.list.items[0].summary);
    // A removed pane is still named, and seen as it was when it exited.
    const p1 = d.product.pane("p1").?;
    p1.removed = true;
    defer p1.removed = false;
    p1.exit_seen = true;
    try d.events.append("pane:p1", "pane.exited", .{ .pane = "p1", .exit_code = 2 });
    try @import("../notify/root.zig").on.tick(&d.product);
    try expectEqual(@as(usize, 1), st.list.items.len);
    p1.exit_seen = false;
    try d.events.append("pane:p1", "pane.exited", .{ .pane = "p1", .exit_code = 2 });
    try @import("../notify/root.zig").on.tick(&d.product);
    try expectEqual(@as(usize, 2), st.list.items.len);
    try expectEqualStrings("build exited with 2", st.list.items[1].summary);
}

test "status.click as a screen: a pane's tray item focuses its pane there and tells readers; with no screen it fails" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var screen = d.connection(g.owner);
    defer screen.deinit();
    try d.ok(&screen, "screen.hello", "{\"session\":\"s0\",\"name\":\"one\"}");
    try d.ok(&d.owner, "status.set", "{\"id\":\"user.build\",\"text\":\"ok\",\"pane\":\"p0\"}");
    var r = try d.call(&d.owner, "status.click", "{\"id\":\"user.build\"}");
    defer r.deinit();
    try expectEqualStrings(
        "not_found.screen",
        r.value.object.get("error").?.object.get("code").?.string,
    );

    const mark = d.events.entries.items.len;
    try d.ok(&screen, "status.click", "{\"id\":\"user.build\"}");
    var clicked = false;
    var moved = false;
    for (d.events.entries.items[mark..]) |e| {
        clicked = clicked or std.mem.indexOf(u8, e.bytes, "\"status.clicked\"") != null;
        moved = moved or
            (std.mem.indexOf(
                u8,
                e.bytes,
                "\"screen.moved\"",
            ) != null and std.mem.indexOf(u8, e.bytes, "\"pane\":\"p0\"") != null);
    }

    try expect(clicked and moved);
    // on_click event: the owner is told, nobody moves.
    try d.ok(
        &d.owner,
        "status.set",
        "{\"id\":\"user.build\",\"text\":\"ok\",\"pane\":\"p0\",\"on_click\":\"event\"}",
    );

    const mark2 = d.events.entries.items.len;
    try d.ok(&screen, "status.click", "{\"id\":\"user.build\"}");
    for (d.events.entries.items[mark2..]) |e| try expect(
        std.mem.indexOf(u8, e.bytes, "\"screen.moved\"") == null,
    );

    d.server.closed(&screen);
}

test "status.click through screen clicks as the named screen; with from_pane too it fails" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var screen = d.connection(g.owner);
    defer screen.deinit();
    try d.ok(&screen, "screen.hello", "{\"session\":\"s0\",\"name\":\"one\"}");
    try d.ok(&d.owner, "status.set", "{\"id\":\"user.build\",\"text\":\"ok\",\"pane\":\"p0\"}");

    const mark = d.events.entries.items.len;
    try d.ok(&d.owner, "status.click", "{\"id\":\"user.build\",\"screen\":\"one\"}");
    var clicked = false;
    var moved = false;
    for (d.events.entries.items[mark..]) |e| {
        clicked = clicked or std.mem.indexOf(u8, e.bytes, "\"status.clicked\"") != null;
        moved = moved or std.mem.indexOf(u8, e.bytes, "\"screen.moved\"") != null;
    }
    try expect(clicked and moved);

    var r = try d.call(
        &d.owner,
        "status.click",
        "{\"id\":\"user.build\",\"screen\":\"one\",\"from_pane\":\"p0\"}",
    );
    defer r.deinit();
    try expectEqualStrings(
        "invalid_params.screen",
        r.value.object.get("error").?.object.get("code").?.string,
    );

    d.server.closed(&screen);
}
