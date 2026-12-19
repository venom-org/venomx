//! Status line conformance cases: the status line's layout
//! lists, built-in templates, the tray, clicks and the
//! centre, drawn by real screens (the harness of
//! testing/harness.zig).

const std = @import("std");
const proto = @import("proto");
const term = @import("venom-term");
const cfg = @import("cfg");
const status_layout = @import("../core/root.zig").status_layout;
const cs = @import("term_chrome").status;
const status_tray = @import("status_tray.zig");
const top_line = @import("top_line.zig");
const harness = @import("../testing/root.zig").harness;
const events = @import("../testing/root.zig").events;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const lone_workspace = events.workspaceCreated(.{ .workspace = "w0", .nodes = events.lone("p0") });

/// A `status.changed` event for a pushed segment, as the daemon sends it.
fn segmentEvent(buf: []u8, id: []const u8, text: []const u8, extra: []const u8) ![]const u8 {
    return std.fmt.bufPrint(
        buf,
        "{{\"id\":2,\"item\":{{\"type\":\"status.changed\",\"data\":{{\"id\":\"{s}\"," ++
            "\"revision\":1,\"segment\":{{\"id\":\"{s}\",\"text\":\"{s}\",\"side\":\"right\"," ++
            "\"priority\":50,\"style\":\"normal\",\"when\":[],\"scope\":\"server\"," ++
            "\"bind\":\"connection\",\"revision\":1{s}}}}}}}}}",
        .{ id, id, text, extra },
    );
}

fn clearedEvent(buf: []u8, id: []const u8) ![]const u8 {
    return std.fmt.bufPrint(
        buf,
        "{{\"id\":2,\"item\":{{\"type\":\"status.cleared\",\"data\":{{\"id\":\"{s}\"," ++
            "\"reason\":\"clear\"}}}}}}",
        .{id},
    );
}

fn has(line: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, line, needle) != null;
}

/// Applies `content` as the screen's `status` config, as `config.get` does.
fn configure(c: *Screen, content: []const u8) !void {
    try c.app.shared.applyConfig("status", content);
    c.app.dirty = true;
}

/// The screen's placed status items, for positions.
fn placed(c: *Screen, arena: std.mem.Allocator) ![]const cs.Placed {
    const items = try c.app.statusItems(arena);
    return status_tray.layout(arena, items, c.app.cols);
}

fn find(list: []const cs.Placed, id: []const u8) ?cs.Placed {
    for (list) |p| if (std.mem.eql(u8, p.id, id)) return p;
    return null;
}

test "with the default config the line is the default status line" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);
    const before = try c.status();
    defer a.free(before);
    try expect(harness.inOrder(before, &.{ " s0 ", "1", " p0 " }));
    // The built-in defaults spelled out change nothing.
    try configure(
        &c,
        "{ \"position\": \"top\", \"left\": [\"venomx.session\", \"venomx.nested\", " ++
            "\"venomx.mode\", \"venomx.workspaces\", \"venomx.panes\", \"venomx.pane\"], " ++
            "\"right\": [\"venomx.message\", \"venomx.notify\", \"venomx.tray\", " ++
            "\"venomx.sessions\", \"venomx.clock\"] }",
    );
    const after = try c.status();
    defer a.free(after);
    try expectEqualStrings(before, after);
    try expect(has(after, "14:02"));
}

test ".left without venomx.workspaces and .unlisted = .hide hides the workspaces; a new .left moves segments live" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);
    var buf: [512]u8 = undefined;
    try c.app.control(try segmentEvent(&buf, "venom.agents", "agents", ""));
    try configure(
        &c,
        "{ \"left\": [\"venomx.session\"], \"right\": [\"venomx.clock\"], \"unlisted\": \"hide\" }",
    );

    {
        const line = try c.status();
        defer a.free(line);
        try expect(has(line, " s0 "));
        try expect(!has(line[0..std.mem.indexOf(u8, line, "14:02").?], "1"));
        try expect(!has(line, "agents"));
        try expect(has(line, "14:02"));
    }

    // A config change (what `config set` and the reload send) moves the
    // workspaces first and shows them, with no restart.
    try configure(
        &c,
        "{ \"left\": [\"venomx.workspaces\", \"venomx.session\"], \"right\": [\"venom.agents\"]," ++
            " \"unlisted\": \"hide\" }",
    );

    {
        const line = try c.status();
        defer a.free(line);
        const workspaces = std.mem.indexOf(u8, line, "1").?;
        const session = std.mem.indexOf(u8, line, " s0 ").?;
        try expect(workspaces < session);
        try expect(has(line, "agents"));
        try expect(!has(line, "14:02"));
    }
}

test "venomx.panes with .panes = .focused and {pane.id} shows the focused pane's ID on that screen only" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var one = try Screen.init(80, 24);
    defer one.deinit();
    var two = try Screen.init(80, 24);
    defer two.deinit();
    try one.sync(d);
    try two.sync(d);
    const config = "{ \"segments\": [{ \"id\": \"venomx.panes\", \"show\": true, \"panes\": " ++
        "\"focused\", \"format\": \"<{pane.id}>\" }] }";
    try configure(&one, config);
    try configure(&two, config);
    const focus = one.app.focus.?;
    const want = try std.fmt.allocPrint(a, "<{s}>", .{focus});
    defer a.free(want);
    {
        const line = try one.status();
        defer a.free(line);
        try expect(has(line, want));
        // Only the focused pane is listed.
        try expect(!has(line, "<p1>") or std.mem.eql(u8, focus, "p1"));
    }

    try one.app.run(.{ .local = .focus_next });
    const moved = try std.fmt.allocPrint(a, "<{s}>", .{one.app.focus.?});
    defer a.free(moved);
    try expect(!std.mem.eql(u8, moved, want));
    const l1 = try one.status();
    defer a.free(l1);
    try expect(has(l1, moved));
    try expect(!has(l1, want));
    const l2 = try two.status();
    defer a.free(l2);
    try expect(has(l2, want));
}

test "a focused drawer owns the status focus mark, while a pane focus keeps it" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 80, .rows = 24 } });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const ar = arena.allocator();

    var drawer = try harness.okValue(
        d,
        &d.owner,
        "drawer.set",
        "{\"session\":\"s0\",\"slot\":\"left\",\"width\":\"30\",\"argv\":[\"sleep\",\"30\"]}",
    );
    defer drawer.deinit();
    try c.sync(d);
    _ = try c.app.statusItems(ar);
    var pane_focused = false;
    for (c.app.top_line.pane_blocks) |blk| pane_focused = pane_focused or blk.focus;
    try expect(pane_focused);

    try c.app.run(.{ .local = .focus_left });
    const items = try c.app.statusItems(ar);
    const focus = c.app.focus.?;
    try expect(c.app.overlay(focus).?.layer == .drawer);
    var drawer_marker = false;
    for (items) |item| drawer_marker = drawer_marker or
        std.mem.eql(u8, item.id, top_line.drawer_left_id);
    try expect(drawer_marker);
    for (c.app.top_line.pane_blocks) |blk| try expect(!blk.focus);

    try c.app.run(.{ .local = .focus_right });
    _ = try c.app.statusItems(ar);
    pane_focused = false;
    for (c.app.top_line.pane_blocks) |blk| pane_focused = pane_focused or blk.focus;
    try expect(pane_focused);
}

test "{pane.tag.branch|-} shows - and then main after pane.tag sets it" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try configure(
        c,
        "{ \"segments\": [{ \"id\": \"venomx.pane\", \"format\": \"branch:{pane.tag.branch|-}\" " ++
            "}] }",
    );

    {
        const line = try c.status();
        defer a.free(line);
        try expect(has(line, "branch:-"));
    }

    var buf: [128]u8 = undefined;
    try d.ok(
        &d.owner,
        "pane.tag",
        try std.fmt.bufPrint(
            &buf,
            "{{\"pane\":\"{s}\",\"set\":[{{\"key\":\"branch\",\"value\":\"main\"}}]}}",
            .{c.app.focus.?},
        ),
    );

    try c.sync(d);
    const line = try c.status();
    defer a.free(line);
    try expect(has(line, "branch:main"));
    // An empty template means the fixed notes again.
    try configure(c, "{ \"segments\": [{ \"id\": \"venomx.pane\", \"format\": \"\" }] }");
    const plain = try c.status();
    defer a.free(plain);
    try expect(!has(plain, "branch:"));
}

test "[ › {pane.process}] drops the whole bracket when the process is empty" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);
    try configure(
        &c,
        "{ \"segments\": [{ \"id\": \"user.where\", \"format\": \"at[ › {pane.process}][ " ++
            "#{pane.id}]\", \"side\": \"left\" }] }",
    );
    const line = try c.status();
    defer a.free(line);
    try expect(has(line, "at #p0"));
    try expect(!has(line, "›  "));
    try expect(!has(line, "at ›"));
}

test "an unknown variable fails config check with invalid_params.template; layout and source errors too" {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const x = arena.allocator();
    const parse = struct {
        fn f(al: std.mem.Allocator, text: []const u8) !status_layout.StatusConfig {
            return cfg.json.parseValue(status_layout.StatusConfig, al, text, null);
        }
    }.f;

    try expectEqualStrings(
        "invalid_params.template",
        status_layout.statusFailure(
            try parse(x, "{ \"segments\": [{ \"id\": \"user.x\", \"format\": \"{nope}\" }] }"),
        ).?,
    );

    try expectEqualStrings(
        "invalid_params.status_layout",
        status_layout.statusFailure(
            try parse(x, "{ \"left\": [\"venomx.clock\"], \"right\": [\"venomx.clock\"] }"),
        ).?,
    );

    try expectEqualStrings(
        "invalid_params.segment",
        status_layout.statusFailure(try parse(x, "{ \"segments\": [{ \"id\": \"user.x\" }] }")).?,
    );

    try expectEqualStrings(
        "invalid_params.segment",
        status_layout.statusFailure(
            try parse(
                x,
                "{ \"segments\": [{ \"id\": \"user.x\", \"text\": \"a\", \"format\": \"b\" }] }",
            ),
        ).?,
    );

    try expect(
        status_layout.statusFailure(
            try parse(
                x,
                "{ \"segments\": [{ \"id\": \"venomx.clock\", \"format\": \"{clock:%a %H:%M}\" " ++
                    "}, { \"id\": \"user.host\", \"text\": \"devbox\" }] }",
            ),
        ) == null,
    );
}

test "two pushed segments in group tray show as icons inside venomx.tray; no tray when both are cleared" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);
    var buf: [512]u8 = undefined;
    try c.app.control(
        try segmentEvent(&buf, "venom-os.wifi", "wifi", ",\"group\":\"tray\",\"icon\":\"W\""),
    );
    try c.app.control(try segmentEvent(&buf, "venom-os.bat", "81%", ",\"group\":\"tray\""));
    {
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        const list = try placed(&c, arena.allocator());
        const tray = find(list, "venomx.tray").?;
        // Same priority: by id. The one without an icon draws its text.
        try expectEqualStrings("81% W", tray.text);
        try expect(find(list, "venom-os.wifi") == null);
        try expectEqual(@as(usize, 2), tray.members.len);
    }
    try c.app.control(try clearedEvent(&buf, "venom-os.wifi"));
    try c.app.control(try clearedEvent(&buf, "venom-os.bat"));
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try expect(find(try placed(&c, arena.allocator()), "venomx.tray") == null);
    const line = try c.status();
    defer a.free(line);
    try expect(!has(line, "81%"));
}

test "a click runs a do target with the clicking screen's identity; a pushed click can't do more than that screen" {
    var scene = try harness.Scene.init(100, 24);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    var buf: [512]u8 = undefined;
    const click = ",\"click\":{\"do\":\"pane.split\",\"args\":\"{\\\"pane\\\":\\\"{pane}\\\"," ++
        "\\\"axis\\\":\\\"cols\\\",\\\"argv\\\":[\\\"true\\\"]}\"}";
    try c.app.control(try segmentEvent(&buf, "venom.split", "split", click));
    try c.app.control(try segmentEvent(&buf, "venom.plain", "plain", ""));
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const list = try placed(c, arena.allocator());
    const target = find(list, "venom.split").?;
    const plain = find(list, "venom.plain").?;
    c.app.requests.clearRetainingCapacity();
    // A click on a segment without a target does nothing.
    var seq: [32]u8 = undefined;
    _ = try c.app.feedInput(
        try std.fmt.bufPrint(&seq, "\x1b[<0;{d};1M\x1b[<0;{d};1m", .{ plain.x + 1, plain.x + 1 }),
    );

    try expectEqual(@as(usize, 0), c.app.requests.items.len);
    _ = try c.app.feedInput(
        try std.fmt.bufPrint(&seq, "\x1b[<0;{d};1M\x1b[<0;{d};1m", .{ target.x + 1, target.x + 1 }),
    );

    try expectEqual(@as(usize, 1), c.app.requests.items.len);
    try expectEqualStrings("pane.split", c.app.requests.items[0].verb);
    try expect(has(c.app.requests.items[0].params, c.app.focus.?));
    // Sent as a read-only screen, the daemon refuses it: the target held
    // no authority of its own.
    var reader = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "venom"));

    defer reader.deinit();
    const r = c.app.requests.items[0];
    var refused = try d.call(&reader, r.verb, r.params);
    defer refused.deinit();
    try expect(
        std.mem.startsWith(
            u8,
            refused.value.object.get("error").?.object.get("code").?.string,
            "denied.",
        ),
    );

    const panes = d.product.panes.items.len;
    try d.ok(&d.owner, r.verb, r.params);
    try expectEqual(panes + 1, d.product.panes.items.len);
    for (c.app.requests.items) |q| a.free(q.params);
    c.app.requests.clearRetainingCapacity();
    // A config slot override's click wins over the product's.
    try configure(
        c,
        "{ \"segments\": [{ \"id\": \"venom.split\", \"click\": \"zoom\" }] }",
    );

    _ = try c.app.feedInput(
        try std.fmt.bufPrint(&seq, "\x1b[<0;{d};1M\x1b[<0;{d};1m", .{ target.x + 1, target.x + 1 }),
    );

    try expectEqual(@as(usize, 0), c.app.requests.items.len);
    try expect(c.app.zoomed() != null);
}

test "a program's click mints a ticket only its setter spends; a config click's is unbound" {
    var scene = try harness.Scene.init(100, 24);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    var vconn = d.connection(try d.principal(
        &.{ .{ .right = .write, .scope = "*" }, .{ .right = .read, .scope = "*" } },
        "venom",
    ));
    defer vconn.deinit();
    var app = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "app"));
    defer app.deinit();
    const exec = "{\"exec\":[\"venom\",\"jump\",\"{ticket}\"]}";
    try d.ok(&vconn, "status.set", "{\"id\":\"venom.jump\",\"text\":\"jump\",\"click\":" ++
        exec ++ "}");
    try c.sync(d);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const at = find(try placed(c, arena.allocator()), "venom.jump").?;
    var seq: [32]u8 = undefined;
    const col = at.x + 1;
    const press = try std.fmt.bufPrint(&seq, "\x1b[<0;{d};1M\x1b[<0;{d};1m", .{ col, col });
    for ([_]bool{ true, false }) |pushed| {
        if (!pushed) try configure(c, "{ \"segments\": [{ \"id\": \"venom.jump\", \"click\": " ++
            exec ++ " }] }");
        _ = try c.app.feedInput(press);
        try harness.answer(d, &scene.conn, &c.app, .{});
        try expectEqual(@as(usize, 1), c.app.execs.items.len);
        const x = c.app.execs.orderedRemove(0);
        defer x.deinit(a);
        const focus =
            try std.fmt.allocPrint(a, "{{\"ticket\":\"{s}\",\"pane\":\"p1\"}}", .{x.argv[2]});
        defer a.free(focus);
        // The setter's ticket is refused to anyone else; a config
        // override's is not bound to anyone.
        try d.expectCode(&app, "screen.focus", focus, if (pushed) "denied.screen_ticket" else "ok");
        if (pushed) try d.expectCode(&vconn, "screen.focus", focus, "ok");
    }
}

test "at 80 columns centre, left and right drop together by priority, and the centre never overlaps a side" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);
    var buf: [512]u8 = undefined;
    try c.app.control(
        try std.fmt.bufPrint(
            &buf,
            "{{\"id\":2,\"item\":{{\"type\":\"status.changed\"," ++
                "\"data\":{{\"id\":\"venom.centre\",\"revision\":1," ++
                "\"segment\":{{\"id\":\"venom.centre\",\"text\":\"centre centre centre\"," ++
                "\"side\":\"center\",\"priority\":70,\"style\":\"normal\",\"when\":[]," ++
                "\"scope\":\"server\",\"bind\":\"connection\",\"revision\":1}}}}}}}}",
            .{},
        ),
    );

    try c.app.control(
        try std.fmt.bufPrint(
            &buf,
            "{{\"id\":2,\"item\":{{\"type\":\"status.changed\",\"data\":{{\"id\":\"venom.low\"," ++
                "\"revision\":1,\"segment\":{{\"id\":\"venom.low\",\"text\":\"low low low low " ++
                "low low low low\",\"side\":\"center\",\"priority\":5,\"style\":\"normal\"," ++
                "\"when\":[],\"scope\":\"server\",\"bind\":\"connection\",\"revision\":1}}}}}}}}",
            .{},
        ),
    );

    try c.app.control(try segmentEvent(&buf, "venom.wide", "a fairly wide right-hand segment", ""));
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const list = try placed(&c, arena.allocator());
    const centre = find(list, "venom.centre").?;
    // The lowest priority goes first, whatever its side: it is dropped, or
    // kept cut with `…` as the last one placed.
    if (find(list, "venom.low")) |low| try expect(std.mem.endsWith(u8, low.text, "…"));

    try expect(find(list, "venom.wide") != null);
    var left_end: usize = 0;
    var right_start: usize = 80;
    for (list) |p| switch (p.side) {
        .left => left_end = @max(left_end, p.x + cs.width(p.text)),
        .right => right_start = @min(right_start, p.x),
        .center => {},
    };

    try expect(centre.x >= left_end + 1);
    try expect(centre.x + cs.width(centre.text) + 1 <= right_start);
    const line = try c.status();
    defer a.free(line);
    try expect(has(line, "centre centre centre"));
}

test "toggle-segment hides a segment on this screen only, and shows it again" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);
    try c.app.toggleSegment("venomx.clock");
    {
        const line = try c.status();
        defer a.free(line);
        try expect(!has(line, "14:02"));
    }
    // Through the command prompt, as a human types it.
    try c.app.run(.{ .local = .command_prompt });
    _ = try c.app.feedInput("toggle-segment venomx.clock\r");
    const line = try c.status();
    defer a.free(line);
    try expect(has(line, "14:02"));
}

test "a config .when shows a segment only while the focused pane has its tags, and replaces a pushed segment's own when" {
    var scene = try harness.Scene.init(160, 24);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    // venom.flag pushes its own when (env=prod); the config replaces it with role=ops.
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"status.changed\",\"data\":{\"id\":\"venom.flag\"," ++
            "\"revision\":1,\"segment\":{\"id\":\"venom.flag\",\"text\":\"FLAG\"," ++
            "\"side\":\"right\",\"priority\":50,\"style\":\"normal\",\"when\":[{\"key\":\"env\"," ++
            "\"value\":\"prod\"}],\"scope\":\"server\",\"bind\":\"connection\",\"revision\":1}}}}",
    );

    try configure(
        c,
        "{ \"segments\": [{ \"id\": \"user.prod\", \"text\": \"PROD\", \"when\": [{ \"key\": " ++
            "\"env\", \"value\": \"prod\" }] }, { \"id\": \"venom.flag\", \"when\": [{ \"key\": " ++
            "\"role\", \"value\": \"ops\" }] }] }",
    );

    const focus = c.app.focus.?;
    var buf: [256]u8 = undefined;
    {
        const line = try c.status();
        defer a.free(line);
        try expect(!has(line, "PROD"));
        try expect(!has(line, "FLAG"));
    }

    try d.ok(
        &d.owner,
        "pane.tag",
        try std.fmt.bufPrint(
            &buf,
            "{{\"pane\":\"{s}\",\"set\":[{{\"key\":\"env\",\"value\":\"prod\"}}]}}",
            .{focus},
        ),
    );

    try c.sync(d);
    {
        const line = try c.status();
        defer a.free(line);
        try expect(has(line, "PROD"));
        // The pushed when (env=prod) holds, but the config's role=ops replaces it.
        try expect(!has(line, "FLAG"));
    }

    try d.ok(
        &d.owner,
        "pane.tag",
        try std.fmt.bufPrint(
            &buf,
            "{{\"pane\":\"{s}\",\"set\":[{{\"key\":\"role\",\"value\":\"ops\"}}]," ++
                "\"unset\":[\"env\"]}}",
            .{focus},
        ),
    );

    try c.sync(d);
    const line = try c.status();
    defer a.free(line);
    try expect(!has(line, "PROD"));
    try expect(has(line, "FLAG"));
}

fn drop(surface: *term.Surface) void {
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    surface.deinit(&out.writer);
}

/// A render of `c`.
fn render(c: *Screen) !term.Surface {
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var surface = try term.Surface.init(a, c.app.cols, c.app.rows);
    errdefer surface.deinit(&out.writer);
    try c.app.render(&surface);
    return surface;
}

fn bgAt(surface: *const term.Surface, x: u16, y: u16) ?term.Color {
    return surface.get(x, y).?.style.bg;
}

test "the status line is a bar inset by the outer gap, with a gap row to the tiles" {
    var c = try Screen.init(40, 12);
    defer c.deinit();
    c.app.gaps = .{};
    c.app.fold_below = 0;
    try c.app.control(lone_workspace);
    const bar_bg = c.app.chrome.statusBar().bg;
    const ground = c.app.groundStyle().bg;

    var top = try render(&c);
    defer drop(&top);
    // Two columns of ground at each end, the bar between them.
    for ([_]u16{ 0, 1, 38, 39 }) |x| try expect(std.meta.eql(bgAt(&top, x, 0), ground));
    // The session block's name is at column 3; the right end is the bar's own ground.
    try expectEqualStrings("s", top.get(3, 0).?.text);
    try expect(std.meta.eql(bgAt(&top, 37, 0), bar_bg));
    // The outer gap's row is the one gap row; the frame is on row 2.
    try expectEqual(@as(u16, 1), c.app.paneArea().y);
    try expectEqual(@as(u16, 3), c.app.tiledArea().y);

    try configure(&c, "{ \"position\": \"bottom\" }");
    var bottom = try render(&c);
    defer drop(&bottom);
    try expectEqual(@as(?u16, 11), c.app.statusRow());
    for ([_]u16{ 0, 1, 38, 39 }) |x| try expect(std.meta.eql(bgAt(&bottom, x, 11), ground));
    try expectEqualStrings("s", bottom.get(3, 11).?.text);
    try expect(std.meta.eql(bgAt(&bottom, 37, 11), bar_bg));
    // The tiles' lower frame line is on row 9: one gap row (10) above the bar.
    try expectEqual(@as(u16, 9), c.app.tiledArea().y + c.app.tiledArea().height);

    // With no outer gap the bar spans the screen.
    c.app.gaps = .none;
    c.app.dirty = true;
    var flat = try render(&c);
    defer drop(&flat);
    try expectEqualStrings("s", flat.get(1, 11).?.text);
    try expect(std.meta.eql(bgAt(&flat, 39, 11), bar_bg));
}

test "the key line is a bar inset by the outer gap; the bottom frame lines rise to keep a gap row" {
    var c = try Screen.init(40, 12);
    defer c.deinit();
    c.app.gaps = .{};
    c.app.fold_below = 0;
    try c.app.control(lone_workspace);
    const p = c.app.pane("p0").?;
    p.stream.vt = try @import("vt").Vt.init(a, .{ .cols = 36, .rows = 8 });
    p.stream.phase = .live;
    p.stream.writer = true;
    try c.app.run(.{ .local = .copy_mode });
    const key = c.app.keyLineRow().?;
    try expectEqual(@as(u16, 11), key);
    const rect = p.rect;

    var surface = try render(&c);
    defer drop(&surface);
    const bar_bg = c.app.chrome.statusBar().bg;
    for ([_]u16{ 0, 1, 38, 39 }) |x| try expect(std.meta.eql(bgAt(&surface, x, key), c.app.groundStyle().bg));
    for ([_]u16{ 2, 20, 37 }) |x| try expect(std.meta.eql(bgAt(&surface, x, key), bar_bg));

    // The pane keeps its size; its frame's lower line is drawn one row
    // up, over its last row, so one gap row remains above the key line.
    try expectEqual(rect, p.rect);
    try expectEqual(@as(u16, 1), c.app.frameLift(rect));
    const lower = rect.y + rect.height - 1;
    try expectEqual(key - 2, lower);
    try expect(std.mem.indexOf(u8, surface.get(rect.x + 1, lower).?.text, "─") != null or
        std.mem.indexOf(u8, surface.get(rect.x + 1, lower).?.text, "━") != null);
    try expectEqualStrings(" ", surface.get(rect.x + 1, key - 1).?.text);

    // The copy cursor is on a row that is shown, and the last shown row is reachable.
    try expect(p.copy != null);
    const cursor_y: u64 = p.copy.?.cursor.row - p.topRow();
    try expect(cursor_y < p.shown().height);
    _ = try c.app.feedInput("j");
    try expect(p.copy.?.cursor.row - p.topRow() < p.shown().height);

    // With no outer gap the frame line sits right above the key line,
    // which the lifted frame still shows as a glyph on that row.
    c.app.gaps = .none;
    try c.app.place();
    c.app.dirty = true;
    var flat = try render(&c);
    defer drop(&flat);
    const pane = c.app.pane("p0").?;
    try expectEqual(@as(u16, 1), pane.lift);
    const line = pane.rect.y + pane.shown().height;
    try expectEqual(c.app.keyLineRow().? - 1, line);
    const glyph = flat.get(pane.rect.x + 1, line).?.text;
    try expect(std.mem.indexOf(u8, glyph, "─") != null or std.mem.indexOf(u8, glyph, "━") != null);

    // With a two row outer gap one gap row remains: nothing is lifted.
    c.app.gaps = .{ .inner = .{}, .outer = .{ .rows = 2, .cols = 2 } };
    try c.app.place();
    try expectEqual(@as(u16, 0), c.app.pane("p0").?.lift);
}

test "a float, and the pane target, keep all their rows under the key line" {
    var c = try Screen.init(40, 14);
    defer c.deinit();
    c.app.gaps = .{};
    c.app.fold_below = 0;
    try c.app.control(lone_workspace);
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p9\"," ++
            "\"session\":\"s0\",\"workspace\":\"w0\",\"layer\":\"float\"," ++
            "\"float\":{\"width\":\"20\",\"height\":\"4\",\"anchor\":\"bottom\"," ++
            "\"border\":\"single\",\"x\":0,\"y\":0,\"min_cols\":1,\"min_rows\":1,\"z\":1}}}}",
    );
    const p = c.app.pane("p0").?;
    p.stream.vt = try @import("vt").Vt.init(a, .{ .cols = 36, .rows = 8 });
    p.stream.phase = .live;
    p.stream.writer = true;
    try c.app.run(.{ .local = .copy_mode });
    try expect(c.app.keyLineRow() != null);
    var shown = try render(&c);
    defer drop(&shown);
    try expectEqual(@as(u16, 1), c.app.pane("p0").?.lift);
    const f = c.app.pane("p9").?;
    try expectEqual(@as(u16, 0), f.lift);
    try expectEqual(f.rect, f.shown());

    var app = try harness.leaderApp(a, .{ .pane = "p0" }, .{ .cols = 40, .rows = 14 }, .{});
    defer app.deinit();
    try app.resize(40, 14);
    try app.run(.{ .local = .copy_mode });
    try app.place();
    const q = app.pane("p0").?;
    try expectEqual(@as(u16, 0), q.lift);
    try expectEqual(q.rect, q.shown());
}
