//! Screen cases: `screen.hello`, `screen.size`, `screen.list`,
//! `screen.show`, `screen.focus` and `screen.switch`, the `screens` config
//! (order, swap and mirror, pins), screen tickets and the handoff after a
//! move. A real `Product` and dispatcher run in process; screens are
//! `attach` Apps fed the daemon's own event log and answered through the
//! dispatcher under their own connection.

const std = @import("std");
const stream_capability = @import("../core/root.zig").version.stream_capability;
const proto = @import("proto");
const cfg = @import("cfg");
const cli = @import("cli");
const term = @import("venom-term");
const g = proto.grants;
const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const okValue = harness.okValue;
const mint = harness.mint;
const floats = @import("floats.zig");
const screens_mod = @import("screens.zig");
const keys = @import("../core/root.zig").keys;
const Product = @import("product.zig").Product;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Value = std.json.Value;

test "a {ticket} moves its screen: screen.focus to a pane in another workspace, screen.switch to another session, single use" {
    var scene = try harness.Scene.initWith(.{ .sync = false });
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;
    const one_conn = &scene.conn;
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try one.sync(d);
    try expectEqualStrings("w0", one.app.active.?);
    var widget = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "widget"));
    defer widget.deinit();
    const argv = [_][]const u8{ "venom", "jump", "{ticket}" };
    try one.app.runTarget(.{ .exec = &argv });
    try harness.answer(d, one_conn, &one.app, .{ .keys_list = false });
    const x = one.app.execs.orderedRemove(0);
    defer x.deinit(a);
    const params = try std.fmt.allocPrint(
        a,
        "{{\"ticket\":\"{s}\",\"pane\":\"p2\"}}",
        .{x.argv[2]},
    );

    defer a.free(params);
    var moved = try okValue(d, &widget, "screen.focus", params);
    moved.deinit();
    try one.sync(d);
    try expectEqualStrings("w1", one.app.active.?);
    try expectEqualStrings("p2", one.app.focus.?);
    // Single use.
    try d.expectCode(&widget, "screen.focus", params, "denied.screen_ticket");
    // screen.switch re-attaches the screen to another session.
    try one.app.runTarget(.{ .exec = &argv });
    try harness.answer(d, one_conn, &one.app, .{ .keys_list = false });
    const y = one.app.execs.orderedRemove(0);
    defer y.deinit(a);
    const sw = try std.fmt.allocPrint(a, "{{\"ticket\":\"{s}\",\"session\":\"s1\"}}", .{y.argv[2]});
    defer a.free(sw);
    var switched = try okValue(d, &widget, "screen.switch", sw);
    switched.deinit();
    try one.sync(d);
    try expectEqualStrings("s1", one.app.switch_to.?);
}

test "screen.hello names the screen in a session with no workspace, and a closed screen's record is pruned" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"empty\"}");
    var conn = d.connection(g.owner);
    defer conn.deinit();
    // Only a screen mints tickets; one needs a workspace, screen.hello does not.
    try d.expectCode(&conn, "screen.ticket", "{\"session\":\"s0\"}", "denied.screen");
    var first = try okValue(d, &conn, "screen.hello", "{\"session\":\"s0\"}");
    defer first.deinit();
    try d.expectCode(&conn, "screen.ticket", "{\"session\":\"s0\"}", "not_found.workspace");
    var again = try okValue(d, &conn, "screen.hello", "{\"session\":\"s0\"}");
    defer again.deinit();
    try expectEqualStrings(
        first.value.object.get("ok").?.object.get("screen").?.string,
        again.value.object.get("ok").?.object.get("screen").?.string,
    );
    try expectEqual(@as(usize, 1), d.product.screens.all.items.len);
    d.server.closed(&conn);
    screens_mod.tick(&d.product);
    try expectEqual(@as(usize, 0), d.product.screens.all.items.len);
}

test "screen.hello start: screens joining in a row start on different workspaces, the last on a new one" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var one = d.connection(g.owner);
    defer one.deinit();
    var two = d.connection(g.owner);
    defer two.deinit();
    var three = d.connection(g.owner);
    defer three.deinit();
    const starts = [_][]const u8{ "w0", "w1", "w2" };
    for ([_]*proto.Connection{ &one, &two, &three }, starts) |conn, want| {
        var r = try okValue(d, conn, "screen.hello", "{\"session\":\"s0\",\"start\":true}");
        defer r.deinit();
        try expectEqualStrings(want, r.value.object.get("ok").?.object.get("start").?.string);
        try expectEqualStrings(want, d.product.screens.of(conn).?.workspace);
    }
    // Every one was shown: the third got a new, empty workspace 3.
    try expectEqual(@as(?u32, 3), numberOf(d, "w2"));
    d.server.closed(&one);
    d.server.closed(&two);
    d.server.closed(&three);
}

test "screen.hello start: screens joining a session with no workspace each get a new one" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"empty\"}");
    var one = d.connection(g.owner);
    defer one.deinit();
    var two = d.connection(g.owner);
    defer two.deinit();
    const starts = [_][]const u8{ "w0", "w1" };
    for ([_]*proto.Connection{ &one, &two }, starts, 1..) |conn, want, n| {
        var r = try okValue(d, conn, "screen.hello", "{\"session\":\"s0\",\"start\":true}");
        defer r.deinit();
        try expectEqualStrings(want, r.value.object.get("ok").?.object.get("start").?.string);
        try expectEqualStrings(want, d.product.screens.of(conn).?.workspace);
        try expectEqual(@as(?u32, @intCast(n)), numberOf(d, want));
    }
    d.server.closed(&one);
    d.server.closed(&two);
}

fn eventsSince(d: *Daemon, mark: usize, kind: []const u8) usize {
    var n: usize = 0;
    for (d.events.entries.items[mark..]) |e| {
        if (std.mem.indexOf(u8, e.bytes, kind) != null) n += 1;
    }
    return n;
}

test "screen.list shows attached screens; screen.attached and screen.detached report them and the snapshot holds them" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    const mark = d.events.entries.items.len;
    var left = d.connection(g.owner);
    defer left.deinit();
    var bare = d.connection(g.owner);
    defer bare.deinit();
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&bare, "screen.hello", "{}");
    try d.expectCode(&bare, "screen.hello", "{\"name\":\"a\\u0007b\"}", "invalid_params.name");
    try d.ok(
        &left,
        "screen.size",
        "{\"workspace\":\"w1\",\"cols\":120,\"rows\":40,\"area_cols\":120,\"area_rows\":38}",
    );

    try expectEqual(@as(usize, 2), eventsSince(d, mark, "\"screen.attached\""));
    {
        var r = try okValue(d, &d.owner, "screen.list", "{}");
        defer r.deinit();
        const items = r.value.object.get("ok").?.object.get("screens").?.array.items;
        try expectEqual(@as(usize, 2), items.len);
        const x = items[0].object;
        try expectEqualStrings("scr0", x.get("screen").?.string);
        try expectEqualStrings("left", x.get("name").?.string);
        try expectEqualStrings("s0", x.get("session").?.string);
        try expectEqualStrings("w1", x.get("workspace").?.string);
        try expectEqual(@as(i64, 120), x.get("cols").?.integer);
        try expectEqual(@as(i64, 40), x.get("rows").?.integer);
        try expectEqualStrings("1", items[1].object.get("name").?.string);
    }

    {
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        var screens: usize = 0;
        for (try d.product.capture(arena.allocator())) |e| {
            if (std.mem.eql(u8, e.entity_type, "screen")) screens += 1;
        }
        try expectEqual(@as(usize, 2), screens);
    }

    // A pane scoped to another session sees neither screen.
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    var app = d.connection(try d.principal(&.{.{ .right = .read, .scope = "session:s1" }}, null));
    defer app.deinit();
    {
        var r = try okValue(d, &app, "screen.list", "{}");
        defer r.deinit();
        try expectEqual(
            @as(usize, 0),
            r.value.object.get("ok").?.object.get("screens").?.array.items.len,
        );
    }

    d.server.closed(&left);
    screens_mod.tick(&d.product);
    try expectEqual(@as(usize, 1), eventsSince(d, mark, "\"screen.detached\""));
    var r = try okValue(d, &d.owner, "screen.list", "{}");
    defer r.deinit();
    try expectEqual(
        @as(usize, 1),
        r.value.object.get("ok").?.object.get("screens").?.array.items.len,
    );

    d.server.closed(&bare);
}

test "screen.size reports focus: screen.list and pane.list show it, screen.focus_changed fires only on a change" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var left = d.connection(g.owner);
    defer left.deinit();
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    const mark = d.events.entries.items.len;
    const at = "{\"workspace\":\"w0\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22";
    try d.ok(&left, "screen.size", at ++ ",\"pane\":\"p1\"}");
    try d.ok(&left, "screen.size", at ++ ",\"pane\":\"p1\",\"host_focused\":true}");
    try expectEqual(@as(usize, 1), eventsSince(d, mark, "\"screen.focus_changed\""));
    {
        var r = try okValue(d, &d.owner, "screen.list", "{}");
        defer r.deinit();
        const x = r.value.object.get("ok").?.object.get("screens").?.array.items[0].object;
        try expectEqualStrings("p1", x.get("pane").?.string);
        try expect(x.get("host_focused").?.bool);
    }

    {
        var r = try okValue(d, &d.owner, "pane.list", "{}");
        defer r.deinit();
        for (r.value.object.get("ok").?.object.get("panes").?.array.items) |item| {
            const by = item.object.get("focused_by");
            if (std.mem.eql(u8, item.object.get("pane").?.string, "p1")) {
                try expectEqualStrings("scr0", by.?.array.items[0].string);
            } else try expect(by == null);
        }
    }

    // Host focus out, then no pane: each fires once.
    try d.ok(&left, "screen.size", at ++ ",\"pane\":\"p1\",\"host_focused\":false}");
    try d.ok(&left, "screen.size", at ++ ",\"host_focused\":false}");
    try expectEqual(@as(usize, 3), eventsSince(d, mark, "\"screen.focus_changed\""));
    var r = try okValue(d, &d.owner, "screen.list", "{}");
    defer r.deinit();
    const x = r.value.object.get("ok").?.object.get("screens").?.array.items[0].object;
    try expect(x.get("pane") == null);
    try expect(!x.get("host_focused").?.bool);
    d.server.closed(&left);
}

test "screen.size reports zoom and the key map: screen.list shows each, its event fires only on a change" {
    const cases = [_]struct { field: []const u8, value: []const u8, event: []const u8 }{
        .{ .field = "zoom", .value = "p1", .event = "\"screen.zoom_changed\"" },
        .{ .field = "map", .value = "resize", .event = "\"screen.map_changed\"" },
    };
    for (cases) |c| {
        const d = try Daemon.create();
        defer d.destroy();
        try harness.topology(d);
        var left = d.connection(g.owner);
        defer left.deinit();
        defer d.server.closed(&left);
        try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
        const at = "{\"workspace\":\"w0\",\"cols\":80,\"rows\":24,\"area_cols\":80," ++
            "\"area_rows\":22,\"pane\":\"p1\"";
        try d.ok(&left, "screen.size", at ++ "}");
        const mark = d.events.entries.items.len;
        const set = try std.fmt.allocPrint(a, "{s},\"{s}\":\"{s}\"}}", .{ at, c.field, c.value });
        defer a.free(set);
        try d.ok(&left, "screen.size", set);
        try d.ok(&left, "screen.size", set);
        try expectEqual(@as(usize, 1), eventsSince(d, mark, c.event));
        try expectEqual(@as(usize, 0), eventsSince(d, mark, "\"screen.focus_changed\""));
        {
            var r = try okValue(d, &d.owner, "screen.list", "{}");
            defer r.deinit();
            const x = r.value.object.get("ok").?.object.get("screens").?.array.items[0].object;
            try expectEqualStrings(c.value, x.get(c.field).?.string);
        }
        // Clearing it fires once more.
        try d.ok(&left, "screen.size", at ++ "}");
        try expectEqual(@as(usize, 2), eventsSince(d, mark, c.event));
        var r = try okValue(d, &d.owner, "screen.list", "{}");
        defer r.deinit();
        const x = r.value.object.get("ok").?.object.get("screens").?.array.items[0].object;
        try expect(x.get(c.field) == null or x.get(c.field).? == .null);
    }
}

test "a pane has focus while any connected screen focuses it with host focus" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    const p = &d.product;
    const at = "{\"workspace\":\"w0\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22";
    try expect(!screens_mod.paneFocused(p, "p1"));
    try d.ok(&left, "screen.size", at ++ ",\"pane\":\"p1\",\"host_focused\":false}");
    try expect(!screens_mod.paneFocused(p, "p1"));
    try d.ok(&right, "screen.size", at ++ ",\"pane\":\"p1\"}");
    try expect(screens_mod.paneFocused(p, "p1") and !screens_mod.paneFocused(p, "p0"));
    try d.ok(&right, "screen.size", at ++ ",\"pane\":\"p0\"}");
    try expect(!screens_mod.paneFocused(p, "p1") and screens_mod.paneFocused(p, "p0"));
    try d.ok(&left, "screen.size", at ++ ",\"pane\":\"p1\"}");
    try expect(screens_mod.paneFocused(p, "p1"));
    // The host terminal loses focus, or the screen goes.
    try d.ok(&left, "screen.size", at ++ ",\"pane\":\"p1\",\"host_focused\":false}");
    try expect(!screens_mod.paneFocused(p, "p1"));
    d.server.closed(&right);
    try expect(!screens_mod.paneFocused(p, "p0"));
    d.server.closed(&left);
}

test "screen.show puts a workspace on a screen in place and fires screen.workspace_changed; a {ticket} bind does it for the pressing screen" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;
    const conn = &scene.conn;
    try expectEqualStrings("w0", one.app.active.?);
    try d.ok(conn, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    one.app.screen_id = try a.dupe(u8, "scr0");
    try d.ok(
        conn,
        "screen.size",
        "{\"workspace\":\"w0\",\"cols\":100,\"rows\":32,\"area_cols\":100,\"area_rows\":30}",
    );

    const mark = d.events.entries.items.len;
    // Another program puts w1 on the screen named right.
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"right\",\"workspace\":\"2\"}");
    try expectEqual(@as(usize, 1), eventsSince(d, mark, "\"screen.workspace_changed\""));
    {
        var r = try okValue(d, &d.owner, "screen.list", "{}");
        defer r.deinit();
        const x = r.value.object.get("ok").?.object.get("screens").?.array.items[0].object;
        try expectEqualStrings("s0", x.get("session").?.string);
        try expectEqualStrings("w1", x.get("workspace").?.string);
    }

    // The screen shows it with no reconnect, and does not report it back.
    try one.sync(d);
    try expectEqualStrings("w1", one.app.active.?);
    try expect(one.app.quit == null);
    try harness.answer(d, conn, &one.app, .{ .keys_list = false });
    try expectEqual(@as(usize, 1), eventsSince(d, mark, "\"screen.workspace_changed\""));
    // Showing what it shows changes nothing.
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"scr0\",\"workspace\":\"w1\"}");
    try expectEqual(@as(usize, 1), eventsSince(d, mark, "\"screen.workspace_changed\""));
    // A key bound to screen.show with {ticket} moves the pressing screen.
    var args = try std.json.parseFromSlice(
        Value,
        a,
        "{\"ticket\":\"{ticket}\",\"workspace\":\"w0\"}",
        .{},
    );

    defer args.deinit();
    try one.app.runTarget(.{ .do = .{ .name = "screen.show", .args = args.value } });
    try harness.answer(d, conn, &one.app, .{ .keys_list = false });
    try one.sync(d);
    try expectEqualStrings("w0", one.app.active.?);
    try expectEqual(@as(usize, 2), eventsSince(d, mark, "\"screen.workspace_changed\""));
    // The screen's own switch keys go through screen.show too.
    try one.app.runTarget(.{ .do = .{ .name = "workspace-next" } });
    try expectEqualStrings("w0", one.app.active.?);
    try harness.answer(d, conn, &one.app, .{ .keys_list = false });
    try one.sync(d);
    try expectEqualStrings("w1", one.app.active.?);
    try expectEqual(@as(usize, 3), eventsSince(d, mark, "\"screen.workspace_changed\""));
    // Refused: no screen named, an unknown one, a workspace of another session.
    try d.expectCode(&d.owner, "screen.show", "{\"workspace\":\"w0\"}", "invalid_params.screen");
    try d.expectCode(
        &d.owner,
        "screen.show",
        "{\"screen\":\"left\",\"workspace\":\"w0\"}",
        "not_found.screen",
    );

    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\"}");
    try d.expectCode(
        &d.owner,
        "screen.show",
        "{\"screen\":\"right\",\"workspace\":\"w2\"}",
        "conflict.session",
    );

    d.server.closed(conn);
}

/// What screen `name` shows, from `screen.list`.
fn showsOn(d: *Daemon, name: []const u8, buf: []u8) ![]const u8 {
    var r = try okValue(d, &d.owner, "screen.list", "{}");
    defer r.deinit();
    for (r.value.object.get("ok").?.object.get("screens").?.array.items) |x| if (std.mem.eql(
        u8,
        x.object.get("name").?.string,
        name,
    )) {
        const w = x.object.get("workspace").?.string;
        @memcpy(buf[0..w.len], w);
        return buf[0..w.len];
    };
    return error.TestUnexpectedResult;
}

fn expectShows(d: *Daemon, name: []const u8, want: []const u8) !void {
    var buf: [32]u8 = undefined;
    try expectEqualStrings(want, try showsOn(d, name, &buf));
}

test "screens.same_workspace: a workspace another screen of the session shows swaps; mirror shows it on both; other sessions stay" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\"}");
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    var far = d.connection(g.owner);
    defer far.deinit();
    const size = ",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22";
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    try d.ok(&far, "screen.hello", "{\"session\":\"s1\",\"name\":\"far\"}");
    try d.ok(&left, "screen.size", "{\"workspace\":\"w0\"" ++ size ++ "}");
    try d.ok(&right, "screen.size", "{\"workspace\":\"w1\"" ++ size ++ "}");
    try d.ok(&far, "screen.size", "{\"workspace\":\"w2\"" ++ size ++ "}");
    // The right screen asks for the left one's workspace: they swap.
    const mark = d.events.entries.items.len;
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"right\",\"workspace\":\"w0\"}");
    try expectEqual(@as(usize, 2), eventsSince(d, mark, "\"screen.workspace_changed\""));
    try expectShows(d, "right", "w0");
    try expectShows(d, "left", "w1");
    try expectShows(d, "far", "w2");
    // A report the left screen sent before it learnt of the swap is stale.
    try d.ok(&left, "screen.size", "{\"workspace\":\"w0\",\"was\":\"w0\"" ++ size ++ "}");
    try expectShows(d, "left", "w1");
    try expectShows(d, "right", "w0");
    // A number nobody uses makes an empty workspace on the screen.
    {
        var r = try okValue(
            d,
            &d.owner,
            "screen.show",
            "{\"screen\":\"left\",\"workspace\":\"7\"}",
        );
        defer r.deinit();
        const ok = r.value.object.get("ok").?.object;
        try expect(ok.get("created").?.bool);
        try expectEqual(@as(i64, 7), ok.get("number").?.integer);
        try expectShows(d, "left", ok.get("workspace").?.string);
    }

    // The workspace number of one the right screen shows swaps too.
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"left\",\"workspace\":\"1\"}");
    try expectShows(d, "left", "w0");
    try expectShows(d, "right", "w3");
    // A screen that went to a workspace by itself (screen.size) swaps as well.
    try d.ok(&right, "screen.size", "{\"workspace\":\"w0\",\"was\":\"w3\"" ++ size ++ "}");
    try expectShows(d, "right", "w0");
    try expectShows(d, "left", "w3");
    // mirror: both show it, as before.
    d.product.screens.config.same_workspace = .mirror;
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"left\",\"workspace\":\"w0\"}");
    try expectShows(d, "left", "w0");
    try expectShows(d, "right", "w0");
    try expectShows(d, "far", "w2");
    d.server.closed(&left);
    d.server.closed(&right);
    d.server.closed(&far);
}

test "screens.pins: a pinned workspace goes to its screen; a screen (param or rule) places pane.open" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    const pins = [_]cfg.Map(screens_mod.Pin).Entry{
        .{ .name = "left", .value = .{ .workspaces = &.{"1"} } },
        .{ .name = "right", .value = .{ .workspaces = &.{ "4", "5" }, .default = "4" } },
    };

    d.product.screens.config.pins = .{ .entries = &pins };
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    const size = ",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22";
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");

    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&left, "screen.size", "{\"workspace\":\"w0\"" ++ size ++ "}");
    try d.ok(&right, "screen.size", "{\"workspace\":\"w1\"" ++ size ++ "}");
    // Asking for 4 on the left screen puts it on the right one instead.
    {
        var r = try okValue(
            d,
            &d.owner,
            "screen.show",
            "{\"screen\":\"left\",\"workspace\":\"4\"}",
        );
        defer r.deinit();
        try expectEqualStrings(
            "scr0",
            r.value.object.get("ok").?.object.get("screens").?.array.items[0].string,
        );
    }

    try expectShows(d, "left", "w0");
    try expectShows(d, "right", "w2");
    // An unpinned workspace still goes where it is asked.
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"left\",\"workspace\":\"7\"}");
    try expectShows(d, "left", "w3");
    try expectShows(d, "right", "w2");
    // pane.open on a screen: the workspace it shows, by param or by rule.
    {
        var r = try okValue(d, &d.owner, "pane.open", "{\"argv\":[\"true\"],\"screen\":\"right\"}");
        defer r.deinit();
        try expectEqualStrings("w2", r.value.object.get("ok").?.object.get("workspace").?.string);
    }

    try d.ok(
        &d.owner,
        "rule.set",
        "{\"id\":\"user.mon\",\"when\":{\"app\":\"mon\"},\"screen\":\"right\",\"workspace\":\"2\"}",
    );

    const mon = "{\"argv\":[\"true\"],\"tags\":[{\"key\":\"app\",\"value\":\"mon\"}]";
    {
        var r = try okValue(d, &d.owner, "pane.open", mon ++ "}");
        defer r.deinit();
        try expectEqualStrings("w2", r.value.object.get("ok").?.object.get("workspace").?.string);
    }

    // The screen param beats the rule's.
    {
        var r = try okValue(d, &d.owner, "pane.open", mon ++ ",\"screen\":\"left\"}");
        defer r.deinit();
        try expectEqualStrings("w3", r.value.object.get("ok").?.object.get("workspace").?.string);
    }

    // A screen that is not attached is ignored: the rule's workspace applies,
    // and the pin no longer moves anything.
    d.server.closed(&right);

    {
        var r = try okValue(d, &d.owner, "pane.open", mon ++ "}");
        defer r.deinit();
        try expectEqualStrings("w1", r.value.object.get("ok").?.object.get("workspace").?.string);
    }

    try d.ok(&d.owner, "screen.show", "{\"screen\":\"left\",\"workspace\":\"4\"}");
    try expectShows(d, "left", "w2");
    d.server.closed(&left);
}

test "screens.pins: a screen going to a workspace pinned elsewhere by itself or by screen.focus moves the pinned one; a blocked swap goes to a free workspace" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    const pins = [_]cfg.Map(screens_mod.Pin).Entry{
        .{ .name = "left", .value = .{ .workspaces = &.{ "1", "2" } } },
        .{ .name = "right", .value = .{ .workspaces = &.{ "4", "5" }, .default = "4" } },
    };

    d.product.screens.config.pins = .{ .entries = &pins };
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    const size = ",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22";
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    try d.ok(&left, "screen.size", "{\"workspace\":\"w0\"" ++ size ++ "}");
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"right\",\"workspace\":\"4\"}");
    try expectShows(d, "right", "w2");
    // The right screen went to 2 (pinned left) by itself, focusing p2:
    // the left screen goes there and focuses it, the right one stays.
    const mark = d.events.entries.items.len;

    try d.ok(
        &right,
        "screen.size",
        "{\"workspace\":\"w1\",\"was\":\"w2\",\"pane\":\"p2\"" ++ size ++ "}",
    );

    try expectShows(d, "left", "w1");
    try expectShows(d, "right", "w2");
    try expectEqual(@as(usize, 2), eventsSince(d, mark, "\"screen.workspace_changed\""));
    try expectEqual(@as(usize, 1), eventsSince(d, mark, "\"screen.moved\""));
    // screen.focus on a pane of 1 (pinned left) moves the left screen.
    {
        var r = try okValue(d, &d.owner, "screen.focus", "{\"screen\":\"right\",\"pane\":\"p0\"}");
        defer r.deinit();
        const moved = r.value.object.get("ok").?.object.get("screens").?.array.items;
        try expectEqual(@as(usize, 1), moved.len);
        try expectEqualStrings("scr0", moved[0].string);
    }

    // The right screen goes to 7; the left one (on 2, pinned to it) then
    // asks for 7: 2 is not handed over, the right screen goes to its
    // default 4, which nobody shows.
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"right\",\"workspace\":\"7\"}");

    try expectShows(d, "right", "w3");
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"left\",\"workspace\":\"7\"}");
    try expectShows(d, "left", "w3");
    try expectShows(d, "right", "w2");
    // Again from the right screen on 4 (pinned to it): the left one goes
    // to the lowest workspace nobody shows and not pinned elsewhere, 1.
    try d.ok(&d.owner, "screen.show", "{\"screen\":\"right\",\"workspace\":\"7\"}");

    try expectShows(d, "right", "w3");
    try expectShows(d, "left", "w0");
    d.server.closed(&left);
    d.server.closed(&right);
}

test "screens.pins: two screens sent to new workspaces in one call get different numbers" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    var third = d.connection(g.owner);
    defer third.deinit();
    const size = ",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22";
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    try d.ok(&third, "screen.hello", "{\"session\":\"s0\",\"name\":\"third\"}");
    try d.ok(&left, "screen.size", "{\"workspace\":\"w0\"" ++ size ++ "}");
    try d.ok(&third, "screen.size", "{\"workspace\":\"w1\"" ++ size ++ "}");
    // Both workspaces are pinned left; the right screen shows none yet.
    const pins = [_]cfg.Map(screens_mod.Pin).Entry{
        .{ .name = "left", .value = .{ .workspaces = &.{ "1", "2" } } },
    };

    d.product.screens.config.pins = .{ .entries = &pins };
    // The right screen goes to 2 by itself: the left screen goes there, the
    // third one (on 2) is not handed 1 (pinned left), and every workspace
    // is shown, so the right and third screens each get a new one.
    try d.ok(&right, "screen.size", "{\"workspace\":\"w1\"" ++ size ++ "}");

    try expectShows(d, "left", "w1");
    try expectShows(d, "right", "w2");
    try expectShows(d, "third", "w3");
    var numbers: [2]u32 = undefined;
    for (d.product.workspaces.items) |w| {
        if (std.mem.eql(u8, w.id, "w2")) numbers[0] = w.number;
        if (std.mem.eql(u8, w.id, "w3")) numbers[1] = w.number;
    }

    try expectEqual(@as(u32, 3), numbers[0]);
    try expectEqual(@as(u32, 4), numbers[1]);
    d.server.closed(&left);
    d.server.closed(&right);
    d.server.closed(&third);
}

test "screens.pins: a notification's open moves the screen its pane's workspace is pinned to" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    const pins = [_]cfg.Map(screens_mod.Pin).Entry{
        .{ .name = "left", .value = .{ .workspaces = &.{"1"} } },
    };

    d.product.screens.config.pins = .{ .entries = &pins };
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    const size = ",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22";
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    try d.ok(&left, "screen.size", "{\"workspace\":\"w1\"" ++ size ++ "}");
    try d.ok(&right, "screen.size", "{\"workspace\":\"w1\"" ++ size ++ "}");
    var r = try okValue(d, &d.owner, "notify.post", "{\"summary\":\"done\",\"subject\":\"p0\"}");
    defer r.deinit();
    const id = r.value.object.get("ok").?.object.get("id").?.string;
    var buf: [128]u8 = undefined;
    const params = try std.fmt.bufPrint(&buf, "{{\"id\":\"{s}\"}}", .{id});
    // Opened on the right screen: p0 is on 1, pinned left, so only the
    // left screen moves.
    const mark = d.events.entries.items.len;

    try d.ok(&right, "notify.invoke", params);
    var moved: usize = 0;
    for (d.events.entries.items[mark..]) |e| if (std.mem.indexOf(
        u8,
        e.bytes,
        "\"screen.moved\"",
    ) != null) {
        moved += 1;
        try expect(std.mem.indexOf(u8, e.bytes, "\"screen\":\"scr0\"") != null);
    };

    try expectEqual(@as(usize, 1), moved);
    d.server.closed(&left);
    d.server.closed(&right);
}

test "switching session moves every screen of the session; the here variant and screen.switch --screen move one" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\"}");
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    var lone = d.connection(g.owner);
    defer lone.deinit();
    var far = d.connection(g.owner);
    defer far.deinit();
    var one = try Screen.init(80, 24);
    defer one.deinit();
    var two = try Screen.init(80, 24);
    defer two.deinit();
    var three = try Screen.init(80, 24);
    defer three.deinit();
    var buf: [32]u8 = undefined;
    one.app.screen_id = try a.dupe(
        u8,
        (try helloField(d, &left, "{\"session\":\"s0\",\"name\":\"left\"}", "screen", &buf)).?,
    );

    two.app.screen_id = try a.dupe(
        u8,
        (try helloField(d, &right, "{\"session\":\"s0\",\"name\":\"right\"}", "screen", &buf)).?,
    );

    three.app.screen_id = try a.dupe(
        u8,
        (try helloField(d, &lone, "{\"session\":\"s0\",\"name\":\"lone\"}", "screen", &buf)).?,
    );

    try d.ok(&far, "screen.hello", "{\"session\":\"s1\",\"name\":\"far\"}");
    // The here variant moves only the pressing screen.
    try three.sync(d);
    var mark = d.events.entries.items.len;
    try three.app.run(.{ .local = .session_next_here });
    try harness.answer(d, &lone, &three.app, .{ .keys_list = false });
    try expectEqualStrings("s1", three.app.switch_to.?);
    try expectEqual(@as(usize, 0), eventsSince(d, mark, "\"screen.moved\""));
    // The switch-session key moves every screen of the session (the far
    // one, in another session, stays); this one too, once told.
    try one.sync(d);

    try two.sync(d);
    mark = d.events.entries.items.len;
    try one.app.run(.{ .local = .session_next });
    try harness.answer(d, &left, &one.app, .{ .keys_list = false });
    try expect(one.app.switch_to == null);
    try expectEqual(@as(usize, 3), eventsSince(d, mark, "\"screen.moved\""));
    try one.sync(d);
    try two.sync(d);
    try expectEqualStrings("s1", one.app.switch_to.?);
    try expectEqualStrings("s1", two.app.switch_to.?);
    // The verb: one screen, or with all every screen of its session.
    mark = d.events.entries.items.len;
    try d.ok(&d.owner, "screen.switch", "{\"screen\":\"left\",\"session\":\"s1\"}");
    try expectEqual(@as(usize, 1), eventsSince(d, mark, "\"screen.moved\""));
    mark = d.events.entries.items.len;
    try d.ok(&d.owner, "screen.switch", "{\"screen\":\"right\",\"session\":\"s1\",\"all\":true}");
    try expectEqual(@as(usize, 3), eventsSince(d, mark, "\"screen.moved\""));
    try d.expectCode(&d.owner, "screen.switch", "{\"session\":\"s1\"}", "invalid_params.screen");
    try d.expectCode(
        &d.owner,
        "screen.switch",
        "{\"screen\":\"nobody\",\"session\":\"s1\"}",
        "not_found.screen",
    );

    d.server.closed(&lone);
    d.server.closed(&left);
    d.server.closed(&right);
    d.server.closed(&far);
}

/// A `screen.hello` reply's string field.
fn helloField(
    d: *Daemon,
    conn: *proto.Connection,
    params: []const u8,
    key: []const u8,
    buf: []u8,
) !?[]const u8 {
    var r = try okValue(d, conn, "screen.hello", params);
    defer r.deinit();
    const v = r.value.object.get("ok").?.object.get(key) orelse return null;
    @memcpy(buf[0..v.string.len], v.string);
    return buf[0..v.string.len];
}

test "screens are numbered 1, 2 by default; a name in use is refused unless taken over, and returns to the session and workspace it showed, also from the state file" {
    var file: []u8 = &.{};
    defer a.free(file);
    {
        const d = try Daemon.create();
        defer d.destroy();
        try harness.topology(d);
        try d.ok(&d.owner, "session.create", "{\"name\":\"play\"}");
        try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\",\"argv\":[\"true\"]}");
        var buf: [32]u8 = undefined;
        var one = d.connection(g.owner);
        defer one.deinit();
        var two = d.connection(g.owner);
        defer two.deinit();
        try expectEqualStrings(
            "1",
            (try helloField(d, &one, "{\"session\":\"s0\"}", "name", &buf)).?,
        );
        try expectEqualStrings(
            "2",
            (try helloField(d, &two, "{\"session\":\"s0\"}", "name", &buf)).?,
        );
        var left = d.connection(g.owner);
        defer left.deinit();
        try expectEqualStrings(
            "left",
            (try helloField(d, &left, "{\"session\":\"s0\",\"name\":\"left\"}", "name", &buf)).?,
        );
        // It shows workspace 2 of work, then workspace 1 of play.
        try d.ok(
            &left,
            "screen.size",
            "{\"workspace\":\"w1\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22}",
        );
        try d.ok(
            &left,
            "screen.size",
            "{\"workspace\":\"w2\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22}",
        );
        // A second terminal named left is refused; with take it detaches the first.
        var again = d.connection(g.owner);
        defer again.deinit();
        try d.expectCode(
            &again,
            "screen.hello",
            "{\"session\":\"s0\",\"name\":\"left\"}",
            "conflict.screen_name",
        );
        const mark = d.events.entries.items.len;
        try d.ok(&again, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\",\"take\":true}");
        try expectEqual(@as(usize, 1), eventsSince(d, mark, "\"screen.detached\""));
        try expectEqual(@as(usize, 1), eventsSince(d, mark, "scr2"));
        const again_screen = d.product.screens.of(&again).?;
        try expect(screens_mod.screenByRef(&d.product, "left") == again_screen);
        d.server.closed(&left);
        d.server.closed(&again);
        // Attached again in work: its workspace there. With recall: play,
        // where it was last, and once there, play's workspace.
        var back = d.connection(g.owner);
        defer back.deinit();
        try expectEqualStrings(
            "w1",
            (try helloField(
                d,
                &back,
                "{\"session\":\"s0\",\"name\":\"left\"}",
                "workspace",
                &buf,
            )).?,
        );
        d.server.closed(&back);
        var recall = d.connection(g.owner);
        defer recall.deinit();
        try expectEqualStrings(
            "s1",
            (try helloField(
                d,
                &recall,
                "{\"session\":\"s0\",\"name\":\"left\",\"recall\":true}",
                "session",
                &buf,
            )).?,
        );
        const id = try a.dupe(u8, d.product.screens.of(&recall).?.id);
        defer a.free(id);
        d.server.closed(&recall);
        var moved = d.connection(g.owner);
        defer moved.deinit();
        const params = try std.fmt.allocPrint(
            a,
            "{{\"session\":\"s1\",\"previous\":\"{s}\"}}",
            .{id},
        );
        defer a.free(params);
        try expectEqualStrings("w2", (try helloField(d, &moved, params, "workspace", &buf)).?);
        try expectEqualStrings(id, d.product.screens.of(&moved).?.id);
        d.server.closed(&moved);
        d.server.closed(&one);
        d.server.closed(&two);
        file = try d.product.screens.memory.encode(a);
    }

    // A restarted daemon reads the file; its sessions have new IDs.
    const d = try Daemon.create();
    defer d.destroy();
    try d.product.screens.memory.decode(a, file);
    try harness.topology(d);
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try d.ok(&d.owner, "session.create", "{\"name\":\"play\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s2\",\"argv\":[\"true\"]}");
    var buf: [32]u8 = undefined;
    var left = d.connection(g.owner);
    defer left.deinit();
    try expectEqualStrings(
        "s2",
        (try helloField(
            d,
            &left,
            "{\"session\":\"s0\",\"name\":\"left\",\"recall\":true}",
            "session",
            &buf,
        )).?,
    );

    d.server.closed(&left);
    var work = d.connection(g.owner);
    defer work.deinit();
    try expectEqualStrings(
        "w1",
        (try helloField(d, &work, "{\"session\":\"s0\",\"name\":\"left\"}", "workspace", &buf)).?,
    );

    d.server.closed(&work);
}

test "only a screen may report a size or mint a ticket, and only the owner or a desktop may become one" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    const size = "{\"workspace\":\"w0\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22}";
    // A pane's default grants: read everything, write and spawn its own.
    var app = d.connection(
        try d.principal(
            &.{
                .{ .right = .read, .scope = "*" },
                .{ .right = .write, .scope = "self" },
                .{ .right = .spawn, .scope = "self" },
            },
            null,
        ),
    );

    defer app.deinit();
    try d.expectCode(&app, "screen.size", size, "denied.screen");
    try d.expectCode(&app, "screen.ticket", "{\"session\":\"s0\"}", "denied.screen");
    try d.expectCode(&app, "screen.hello", "{\"session\":\"s0\"}", "denied.write");
    try expectEqual(@as(usize, 0), d.product.screens.all.items.len);
    // A desktop (write on the server) says hello, then acts as a screen.
    var desk = d.connection(
        try d.principal(
            &.{ .{ .right = .read, .scope = "*" }, .{ .right = .write, .scope = "server:root" } },
            "desk",
        ),
    );

    defer desk.deinit();
    try d.expectCode(&desk, "screen.ticket", "{\"session\":\"s0\"}", "denied.screen");
    try d.ok(&desk, "screen.hello", "{}");
    try d.ok(&desk, "screen.size", size);
    try d.ok(&desk, "screen.ticket", "{\"session\":\"s0\"}");
}

test "workspace.get reports each screen's size and the smallest workspace area" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var big = d.connection(g.owner);
    defer big.deinit();
    var small = d.connection(g.owner);
    defer small.deinit();
    try d.ok(&big, "screen.hello", "{\"session\":\"s0\"}");
    try d.ok(&small, "screen.hello", "{\"session\":\"s0\"}");
    try d.ok(
        &big,
        "screen.size",
        "{\"workspace\":\"w0\",\"cols\":120,\"rows\":40,\"area_cols\":120,\"area_rows\":38}",
    );

    try d.ok(
        &small,
        "screen.size",
        "{\"workspace\":\"w0\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22}",
    );

    try d.expectCode(
        &small,
        "screen.size",
        "{\"workspace\":\"w9\",\"cols\":1,\"rows\":1,\"area_cols\":1,\"area_rows\":1}",
        "not_found.workspace",
    );

    {
        var w = try okValue(d, &d.owner, "workspace.get", "{\"workspace\":\"w0\"}");
        defer w.deinit();
        const ok = w.value.object.get("ok").?.object;
        try expectEqual(@as(i64, 80), ok.get("area").?.object.get("cols").?.integer);
        try expectEqual(@as(i64, 22), ok.get("area").?.object.get("rows").?.integer);
        try expectEqual(@as(usize, 2), ok.get("screens").?.array.items.len);
    }

    // A closed screen no longer counts; a workspace nobody shows has no area.
    d.server.closed(&small);
    var w = try okValue(d, &d.owner, "workspace.get", "{\"workspace\":\"w0\"}");
    defer w.deinit();
    const ok = w.value.object.get("ok").?.object;
    try expectEqual(@as(i64, 38), ok.get("area").?.object.get("rows").?.integer);
    try expectEqual(@as(usize, 1), ok.get("screens").?.array.items.len);
    var w1 = try okValue(d, &d.owner, "workspace.get", "{\"workspace\":\"w1\"}");
    defer w1.deinit();
    try expect(w1.value.object.get("ok").?.object.get("area") == null);
}

test "a screen moved by screen.switch keeps viewing its global popup while it reconnects, and its new connection keeps its id" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\",\"argv\":[\"true\"]}");
    var venom = d.connection(
        try d.principal(
            &.{
                .{ .right = .spawn, .scope = "*" },
                .{ .right = .write, .scope = "*" },
                .{ .right = .read, .scope = "*" },
            },
            "venom",
        ),
    );

    defer venom.deinit();
    var opened = try okValue(
        d,
        &venom,
        "pane.popup",
        "{\"scope\":\"global\",\"argv\":[\"sleep\",\"30\"],\"on_exit\":\"keep\"}",
    );

    const popup = try a.dupe(u8, opened.value.object.get("ok").?.object.get("pane").?.string);
    opened.deinit();
    defer a.free(popup);
    // A screen streams the popup.
    var old = d.connection(g.owner);
    defer old.deinit();
    var hi = try okValue(d, &old, "screen.hello", "{\"session\":\"s0\"}");
    const id = try a.dupe(u8, hi.value.object.get("ok").?.object.get("screen").?.string);
    hi.deinit();
    defer a.free(id);
    const stream = @import("../stream/root.zig").stream;
    try old.caps.append(a, stream_capability);
    const attach = try std.fmt.allocPrint(
        a,
        "{{\"pane\":\"{s}\",\"mode\":\"emulate\",\"formats\":[\"vt\"],\"size\":{{\"cols\":80," ++
            "\"rows\":24}}}}",
        .{popup},
    );

    defer a.free(attach);
    try d.server.message(
        &old,
        .{ .frame = .{ .kind = stream.Kind.attach, .stream = 1, .payload = attach } },
    );

    const from = try std.fmt.allocPrint(
        a,
        "{{\"from_pane\":\"{s}\",\"session\":\"s1\"}}",
        .{popup},
    );

    defer a.free(from);
    try d.expectCode(&venom, "screen.switch", from, "ok");
    // Its connection goes; the hide still reaches it. A move is not a detach.
    const mark = d.events.entries.items.len;
    d.server.closed(&old);
    try expectEqual(@as(usize, 0), eventsSince(d, mark, "\"screen.detached\""));
    const hide = try std.fmt.allocPrint(
        a,
        "{{\"from_pane\":\"{s}\",\"pane\":\"{s}\",\"show\":false}}",
        .{ popup, popup },
    );

    defer a.free(hide);
    var hidden = try okValue(d, &venom, "popup.toggle", hide);
    try expectEqualStrings(
        id,
        hidden.value.object.get("ok").?.object.get("screens").?.array.items[0].string,
    );

    hidden.deinit();
    // The new connection takes the id over and learns the popup is hidden.
    var fresh = d.connection(g.owner);
    defer fresh.deinit();
    const again = try std.fmt.allocPrint(a, "{{\"session\":\"s1\",\"previous\":\"{s}\"}}", .{id});
    defer a.free(again);
    var took = try okValue(d, &fresh, "screen.hello", again);
    defer took.deinit();
    const ok = took.value.object.get("ok").?.object;
    try expectEqualStrings(id, ok.get("screen").?.string);
    const popups = ok.get("popups").?.array.items;
    try expectEqual(@as(usize, 1), popups.len);
    try expectEqualStrings(popup, popups[0].object.get("pane").?.string);
    try expect(!popups[0].object.get("show").?.bool);
    // Only once.
    var other = d.connection(g.owner);
    defer other.deinit();
    var second = try okValue(d, &other, "screen.hello", again);
    defer second.deinit();
    try expect(!std.mem.eql(u8, id, second.value.object.get("ok").?.object.get("screen").?.string));
    d.server.closed(&fresh);
    d.server.closed(&other);
}

test "screen.focus to another session's pane hands the screen off; all shares no workspace" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    const create = "{\"session\":\"s1\",\"argv\":[\"true\"]}";
    var made = try okValue(d, &d.owner, "workspace.create", create);
    defer made.deinit();
    const there = made.value.object.get("ok").?.object.get("workspace").?.string;
    const pane = made.value.object.get("ok").?.object.get("pane").?.string;
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    var buf: [32]u8 = undefined;
    const ids = [_][]u8{
        try a.dupe(u8, (try helloField(d, &left, "{\"session\":\"s0\"}", "screen", &buf)).?),
        try a.dupe(u8, (try helloField(d, &right, "{\"session\":\"s0\"}", "screen", &buf)).?),
    };
    defer for (ids) |x| a.free(x);
    const focus = try std.fmt.allocPrint(
        a,
        "{{\"screen\":\"{s}\",\"pane\":\"{s}\",\"all\":true}}",
        .{ ids[0], pane },
    );
    defer a.free(focus);
    try d.ok(&d.owner, "screen.focus", focus);
    d.server.closed(&left);
    d.server.closed(&right);
    // The mate reconnects first: the workspace the focused screen lands on is not free.
    var mate = d.connection(g.owner);
    defer mate.deinit();
    const back = try std.fmt.allocPrint(
        a,
        "{{\"session\":\"s1\",\"previous\":\"{s}\",\"start\":true}}",
        .{ids[1]},
    );
    defer a.free(back);
    try expect(!std.mem.eql(u8, there, (try helloField(d, &mate, back, "start", &buf)).?));
    // The focusing screen keeps its id and lands on the pane's workspace.
    var fresh = d.connection(g.owner);
    defer fresh.deinit();
    const again = try std.fmt.allocPrint(
        a,
        "{{\"session\":\"s1\",\"previous\":\"{s}\"}}",
        .{ids[0]},
    );
    defer a.free(again);
    var took = try okValue(d, &fresh, "screen.hello", again);
    defer took.deinit();
    const ok = took.value.object.get("ok").?.object;
    try expectEqualStrings(ids[0], ok.get("screen").?.string);
    try expectEqualStrings(there, ok.get("start").?.string);
    d.server.closed(&mate);
    d.server.closed(&fresh);
}

test "screen.switch with a workspace lands the screen there, an empty one too" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\",\"argv\":[\"true\"]}");
    var made = try okValue(d, &d.owner, "workspace.create", "{\"session\":\"s1\"}");
    defer made.deinit();
    const empty = made.value.object.get("ok").?.object.get("workspace").?.string;
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    var buf: [32]u8 = undefined;
    const id = try a.dupe(
        u8,
        (try helloField(d, &left, "{\"session\":\"s0\",\"name\":\"left\"}", "screen", &buf)).?,
    );
    defer a.free(id);
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    const sw = try std.fmt.allocPrint(
        a,
        "{{\"screen\":\"left\",\"workspace\":\"{s}\",\"all\":true}}",
        .{empty},
    );
    defer a.free(sw);
    var switched = try okValue(d, &d.owner, "screen.switch", sw);
    defer switched.deinit();
    const ok = switched.value.object.get("ok").?.object;
    try expectEqualStrings(empty, ok.get("workspace").?.string);
    try expectEqual(@as(usize, 2), ok.get("screens").?.array.items.len);
    // Its new connection starts there.
    d.server.closed(&left);
    var fresh = d.connection(g.owner);
    defer fresh.deinit();
    const again = try std.fmt.allocPrint(
        a,
        "{{\"session\":\"s1\",\"previous\":\"{s}\",\"start\":true}}",
        .{id},
    );
    defer a.free(again);
    try expectEqualStrings(empty, (try helloField(d, &fresh, again, "start", &buf)).?);
    // A screen in the workspace's session already uses screen.show.
    const here = try std.fmt.allocPrint(
        a,
        "{{\"screen\":\"left\",\"workspace\":\"{s}\"}}",
        .{empty},
    );
    defer a.free(here);
    try d.expectCode(&d.owner, "screen.switch", here, "conflict.session");
    try d.expectCode(&d.owner, "screen.switch", "{\"screen\":\"right\"}", "invalid_params.session");
    try d.expectCode(
        &d.owner,
        "screen.switch",
        "{\"screen\":\"right\",\"workspace\":\"w99\"}",
        "not_found.workspace",
    );
    d.server.closed(&fresh);
    d.server.closed(&right);
}

fn numberOf(d: *Daemon, id: []const u8) ?u32 {
    return if (d.product.workspace(id)) |w| w.number else null;
}

/// s0 with one workspace, w0, of one pane, p0.
fn oneWorkspace(d: *Daemon) !void {
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
}

test "a screen goes to a workspace by number: shown at once, or created empty first" {
    var scene = try harness.Scene.initWith(.{
        .size = .{ .cols = 80, .rows = 24 },
        .sync = false,
        .topology = oneWorkspace,
    });
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;
    const conn = &scene.conn;
    try d.ok(conn, "screen.hello", "{}");
    try one.sync(d);
    try expectEqualStrings("w0", one.app.active.?);
    try one.app.run(.{ .local = .workspace_3 });
    try harness.answer(d, conn, &one.app, .{});
    try one.sync(d);
    try expectEqualStrings("w1", one.app.active.?);
    try expectEqual(@as(?u32, 3), numberOf(d, "w1"));
    // Back to 1: the empty 3 goes once the screen reports it left (this
    // harness screen has no screen ID, so its size reports are sent here).
    try d.ok(
        conn,
        "screen.size",
        "{\"workspace\":\"w1\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":23}",
    );

    try one.app.run(.{ .local = .workspace_1 });
    try harness.answer(d, conn, &one.app, .{});
    try expectEqualStrings("w0", one.app.active.?);
    try d.ok(
        conn,
        "screen.size",
        "{\"workspace\":\"w0\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":23}",
    );

    try d.product.tick();
    try one.sync(d);
    try expectEqualStrings("w0", one.app.active.?);
    try expect(d.product.workspace("w1") == null);
    try expectEqual(@as(usize, 1), one.app.workspaces.items.len);
}
