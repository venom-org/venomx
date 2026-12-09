//! What the daemon reports about a pane and passes on from it: its process
//! in pane.list, its argv0 in every form, and the clipboard writes it
//! sends to a screen's host. A real `Product` and dispatcher run in
//! process. The harness is `testing/harness.zig`.

const std = @import("std");
const proto = @import("proto");
const g = proto.grants;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Value = std.json.Value;

const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const topology = harness.topology;

test "pane.list: a live pane's process as (pid, start), gone once it exited" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const entry = struct {
        fn of(x: *Daemon) !std.json.Parsed(Value) {
            return x.call(&x.owner, "pane.list", "{}");
        }
    }.of;
    var list = try entry(d);
    defer list.deinit();
    const panes = list.value.object.get("ok").?.object.get("panes").?.array.items;
    const p = d.product.panes.items[0];
    const pid = p.pane.pty.?.pid;
    try expectEqualStrings(p.id, panes[0].object.get("pane").?.string);
    try expectEqual(@as(i64, pid), panes[0].object.get("pid").?.integer);
    const root = d.registry.get(p.principal).?.root.?;
    try expectEqual(pid, root.pid);
    try expectEqual(@as(i64, @intCast(root.start)), panes[0].object.get("start").?.integer);

    const saved = p.pane.status;
    p.pane.status = .{ .code = 0 };
    defer p.pane.status = saved;
    var after = try entry(d);
    defer after.deinit();
    const gone = after.value.object.get("ok").?.object.get("panes").?.array.items[0].object;
    try expect(gone.get("pid") == null and gone.get("start") == null);
    try expect(gone.get("exited").?.bool);
}

test "argv0: the same value in pane.list, pane.created and the pane entity" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    var long: [300]u8 = undefined;
    @memset(long[0..299], 'x');
    long[299] = 'y';
    var wide: [300]u8 = undefined;
    @memset(&wide, 'a');
    @memcpy(wide[254..256], "\u{e9}");
    const Case = struct { argv0: []const u8, want: ?[]const u8 };
    const cases = [_]Case{
        .{ .argv0 = "/usr/bin/nvim", .want = "nvim" },
        .{ .argv0 = "./run.sh", .want = "run.sh" },
        .{ .argv0 = "-sh", .want = "-sh" },
        .{ .argv0 = "/", .want = null },
        .{ .argv0 = "a/", .want = null },
        .{ .argv0 = &long, .want = long[0..255] },
        .{ .argv0 = &wide, .want = wide[0..254] },
    };

    for (cases) |c| {
        const params = try std.fmt.allocPrint(
            a,
            "{{\"session\":\"s0\",\"program\":\"true\",\"argv\":[\"{s}\"]}}",
            .{c.argv0},
        );
        defer a.free(params);
        const high = d.events.high;
        try d.ok(&d.owner, "workspace.create", params);
        const pane = d.product.panes.items[d.product.panes.items.len - 1];
        // pane.created data.
        var seen = false;
        for (d.events.entries.items[@intCast(high)..]) |e| {
            if (std.mem.indexOf(u8, e.bytes, "\"pane.created\"") == null) continue;
            var ev = try std.json.parseFromSlice(Value, a, e.bytes, .{});
            defer ev.deinit();
            const got = ev.value.object.get("data").?.object.get("argv0");
            if (c.want) |w| try expectEqualStrings(w, got.?.string) else try expect(got == null);
            seen = true;
        }
        try expect(seen);
        // pane.list.
        var list = try d.call(&d.owner, "pane.list", "{}");
        defer list.deinit();
        const rows = list.value.object.get("ok").?.object.get("panes").?.array.items;
        var listed = false;
        for (rows) |row| if (std.mem.eql(u8, row.object.get("pane").?.string, pane.id)) {
            const got = row.object.get("argv0");
            if (c.want) |w| try expectEqualStrings(w, got.?.string) else try expect(got == null);
            listed = true;
        };
        try expect(listed);
        // The pane entity.
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        var entity = false;
        for (try d.product.capture(arena.allocator())) |en| {
            if (!std.mem.eql(u8, en.entity_type, "pane") or
                std.mem.indexOf(u8, en.content, pane.id) == null) continue;
            var parsed = try std.json.parseFromSlice(Value, a, en.content, .{});
            defer parsed.deinit();
            if (!std.mem.eql(u8, parsed.value.object.get("pane").?.string, pane.id)) continue;
            const got = parsed.value.object.get("argv0");
            if (c.want) |w| try expectEqualStrings(w, got.?.string) else try expect(got == null);
            entity = true;
        }
        try expect(entity);
    }
}

test "a pane's clipboard write reaches the host of one screen; clipboard.write and max_bytes" {
    const clipboard = @import("clipboard.zig");
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    var one = try Screen.init(80, 24);
    defer one.deinit();
    var two = try Screen.init(80, 24);
    defer two.deinit();
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    const sl = d.product.screens.of(&left).?;
    const sr = d.product.screens.of(&right).?;
    one.app.screen_id = try a.dupe(u8, sl.id);
    two.app.screen_id = try a.dupe(u8, sr.id);
    sl.host_focused = false;
    sr.host_focused = true;
    // Both screens stream p0; p2 is on none.
    const p0 = d.product.pane("p0").?;
    for ([_]*proto.Connection{ &left, &right }, 1..) |conn, i| {
        const st = try @import("../stream/root.zig").stream.Stream.create(
            p0.pane,
            "test",
            .{},
            .{},
            0,
        );
        errdefer st.destroy();
        try d.product.streams.attachments.append(
            a,
            .{ .conn = conn, .id = @intCast(i * 2 - 1), .stream = st },
        );
    }

    const cases = [_]struct {
        pane: []const u8,
        write: bool = true,
        max: u32 = 100000,
        want: []const u8,
    }{
        .{ .pane = "p0", .want = "\x1b]52;c;aGk=\x1b\\" },
        .{ .pane = "p0", .write = false, .want = "" },
        .{ .pane = "p0", .max = 1, .want = "" },
        .{ .pane = "p2", .want = "" },
    };

    for (cases) |c| {
        one.app.host.clearRetainingCapacity();
        two.app.host.clearRetainingCapacity();
        d.product.clipboard = .{ .write = c.write, .max_bytes = c.max };
        const pane = d.product.pane(c.pane).?;
        try pane.pane.vt.feed("\x1b]52;c;aGk=\x07");
        try clipboard.observe(&d.product, pane);
        try expect(pane.pane.clipboard == null);
        try one.sync(d);
        try two.sync(d);
        // Only the screen whose host terminal has focus copies.
        try expectEqualStrings("", one.app.host.items);
        try expectEqualStrings(c.want, two.app.host.items);
    }
}
