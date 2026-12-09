//! `pane.move`, the `pane-to-workspace` action and `workspace.list`, on a real `Product`
//! and dispatcher run in process.

const std = @import("std");
const proto = @import("proto");
const g = proto.grants;
const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const okValue = harness.okValue;
const keys = @import("../core/root.zig").keys;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Value = std.json.Value;

fn tiles(d: *Daemon, wid: []const u8) usize {
    var n: usize = 0;
    for (d.product.workspace(wid).?.nodes) |x| n += @intFromBool(x.kind == .pane);
    return n;
}

fn logged(d: *Daemon, from: usize, needle: []const u8) bool {
    for (d.events.entries.items[from..]) |e| if (std.mem.indexOf(
        u8,
        e.bytes,
        needle,
    ) != null) return true;
    return false;
}

test "pane.move tiles a pane in another workspace, creating an unused number and removing the emptied one" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
    try d.ok(&d.owner, "pane.split", "{\"pane\":\"p0\",\"axis\":\"cols\",\"argv\":[\"true\"]}");
    try expectEqual(@as(usize, 2), tiles(d, "w0"));
    // To number 2, unused: created with the pane as its only tile.
    var mark = d.events.entries.items.len;
    var r = try okValue(d, &d.owner, "pane.move", "{\"pane\":\"p1\",\"workspace\":\"2\"}");
    const ok = r.value.object.get("ok").?.object;
    try expectEqualStrings("w1", ok.get("workspace").?.string);
    try expectEqual(@as(i64, 2), ok.get("number").?.integer);
    try expect(ok.get("created").?.bool);
    r.deinit();
    try expectEqualStrings("w1", d.product.pane("p1").?.workspace.?.id);
    try expectEqual(@as(usize, 1), tiles(d, "w0"));
    try expectEqual(@as(usize, 1), tiles(d, "w1"));
    try expect(logged(d, mark, "\"workspace.created\""));
    try expect(logged(d, mark, "\"from_workspace\":\"w0\",\"to_workspace\":\"w1\""));
    // By id, into a workspace with a tile: split there by the dwindle rule;
    // the emptied workspace no screen shows goes.
    mark = d.events.entries.items.len;

    try d.ok(&d.owner, "pane.move", "{\"pane\":\"p0\",\"workspace\":\"w1\"}");
    try expectEqual(@as(usize, 2), tiles(d, "w1"));
    try expect(d.product.workspace("w0") == null);
    try expect(logged(d, mark, "\"workspace.removed\""));
    // Unknown ids and bad numbers.
    try expectEqualStrings(
        "not_found.workspace",
        try d.code(&d.owner, "pane.move", "{\"pane\":\"p0\",\"workspace\":\"w9\"}"),
    );

    try expectEqualStrings(
        "not_found.workspace",
        try d.code(&d.owner, "pane.move", "{\"pane\":\"p0\",\"workspace\":\"0\"}"),
    );

    // Its own workspace: nothing changes.
    mark = d.events.entries.items.len;
    try d.ok(&d.owner, "pane.move", "{\"pane\":\"p0\",\"workspace\":\"w1\"}");
    try expectEqual(mark, d.events.entries.items.len);
}

test "pane.move keeps a float's geometry, and moves across sessions" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
    try d.ok(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"width\":\"30\",\"height\":\"10\"," ++
            "\"anchor\":\"top\"}",
    );

    const f = d.product.pane("p1").?.float.?;
    const before = f.geometry;
    const mark = d.events.entries.items.len;
    try d.ok(&d.owner, "pane.move", "{\"pane\":\"p1\",\"workspace\":\"3\"}");
    const moved = d.product.pane("p1").?;
    try expectEqual(@as(u32, 3), moved.workspace.?.number);
    try expect(moved.float == f);
    try expect(std.meta.eql(before, f.geometry));
    try expectEqual(@as(usize, 0), moved.workspace.?.nodes.len);
    try expectEqual(@as(usize, 1), tiles(d, "w0"));
    try expect(logged(d, mark, "\"pane.placed\""));
    // Into another session's workspace 1; the first session keeps p0.
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\",\"argv\":[\"true\"]}");
    try d.ok(&d.owner, "pane.move", "{\"pane\":\"p0\",\"session\":\"s1\",\"workspace\":\"1\"}");
    try expectEqualStrings("s1", d.product.pane("p0").?.workspace.?.session.id);
    try expectEqual(@as(usize, 2), tiles(d, d.product.pane("p0").?.workspace.?.id));
    try expect(d.product.workspace("w0") == null);
    try expect(d.product.session("s0") != null);
    // Its last pane leaving keeps the first session, with an empty workspace.
    try d.ok(&d.owner, "pane.move", "{\"pane\":\"p1\",\"session\":\"s1\",\"workspace\":\"2\"}");
    try expect(d.product.session("s0") != null);
}

test "pane-to-workspace moves the focused pane to the numbered workspace; it follows by args.follow, else screens.follow_move" {
    const followMove = @import("../screen/root.zig").app_keys.followMove;
    var on = try std.json.parseFromSlice(Value, a, "{\"workspace\":2,\"follow\":true}", .{});
    defer on.deinit();
    var off = try std.json.parseFromSlice(Value, a, "{\"workspace\":2,\"follow\":false}", .{});
    defer off.deinit();
    var unset = try std.json.parseFromSlice(Value, a, "{\"workspace\":2}", .{});
    defer unset.deinit();
    var bad = try std.json.parseFromSlice(Value, a, "{\"workspace\":2,\"follow\":1}", .{});
    defer bad.deinit();
    try expectEqual(@as(?bool, false), followMove(false, unset.value));
    try expectEqual(@as(?bool, true), followMove(true, unset.value));
    try expectEqual(@as(?bool, true), followMove(false, on.value));
    try expectEqual(@as(?bool, false), followMove(true, off.value));
    try expectEqual(@as(?bool, null), followMove(false, bad.value));

    try expect(keys.knownAction("pane-to-workspace"));
    // Followed: once the move succeeds the screen shows workspace 2, the pane focused.
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
    try d.ok(&d.owner, "pane.split", "{\"pane\":\"p0\",\"axis\":\"cols\",\"argv\":[\"true\"]}");
    var one = try Screen.init(80, 24);
    defer one.deinit();
    try one.sync(d);
    one.app.follow_move = true;
    const focused = try a.dupe(u8, one.app.focus.?);
    defer a.free(focused);
    try one.app.runTarget(.{ .do = .{ .name = "pane-to-workspace", .args = unset.value } });
    const sent = one.app.pending.items[one.app.pending.items.len - 1];
    try expect(sent.reply == .follow);
    const req = one.app.requests.items[0];
    try expectEqualStrings("pane.move", req.verb);
    var params = try std.json.parseFromSlice(Value, a, req.params, .{});
    defer params.deinit();
    try expectEqualStrings(focused, params.value.object.get("pane").?.string);
    try expectEqualStrings("2", params.value.object.get("workspace").?.string);
    var r = try okValue(d, &d.owner, "pane.move", req.params);
    defer r.deinit();
    try expectEqual(@as(u32, 2), d.product.pane(focused).?.workspace.?.number);
    a.free(req.params);
    one.app.requests.clearRetainingCapacity();
    try one.sync(d);
    try expectEqualStrings("w0", one.app.active.?);
    const reply = try std.json.Stringify.valueAlloc(
        a,
        .{ .id = sent.id, .ok = r.value.object.get("ok").? },
        .{},
    );
    defer a.free(reply);
    try one.app.control(reply);
    try expectEqualStrings(
        r.value.object.get("ok").?.object.get("workspace").?.string,
        one.app.active.?,
    );
    try expectEqualStrings(focused, one.app.focus.?);

    // args.follow false overrides the config: the move is not followed.
    try one.app.runTarget(.{ .do = .{ .name = "pane-to-workspace", .args = off.value } });
    try expect(one.app.pending.items[one.app.pending.items.len - 1].reply == .none);
    for (one.app.requests.items) |x| a.free(x.params);
    one.app.requests.clearRetainingCapacity();
}

test "workspace.list lists the caller's session's workspaces in number order with pane counts and screens" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"number\":5}");
    // No session given, no caller pane, no screen: nothing to list.
    try d.expectCode(&d.owner, "workspace.list", "{}", "invalid_params.session");
    var left = d.connection(g.owner);
    defer left.deinit();
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(
        &left,
        "screen.size",
        "{\"workspace\":\"w1\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22}",
    );

    // The screen's own session by default.
    var r = try okValue(d, &left, "workspace.list", "{}");
    defer r.deinit();
    const ok = r.value.object.get("ok").?.object;
    try expectEqualStrings("s0", ok.get("session").?.string);
    const items = ok.get("workspaces").?.array.items;
    try expectEqual(@as(usize, 3), items.len);
    const want = [_]struct { id: []const u8, number: i64, panes: i64, screens: usize }{
        .{ .id = "w0", .number = 1, .panes = 2, .screens = 0 },
        .{ .id = "w1", .number = 2, .panes = 1, .screens = 1 },
        .{ .id = "w2", .number = 5, .panes = 0, .screens = 0 },
    };

    for (want, items) |w, item| {
        try expectEqualStrings(w.id, item.object.get("workspace").?.string);
        try expectEqual(w.number, item.object.get("number").?.integer);
        try expectEqual(w.panes, item.object.get("panes").?.integer);
        try expectEqual(w.screens, item.object.get("screens").?.array.items.len);
    }

    const shown = items[1].object.get("screens").?.array.items[0].object;
    try expectEqualStrings("scr0", shown.get("screen").?.string);
    try expectEqualStrings("left", shown.get("name").?.string);
    // Another session by param.
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    var o = try okValue(d, &d.owner, "workspace.list", "{\"session\":\"s1\"}");
    defer o.deinit();
    try expectEqual(
        @as(usize, 0),
        o.value.object.get("ok").?.object.get("workspaces").?.array.items.len,
    );

    try d.expectCode(&d.owner, "workspace.list", "{\"session\":\"s9\"}", "not_found.session");
}
