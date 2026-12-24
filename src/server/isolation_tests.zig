//! What a pane the owner opens may read with isolation on: the default
//! `grants.interactive` (itself, its own session) and `read *`
//! set back in its place.

const std = @import("std");
const stream_capability = @import("../core/root.zig").version.stream_capability;
const proto = @import("proto");
const g = proto.grants;
const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const config = @import("../config.zig");
const theme_verbs = @import("theme_verbs.zig");
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqualStrings = std.testing.expectEqualStrings;
const expectEqual = std.testing.expectEqual;

/// Sessions s0 (w0 = [p0 | p1]) and s1 (w1 = [p2]), all opened by the
/// owner under `interactive`, with isolation on; then a theme change.
fn setUp(interactive: []const g.Grant) !*Daemon {
    const d = try Daemon.create();
    errdefer d.destroy();
    try d.registry.setPolicy(.{ .isolation = true, .interactive = interactive });
    try d.ok(&d.owner, "session.create", "{\"name\":\"one\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
    try d.ok(&d.owner, "pane.split", "{\"pane\":\"p0\",\"axis\":\"cols\",\"argv\":[\"true\"]}");
    try d.ok(&d.owner, "session.create", "{\"name\":\"two\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\",\"argv\":[\"true\"]}");
    // The programs may exit at any moment; keep the principals live.
    for ([_][]const u8{ "p0", "p1", "p2" }) |id| d.registry.entries.items[
        @intCast(
            d.product.pane(id).?.principal,
        )
    ].root = null;
    var themes: theme_verbs.Themes = .{ .product = &d.product, .io = std.testing.io };
    defer themes.deinit();
    var scratch = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer scratch.deinit();
    _ = try themes.configure(scratch.allocator(), .{});
    _ = try themes.configure(scratch.allocator(), .{ .mode = .light });
    return d;
}

/// Every event an `events` replay from the start writes for `conn`.
fn replay(d: *Daemon, conn: *proto.Connection) ![]u8 {
    conn.output.clearRetainingCapacity();
    conn.sent = 0;
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":900,\"verb\":\"events\",\"params\":{{\"after\":\"{s}:0\",\"follow\":false}}}}",
        .{d.events.source},
    );
    defer a.free(line);
    try d.dispatcher.message(conn, .{ .ndjson = line });
    return a.dupe(u8, conn.output.items);
}

fn has(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

test "a pane reads what grants.interactive gives it; theme.changed and server.stopping reach it anyway" {
    const narrow = [_]g.Grant{
        .{ .right = .write, .scope = "self" },
        .{ .right = .spawn, .scope = "self" },
    };
    const wide = [_]g.Grant{
        .{ .right = .read, .scope = "*" },
        .{ .right = .write, .scope = "self" },
        .{ .right = .spawn, .scope = "self" },
    };
    const cases = [_]struct {
        grants: []const g.Grant,
        /// `pane.capture` of p1 (p0's session) and of p2 (session s1).
        same: []const u8,
        other: []const u8,
        /// Whether p0 reads theme:root and server:root (the events reach it anyway).
        reads_root: bool,
    }{
        // The default: `{session}` became p0's own session.
        .{
            .grants = &config.interactive_grants,
            .same = "ok",
            .other = "denied.read",
            .reads_root = false,
        },
        .{ .grants = &narrow, .same = "denied.read", .other = "denied.read", .reads_root = false },
        // `read *` gives a pane today's reach.
        .{ .grants = &wide, .same = "ok", .other = "ok", .reads_root = true },
    };
    for (cases) |c| {
        const d = try setUp(c.grants);
        defer d.destroy();
        var pane = d.connection(d.product.pane("p0").?.principal);
        defer pane.deinit();
        try d.expectCode(&pane, "pane.capture", "{\"pane\":\"p1\"}", c.same);
        try d.expectCode(&pane, "pane.capture", "{\"pane\":\"p2\"}", c.other);
        for ([_][]const u8{ "theme", "server" }) |kind| {
            const at: g.Resource = .{ .kind = kind, .id = "root" };
            const reads = d.registry.allows(pane.identity, .read, at, g.nowSeconds());
            try expectEqual(c.reads_root, reads);
        }
        try d.ok(&d.owner, "server.stop", "{}");
        const seen = try replay(d, &pane);
        defer a.free(seen);
        try expectEqual(std.mem.eql(u8, c.other, "ok"), has(seen, "\"pane\":\"p2\""));
        try expectEqual(std.mem.eql(u8, c.other, "ok"), has(seen, "\"session\":\"s1\""));
        try expect(has(seen, "\"theme.changed\""));
        try expect(has(seen, "\"server.stopping\""));
    }
}

test "pane.get gives a default pane itself, not a pane of another session; outside a pane it needs pane" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var pane = d.connection(d.product.pane("p1").?.principal);
    defer pane.deinit();
    var r = try d.call(&pane, "pane.get", "{}");
    defer r.deinit();
    const got = (r.value.object.get("ok") orelse return error.CallFailed).object;
    try expectEqualStrings("p1", got.get("pane").?.string);
    try expectEqualStrings("w0", got.get("workspace").?.string);
    try expectEqualStrings("s0", got.get("session").?.string);
    try expectEqualStrings("tile", got.get("layer").?.string);
    try expect(got.get("cols").?.integer > 0 and got.get("rows").?.integer > 0);
    try expect(got.get("screens").?.array.items.len == 0);
    try expect(got.get("tags") != null and got.get("attention") != null);
    try expectEqualStrings("denied.read", try d.code(&pane, "pane.get", "{\"pane\":\"p2\"}"));
    try expectEqualStrings("invalid_params.pane", try d.code(&d.owner, "pane.get", "{}"));
    try expectEqualStrings("ok", try d.code(&d.owner, "pane.get", "{\"pane\":\"p2\"}"));
}

test "a default pane tags itself, sets its own attention and restore spec and reads itself; another pane is refused" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var pane = d.connection(d.product.pane("p0").?.principal);
    defer pane.deinit();
    try d.ok(
        &pane,
        "pane.tag",
        "{\"pane\":\"p0\",\"set\":[{\"key\":\"app\",\"value\":\"cargo\"},{\"key\":\"title\"," ++
            "\"value\":\"build\"}]}",
    );

    try d.ok(
        &pane,
        "pane.attention",
        "{\"pane\":\"p0\",\"level\":\"warn\",\"reason\":\"tests failed\"}",
    );

    try d.ok(
        &pane,
        "pane.set_restore",
        "{\"pane\":\"p0\",\"restore\":\"relaunch\",\"argv\":[\"cargo\",\"watch\"]}",
    );

    {
        var r = try d.call(&pane, "pane.get", "{}");
        defer r.deinit();
        const got = (r.value.object.get("ok") orelse return error.CallFailed).object;
        try expectEqualStrings("p0", got.get("pane").?.string);
        try expectEqualStrings("warn", got.get("attention").?.string);
        const tags = got.get("tags").?;
        const out = try std.json.Stringify.valueAlloc(a, tags, .{});
        defer a.free(out);
        try expect(has(out, "\"cargo\"") and has(out, "\"build\""));
    }

    try expectEqualStrings("relaunch", @tagName(d.product.pane("p0").?.spec.?.mode));
    // p1 is in the pane's session, so it may read it, but the owner opened
    // it: no write. p2 is in another session: neither.
    for ([_][]const u8{ "p1", "p2" }) |other| {
        var params: [256]u8 = undefined;
        const tag = try std.fmt.bufPrint(
            &params,
            "{{\"pane\":\"{s}\",\"set\":[{{\"key\":\"app\",\"value\":\"x\"}}]}}",
            .{other},
        );
        try expect(has(try d.code(&pane, "pane.tag", tag), "denied."));
        const att = try std.fmt.bufPrint(
            &params,
            "{{\"pane\":\"{s}\",\"level\":\"warn\"}}",
            .{other},
        );
        try expect(has(try d.code(&pane, "pane.attention", att), "denied."));
        const restore = try std.fmt.bufPrint(
            &params,
            "{{\"pane\":\"{s}\",\"restore\":\"archive\"}}",
            .{other},
        );
        try expect(has(try d.code(&pane, "pane.set_restore", restore), "denied."));
        const send = try std.fmt.bufPrint(&params, "{{\"pane\":\"{s}\",\"text\":\"x\"}}", .{other});
        try expect(has(try d.code(&pane, "pane.send", send), "denied."));
        const kill = try std.fmt.bufPrint(&params, "{{\"pane\":\"{s}\"}}", .{other});
        try expect(has(try d.code(&pane, "pane.kill", kill), "denied."));
    }

    try expectEqualStrings("ok", try d.code(&pane, "pane.get", "{\"pane\":\"p1\"}"));
    try expectEqualStrings("denied.read", try d.code(&pane, "pane.get", "{\"pane\":\"p2\"}"));
    try expect(d.product.pane("p1").?.tags.items.items.len == 2); // only owner and app
    try expectEqualStrings("none", @tagName(d.product.pane("p1").?.attention.level));
}

test "a default pane does not arrange its own pane: that needs write on the workspace" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var pane = d.connection(d.product.pane("p0").?.principal);
    defer pane.deinit();
    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "pane.resize", "{\"pane\":\"p0\",\"direction\":\"right\",\"cells\":1}"),
    );
    try expectEqualStrings("denied.write", try d.code(&pane, "pane.stash", "{\"pane\":\"p0\"}"));
    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "pane.place", "{\"pane\":\"p0\",\"float\":{\"preset\":\"center\"}}"),
    );
}

fn listed(d: *Daemon, conn: *proto.Connection) ![]u8 {
    var r = try d.call(conn, "notify.list", "{\"history\":true}");
    defer r.deinit();
    return std.json.Stringify.valueAlloc(a, r.value.object.get("ok").?, .{});
}

test "a default pane posts about itself, at most normal, its tag its own; it reads notifications about its session's panes" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var pane = d.connection(d.product.pane("p0").?.principal);
    defer pane.deinit();
    var r = try d.call(
        &pane,
        "notify.post",
        "{\"summary\":\"tests failed\",\"urgency\":\"critical\",\"tag\":\"restore:s0\"}",
    );

    defer r.deinit();
    const got = (r.value.object.get("ok") orelse return error.CallFailed).object;
    try expectEqualStrings("p0", got.get("source").?.object.get("pane").?.string);
    const n = d.product.notices.find(got.get("id").?.string).?;
    try expectEqualStrings("p0", n.subject.?);
    try expectEqualStrings("normal", @tagName(n.urgency));
    try expectEqualStrings("accent", @tagName(n.style));
    var name_buf: [24]u8 = undefined;
    try expect(
        std.mem.startsWith(
            u8,
            n.tag,
            g.name(n.principal, &name_buf),
        ) and std.mem.endsWith(u8, n.tag, ".restore:s0"),
    );

    // About a pane it did not create: refused, in its session or not.
    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "notify.post", "{\"summary\":\"x\",\"subject\":\"p1\"}"),
    );

    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "notify.post", "{\"summary\":\"x\",\"subject\":\"p2\"}"),
    );

    // It reads what is about its own session's panes, not about the server
    // or another session.
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"about p1\",\"subject\":\"p1\"}");

    try d.ok(&d.owner, "notify.post", "{\"summary\":\"about p2\",\"subject\":\"p2\"}");
    try d.ok(&d.owner, "notify.post", "{\"summary\":\"server\"}");
    const seen = try listed(d, &pane);
    defer a.free(seen);
    try expect(has(seen, "tests failed") and has(seen, "about p1"));
    try expect(!has(seen, "about p2") and !has(seen, "\"server\""));
}

test "a default pane cannot close, dismiss or read another app's notification" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var p0 = d.connection(d.product.pane("p0").?.principal);
    defer p0.deinit();
    var p1 = d.connection(d.product.pane("p1").?.principal);
    defer p1.deinit();
    try d.ok(&p1, "notify.post", "{\"summary\":\"theirs\"}");
    try d.ok(&p0, "notify.post", "{\"summary\":\"mine\"}");
    try expectEqualStrings("denied.write", try d.code(&p0, "notify.close", "{\"id\":\"n0\"}"));
    try expectEqualStrings("denied.write", try d.code(&p0, "notify.dismiss", "{\"id\":\"n0\"}"));
    try expectEqualStrings("denied.write", try d.code(&p0, "notify.read", "{\"id\":\"n0\"}"));
    try expect(d.product.notices.find("n0").?.closed == null);
    try d.ok(&p0, "notify.close", "{\"id\":\"n1\"}");
    // The same tag from two apps of one namespace stays two notifications.
    try d.ok(&p0, "notify.post", "{\"summary\":\"a\",\"tag\":\"build\"}");
    try d.ok(&p1, "notify.post", "{\"summary\":\"b\",\"tag\":\"build\"}");
    try expectEqual(@as(usize, 4), d.product.notices.list.items.len);
}

test "a burst of posts folds into one notification with the count" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var pane = d.connection(d.product.pane("p0").?.principal);
    defer pane.deinit();
    for (0..100) |_| try d.ok(&pane, "notify.post", "{\"summary\":\"spam\"}");
    const st = &d.product.notices;
    const burst = d.product.notify.limits.burst;
    try expect(st.list.items.len <= burst + 1);
    var folds: usize = 0;
    for (st.list.items) |n| if (n.origin == .server) {
        folds += 1;
        try expectEqual(@as(u32, @intCast(100 - (st.list.items.len - 1))), n.count);
        try expect(std.mem.endsWith(u8, n.summary, "more"));
        // Its poster cannot withdraw it.
        var params: [64]u8 = undefined;
        try expectEqualStrings(
            "denied.write",
            try d.code(
                &pane,
                "notify.close",
                try std.fmt.bufPrint(&params, "{{\"id\":\"{s}\"}}", .{n.id}),
            ),
        );
    };
    try expectEqual(@as(usize, 1), folds);
    // The owner is not limited.
    const before = st.list.items.len;
    for (0..10) |_| try d.ok(&d.owner, "notify.post", "{\"summary\":\"mine\"}");
    try expectEqual(before + 10, st.list.items.len);
}

/// Desktop-shaped principals of namespace `desk`: one with write and
/// spawn on session s0, one with them on the server.
fn desktops(d: *Daemon) !struct { session: g.Id, server: g.Id } {
    return .{
        .session = try d.principal(
            &.{
                .{ .right = .write, .scope = "session:s0" },
                .{ .right = .spawn, .scope = "session:s0" },
            },
            "desk",
        ),
        .server = try d.principal(
            &.{
                .{ .right = .write, .scope = "server:root" },
                .{ .right = .spawn, .scope = "server:root" },
            },
            "desk",
        ),
    };
}

/// `conn` is a screen of session s0 that streams `pane` (on stream `id`).
fn view(d: *Daemon, conn: *proto.Connection, pane: []const u8, id: u32) !void {
    const stream = @import("../stream/root.zig").stream;
    if (d.product.screens.of(conn) == null) {
        try d.ok(conn, "screen.hello", "{\"session\":\"s0\"}");
        try conn.caps.append(a, stream_capability);
    }
    const attach = try std.fmt.allocPrint(
        a,
        "{{\"pane\":\"{s}\",\"mode\":\"emulate\",\"formats\":[\"vt\"],\"size\":{{\"cols\":80," ++
            "\"rows\":24}}}}",
        .{pane},
    );
    defer a.free(attach);
    try d.server.message(
        conn,
        .{ .frame = .{ .kind = stream.Kind.attach, .stream = id, .payload = attach } },
    );
}

fn paneOf(d: *Daemon, conn: *proto.Connection, verb: []const u8, params: []const u8) ![]u8 {
    var r = try d.call(conn, verb, params);
    defer r.deinit();
    const ok = r.value.object.get("ok") orelse {
        std.debug.print("{s} failed: {s}\n", .{ verb, conn.output.items });
        return error.CallFailed;
    };
    return a.dupe(u8, ok.object.get("pane").?.string);
}

test "an app cannot move screens, show global popups or open drawers through its own pane; a session or server principal can" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var pane = d.connection(d.product.pane("p0").?.principal);
    defer pane.deinit();
    const who = try desktops(d);
    var session = d.connection(who.session);
    defer session.deinit();
    var server = d.connection(who.server);
    defer server.deinit();
    var screen = d.connection(g.owner);
    defer screen.deinit();
    defer d.server.closed(&screen);
    try view(d, &screen, "p0", 1);

    // Moving the screens that view the app's own pane.
    for ([_][2][]const u8{
        .{ "screen.focus", "{\"from_pane\":\"p0\",\"pane\":\"p1\"}" },
        .{ "screen.show", "{\"from_pane\":\"p0\",\"workspace\":\"w0\"}" },
        .{ "screen.switch", "{\"from_pane\":\"p0\",\"session\":\"s0\"}" },
        .{ "screen.run", "{\"from_pane\":\"p0\",\"command\":\"zoom\"}" },
    }) |v| {
        try expectEqualStrings("denied.write", try d.code(&pane, v[0], v[1]));
        try expectEqualStrings("ok", try d.code(&session, v[0], v[1]));
    }
    // Naming the screen by id or name, with no keypress: a desktop with
    // write on the server may, an app may not.
    const id = d.product.screens.of(&screen).?.id;
    const name = d.product.screens.of(&screen).?.name;
    for ([_][]const u8{ id, name }) |ref| {
        const focus = try std.fmt.allocPrint(a, "{{\"screen\":\"{s}\",\"pane\":\"p1\"}}", .{ref});
        defer a.free(focus);
        const show = try std.fmt.allocPrint(
            a,
            "{{\"screen\":\"{s}\",\"workspace\":\"w0\"}}",
            .{ref},
        );
        defer a.free(show);
        const sw = try std.fmt.allocPrint(a, "{{\"screen\":\"{s}\",\"session\":\"s0\"}}", .{ref});
        defer a.free(sw);
        const run = try std.fmt.allocPrint(a, "{{\"screen\":\"{s}\",\"command\":\"zoom\"}}", .{ref});
        defer a.free(run);
        for ([_][2][]const u8{
            .{ "screen.focus", focus },
            .{ "screen.show", show },
            .{ "screen.switch", sw },
            .{ "screen.run", run },
        }) |v| {
            try expectEqualStrings("denied.write", try d.code(&pane, v[0], v[1]));
            try expectEqualStrings("ok", try d.code(&server, v[0], v[1]));
        }
    }
    // Exactly one of screen, ticket or from_pane.
    for ([_][2][]const u8{
        .{ "screen.focus", "{\"pane\":\"p1\"}" },
        .{ "screen.focus", "{\"screen\":\"1\",\"from_pane\":\"p0\",\"pane\":\"p1\"}" },
        .{ "screen.switch", "{\"session\":\"s0\"}" },
    }) |v| try expectEqualStrings("invalid_params.screen", try d.code(&server, v[0], v[1]));

    // Session drawers.
    const drawer = "{\"session\":\"s0\",\"slot\":\"left\",\"argv\":[\"true\"]}";
    try expectEqualStrings("denied.spawn", try d.code(&pane, "drawer.set", drawer));
    try expectEqualStrings("ok", try d.code(&session, "drawer.set", drawer));
    for ([_][]const u8{ "drawer.toggle", "drawer.focus" }) |verb| {
        const from = "{\"session\":\"s0\",\"slot\":\"left\",\"from_pane\":\"p0\"}";
        try expectEqualStrings("denied.write", try d.code(&pane, verb, from));
        try expectEqualStrings("ok", try d.code(&session, verb, from));
    }
    const clear = "{\"session\":\"s0\",\"slot\":\"left\"}";
    try expectEqualStrings("denied.write", try d.code(&pane, "drawer.clear", clear));
    try expectEqualStrings("ok", try d.code(&session, "drawer.clear", clear));

    // Global popups: opening one, and showing it on the screens viewing p0.
    const global = "{\"scope\":\"global\",\"argv\":[\"true\"],\"on_exit\":\"keep\"}";
    try expectEqualStrings("denied.spawn", try d.code(&pane, "pane.popup", global));
    try expectEqualStrings("denied.spawn", try d.code(&session, "pane.popup", global));
    const popup = try paneOf(d, &server, "pane.popup", global);
    defer a.free(popup);
    const toggle = try std.fmt.allocPrint(a, "{{\"from_pane\":\"p0\",\"pane\":\"{s}\"}}", .{popup});
    defer a.free(toggle);
    try expect(has(try d.code(&pane, "popup.toggle", toggle), "denied."));
    try expectEqualStrings("ok", try d.code(&server, "popup.toggle", toggle));
}

test "a global popup the owner opened may hide itself through its own pane, not show itself" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    const popup = try paneOf(
        d,
        &d.owner,
        "pane.popup",
        "{\"scope\":\"global\",\"argv\":[\"true\"],\"on_exit\":\"keep\"}",
    );

    defer a.free(popup);
    const p = d.product.pane(popup).?;
    d.registry.entries.items[@intCast(p.principal)].root = null;
    var app = d.connection(p.principal);
    defer app.deinit();
    var screen = d.connection(g.owner);
    defer screen.deinit();
    defer d.server.closed(&screen);
    try view(d, &screen, popup, 1);
    var params: [128]u8 = undefined;
    try expectEqualStrings(
        "ok",
        try d.code(
            &app,
            "popup.toggle",
            try std.fmt.bufPrint(
                &params,
                "{{\"from_pane\":\"{s}\",\"pane\":\"{s}\",\"show\":false}}",
                .{ popup, popup },
            ),
        ),
    );

    try expectEqualStrings(
        "denied.write",
        try d.code(
            &app,
            "popup.toggle",
            try std.fmt.bufPrint(
                &params,
                "{{\"from_pane\":\"{s}\",\"pane\":\"{s}\",\"show\":true}}",
                .{ popup, popup },
            ),
        ),
    );

    try expectEqualStrings(
        "denied.write",
        try d.code(
            &app,
            "popup.toggle",
            try std.fmt.bufPrint(
                &params,
                "{{\"from_pane\":\"{s}\",\"pane\":\"{s}\"}}",
                .{ popup, popup },
            ),
        ),
    );
}

test "an app opens one popup anchored to its own pane, only while a screen shows the pane" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var app = d.connection(d.product.pane("p0").?.principal);
    defer app.deinit();
    var other = d.connection(d.product.pane("p1").?.principal);
    defer other.deinit();
    const who = try desktops(d);
    var desk = d.connection(who.server);
    defer desk.deinit();
    const open = "{\"argv\":[\"true\"],\"on_exit\":\"keep\",\"title\":\"dialog\"}";
    // No screen shows p0 yet.
    try expectEqualStrings("not_found.viewer", try d.code(&app, "pane.popup", open));
    var screen = d.connection(g.owner);
    defer screen.deinit();
    defer d.server.closed(&screen);
    try view(d, &screen, "p0", 1);
    const popup = try paneOf(d, &app, "pane.popup", open);
    defer a.free(popup);
    const p = d.product.pane(popup).?;
    try expectEqual(@import("../core/root.zig").float_geometry.Layer.popup, p.layer);
    try expectEqualStrings("p0", p.float.?.anchor.?);
    try expect(p.float.?.screen == null);
    try expectEqualStrings("w0", p.workspace.?.id);
    try expectEqual(d.product.pane("p0").?.principal, d.registry.get(p.principal).?.parent.?);
    // One at a time.
    try expectEqualStrings("conflict.popup_open", try d.code(&app, "pane.popup", open));
    // It names no other pane; p1's own program is not shown on any screen.
    try expectEqualStrings(
        "invalid_params.unknown",
        try d.code(&app, "pane.popup", "{\"pane\":\"p1\",\"argv\":[\"true\"]}"),
    );

    try expectEqualStrings("not_found.viewer", try d.code(&other, "pane.popup", open));
    // A popup does not anchor a popup; outside a pane a ticket is needed.
    d.registry.entries.items[@intCast(p.principal)].root = null;
    var inner = d.connection(p.principal);
    defer inner.deinit();
    try expectEqualStrings("conflict.layer", try d.code(&inner, "pane.popup", open));
    try expectEqualStrings("denied.popup_ticket", try d.code(&desk, "pane.popup", open));
    // It goes with its pane's program.
    d.product.pane("p0").?.pane.status = .{ .code = 0 };
    try @import("floats.zig").tick(&d.product);
    try expect(p.float.?.orphaned);
}

test "a screen shows an anchored popup while it shows the popup's pane, focused only from that pane" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
    var one = try harness.Screen.init(100, 32);
    defer one.deinit();
    var two = try harness.Screen.init(100, 32);
    defer two.deinit();
    try one.sync(d);
    try two.sync(d);
    try two.app.run(.{ .local = .workspace_next });
    try expect(one.app.visibleNow("p0") and !two.app.visibleNow("p0"));
    var app = d.connection(d.product.pane("p0").?.principal);
    defer app.deinit();
    var screen = d.connection(g.owner);
    defer screen.deinit();
    defer d.server.closed(&screen);
    try view(d, &screen, "p0", 1);
    const focused = try a.dupe(u8, one.app.focus.?);
    defer a.free(focused);
    const popup = try paneOf(d, &app, "pane.popup", "{\"argv\":[\"true\"],\"on_exit\":\"keep\"}");
    defer a.free(popup);
    try one.sync(d);
    try two.sync(d);
    try expect(one.app.visibleNow(popup));
    try expect(!two.app.visibleNow(popup));
    try expectEqualStrings(if (std.mem.eql(u8, focused, "p0")) popup else focused, one.app.focus.?);
    // The other screen shows it once it goes to the pane's workspace.
    try two.app.run(.{ .local = .workspace_next });
    try expect(two.app.visibleNow("p0") and two.app.visibleNow(popup));
}

test "an app cannot change a session it did not create, register keys or presets, or set status rules; a session or server principal can" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var pane = d.connection(d.product.pane("p0").?.principal);
    defer pane.deinit();
    const who = try desktops(d);
    var session = d.connection(who.session);
    defer session.deinit();
    var server = d.connection(who.server);
    defer server.deinit();

    // On the session: the app holds only read on it.
    for ([_][3][]const u8{
        .{
            "session.tag",
            "{\"session\":\"s0\",\"set\":[{\"key\":\"k\",\"value\":\"v\"}]}",
            "denied.write",
        },
        .{ "session.rename", "{\"session\":\"s0\",\"name\":\"uno\"}", "denied.write" },
        .{
            "workspace.apply",
            "{\"session\":\"s0\",\"tree\":{\"argv\":[\"true\"]}}",
            "denied.spawn",
        },
        .{
            "status.rule.set",
            "{\"id\":\"desk.x\",\"on\":[\"command.finished\"],\"format\":\"x\",\"ttl_ms\":1000," ++
                "\"scope\":\"s0\"}",
            "denied.write",
        },
    }) |v| {
        try expectEqualStrings(v[2], try d.code(&pane, v[0], v[1]));
        try expectEqualStrings("ok", try d.code(&session, v[0], v[1]));
    }
    try d.ok(&d.owner, "session.create", "{\"name\":\"three\"}");
    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "session.remove", "{\"session\":\"s2\"}"),
    );
    try expectEqualStrings(
        "denied.write",
        try d.code(&session, "session.remove", "{\"session\":\"s2\"}"),
    );
    try expectEqualStrings("ok", try d.code(&server, "session.remove", "{\"session\":\"s2\"}"));

    // On the server.
    for ([_][2][]const u8{
        .{
            "keys.register",
            "{\"name\":\"desk\",\"binds\":[],\"labels\":[{\"map\":\"main\",\"keys\":\"d\"," ++
                "\"label\":\"desk\"}]}",
        },
        .{ "floats.register", "{\"name\":\"desk.wide\",\"width\":\"80%\"}" },
        .{
            "status.rule.set",
            "{\"id\":\"desk.y\",\"on\":[\"command.finished\"],\"format\":\"y\",\"ttl_ms\":1000}",
        },
        .{ "rule.set", "{\"id\":\"desk.z\",\"when\":{\"app\":\"htop\"},\"stashed\":true}" },
    }) |v| {
        try expectEqualStrings("denied.write", try d.code(&pane, v[0], v[1]));
        try expectEqualStrings("denied.write", try d.code(&session, v[0], v[1]));
        try expectEqualStrings("ok", try d.code(&server, v[0], v[1]));
    }
    // A pane cannot make itself a screen, so it mints no tickets.
    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "screen.hello", "{\"session\":\"s0\"}"),
    );
}

test "rule.set adds or replaces a namespaced placement rule after the config's; rule.clear removes it" {
    const rules = @import("rules.zig");
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    const config_rules = [_]rules.Rule{.{ .when = .{ .app = "htop" }, .layer = .tile }};
    d.product.rules = &config_rules;
    var pane = d.connection(d.product.pane("p0").?.principal);
    defer pane.deinit();
    var desk = d.connection((try desktops(d)).server);
    defer desk.deinit();
    var other = d.connection(
        try d.principal(&.{.{ .right = .write, .scope = "server:root" }}, "other"),
    );
    defer other.deinit();

    try d.ok(
        &desk,
        "rule.set",
        "{\"id\":\"desk.top\",\"when\":{\"app\":\"htop\"},\"float\":\"desk.big\"," ++
            "\"tags\":[{\"key\":\"kind\",\"value\":\"mon\"}]}",
    );
    try d.ok(
        &desk,
        "rule.set",
        "{\"id\":\"desk.git\",\"when\":{\"app\":\"lazygit\"},\"workspace\":\"git\"}",
    );
    try d.ok(
        &desk,
        "rule.set",
        "{\"id\":\"desk.top\",\"when\":{\"app\":\"htop\"},\"stashed\":true}",
    );
    const events = try replay(d, &d.owner);
    defer a.free(events);
    try expect(
        has(events, "\"type\":\"rule.changed\"") and has(
            events,
            "\"placement\":{\"when\":{\"app\":\"htop\"},\"stashed\":true}",
        ),
    );
    // Match order: config, then runtime in first-set order; a replacement keeps its place.
    var list = try d.call(&desk, "rule.list", "{}");
    defer list.deinit();
    const items = list.value.object.get("ok").?.object.get("rules").?.array.items;
    try expectEqual(@as(usize, 3), items.len);
    try expectEqualStrings("config", items[0].object.get("origin").?.string);
    try expectEqualStrings("desk.top", items[1].object.get("id").?.string);
    try expect(items[1].object.get("float") == null and items[1].object.get("stashed").?.bool);
    try expectEqualStrings("desk.git", items[2].object.get("id").?.string);
    // The user's layer wins; the desktop's stash fills its own field.
    const e = rules.effects(d.product.ruleView(), .{ .app = "htop" });
    try expectEqual(rules.Layer.tile, e.layer.?);
    try expect(e.stashed.?);

    // Another namespace, venomx.*, a pane without write, a bad field.
    for ([_][3][]const u8{
        .{ "rule.set", "{\"id\":\"desk.top\",\"stashed\":false}", "denied.namespace" },
        .{ "rule.clear", "{\"id\":\"desk.top\"}", "denied.namespace" },
    }) |v| try expectEqualStrings(v[2], try d.code(&other, v[0], v[1]));
    try expectEqualStrings(
        "denied.namespace",
        try d.code(&d.owner, "rule.set", "{\"id\":\"venomx.x\"}"),
    );
    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "rule.clear", "{\"id\":\"desk.top\"}"),
    );
    try expectEqualStrings(
        "invalid_params.rule",
        try d.code(&desk, "rule.set", "{\"id\":\"desk.x\",\"float\":\"big\"}"),
    );
    try expectEqualStrings(
        "invalid_params.rule",
        try d.code(
            &desk,
            "rule.set",
            "{\"id\":\"desk.x\",\"tags\":[{\"key\":\"owner\",\"value\":\"x\"}]}",
        ),
    );

    try d.ok(&desk, "rule.clear", "{\"id\":\"desk.top\"}");
    try expectEqualStrings(
        "not_found.rule",
        try d.code(&desk, "rule.clear", "{\"id\":\"desk.top\"}"),
    );
    try expectEqual(@as(usize, 1), d.product.runtime_rules.items.items.len);
    const after = try replay(d, &d.owner);
    defer a.free(after);
    try expect(has(after, "\"type\":\"rule.cleared\""));
}

test "a default pane names its own keys with keys.hint; another pane is refused" {
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    var pane = d.connection(d.product.pane("p0").?.principal);
    defer pane.deinit();
    const keys_registry = @import("keys_registry.zig");
    try d.ok(
        &pane,
        "keys.hint",
        "{\"hints\":[{\"key\":\"tab\",\"label\":\"next field\",\"short\":\"next\"},{\"key\":\"g " ++
            "g\",\"label\":\"top\"}]}",
    );

    const set = keys_registry.paneHints(&d.product, "p0");
    try expectEqual(@as(usize, 2), set.len);
    try expectEqualStrings("next", set[0].short.?);
    try expectEqualStrings("g g", set[1].key);
    try expectEqualStrings(
        "denied.write",
        try d.code(
            &pane,
            "keys.hint",
            "{\"pane\":\"p1\",\"hints\":[{\"key\":\"q\",\"label\":\"quit\"}]}",
        ),
    );

    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "keys.hint", "{\"pane\":\"p2\",\"hints\":[]}"),
    );

    try expect(keys_registry.paneHints(&d.product, "p1").len == 0);
    try expectEqualStrings(
        "invalid_params.hints",
        try d.code(&pane, "keys.hint", "{\"hints\":[{\"key\":\"mod+\",\"label\":\"x\"}]}"),
    );

    // A tiled pane may not ask for the next key: only a popup a key opened.
    try expectEqualStrings(
        "denied.capture",
        try d.code(&pane, "keys.hint", "{\"hints\":[],\"capture\":true}"),
    );

    // Its session's screens hear of it.
    const log = try replay(d, &d.owner);
    defer a.free(log);
    try expect(has(log, "keys.hints_changed") and has(log, "next field"));
    // None clears them.
    try d.ok(&pane, "keys.hint", "{\"pane\":\"p0\"}");
    try expect(keys_registry.paneHints(&d.product, "p0").len == 0);
}

fn codeVia(
    disp: *proto.Dispatcher,
    conn: *proto.Connection,
    verb: []const u8,
    params: []const u8,
    buf: []u8,
) ![]const u8 {
    conn.output.clearRetainingCapacity();
    conn.sent = 0;
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":1,\"verb\":\"{s}\",\"params\":{s}}}",
        .{ verb, params },
    );
    defer a.free(line);
    try disp.message(conn, .{ .ndjson = line });
    const r = try std.json.parseFromSlice(
        std.json.Value,
        a,
        std.mem.trimEnd(u8, conn.output.items, "\n"),
        .{},
    );
    defer r.deinit();
    const e = r.value.object.get("error") orelse return "ok";
    const c = e.object.get("code").?.string;
    @memcpy(buf[0..c.len], c);
    return buf[0..c.len];
}

test "the settings popup's grants change the config and nothing else" {
    const cfg = @import("cfg");
    const status_config = @import("../status/root.zig").config;
    const keys = @import("../core/root.zig").keys;
    // The grants of the built-in settings bind, as written.
    const builtin = try std.json.parseFromSlice(std.json.Value, a, keys.builtin_json, .{});
    defer builtin.deinit();
    const grants = builtin.value.object.get("root").?.object.get(
        "mod+,",
    ).?.object.get("args").?.object.get(
        "grants",
    ).?;

    for (grants.array.items) |item| try expect(
        !std.mem.eql(u8, item.object.get("scope").?.string, "*"),
    );

    const grants_json = try std.json.Stringify.valueAlloc(a, grants, .{});
    defer a.free(grants_json);
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
    defer a.free(base);
    const user = try std.fs.path.join(a, &.{ base, "config.json" });
    defer a.free(user);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config.json", .data = "{}" });
    const StatusConfig = @import("../core/root.zig").status_layout.StatusConfig;
    const Store = cfg.Store(struct { status: StatusConfig = .{} }, &.{});
    var store = try Store.init(a, .{ .io = std.testing.io, .path = user });
    defer store.deinit();
    const d = try setUp(&config.interactive_grants);
    defer d.destroy();
    const bindings = d.product.bindings() ++
        .{proto.Binding{ .verb = "events", .handler = proto.VerbHandler.init(&d.events) }} ++
        store.bindings();

    const schema = comptime cfg.mergeWith(
        @import("../manifest.zig").core_model,
        .{ .errors = &status_config.config_errors },
    );

    var dispatcher = try proto.Dispatcher.init(a, &schema, &bindings, .{}, null);
    defer dispatcher.deinit();
    const params = try std.fmt.allocPrint(
        a,
        "{{\"scope\":\"global\",\"argv\":[\"true\"],\"on_exit\":\"keep\",\"grants\":{s}}}",
        .{grants_json},
    );

    defer a.free(params);
    const popup = try paneOf(d, &d.owner, "pane.popup", params);
    defer a.free(popup);
    const p = d.product.pane(popup).?;
    d.registry.entries.items[@intCast(p.principal)].root = null;
    var app = d.connection(p.principal);
    defer app.deinit();
    var buf: [64]u8 = undefined;
    try expectEqualStrings(
        "ok",
        try codeVia(
            &dispatcher,
            &app,
            "config.set",
            "{\"key\":\"status.position\",\"value\":\"bottom\"}",
            &buf,
        ),
    );

    try expectEqualStrings(
        "ok",
        try codeVia(&dispatcher, &app, "config.unset", "{\"key\":\"status.position\"}", &buf),
    );

    try expectEqualStrings("ok", try codeVia(&dispatcher, &app, "config.reload", "{}", &buf));
    // It names the server's config file in its title.
    try expectEqualStrings("ok", try codeVia(&dispatcher, &app, "server.get", "{}", &buf));
    try expectEqualStrings(
        "denied.write",
        try codeVia(&dispatcher, &app, "pane.kill", "{\"pane\":\"p0\"}", &buf),
    );

    try expectEqualStrings(
        "denied.write",
        try codeVia(&dispatcher, &app, "session.create", "{\"name\":\"three\"}", &buf),
    );

    try expectEqualStrings("denied.admin", try codeVia(&dispatcher, &app, "audit", "{}", &buf));
}

test "an isolated pane owns one tray item: in its session, gone with the pane; a second one or a click target is denied" {
    const narrow = [_]g.Grant{
        .{ .right = .write, .scope = "self" },
        .{ .right = .spawn, .scope = "self" },
    };

    const d = try setUp(&narrow);
    defer d.destroy();
    var pane = d.connection(d.product.pane("p0").?.principal);
    defer pane.deinit();
    // Not on the server or its session: those are a desktop's.
    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "status.set", "{\"id\":\"user.build\",\"text\":\"ok\"}"),
    );

    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "status.set", "{\"id\":\"user.build\",\"text\":\"ok\",\"scope\":\"s0\"}"),
    );

    // Not on another pane.
    try expectEqualStrings(
        "denied.write",
        try d.code(&pane, "status.set", "{\"id\":\"user.build\",\"text\":\"ok\",\"pane\":\"p1\"}"),
    );

    try expectEqualStrings(
        "ok",
        try d.code(
            &pane,
            "status.set",
            "{\"id\":\"user.build\",\"text\":\"ok\",\"icon\":\"B\",\"pane\":\"p0\"}",
        ),
    );

    const s = d.product.status.segment("user.build").?;
    try expectEqualStrings("s0", s.scope);
    try expectEqualStrings("tray", s.group.?);
    try expectEqualStrings("p0", s.pane.?);
    try expectEqual(@import("../status/root.zig").segments.OnClick.focus, s.on_click.?);
    // Replacing its own item is fine; a second one, a click target, a
    // long text or another group is not.
    try expectEqualStrings(
        "ok",
        try d.code(
            &pane,
            "status.set",
            "{\"id\":\"user.build\",\"text\":\"failed\",\"pane\":\"p0\",\"on_click\":\"event\"}",
        ),
    );

    try expectEqualStrings(
        "denied.tray_item",
        try d.code(&pane, "status.set", "{\"id\":\"user.other\",\"text\":\"x\",\"pane\":\"p0\"}"),
    );

    try expectEqualStrings(
        "denied.tray_item",
        try d.code(
            &pane,
            "status.set",
            "{\"id\":\"user.build\",\"text\":\"x\",\"pane\":\"p0\"," ++
                "\"click\":{\"do\":\"server.stop\"}}",
        ),
    );

    try expectEqualStrings(
        "invalid_params.segment",
        try d.code(
            &pane,
            "status.set",
            "{\"id\":\"user.build\",\"text\":\"123456789\",\"pane\":\"p0\"}",
        ),
    );

    try expectEqualStrings(
        "invalid_params.segment",
        try d.code(
            &pane,
            "status.set",
            "{\"id\":\"user.build\",\"text\":\"x\",\"pane\":\"p0\",\"group\":\"other\"}",
        ),
    );

    // Its owner reads it, and clears it with rights on the pane alone.
    var r = try d.call(&pane, "status.list", "{}");
    defer r.deinit();
    try expectEqual(
        @as(usize, 1),
        r.value.object.get("ok").?.object.get("segments").?.array.items.len,
    );

    // Gone with the pane.
    d.product.pane("p0").?.removed = true;
    @import("../status/root.zig").segments.tick(&d.product);
    try expect(d.product.status.segment("user.build") == null);
}
