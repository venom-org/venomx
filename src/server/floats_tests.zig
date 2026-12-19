//! Float and popup conformance cases, plus the daemon and screen rules
//! for floats, popups with tickets, presets and placement intent. A
//! real `Product` and dispatcher run in process; screens are
//! `attach` Apps fed the daemon's own event log and answered through the
//! dispatcher under their own connection.

const std = @import("std");
const stream_capability = @import("../core/root.zig").version.stream_capability;
const proto = @import("proto");
const monotonicMs = @import("../core/root.zig").clock.monotonicMs;
const cfg = @import("cfg");
const cli = @import("cli");
const term = @import("venom-term");
const g = proto.grants;
const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const screenHas = harness.screenHas;
const okValue = harness.okValue;
const mint = harness.mint;
const floats = @import("floats.zig");
const float_geometry = @import("../core/root.zig").float_geometry;
const keys = @import("../core/root.zig").keys;
const Product = @import("product.zig").Product;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Value = std.json.Value;
const Overlay = @import("../screen/root.zig").app.Overlay;
const screen_mod = @import("../screen/root.zig");
const styles = screen_mod.style;
const term_chrome = @import("term_chrome");
const chrome_theme = @import("../core/root.zig").theme;

fn dropRequests(c: *Screen) void {
    for (c.app.requests.items) |r| a.free(r.params);
    c.app.requests.clearRetainingCapacity();
}

/// A verb bind's target, its args parsed from JSON text. The values live
/// for the test run.
var verb_args: std.heap.ArenaAllocator = .init(std.heap.page_allocator);

fn verbTarget(name: []const u8, args: []const u8) !keys.Target {
    return .{
        .do = .{
            .name = name,
            .args = try std.json.parseFromSliceLeaky(
                std.json.Value,
                verb_args.allocator(),
                args,
                .{},
            ),
        },
    };
}

fn popupParams(ticket: []const u8) ![]u8 {
    return std.fmt.allocPrint(
        a,
        "{{\"ticket\":\"{s}\",\"argv\":[\"true\"],\"preset\":\"venom.settings\"}}",
        .{ticket},
    );
}

/// A fresh render of a screen to read cells off.
const Shot = struct {
    out: std.Io.Writer.Allocating,
    surface: term.Surface,

    fn init(c: *Screen) !Shot {
        var shot: Shot = .{ .out = .init(a), .surface = try term.Surface.init(a, c.app.cols, c.app.rows) };
        errdefer shot.deinit();
        c.app.dirty = true;
        try c.app.render(&shot.surface);
        return shot;
    }

    fn deinit(self: *Shot) void {
        self.surface.deinit(&self.out.writer);
        self.out.deinit();
    }

    fn cell(self: *const Shot, x: u16, y: u16) term.Cell {
        return self.surface.get(x, y).?;
    }

    /// The text of `n` cells of row `y` from column `x`, in `buf`.
    fn row(self: *const Shot, buf: []u8, x: u16, y: u16, n: u16) []const u8 {
        var len: usize = 0;
        for (0..n) |i| {
            const t = self.cell(x + @as(u16, @intCast(i)), y).text;
            @memcpy(buf[len..][0..t.len], t);
            len += t.len;
        }
        return buf[0..len];
    }
};

/// The opening of the popup ticket tests: screens one and two of s0, each
/// with an owner connection of its own, and venom, which may spawn, write
/// and read anywhere but is no screen. Init it in place.
const Popups = struct {
    d: *Daemon,
    one: Screen,
    two: Screen,
    one_conn: proto.Connection,
    two_conn: proto.Connection,
    venom: proto.Connection,

    fn init(self: *Popups) !void {
        const d = try Daemon.create();
        errdefer d.destroy();
        self.d = d;
        try harness.topology(d);
        self.one = try Screen.init(100, 32);
        errdefer self.one.deinit();
        self.two = try Screen.init(100, 32);
        errdefer self.two.deinit();
        self.one_conn = d.connection(g.owner);
        self.two_conn = d.connection(g.owner);
        errdefer for ([_]*proto.Connection{ &self.one_conn, &self.two_conn }) |c| c.deinit();
        try self.one.sync(d);
        try self.two.sync(d);
        const anywhere = [_]g.Grant{
            .{ .right = .spawn, .scope = "*" },
            .{ .right = .write, .scope = "*" },
            .{ .right = .read, .scope = "*" },
        };
        self.venom = d.connection(try d.principal(&anywhere, "venom"));
    }

    fn deinit(self: *Popups) void {
        self.venom.deinit();
        self.two_conn.deinit();
        self.one_conn.deinit();
        self.two.deinit();
        self.one.deinit();
        self.d.destroy();
    }

    /// venom opens a popup with a ticket screen one mints; returns its id.
    fn open(self: *Popups) ![]u8 {
        const ticket = try mint(&self.one, self.d, &self.one_conn);
        defer a.free(ticket);
        const params = try popupParams(ticket);
        defer a.free(params);
        var opened = try okValue(self.d, &self.venom, "pane.popup", params);
        defer opened.deinit();
        return a.dupe(u8, opened.value.object.get("ok").?.object.get("pane").?.string);
    }
};

test "pane.popup refuses no ticket, a made-up, expired or spent one, another screen's, and a caller without spawn" {
    var f: Popups = undefined;
    try f.init();
    defer f.deinit();
    const d = f.d;
    const venom = &f.venom;
    try d.expectCode(venom, "pane.popup", "{\"argv\":[\"true\"]}", "denied.popup_ticket");
    try d.expectCode(
        venom,
        "pane.popup",
        "{\"ticket\":\"0123456789abcdef0123456789abcdef\",\"argv\":[\"true\"]}",
        "denied.popup_ticket",
    );
    // An expired ticket (10 s have passed).
    const stale = try mint(&f.one, d, &f.one_conn);
    defer a.free(stale);
    d.product.screens.tickets.items[d.product.screens.tickets.items.len - 1].expires =
        d.product.leaders.now() - 1;
    const stale_params = try popupParams(stale);
    defer a.free(stale_params);
    try d.expectCode(venom, "pane.popup", stale_params, "denied.popup_ticket");
    // Another screen cannot spend screen one's ticket for its own screen.
    const ticket = try mint(&f.one, d, &f.one_conn);
    defer a.free(ticket);
    const own = try mint(&f.two, d, &f.two_conn);
    defer a.free(own);
    const params = try popupParams(ticket);
    defer a.free(params);
    try d.expectCode(&f.two_conn, "pane.popup", params, "denied.popup_ticket");
    try expect(!std.mem.eql(u8, f.one.app.screen_id.?, f.two.app.screen_id.?));
    // Without spawn on the ticket's session the call is denied.
    var reader = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "reader"));
    defer reader.deinit();
    try d.expectCode(&reader, "pane.popup", params, "denied.spawn");
    // The valid ticket opens it, once.
    try d.expectCode(venom, "pane.popup", params, "ok");
    try d.expectCode(venom, "pane.popup", params, "denied.popup_ticket");
}

test "a popup opened with a screen's ticket is on that screen only, focused and shown, and outside the split tree" {
    var f: Popups = undefined;
    try f.init();
    defer f.deinit();
    const popup = try f.open();
    defer a.free(popup);
    try f.one.sync(f.d);
    try f.two.sync(f.d);
    try expectEqual(@as(usize, 1), f.one.app.overlays.list.items.len);
    try expectEqual(float_geometry.Layer.popup, f.one.app.overlays.list.items[0].layer);
    try expectEqual(@as(usize, 0), f.two.app.overlays.list.items.len);
    try expectEqualStrings(popup, f.one.app.focus.?);
    try expect(!std.mem.eql(u8, popup, f.two.app.focus.?));
    try expect(f.one.app.pane(popup) != null and f.one.app.visibleNow(popup));
    try expect(f.two.app.pane(popup) == null);
    var w = try okValue(f.d, &f.d.owner, "workspace.get", "{\"workspace\":\"w0\"}");
    defer w.deinit();
    // The popup is not in the split tree.
    const nodes = w.value.object.get("ok").?.object.get("nodes").?.array.items;
    try expectEqual(@as(usize, 3), nodes.len);
}

test "dismissing a popup kills it under the screen's identity; a bare esc does once its process has exited" {
    var f: Popups = undefined;
    try f.init();
    defer f.deinit();
    const popup = try f.open();
    defer a.free(popup);
    try f.one.sync(f.d);
    const app = &f.one.app;
    // Dismiss (leader x / escape).
    try app.run(.{ .local = .dismiss_popup });
    try expectEqualStrings("pane.kill", app.requests.items[app.requests.items.len - 1].verb);
    dropRequests(&f.one);
    // A bare esc goes to the process while it still runs (on_exit=keep).
    const pv = app.pane(popup).?;
    _ = try app.feedInput("\x1b[27;5u");
    try expectEqual(@as(usize, 0), app.requests.items.len);
    try app.flushEscape();
    try expectEqual(@as(usize, 0), app.requests.items.len);
    pv.stream.exit = .{ .code = 0 };
    _ = try app.feedInput("\x1b[27;5u");
    try expectEqual(@as(usize, 0), app.requests.items.len);
    try app.flushEscape();
    try expectEqualStrings("pane.kill", app.requests.items[app.requests.items.len - 1].verb);
    dropRequests(&f.one);
    pv.stream.exit = null;
}

test "a ticket of a screen that has detached fails not_found.screen, and that screen's popups are hung up and removed" {
    var f: Popups = undefined;
    try f.init();
    defer f.deinit();
    const d = f.d;
    const popup = try f.open();
    defer a.free(popup);
    const gone = try mint(&f.one, d, &f.one_conn);
    defer a.free(gone);
    Product.connectionClosed(&d.product, &f.one_conn);
    const gone_params = try popupParams(gone);
    defer a.free(gone_params);
    try d.expectCode(&f.venom, "pane.popup", gone_params, "not_found.screen");
    try expect(d.product.pane(popup).?.float.?.orphaned);
    // Its process exits; the next turn removes it (on_exit=remove).
    const deadline = monotonicMs() + 5000;
    while (d.product.pane(popup) != null and monotonicMs() < deadline) {
        try d.product.supervise();
        try d.server.pump(monotonicMs());
        try d.product.tick();
    }
    try expect(d.product.pane(popup) == null);
}

const FloatsOnly = struct { floats: floats.Config = .{} };
const FloatStore = cfg.Store(FloatsOnly, &.{});

test "a preset change through config set resizes the next float and, after reload, the existing ones" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
    defer a.free(base);
    const user = try std.fs.path.join(a, &.{ base, "config.json" });
    defer a.free(user);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config.json", .data =
        \\{ "floats": { "presets": { "venom.settings": { "width": "80%", "height": "80%", "anchor": "center", "title": "venom settings" } } } }
    });

    var store = try FloatStore.init(a, .{ .io = std.testing.io, .path = user });
    defer store.deinit();
    var scene = try harness.Scene.initWith(.{ .sync = false });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    floats.configure(&d.product, store.current().floats);
    try d.ok(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"preset\":\"venom.settings\"}",
    );

    try c.sync(d);
    // 80% of the 100x31 workspace area (the status line is the top row).
    try expectEqual(@as(usize, 1), c.app.overlays.list.items.len);
    try expectEqual(@as(u16, 80), c.app.overlays.list.items[0].outer.width);
    try expectEqual(@as(u16, 25), c.app.overlays.list.items[0].outer.height);
    try expect(try screenHas(c, "venom settings"));
    // It never takes focus by being created.
    try expectEqualStrings("p0", c.app.focus.?);
    // The pane's viewport (and so its PTY size) is the inner rectangle.
    try expectEqual(@as(u16, 78), c.app.pane("p3").?.rect.width);
    // `config set` writes the user file; the active config changes at reload.
    try expect((try store.set("floats.presets.venom.settings.width", "\"90%\"")).changed);
    floats.configure(&d.product, store.current().floats);
    try c.sync(d);
    try expectEqual(@as(u16, 80), c.app.overlays.list.items[0].outer.width);
    const high = d.events.high;
    _ = try store.reload();
    floats.configure(&d.product, store.current().floats);
    // One pane.placed for the existing float, then every screen re-resolves.
    try expectEqual(high + 1, d.events.high);
    const tail = d.events.entries.items[d.events.entries.items.len - 1];
    try expectEqualStrings("pane.placed", tail.type);
    try c.sync(d);
    try expectEqual(@as(u16, 90), c.app.overlays.list.items[0].outer.width);
    try expectEqual(@as(u16, 25), c.app.overlays.list.items[0].outer.height);
    // The next float gets the new preset; explicit fields override it.
    try d.ok(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"preset\":\"venom.settings\"," ++
            "\"height\":\"10\",\"anchor\":\"top\"}",
    );

    try c.sync(d);
    const o = c.app.overlay("p4").?;
    try expectEqual(@as(u16, 90), o.outer.width);
    try expectEqual(@as(u16, 10), o.outer.height);
    try expectEqual(@as(u16, 1), o.outer.y);
}

test "a later float is above an earlier one; pane.raise reorders" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    for (0..2) |_| try d.ok(&d.owner, "pane.float", "{\"workspace\":\"w0\",\"argv\":[\"true\"]}");
    try c.sync(d);
    try expect(c.app.overlay("p4").?.z > c.app.overlay("p3").?.z);
    try d.ok(&d.owner, "pane.raise", "{\"pane\":\"p3\"}");
    try c.sync(d);
    try expect(c.app.overlay("p3").?.z > c.app.overlay("p4").?.z);
}

test "an unknown preset falls back to floats.default and doctor reports it; bad sizes are refused" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try d.ok(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"preset\":\"venom.nope\"}",
    );

    try c.sync(d);
    try expectEqual(@as(u16, 70), c.app.overlay("p3").?.outer.width);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var report: cli.doctor.Report = .{ .arena = arena.allocator(), .tool = "venomx" };
    try floats.doctor(&report, &d.product);
    try expectEqual(cli.doctor.Status.warn, report.results.items[0].status);
    try expect(std.mem.indexOf(u8, report.results.items[0].message, "p3 (venom.nope)") != null);
    // Bad sizes are invalid_params.geometry; an invalid preset value fails config.
    try d.expectCode(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"width\":\"wide\"}",
        "invalid_params.geometry",
    );

    try d.expectCode(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"preset\":\"nonamespace\"}",
        "invalid_params.geometry",
    );

    try std.testing.expectError(
        error.InvalidConfig,
        (floats.Config{
            .presets = .{ .entries = &.{.{ .name = "venom.x", .value = .{ .width = "200%" } }} },
        }).check(),
    );
}

/// Float a `logs` pane tagged role=log in w0, which keeps its layout; it is p3.
fn floatLogs(d: *Daemon) !void {
    const layout_revision = d.product.pane("p0").?.workspace.?.revision;
    var made = try okValue(
        d,
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"title\":\"logs\"," ++
            "\"tags\":[{\"key\":\"role\",\"value\":\"log\"}]}",
    );

    defer made.deinit();
    try expectEqualStrings("w0", made.value.object.get("ok").?.object.get("workspace").?.string);
    try expectEqual(layout_revision, d.product.pane("p0").?.workspace.?.revision);
}

test "floats: per-screen visibility, toggle-floats and focus cycling" {
    var screens = try harness.TwoScreens.init(.{});
    defer screens.deinit();
    const d = screens.d;
    const one = &screens.one;
    const two = &screens.two;
    try two.app.run(.{ .local = .workspace_next });
    try floatLogs(d);
    try screens.sync();
    // Shown by the screen on w0, not by the one on w1.
    try expect(one.app.visibleNow("p3"));
    try expect(!two.app.visibleNow("p3"));
    try expect(try screenHas(one, "logs"));
    // toggle-floats hides the layer on this screen only.
    try one.app.run(.{ .local = .toggle_floats });
    try expect(!one.app.visibleNow("p3"));
    try one.app.run(.{ .local = .toggle_floats });
    try expect(one.app.visibleNow("p3"));
    // leader F cycles focus among visible floats.
    try one.app.run(.{ .local = .focus_float });
    try expectEqualStrings("p3", one.app.focus.?);
    try expectEqualStrings("p2", two.app.focus.?);
    // Mouse: the float is above the tiled pane under it.
    const o = one.app.overlay("p3").?;
    try expect(o.outer.width > 0);
}

test "a float neither splits nor joins a tiled raise; workspace.get and the snapshot list it" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try floatLogs(d);
    // Floats do not split; tiled panes do.
    try d.expectCode(
        &d.owner,
        "pane.split",
        "{\"pane\":\"p3\",\"axis\":\"cols\",\"argv\":[\"true\"]}",
        "conflict.layer",
    );

    try d.expectCode(&d.owner, "pane.raise", "{\"pane\":\"p0\"}", "conflict.layer");
    // workspace.get lists the float layer; the snapshot carries it per pane.
    {
        var w = try okValue(d, &d.owner, "workspace.get", "{\"workspace\":\"w0\"}");
        defer w.deinit();
        const fl = w.value.object.get("ok").?.object.get("floats").?.array.items;
        try expectEqual(@as(usize, 1), fl.len);
        try expectEqualStrings("p3", fl[0].object.get("pane").?.string);
    }

    var snap = std.heap.ArenaAllocator.init(a);
    defer snap.deinit();
    const entities = try d.product.capture(snap.allocator());
    var found = false;
    for (entities) |e| if (std.mem.eql(u8, e.resource, "pane:p3")) {
        found = true;
        try expect(std.mem.indexOf(u8, e.content, "\"layer\":\"float\"") != null);
        try expect(std.mem.indexOf(u8, e.content, "\"z\":") != null);
    };

    try expect(found);
}

/// Float the tiled p1 at the bottom right, 40 by 10 with a heavy border.
fn floatP1(d: *Daemon) !void {
    try d.ok(
        &d.owner,
        "pane.place",
        "{\"pane\":\"p1\",\"float\":{\"width\":\"40\",\"height\":\"10\"," ++
            "\"anchor\":\"bottom_right\",\"border\":\"heavy\"}}",
    );
}

test "pane.place tiles a float next to a pane and floats a tiled pane out of the tree" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;
    try floatLogs(d);
    // Tile it next to p0, then float p1 out of the tree.
    {
        var r = try okValue(
            d,
            &d.owner,
            "pane.place",
            "{\"pane\":\"p3\",\"tile\":{\"target\":\"p0\",\"axis\":\"rows\"}}",
        );
        defer r.deinit();
        try expectEqualStrings("tile", r.value.object.get("ok").?.object.get("layer").?.string);
    }

    try one.sync(d);
    try expect(one.app.overlay("p3") == null);
    try expect(one.app.visibleNow("p3"));
    try floatP1(d);
    try one.sync(d);
    const p1 = one.app.overlay("p1").?;
    try expectEqual(@as(u16, 40), p1.outer.width);
    try expectEqual(@as(u16, 60), p1.outer.x);
    try expectEqual(@as(u16, 22), p1.outer.y);
    try expect(try screenHas(one, "┏"));
    try d.expectCode(&d.owner, "pane.place", "{\"pane\":\"p1\"}", "invalid_params.place");
    try d.expectCode(
        &d.owner,
        "pane.place",
        "{\"pane\":\"p1\",\"tile\":{\"target\":\"p2\",\"axis\":\"rows\"}}",
        "invalid_params.place",
    );
}

test "removing an exited float changes no layout; a workspace stays while a float remains" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;
    try floatP1(d);
    try one.sync(d);
    try expect(one.app.overlay("p1") != null);
    const rev = d.product.pane("p0").?.workspace.?.revision;

    d.product.pane("p1").?.pane.status = .{ .code = 0 };
    try d.ok(&d.owner, "pane.remove", "{\"pane\":\"p1\"}");
    try expectEqual(rev, d.product.pane("p0").?.workspace.?.revision);
    try one.sync(d);
    try expect(one.app.overlay("p1") == null);
    // Even with no tiled pane left.
    try d.expectCode(&d.owner, "workspace.remove", "{\"workspace\":\"w1\"}", "conflict.not_empty");
    try d.ok(&d.owner, "pane.float", "{\"workspace\":\"w1\",\"argv\":[\"true\"]}");
    d.product.pane("p2").?.pane.status = .{ .code = 0 };
    try d.ok(&d.owner, "pane.remove", "{\"pane\":\"p2\"}");
    try expect(d.product.pane("p3") != null);
    try d.expectCode(&d.owner, "workspace.remove", "{\"workspace\":\"w1\"}", "conflict.not_empty");
}

/// One near-placement call: `verb` with `params` plus a `near` tag, and the
/// workspace it lands in.
const NearCase = struct {
    verb: []const u8,
    params: []const u8,
    key: []const u8,
    value: []const u8,
    want: []const u8,
    /// Whether the call opens a workspace.
    opens: bool = false,
};

const split_p2 = "\"pane\":\"p2\",\"axis\":\"rows\",\"argv\":[\"true\"]";
const in_s0 = "\"session\":\"s0\",\"argv\":[\"true\"]";

const near_cases = [_]NearCase{
    // p2 (w1) is the given target; near picks thread-7's pane p1 in w0.
    .{
        .verb = "pane.split",
        .params = split_p2,
        .key = "group",
        .value = "thread-7",
        .want = "w0",
    },
    // No match: the given target.
    .{ .verb = "pane.split", .params = split_p2, .key = "group", .value = "none", .want = "w1" },
    // workspace.create with a match splits it instead of opening a workspace.
    .{ .verb = "workspace.create", .params = in_s0, .key = "role", .value = "agent", .want = "w0" },
    .{
        .verb = "workspace.create",
        .params = in_s0,
        .key = "role",
        .value = "nobody",
        .want = "w2",
        .opens = true,
    },
};

/// The workspace `verb` with `params` and a `near` tag `key`=`value` lands
/// in, under `conn`. Owned.
fn nearWorkspace(
    d: *Daemon,
    conn: *proto.Connection,
    verb: []const u8,
    params: []const u8,
    key: []const u8,
    value: []const u8,
) ![]u8 {
    const all = try std.fmt.allocPrint(
        a,
        "{{{s},\"near\":[{{\"key\":\"{s}\",\"value\":\"{s}\"}}]}}",
        .{ params, key, value },
    );
    defer a.free(all);
    var r = try okValue(d, conn, verb, all);
    defer r.deinit();
    return a.dupe(u8, r.value.object.get("ok").?.object.get("workspace").?.string);
}

test "near placement: pane.split and workspace.create split the largest matching pane" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    for (near_cases) |case| {
        const workspaces = d.product.workspaces.items.len;
        const got = try nearWorkspace(d, &d.owner, case.verb, case.params, case.key, case.value);
        defer a.free(got);
        try expectEqualStrings(case.want, got);
        const opened: usize = if (case.opens) 1 else 0;
        try expectEqual(workspaces + opened, d.product.workspaces.items.len);
    }
}

test "near placement passes over a matching pane in a workspace the caller may not spawn in" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var limited = d.connection(
        try d.principal(
            &.{ .{ .right = .spawn, .scope = "workspace:w1" }, .{ .right = .read, .scope = "*" } },
            "venom",
        ),
    );
    defer limited.deinit();
    const got = try nearWorkspace(d, &limited, "pane.split", split_p2, "group", "thread-7");
    defer a.free(got);
    try expectEqualStrings("w1", got);
}

/// Whether `x` and `y` are the two halves of one split in `w`.
fn splitPair(d: *Daemon, w: []const u8, x: []const u8, y: []const u8) bool {
    const nodes = d.product.workspace(w).?.nodes;
    for (nodes) |n| if (n.kind == .split) {
        const first = nodes[n.first.?].pane orelse continue;
        const second = nodes[n.second.?].pane orelse continue;
        if (std.mem.eql(u8, first, x) and std.mem.eql(u8, second, y)) return true;
    };
    return false;
}

test "pane.open with a pane splits exactly that pane, over the dwindle pick" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    // w0 holds p0 | p1: each named pane is split, the new pane second.
    var r = try okValue(d, &d.owner, "pane.open", "{\"pane\":\"p0\",\"argv\":[\"true\"]}");
    try expectEqualStrings("w0", r.value.object.get("ok").?.object.get("workspace").?.string);
    const first = try a.dupe(u8, r.value.object.get("ok").?.object.get("pane").?.string);
    defer a.free(first);
    r.deinit();
    try expect(splitPair(d, "w0", "p0", first));
    r = try okValue(d, &d.owner, "pane.open", "{\"pane\":\"p1\",\"argv\":[\"true\"]}");
    const second = try a.dupe(u8, r.value.object.get("ok").?.object.get("pane").?.string);
    defer a.free(second);
    r.deinit();
    try expect(splitPair(d, "w0", "p1", second));
    try d.expectCode(
        &d.owner,
        "pane.open",
        "{\"pane\":\"p99\",\"argv\":[\"true\"]}",
        "not_found.pane",
    );
}

test "pane.open splits on the given axis, else along the longer side" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    inline for (.{ .{ "p0", "rows" }, .{ "p1", "cols" } }) |case| {
        var r = try okValue(
            d,
            &d.owner,
            "pane.open",
            "{\"pane\":\"" ++ case[0] ++ "\",\"axis\":\"" ++ case[1] ++ "\",\"argv\":[\"true\"]}",
        );
        defer r.deinit();
        const made = r.value.object.get("ok").?.object.get("pane").?.string;
        const nodes = d.product.workspace("w0").?.nodes;
        const found = for (nodes) |n| {
            if (n.kind != .split) continue;
            const second = nodes[n.second.?].pane orelse continue;
            if (std.mem.eql(u8, second, made)) break n.axis.?;
        } else return error.TestUnexpectedResult;
        try expectEqualStrings(case[1], @tagName(found));
    }
}

test "pane.open from a screen with no target lands on that screen's workspace" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var left = d.connection(g.owner);
    defer left.deinit();
    var right = d.connection(g.owner);
    defer right.deinit();
    try d.ok(&left, "screen.hello", "{\"session\":\"s0\",\"name\":\"left\"}");
    try d.ok(&right, "screen.hello", "{\"session\":\"s0\",\"name\":\"right\"}");
    const at = "{\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22";
    try d.ok(&left, "screen.size", at ++ ",\"workspace\":\"w0\",\"host_focused\":true}");
    try d.ok(&right, "screen.size", at ++ ",\"workspace\":\"w1\",\"host_focused\":false}");
    // The right screen's own call lands on its workspace, not the focused one's.
    var r = try okValue(d, &right, "pane.open", "{\"argv\":[\"true\"]}");
    try expectEqualStrings("w1", r.value.object.get("ok").?.object.get("workspace").?.string);
    r.deinit();
    // Another caller gets the screen whose host terminal has focus.
    r = try okValue(d, &d.owner, "pane.open", "{\"argv\":[\"true\"]}");
    try expectEqualStrings("w0", r.value.object.get("ok").?.object.get("workspace").?.string);
    r.deinit();
    d.server.closed(&left);
    d.server.closed(&right);
}

test "floats.register: namespaced product presets, config wins, connection-bound" {
    var scene = try harness.Scene.initWith(.{ .sync = false });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    var venom = d.connection(
        try d.principal(
            &.{
                .{ .right = .write, .scope = "*" },
                .{ .right = .spawn, .scope = "*" },
                .{ .right = .read, .scope = "*" },
            },
            "venom",
        ),
    );

    try d.ok(
        &venom,
        "floats.register",
        "{\"name\":\"venom.diff\",\"width\":\"100%\",\"height\":\"70%\",\"anchor\":\"bottom\"}",
    );

    try d.expectCode(
        &venom,
        "floats.register",
        "{\"name\":\"venom-os.launchpad\",\"width\":\"50%\"}",
        "denied.namespace",
    );

    try d.expectCode(
        &venom,
        "floats.register",
        "{\"name\":\"venom.bad\",\"height\":\"0\"}",
        "invalid_params.geometry",
    );

    try d.ok(
        &venom,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"preset\":\"venom.diff\"}",
    );

    try c.sync(d);
    try expectEqual(@as(u16, 100), c.app.overlay("p3").?.outer.width);
    try expectEqual(@as(u16, 22), c.app.overlay("p3").?.outer.height);
    // User config wins field by field over the registered preset.
    floats.configure(
        &d.product,
        .{
            .presets = .{ .entries = &.{.{ .name = "venom.diff", .value = .{ .height = "50%" } }} },
        },
    );

    try c.sync(d);
    try expectEqual(@as(u16, 100), c.app.overlay("p3").?.outer.width);
    try expectEqual(@as(u16, 16), c.app.overlay("p3").?.outer.height);
    floats.configure(&d.product, .{});
    // venom's connection closes: its preset goes, the float falls back.
    d.server.closed(&venom);
    venom.deinit();
    try c.sync(d);
    try expectEqual(@as(u16, 70), c.app.overlay("p3").?.outer.width);
    try expect(d.product.pane("p3").?.float.?.unknown);
}

test "a screen's own pane.popup binding mints and uses its ticket" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const conn = &scene.conn;
    try c.app.runTarget(try verbTarget("pane.popup", "{\"argv\":[\"true\"],\"title\":\"picker\"}"));
    try expectEqualStrings(
        "screen.ticket",
        c.app.requests.items[c.app.requests.items.len - 1].verb,
    );

    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try expectEqual(@as(usize, 1), c.app.overlays.list.items.len);
    try expectEqualStrings("p3", c.app.focus.?);
    try expect(try screenHas(c, "picker"));
    // Closing it returns focus to where the human was.
    d.product.pane("p3").?.pane.status = .{ .code = 0 };
    try d.ok(&d.owner, "pane.remove", "{\"pane\":\"p3\"}");
    try c.sync(d);
    try expectEqual(@as(usize, 0), c.app.overlays.list.items.len);
    try expectEqualStrings("p0", c.app.focus.?);
    // A spliced placeholder never reaches a binding (core/keys.zig), and without
    // a session the ticket cannot be minted.
    var lone = try harness.leaderApp(a, .{ .pane = "p0" }, .{ .cols = 80, .rows = 24 }, .{});

    defer lone.deinit();
    try lone.runTarget(.{ .exec = &.{ "venom", "{ticket}" } });
    try expectEqual(@as(usize, 0), lone.execs.items.len);
    try expect(std.mem.indexOf(u8, lone.message.items, "{ticket}") != null);
}

test "a screen popup bind pressed while its popup shows on that screen closes it" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const conn = &scene.conn;
    const launchpad = "{\"argv\":[\"true\"],\"preset\":\"venomx.launchpad\"}";
    try c.app.runTarget(try verbTarget("pane.popup", launchpad));
    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try expectEqual(@as(usize, 1), c.app.overlays.list.items.len);
    const popup = c.app.overlays.list.items[0].pane;
    // Another preset still opens its own popup.
    try c.app.runTarget(
        try verbTarget("pane.popup", "{\"argv\":[\"true\"],\"preset\":\"venom.settings\"}"),
    );
    try expectEqualStrings(
        "screen.ticket",
        c.app.requests.items[c.app.requests.items.len - 1].verb,
    );
    dropRequests(c);
    // The same bind again closes the shown one instead of opening a second.
    try c.app.runTarget(try verbTarget("pane.popup", launchpad));
    const req = c.app.requests.items[c.app.requests.items.len - 1];
    try expectEqualStrings("pane.kill", req.verb);
    try expect(std.mem.indexOf(u8, req.params, popup) != null);
}

test "a screen that shows one pane mints a ticket without naming a workspace" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var c: Screen = .{
        .app = try harness.leaderApp(a, .{ .pane = "p0" }, .{ .cols = 80, .rows = 24 }, .{}),
    };
    defer c.deinit();
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p0\"," ++
            "\"session\":\"s0\"}}}",
    );
    var conn = d.connection(g.owner);
    defer conn.deinit();
    dropRequests(&c);
    try c.app.runTarget(.{ .exec = &.{ "venom", "{ticket}" } });
    const r = c.app.requests.items[c.app.requests.items.len - 1];
    try expectEqualStrings("screen.ticket", r.verb);
    try expect(std.mem.indexOf(u8, r.params, "workspace") == null);
    try harness.answer(d, &conn, &c.app, .{ .keys_list = false });
    try expectEqual(@as(usize, 1), c.app.execs.items.len);
    try expectEqual(@as(usize, 32), c.app.execs.items[0].argv[1].len);
}

test "leader e floats the focused tiled pane and tiles the focused float back" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const conn = &scene.conn;
    try expectEqualStrings("p0", c.app.focus.?);
    // Floating while this screen hides floats shows them again.
    try c.app.run(.{ .local = .toggle_floats });
    try expect(c.app.overlays.floats_hidden);
    try c.app.run(.{ .verb = .toggle_pane_float });
    try expect(!c.app.overlays.floats_hidden);
    const r = c.app.requests.items[c.app.requests.items.len - 1];
    try expectEqualStrings("pane.place", r.verb);
    try expectEqualStrings("{\"pane\":\"p0\",\"float\":{}}", r.params);
    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try expectEqual(float_geometry.Layer.float, c.app.overlay("p0").?.layer);
    try expectEqualStrings("p0", c.app.focus.?);
    try expectEqual(@as(usize, 1), d.product.pane("p1").?.workspace.?.nodes.len);
    // Back: the only tile p1 is wide, so p0 goes next to it on cols.
    try c.app.run(.{ .verb = .toggle_pane_float });
    try expectEqualStrings(
        "{\"pane\":\"p0\",\"tile\":{\"target\":\"p1\",\"axis\":\"cols\"}}",
        c.app.requests.items[c.app.requests.items.len - 1].params,
    );

    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try expect(c.app.overlay("p0") == null);
    try expect(c.app.visibleNow("p0"));
    try expectEqualStrings("p0", c.app.focus.?);
    try expectEqual(@as(usize, 3), d.product.pane("p1").?.workspace.?.nodes.len);
    // A tall target splits on rows: float p1 out of a 3-wide workspace.
    try d.ok(&d.owner, "pane.split", "{\"pane\":\"p1\",\"axis\":\"cols\",\"argv\":[\"true\"]}");
    try c.sync(d);
    try c.app.run(.{ .verb = .toggle_pane_float });
    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try c.app.run(.{ .verb = .toggle_pane_float });
    const tall = c.app.requests.items[c.app.requests.items.len - 1].params;
    try expect(std.mem.indexOf(u8, tall, "\"axis\":\"rows\"") != null);
    dropRequests(c);
}

test "leader e makes a float the workspace's only tile when no tile is left" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try expectEqualStrings("p0", c.app.focus.?);
    for ([_][]const u8{ "p0", "p1" }) |id| {
        const params = try std.fmt.allocPrint(a, "{{\"pane\":\"{s}\",\"float\":{{}}}}", .{id});
        defer a.free(params);
        try d.ok(&d.owner, "pane.place", params);
    }

    try c.sync(d);
    try expectEqual(@as(usize, 0), d.product.pane("p0").?.workspace.?.nodes.len);
    try c.app.run(.{ .verb = .toggle_pane_float });
    try expectEqualStrings(
        "{\"pane\":\"p0\",\"tile\":{}}",
        c.app.requests.items[c.app.requests.items.len - 1].params,
    );

    try harness.answer(d, &scene.conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try expectEqual(@as(usize, 1), d.product.pane("p0").?.workspace.?.nodes.len);
    try expect(c.app.overlay("p0") == null);
}

test "leader e never places a popup" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try c.app.runTarget(try verbTarget("pane.popup", "{\"argv\":[\"true\"]}"));
    try harness.answer(d, &scene.conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try expectEqual(float_geometry.Layer.popup, c.app.overlay(c.app.focus.?).?.layer);
    try c.app.run(.{ .verb = .toggle_pane_float });
    for (c.app.requests.items) |x| try expect(!std.mem.eql(u8, x.verb, "pane.place"));
    try expect(std.mem.indexOf(u8, c.app.message.items, "popups cannot be placed") != null);
}

test "a keyboard float takes focus; focusing a covered float raises it" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const conn = &scene.conn;
    try expectEqualStrings("p0", c.app.focus.?);
    // new-float shows a hidden float layer and focuses the new float.
    try c.app.run(.{ .local = .toggle_floats });
    try c.app.run(.{ .verb = .new_float });
    try expect(!c.app.overlays.floats_hidden);
    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try expectEqualStrings("p3", c.app.focus.?);
    // A float made through the API stays behind focus, above p3.
    try d.ok(&d.owner, "pane.float", "{\"workspace\":\"w0\",\"argv\":[\"true\"]}");
    try c.sync(d);
    try expectEqualStrings("p3", c.app.focus.?);
    try expect(c.app.overlay("p4").?.z > c.app.overlay("p3").?.z);
    // Focusing p3 again (here by key) raises it over p4.
    try c.app.run(.{ .local = .focus_float });
    try expectEqualStrings("p4", c.app.focus.?);
    try expectEqual(@as(usize, 0), c.app.requests.items.len);
    try c.app.run(.{ .local = .focus_float });
    try expectEqualStrings("p3", c.app.focus.?);
    try expectEqualStrings("pane.raise", c.app.requests.items[c.app.requests.items.len - 1].verb);
    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try expect(c.app.overlay("p3").?.z > c.app.overlay("p4").?.z);
}

test "a read-only viewer focusing a covered float sees no error" {
    var scene = try harness.Scene.initWith(.{ .sync = false });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    var conn = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, null));
    defer conn.deinit();
    try d.ok(&d.owner, "pane.float", "{\"workspace\":\"w0\",\"argv\":[\"true\"]}");
    try d.ok(&d.owner, "pane.float", "{\"workspace\":\"w0\",\"argv\":[\"true\"]}");
    try c.sync(d);
    try expect(!c.app.overlays.floats_hidden);
    try c.app.run(.{ .local = .focus_float });
    if (std.mem.eql(u8, c.app.focus.?, "p4")) try c.app.run(.{ .local = .focus_float });
    try expectEqualStrings("p3", c.app.focus.?);
    try expectEqualStrings("pane.raise", c.app.requests.items[c.app.requests.items.len - 1].verb);
    c.app.message.clearRetainingCapacity();
    try harness.answer(d, &conn, &c.app, .{ .keys_list = false });
    try expectEqual(@as(usize, 0), c.app.message.items.len);
    try expect(c.app.overlay("p4").?.z > c.app.overlay("p3").?.z);
}

/// w0 gets float p3: 40x10 cells with a single border at (5, 3) of the
/// workspace area, focused on `c`.
fn floatAt(d: *Daemon, c: *Screen) !*Overlay {
    try d.ok(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"width\":\"40\",\"height\":\"10\"," ++
            "\"anchor\":\"top_left\",\"x\":5,\"y\":3,\"border\":\"single\",\"min_cols\":10," ++
            "\"min_rows\":4}",
    );
    try c.sync(d);
    try c.app.run(.{ .local = .focus_float });
    try expectEqualStrings("p3", c.app.focus.?);
    return c.app.overlay("p3").?;
}

/// Left-button SGR mouse input at workspace cells (x, y): `M` press or drag
/// (`code` 32), `m` release.
fn sgr(c: *Screen, code: u8, x: u16, y: u16, final: u8) !void {
    var buf: [32]u8 = undefined;
    _ = try c.app.feedInput(
        try std.fmt.bufPrint(&buf, "\x1b[<{d};{d};{d}{c}", .{ code, x + 1, y + 1, final }),
    );
}

fn drag(c: *Screen, from_x: u16, from_y: u16, to_x: u16, to_y: u16) !void {
    try sgr(c, 0, from_x, from_y, 'M');
    try sgr(c, 32, to_x, to_y, 'M');
    try sgr(c, 0, to_x, to_y, 'm');
}

test "resize keys resize a focused float on every screen, never below its minimum" {
    var screens = try harness.TwoScreens.init(.{});
    defer screens.deinit();
    const d = screens.d;
    const c = &screens.one;
    const other = &screens.two;
    const conn = &screens.one_conn;
    var o = try floatAt(d, c);
    const start = o.outer;
    try expectEqual(@as(u16, 40), start.width);
    try expectEqual(@as(u16, 10), start.height);
    // right grows, top-left fixed; drawn at once, sent as cells.
    try c.app.run(.{ .verb = .resize_right });
    try expectEqual(@as(u16, 41), c.app.overlay("p3").?.outer.width);
    const r = c.app.requests.items[c.app.requests.items.len - 1];
    try expectEqualStrings("pane.place", r.verb);
    try expect(
        std.mem.indexOf(
            u8,
            r.params,
            "\"width\":\"41\",\"height\":\"10\",\"anchor\":\"top_left\"",
        ) != null,
    );

    try expect(
        std.mem.indexOf(
            u8,
            r.params,
            "\"border\":\"single\",\"min_cols\":10,\"min_rows\":4",
        ) != null,
    );

    // Two quick presses before the first lands both count.
    try c.app.run(.{ .verb = .resize_down });
    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    try other.sync(d);
    o = c.app.overlay("p3").?;
    try expect(o.pinned == null);
    try expectEqual(@as(u16, 41), o.outer.width);
    try expectEqual(@as(u16, 11), o.outer.height);
    try expectEqual(start.x, o.outer.x);
    try expectEqual(start.y, o.outer.y);
    try expectEqual(@as(u16, 41), other.app.overlay("p3").?.outer.width);
    // left and up shrink; never below min_cols / min_rows.
    for (0..40) |_| {
        try c.app.run(.{ .verb = .resize_left });
        try c.app.run(.{ .verb = .resize_up });
    }

    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    o = c.app.overlay("p3").?;
    try expectEqual(@as(u16, 10), o.outer.width);
    try expectEqual(@as(u16, 4), o.outer.height);
}

test "a resize key pushes a float at the workspace's right edge back in; a refused place puts it back" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    _ = try floatAt(d, c);
    // Growing at the workspace's right edge pushes the float back in.
    try d.ok(
        &d.owner,
        "pane.place",
        "{\"pane\":\"p3\",\"float\":{\"width\":\"20\",\"height\":\"5\",\"anchor\":\"top_right\"," ++
            "\"border\":\"single\"}}",
    );

    try c.sync(d);
    try c.app.run(.{ .verb = .resize_right });
    var o = c.app.overlay("p3").?;
    try expectEqual(@as(u16, 21), o.outer.width);
    try expectEqual(@as(u16, 100), o.outer.x + o.outer.width);
    dropRequests(c);
    // A refused place drops the pin: the float is back where the daemon has it.
    try c.app.run(.{ .verb = .resize_down });
    const req = c.app.requests.orderedRemove(c.app.requests.items.len - 1);
    a.free(req.params);
    try expect(c.app.overlay("p3").?.pinned != null);
    var buf: [64]u8 = undefined;
    try c.app.control(
        try std.fmt.bufPrint(
            &buf,
            "{{\"id\":{d},\"error\":{{\"code\":\"denied.grant\"}}}}",
            .{req.id},
        ),
    );

    o = c.app.overlay("p3").?;
    try expect(o.pinned == null);
    try expectEqual(@as(u16, 5), o.outer.height);
}

test "resize keys on a tiled pane still move its divider while a float is focusable" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const c = &scene.screen;
    _ = try floatAt(scene.d, c);
    try c.app.run(.{ .local = .focus_next });
    try expect(c.app.overlay(c.app.focus.?) == null);
    try c.app.run(.{ .verb = .resize_right });
    try expectEqualStrings("pane.resize", c.app.requests.items[c.app.requests.items.len - 1].verb);
    dropRequests(c);
}

test "mouse moves a float after the leader or by its title line, clamped to the workspace area" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const conn = &scene.conn;
    var o = try floatAt(d, c);
    var s = o.outer;
    // A plain press inside goes to the pane, not a drag.
    try sgr(c, 0, s.x + 5, s.y + 5, 'M');
    try expect(c.app.float_drag == null);
    try sgr(c, 0, s.x + 5, s.y + 5, 'm');
    try expectEqual(@as(usize, 0), c.app.requests.items.len);
    // After the leader, a press inside moves it; the leader is spent.
    _ = try c.app.feedInput("\x02");
    try expect(c.app.leaderPending());
    try sgr(c, 0, s.x + 5, s.y + 5, 'M');
    try expect(!c.app.leaderPending());
    try sgr(c, 32, s.x + 8, s.y + 7, 'M');
    // Previewed locally while held.
    try expectEqual(s.x + 3, c.app.overlay("p3").?.outer.x);
    try expectEqual(@as(usize, 0), c.app.requests.items.len);
    try sgr(c, 0, s.x + 8, s.y + 7, 'm');
    try expectEqual(@as(usize, 1), c.app.requests.items.len);
    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    o = c.app.overlay("p3").?;
    try expect(o.pinned == null);
    try expectEqual(s.x + 3, o.outer.x);
    try expectEqual(s.y + 2, o.outer.y);
    try expectEqual(s.width, o.outer.width);
    s = o.outer;
    // The title line drags without the leader, clamped to the workspace area.
    o = try dragLanded(&scene, s.x + 4, s.y, 0, 0);
    try expectEqual(@as(u16, 0), o.outer.x);
    // The workspace area starts below a top status line.
    try expectEqual(@as(u16, if (c.app.statusRow() == 0) 1 else 0), o.outer.y);
}

/// `drag` on the scene's screen, then answer the place it sends and sync:
/// float p3 where it landed.
fn dragLanded(s: *harness.Scene, from_x: u16, from_y: u16, to_x: u16, to_y: u16) !*Overlay {
    try drag(&s.screen, from_x, from_y, to_x, to_y);
    try harness.answer(s.d, &s.conn, &s.screen.app, .{ .keys_list = false });
    try s.screen.sync(s.d);
    return s.screen.app.overlay("p3").?;
}

test "mouse resizes a float by its borders, not below min_cols; a click on a border sends nothing" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const c = &scene.screen;
    var s = (try floatAt(scene.d, c)).outer;
    // The right border widens it; the bottom-left corner moves the left
    // edge and the bottom.
    var o = try dragLanded(&scene, s.x + s.width - 1, s.y + 3, s.x + s.width + 9, s.y + 3);
    try expectEqual(s.width + 10, o.outer.width);
    try expectEqual(s.x, o.outer.x);
    s = o.outer;
    o = try dragLanded(&scene, s.x, s.y + s.height - 1, s.x + 6, s.y + s.height + 1);
    try expectEqual(s.x + 6, o.outer.x);
    try expectEqual(s.width - 6, o.outer.width);
    try expectEqual(s.height + 2, o.outer.height);
    s = o.outer;
    // Shrinking stops at min_cols.
    o = try dragLanded(&scene, s.x + s.width - 1, s.y + 2, 0, s.y + 2);
    try expectEqual(@as(u16, 10), o.outer.width);
    // A click on a border without moving sends nothing and keeps focus there.
    try c.app.run(.{ .local = .focus_next });
    s = c.app.overlay("p3").?.outer;
    try sgr(c, 0, s.x + 2, s.y, 'M');
    try sgr(c, 0, s.x + 2, s.y, 'm');
    try expectEqual(@as(usize, 0), c.app.requests.items.len);
    try expectEqualStrings("p3", c.app.focus.?);
    try expect(c.app.overlay("p3").?.pinned == null);
}

test "the pane blocks list the workspace's floats; hidden ones stay, dimmed with ⊘" {
    var scene = try harness.Scene.initWith(.{ .sync = false });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try harness.withPanes(c);
    try c.sync(d);
    try d.ok(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"title\":\"logs\"}",
    );

    try c.sync(d);
    // Shown and not focused: listed like a tile.
    try expectEqualStrings("p0", c.app.focus.?);
    {
        const st = try c.status();
        defer a.free(st);
        try expect(std.mem.indexOf(u8, st, "⊘") == null);
        try expectEqual(@as(usize, 3), std.mem.count(u8, st, "true"));
    }

    // Hidden on this screen: its block stays, marked.
    try c.app.run(.{ .local = .toggle_floats });
    try expect(!c.app.visibleNow("p3"));
    {
        const st = try c.status();
        defer a.free(st);
        try expect(std.mem.indexOf(u8, st, "⊘ true") != null);
        try expectEqual(@as(usize, 3), std.mem.count(u8, st, "true"));
    }

    // Another workspace's floats are not listed.
    try c.app.run(.{ .local = .workspace_next });
    {
        const st = try c.status();
        defer a.free(st);
        try expect(std.mem.indexOf(u8, st, "⊘") == null);
    }
}

/// The `keys.invoked` event the last call appended.
fn lastInvoked(d: *Daemon) !std.json.Parsed(Value) {
    const bytes = d.events.entries.items[d.events.entries.items.len - 1].bytes;
    try expect(std.mem.indexOf(u8, bytes, "keys.invoked") != null);
    return std.json.parseFromSlice(Value, a, bytes, .{});
}

fn invokedTicket(v: Value) Value {
    return v.object.get("data").?.object.get("ticket") orelse .null;
}

/// Make `writer` venom's connection, with write and read everywhere, and
/// register `a x` on it as an emit key. The caller deinits `writer`.
fn emitKeyWriter(d: *Daemon, writer: *proto.Connection) !void {
    writer.* = d.connection(
        try d.principal(
            &.{ .{ .right = .write, .scope = "*" }, .{ .right = .read, .scope = "*" } },
            "venom",
        ),
    );
    errdefer writer.deinit();
    try d.expectCode(
        writer,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a x\",\"emit\":true}]," ++
            "\"labels\":[{\"map\":\"main\",\"keys\":\"a\",\"label\":\"venom\"}]}",
        "ok",
    );
}

test "keys.emit needs write; it takes no ticket, a workspace stands in for the pane, and with neither it is refused" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    var reader = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "widget"));
    defer reader.deinit();
    var writer: proto.Connection = undefined;
    try emitKeyWriter(d, &writer);
    defer writer.deinit();
    // A pane reader cannot emit.
    try d.expectCode(
        &reader,
        "keys.emit",
        "{\"name\":\"venom\",\"keys\":\"a x\",\"pane\":\"p0\"}",
        "denied.write",
    );

    // No ticket: allowed, and keys.invoked carries none.
    try d.expectCode(
        &writer,
        "keys.emit",
        "{\"name\":\"venom\",\"keys\":\"a x\",\"pane\":\"p0\"}",
        "ok",
    );

    var bare = try lastInvoked(d);
    defer bare.deinit();
    try expect(invokedTicket(bare.value) == .null);
    // No focused pane (an empty workspace): the workspace stands in, and
    // keys.invoked carries no pane. With nothing to name, refused.
    try d.expectCode(
        &reader,
        "keys.emit",
        "{\"name\":\"venom\",\"keys\":\"a x\",\"workspace\":\"w1\"}",
        "denied.write",
    );

    try d.expectCode(
        &writer,
        "keys.emit",
        "{\"name\":\"venom\",\"keys\":\"a x\",\"workspace\":\"w1\"}",
        "ok",
    );

    var paneless = try lastInvoked(d);
    defer paneless.deinit();
    const data = paneless.value.object.get("data").?.object;
    try expect(data.get("pane") == null);
    try expectEqualStrings("w1", data.get("workspace").?.string);
    try expectEqualStrings("s0", data.get("session").?.string);
    try d.expectCode(
        &writer,
        "keys.emit",
        "{\"name\":\"venom\",\"keys\":\"a x\"}",
        "invalid_params.pane",
    );
}

test "a pressed emit key carries a ticket its own connection minted, which only the registrant spends" {
    var screens = try harness.TwoScreens.init(.{});
    defer screens.deinit();
    const d = screens.d;
    const one = &screens.one;
    const one_conn = &screens.one_conn;
    const two_conn = &screens.two_conn;
    var reader = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "widget"));
    defer reader.deinit();
    var writer: proto.Connection = undefined;
    try emitKeyWriter(d, &writer);
    defer writer.deinit();
    // The screen's own key press: it mints a ticket and emits with it.
    const press = try verbTarget(
        "keys.emit",
        "{\"name\":\"venom\",\"keys\":\"a x\",\"pane\":\"{pane}\",\"ticket\":\"{ticket}\"}",
    );

    try one.app.runTarget(press);
    try harness.answer(d, one_conn, &one.app, .{ .keys_list = false });
    var pressed = try lastInvoked(d);
    defer pressed.deinit();
    const ticket = invokedTicket(pressed.value).string;
    try expectEqual(@as(usize, 32), ticket.len);
    const with = try std.fmt.allocPrint(
        a,
        "{{\"name\":\"venom\",\"keys\":\"a x\",\"pane\":\"p0\",\"ticket\":\"{s}\"}}",
        .{ticket},
    );

    defer a.free(with);
    // Another connection cannot pass that ticket on, even the owner's;
    // a made-up one is refused.
    try d.expectCode(&writer, "keys.emit", with, "denied.screen_ticket");

    try d.expectCode(two_conn, "keys.emit", with, "denied.screen_ticket");
    try d.expectCode(
        &writer,
        "keys.emit",
        "{\"name\":\"venom\",\"keys\":\"a x\",\"pane\":\"p0\"," ++
            "\"ticket\":\"0123456789abcdef0123456789abcdef\"}",
        "denied.screen_ticket",
    );

    // The screen passes a ticket on once.
    try d.expectCode(one_conn, "keys.emit", with, "denied.screen_ticket");
    // Only the registrant spends it: not another principal, not
    // another owner connection.
    const focus = try std.fmt.allocPrint(a, "{{\"ticket\":\"{s}\",\"pane\":\"p2\"}}", .{ticket});

    defer a.free(focus);
    try d.expectCode(&reader, "screen.focus", focus, "denied.screen_ticket");
    try d.expectCode(two_conn, "screen.focus", focus, "denied.screen_ticket");
    const show = try std.fmt.allocPrint(a, "{{\"ticket\":\"{s}\",\"argv\":[\"true\"]}}", .{ticket});
    defer a.free(show);
    try d.expectCode(two_conn, "pane.popup", show, "denied.popup_ticket");
    try d.expectCode(&writer, "screen.focus", focus, "ok");
}

/// The `keys.invoked` lines an `events` replay from the start writes for `conn`.
fn invokedLines(d: *Daemon, conn: *proto.Connection) ![]u8 {
    conn.output.clearRetainingCapacity();
    conn.sent = 0;
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":900,\"verb\":\"events\",\"params\":{{\"types\":[\"keys.invoked\"]," ++
            "\"after\":\"{s}:0\",\"follow\":false}}}}",
        .{d.events.source},
    );
    defer a.free(line);
    try d.dispatcher.message(conn, .{ .ndjson = line });
    return a.dupe(u8, conn.output.items);
}

test "a pressed key's ticket reaches only the registrant, with isolation on and off" {
    for ([_]bool{ true, false }) |isolation| {
        var scene = try harness.Scene.init(100, 32);
        defer scene.deinit();
        const d = scene.d;
        const one = &scene.screen;
        // The owner's topology is the same either way.
        d.registry.policy.isolation = isolation;
        var registrant: proto.Connection = undefined;
        try emitKeyWriter(d, &registrant);
        defer registrant.deinit();
        var reader = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "widget"));
        defer reader.deinit();
        const press = try verbTarget(
            "keys.emit",
            "{\"name\":\"venom\",\"keys\":\"a x\",\"pane\":\"{pane}\",\"ticket\":\"{ticket}\"}",
        );
        try one.app.runTarget(press);
        try harness.answer(d, &scene.conn, &one.app, .{ .keys_list = false });
        var pressed = try lastInvoked(d);
        defer pressed.deinit();
        const ticket = invokedTicket(pressed.value).string;
        const mine = try invokedLines(d, &registrant);
        defer a.free(mine);
        const theirs = try invokedLines(d, &reader);
        defer a.free(theirs);
        try expect(std.mem.indexOf(u8, mine, ticket) != null);
        // The reader gets the event, without the ticket.
        try expect(std.mem.indexOf(u8, theirs, "\"keys.invoked\"") != null);
        try expect(std.mem.indexOf(u8, theirs, "\"ticket\"") == null);
    }
}

test "a float is titled with its name, which of how many and the float keys at the right; the top line counts floats, hidden ones too" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try d.ok(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"title\":\"logs\"}",
    );

    try d.ok(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"title\":\"top\",\"width\":\"30\"," ++
            "\"height\":\"8\",\"anchor\":\"top_left\"}",
    );

    try c.sync(d);
    try expectEqual(@as(usize, 2), c.app.floatCount());
    // The second float, by z, sits over the first one's title start; the
    // first one's right end, which of how many and its keys, is not.
    try expect(try screenHas(c, " top "));
    try expect(try screenHas(c, "1 of 2"));
    try expect(try screenHas(c, "alt+o") and try screenHas(c, "alt+V"));
    try expect(try screenHas(c, "2 floats"));
    // The keys follow the keymap: rebound, the hint names the new keys.
    var arena = std.heap.ArenaAllocator.init(a);
    errdefer arena.deinit();
    const config = try keys.parseConfig(
        arena.allocator(),
        "{ \"root\": { \"mod+o\": \"zoom\", \"mod+V\": \"zoom\", \"mod+f\": \"focus-float\" } }",
    );

    const all = try keys.collect(arena.allocator(), .{ .config = config }, &.{});
    c.app.keyboard.map.deinit();
    c.app.keyboard.map = .{
        .arena = arena,
        .settings = all.config.settings(),
        .keymap = all.keymap,
    };
    c.app.dirty = true;
    try expect(try screenHas(c, "alt+f") and !try screenHas(c, "alt+o"));
    try c.app.run(.{ .local = .toggle_floats });
    try expect(try screenHas(c, "2 floats"));
    try expect(!try screenHas(c, "1 of 2"));
}

test "pane.stash hides a float on its screens and pane.show brings it back on top" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;
    var made = try okValue(
        d,
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"title\":\"logs\"}",
    );

    made.deinit();
    try one.sync(d);
    try expect(one.app.visibleNow("p3"));
    var stashed = try okValue(d, &d.owner, "pane.stash", "{\"pane\":\"p3\"}");
    try expect(stashed.value.object.get("ok").?.object.get("stashed").?.bool);
    stashed.deinit();
    try one.sync(d);
    try expect(!one.app.visibleNow("p3"));
    try d.expectCode(&d.owner, "pane.raise", "{\"pane\":\"p3\"}", "conflict.stashed");
    {
        var w = try okValue(d, &d.owner, "workspace.get", "{\"workspace\":\"w0\"}");
        defer w.deinit();
        const ok = w.value.object.get("ok").?.object;
        try expectEqual(@as(usize, 0), ok.get("floats").?.array.items.len);
        try expectEqualStrings("p3", ok.get("stashed").?.array.items[0].string);
    }

    // A raise elsewhere meanwhile; the shown float still comes out on top.
    var other = try okValue(
        d,
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"]}",
    );

    other.deinit();
    try d.ok(&d.owner, "pane.show", "{\"pane\":\"p3\"}");
    try one.sync(d);
    try expect(one.app.visibleNow("p3"));
    try expectEqual(@TypeOf(d.product.pane("p3").?.layer).float, d.product.pane("p3").?.layer);
    var w = try okValue(d, &d.owner, "workspace.get", "{\"workspace\":\"w0\"}");
    defer w.deinit();
    const fl = w.value.object.get("ok").?.object.get("floats").?.array.items;
    try expectEqual(@as(usize, 2), fl.len);
    try expectEqualStrings("p3", fl[1].object.get("pane").?.string);
}

/// A screen ticket from the screen's own `{ticket}` exec binding.
fn screenTicket(c: *Screen, d: *Daemon, conn: *proto.Connection) ![]u8 {
    const argv = [_][]const u8{ "venom", "cockpit", "{ticket}" };
    try c.app.runTarget(.{ .exec = &argv });
    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    const x = c.app.execs.orderedRemove(0);
    defer x.deinit(a);
    return a.dupe(u8, x.argv[2]);
}

fn toggleParams(ticket: []const u8, pane: []const u8, show: ?bool) ![]u8 {
    if (show) |b| return std.fmt.allocPrint(
        a,
        "{{\"ticket\":\"{s}\",\"pane\":\"{s}\",\"show\":{}}}",
        .{ ticket, pane, b },
    );
    return std.fmt.allocPrint(a, "{{\"ticket\":\"{s}\",\"pane\":\"{s}\"}}", .{ ticket, pane });
}

/// The opening of the global popup tests: screens one and two on s0 and
/// three on s1, each with an owner connection of its own; venom, which may
/// spawn, write and read anywhere; and `popup`, a global popup venom opened
/// with screen one's ticket. Init it in place.
const Globals = struct {
    d: *Daemon,
    one: Screen,
    two: Screen,
    three: Screen,
    one_conn: proto.Connection,
    two_conn: proto.Connection,
    three_conn: proto.Connection,
    venom: proto.Connection,
    popup: []u8,

    fn init(self: *Globals) !void {
        const d = try Daemon.create();
        errdefer d.destroy();
        self.d = d;
        try harness.topology(d);
        try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
        try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\",\"argv\":[\"true\"]}");
        self.one = try Screen.init(100, 32);
        errdefer self.one.deinit();
        self.two = try Screen.init(100, 32);
        errdefer self.two.deinit();
        self.three = try Screen.init(100, 32);
        errdefer self.three.deinit();
        self.three.app.target = .{ .session = "s1" };
        self.one_conn = d.connection(g.owner);
        self.two_conn = d.connection(g.owner);
        self.three_conn = d.connection(g.owner);
        errdefer for ([_]*proto.Connection{ &self.one_conn, &self.two_conn, &self.three_conn }) |c|
            c.deinit();
        try self.sync();
        const anywhere = [_]g.Grant{
            .{ .right = .spawn, .scope = "*" },
            .{ .right = .write, .scope = "*" },
            .{ .right = .read, .scope = "*" },
        };
        self.venom = d.connection(try d.principal(&anywhere, "venom"));
        errdefer self.venom.deinit();
        const ticket = try mint(&self.one, d, &self.one_conn);
        defer a.free(ticket);
        const params = try std.fmt.allocPrint(
            a,
            "{{\"scope\":\"global\",\"ticket\":\"{s}\",\"argv\":[\"sleep\",\"30\"]," ++
                "\"tags\":[{{\"key\":\"widget\",\"value\":\"cockpit\"}}],\"on_exit\":\"keep\"}}",
            .{ticket},
        );
        defer a.free(params);
        var opened = try okValue(d, &self.venom, "pane.popup", params);
        defer opened.deinit();
        const ok = opened.value.object.get("ok").?.object;
        // It is in no workspace or session.
        try expect(ok.get("session") == null and ok.get("workspace") == null);
        self.popup = try a.dupe(u8, ok.get("pane").?.string);
        try self.sync();
    }

    fn deinit(self: *Globals) void {
        a.free(self.popup);
        self.venom.deinit();
        for ([_]*proto.Connection{ &self.one_conn, &self.two_conn, &self.three_conn }) |c|
            c.deinit();
        for ([_]*Screen{ &self.one, &self.two, &self.three }) |c| c.deinit();
        self.d.destroy();
    }

    fn sync(self: *Globals) !void {
        for ([_]*Screen{ &self.one, &self.two, &self.three }) |c| try c.sync(self.d);
    }

    /// venom shows, hides (`show`) or flips the popup on `c` with a ticket
    /// `c` minted under `conn`.
    fn toggleOn(self: *Globals, c: *Screen, conn: *proto.Connection, show: ?bool) !void {
        const ticket = try screenTicket(c, self.d, conn);
        defer a.free(ticket);
        const params = try toggleParams(ticket, self.popup, show);
        defer a.free(params);
        try self.d.expectCode(&self.venom, "popup.toggle", params, "ok");
        try self.sync();
    }

    /// `popup.toggle` params naming the popup after `prefix`'s fields.
    fn toggleWith(self: *Globals, comptime prefix: []const u8, args: anytype) ![]u8 {
        const body = try std.fmt.allocPrint(a, prefix, args);
        defer a.free(body);
        return std.fmt.allocPrint(a, "{{{s}\"pane\":\"{s}\"}}", .{ body, self.popup });
    }
};

test "a global popup needs spawn on the server; opened with a screen's ticket it is in no workspace or session and shows on that screen only" {
    var f: Globals = undefined;
    try f.init();
    defer f.deinit();
    const d = f.d;
    var scoped = d.connection(
        try d.principal(
            &.{ .{ .right = .spawn, .scope = "session:s0" }, .{ .right = .read, .scope = "*" } },
            "scoped",
        ),
    );
    defer scoped.deinit();
    const bare = "{\"scope\":\"global\",\"argv\":[\"true\"]}";
    try d.expectCode(&scoped, "pane.popup", bare, "denied.spawn");
    const x = d.product.pane(f.popup).?;
    try expect(x.workspace == null and x.session() == null);
    try expectEqual(@as(usize, 2), d.product.sessions.items.len);
    try expectEqual(@as(usize, 2), d.product.liveSessions());
    try expectEqualStrings(f.popup, f.one.app.focus.?);
    try expect(f.one.app.pane(f.popup) != null);
    try expect(f.two.app.pane(f.popup) == null);
    try expect(f.three.app.pane(f.popup) == null);
    try expect(f.two.app.overlay(f.popup).?.global and !f.two.app.overlay(f.popup).?.shown);
    // A second global popup, hidden everywhere, makes no session either.
    try d.expectCode(&f.venom, "pane.popup", bare, "ok");
    try expectEqual(@as(usize, 2), d.product.sessions.items.len);
    // The session picker lists the two sessions, with no filter.
    dropRequests(&f.three);
    try f.three.app.run(.{ .local = .session_picker });
    try harness.answer(d, &f.three_conn, &f.three.app, .{ .keys_list = false });
    try expectEqual(@as(usize, 2), f.three.app.picker.?.items.items.len);
}

test "a screen on another session shows a global popup with a ticket of its own, used once; only global popups toggle" {
    var f: Globals = undefined;
    try f.init();
    defer f.deinit();
    const d = f.d;
    const ticket = try screenTicket(&f.three, d, &f.three_conn);
    defer a.free(ticket);
    const show = try toggleParams(ticket, f.popup, null);
    defer a.free(show);
    try d.expectCode(&f.venom, "popup.toggle", show, "ok");
    try d.expectCode(&f.venom, "popup.toggle", show, "denied.screen_ticket");
    try f.sync();
    try expectEqualStrings(f.popup, f.three.app.focus.?);
    try expect(f.three.app.visibleNow(f.popup));
    try expectEqualStrings(f.popup, f.one.app.focus.?);
    const t2 = try screenTicket(&f.two, d, &f.two_conn);
    defer a.free(t2);
    const tiled = try toggleParams(t2, "p0", true);
    defer a.free(tiled);
    try d.expectCode(&f.venom, "popup.toggle", tiled, "conflict.layer");
}

test "dismissing a global popup hides it on that screen only and gives the focus back; a screen moving to another session keeps it shown" {
    var f: Globals = undefined;
    try f.init();
    defer f.deinit();
    try f.toggleOn(&f.three, &f.three_conn, null);
    // Dismissing is no kill.
    const back = try a.dupe(u8, f.one.app.overlay(f.popup).?.back.?);
    defer a.free(back);
    try f.one.app.run(.{ .local = .dismiss_popup });
    for (f.one.app.requests.items) |r| try expect(!std.mem.eql(u8, r.verb, "pane.kill"));
    try expect(!f.one.app.overlay(f.popup).?.shown);
    try expect(!f.one.app.visibleNow(f.popup));
    try expectEqualStrings(back, f.one.app.focus.?);
    try expect(f.d.product.pane(f.popup) != null);
    try f.three.sync(f.d);
    try expect(f.three.app.overlay(f.popup).?.shown);
    // Screen three moves: what it showed is seeded into its next screen.
    const kept = try f.three.app.shownGlobals(a);
    defer {
        for (kept) |x| a.free(x);
        a.free(kept);
    }
    try expectEqual(@as(usize, 1), kept.len);
    try expectEqualStrings(f.popup, f.three.app.focusedGlobal().?);
    var moved = try Screen.init(100, 32);
    defer moved.deinit();
    try moved.app.seedGlobal(kept[0], true);
    try moved.sync(f.d);
    try expect(moved.app.overlay(f.popup).?.shown);
    try expectEqualStrings(f.popup, moved.app.focus.?);
}

test "popup.toggle shows or hides a global popup on the screen a ticket or screen id names, else on the caller's own; never both" {
    var f: Globals = undefined;
    try f.init();
    defer f.deinit();
    const d = f.d;
    try f.toggleOn(&f.three, &f.three_conn, true);
    try f.toggleOn(&f.three, &f.three_conn, false);
    try expect(!f.three.app.overlay(f.popup).?.shown);
    // screen names one screen (write on it); with a ticket too it is refused.
    const three = d.product.screens.of(&f.three_conn).?.id;
    for ([_]bool{ true, false }) |show| {
        const by_screen = try f.toggleWith("\"screen\":\"{s}\",\"show\":{},", .{ three, show });
        defer a.free(by_screen);
        try d.expectCode(&d.owner, "popup.toggle", by_screen, "ok");
        try f.three.sync(d);
        try expectEqual(show, f.three.app.overlay(f.popup).?.shown);
    }
    const both = try f.toggleWith("\"screen\":\"{s}\",\"ticket\":\"x\",", .{three});
    defer a.free(both);
    try d.expectCode(&d.owner, "popup.toggle", both, "invalid_params.screen");
    // With none of them, a screen's own call toggles on that screen only.
    // Screen two learns its id with a ticket of its own.
    a.free(try screenTicket(&f.two, d, &f.two_conn));
    for ([_]bool{ true, false }) |show| {
        const bare = try f.toggleWith("\"show\":{},", .{show});
        defer a.free(bare);
        try d.expectCode(&f.two_conn, "popup.toggle", bare, "ok");
        try f.sync();
        try expectEqual(show, f.two.app.overlay(f.popup).?.shown);
        try expect(!f.three.app.overlay(f.popup).?.shown);
    }
}

test "popup.toggle from_pane flips a global popup on every screen viewing that pane" {
    var f: Globals = undefined;
    try f.init();
    defer f.deinit();
    const d = f.d;
    try f.one.app.run(.{ .local = .dismiss_popup });
    const from_p0 = try f.toggleWith("\"from_pane\":\"p0\",", .{});
    defer a.free(from_p0);
    try d.expectCode(&f.venom, "popup.toggle", from_p0, "not_found.viewer");
    // Screen one views p0 through a real stream; two and three don't.
    const stream = @import("../stream/root.zig").stream;
    try f.one_conn.caps.append(a, stream_capability);
    defer d.server.closed(&f.one_conn);
    try d.server.message(
        &f.one_conn,
        .{
            .frame = .{
                .kind = stream.Kind.attach,
                .stream = 1,
                .payload = "{\"pane\":\"p0\",\"mode\":\"emulate\",\"formats\":[\"vt\"]," ++
                    "\"size\":{\"cols\":80,\"rows\":24}}",
            },
        },
    );
    var flipped = try okValue(d, &f.venom, "popup.toggle", from_p0);
    defer flipped.deinit();
    const viewers = flipped.value.object.get("ok").?.object.get("screens").?.array.items;
    try expectEqual(@as(usize, 1), viewers.len);
    try expectEqualStrings(d.product.screens.of(&f.one_conn).?.id, viewers[0].string);
    try f.sync();
    try expect(f.one.app.overlay(f.popup).?.shown);
    try expect(!f.two.app.overlay(f.popup).?.shown);
    try expect(!f.three.app.overlay(f.popup).?.shown);
}

test "an exited kept global popup relaunches as a global popup" {
    var f: Globals = undefined;
    try f.init();
    defer f.deinit();
    const d = f.d;
    const params = "{\"scope\":\"global\",\"argv\":[\"true\"],\"on_exit\":\"keep\"}";
    var opened = try okValue(d, &f.venom, "pane.popup", params);
    const done = try a.dupe(u8, opened.value.object.get("ok").?.object.get("pane").?.string);
    opened.deinit();
    defer a.free(done);
    const deadline = monotonicMs() + 5000;
    while (d.product.pane(done).?.pane.status == null and monotonicMs() < deadline) {
        try d.product.supervise();
        try d.server.pump(monotonicMs());
        try d.product.tick();
    }
    const rp = try std.fmt.allocPrint(a, "{{\"pane\":\"{s}\",\"argv\":[\"true\"]}}", .{done});
    defer a.free(rp);
    var again = try okValue(d, &f.venom, "pane.relaunch", rp);
    defer again.deinit();
    const fresh = d.product.pane(again.value.object.get("ok").?.object.get("pane").?.string).?;
    try expectEqual(float_geometry.Layer.popup, fresh.layer);
    try expect(fresh.float.?.global);
    try expect(fresh.workspace == null and fresh.session() == null);
}

/// s0's left drawer, 30 columns wide, set by the owner; returns its pane id
/// (caller frees).
fn setLeftDrawer(d: *Daemon) ![]u8 {
    var set = try okValue(
        d,
        &d.owner,
        "drawer.set",
        "{\"session\":\"s0\",\"slot\":\"left\",\"width\":\"30\",\"argv\":[\"sleep\",\"30\"]}",
    );
    defer set.deinit();
    return a.dupe(u8, set.value.object.get("ok").?.object.get("pane").?.string);
}

test "drawer.set gives a session a drawer in no workspace; clear frees the slot and kills it, and a removed session's drawer goes" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try d.expectCode(
        &d.owner,
        "drawer.toggle",
        "{\"session\":\"s0\",\"slot\":\"left\",\"from_pane\":\"p0\"}",
        "not_found.drawer",
    );

    var set = try okValue(
        d,
        &d.owner,
        "drawer.set",
        "{\"session\":\"s0\",\"slot\":\"left\",\"width\":\"30\",\"argv\":[\"sleep\",\"30\"]}",
    );

    const drawer = try a.dupe(u8, set.value.object.get("ok").?.object.get("pane").?.string);
    // The reply names the drawer's session; the pane is in no workspace.
    try expectEqualStrings("s0", set.value.object.get("ok").?.object.get("session").?.string);
    try expect(set.value.object.get("ok").?.object.get("workspace") == null);
    set.deinit();
    defer a.free(drawer);
    const x = d.product.pane(drawer).?;
    try expectEqual(float_geometry.Layer.drawer, x.layer);
    try expect(x.workspace == null and x.session() == d.product.session("s0").?);
    try expectEqualStrings("s0", x.float.?.drawer.?.session.id);
    // pane.list and pane.get name the slot the drawer fills.
    for ([_][]const u8{ "pane.list", "pane.get" }) |verb| {
        const args = try std.fmt.allocPrint(a, "{{\"pane\":\"{s}\"}}", .{drawer});
        defer a.free(args);
        var got = try okValue(d, &d.owner, verb, if (std.mem.eql(u8, verb, "pane.get")) args else "{}");
        defer got.deinit();
        const ok = got.value.object.get("ok").?.object;
        const item = if (ok.get("panes")) |ps| blk: {
            for (ps.array.items) |it| {
                if (std.mem.eql(u8, it.object.get("pane").?.string, drawer)) break :blk it.object;
            }
            return error.TestUnexpectedResult;
        } else ok;
        try expectEqualStrings("left", item.get("slot").?.string);
    }
    var tiles = try okValue(d, &d.owner, "pane.list", "{}");
    defer tiles.deinit();
    for (tiles.value.object.get("ok").?.object.get("panes").?.array.items) |it| {
        if (!std.mem.eql(u8, it.object.get("pane").?.string, drawer))
            try expect(it.object.get("slot") == null);
    }
    // Cleared, the slot is free at once and the pane is killed.
    try d.expectCode(&d.owner, "drawer.clear", "{\"session\":\"s0\",\"slot\":\"left\"}", "ok");
    try expect(x.float.?.orphaned);
    try d.expectCode(
        &d.owner,
        "drawer.clear",
        "{\"session\":\"s0\",\"slot\":\"left\"}",
        "not_found.drawer",
    );

    // A removed session's drawer goes with it.
    var bare = try okValue(d, &d.owner, "session.create", "{\"name\":\"bare\"}");
    defer bare.deinit();
    const sid = bare.value.object.get("ok").?.object.get("session").?.string;
    const set2 = try std.fmt.allocPrint(
        a,
        "{{\"session\":\"{s}\",\"slot\":\"right\",\"argv\":[\"sleep\",\"30\"]}}",
        .{sid},
    );

    defer a.free(set2);
    var other = try okValue(d, &d.owner, "drawer.set", set2);
    const second = d.product.pane(other.value.object.get("ok").?.object.get("pane").?.string).?;
    other.deinit();
    const remove = try std.fmt.allocPrint(a, "{{\"session\":\"{s}\"}}", .{sid});
    defer a.free(remove);
    try d.ok(&d.owner, "session.remove", remove);
    try floats.tick(&d.product);
    try expect(second.float.?.orphaned);
}

test "focus left opens a session drawer; at 100+ columns it pushes the panes, its gutter in the signal while it has focus" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const wide = &scene.screen;
    // The default gaps: 1 row by 2 columns.
    wide.app.gaps = .{};
    const drawer = try setLeftDrawer(d);
    defer a.free(drawer);
    try wide.sync(d);
    // Closed on every screen until one opens it.
    try expect(!wide.app.visibleNow(drawer));
    const before = wide.app.pane("p0").?.rect;
    // Focus left from the leftmost pane opens and focuses it; at 120
    // columns it pushes the tiled area aside.
    try expectEqualStrings("p0", wide.app.focus.?);

    try wide.app.run(.{ .local = .focus_left });
    try expectEqualStrings(drawer, wide.app.focus.?);
    try expect(wide.app.visibleNow(drawer));
    // The drawer keeps its 30 columns, its edge line counted: 29 inside. It
    // is docked at the screen edge, below the outer gap's row, and the
    // tiles' frame is one inner gap (2 columns) from its edge line.
    try expectEqual(before.x + 30, wide.app.pane("p0").?.rect.x);
    try expectEqual(@as(u16, 29), wide.app.pane(drawer).?.rect.width);
    const o = wide.app.sessionDrawer(.left).?;
    try expectEqual(@as(u16, 0), o.outer.x);
    try expectEqual(@as(u16, 30), o.outer.width);
    try expectEqual(before.y - 1, o.outer.y);
    try expectEqual(@as(u16, 32 - 1 - 1), o.outer.height);
    // Its edge line is heavy and in the signal while it has focus, a
    // hairline in `border` otherwise; its name and slot are in the header strip.
    const edge_x = wide.app.drawerGutter(o).?;
    const edge_y = wide.app.pane(drawer).?.rect.y;
    {
        var shot = try Shot.init(wide);
        defer shot.deinit();
        try expectEqualStrings("┃", shot.cell(edge_x, edge_y).text);
        try expectEqual(wide.app.chrome.focusedBorder().fg, shot.cell(edge_x, edge_y).style.fg);
        var buf: [128]u8 = undefined;
        const strip = shot.row(&buf, 0, edge_y - 1, 30);
        try expect(std.mem.startsWith(u8, strip, " ◧ "));
        try expect(std.mem.indexOf(u8, strip, " sleep ") != null);
        try expect(std.mem.endsWith(u8, strip, " left drawer ┃"));
        // No frame sides: the pane reaches the screen edge.
        try expectEqual(@as(u16, 0), wide.app.pane(drawer).?.rect.x);
        // The gap between the edge line and the tiles' frame is the terminal's ground.
        try expectEqualStrings(" ", shot.cell(edge_x + 1, edge_y).text);
    }

    try wide.app.run(.{ .local = .focus_right });
    try expectEqualStrings("p0", wide.app.focus.?);
    try expect(wide.app.visibleNow(drawer));
    {
        var shot = try Shot.init(wide);
        defer shot.deinit();
        try expectEqualStrings("│", shot.cell(edge_x, edge_y).text);
        try expectEqual(wide.app.chrome.inactiveBorder().fg, shot.cell(edge_x, edge_y).style.fg);
    }
}

test "with no inner gap the tiles' frame touches a pushing drawer's edge line, whose strip is level with their top frame line" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const wide = &scene.screen;
    const drawer = try setLeftDrawer(d);
    defer a.free(drawer);
    try wide.sync(d);
    try wide.app.run(.{ .local = .focus_left });
    const o = wide.app.sessionDrawer(.left).?;
    const tile = wide.app.pane("p0").?.rect;
    // The frame's left line is the cell after the edge line.
    try expectEqual(o.outer.x + o.outer.width, tile.x - 1);
    try expectEqual(o.outer.y, tile.y - 1);
    var shot = try Shot.init(wide);
    defer shot.deinit();
    const line_x = wide.app.drawerGutter(o).?;
    try expectEqual(o.outer.x + o.outer.width - 1, line_x);
    try expect(!std.mem.eql(u8, " ", shot.cell(line_x, o.outer.y).text));
}

fn setRightDrawer(d: *Daemon) ![]u8 {
    var set = try okValue(
        d,
        &d.owner,
        "drawer.set",
        "{\"session\":\"s0\",\"slot\":\"right\",\"width\":\"30\",\"argv\":[\"sleep\",\"30\"]}",
    );
    defer set.deinit();
    return a.dupe(u8, set.value.object.get("ok").?.object.get("pane").?.string);
}

fn setPercentDrawer(d: *Daemon, slot: []const u8) !void {
    const params = try std.fmt.allocPrint(
        a,
        "{{\"session\":\"s0\",\"slot\":\"{s}\",\"width\":\"30%\",\"argv\":[\"sleep\",\"30\"]}}",
        .{slot},
    );
    defer a.free(params);
    try d.ok(&d.owner, "drawer.set", params);
}

/// Opens the session's drawer in `slot` on `c`'s screen and places it.
fn openDrawer(c: *harness.Screen, slot: @import("../core/float_geometry.zig").Slot) !void {
    try c.app.showGlobal(c.app.sessionDrawer(slot).?, true);
    try c.app.place();
}

test "a second drawer that would leave a tile under 40 columns is drawn over the panes; the one opened earlier pushes" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 157, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    c.app.gaps = .{};
    try setPercentDrawer(d, "left");
    try setPercentDrawer(d, "right");
    try c.sync(d);
    const p0 = "p0";
    const lone = c.app.pane(p0).?.rect;

    // The left drawer alone pushes: 47 columns at 30%.
    try openDrawer(c, .left);
    const left_only = c.app.pane(p0).?.rect;
    try expect(c.app.pushing(c.app.sessionDrawer(.left).?));
    try expect(left_only.x > lone.x);
    var widest_right: u16 = 0;
    for (c.app.panes.items) |p| {
        if (c.app.overlay(p.stream.pane) != null) continue;
        widest_right = @max(widest_right, p.rect.x + p.rect.width);
    }

    // Opening the right one would leave the tiles 26 and 27 wide: it
    // overlays them, and nothing is resized.
    try openDrawer(c, .right);
    try expect(c.app.pushing(c.app.sessionDrawer(.left).?));
    try expect(!c.app.pushing(c.app.sessionDrawer(.right).?));
    try expectEqual(left_only, c.app.pane(p0).?.rect);
    const over = c.app.sessionDrawer(.right).?;
    try expectEqual(@as(u16, 157), over.outer.x + over.outer.width);

    // Closing the left one makes the right one, alone now, push.
    try c.app.showGlobal(c.app.sessionDrawer(.left).?, false);
    try c.app.place();
    try expect(c.app.pushing(c.app.sessionDrawer(.right).?));
    for (c.app.panes.items) |p| {
        if (c.app.overlay(p.stream.pane) != null) continue;
        try expect(p.rect.x + p.rect.width < over.outer.x);
    }

    // Opened in the other order, the right one is earlier and pushes.
    try c.app.showGlobal(c.app.sessionDrawer(.right).?, false);
    try c.app.place();
    try openDrawer(c, .right);
    try openDrawer(c, .left);
    try expect(c.app.pushing(c.app.sessionDrawer(.right).?));
    try expect(!c.app.pushing(c.app.sessionDrawer(.left).?));

    // Under 100 columns neither pushes; widening decides again.
    try c.app.resize(99, 32);
    try expect(!c.app.pushing(c.app.sessionDrawer(.right).?));
    try c.app.resize(157, 32);
    try expect(c.app.pushing(c.app.sessionDrawer(.right).?));
    try expect(!c.app.pushing(c.app.sessionDrawer(.left).?));
}

test "two drawers both push while every tile keeps 40 columns" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 240, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    c.app.gaps = .{};
    try setPercentDrawer(d, "left");
    try setPercentDrawer(d, "right");
    try c.sync(d);
    try openDrawer(c, .left);
    try openDrawer(c, .right);
    try expect(c.app.pushing(c.app.sessionDrawer(.left).?));
    try expect(c.app.pushing(c.app.sessionDrawer(.right).?));
    for (c.app.panes.items) |p| {
        if (c.app.overlay(p.stream.pane) != null) continue;
        try expect(p.rect.width >= 40);
    }
}

test "a pushing right drawer sits inside the outer gap, one inner gap from the tiles, and resizes by its inner line" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const wide = &scene.screen;
    wide.app.gaps = .{};
    const drawer = try setRightDrawer(d);
    defer a.free(drawer);
    try wide.sync(d);
    // Right past the last tile reaches the drawer.
    for (0..8) |_| if (!std.mem.eql(u8, drawer, wide.app.focus.?)) try wide.app.run(.{ .local = .focus_right });
    try expectEqualStrings(drawer, wide.app.focus.?);
    const o = wide.app.sessionDrawer(.right).?;
    // 120 columns less its 30: flush against the screen edge.
    try expectEqual(@as(u16, 90), o.outer.x);
    try expectEqual(@as(u16, 30), o.outer.width);
    // The tile's right frame line, then the 2 columns of inner gap and the edge line.
    var right_edge: u16 = 0;
    for (wide.app.panes.items) |p| {
        if (std.mem.eql(u8, p.stream.pane, drawer)) continue;
        right_edge = @max(right_edge, p.rect.x + p.rect.width);
    }
    try expectEqual(o.outer.x - 3, right_edge);
    try expectEqual(@as(u16, 29), wide.app.pane(drawer).?.rect.width);
    try expectEqual(@as(u16, 91), wide.app.pane(drawer).?.rect.x);
    {
        var shot = try Shot.init(wide);
        defer shot.deinit();
        var buf: [128]u8 = undefined;
        const top = shot.row(&buf, o.outer.x, o.outer.y, 30);
        try expect(std.mem.startsWith(u8, top, "┃ ◨ "));
        try expect(std.mem.endsWith(u8, top, " right drawer "));
        try expectEqualStrings("┃", shot.cell(o.outer.x, o.outer.y + 2).text);
    }
    // Dragging its edge line (column 90) to column 80 makes it 40 wide.
    _ = try wide.app.feedInput("\x1b[<0;91;5M\x1b[<32;85;5M\x1b[<32;81;5M\x1b[<0;81;5m");
    try expectEqual(@as(u16, 39), wide.app.pane(drawer).?.rect.width);
    try wide.flush(d, &scene.conn);
    try expectEqualStrings("40", d.product.pane(drawer).?.float.?.explicit.width.?);
}

test "a drawer's strip is on the status line's ground, its edge line on bg and its inside on bg_pane" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const wide = &scene.screen;
    wide.app.chrome = chrome_theme.chrome(.trve, .truecolor);
    const drawer = try setLeftDrawer(d);
    defer a.free(drawer);
    try wide.sync(d);
    try wide.app.run(.{ .local = .focus_left });
    const o = wide.app.sessionDrawer(.left).?;
    const inside = wide.app.pane(drawer).?.rect;
    const bg = term.Color{ .rgb = term.theme.trve.roles.bg.rgb };
    const bar = wide.app.chrome.statusBar().bg;
    var shot = try Shot.init(wide);
    defer shot.deinit();
    try expectEqual(bg, shot.cell(wide.app.drawerGutter(o).?, inside.y).style.bg);
    // The strip, its edge line cell and its text, are on the bar's ground.
    try expectEqual(bar, shot.cell(o.outer.x, o.outer.y).style.bg);
    try expectEqual(bar, shot.cell(o.outer.x + 4, o.outer.y).style.bg);
    try expectEqual(bar, shot.cell(wide.app.drawerGutter(o).?, o.outer.y).style.bg);
    try expectEqual(term.Color.default, shot.cell(inside.x, inside.y).style.bg);
    try expectEqual(
        term.Color{ .rgb = term.theme.trve.roles.pane().rgb },
        shot.surface.defaults.bg,
    );
    // The same for a drawer drawn over the panes.
    try wide.app.resize(80, 24);
    try wide.app.place();
    var narrow = try Shot.init(wide);
    defer narrow.deinit();
    const at = wide.app.pane(drawer).?.rect;
    try expectEqual(bg, narrow.cell(wide.app.drawerGutter(wide.app.sessionDrawer(.left).?).?, at.y).style.bg);
    try expectEqual(bar, narrow.cell(0, at.y - 1).style.bg);
    try expectEqual(term.Color.default, narrow.cell(at.x, at.y).style.bg);
}

test "an unfocused drawer that needs you says so in warn, edge line and label" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const wide = &scene.screen;
    wide.app.gaps = .{};
    wide.app.chrome = chrome_theme.chrome(.trve, .truecolor);
    const drawer = try setLeftDrawer(d);
    defer a.free(drawer);
    try wide.sync(d);
    try wide.app.run(.{ .local = .focus_left });
    try wide.app.run(.{ .local = .focus_right });
    try expectEqualStrings("p0", wide.app.focus.?);
    const params = try std.fmt.allocPrint(a, "{{\"pane\":\"{s}\",\"level\":\"warn\"}}", .{drawer});
    defer a.free(params);
    try d.ok(&d.owner, "pane.attention", params);
    try wide.sync(d);
    const o = wide.app.sessionDrawer(.left).?;
    const warn = wide.app.chrome.text(wide.app.chrome.theme.roles.warn).fg;
    var shot = try Shot.init(wide);
    defer shot.deinit();
    var buf: [128]u8 = undefined;
    const top = shot.row(&buf, o.outer.x, o.outer.y, o.outer.width);
    try expect(std.mem.endsWith(u8, top, " needs you │"));
    try expect(std.mem.indexOf(u8, top, "left drawer") == null);
    // The label ends one cell before the edge line; the line is a hairline in warn.
    const label_x = o.outer.x + o.outer.width - 1 - 1 - 9;
    try expectEqualStrings("n", shot.cell(label_x, o.outer.y).text);
    try expectEqual(warn, shot.cell(label_x, o.outer.y).style.fg);
    const line_x = wide.app.drawerGutter(o).?;
    try expectEqualStrings("│", shot.cell(line_x, o.outer.y + 2).text);
    try expectEqual(warn, shot.cell(line_x, o.outer.y + 2).style.fg);
}

test "a right drawer over the panes is docked at the right edge with the moat on its inner side, and a focused one that needs you keeps its signal edge" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 80, .rows = 24 } });
    defer scene.deinit();
    const d = scene.d;
    const narrow = &scene.screen;
    const drawer = try setRightDrawer(d);
    defer a.free(drawer);
    try narrow.sync(d);
    for (0..8) |_| if (!std.mem.eql(u8, drawer, narrow.app.focus.?)) try narrow.app.run(.{ .local = .focus_right });
    try expectEqualStrings(drawer, narrow.app.focus.?);
    const params = try std.fmt.allocPrint(a, "{{\"pane\":\"{s}\",\"level\":\"warn\"}}", .{drawer});
    defer a.free(params);
    try d.ok(&d.owner, "pane.attention", params);
    try narrow.sync(d);
    const o = narrow.app.sessionDrawer(.right).?;
    try expectEqual(@as(u16, 50), o.outer.x);
    try expectEqual(@as(u16, 30), o.outer.width);
    var shot = try Shot.init(narrow);
    defer shot.deinit();
    const y = narrow.app.pane(drawer).?.rect.y;
    // The edge line is on the inner side, heavy in the signal though the drawer needs you.
    try expectEqualStrings("┃", shot.cell(50, y).text);
    try expectEqual(narrow.app.chrome.focusedBorder().fg, shot.cell(50, y).style.fg);
    // Two columns of moat before it, and the pane reaches the screen edge.
    try expectEqualStrings(" ", shot.cell(49, y).text);
    try expectEqualStrings(" ", shot.cell(48, y).text);
    try expectEqual(@as(u16, 51), narrow.app.pane(drawer).?.rect.x);
    try expectEqual(@as(u16, 29), narrow.app.pane(drawer).?.rect.width);
    var buf: [128]u8 = undefined;
    try expect(std.mem.indexOf(u8, shot.row(&buf, 50, y - 1, 30), "needs you") != null);
}

test "a pushing drawer keeps its pane size while the key line shows, and its panel ends above the line" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const wide = &scene.screen;
    const drawer = try setLeftDrawer(d);
    defer a.free(drawer);
    try wide.sync(d);
    try wide.app.run(.{ .local = .focus_left });
    const before = wide.app.pane(drawer).?.rect;
    try expect(wide.app.keyLineRow() == null);
    _ = try wide.app.feedInput("\x02Q");
    const key = wide.app.keyLineRow().?;
    try expectEqual(before, wide.app.pane(drawer).?.rect);
    var shot = try Shot.init(wide);
    defer shot.deinit();
    const o = wide.app.sessionDrawer(.left).?;
    const edge_x = wide.app.drawerGutter(o).?;
    try expectEqualStrings("┃", shot.cell(edge_x, key - 1).text);
    try expect(!std.mem.eql(u8, "┃", shot.cell(edge_x, key).text));
}

test "a drawer over the panes ends above the key line" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 80, .rows = 24 } });
    defer scene.deinit();
    const d = scene.d;
    const narrow = &scene.screen;
    const drawer = try setLeftDrawer(d);
    defer a.free(drawer);
    try narrow.sync(d);
    try narrow.app.run(.{ .local = .focus_left });
    try expectEqualStrings(drawer, narrow.app.focus.?);
    // Locking shows the key line over the bottom row.
    _ = try narrow.app.feedInput("\x02Q");
    const key = narrow.app.keyLineRow().?;
    var shot = try Shot.init(narrow);
    defer shot.deinit();
    const o = narrow.app.sessionDrawer(.left).?;
    const inner = narrow.app.pane(drawer).?.rect;
    // The panel ends above the key line, its edge line on its last row.
    try expect(o.outer.y + o.outer.height <= key);
    try expectEqual(o.outer.y + o.outer.height, inner.y + inner.height);
    const edge_x = narrow.app.drawerGutter(o).?;
    try expectEqualStrings("┃", shot.cell(edge_x, o.outer.y + o.outer.height - 1).text);
    try expect(!std.mem.eql(u8, "┃", shot.cell(edge_x, o.outer.y + o.outer.height).text));
}

test "a drawer's marker leads the top line, dim while closed, and a click on it opens the drawer" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const wide = &scene.screen;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    // An empty slot has no marker.
    try expect(try drawerItem(&wide.app, arena.allocator()) == null);

    const drawer = try setLeftDrawer(d);
    defer a.free(drawer);
    try wide.sync(d);
    const closed = (try drawerItem(&wide.app, arena.allocator())).?;
    try expectEqualStrings(" ◧ sleep ", closed.text);
    try expectEqual(@as(u16, 0), closed.x);
    try expect(!wide.app.visibleNow(drawer));

    var seq: [32]u8 = undefined;
    _ = try wide.app.feedInput(
        try std.fmt.bufPrint(&seq, "\x1b[<0;{d};1M\x1b[<0;{d};1m", .{ closed.x + 2, closed.x + 2 }),
    );
    try harness.answer(d, &scene.conn, &wide.app, .{ .keys_list = false });
    try wide.sync(d);
    try expect(wide.app.visibleNow(drawer));
    try expectEqualStrings(drawer, wide.app.focus.?);
}

/// The left drawer's marker as the top line places it, or null.
fn drawerItem(app: *screen_mod.app.App, arena: std.mem.Allocator) !?term_chrome.status.Placed {
    const items = try app.statusItems(arena);
    for (try screen_mod.status_tray.layout(arena, items, app.cols)) |pl|
        if (std.mem.eql(u8, pl.id, screen_mod.top_line.drawer_left_id)) return pl;
    return null;
}

test "floats.drawers sets a new drawer's width per side; drawer.resize changes it on every screen" {
    var screens = try harness.TwoScreens.init(.{
        .one = .{ .cols = 120, .rows = 32 },
        .two = .{ .cols = 80, .rows = 24 },
    });
    defer screens.deinit();
    const d = screens.d;
    floats.configure(&d.product, .{ .drawers = .{ .left_width = "40%" } });
    var set = try okValue(
        d,
        &d.owner,
        "drawer.set",
        "{\"session\":\"s0\",\"slot\":\"left\",\"argv\":[\"sleep\",\"30\"]}",
    );
    const drawer = try a.dupe(u8, set.value.object.get("ok").?.object.get("pane").?.string);
    set.deinit();
    defer a.free(drawer);
    try expectEqualStrings("40%", d.product.pane(drawer).?.float.?.explicit.width.?);

    try d.expectCode(
        &d.owner,
        "drawer.resize",
        "{\"session\":\"s0\",\"slot\":\"left\",\"width\":\"wide\"}",
        "invalid_params.geometry",
    );
    try d.expectCode(
        &d.owner,
        "drawer.resize",
        "{\"session\":\"s0\",\"slot\":\"right\",\"width\":\"50%\"}",
        "not_found.drawer",
    );
    try d.ok(&d.owner, "drawer.resize", "{\"session\":\"s0\",\"slot\":\"left\",\"width\":\"50%\"}");
    try screens.sync();
    // Half of each screen, the edge line counted: 60 columns pushing, 40
    // over the panes; 1 fewer inside.
    try screens.one.app.run(.{ .local = .focus_left });
    try screens.two.app.run(.{ .local = .focus_left });
    try expectEqual(@as(u16, 59), screens.one.app.pane(drawer).?.rect.width);
    try expectEqual(@as(u16, 39), screens.two.app.pane(drawer).?.rect.width);
}

test "resize keys grow a focused drawer toward the panes, a gutter drag sets its width, in its own unit" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const wide = &scene.screen;
    // The default gaps: 1 row by 2 columns.
    wide.app.gaps = .{};
    const drawer = try setLeftDrawer(d);
    defer a.free(drawer);
    try wide.sync(d);
    try wide.app.run(.{ .local = .focus_left });
    try expectEqual(@as(u16, 29), wide.app.pane(drawer).?.rect.width);

    // l grows the left drawer, h shrinks it; up and down leave it.
    try wide.app.run(.{ .verb = .resize_right });
    try wide.app.run(.{ .verb = .resize_right });
    try wide.app.run(.{ .verb = .resize_left });
    try wide.app.run(.{ .verb = .resize_down });
    try expectEqual(@as(u16, 30), wide.app.pane(drawer).?.rect.width);
    try wide.flush(d, &scene.conn);
    try expectEqualStrings("31", d.product.pane(drawer).?.float.?.explicit.width.?);

    // The edge line is column 30 (the drawer starts at column 0 and is 31
    // wide): dragged to column 46, the drawer is 47 wide, 46 inside.
    _ = try wide.app.feedInput("\x1b[<0;31;5M\x1b[<32;40;5M\x1b[<32;47;5M\x1b[<0;47;5m");
    try expectEqual(@as(u16, 46), wide.app.pane(drawer).?.rect.width);
    try wide.flush(d, &scene.conn);
    try expectEqualStrings("47", d.product.pane(drawer).?.float.?.explicit.width.?);
    try expect(wide.app.drawer_drag == null);
}

test "below 100 columns a session drawer is drawn over the panes, esc closes it on that screen only, and drawer.focus opens it on a ticket's screen" {
    var screens = try harness.TwoScreens.init(.{
        .one = .{ .cols = 120, .rows = 32 },
        .two = .{ .cols = 80, .rows = 24 },
    });
    defer screens.deinit();
    const d = screens.d;
    const wide = &screens.one;
    const narrow = &screens.two;
    const narrow_conn = &screens.two_conn;
    const drawer = try setLeftDrawer(d);
    defer a.free(drawer);
    try screens.sync();
    try wide.app.run(.{ .local = .focus_left });
    // At 80 columns it is drawn over the panes, which keep their size,
    // and esc closes it there only.
    const under = narrow.app.pane("p0").?.rect;

    try narrow.app.run(.{ .local = .focus_left });
    try expectEqualStrings(drawer, narrow.app.focus.?);
    try expectEqual(under, narrow.app.pane("p0").?.rect);
    // A panel docked at the edge, 30 wide with its edge line, which is the
    // heavy one in the signal, with the moat beyond it.
    try expectEqual(@as(u16, 29), narrow.app.pane(drawer).?.rect.width);
    {
        const y = narrow.app.pane(drawer).?.rect.y;
        var shot = try Shot.init(narrow);
        defer shot.deinit();
        try expectEqualStrings("┃", shot.cell(29, y).text);
        try expectEqual(narrow.app.chrome.focusedBorder().fg, shot.cell(29, y).style.fg);
        try expectEqualStrings(" ", shot.cell(30, y).text);
        try expectEqualStrings(" ", shot.cell(31, y).text);
    }

    // In normal mode too: esc closes the drawer instead of entering insert.
    narrow.app.setKeyMode(.normal);
    try narrow.app.flushEscape();
    try expect(!narrow.app.visibleNow(drawer));
    try expectEqual(.normal, narrow.app.keyMode());
    try expectEqualStrings("p0", narrow.app.focus.?);
    try expect(wide.app.visibleNow(drawer));
    // drawer.focus opens it on the ticket's screen.
    const t = try screenTicket(narrow, d, narrow_conn);
    defer a.free(t);
    const focus = try std.fmt.allocPrint(
        a,
        "{{\"session\":\"s0\",\"slot\":\"left\",\"ticket\":\"{s}\"}}",
        .{t},
    );

    defer a.free(focus);
    try d.expectCode(&d.owner, "drawer.focus", focus, "ok");
    try narrow.sync(d);
    try expectEqualStrings(drawer, narrow.app.focus.?);
}

test "a drawer's min_width and max_width clamp its percent width, pushing and drawn over the panes" {
    try expectEqual(@as(u16, 64), float_geometry.drawerCols(80, 44, 64, 200));
    try expectEqual(@as(u16, 44), float_geometry.drawerCols(32, 44, 64, 200));
    try expectEqual(@as(u16, 50), float_geometry.drawerCols(50, 44, 64, 200));
    try expectEqual(@as(u16, 30), float_geometry.drawerCols(32, 44, 64, 30));
    try expectEqual(@as(u16, 32), float_geometry.drawerCols(32, null, null, 200));
    var screens = try harness.TwoScreens.init(.{
        .one = .{ .cols = 200, .rows = 32 },
        .two = .{ .cols = 80, .rows = 24 },
        .sync = false,
    });
    defer screens.deinit();
    const d = screens.d;
    const wide = &screens.one;
    const narrow = &screens.two;
    try d.expectCode(
        &d.owner,
        "drawer.set",
        "{\"session\":\"s0\",\"slot\":\"left\",\"width\":\"40%\",\"min_width\":65," ++
            "\"max_width\":64,\"argv\":[\"sleep\",\"30\"]}",
        "invalid_params.geometry",
    );

    var set = try okValue(
        d,
        &d.owner,
        "drawer.set",
        "{\"session\":\"s0\",\"slot\":\"left\",\"width\":\"40%\",\"min_width\":44," ++
            "\"max_width\":64,\"argv\":[\"sleep\",\"30\"]}",
    );

    const drawer = try a.dupe(u8, set.value.object.get("ok").?.object.get("pane").?.string);
    set.deinit();
    defer a.free(drawer);
    try expectEqual(@as(?u16, 44), d.product.pane(drawer).?.float.?.drawer.?.min_width);
    try wide.sync(d);
    try narrow.sync(d);
    // 40% of 200 is 80: held to 64 while pushing.
    try wide.app.run(.{ .local = .focus_left });
    try expectEqual(@as(u16, 63), wide.app.pane(drawer).?.rect.width);
    // 40% of 80 is 32: raised to 44 over the panes; 43 beside the edge line.
    try narrow.app.run(.{ .local = .focus_left });
    try expectEqual(@as(u16, 43), narrow.app.pane(drawer).?.rect.width);
}

/// The `pane` and `principal` of a spawn result, as an owned pane ID and an ID.
const Spawned = struct { pane: []u8, principal: g.Id };

fn spawned(d: *Daemon, conn: *proto.Connection, verb: []const u8, params: []const u8) !Spawned {
    var r = try okValue(d, conn, verb, params);
    defer r.deinit();
    const ok = r.value.object.get("ok").?.object;
    return .{
        .pane = try a.dupe(u8, ok.get("pane").?.string),
        .principal = g.parseId(ok.get("principal").?.string).?,
    };
}

/// How many of the screen's queued requests are `verb`.
fn queued(c: *Screen, verb: []const u8) usize {
    var n: usize = 0;
    for (c.app.requests.items) |r| {
        if (std.mem.eql(u8, r.verb, verb)) n += 1;
    }
    return n;
}

test "a drawer key starts the screen's shell in an empty slot, focused; pressed again it closes it, and a drawer already set is toggled, not replaced" {
    var scene = try harness.Scene.initWith(.{ .size = .{ .cols = 120, .rows = 32 } });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const conn = &scene.conn;
    try d.registry.setPolicy(.{ .isolation = true });
    try expectEqualStrings("p0", c.app.focus.?);

    // An empty slot: one shell however often the key is pressed before
    // it shows, opened and focused on this screen.
    try c.app.run(.{ .local = .toggle_left_drawer });
    try c.app.run(.{ .local = .toggle_left_drawer });
    try expectEqual(@as(usize, 1), queued(c, "screen.ticket"));
    try harness.answer(d, conn, &c.app, .{ .keys_list = false });
    try c.sync(d);
    const left = try a.dupe(u8, c.app.sessionDrawer(.left).?.pane);
    defer a.free(left);
    try expectEqualStrings("sh", d.product.pane(left).?.argv0.?);
    try expectEqualStrings(left, c.app.focus.?);
    try expect(c.app.visibleNow(left));

    // Again: closed here, the focus back where it was; then open again.
    for ([_]bool{ false, true }) |open| {
        try c.app.run(.{ .local = .toggle_left_drawer });
        try expectEqual(@as(usize, 0), queued(c, "drawer.set"));
        try harness.answer(d, conn, &c.app, .{ .keys_list = false });
        try c.sync(d);
        try expectEqual(open, c.app.visibleNow(left));
        try expectEqualStrings(if (open) left else "p0", c.app.focus.?);
    }

    // A drawer someone else set is only toggled.
    var set = try okValue(
        d,
        &d.owner,
        "drawer.set",
        "{\"session\":\"s0\",\"slot\":\"right\",\"argv\":[\"sleep\",\"30\"]}",
    );
    defer set.deinit();
    const right = set.value.object.get("ok").?.object.get("pane").?.string;
    try c.sync(d);
    for ([_]bool{ true, false }) |open| {
        try c.app.run(.{ .local = .toggle_right_drawer });
        try expectEqual(@as(usize, 0), queued(c, "drawer.set"));
        try harness.answer(d, conn, &c.app, .{ .keys_list = false });
        try c.sync(d);
        try expectEqualStrings(right, c.app.sessionDrawer(.right).?.pane);
        try expectEqual(open, c.app.visibleNow(right));
        try expectEqualStrings(if (open) right else left, c.app.focus.?);
    }
}

fn captureParams(pane: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"pane\":\"{s}\"}}", .{pane});
}

/// `{"ticket":…,<rest>}` with a ticket minted by the scene's screen. Owned.
fn ticketParams(s: *harness.Scene, rest: []const u8) ![]u8 {
    const ticket = try mint(&s.screen, s.d, &s.conn);
    defer a.free(ticket);
    return std.fmt.allocPrint(a, "{{\"ticket\":\"{s}\",{s}}}", .{ ticket, rest });
}

const sleep_argv = "\"argv\":[\"sleep\",\"30\"]";

/// A launchpad popup opened from the screen's key: the owner's child with
/// the interactive grants (isolation is on).
fn ticketedPopup(s: *harness.Scene) !Spawned {
    const params = try ticketParams(s, sleep_argv);
    defer a.free(params);
    return spawned(s.d, &s.conn, "pane.popup", params);
}

test "a popup opens a pane in the owner's workspace only with a screen ticket, which makes the pane the screen's" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const popup = try ticketedPopup(&scene);
    defer a.free(popup.pane);
    var launchpad = d.connection(popup.principal);
    defer launchpad.deinit();
    // Without a ticket it may not open in the owner's workspace.
    try d.expectCode(&launchpad, "pane.open", "{\"argv\":[\"sleep\",\"30\"]}", "denied.spawn");
    // With one, the pane is the screen's: admitted on its rights, issued
    // under its principal, the ticket spent.
    const open_params = try ticketParams(&scene, sleep_argv);
    defer a.free(open_params);
    const app = try spawned(d, &launchpad, "pane.open", open_params);
    defer a.free(app.pane);
    try expectEqual(@as(?g.Id, g.owner), d.registry.get(app.principal).?.parent);
    try expectEqual(g.owner, d.product.pane(app.pane).?.owner);
    try d.expectCode(&launchpad, "pane.open", open_params, "denied.screen_ticket");
    const granted_params = try ticketParams(
        &scene,
        "\"argv\":[\"true\"],\"grants\":[{\"right\":\"admin\",\"scope\":\"*\"}]",
    );
    defer a.free(granted_params);
    try d.expectCode(&launchpad, "pane.open", granted_params, "denied.delegation");
}

test "a pane opened with a screen ticket outlives the popup that opened it; one opened without stays the opener's" {
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const d = scene.d;
    const popup = try ticketedPopup(&scene);
    defer a.free(popup.pane);
    var launchpad = d.connection(popup.principal);
    defer launchpad.deinit();
    const open_params = try ticketParams(&scene, sleep_argv);
    defer a.free(open_params);
    const app = try spawned(d, &launchpad, "pane.open", open_params);
    defer a.free(app.pane);
    // A pane the popup's own pane opens without a ticket is its child.
    const opener = try spawned(
        d,
        &d.owner,
        "pane.open",
        "{\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}",
    );

    defer a.free(opener.pane);
    var opener_conn = d.connection(opener.principal);
    defer opener_conn.deinit();
    const split_params = try std.fmt.allocPrint(
        a,
        "{{\"pane\":\"{s}\",\"axis\":\"cols\",\"argv\":[\"sleep\",\"30\"]}}",
        .{opener.pane},
    );

    defer a.free(split_params);
    const child = try spawned(d, &opener_conn, "pane.split", split_params);
    defer a.free(child.pane);
    try expectEqual(@as(?g.Id, opener.principal), d.registry.get(child.principal).?.parent);
    // Remove both openers (their programs count as exited).
    for ([_][]const u8{ popup.pane, opener.pane }) |id| try removeExited(d, id);
    // The ticketed pane still reads itself; the split child lost its token.
    var app_conn = d.connection(app.principal);
    defer app_conn.deinit();
    const app_read = try captureParams(app.pane);
    defer a.free(app_read);
    try d.expectCode(&app_conn, "pane.capture", app_read, "ok");
    var child_conn = d.connection(child.principal);
    defer child_conn.deinit();
    const child_read = try captureParams(child.pane);
    defer a.free(child_read);
    try d.expectCode(&child_conn, "pane.capture", child_read, "denied.revoked");
    // Revoked is revoked with isolation off too.
    d.registry.policy.isolation = false;
    try d.expectCode(&child_conn, "pane.capture", child_read, "denied.revoked");
    try d.expectCode(&app_conn, "pane.capture", app_read, "ok");
}

/// A launchpad popup as the built-in mod+p bind opens it, with screen `s`'s
/// ticket, under venomx's default pane grants with isolation on.
fn openLaunchpad(s: *harness.Scene) !Spawned {
    s.d.registry.policy.interactive = &@import("../config.zig").interactive_grants;
    const grants =
        \\[{"right":"read","scope":"config:launchpad"},{"right":"spawn","scope":"session:{popup_session}"},{"right":"write","scope":"self"},{"right":"write","scope":"screen:{popup_screen}"}]
    ;
    const ticket = try mint(&s.screen, s.d, &s.conn);
    defer a.free(ticket);
    const params = try std.fmt.allocPrint(
        a,
        "{{\"ticket\":\"{s}\",\"argv\":[\"sleep\",\"30\"],\"grants\":{s}}}",
        .{ ticket, grants },
    );
    defer a.free(params);
    return spawned(s.d, &s.conn, "pane.popup", params);
}

/// What a launchpad opens with no ticket: an app, a float and a run.
fn launchApps(d: *Daemon, launchpad: *proto.Connection) ![3]Spawned {
    const app = try spawned(d, launchpad, "pane.open", "{\"argv\":[\"sleep\",\"30\"]}");
    errdefer a.free(app.pane);
    const float = try spawned(
        d,
        launchpad,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"sleep\",\"30\"]}",
    );
    errdefer a.free(float.pane);
    const job = try spawned(
        d,
        launchpad,
        "run",
        "{\"key\":\"job\",\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}",
    );
    return .{ app, float, job };
}

test "a popup opened with a screen ticket is a launch parent: what its program opens is the screen's, bounded by its grants" {
    var s = try harness.Scene.init(100, 32);
    defer s.deinit();
    const d = s.d;
    const popup = try openLaunchpad(&s);
    defer a.free(popup.pane);
    // The placeholders name the popup's own session and screen.
    const held = d.registry.get(popup.principal).?.grants;
    try expectEqualStrings("session:s0", held[1].scope);
    try expect(std.mem.startsWith(u8, held[3].scope, "screen:"));
    try expect(!std.mem.eql(u8, held[3].scope, "screen:{popup_screen}"));
    var launchpad = d.connection(popup.principal);
    defer launchpad.deinit();
    // No ticket: the app, float and run are the screen's, with its default
    // pane grants; the run's record and key stay the launchpad's own.
    const apps = try launchApps(d, &launchpad);
    defer for (apps) |x| a.free(x.pane);
    for (apps) |x| {
        try expectEqual(@as(?g.Id, g.owner), d.registry.get(x.principal).?.parent);
        try expectEqual(g.owner, d.product.pane(x.pane).?.owner);
    }
    try expectEqualStrings("session:s0", d.registry.get(apps[0].principal).?.grants[0].scope);
    try expectEqual(popup.principal, d.product.pane(apps[2].pane).?.run.?.owner);
    var again = try okValue(
        d,
        &launchpad,
        "run",
        "{\"key\":\"job\",\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}",
    );
    defer again.deinit();
    try expect(again.value.object.get("ok").?.object.get("reused").?.bool);
    // It cannot hand its app other grants.
    try d.expectCode(
        &launchpad,
        "pane.open",
        "{\"argv\":[\"true\"],\"grants\":[{\"right\":\"read\",\"scope\":\"server:root\"}]}",
        "denied.delegation",
    );
}

test "a popup lacking a grant its app would get launches nothing" {
    var s = try harness.Scene.init(100, 32);
    defer s.deinit();
    const d = s.d;
    // Widen the default pane grants past what the popup holds.
    const wider = @import("../config.zig").interactive_grants ++
        [_]g.Grant{.{ .right = .read, .scope = "server:root" }};
    d.registry.policy.interactive = &wider;
    const ticket = try mint(&s.screen, d, &s.conn);
    defer a.free(ticket);
    const params = try std.fmt.allocPrint(
        a,
        "{{\"ticket\":\"{s}\",\"argv\":[\"sleep\",\"30\"],\"grants\":[{{\"right\":\"spawn\"," ++
            "\"scope\":\"session:{{popup_session}}\"}},{{\"right\":\"write\"," ++
            "\"scope\":\"self\"}}]}}",
        .{ticket},
    );
    defer a.free(params);
    const narrow = try spawned(d, &s.conn, "pane.popup", params);
    defer a.free(narrow.pane);
    var narrow_conn = d.connection(narrow.principal);
    defer narrow_conn.deinit();
    try d.expectCode(&narrow_conn, "pane.open", "{\"argv\":[\"true\"]}", "denied.delegation");
}

test "what a launchpad popup opened keeps a valid token after the popup closes" {
    var s = try harness.Scene.init(100, 32);
    defer s.deinit();
    const d = s.d;
    const popup = try openLaunchpad(&s);
    defer a.free(popup.pane);
    var launchpad = d.connection(popup.principal);
    defer launchpad.deinit();
    const apps = try launchApps(d, &launchpad);
    defer for (apps) |x| a.free(x.pane);
    try removeExited(d, popup.pane);
    for (apps) |x| {
        var conn = d.connection(x.principal);
        defer conn.deinit();
        const read = try captureParams(x.pane);
        defer a.free(read);
        try d.expectCode(&conn, "pane.capture", read, "ok");
    }
}

test "a global popup opened without a ticket is no launch parent: what it opens loses its token with it" {
    var s = try harness.Scene.init(100, 32);
    defer s.deinit();
    const d = s.d;
    d.registry.policy.interactive = &@import("../config.zig").interactive_grants;
    const global = try spawned(
        d,
        &d.owner,
        "pane.popup",
        "{\"scope\":\"global\",\"argv\":[\"sleep\",\"30\"],\"grants\":[{\"right\":\"spawn\"," ++
            "\"scope\":\"*\"}]}",
    );
    defer a.free(global.pane);
    var global_conn = d.connection(global.principal);
    defer global_conn.deinit();
    const child = try spawned(
        d,
        &global_conn,
        "pane.open",
        "{\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}",
    );
    defer a.free(child.pane);
    try expectEqual(@as(?g.Id, global.principal), d.registry.get(child.principal).?.parent);
    try removeExited(d, global.pane);
    var child_conn = d.connection(child.principal);
    defer child_conn.deinit();
    const child_read = try captureParams(child.pane);
    defer a.free(child_read);
    try d.expectCode(&child_conn, "pane.capture", child_read, "denied.revoked");
}

/// Remove pane `id`, its program counted as exited.
fn removeExited(d: *Daemon, id: []const u8) !void {
    d.product.pane(id).?.pane.status = .{ .code = 0 };
    const params = try captureParams(id);
    defer a.free(params);
    try d.ok(&d.owner, "pane.remove", params);
}

/// Supervise until every pane in `ids` has exited.
fn awaitExits(d: *Daemon, ids: []const []const u8) !void {
    const deadline = monotonicMs() + 5000;
    while (monotonicMs() < deadline) {
        try d.product.supervise();
        try d.server.pump(monotonicMs());
        try d.product.tick();
        for (ids) |id| {
            const p = d.product.pane(id) orelse continue;
            if (!p.exit_published) break;
        } else return;
    }
    return error.Timeout;
}

fn numberOf(d: *Daemon, id: []const u8) ?u32 {
    return if (d.product.workspace(id)) |w| w.number else null;
}

/// The screen on `screen` shows workspace `w` at 80 by 24.
fn showWorkspace(d: *Daemon, screen: *proto.Connection, w: []const u8) !void {
    const params = try std.fmt.allocPrint(
        a,
        "{{\"workspace\":\"{s}\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":23}}",
        .{w},
    );
    defer a.free(params);
    try d.ok(screen, "screen.size", params);
}

test "workspaces keep their numbers; an empty one stays while a screen shows it, and goes when left" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
    try expectEqual(@as(?u32, 1), numberOf(d, "w0"));
    try expectEqual(@as(?u32, 2), numberOf(d, "w1"));
    var screen = d.connection(g.owner);
    defer screen.deinit();
    try d.ok(&screen, "screen.hello", "{}");
    // Going to 3: created empty, and asking again gives the same one.
    var r = try okValue(d, &screen, "workspace.create", "{\"session\":\"s0\",\"number\":3}");
    try expectEqualStrings("w2", r.value.object.get("ok").?.object.get("workspace").?.string);
    try expect(r.value.object.get("ok").?.object.get("created").?.bool);
    r.deinit();
    r = try okValue(d, &screen, "workspace.create", "{\"session\":\"s0\",\"number\":3}");
    try expectEqualStrings("w2", r.value.object.get("ok").?.object.get("workspace").?.string);
    try expect(!r.value.object.get("ok").?.object.get("created").?.bool);
    r.deinit();
    try showWorkspace(d, &screen, "w2");
    // A pane opened without a caller pane lands in the shown workspace 3.
    r = try okValue(d, &d.owner, "pane.open", "{\"argv\":[\"true\"]}");
    try expectEqualStrings("w2", r.value.object.get("ok").?.object.get("workspace").?.string);
    r.deinit();
    // The last pane of workspace 2 goes: 2 goes, 3 stays 3.
    try awaitExits(d, &.{ "p1", "p2" });
    try d.ok(&d.owner, "pane.remove", "{\"pane\":\"p1\"}");
    try expectEqual(@as(?u32, null), numberOf(d, "w1"));
    try expectEqual(@as(?u32, 3), numberOf(d, "w2"));
    // The last pane of the shown workspace 3 goes: it stays, empty.
    try d.ok(&d.owner, "pane.remove", "{\"pane\":\"p2\"}");
    try expectEqual(@as(?u32, 3), numberOf(d, "w2"));
    try expectEqual(@as(usize, 0), d.product.workspace("w2").?.nodes.len);
    // A new workspace takes the lowest free number.
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"name\":\"spare\"}");
    try expectEqual(@as(?u32, 2), numberOf(d, "w3"));
    // Leaving the empty workspace 3 removes it, with workspace.removed.
    const mark = d.events.entries.items.len;
    try showWorkspace(d, &screen, "w0");
    try d.product.tick();
    try expectEqual(@as(?u32, null), numberOf(d, "w2"));
    var removed = false;
    for (d.events.entries.items[mark..]) |e| removed = removed or
        std.mem.indexOf(u8, e.bytes, "\"workspace.removed\"") != null;
    try expect(removed);
    // An empty workspace nobody has shown stays.
    try expectEqual(@as(?u32, 2), numberOf(d, "w3"));
}

test "a workspace whose last tiled pane goes stays for its float, which is not hung up" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"name\":\"spare\"}");
    var screen = d.connection(g.owner);
    defer screen.deinit();
    try d.ok(&screen, "screen.hello", "{}");
    // w0 was shown and left: no screen is on it.
    try showWorkspace(d, &screen, "w0");
    try showWorkspace(d, &screen, "w1");
    try d.ok(&d.owner, "pane.float", "{\"workspace\":\"w0\",\"argv\":[\"true\"]}");
    try awaitExits(d, &.{"p0"});
    try d.ok(&d.owner, "pane.remove", "{\"pane\":\"p0\"}");
    try expectEqual(@as(?u32, 1), numberOf(d, "w0"));
    try expectEqual(@as(usize, 0), d.product.workspace("w0").?.nodes.len);
    try expect(!d.product.pane("p1").?.float.?.orphaned);
    try d.product.tick();
    try expect(d.product.pane("p1") != null);
    try expect(d.product.session("s0") != null);
}

test "removing a kept session's last workspace leaves it, emptied" {
    const d = try Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\"}");
    // Not the last: it goes.
    try d.ok(&d.owner, "workspace.remove", "{\"workspace\":\"w1\"}");
    try expectEqual(@as(?u32, null), numberOf(d, "w1"));
    // The last: its pane goes, the workspace stays, empty.
    try awaitExits(d, &.{"p0"});
    try d.ok(&d.owner, "workspace.remove", "{\"workspace\":\"w0\",\"recursive\":true}");
    try expect(d.product.pane("p0") == null);
    try expectEqual(@as(?u32, 1), numberOf(d, "w0"));
    try expectEqual(@as(usize, 0), d.product.workspace("w0").?.nodes.len);
    try d.ok(&d.owner, "workspace.remove", "{\"workspace\":\"w0\"}");
    try expectEqual(@as(?u32, 1), numberOf(d, "w0"));
    // A remove session ends with it, as in tmux.
    try d.ok(&d.owner, "session.create", "{\"name\":\"tmux\",\"on_empty\":\"remove\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s1\"}");
    try d.ok(&d.owner, "workspace.remove", "{\"workspace\":\"w2\"}");
    try expect(d.product.session("s1") == null);
}
