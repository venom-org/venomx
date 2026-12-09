//! Pane tag cases: who owns a pane's tags, their limits, events and
//! snapshot, the `app` tag a pane gets from its program, and how an
//! owner-created pane reads in grant.list. A real `Product` and dispatcher
//! run in process. The harness is `testing/harness.zig`.

const std = @import("std");
const proto = @import("proto");
const g = proto.grants;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const topology = harness.topology;

test "an owner-created pane reads as venomx in grant.list, and gains nothing from it" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const pane_id = d.product.pane("p0").?.principal;
    // Its program may exit at any moment; keep the principal live regardless.
    d.registry.entries.items[@intCast(pane_id)].root = null;
    // grant.list, the surface the grant rules are checked against.
    var listed = try d.call(&d.owner, "grant.list", "{}");
    defer listed.deinit();
    var buf: [24]u8 = undefined;
    const name = g.name(pane_id, &buf);
    var found = false;
    for (listed.value.object.get("ok").?.object.get("principals").?.array.items) |entry| {
        if (!std.mem.eql(u8, entry.object.get("principal").?.string, name)) continue;
        found = true;
        try expectEqualStrings("pane", entry.object.get("kind").?.string);
        try expectEqualStrings("venomx", entry.object.get("namespace").?.string);
    }

    try expect(found);
    // The default rights are unchanged: nothing is reachable through the namespace.
    const rights = d.registry.get(pane_id).?.grants;
    try expectEqual(d.registry.policy.interactive.len, rights.len);
    for (d.registry.policy.interactive, rights) |want, got| {
        try expectEqual(want.right, got.right);
        try expectEqualStrings(want.scope, got.scope);
    }

    var pane = d.connection(pane_id);
    defer pane.deinit();
    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "status.set", "{\"id\":\"user.x\",\"text\":\"x\"}"),
    );

    // Even with write on server:root, venomx.* stays reserved and other
    // namespaces stay closed. user.* stays open, as it was when the pane read as user.
    const write_root = [_]g.Grant{.{ .right = .write, .scope = "server:root" }};

    d.registry.entries.items[@intCast(pane_id)].grants = &write_root;
    try expectEqualStrings(
        "denied.namespace",
        try d.code(&pane, "status.set", "{\"id\":\"venomx.clock\",\"text\":\"x\"}"),
    );

    try expectEqualStrings(
        "denied.namespace",
        try d.code(&pane, "status.set", "{\"id\":\"venom.agents\",\"text\":\"x\"}"),
    );

    try expectEqualStrings(
        "ok",
        try d.code(&pane, "status.set", "{\"id\":\"user.note\",\"text\":\"x\"}"),
    );

    // A token the owner issues without a namespace is still `user`.
    try expectEqualStrings("user", d.registry.namespaceOf(try d.principal(&.{}, null)));
}

/// venom's connection, with write, spawn and read everywhere, after it
/// split p1 into p3 tagged role=control. The caller deinits it.
fn venomSplit(d: *Daemon) !proto.Connection {
    const venom = try d.principal(
        &.{
            .{ .right = .write, .scope = "*" },
            .{ .right = .spawn, .scope = "*" },
            .{ .right = .read, .scope = "*" },
        },
        "venom",
    );

    var conn = d.connection(venom);
    errdefer conn.deinit();
    try d.ok(
        &conn,
        "pane.split",
        "{\"pane\":\"p1\",\"axis\":\"rows\",\"argv\":[\"true\"],\"tags\":[{\"key\":\"role\"," ++
            "\"value\":\"control\"}]}",
    );
    return conn;
}

/// venom tags p3 group=thread-7 and drops its role.
const tag_thread =
    "{\"pane\":\"p3\",\"set\":[{\"key\":\"group\",\"value\":\"thread-7\"}],\"unset\":[\"role\"]}";

test "pane tags: owner from the creator's namespace and read-only; keys checked, 16 at most" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    var conn = try venomSplit(d);
    defer conn.deinit();
    try expectEqualStrings("venomx", d.product.pane("p0").?.tags.get("owner").?);
    try expectEqualStrings("venom", d.product.pane("p3").?.tags.get("owner").?);
    try expectEqualStrings("control", d.product.pane("p3").?.tags.get("role").?);
    const refused = [_]struct { []const u8, []const u8 }{
        .{ "pane.tag", "{\"pane\":\"p3\",\"set\":[{\"key\":\"owner\",\"value\":\"me\"}]}" },
        .{ "pane.tag", "{\"pane\":\"p3\",\"unset\":[\"owner\"]}" },
        .{ "pane.tag", "{\"pane\":\"p3\",\"set\":[{\"key\":\"Bad\",\"value\":\"x\"}]}" },
        .{
            "pane.split",
            "{\"pane\":\"p1\",\"axis\":\"rows\",\"argv\":[\"true\"]," ++
                "\"tags\":[{\"key\":\"owner\",\"value\":\"x\"}]}",
        },
    };
    for (refused) |r| try d.expectCode(&conn, r[0], r[1], "invalid_params.tags");

    // 16 tags at most, owner included.
    var many: std.ArrayList(u8) = .empty;
    defer many.deinit(a);
    try many.appendSlice(a, "{\"pane\":\"p3\",\"set\":[");
    for (0..15) |i| try many.print(
        a,
        "{s}{{\"key\":\"k{d}\",\"value\":\"v\"}}",
        .{ if (i > 0) "," else "", i },
    );

    try many.appendSlice(a, "]}");
    try d.expectCode(&conn, "pane.tag", many.items, "invalid_params.tags");
}

test "a pane tag change emits pane.tags_changed once; pane.list and the snapshot carry it" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    var conn = try venomSplit(d);
    defer conn.deinit();
    const high = d.events.high;
    try d.ok(&conn, "pane.tag", tag_thread);
    try expectEqual(high + 1, d.events.high);
    // An unchanged tag map emits nothing.
    try d.ok(
        &conn,
        "pane.tag",
        "{\"pane\":\"p3\",\"set\":[{\"key\":\"group\",\"value\":\"thread-7\"}]}",
    );

    try expectEqual(high + 1, d.events.high);
    const last = d.events.entries.items[d.events.entries.items.len - 1].bytes;
    try expect(std.mem.indexOf(u8, last, "\"type\":\"pane.tags_changed\"") != null);
    try expect(std.mem.indexOf(u8, last, "\"revision\":1") != null);
    var list = try d.call(&d.owner, "pane.list", "{}");
    defer list.deinit();
    try expect(
        std.mem.indexOf(
            u8,
            d.owner.output.items,
            "{\"key\":\"group\",\"value\":\"thread-7\"},{\"key\":\"owner\",\"value\":\"venom\"}",
        ) != null,
    );

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var found = false;
    for (try d.product.capture(arena.allocator())) |e| if (std.mem.eql(u8, e.resource, "pane:p3")) {
        found = std.mem.indexOf(u8, e.content, "thread-7") != null;
    };

    try expect(found);
}

test "a screen sees pane tags through `when`: the segment shows only on p3" {
    var scene = try harness.Scene.initWith(.{
        .size = .{ .cols = 100, .rows = 12 },
        .sync = false,
    });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    var conn = try venomSplit(d);
    defer conn.deinit();
    try d.ok(&conn, "pane.tag", tag_thread);
    try d.ok(
        &conn,
        "status.set",
        "{\"id\":\"venom.thread\",\"text\":\"thread-7 view\",\"when\":[{\"key\":\"group\"," ++
            "\"value\":\"thread-7\"}]}",
    );

    try c.sync(d);
    const before = try c.status();
    defer a.free(before);
    try expect(std.mem.indexOf(u8, before, "thread-7 view") == null);
    try c.app.run(.{ .local = .focus_next });
    try c.app.run(.{ .local = .focus_next });
    try expectEqualStrings("p3", c.app.focus.?);
    const after = try c.status();
    defer a.free(after);
    try expect(std.mem.indexOf(u8, after, "thread-7 view") != null);
}

test "pane.created carries tags: a screen attached before a tagged pane matches its `when` table" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const venom = try d.principal(
        &.{
            .{ .right = .write, .scope = "*" },
            .{ .right = .spawn, .scope = "*" },
            .{ .right = .read, .scope = "*" },
        },
        "venom",
    );

    var conn = d.connection(venom);
    defer conn.deinit();
    try d.ok(
        &conn,
        "status.set",
        "{\"id\":\"venom.thread\",\"text\":\"thread-9 view\",\"when\":[{\"key\":\"group\"," ++
            "\"value\":\"thread-9\"}]}",
    );

    // The screen attaches first; the tagged pane appears afterwards.
    var c = try Screen.init(100, 12);
    defer c.deinit();
    try c.sync(d);
    const high = d.events.high;
    try d.ok(
        &conn,
        "pane.split",
        "{\"pane\":\"p1\",\"axis\":\"rows\",\"argv\":[\"true\"],\"tags\":[{\"key\":\"group\"," ++
            "\"value\":\"thread-9\"}]}",
    );

    // No pane.tags_changed follows: pane.created alone carries the tags.
    for (d.events.entries.items[@intCast(high)..]) |e| try expect(
        std.mem.indexOf(u8, e.bytes, "pane.tags_changed") == null,
    );

    try c.sync(d);
    try c.app.run(.{ .local = .focus_next });
    try c.app.run(.{ .local = .focus_next });
    try expectEqualStrings("p3", c.app.focus.?);
    const shown = try c.status();
    defer a.free(shown);
    try expect(std.mem.indexOf(u8, shown, "thread-9 view") != null);
}

test "a pane without an app tag gets its program's name; a given one is kept" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    try d.ok(
        &d.owner,
        "workspace.create",
        "{\"session\":\"s0\",\"program\":\"true\",\"argv\":[\"-zsh\"]}",
    );

    try expectEqualStrings("zsh", d.product.panes.items[0].tags.get("app").?);
    try d.ok(
        &d.owner,
        "pane.split",
        "{\"pane\":\"p0\",\"axis\":\"cols\",\"program\":\"true\",\"argv\":[\"/usr/bin/nvim\"]," ++
            "\"tags\":[{\"key\":\"app\",\"value\":\"notes\"}]}",
    );

    try expectEqualStrings("notes", d.product.panes.items[1].tags.get("app").?);
    // Without app, a creation call keeps a slot free for it.
    var pairs: std.ArrayList(u8) = .empty;
    defer pairs.deinit(a);
    for (0..15) |i| try pairs.print(
        a,
        "{s}{{\"key\":\"k{d}\",\"value\":\"v\"}}",
        .{ if (i == 0) "" else ",", i },
    );

    const full = try std.fmt.allocPrint(
        a,
        "{{\"pane\":\"p0\",\"axis\":\"cols\",\"program\":\"true\",\"argv\":[\"sh\"]," ++
            "\"tags\":[{s}]}}",
        .{pairs.items},
    );

    defer a.free(full);
    try expectEqualStrings("invalid_params.tags", try d.code(&d.owner, "pane.split", full));
}
