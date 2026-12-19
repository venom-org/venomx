//! Per-screen cases: each screen keeps its own view, and pane attention
//! marks the pane on every screen until the focusing screen clears it,
//! including the attention a BEL sets. A real `Product` and dispatcher run
//! in process; every screen is an `attach` App fed the daemon's own event
//! log. The harness is `testing/harness.zig`.

const std = @import("std");
const proto = @import("proto");
const g = proto.grants;
const manifest = @import("../manifest.zig");
const product_mod = @import("product.zig");
const attention = @import("attention.zig");
const App = @import("../screen/root.zig").app.App;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const topology = harness.topology;
const withPanes = harness.withPanes;
const screenHas = harness.screenHas;

/// Two screens of 82 by 25 (80 by 24 inside the frames): two on w1, one focused on p1.
fn twoViews() !harness.TwoScreens {
    var screens = try harness.TwoScreens.init(.{
        .one = .{ .cols = 82, .rows = 25 },
        .two = .{ .cols = 82, .rows = 25 },
    });
    errdefer screens.deinit();
    try expectEqualStrings("w0", screens.one.app.active.?);
    try screens.two.app.run(.{ .local = .workspace_next });
    try screens.one.app.run(.{ .local = .focus_next });
    return screens;
}

test "two screens keep their own workspace, focus, scroll and zoom" {
    var screens = try twoViews();
    defer screens.deinit();
    const one = &screens.one;
    const two = &screens.two;
    // Workspace and focus are per screen.
    try expectEqualStrings("w1", two.app.active.?);
    try expectEqualStrings("w0", one.app.active.?);
    try expectEqualStrings("p1", one.app.focus.?);
    try expectEqualStrings("p2", two.app.focus.?);
    // Zoom is a local action of this screen: the zoomed pane's viewport
    // (and so its PTY) takes the whole area, the hidden one keeps its tiled
    // viewport; unzoom gives the tiled viewport back.
    const p1 = one.app.pane("p1").?;

    const p0 = one.app.pane("p0").?;
    const tiled = p1.stream.size;
    const hidden = p0.stream.size;
    try one.app.run(.{ .local = .zoom });
    try expect(one.app.zoomed() == p1);
    try expectEqual(@as(u16, 80), p1.rect.width);
    try expectEqual(@as(u16, 80), p1.stream.size.cols);
    try expect(tiled.cols < 80);
    try expectEqual(@as(u16, 0), p0.rect.width);
    try expectEqual(hidden, p0.stream.size);
    try one.app.run(.{ .local = .zoom });
    try expectEqual(tiled, p1.stream.size);
    try one.app.run(.{ .local = .zoom });
    try expect(one.app.zoomed() == p1);
    try expect(two.app.zoom == null);
    // Scroll is per screen too (covered against real streams by "two
    // screens scroll and select independently"): no local action queued
    // anything for the daemon.
    try one.app.run(.{ .local = .scroll_page_up });

    try expectEqual(@as(usize, 0), one.app.requests.items.len - countVerb(&one.app, "config.get"));
    try expectEqual(@as(usize, 0), two.app.requests.items.len - countVerb(&two.app, "config.get"));
}

test "no shared-state verb changes a screen's view" {
    var screens = try twoViews();
    defer screens.deinit();
    const d = screens.d;
    const one = &screens.one;
    const two = &screens.two;
    try one.app.run(.{ .local = .zoom });
    const product = try d.principal(
        &.{ .{ .right = .write, .scope = "*" }, .{ .right = .read, .scope = "*" } },
        "venom",
    );

    var conn = d.connection(product);
    defer conn.deinit();
    try d.ok(
        &conn,
        "pane.attention",
        "{\"pane\":\"p2\",\"level\":\"urgent\",\"reason\":\"approve\"}",
    );

    try d.ok(&conn, "pane.tag", "{\"pane\":\"p1\",\"set\":[{\"key\":\"x\",\"value\":\"y\"}]}");
    try d.ok(&conn, "status.set", "{\"id\":\"venom.agents\",\"text\":\"2 running\"}");
    try d.ok(&conn, "notify.post", "{\"summary\":\"look at p2\",\"subject\":\"p2\"}");
    try screens.sync();
    try expectEqualStrings("w0", one.app.active.?);
    try expectEqualStrings("p1", one.app.focus.?);
    try expect(one.app.zoomed() == one.app.pane("p1").?);
    try expectEqualStrings("w1", two.app.active.?);
    try expectEqualStrings("p2", two.app.focus.?);
}

test "no verb and no parameter targets a screen's view but the screen's own" {
    // The screen, drawer and popup.toggle verbs need that screen's own
    // ticket, write on the screen they name, or move the screens viewing
    // the caller's pane; theme.get only reads a screen's colour depth.
    for (manifest.model.verbs) |v| {
        if (std.mem.startsWith(u8, v.name, "screen.") or
            std.mem.startsWith(u8, v.name, "drawer.") or
            std.mem.eql(u8, v.name, "popup.toggle") or
            std.mem.eql(u8, v.name, "theme.get")) continue;
        for ([_][]const u8{
            "focus",
            "zoom",
            "scroll",
            "select_workspace",
            "select_pane",
        }) |word| try expect(std.mem.indexOf(u8, v.name, word) == null);
        // pane.open and rule.set only read which workspace a screen shows;
        // status.click names the screen that clicks.
        const reads_screen = std.mem.eql(u8, v.name, "pane.open") or
            std.mem.eql(u8, v.name, "rule.set") or
            std.mem.eql(u8, v.name, "status.click");
        for (v.params) |p| for ([_][]const u8{
            "focus",
            "zoom",
            "scroll",
            "active_workspace",
            "screen",
        }) |word| try expect(
            !std.mem.eql(u8, p.name, word) or (reads_screen and std.mem.eql(u8, word, "screen")),
        );
    }
}

fn countVerb(app: *const App, verb: []const u8) usize {
    var n: usize = 0;
    for (app.requests.items) |r| n += @intFromBool(std.mem.eql(u8, r.verb, verb));
    return n;
}

test "product attention marks the pane on every screen and the focusing screen clears it" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const venom = try d.principal(
        &.{ .{ .right = .write, .scope = "session:s0" }, .{ .right = .read, .scope = "*" } },
        "venom",
    );

    var conn = d.connection(venom);
    defer conn.deinit();
    var one = try Screen.init(80, 12);
    defer one.deinit();
    var two = try Screen.init(80, 12);
    defer two.deinit();
    try withPanes(&one);
    try withPanes(&two);
    try one.sync(d);
    try two.sync(d);
    try d.ok(
        &conn,
        "pane.attention",
        "{\"pane\":\"p1\",\"level\":\"urgent\",\"reason\":\"approval: rm -rf build/\"}",
    );

    try one.sync(d);
    try two.sync(d);
    for ([_]*Screen{ &one, &two }) |c| {
        // p1 is marked, with no label over the pane, and counted.
        try expectEqual(.urgent, c.app.shared.pane("p1").?.level);
        try expect(!try screenHas(c, "urgent"));
        try expectEqual(@as(usize, 1), c.app.attentionCount());
        // Nobody's focus moved.
        try expectEqualStrings("p0", c.app.focus.?);
    }

    // Screen one focuses p1: it clears attention under its own identity.
    try one.app.run(.{ .local = .focus_attention });
    try expectEqualStrings("p1", one.app.focus.?);
    try expectEqual(@as(usize, 1), countVerb(&one.app, "pane.attention"));
    try expectEqual(@as(usize, 0), countVerb(&two.app, "pane.attention"));
    var owner_client = d.connection(g.owner);
    defer owner_client.deinit();
    try one.flush(d, &owner_client);
    try one.sync(d);
    try two.sync(d);
    for ([_]*Screen{ &one, &two }) |c| try expectEqual(@as(usize, 0), c.app.attentionCount());
    try expectEqualStrings("p0", two.app.focus.?);
    // With attention.sticky the focusing screen leaves it set.
    try d.ok(&conn, "pane.attention", "{\"pane\":\"p0\",\"level\":\"warn\"}");
    try two.sync(d);
    try two.app.shared.applyConfig("attention", "{ \"sticky\": true }");
    try two.app.run(.{ .local = .focus_next });
    try two.app.run(.{ .local = .focus_prev });
    try expectEqual(@as(usize, 0), countVerb(&two.app, "pane.attention"));
}

test "info attention on the pane a screen is focused on is cleared by that screen alone" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const p0 = d.product.pane("p0").?;
    var one = try Screen.init(80, 12);
    defer one.deinit();
    var two = try Screen.init(80, 12);
    defer two.deinit();
    try withPanes(&one);
    try withPanes(&two);
    try one.sync(d);
    try two.sync(d);
    try two.app.run(.{ .local = .focus_next });
    try expectEqualStrings("p0", one.app.focus.?);
    try expectEqualStrings("p1", two.app.focus.?);
    var owner_client = d.connection(g.owner);
    defer owner_client.deinit();
    // A BEL in p0: only the screen focused on it clears it, and until that
    // clear lands the other screen shows the marker.
    try p0.pane.vt.feed("\x07");
    try attention.observe(&d.product, p0);
    try one.sync(d);
    try two.sync(d);
    try expectEqual(@as(usize, 1), countVerb(&one.app, "pane.attention"));
    try expectEqual(@as(usize, 0), countVerb(&two.app, "pane.attention"));
    try expectEqual(@as(usize, 1), two.app.attentionCount());
    try one.flush(d, &owner_client);
    try one.sync(d);
    try two.sync(d);
    try expectEqual(attention.Level.none, p0.attention.level);
    for ([_]*Screen{ &one, &two }) |c| try expectEqual(@as(usize, 0), c.app.attentionCount());
    // The clear's own `none` event asks for nothing further.
    try expectEqual(@as(usize, 0), countVerb(&one.app, "pane.attention"));
    try expectEqual(@as(usize, 0), countVerb(&two.app, "pane.attention"));

    // A blocked report is the same observation. Sticky keeps it on the focused
    // screen, and the other screen still clears it by focusing the pane.
    try one.app.shared.applyConfig("attention", "{ \"sticky\": true }");
    try p0.pane.vt.feed("\x1b]7501;state=blocked:app=build\x07");
    try attention.observe(&d.product, p0);
    try one.sync(d);
    try two.sync(d);
    try expectEqual(@as(usize, 0), countVerb(&one.app, "pane.attention"));
    try expectEqual(@as(usize, 1), one.app.attentionCount());
    try two.app.run(.{ .local = .focus_prev });
    try expectEqual(@as(usize, 1), countVerb(&two.app, "pane.attention"));
    try two.flush(d, &owner_client);
    try one.sync(d);
    try two.sync(d);
    try expectEqual(attention.Level.none, p0.attention.level);

    // Product levels stay on the focused pane, with or without sticky.
    try one.app.shared.applyConfig("attention", "{ \"sticky\": false }");
    for ([_][]const u8{ "warn", "urgent" }) |level| {
        const params = try std.fmt.allocPrint(
            a,
            "{{\"pane\":\"p0\",\"level\":\"{s}\",\"reason\":\"look\"}}",
            .{level},
        );
        defer a.free(params);
        try d.ok(&d.owner, "pane.attention", params);
        try one.sync(d);
        try two.sync(d);
        try expectEqual(@as(usize, 0), countVerb(&one.app, "pane.attention"));
        try expectEqual(@as(usize, 0), countVerb(&two.app, "pane.attention"));
        try expect(one.app.shared.pane("p0").?.level != .none);
    }
}

fn lastAttention(d: *Daemon) ?[]const u8 {
    var i = d.events.entries.items.len;
    while (i > d.events.head) {
        i -= 1;
        const bytes = d.events.entries.items[i].bytes;
        if (std.mem.indexOf(u8, bytes, "\"type\":\"pane.attention_changed\"") != null) return bytes;
    }
    return null;
}

test "a BEL from the program sets info attention once; one ending an OSC string does not" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const p0 = d.product.pane("p0").?;
    // A BEL that terminates an OSC string is not a bell; output alone is nothing.
    try p0.pane.vt.feed("\x1b]0;title\x07plain output");
    try attention.observe(&d.product, p0);
    try expectEqual(attention.Level.none, p0.attention.level);
    try expect(lastAttention(d) == null);
    // A BEL from the program raises info attention once.
    try p0.pane.vt.feed("ding\x07\x07");
    try attention.observe(&d.product, p0);
    try expectEqual(attention.Level.info, p0.attention.level);
    try expectEqualStrings("bell", p0.attention.reason);
    try expectEqual(@as(u64, 1), p0.attention.revision);
    try expect(
        std.mem.indexOf(
            u8,
            lastAttention(d).?,
            "\"data\":{\"pane\":\"p0\",\"level\":\"info\",\"reason\":\"bell\",\"revision\":1}",
        ) != null,
    );

    const seen = d.events.entries.items.len;
    try attention.observe(&d.product, p0);
    try expectEqual(seen, d.events.entries.items.len);
}

test "a bell never replaces a level a product set, and does not raise it once that is cleared" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const p1 = d.product.pane("p1").?;
    // A later bell does not re-raise once the product's level is cleared:
    // the bell was consumed.
    try d.ok(
        &d.owner,
        "pane.attention",
        "{\"pane\":\"p1\",\"level\":\"urgent\",\"reason\":\"approve\"}",
    );

    try p1.pane.vt.feed("\x07");
    try attention.observe(&d.product, p1);
    try expectEqual(attention.Level.urgent, p1.attention.level);
    try expectEqualStrings("approve", p1.attention.reason);
    try d.ok(&d.owner, "pane.attention", "{\"pane\":\"p1\",\"clear\":true}");
    try attention.observe(&d.product, p1);
    try expectEqual(attention.Level.none, p1.attention.level);
}

test "an OSC 7501 report that moves a record to blocked sets info attention once" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const p2 = d.product.pane("p2").?;
    // Working does not qualify, and repeating the same blocked report does
    // not re-raise.
    try p2.pane.vt.feed("\x1b]7501;state=working:app=build\x07");
    try attention.observe(&d.product, p2);
    try expectEqual(attention.Level.none, p2.attention.level);
    try p2.pane.vt.feed("\x1b]7501;state=blocked:kind=permission:app=build\x07");
    try attention.observe(&d.product, p2);
    try expectEqual(attention.Level.info, p2.attention.level);
    try expect(std.mem.indexOf(u8, p2.attention.reason, "blocked") != null);
    try d.ok(&d.owner, "pane.attention", "{\"pane\":\"p2\",\"clear\":true}");
    try p2.pane.vt.feed("\x1b]7501;state=blocked:kind=permission:app=build\x07");
    try attention.observe(&d.product, p2);
    try expectEqual(attention.Level.none, p2.attention.level);
}

test "with attention.from_bell off neither a BEL nor a blocked report raises attention" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    const p0 = d.product.pane("p0").?;
    const p2 = d.product.pane("p2").?;
    try d.ok(&d.owner, "pane.attention", "{\"pane\":\"p0\",\"clear\":true}");
    d.product.attention = .{ .from_bell = false };
    try p0.pane.vt.feed("\x07");
    try p2.pane.vt.feed("\x1b]7501;state=clear\x07\x1b]7501;state=blocked\x07");
    for ([_]*product_mod.Pane{ p0, p2 }) |p| {
        try attention.observe(&d.product, p);
        try expectEqual(attention.Level.none, p.attention.level);
    }

    // Nothing was left pending to fire once it is turned back on.
    d.product.attention = .{};
    try attention.observe(&d.product, p0);
    try expectEqual(attention.Level.none, p0.attention.level);
    // The config key defaults to true (test/daemon.py covers `config set`).
    try expect((attention.AttentionConfig{}).from_bell);
}
