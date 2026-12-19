//! Key bind conformance cases. A real `Product`
//! and dispatcher run in process; screens are `attach` Apps
//! fed the daemon's own event log and verb replies, so the data path is the
//! one a real screen sees.

const std = @import("std");
const proto = @import("proto");
const cfg = @import("cfg");
const cli = @import("cli");
const g = proto.grants;
const manifest = @import("../manifest.zig");
const keys = @import("../core/root.zig").keys;
const keys_registry = @import("keys_registry.zig");
const exec = @import("../screen/root.zig").exec;
const harness = @import("../testing/root.zig").harness;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const App = @import("../screen/root.zig").app.App;
const PaneView = @import("../screen/root.zig").app.PaneView;
const Vt = @import("vt").Vt;
const s = @import("../stream/root.zig").stream;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Value = std.json.Value;
const layout_axis = @import("../core/root.zig").layout.Axis;

const Overlay = @import("../screen/root.zig").leader_overlay;
/// A verb bind's target, its args parsed from JSON text. The values live
/// for the test run.
var verb_args: std.heap.ArenaAllocator = .init(std.heap.page_allocator);

fn verbTarget(name: []const u8, args: []const u8) !keys.Target {
    return .{
        .do = .{
            .name = name,
            .args = try std.json.parseFromSliceLeaky(Value, verb_args.allocator(), args, .{}),
        },
    };
}

/// How many registered binds the screen has.
fn registeredBinds(app: *const App) usize {
    var n: usize = 0;
    for (app.keyboard.map.keymap.binds) |b| n += @intFromBool(b.source == .registered);
    return n;
}

/// The overlay row that starts with these keys, outside a table's root group.
fn popupRow(model: Overlay.Model, key: []const u8) ?Overlay.Row {
    for (model.groups) |grp| for (grp.rows) |r| {
        if (std.mem.eql(u8, r.keys, key) or
            (std.mem.startsWith(
                u8,
                r.keys,
                key,
            ) and r.keys.len > key.len and r.keys[key.len] == ' ')) return r;
    };
    return null;
}

/// The root row of the group under `key`, when something is bound in it.
fn tableGroup(model: Overlay.Model, key: []const u8) ?Overlay.Row {
    const r = popupRow(model, key) orelse return null;
    return if (r.more and !r.dim) r else null;
}

/// Make a screen's shown panes accept input without real pane streams.
fn live(app: *App, id: []const u8, modes: []const u8) !void {
    const p = app.pane(id).?;
    for (p.stream.outbox.items) |o| o.deinit(a);
    p.stream.outbox.clearRetainingCapacity();
    if (p.stream.vt == null) p.stream.vt = try Vt.init(a, .{ .cols = 40, .rows = 10 });
    try p.stream.vt.?.feed(modes);
    p.stream.pane_size = .{ .cols = p.stream.vt.?.size().cols, .rows = p.stream.vt.?.size().rows };
    p.stream.phase = .live;
    p.stream.writer = true;
}

fn takeInput(p: *PaneView) ![]u8 {
    var bytes: std.ArrayList(u8) = .empty;
    errdefer bytes.deinit(a);
    for (p.stream.outbox.items) |o| {
        if (o.kind == s.Kind.input) try bytes.appendSlice(a, o.payload);
        o.deinit(a);
    }
    p.stream.outbox.clearRetainingCapacity();
    return bytes.toOwnedSlice(a);
}

fn expectInput(p: *PaneView, want: []const u8) !void {
    const got = try takeInput(p);
    defer a.free(got);
    if (!std.mem.eql(u8, want, got)) std.debug.print("WANT {any}\nGOT  {any}\n", .{ want, got });
    try expectEqualStrings(want, got);
}

/// What a terminal would send a program in `modes` for the host `bytes`.
fn reference(modes: []const u8, bytes: []const u8) ![]u8 {
    var vt = try Vt.init(a, .{ .cols = 40, .rows = 10 });
    defer vt.deinit();
    try vt.feed(modes);
    var input: @import("venom-term").Input = .{};
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var rest = bytes;
    while (rest.len > 0) {
        const r = try input.parse(rest);
        if (r.event) |e| if (e == .key) {
            const enc = try vt.encodeKey(a, e.key);
            defer a.free(enc);
            try out.appendSlice(a, enc);
        };
        rest = rest[r.consumed..];
    }
    return out.toOwnedSlice(a);
}

const venom_table =
    \\{"name":"venom","labels":[{"map":"main","keys":"a","label":"venom"}],"binds":[
    \\ {"map":"main","keys":"a a","exec":["venom","approve","--pane","{pane}"],"when":[{"key":"thread","value":"t7"}]},
    \\ {"map":"main","keys":"a s","do":"pane.attention","args":"{\"pane\":\"{pane}\",\"clear\":true}","when":[{"key":"thread","value":"t7"}]}]}
;

/// Overwrite every string in `v`, as reused memory would.
fn scribble(v: Value) void {
    switch (v) {
        .string => |t| @memset(@constCast(t), 'x'),
        .array => |l| for (l.items) |x| scribble(x),
        .object => |o| for (o.keys(), o.values()) |k, x| {
            @memset(@constCast(k), 'x');
            scribble(x);
        },
        else => {},
    }
}

test "keys.list strings outlive the reply: a pane started in root draws no mode chip" {
    var app = try harness.leaderApp(a, .{ .pane = "p0" }, .{ .cols = 80, .rows = 24 }, .{});
    defer app.deinit();
    var reply = std.heap.ArenaAllocator.init(a);
    defer reply.deinit();
    const text = try reply.allocator().dupe(u8,
        \\{"mod":"alt","start":"root","apps":[{"app":"claude","pass":[],"hints":[{"key":"shift+tab","label":"mode","short":"m"}]}]}
    );
    const ok = try std.json.parseFromSliceLeaky(Value, reply.allocator(), text, .{});
    try app.applyKeys(ok);
    // The reply's memory goes back to the allocator once handled.
    scribble(ok);
    @memset(text, 'x');
    // A pane this screen creates starts in `keys.start`.
    @import("../screen/root.zig").app_keys.startIn(&app, app.keyboard.map.start);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try expectEqualStrings("", try app.modeText(arena.allocator()));
    try expectEqualStrings("claude", app.keyboard.map.apps[0].app);
    try expectEqualStrings("mode", app.keyboard.map.apps[0].hints[0].label);
    try expectEqualStrings("m", app.keyboard.map.apps[0].hints[0].short.?);
}

test "with two Claude-Code-like panes every key except the leader reaches the focused pane unchanged, including ctrl+a and shift+tab" {
    var scene = try harness.Scene.initWith(unsynced(80));
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    // venom registers its table: products never take unprefixed keys.
    const venom = try d.principal(
        &.{ .{ .right = .write, .scope = "*" }, .{ .right = .read, .scope = "*" } },
        "venom",
    );

    var vconn = d.connection(venom);
    defer vconn.deinit();
    try d.ok(&vconn, "keys.register", venom_table);
    try c.sync(d);
    try c.app.requestKeys();
    try harness.answer(d, &d.owner, &c.app, .{});
    // The map (built-in and venom's), again as normal mode's bare keys, and
    // the exit keys of normal mode.
    try expectEqual(@as(usize, 2), registeredBinds(&c.app));

    // p0 is a legacy-input program; p1 enables the Kitty keyboard protocol
    // (disambiguate), as agent TUIs do.
    const kitty = "\x1b[>1u";

    try live(&c.app, "p0", "");
    try live(&c.app, "p1", kitty);
    const p0 = c.app.pane("p0").?;
    const p1 = c.app.pane("p1").?;
    try expectEqualStrings("p0", c.app.focus.?);
    // Legacy host input: the shell's start-of-line (ctrl+a), Claude Code's
    // mode-cycle (shift+tab), ctrl+c, Escape, arrows, alt+x, text. Claude
    // Code's background-task key is the leader, ctrl+b: see below.
    const host = "\x01\x1b[Z\x03\x1b[Ahello\x1bx\x7f\r";

    _ = try c.app.feedInput(host);
    try expectInput(p0, host);
    try expectInput(p1, "");
    // Kitty host input of the same keys reaches the pane identically.
    _ = try c.app.feedInput("\x1b[97;5u\x1b[9;2u");
    try expectInput(p0, "\x01\x1b[Z");
    // The leader is intercepted: leader l moves this screen's focus.
    _ = try c.app.feedInput("\x02l");
    try expectInput(p0, "");
    try expectInput(p1, "");
    try expectEqualStrings("p1", c.app.focus.?);
    // The second pane receives the same keys, encoded for its own modes.
    for ([_][]const u8{ "\x01", "\x1b[Z", "\x1b[97;5u", "\x1b[9;2u", "\x03", "x" }) |keys_in| {
        _ = try c.app.feedInput(keys_in);
        const want = try reference(kitty, keys_in);
        defer a.free(want);
        try expect(want.len > 0);
        try expectInput(p1, want);
        try expectInput(p0, "");
    }

    // Leader then leader sends the leader itself (Ctrl+B, Claude Code's
    // background-task key), from legacy or Kitty host input.
    _ = try c.app.feedInput("\x02\x02");

    const ctrl_b = try reference(kitty, "\x1b[98;5u");
    defer a.free(ctrl_b);
    try expectInput(p1, ctrl_b);
    _ = try c.app.feedInput("\x1b[98;5u\x1b[98;5u");
    try expectInput(p1, ctrl_b);
    // An unbound key after the leader is consumed, never forwarded.
    _ = try c.app.feedInput("\x02y");
    try expectInput(p1, "");
    try expectEqualStrings("", c.app.message.items);
    // Lock mode: every key, the leader too, goes to the pane until the
    // unlock key (ctrl+alt+b; ESC ^B in legacy input).
    _ = try c.app.feedInput("\x02Q");

    try expect(c.app.locked());
    const st = try c.status();
    defer a.free(st);
    try expect(std.mem.indexOf(u8, st, "LOCK") != null);
    _ = try c.app.feedInput("\x02d");
    const locked_ref = try reference(kitty, "\x02d");
    defer a.free(locked_ref);
    try expectInput(p1, locked_ref);
    try expect(c.app.quit == null);
    _ = try c.app.feedInput("\x1b\x02");
    try expect(!c.app.locked());
    try expectInput(p1, "");
    // By default the leader waits for the next key, and the loop need not wake.
    c.app.fixed_now = 1000;
    _ = try c.app.feedInput("\x02");
    c.app.tick();
    c.app.fixed_now = 1000 + 3600 * 1000;
    c.app.tick();
    try expect(c.app.leaderPending());
    try expectEqual(@as(?i64, null), c.app.nextWake());
    _ = try c.app.feedInput("\x1b");
    try c.app.flushEscape();
    try expect(!c.app.leaderPending());
    // A non-zero keys.timeout_ms ends leader mode without consuming more keys.
    c.app.keyboard.map.settings.timeout_ms = 2000;
    c.app.fixed_now = 1000;
    _ = try c.app.feedInput("\x02");
    try expectEqual(@as(?i64, 3000), c.app.keyboard.router.nextDeadline());
    c.app.fixed_now = 1000 + 2000;
    c.app.tick();
    try expect(!c.app.leaderPending());
    _ = try c.app.feedInput("d");
    try expect(c.app.quit == null);
    try expectInput(p1, "d");
}

test "a tag-scoped table is active only while a matching pane is focused" {
    var scene = try harness.Scene.initWith(unsynced(120));
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const venom = try d.principal(
        &.{ .{ .right = .write, .scope = "*" }, .{ .right = .read, .scope = "*" } },
        "venom",
    );

    var vconn = d.connection(venom);
    try d.ok(&vconn, "keys.register", venom_table);
    try d.ok(
        &d.owner,
        "pane.tag",
        "{\"pane\":\"p1\",\"set\":[{\"key\":\"thread\",\"value\":\"t7\"}]}",
    );

    try c.sync(d);
    try c.app.requestKeys();
    try harness.answer(d, &d.owner, &c.app, .{});
    try live(&c.app, "p0", "");
    try live(&c.app, "p1", "");
    // p0 has no thread tag: the venom table is not active.
    _ = try c.app.feedInput("\x02");
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try expect(tableGroup(try c.app.overlayModel(arena.allocator()), "a") == null);
    _ = try c.app.feedInput("a");
    try expect(!c.app.leaderPending());
    try expectEqual(@as(usize, 0), c.app.execs.items.len);
    // Focus p1 (thread t7): the table opens under `a`.
    _ = try c.app.feedInput("\x02l");
    try expectEqualStrings("p1", c.app.focus.?);
    _ = try c.app.feedInput("\x02");
    const opens = tableGroup(try c.app.overlayModel(arena.allocator()), "a").?;
    try expectEqualStrings("venom", opens.label);
    _ = try c.app.feedInput("a");
    const st = try c.status();
    defer a.free(st);
    try expect(std.mem.indexOf(u8, st, "LEADER") != null);
    // The popup took over from the status line's old hint.
    try expect(std.mem.indexOf(u8, st, "approve") == null);
    const inside = try c.app.overlayModel(arena.allocator());
    try expectEqualStrings("ctrl+b › venom", inside.title);
    try expectEqualStrings("venom", popupRow(inside, "a").?.label);
    _ = try c.app.feedInput("a");
    try expectEqual(@as(usize, 1), c.app.execs.items.len);
    const argv = c.app.execs.items[0].argv;
    try expectEqual(@as(usize, 4), argv.len);
    try expectEqualStrings("p1", argv[3]);
    // A verb target is sent with the screen's own identity and the
    // focused pane substituted as a whole value.
    _ = try c.app.feedInput("\x02as");

    var found = false;
    for (c.app.requests.items) |r| if (std.mem.eql(u8, r.verb, "pane.attention")) {
        try expectEqualStrings("{\"pane\":\"p1\",\"clear\":true}", r.params);
        found = true;
    };

    try expect(found);
    // Untagging p1 deactivates the table again.
    try d.ok(&d.owner, "pane.tag", "{\"pane\":\"p1\",\"unset\":[\"thread\"]}");
    try c.sync(d);
    _ = try c.app.feedInput("\x02a");
    try expectEqual(@as(usize, 1), c.app.execs.items.len);
    // The table goes with its connection (bind = connection).
    try d.ok(
        &d.owner,
        "pane.tag",
        "{\"pane\":\"p1\",\"set\":[{\"key\":\"thread\",\"value\":\"t7\"}]}",
    );

    @import("product.zig").Product.connectionClosed(&d.product, &vconn);
    vconn.deinit();
    try c.sync(d);
    try harness.answer(d, &d.owner, &c.app, .{});
    try expectEqual(@as(usize, 0), registeredBinds(&c.app));
    _ = try c.app.feedInput("\x02aa");
    try expectEqual(@as(usize, 1), c.app.execs.items.len);
}

test "a registered table's exec bind mints a ticket only its registrant spends; a config bind's stays unbound" {
    var scene = try harness.Scene.initWith(unsynced(80));
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const venom = try d.principal(
        &.{ .{ .right = .write, .scope = "*" }, .{ .right = .read, .scope = "*" } },
        "venom",
    );

    var vconn = d.connection(venom);
    defer vconn.deinit();
    var app = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "app"));
    defer app.deinit();
    try d.ok(
        &vconn,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a j\",\"exec\":[\"venom\"," ++
            "\"jump\",\"{ticket}\"]}],\"labels\":[{\"map\":\"main\",\"keys\":\"a\"," ++
            "\"label\":\"venom\"}]}",
    );

    try c.sync(d);
    try c.app.requestKeys();
    try harness.answer(d, &d.owner, &c.app, .{});
    _ = try c.app.feedInput("\x02aj");
    try harness.answer(d, &d.owner, &c.app, .{});
    try expectEqual(@as(usize, 1), c.app.execs.items.len);
    const x = c.app.execs.orderedRemove(0);
    defer x.deinit(a);
    const focus = try std.fmt.allocPrint(a, "{{\"ticket\":\"{s}\",\"pane\":\"p1\"}}", .{x.argv[2]});
    defer a.free(focus);
    // A non-screen caller that is not the registrant is refused.
    var refused = try d.call(&app, "screen.focus", focus);
    defer refused.deinit();
    const e = refused.value.object.get("error").?.object;
    try expectEqualStrings("denied.screen_ticket", e.get("code").?.string);
    try expectEqualStrings("holder", e.get("data").?.object.get("reason").?.string);
    try d.expectCode(&vconn, "screen.focus", focus, "ok");
    // A ticket for an unbound (no table) binding stays spendable by others.
    try c.app.runTarget(.{ .exec = &.{ "venom", "jump", "{ticket}" } });
    try harness.answer(d, &d.owner, &c.app, .{});
    const y = c.app.execs.orderedRemove(0);
    defer y.deinit(a);
    const other = try std.fmt.allocPrint(a, "{{\"ticket\":\"{s}\",\"pane\":\"p0\"}}", .{y.argv[2]});
    defer a.free(other);
    try d.expectCode(&app, "screen.focus", other, "ok");
    // An unknown table is refused at minting.
    try d.expectCode(
        &d.owner,
        "screen.ticket",
        "{\"session\":\"s0\",\"table\":\"gone\"}",
        "not_found.keys",
    );
}

/// venom's registration in the keys.register tests: `mod+g` for role=git
/// panes and `mod+h`, both `zoom`, and a label on `mod+o` with nothing
/// under it.
const venom_keys = "{\"name\":\"venom\",\"binds\":[{\"keys\":\"mod+g\",\"do\":\"zoom\"," ++
    "\"when\":[{\"key\":\"role\",\"value\":\"git\"}]},{\"keys\":\"mod+h\",\"do\":\"zoom\"}]," ++
    "\"labels\":[{\"keys\":\"mod+o\",\"label\":\"other\"}]}";

/// The keys.register tests' callers, on the shared topology: venom and
/// venom-os may write and read, `reader` (venom's namespace) only read.
const Registrants = struct {
    d: *Daemon,
    venom: proto.Connection,
    os: proto.Connection,
    reader: proto.Connection,

    fn init() !Registrants {
        const d = try Daemon.create();
        errdefer d.destroy();
        try harness.topology(d);
        const grants = [_]g.Grant{
            .{ .right = .write, .scope = "*" },
            .{ .right = .read, .scope = "*" },
        };
        return .{
            .d = d,
            .venom = d.connection(try d.principal(&grants, "venom")),
            .os = d.connection(try d.principal(&grants, "venom-os")),
            .reader = d.connection(
                try d.principal(&.{.{ .right = .read, .scope = "*" }}, "venom"),
            ),
        };
    }

    fn deinit(self: *Registrants) void {
        self.reader.deinit();
        self.os.deinit();
        self.venom.deinit();
        self.d.destroy();
    }
};

test "keys.register refuses another namespace, venomx, a caller without write, and bad or overlapping binds" {
    var r = try Registrants.init();
    defer r.deinit();
    const bad = "invalid_params.bindings";
    for ([_]struct { *proto.Connection, []const u8, []const u8 }{
        .{ &r.venom, "{\"name\":\"venom-os\",\"binds\":[]}", "denied.namespace" },
        .{ &r.d.owner, "{\"name\":\"venomx\",\"binds\":[]}", "denied.namespace" },
        .{ &r.reader, venom_keys, "denied.write" },
        .{
            &r.venom,
            "{\"name\":\"venom\",\"binds\":[{\"keys\":\"a\",\"exec\":[\"venom\"," ++
                "\"--pane={pane}\"]}]}",
            bad,
        },
        .{ &r.venom, "{\"name\":\"venom\",\"binds\":[{\"keys\":\"a\",\"do\":\"no.such\"}]}", bad },
        .{
            &r.venom,
            "{\"name\":\"venom\",\"binds\":[{\"keys\":\"a\",\"do\":\"zoom\",\"emit\":true}]}",
            bad,
        },
        .{
            &r.venom,
            "{\"name\":\"venom\",\"labels\":[{\"keys\":\"ctrl+\",\"label\":\"x\"}]}",
            bad,
        },
        // Two of one registration's binds overlap.
        .{
            &r.venom,
            "{\"name\":\"venom\",\"binds\":[{\"keys\":\"mod+g\",\"do\":\"zoom\"}," ++
                "{\"keys\":\"mod+g x\",\"do\":\"lock\"}]}",
            bad,
        },
    }) |v| try r.d.expectCode(v[0], "keys.register", v[1], v[2]);
}

test "a key another namespace holds is refused, naming the holder, unless another map or a scope no pane shares; re-registering replaces" {
    var r = try Registrants.init();
    defer r.deinit();
    const d = r.d;
    try d.expectCode(&r.venom, "keys.register", venom_keys, "ok");
    const before = d.events.entries.items.len;
    var held = try d.call(
        &r.os,
        "keys.register",
        "{\"name\":\"venom-os\",\"binds\":[{\"keys\":\"mod+g\",\"do\":\"lock\"}]}",
    );
    defer held.deinit();
    const err = held.value.object.get("error").?.object;
    try expectEqualStrings("conflict.key", err.get("code").?.string);
    try expectEqualStrings("venom", err.get("data").?.object.get("holder").?.string);
    try expectEqualStrings("alt+g", err.get("data").?.object.get("keys").?.string);
    try d.expectCode(
        &r.os,
        "keys.register",
        "{\"name\":\"venom-os\",\"binds\":[{\"map\":\"main\",\"keys\":\"g\",\"do\":\"lock\"}," ++
            "{\"keys\":\"mod+g\",\"do\":\"lock\",\"when\":[{\"key\":\"role\"," ++
            "\"value\":\"shell\"}]}]}",
        "ok",
    );
    try d.expectCode(&r.venom, "keys.register", venom_keys, "ok");
    try expect(d.events.entries.items.len > before);
    const last = d.events.entries.items[d.events.entries.items.len - 1].bytes;
    try expect(std.mem.indexOf(u8, last, "\"keys.changed\"") != null);
    try d.expectCode(&r.venom, "keys.unregister", "{\"name\":\"venom\"}", "ok");
    try d.expectCode(&r.venom, "keys.unregister", "{\"name\":\"venom\"}", "not_found.keys");
}

test "keys.list is one flat list: the settings, then every bind with its section, owner and state, the built-ins' too" {
    var r = try Registrants.init();
    defer r.deinit();
    const d = r.d;
    try d.expectCode(&r.venom, "keys.register", venom_keys, "ok");
    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"user\",\"binds\":[{\"map\":\"main\",\"keys\":\"u x\",\"do\":\"lock\"," ++
            "\"section\":\"safety\"}],\"bind\":\"daemon\"}",
        "ok",
    );
    var listed = try d.call(&r.reader, "keys.list", "{}");
    defer listed.deinit();
    const ok = listed.value.object.get("ok").?.object;
    try expectEqualStrings("alt", ok.get("mod").?.string);
    try expectEqualStrings("ctrl+b", ok.get("leader").?.string);
    try expectEqualStrings("root", ok.get("start").?.string);
    try expectEqual(@as(i64, 600), ok.get("menu_delay_ms").?.integer);
    try expectEqual(@as(i64, 0), ok.get("timeout_ms").?.integer);
    const v = listed.value;
    try expectEqualStrings("move", bindField(v, "builtin", "root", "alt+j", "section"));
    try expectEqualStrings("safety", bindField(v, "registered", "main", "u x", "section"));
    try expectEqualStrings("user", bindField(v, "registered", "main", "u x", "owner"));
    try expectEqualStrings("active", bindField(v, "registered", "root", "alt+g", "state"));
    // A registered bind beats a built-in one.
    const h = listedBind(v, "builtin", "root", "alt+h").?;
    try expectEqualStrings("overridden", h.get("state").?.string);
    try expectEqualStrings("venom", h.get("by").?.object.get("owner").?.string);
    // The declared level with nothing under it is dimmed.
    for (ok.get("levels").?.array.items) |l| {
        if (std.mem.eql(u8, l.object.get("label").?.string, "other"))
            try expectEqualStrings("dimmed", l.object.get("state").?.string);
    }
    // The human table has a row per bind.
    var table: std.Io.Writer.Allocating = .init(a);
    defer table.deinit();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try keys.writeTable(arena.allocator(), &table.writer, v.object.get("ok").?);
    const row = "overridden by registered venom alt+h";
    try expect(std.mem.indexOf(u8, table.written(), row) != null);
}

test "keys.list for one pane dims the binds its tags rule out" {
    var r = try Registrants.init();
    defer r.deinit();
    try r.d.expectCode(&r.venom, "keys.register", venom_keys, "ok");
    var for_pane = try r.d.call(&r.reader, "keys.list", "{\"pane\":\"p0\"}");
    defer for_pane.deinit();
    const v = for_pane.value;
    try expectEqualStrings("dimmed", bindField(v, "registered", "root", "alt+g", "state"));
    try expectEqualStrings("active", bindField(v, "registered", "root", "alt+h", "state"));
}

/// One string field of a `listedBind`, which must be listed.
fn bindField(
    listed: Value,
    source: []const u8,
    map: []const u8,
    key: []const u8,
    field: []const u8,
) []const u8 {
    return listedBind(listed, source, map, key).?.get(field).?.string;
}

/// The bind of `source` in `map` on `keys` from `keys.list`, or null.
fn listedBind(
    listed: Value,
    source: []const u8,
    map: []const u8,
    key: []const u8,
) ?std.json.ObjectMap {
    for (listed.object.get("ok").?.object.get("binds").?.array.items) |b| {
        const o = b.object;
        if (std.mem.eql(u8, o.get("source").?.string, source) and
            std.mem.eql(u8, o.get("map").?.string, map) and
            std.mem.eql(u8, o.get("keys").?.string, key)) return o;
    }
    return null;
}

fn expectTable(d: *Daemon, conn: *proto.Connection, name: []const u8, present: bool) !void {
    _ = conn;
    try expectEqual(present, d.product.keytables.find(name) != null);
}

fn keysChanged(d: *Daemon, from: usize) usize {
    var n: usize = 0;
    for (d.events.entries.items[from..]) |e| n += @intFromBool(
        std.mem.indexOf(u8, e.bytes, "\"keys.changed\"") != null,
    );
    return n;
}

/// A pane the owner created: its own principal, with the default rights.
fn ownerPanePrincipal(d: *Daemon) !g.Id {
    var created = try d.call(&d.owner, "session.create", "{\"name\":\"work\"}");
    created.deinit();
    var workspace = try d.call(
        &d.owner,
        "workspace.create",
        "{\"session\":\"s0\",\"argv\":[\"true\"]}",
    );
    defer workspace.deinit();
    const id = workspace.value.object.get("ok").?.object.get("pane").?.string;
    const principal = d.product.pane(id).?.principal;
    // Its program may exit at any moment; keep the principal live regardless.
    d.registry.entries.items[@intCast(principal)].root = null;
    return principal;
}

/// Expire a principal the way the daemon does: `Server.poll` sweeps the
/// registry, then the product's tick drops what it held.
fn expire(d: *Daemon, id: g.Id) !void {
    d.registry.entries.items[@intCast(id)].expires = g.nowSeconds() - 1;
    d.registry.sweep(g.nowSeconds());
    try d.product.tick();
}

const write_root = [_]g.Grant{
    .{ .right = .write, .scope = "server:root" },
    .{ .right = .read, .scope = "*" },
};

test "who registers a key table or preset by name: the owner any but venomx; a pane or another namespace's principal none" {
    const d = try Daemon.create();
    defer d.destroy();
    // Another namespace, with write on server:root.
    var other = d.connection(try d.principal(&write_root, "venom-os"));
    defer other.deinit();
    // A pane the owner created reads as the owner's namespace.
    const pane_id = try ownerPanePrincipal(d);
    try expect(pane_id != g.owner);
    try expectEqualStrings(d.registry.ownerNamespace(), d.registry.namespaceOf(pane_id));
    var pane = d.connection(pane_id);
    defer pane.deinit();
    const Who = enum { owner, other, pane, pane_root };
    const cases = [_]struct { who: Who, verb: []const u8, name: []const u8, want: []const u8 }{
        .{ .who = .other, .verb = "keys.register", .name = "venom-os", .want = "ok" },
        .{ .who = .owner, .verb = "keys.register", .name = "user", .want = "ok" },
        .{ .who = .owner, .verb = "floats.register", .name = "user.mine", .want = "ok" },
        .{ .who = .owner, .verb = "keys.register", .name = "venomx", .want = "denied.namespace" },
        .{
            .who = .owner,
            .verb = "floats.register",
            .name = "venomx.x",
            .want = "denied.namespace",
        },
        .{ .who = .other, .verb = "keys.register", .name = "venom", .want = "denied.namespace" },
        .{
            .who = .other,
            .verb = "floats.register",
            .name = "venom.settings",
            .want = "denied.namespace",
        },
        .{ .who = .pane, .verb = "keys.register", .name = "venom", .want = "denied.write" },
        .{
            .who = .pane,
            .verb = "floats.register",
            .name = "venom.settings",
            .want = "denied.write",
        },
        // Write on server:root gains a pane nothing: the rule tests the principal.
        .{
            .who = .pane_root,
            .verb = "keys.register",
            .name = "venom",
            .want = "denied.namespace",
        },
        .{ .who = .pane_root, .verb = "keys.register", .name = "user", .want = "denied.namespace" },
        .{
            .who = .pane_root,
            .verb = "keys.register",
            .name = "venomx",
            .want = "denied.namespace",
        },
        .{
            .who = .pane_root,
            .verb = "floats.register",
            .name = "venom.settings",
            .want = "denied.namespace",
        },
        .{
            .who = .pane_root,
            .verb = "floats.register",
            .name = "user.mine",
            .want = "denied.namespace",
        },
    };
    for (cases, 0..) |c, i| {
        if (c.who == .pane_root) d.registry.entries.items[@intCast(pane_id)].grants = &write_root;
        const conn = switch (c.who) {
            .owner => &d.owner,
            .other => &other,
            .pane, .pane_root => &pane,
        };
        // Each table labels its own key.
        const params = if (std.mem.eql(u8, c.verb, "keys.register"))
            try std.fmt.allocPrint(
                a,
                "{{\"name\":\"{s}\",\"binds\":[],\"labels\":[{{\"map\":\"main\"," ++
                    "\"keys\":\"{c}\",\"label\":\"{s}\"}}]}}",
                .{ c.name, @as(u8, 'b') + @as(u8, @intCast(i)), c.name },
            )
        else
            try std.fmt.allocPrint(a, "{{\"name\":\"{s}\",\"width\":\"50%\"}}", .{c.name});
        defer a.free(params);
        try d.expectCode(conn, c.verb, params, c.want);
    }
    try expect(d.product.floats.registeredPreset("venomx.x") == null);
    try d.expectCode(&d.owner, "keys.unregister", "{\"name\":\"venomx\"}", "denied.namespace");

    // The canonical product table example.
    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a s\"," ++
            "\"do\":\"pane.popup\",\"args\":\"{\\\"preset\\\":\\\"venom.settings\\\"," ++
            "\\\"argv\\\":[\\\"venom\\\",\\\"settings\\\"]}\",\"when\":[{\"key\":\"product\"," ++
            "\"value\":\"venom\"}]}],\"labels\":[{\"map\":\"main\",\"keys\":\"a\"," ++
            "\"label\":\"venom\"}],\"bind\":\"daemon\"}",
        "ok",
    );
    try d.expectCode(
        &d.owner,
        "floats.register",
        "{\"name\":\"venom.settings\",\"width\":\"80%\",\"height\":\"80%\",\"bind\":\"daemon\"}",
        "ok",
    );
    {
        var listed = try d.call(&d.owner, "keys.list", "{}");
        defer listed.deinit();
        try expectEqualStrings(
            "pane.popup",
            listedBind(listed.value, "registered", "main", "a s").?.get("do").?.string,
        );
    }
    try expect(d.product.floats.registeredPreset("venom.settings") != null);

    // Neither may remove the owner's table; the owner removes any name.
    try d.expectCode(&other, "keys.unregister", "{\"name\":\"venom\"}", "denied.namespace");
    try d.expectCode(&pane, "keys.unregister", "{\"name\":\"venom\"}", "denied.namespace");
    try d.expectCode(&d.owner, "keys.unregister", "{\"name\":\"venom-os\"}", "ok");
    try d.expectCode(&d.owner, "keys.unregister", "{\"name\":\"venom\"}", "ok");
    try d.expectCode(&d.owner, "keys.unregister", "{\"name\":\"venom\"}", "not_found.keys");
}

test "a desktop with only keys:root, status:root, rules:root and popup:global registers keys, presets and rules, sets status, gets keys.changed, and cannot write a pane" {
    const d = try Daemon.create();
    defer d.destroy();
    var created = try d.call(&d.owner, "session.create", "{\"name\":\"work\"}");
    created.deinit();
    var workspace = try d.call(
        &d.owner,
        "workspace.create",
        "{\"session\":\"s0\",\"argv\":[\"true\"]}",
    );

    defer workspace.deinit();
    const pane_id = workspace.value.object.get("ok").?.object.get("pane").?.string;
    const narrow = [_]g.Grant{
        .{ .right = .write, .scope = "keys:root" },
        .{ .right = .write, .scope = "status:root" },
        .{ .right = .write, .scope = "rules:root" },
        .{ .right = .write, .scope = "popup:global" },
        .{ .right = .spawn, .scope = "popup:global" },
    };

    var desk = d.connection(try d.principal(&narrow, "desk"));
    defer desk.deinit();
    try d.expectCode(
        &desk,
        "keys.register",
        "{\"name\":\"desk\",\"binds\":[],\"labels\":[{\"map\":\"main\",\"keys\":\"y\"," ++
            "\"label\":\"desk\"}]}",
        "ok",
    );

    {
        // keys.changed is on keys:root, which the desktop reads.
        desk.output.clearRetainingCapacity();
        desk.sent = 0;
        const line = try std.fmt.allocPrint(
            a,
            "{{\"id\":900,\"verb\":\"events\",\"params\":{{\"types\":[\"keys.*\"]," ++
                "\"after\":\"{s}:0\",\"follow\":false}}}}",
            .{d.events.source},
        );
        defer a.free(line);
        try d.dispatcher.message(&desk, .{ .ndjson = line });
        try expect(std.mem.indexOf(u8, desk.output.items, "\"type\":\"keys.changed\"") != null);
    }

    try d.expectCode(
        &desk,
        "floats.register",
        "{\"name\":\"desk.big\",\"width\":\"80%\",\"height\":\"80%\",\"bind\":\"connection\"}",
        "ok",
    );

    try d.expectCode(
        &desk,
        "rule.set",
        "{\"id\":\"desk.top\",\"when\":{\"app\":\"htop\"},\"float\":\"desk.big\"}",
        "ok",
    );

    try d.expectCode(&desk, "rule.list", "{}", "ok");
    try d.expectCode(&desk, "rule.clear", "{\"id\":\"desk.top\"}", "ok");
    try d.expectCode(&desk, "status.set", "{\"id\":\"desk.clock\",\"text\":\"12:00\"}", "ok");
    try d.expectCode(&desk, "status.clear", "{\"id\":\"desk.clock\"}", "ok");
    const kill = try std.fmt.allocPrint(a, "{{\"pane\":\"{s}\"}}", .{pane_id});
    defer a.free(kill);
    try d.expectCode(&desk, "pane.kill", kill, "denied.write");
    try d.expectCode(&desk, "session.create", "{\"name\":\"mine\"}", "denied.write");
    try d.expectCode(&desk, "keys.unregister", "{\"name\":\"desk\"}", "ok");
    // Write on the server still covers all three.
    var wide = d.connection(try d.principal(&write_root, "wide"));
    defer wide.deinit();
    try d.expectCode(
        &wide,
        "keys.register",
        "{\"name\":\"wide\",\"binds\":[],\"labels\":[{\"map\":\"main\",\"keys\":\"w\"," ++
            "\"label\":\"wide\"}]}",
        "ok",
    );

    try d.expectCode(&wide, "status.set", "{\"id\":\"wide.x\",\"text\":\"x\"}", "ok");
}

test "with bind=daemon a short-lived principal's table goes when it expires; an owner-registered one stays" {
    const d = try Daemon.create();
    defer d.destroy();
    const id = try d.principal(&write_root, "venom-os");
    var short = d.connection(id);
    defer short.deinit();
    try d.expectCode(
        &short,
        "keys.register",
        "{\"name\":\"venom-os\",\"binds\":[],\"labels\":[{\"map\":\"main\",\"keys\":\"y\"," ++
            "\"label\":\"venom-os\"}],\"bind\":\"daemon\"}",
        "ok",
    );

    try d.expectCode(
        &short,
        "floats.register",
        "{\"name\":\"venom-os.launchpad\",\"width\":\"50%\",\"bind\":\"daemon\"}",
        "ok",
    );

    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[],\"labels\":[{\"map\":\"main\",\"keys\":\"a\"," ++
            "\"label\":\"venom\"}],\"bind\":\"daemon\"}",
        "ok",
    );

    try d.expectCode(
        &d.owner,
        "floats.register",
        "{\"name\":\"venom.settings\",\"width\":\"80%\",\"bind\":\"daemon\"}",
        "ok",
    );

    // Nothing goes before the principal expires.
    try d.product.tick();
    try expectTable(d, &d.owner, "venom-os", true);
    try expect(d.product.floats.registeredPreset("venom-os.launchpad") != null);
    const before = d.events.entries.items.len;
    try expire(d, id);
    try expectTable(d, &d.owner, "venom-os", false);
    try expect(d.product.floats.registeredPreset("venom-os.launchpad") == null);
    try expectEqual(@as(usize, 1), keysChanged(d, before));
    try expectTable(d, &d.owner, "venom", true);
    try expect(d.product.floats.registeredPreset("venom.settings") != null);
}

test "a second keys.register replaces what the name registered: binds gone, source and lifetime are the second caller's, keys.changed once" {
    const d = try Daemon.create();
    defer d.destroy();
    const id = try d.principal(&write_root, "venom");
    var venom = d.connection(id);
    defer venom.deinit();
    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a s\",\"do\":\"zoom\"}," ++
            "{\"map\":\"main\",\"keys\":\"a t\",\"do\":\"lock\"}],\"labels\":[{\"map\":\"main\"," ++
            "\"keys\":\"a\",\"label\":\"venom\"}],\"bind\":\"daemon\"}",
        "ok",
    );

    const before = d.events.entries.items.len;
    try d.expectCode(
        &venom,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a x\",\"do\":\"zoom\"}]," ++
            "\"labels\":[{\"map\":\"main\",\"keys\":\"a\",\"label\":\"venom\"}]," ++
            "\"bind\":\"daemon\"}",
        "ok",
    );

    try expectEqual(@as(usize, 1), keysChanged(d, before));
    {
        var listed = try d.call(&d.owner, "keys.list", "{}");
        defer listed.deinit();
        try expect(listedBind(listed.value, "registered", "main", "a x") != null);
        try expect(listedBind(listed.value, "registered", "main", "a s") == null);
        try expectEqual(id, d.product.keytables.find("venom").?.principal);
    }

    // The other way round: the owner's replacement narrows the table and
    // takes it out of the principal's lifetime.
    const again = d.events.entries.items.len;

    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[],\"labels\":[{\"map\":\"main\",\"keys\":\"v\"," ++
            "\"label\":\"venom\"}],\"bind\":\"daemon\"}",
        "ok",
    );

    try expectEqual(@as(usize, 1), keysChanged(d, again));
    {
        const r = d.product.keytables.find("venom").?;
        try expectEqual(@as(usize, 0), r.reg.binds.len);
        try expectEqual(g.owner, r.principal);
        try expectEqualStrings("v", r.reg.labels[0].keys);
    }

    try expire(d, id);
    try expectTable(d, &d.owner, "venom", true);

    // A principal that replaces the owner's table takes its lifetime, and
    // the presets it registers follow.
    const next = try d.principal(&write_root, "venom");
    var venom2 = d.connection(next);
    defer venom2.deinit();
    try d.expectCode(
        &d.owner,
        "floats.register",
        "{\"name\":\"venom.settings\",\"width\":\"80%\",\"bind\":\"daemon\"}",
        "ok",
    );
    try d.expectCode(
        &venom2,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[],\"labels\":[{\"map\":\"main\",\"keys\":\"a\"," ++
            "\"label\":\"venom\"}],\"bind\":\"daemon\"}",
        "ok",
    );
    try d.expectCode(
        &venom2,
        "floats.register",
        "{\"name\":\"venom.settings\",\"width\":\"50%\",\"bind\":\"daemon\"}",
        "ok",
    );
    try expire(d, next);
    try expectTable(d, &d.owner, "venom", false);
    try expect(d.product.floats.registeredPreset("venom.settings") == null);
}

/// A scene whose screen, `cols` by 24, has not seen the log yet.
fn unsynced(cols: u16) harness.Scene.Options {
    return .{ .size = .{ .cols = cols, .rows = 24 }, .sync = false };
}

/// Sync the scene's screen and apply the server's key binds: one workspace
/// of two panes side by side (p0, p1), with p0 focused.
fn applyKeys(scene: *harness.Scene) !void {
    const c = &scene.screen;
    try c.sync(scene.d);
    try c.app.requestKeys();
    try harness.answer(scene.d, &scene.d.owner, &c.app, .{});
    try live(&c.app, "p0", "");
    try live(&c.app, "p1", "");
    try expectEqualStrings("p0", c.app.focus.?);
}

/// A scene `cols` wide with the server's key binds applied (`applyKeys`).
fn leaderScene(cols: u16) !harness.Scene {
    var scene = try harness.Scene.initWith(unsynced(cols));
    errdefer scene.deinit();
    try applyKeys(&scene);
    return scene;
}

fn tickAt(app: *App, now: i64) void {
    app.fixed_now = now;
    app.tick();
}

test "a key within the delay runs with no popup; otherwise the popup appears, stays and lists active tables with labels and groups" {
    var scene = try harness.Scene.initWith(unsynced(120));
    defer scene.deinit();
    const d = scene.d;
    // `when` matches nothing yet; `plain` is always active.
    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"v s\",\"do\":\"zoom\"," ++
            "\"label\":\"settings\",\"when\":[{\"key\":\"thread\",\"value\":\"t7\"}]}]," ++
            "\"labels\":[{\"map\":\"main\",\"keys\":\"v\",\"label\":\"venom\"}]," ++
            "\"bind\":\"daemon\"}",
        "ok",
    );

    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"plain\",\"binds\":[{\"map\":\"main\",\"keys\":\"y a s\",\"do\":\"zoom\"," ++
            "\"label\":\"stop\"},{\"map\":\"main\",\"keys\":\"y u\",\"do\":\"lock\"}]," ++
            "\"labels\":[{\"map\":\"main\",\"keys\":\"y\",\"label\":\"tools\"}," ++
            "{\"map\":\"main\",\"keys\":\"y a\",\"label\":\"agents\"}],\"bind\":\"daemon\"}",
        "ok",
    );

    try applyKeys(&scene);
    const c = &scene.screen;
    const delay = (keys.Config{}).menu_delay_ms;
    try expectEqual(@as(u32, 600), delay);
    // Faster than the delay: `l` runs and nothing was ever drawn.
    tickAt(&c.app, 1000);
    _ = try c.app.feedInput("\x02");
    tickAt(&c.app, 1000);
    try expectEqual(@as(?i64, 1000 + delay), c.app.nextWake());
    tickAt(&c.app, 1000 + delay - 1);
    try expect(!c.app.popup.visible());
    _ = try c.app.feedInput("l");
    tickAt(&c.app, 1000 + delay + 1000);
    try expect(!c.app.popup.visible());
    try expectEqual(@as(?i64, null), c.app.nextWake());
    const none = try c.drawn();
    defer a.free(none);
    try expect(std.mem.indexOf(u8, none, "send prefix") == null);
    try expectEqualStrings("p1", c.app.focus.?);
    // Slower: it comes up by itself, then stays until a key, with no wakeups.
    tickAt(&c.app, 5000);
    _ = try c.app.feedInput("\x02");
    tickAt(&c.app, 5000);
    c.app.dirty = false;
    tickAt(&c.app, 5000 + delay);
    try expect(c.app.popup.visible() and c.app.dirty);
    try expectEqual(@as(?i64, null), c.app.nextWake());
    tickAt(&c.app, 5000 + delay + 3600 * 1000);
    try expect(c.app.popup.visible() and c.app.leaderPending());
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const root = try c.app.overlayModel(arena.allocator());
    try expectEqualStrings("ctrl+b", root.title);
    try expect(tableGroup(root, "v") == null); // not active
    // Declared, it stays listed with its label, dimmed.
    try expect(popupRow(root, "v").?.dim);
    try expectEqualStrings("venom", popupRow(root, "v").?.label);
    try expectEqualStrings("tools", tableGroup(root, "y").?.label);
    try expectEqualStrings("send leader", popupRow(root, "ctrl+b").?.label);
    const shown = try c.drawn();
    defer a.free(shown);
    try expect(std.mem.indexOf(u8, shown, "╭─ ctrl+b ─") != null);
    try expect(std.mem.indexOf(u8, shown, "send leader") != null);
    // Down a level it stays up at once, with the group's label.
    _ = try c.app.feedInput("y");
    tickAt(&c.app, 5000 + delay + 3600 * 1000 + 1);
    try expect(c.app.popup.visible());
    const level = try c.app.overlayModel(arena.allocator());
    try expectEqualStrings("ctrl+b › tools", level.title);
    try expectEqualStrings("agents", popupRow(level, "a").?.label);
    try expect(popupRow(level, "a").?.more);
    try expectEqualStrings("lock", popupRow(level, "u").?.label);
    _ = try c.app.feedInput("a");
    tickAt(&c.app, 5000 + delay + 3600 * 1000 + 2);
    try expectEqualStrings(
        "ctrl+b › tools › agents",
        (try c.app.overlayModel(arena.allocator())).title,
    );

    // A tag activates the table on the next leader.
    _ = try c.app.feedInput("\x1b");
    try c.app.flushEscape();
    tickAt(&c.app, 9000);
    try expect(!c.app.popup.visible());
    try d.ok(
        &d.owner,
        "pane.tag",
        "{\"pane\":\"p1\",\"set\":[{\"key\":\"thread\",\"value\":\"t7\"}]}",
    );

    try c.sync(d);
    _ = try c.app.feedInput("\x02");
    tickAt(&c.app, 9000);
    tickAt(&c.app, 9000 + delay);
    try expect(c.app.popup.visible() and c.app.leaderPending());
    try expectEqualStrings(
        "venom",
        tableGroup(try c.app.overlayModel(arena.allocator()), "v").?.label,
    );
}

test "esc cancels, backspace goes up a level, and an unbound key reaches neither the pane nor a binding" {
    var scene = try harness.Scene.initWith(unsynced(120));
    defer scene.deinit();
    const d = scene.d;
    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"plain\",\"binds\":[{\"map\":\"main\",\"keys\":\"y a s\",\"do\":\"zoom\"}]," ++
            "\"labels\":[{\"map\":\"main\",\"keys\":\"y\",\"label\":\"plain\"}]," ++
            "\"bind\":\"daemon\"}",
        "ok",
    );

    try applyKeys(&scene);
    const c = &scene.screen;
    const p0 = c.app.pane("p0").?;
    // `esc` from the root, one byte at a time as a terminal sends it.
    _ = try c.app.feedInput("\x02");
    try expectEqual(@as(usize, 0), try c.app.feedInput("\x1b"));
    try c.app.flushEscape();
    try expect(!c.app.leaderPending());
    // `esc` from two levels down.
    _ = try c.app.feedInput("\x02ya");
    try expectEqual(@as(usize, 2), @as(usize, c.app.keyboard.router.seq.len));
    try c.app.flushEscape();
    try expect(!c.app.leaderPending());
    // `backspace` up one level at a time, then out from the root.
    _ = try c.app.feedInput("\x02ya\x7f");
    try expectEqual(@as(usize, 1), @as(usize, c.app.keyboard.router.seq.len));
    _ = try c.app.feedInput("\x7f");
    try expectEqual(@as(usize, 0), @as(usize, c.app.keyboard.router.seq.len));
    try expect(c.app.leaderPending());
    _ = try c.app.feedInput("\x7f");
    try expect(!c.app.leaderPending());
    // Unbound at the root and under a prefix: swallowed, with no message.
    _ = try c.app.feedInput("\x02?");
    try c.app.flushEscape();
    for ([_][]const u8{ "\x02Y", "\x02yq", "\x02yaq" }) |bytes| {
        _ = try c.app.feedInput(bytes);
        try expect(!c.app.leaderPending());
        try expectInput(p0, "");
        try expectEqual(@as(usize, 0), c.app.requests.items.len);
        try expectEqualStrings("", c.app.message.items);
        try expect(c.app.zoom == null);
    }

    // After a cancel, keys go to the pane again.
    _ = try c.app.feedInput("y");
    try expectInput(p0, "y");
    // `esc` clears this screen's selection from any level.
    const select = struct {
        fn f(p: *PaneView) void {
            p.selection = .{
                .epoch = 0,
                .anchor = .{ .row = 0, .col = 0 },
                .head = .{ .row = 0, .col = 1 },
            };
        }
    }.f;

    for ([_][]const u8{ "\x02", "\x02y", "\x02ya" }) |bytes| {
        select(p0);
        _ = try c.app.feedInput(bytes);
        try expect(c.app.leaderPending() and p0.selection != null);
        try c.app.flushEscape();
        try expect(!c.app.leaderPending());
        try expect(p0.selection == null);
    }

    // `backspace` and an unbound key leave it alone.
    select(p0);
    _ = try c.app.feedInput("\x02\x7f\x02Y");
    try expect(p0.selection != null);
}

test "h j k l and the arrows move focus alike and share popup rows" {
    var scene = try harness.Scene.initWith(unsynced(121));
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    // p0 on the left; p1 above p3 on the right.
    try d.ok(&d.owner, "pane.split", "{\"pane\":\"p1\",\"axis\":\"rows\",\"argv\":[\"true\"]}");
    try c.sync(d);
    try c.app.requestKeys();
    try harness.answer(d, &d.owner, &c.app, .{});
    for ([_][]const u8{ "p0", "p1", "p3" }) |id| try live(&c.app, id, "");
    const legacy = [4][]const u8{ "h", "j", "k", "l" };
    const arrows = [4][]const u8{ "\x1b[D", "\x1b[B", "\x1b[A", "\x1b[C" };
    const kitty = [4][]const u8{ "\x1b[1;1D", "\x1b[1;1B", "\x1b[1;1A", "\x1b[1;1C" };
    for ([_]*const [4][]const u8{ &legacy, &arrows, &kitty }) |k| {
        const press = struct {
            fn f(app: *App, key: []const u8) !void {
                _ = try app.feedInput("\x02");
                _ = try app.feedInput(key);
            }
        }.f;
        const left, const down, const up, const right = k.*;
        // Back to p0 from wherever the last round ended.
        try press(&c.app, left);
        try expectEqualStrings("p0", c.app.focus.?);
        // An edge keeps focus.
        try press(&c.app, left);
        try expectEqualStrings("p0", c.app.focus.?);
        try press(&c.app, up);
        try expectEqualStrings("p0", c.app.focus.?);
        try press(&c.app, right);
        try expectEqualStrings("p1", c.app.focus.?);
        try press(&c.app, down);
        try expectEqualStrings("p3", c.app.focus.?);
        try press(&c.app, up);
        try expectEqualStrings("p1", c.app.focus.?);
        for ([_][]const u8{ "p0", "p1", "p3" }) |id| try expectInput(c.app.pane(id).?, "");
    }

    // Moving out of a zoomed pane ends the zoom, since the target would be hidden.
    _ = try c.app.feedInput("\x02z\x02h");
    try expectEqualStrings("p0", c.app.focus.?);
    try expect(c.app.zoom == null);
    // One popup row per direction, in the built-in table's order.
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    _ = try c.app.feedInput("\x02");
    const root = try c.app.overlayModel(arena.allocator());
    const move = root.groups[0].rows;
    try expectEqualStrings("h ←", move[0].keys);
    try expectEqualStrings("focus left", move[0].label);
    try expectEqualStrings("j ↓", move[1].keys);
    try expectEqualStrings("k ↑", move[2].keys);
    try expectEqualStrings("l →", move[3].keys);
    // `[` is copy mode, and the old keys are gone.
    try expectEqualStrings("copy mode", popupRow(root, "[").?.label);
    for ([_][]const u8{
        "o",
        "O",
        "%",
        "\"",
        "v",
        "u",
    }) |key| try expect(popupRow(root, key) == null);

    try c.app.flushEscape();
}

fn keysRow(app: *const App, id: []const u8) ?[]const u8 {
    for (app.picker.?.items.items) |i| if (std.mem.eql(u8, i.id, id)) return i.label;
    return null;
}

fn keysLabel(app: *const App, label: []const u8) bool {
    for (app.picker.?.items.items) |i| if (std.mem.eql(u8, i.label, label)) return true;
    return false;
}

test "leader ? lists every active key; typing filters fuzzily, enter types the keys, esc closes" {
    var scene = try harness.Scene.initWith(unsynced(120));
    defer scene.deinit();
    const d = scene.d;
    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"v d\",\"do\":\"zoom\"," ++
            "\"label\":\"diff\"}],\"labels\":[{\"map\":\"main\",\"keys\":\"v\"," ++
            "\"label\":\"venom\"}],\"bind\":\"daemon\"}",
        "ok",
    );

    try applyKeys(&scene);
    const c = &scene.screen;
    const p0 = c.app.pane("p0").?;
    // `?` from the open root popup: leader mode ends and the list opens.
    tickAt(&c.app, 1000);
    _ = try c.app.feedInput("\x02");
    tickAt(&c.app, 1000);
    tickAt(&c.app, 1600);
    try expect(c.app.popup.visible());
    _ = try c.app.feedInput("?");
    tickAt(&c.app, 1601);
    try expect(!c.app.leaderPending() and !c.app.popup.visible());
    try expect(c.app.picker.?.kind == .keys);
    // Rows with one label fold into one (`1-9 workspace n`).
    try expect(c.app.picker.?.shown.items.len < c.app.picker.?.items.items.len);
    // Every level and table, with the group path before the label.
    try expectEqualStrings("focus left", keysRow(&c.app, "h").?);
    try expect(keysLabel(&c.app, "resize › narrower"));
    try expectEqualStrings("workspaces › workspaces", keysRow(&c.app, "w w").?);
    try expectEqualStrings("sessions › close session", keysRow(&c.app, "s x").?);
    try expectEqualStrings("venom › diff", keysRow(&c.app, "v d").?);
    try expectEqualStrings("every key", keysRow(&c.app, "?").?);
    // Sending the leader to the pane is no pick; the leader itself is.
    try expect(!keysLabel(&c.app, "send leader"));
    const listed = try c.drawn();
    defer a.free(listed);
    try expect(std.mem.indexOf(u8, listed, "type to filter") != null);
    try expect(std.mem.indexOf(u8, listed, "focus") != null);
    // More rows than fit: the selection scrolls into view.
    _ = try c.app.feedInput("\x1b[A");
    const bottom = c.app.picker.?.current().?.label;
    const last = try c.drawn();
    defer a.free(last);
    try expect(std.mem.indexOf(u8, last, bottom) != null);
    _ = try c.app.feedInput("\x1b[B");
    try expectEqual(@as(usize, 0), c.app.picker.?.selected);
    // Typing filters; `j`, `k` and `q` are text here, not moves.
    _ = try c.app.feedInput("venomdiff");
    try expectEqualStrings("venomdiff", c.app.picker.?.query.items);
    try expectEqualStrings("v d", c.app.picker.?.current().?.id);
    _ = try c.app.feedInput("qjk");
    try expectEqual(@as(usize, 0), c.app.picker.?.shown.items.len);
    try expect(c.app.picker.?.current() == null);
    const none = try c.drawn();
    defer a.free(none);
    try expect(std.mem.indexOf(u8, none, "no match") != null);
    // Enter with nothing listed does nothing.
    _ = try c.app.feedInput("\r");
    try expect(c.app.picker != null);
    _ = try c.app.feedInput("\x7f\x7f\x7f");
    try expectEqualStrings("venomdiff", c.app.picker.?.query.items);
    try expectEqual(@as(usize, 1), c.app.picker.?.shown.items.len);
    // Terms match apart, in any field: keys or label. (ctrl+u scrolls
    // this list, so backspace clears it.)
    _ = try c.app.feedInput("\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7f");

    try expectEqual(@as(usize, 0), c.app.picker.?.query.items.len);
    _ = try c.app.feedInput("resize narrower");
    try expectEqualStrings("resize › narrower", c.app.picker.?.current().?.label);
    try expectInput(p0, "");
    // Enter types the keys after the leader.
    _ = try c.app.feedInput(
        "\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7f\x7fshow or hide\r",
    );

    try expect(c.app.picker == null);
    try expect(c.app.overlays.floats_hidden);
    try expect(!c.app.leaderPending());
    // `esc` closes the list and sends nothing.
    _ = try c.app.feedInput("\x02?");
    try expect(c.app.picker != null);
    try c.app.flushEscape();
    try expect(c.app.picker == null);
    try expectInput(p0, "");
}

test "every key folds a run into one row that arrows open; the which-key line shows only the path" {
    var scene = try leaderScene(120);
    defer scene.deinit();
    const c = &scene.screen;
    try c.app.run(.{ .local = .all_keys });
    const p = &c.app.picker.?;
    var digits: ?usize = null;
    var moves: ?usize = null;
    for (p.shown.items, 0..) |i, at| {
        const it = p.items.items[i];
        try expect(!std.mem.eql(u8, it.id, "alt+2"));
        if (std.mem.eql(u8, it.id, "alt+1-9")) digits = at;
        if (std.mem.eql(u8, it.id, "alt+shift+1-9")) moves = at;
    }

    const fold_row = p.shown.items[digits.?];
    try expectEqual(@as(usize, 9), p.items.items[fold_row].folds);
    try expectEqualStrings("workspace n", p.items.items[p.shown.items[digits.?]].label);
    // The shifted digits' second spelling (`alt+!`) is inside the fold.
    try expectEqual(@as(usize, 18), p.items.items[p.shown.items[moves.?]].folds);
    const closed = p.shown.items.len;
    p.selected = digits.?;
    _ = try c.app.feedInput("\x1b[C");
    try expectEqual(closed + 9, c.app.picker.?.shown.items.len);
    try expectEqualStrings("alt+1-9", c.app.picker.?.current().?.id);
    _ = try c.app.feedInput("\x1b[B");
    try expectEqualStrings("alt+1", c.app.picker.?.current().?.id);
    _ = try c.app.feedInput("\x1b[D");
    try expectEqual(closed, c.app.picker.?.shown.items.len);
    try expectEqualStrings("alt+1-9", c.app.picker.?.current().?.id);
    // A query that matches one key of a closed fold lists that key.
    _ = try c.app.feedInput("alt+3");
    const q = &c.app.picker.?;
    try expect(!q.items.items[fold_row].open);
    try expectEqualStrings("alt+3", q.current().?.id);
    try expect(q.current().?.fold != null);
    for (q.shown.items) |i| try expect(!std.mem.eql(u8, q.items.items[i].id, "alt+1-9"));
    try c.app.flushEscape();
    try expect(c.app.picker == null);
    // A key action's prompt row shows its key at the right, not `local`.
    try c.app.run(.{ .local = .command_prompt });
    _ = try c.app.feedInput("zoom");
    const zoom = try c.drawn();
    defer a.free(zoom);
    var rows = std.mem.splitScalar(u8, zoom, '\n');
    const zoom_row = while (rows.next()) |r| {
        if (std.mem.indexOf(u8, r, "zoom the focused pane") != null) break r;
    } else return error.TestUnexpectedResult;

    try expect(std.mem.indexOf(u8, zoom_row, "alt+z") != null);
    try expect(std.mem.indexOf(u8, zoom_row, "local") == null);
    try c.app.flushEscape();
    // The prompt lists verbs under their own heading.
    try c.app.run(.{ .local = .command_prompt });
    _ = try c.app.feedInput("pane.s");
    const verbs = try c.drawn();
    defer a.free(verbs);
    try expect(std.mem.indexOf(u8, verbs, "─ verbs") != null);
    try expect(std.mem.indexOf(u8, verbs, "pane.split") != null);
    try c.app.flushEscape();
    try expect(c.app.prompt.line == null);
    // With the which-key box open the key line names the path, not the keys.
    tickAt(&c.app, 1000);
    _ = try c.app.feedInput("\x02");
    tickAt(&c.app, 1000);
    tickAt(&c.app, 1600);
    try expect(c.app.popup.visible());
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const line = try c.app.keyLine(arena.allocator());
    try expectEqualStrings("leader", line.name.?);
    try expectEqual(@as(usize, 1), line.hints.len);
    try expectEqualStrings("ctrl+b", line.hints[0].keys);
    try expectEqualStrings("esc", line.right.?.keys);
}

test "the built-in map: leader keys, numbered workspaces, close-pane, no other program's levels" {
    var scene = try leaderScene(120);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    // venomx alone names no level for another program.
    for (c.app.keyboard.map.keymap.levels) |l| for ([_][]const u8{
        "agent",
        "task",
        "new",
        "this pane",
    }) |word| try expect(!std.mem.eql(u8, l.label, word));

    // A registered bind may take a built-in key: it beats the built-in one.
    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"root\",\"keys\":\"mod+z\",\"do\":\"detach\"}]}",
        "ok",
    );

    {
        var listed = try d.call(&d.owner, "keys.list", "{}");
        defer listed.deinit();
        try expectEqualStrings(
            "overridden",
            listedBind(listed.value, "builtin", "root", "alt+z").?.get("state").?.string,
        );
    }

    try d.expectCode(&d.owner, "keys.unregister", "{\"name\":\"venom\"}", "ok");
    // `1`-`9` pick workspaces by number; one nobody uses is created empty.
    try expectEqualStrings("w0", c.app.active.?);
    _ = try c.app.feedInput("\x022");
    try expectEqualStrings("w1", c.app.active.?);
    _ = try c.app.feedInput("\x021");
    try expectEqualStrings("w0", c.app.active.?);
    _ = try c.app.feedInput("\x029");
    try expectEqualStrings("w0", c.app.active.?);
    const visit = c.app.requests.pop().?;
    defer a.free(visit.params);
    try expectEqualStrings("workspace.create", visit.verb);
    try expect(std.mem.indexOf(u8, visit.params, "\"number\":9") != null);
    _ = c.app.pending.pop();
    // `|` and `-` split; `x` kills and removes the focused pane.
    try live(&c.app, "p0", "");
    _ = try c.app.feedInput("\x02|\x02-\x02x");
    try expectEqual(@as(usize, 3), c.app.requests.items.len);
    try expectEqualStrings("pane.split", c.app.requests.items[0].verb);
    try expect(std.mem.indexOf(u8, c.app.requests.items[0].params, "\"axis\":\"cols\"") != null);
    try expectEqualStrings("pane.split", c.app.requests.items[1].verb);
    try expect(std.mem.indexOf(u8, c.app.requests.items[1].params, "\"axis\":\"rows\"") != null);
    try expectEqualStrings("pane.kill", c.app.requests.items[2].verb);
    try expectEqualStrings("{\"pane\":\"p0\",\"remove\":true}", c.app.requests.items[2].params);
}

const KeysOnly = struct { keys: keys.Config = .{} };
const policies = [_]cfg.FieldPolicy{};
const KeyStore = cfg.Store(KeysOnly, &policies);

fn validateKeys(c: KeysOnly) ?cfg.Validation {
    return keys.validation(c.keys, .merged);
}

fn validateKeysLayer(c: KeysOnly, source: cfg.Source) ?cfg.Validation {
    return keys_registry.layerConflict(c.keys, source);
}

fn writeFile(dir: std.Io.Dir, name: []const u8, bytes: []const u8) !void {
    try dir.writeFile(std.testing.io, .{ .sub_path = name, .data = bytes });
}

test "a popup closing during leader mode hands the sequence to the pane focus returns to" {
    var scene = try leaderScene(120);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const app = &c.app;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const x = arena.allocator();
    try d.ok(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a s\",\"exec\":[\"venom\"," ++
            "\"settings\",\"--pane\",\"{pane}\"],\"when\":[{\"key\":\"thread\"," ++
            "\"value\":\"t7\"}]}],\"labels\":[{\"map\":\"main\",\"keys\":\"a\"," ++
            "\"label\":\"venom\"}],\"bind\":\"daemon\"}",
    );
    try d.ok(
        &d.owner,
        "pane.tag",
        "{\"pane\":\"p0\",\"set\":[{\"key\":\"thread\",\"value\":\"t7\"}]}",
    );
    try c.sync(d);
    try harness.answer(d, &d.owner, app, .{});
    // A popup takes the focus, and the leader arrives before it has closed.
    try app.runTarget(try verbTarget("pane.popup", "{\"argv\":[\"true\"]}"));
    try harness.answer(d, &d.owner, app, .{});
    try c.sync(d);
    try expectEqualStrings("p3", app.focus.?);
    _ = try app.feedInput("\x02");
    try expect(app.leaderPending());
    try expect(tableGroup(try app.overlayModel(x), "a") == null);
    // It closes during leader mode: the rows and the next keys are p0's.
    d.product.pane("p3").?.pane.status = .{ .code = 0 };
    try d.ok(&d.owner, "pane.remove", "{\"pane\":\"p3\"}");
    try c.sync(d);
    try expectEqualStrings("p0", app.focus.?);
    try expect(app.leaderPending() and app.dirty);
    try expectEqualStrings("venom", tableGroup(try app.overlayModel(x), "a").?.label);
    _ = try app.feedInput("as");
    try expect(!app.leaderPending());
    try expectEqual(@as(usize, 1), app.execs.items.len);
    try expectEqualStrings("p0", app.execs.items[0].argv[3]);
    try expectInput(app.pane("p0").?, "");

    // Focus moves to a pane without the table inside it: the typed keys no
    // longer resolve, so leader mode ends and the next key is the pane's.
    _ = try app.feedInput("\x02a");
    try expect(app.leaderPending());
    const right = app.pane("p1").?;
    const click = try std.fmt.allocPrint(
        x,
        "\x1b[<0;{d};{d}M",
        .{ right.rect.x + 2, right.rect.y + 2 },
    );
    _ = try app.feedInput(click);
    try expectEqualStrings("p1", app.focus.?);
    try expect(!app.leaderPending());
    _ = try app.feedInput("s");
    try expectEqual(@as(usize, 1), app.execs.items.len);
    try expectInput(right, "s");
}

/// The config key tests' opening, in a temp dir: a defaults file (venom-os)
/// binding `a x`, a user file binding `mod+z`, `d`, `a y` and a leader that
/// needs the Kitty keyboard protocol, their store as the daemon's key
/// source, venom (write and read anywhere), and a dispatcher that serves
/// `config.*` too. Init it in place.
const KeyFiles = struct {
    tmp: std.testing.TmpDir,
    store: KeyStore,
    layers: keys_registry.KeyLayers(KeyStore),
    d: *Daemon,
    venom: proto.Connection,
    bindings: []proto.Binding,
    dispatcher: proto.Dispatcher,

    const schema = cfg.mergeWith(manifest.core_model, .{ .errors = &keys_registry.config_errors });

    fn init(self: *KeyFiles) !void {
        self.tmp = std.testing.tmpDir(.{});
        errdefer self.tmp.cleanup();
        try self.write("defaults.json",
            \\{ "keys": { "main": { "a x": "zoom" } } }
        );
        try self.write("config.json",
            \\{ "keys": { "leader": "ctrl+shift+a", "root": { "mod+z": "detach" }, "main": { "d": "zoom", "a y": "lock" } } }
        );
        const base = try self.tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
        defer a.free(base);
        const user = try std.fs.path.join(a, &.{ base, "config.json" });
        defer a.free(user);
        const defaults = try std.fs.path.join(a, &.{ base, "defaults.json" });
        defer a.free(defaults);
        self.store = try KeyStore.init(a, .{
            .io = std.testing.io,
            .path = user,
            .defaults = &.{defaults},
            .validate = validateKeys,
            .validate_layer = validateKeysLayer,
        });
        errdefer self.store.deinit();
        self.layers = .{ .store = &self.store };
        self.d = try Daemon.create();
        errdefer self.d.destroy();
        self.d.product.keytables.source = self.layers.source();
        const grants = [_]g.Grant{
            .{ .right = .write, .scope = "*" },
            .{ .right = .read, .scope = "*" },
        };
        self.venom = self.d.connection(try self.d.principal(&grants, "venom"));
        errdefer self.venom.deinit();
        const events: proto.Binding = .{
            .verb = "events",
            .handler = proto.VerbHandler.init(&self.d.events),
        };
        self.bindings = try a.dupe(
            proto.Binding,
            &(self.d.product.bindings() ++ .{events} ++ self.store.bindings()),
        );
        errdefer a.free(self.bindings);
        self.dispatcher = try proto.Dispatcher.init(a, &schema, self.bindings, .{}, null);
    }

    fn deinit(self: *KeyFiles) void {
        self.dispatcher.deinit();
        a.free(self.bindings);
        self.venom.deinit();
        self.d.destroy();
        self.store.deinit();
        self.tmp.cleanup();
    }

    fn write(self: *KeyFiles, name: []const u8, bytes: []const u8) !void {
        try writeFile(self.tmp.dir, name, bytes);
    }

    /// One `config.*` request as the owner; returns the parsed reply.
    fn call(self: *KeyFiles, verb: []const u8, params: []const u8) !std.json.Parsed(Value) {
        const conn = &self.d.owner;
        conn.output.clearRetainingCapacity();
        conn.sent = 0;
        const line = try std.fmt.allocPrint(
            a,
            "{{\"id\":1,\"verb\":\"{s}\",\"params\":{s}}}",
            .{ verb, params },
        );
        defer a.free(line);
        try self.dispatcher.message(conn, .{ .ndjson = line });
        return std.json.parseFromSlice(Value, a, std.mem.trimEnd(u8, conn.output.items, "\n"), .{});
    }

    /// venom's table under `a`: `a y` under the user's, and `a a`.
    fn registerVenom(self: *KeyFiles) !std.json.Parsed(Value) {
        return harness.okValue(
            self.d,
            &self.venom,
            "keys.register",
            "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a y\",\"do\":\"zoom\"}," ++
                "{\"map\":\"main\",\"keys\":\"a a\",\"do\":\"zoom\"}]," ++
                "\"labels\":[{\"map\":\"main\",\"keys\":\"a\",\"label\":\"venom\"}]}",
        );
    }
};

/// Fail unless `r` is an `invalid_params.key_conflict` on `key` for `why`,
/// from `source` when given.
fn expectConflict(
    r: std.json.Parsed(Value),
    key: []const u8,
    why: []const u8,
    source: ?[]const u8,
) !void {
    const e = r.value.object.get("error").?.object;
    try expectEqualStrings("invalid_params.key_conflict", e.get("code").?.string);
    const data = e.get("data").?.object;
    try expectEqualStrings(key, data.get("key").?.string);
    try expectEqualStrings(why, data.get("why").?.string);
    if (source) |want| try expectEqualStrings(want, data.get("source").?.string);
}

test "a product's bind under one the user file binds is registered and reported shadowed by config" {
    var f: KeyFiles = undefined;
    try f.init();
    defer f.deinit();
    var registered = try f.registerVenom();
    defer registered.deinit();
    const shadowed = registered.value.object.get("ok").?.object.get("shadowed").?.array.items;
    try expectEqual(@as(usize, 1), shadowed.len);
    try expectEqualStrings("a y", shadowed[0].object.get("keys").?.string);
    try expectEqualStrings("config", shadowed[0].object.get("by_source").?.string);
}

test "binds that only override across layers pass config check; doctor warns of the overrides and of a leader that needs the Kitty protocol" {
    var f: KeyFiles = undefined;
    try f.init();
    defer f.deinit();
    var registered = try f.registerVenom();
    registered.deinit();
    var r = try f.call("config.check", "{}");
    defer r.deinit();
    try expect(r.value.object.get("ok").?.object.get("valid").?.bool);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    // The store merges the files per bind and says which the defaults gave.
    const merged = try f.layers.source().layers(arena.allocator());
    try expectEqual(@as(usize, 3), merged.config.main.entries.len);
    try expectEqual(@as(usize, 1), merged.defaults.len);
    try expectEqualStrings("main.\"a x\"", merged.defaults[0]);
    // Overrides warn (built-in `mod+z`, venom's `a y`), no conflicts, and the
    // leader, a root bind, needs the Kitty protocol.
    var report: cli.doctor.Report = .{ .arena = arena.allocator(), .tool = "venomx" };
    try keys_registry.doctor(&report, &f.d.product);
    try expectEqual(@as(usize, 4), report.results.items.len);
    for (report.results.items) |x| {
        const want: cli.doctor.Status = if (std.mem.eql(u8, x.id, "keys.conflicts")) .ok else .warn;
        try expectEqual(want, x.status);
        if (std.mem.eql(u8, x.id, "keys.shadowed")) {
            for ([_][]const u8{ "builtin \"alt+z\"", "venom \"a y\"" }) |name|
                try expect(std.mem.indexOf(u8, x.message, name) != null);
        }
        if (std.mem.eql(u8, x.id, "keys.kitty"))
            try expect(std.mem.indexOf(u8, x.message, "ctrl+shift+a") != null);
    }
}

test "the built-in root binds need no keyboard protocol" {
    const d = try Daemon.create();
    defer d.destroy();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var report: cli.doctor.Report = .{ .arena = arena.allocator(), .tool = "venomx" };
    try keys_registry.doctor(&report, &d.product);
    try expectEqualStrings("keys.kitty", report.results.items[2].id);
    try expectEqual(cli.doctor.Status.ok, report.results.items[2].status);
    try expectEqualStrings("leader ctrl+b", report.results.items[3].message);
}

test "an overlap in one user file fails config check and config reload as invalid_params.key_conflict naming both; reload keeps the active config" {
    var f: KeyFiles = undefined;
    try f.init();
    defer f.deinit();
    try f.write("config.json",
        \\{ "keys": { "main": { "g": "zoom", "g g": "lock" } } }
    );
    for ([_][]const u8{ "config.check", "config.reload" }) |verb| {
        var r = try f.call(verb, "{}");
        defer r.deinit();
        try expectConflict(r, "keys.main.\"g g\"", "overlaps \"g\"", "user");
    }
    try expect(f.store.current().keys.main.get("d") != null);
}

test "an unknown action fails config check, naming its bind" {
    var f: KeyFiles = undefined;
    try f.init();
    defer f.deinit();
    try f.write("config.json",
        \\{ "keys": { "root": { "mod+x": "rm-rf" } } }
    );
    var r = try f.call("config.check", "{}");
    defer r.deinit();
    const e = r.value.object.get("error").?.object;
    try expectEqualStrings("keys.root.\"mod+x\"", e.get("data").?.object.get("key").?.string);
}

test "config set of an overlapping candidate fails as invalid_params.key_conflict and leaves the file as it was" {
    var f: KeyFiles = undefined;
    try f.init();
    defer f.deinit();
    try f.write("config.json", "{}");
    var r = try f.call(
        "config.set",
        "{\"key\":\"keys.main\",\"value\":\"{\\\"x\\\":\\\"zoom\\\",\\\"x y\\\":\\\"lock\\\"}\"}",
    );
    defer r.deinit();
    try expectConflict(r, "keys.main.\"x y\"", "overlaps \"x\"", null);
    const kept = try f.tmp.dir.readFileAlloc(std.testing.io, "config.json", a, .limited(1 << 16));
    defer a.free(kept);
    try expectEqualStrings("{}", kept);
}

test "an overlap inside the defaults file is reported on defaults" {
    var f: KeyFiles = undefined;
    try f.init();
    defer f.deinit();
    try f.write("defaults.json",
        \\{ "keys": { "maps": { "git": { "c": "zoom", "c x": "lock" } } } }
    );
    var r = try f.call("config.check", "{}");
    defer r.deinit();
    try expectConflict(r, "keys.maps.\"git\".\"c x\"", "overlaps \"c\"", "defaults");
    try std.testing.expectError(error.InvalidConfig, f.store.check());
}

test "the popup in a frame: covered panes redraw in full, others patch, and it goes with leader mode" {
    var scene = try leaderScene(120);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const app = &c.app;
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var surface = try @import("venom-term").Surface.init(a, app.cols, app.rows);
    defer surface.deinit(&out.writer);
    try app.render(&surface);
    // A small popup: one short group, at the bottom left, over p0 only.
    try d.ok(
        &d.owner,
        "keys.register",
        "{\"name\":\"plain\",\"binds\":[{\"map\":\"main\",\"keys\":\"y u\",\"do\":\"lock\"}]," ++
            "\"labels\":[{\"map\":\"main\",\"keys\":\"y\",\"label\":\"plain\"}]," ++
            "\"bind\":\"daemon\"}",
    );

    try c.sync(d);
    try harness.answer(d, &d.owner, app, .{});
    _ = try app.feedInput("\x02y");
    tickAt(app, 1000);
    tickAt(app, 1600);
    try expect(app.popup.visible());
    try app.render(&surface);
    const left = app.pane("p0").?;
    const right = app.pane("p1").?;
    try expect(!app.dirty);
    // The covered pane cannot patch: the full render keeps the popup on top.
    try left.stream.vt.?.feed("under");
    left.damaged = true;
    app.pane_damage = true;
    try app.render(&surface);
    const covered = try surfaceText(&surface);
    defer a.free(covered);
    try expect(std.mem.indexOf(u8, covered, "ctrl+b › plain") != null);
    try expect(std.mem.indexOf(u8, covered, "under") != null);
    // The other pane patches, and the popup is still there.
    try right.stream.vt.?.feed("clear");
    right.damaged = true;
    app.pane_damage = true;
    try app.render(&surface);
    const patched = try surfaceText(&surface);
    defer a.free(patched);
    try expect(std.mem.indexOf(u8, patched, "ctrl+b › plain") != null);
    try expect(std.mem.indexOf(u8, patched, "clear") != null);
    // Leaving redraws what it covered.
    try app.flushEscape();
    tickAt(app, 1700);
    try expect(app.dirty);
    try app.render(&surface);
    const gone = try surfaceText(&surface);
    defer a.free(gone);
    try expect(std.mem.indexOf(u8, gone, "ctrl+b › plain") == null);
    try expect(std.mem.indexOf(u8, gone, "under") != null);
}

test "a reload during leader mode waits for it to end, and the next key does not reach the pane" {
    var scene = try harness.Scene.initWith(unsynced(120));
    defer scene.deinit();
    const d = scene.d;
    try d.ok(
        &d.owner,
        "keys.register",
        "{\"name\":\"plain\",\"binds\":[{\"map\":\"main\",\"keys\":\"y u\",\"do\":\"zoom\"}]," ++
            "\"labels\":[{\"map\":\"main\",\"keys\":\"y\",\"label\":\"plain\"}]," ++
            "\"bind\":\"daemon\"}",
    );

    try applyKeys(&scene);
    const c = &scene.screen;
    const app = &c.app;
    const p0 = app.pane("p0").?;
    const replace = "{\"name\":\"plain\",\"binds\":[{\"map\":\"main\",\"keys\":\"y w\"," ++
        "\"do\":\"lock\"}],\"labels\":[{\"map\":\"main\",\"keys\":\"y\",\"label\":\"plain\"}]," ++
        "\"bind\":\"daemon\"}";

    // Leader mode has no timeout, so any time may pass before the reload.
    tickAt(app, 1000);
    _ = try app.feedInput("\x02");
    tickAt(app, 1000);
    tickAt(app, 1400);
    try d.ok(&d.owner, "keys.register", replace);
    try c.sync(d);
    try harness.answer(d, &d.owner, app, .{});
    tickAt(app, 1700);
    try expect(app.popup.visible() and app.leaderPending());
    // The old tables stand until leader mode ends, and the keys go on to them.
    _ = try app.feedInput("yu");
    try expect(app.zoom != null);
    try expectInput(p0, "");
    tickAt(app, 1800);
    _ = try app.feedInput("\x02y");
    try expect(app.keyboard.next_map == null);
    _ = try app.feedInput("w");
    try expect(app.locked());
    _ = try app.feedInput("\x1b\x02");
    // Two reloads while pending: the last one wins, and nothing leaks.
    _ = try app.feedInput("\x02");
    try d.ok(
        &d.owner,
        "keys.register",
        "{\"name\":\"plain\",\"binds\":[{\"map\":\"main\",\"keys\":\"y a\",\"do\":\"lock\"}]," ++
            "\"labels\":[{\"map\":\"main\",\"keys\":\"y\",\"label\":\"plain\"}]," ++
            "\"bind\":\"daemon\"}",
    );

    try d.ok(
        &d.owner,
        "keys.register",
        "{\"name\":\"plain\",\"binds\":[{\"map\":\"main\",\"keys\":\"y b\",\"do\":\"lock\"}]," ++
            "\"labels\":[{\"map\":\"main\",\"keys\":\"y\",\"label\":\"plain\"}]," ++
            "\"bind\":\"daemon\"}",
    );

    try c.sync(d);
    try harness.answer(d, &d.owner, app, .{});
    try app.flushEscape();
    _ = try app.feedInput("\x02yb");
    try expect(app.locked());
    _ = try app.feedInput("\x1b\x02");
    // Outside leader mode a reload applies at once, and a lock stays.
    try d.ok(&d.owner, "keys.register", replace);
    _ = try app.feedInput("\x02Q");
    try c.sync(d);
    try harness.answer(d, &d.owner, app, .{});
    try expect(app.keyboard.next_map == null and app.locked());
    // A reload still waiting when the screen goes is freed: the allocator checks.
    _ = try app.feedInput("\x1b\x02\x02");
    try d.ok(&d.owner, "keys.register", replace);
    try c.sync(d);
    try harness.answer(d, &d.owner, app, .{});
    try expect(app.keyboard.next_map != null);
}

test "lock mode: leader Q unlocks when the host reports Shift as its own key, and leader then another key reaches the pane as both" {
    var scene = try leaderScene(120);
    defer scene.deinit();
    const c = &scene.screen;
    const app = &c.app;
    const p0 = app.pane("p0").?;
    const leader = "\x1b[98;5u"; // ctrl+b
    const shift = "\x1b[57441;2u"; // left Shift, reported on its own
    const big_q = "\x1b[113:81;2u"; // shift+q, Q
    _ = try app.feedInput(leader ++ shift ++ big_q);
    try expect(app.locked());
    _ = try app.feedInput(leader ++ shift ++ big_q);
    try expect(!app.locked());
    try expectInput(p0, "");
    _ = try app.feedInput(leader ++ big_q);
    try expect(app.locked());
    _ = try app.feedInput(leader ++ "x");
    try expect(app.locked());
    try expectInput(p0, "\x02x");
}

test "on a non-Latin Kitty layout the leader, unlock and table keys work by base key, and other keys reach the pane unchanged" {
    var scene = try harness.Scene.initWith(unsynced(120));
    defer scene.deinit();
    const d = scene.d;
    try d.ok(
        &d.owner,
        "keys.register",
        "{\"name\":\"plain\",\"binds\":[{\"map\":\"main\",\"keys\":\"y é\",\"do\":\"zoom\"}," ++
            "{\"map\":\"main\",\"keys\":\"y e\",\"do\":\"lock\"}],\"labels\":[{\"map\":\"main\"," ++
            "\"keys\":\"y\",\"label\":\"plain\"}],\"bind\":\"daemon\"}",
    );

    try applyKeys(&scene);
    const c = &scene.screen;
    const app = &c.app;
    const p0 = app.pane("p0").?;
    const greek = "\x1b[946::98;5u"; // ctrl+β on the B key
    const cyrillic = "\x1b[1080::98;5u"; // ctrl+и on the B key
    for ([_][]const u8{ greek, cyrillic }) |leader| {
        _ = try app.feedInput(leader);
        try expect(app.leaderPending());
        try expectInput(p0, "");
        // Leader leader sends the leader, and a table key goes by its base too.
        _ = try app.feedInput(leader);
        try expect(!app.leaderPending());
        try expectInput(p0, "\x02");
        _ = try app.feedInput(leader);
        _ = try app.feedInput("\x1b[955::108u"); // λ on the L key: focus-right
        try expectEqualStrings("p1", app.focus.?);
        _ = try app.feedInput("\x02\x1b[955::104u"); // back with η on the H key
        try expectEqualStrings("p0", app.focus.?);
    }

    // A shifted table key: Й on the Q key is `Q`, lock.
    _ = try app.feedInput(cyrillic);
    _ = try app.feedInput("\x1b[1081:1049:113;2u");
    try expect(app.locked());
    _ = try app.feedInput("\x02Q");
    try expect(!app.locked());
    // Unlock, from either layout.
    for ([_][]const u8{ "\x1b[946::98;7u", "\x1b[1080::98;7u" }) |unlock| {
        _ = try app.feedInput("\x02Q");
        try expect(app.locked());
        // While locked, the leader waits for the next key; one that is not
        // the lock key sends the leader to the pane first.
        _ = try app.feedInput(greek);
        try expectInput(p0, "");
        _ = try app.feedInput(unlock);
        try expect(!app.locked());
        try expectInput(p0, "\x02");
    }

    // Outside a chord, non-Latin letters reach the pane as they came: as text,
    // as a Kitty key on the B key, and with Ctrl on a key that is not the leader.
    for ([_][]const u8{ "βи", "\x1b[946::98u", "\x1b[945::97;5u" }) |bytes| {
        _ = try app.feedInput(bytes);
        try expect(!app.leaderPending());
        const want = try reference("", bytes);
        defer a.free(want);
        try expect(want.len > 0);
        try expectInput(p0, want);
    }

    // A key bound as the character itself wins over its base.
    _ = try app.feedInput("\x02y\x1b[233::101u");
    try expect(app.zoom != null and !app.locked());
    _ = try app.feedInput("\x02y\x1b[1077::101u"); // е on the E key has no binding of its own
    try expect(app.locked());
}

test "Kitty key repeat runs a binding of a kept map, and only that" {
    var scene = try leaderScene(120);
    defer scene.deinit();
    const c = &scene.screen;
    const app = &c.app;
    const p0 = app.pane("p0").?;
    // `r` then `h`: narrower, in the resize map.
    const press = "\x1b[104;1:1u";
    const repeat = "\x1b[104;1:2u";
    const release = "\x1b[104;1:3u";
    _ = try app.feedInput("\x02r" ++ press);
    const first = app.requests.items.len;
    try expect(first > 0);
    _ = try app.feedInput(repeat ++ repeat);
    try expectEqual(first + 2, app.requests.items.len);
    _ = try app.feedInput(release);
    try expect(app.resizing());
    // Holding the key that opened the map does not leave it.
    _ = try app.feedInput("\x1b[114;1:2u");
    try expect(app.resizing());
    try expectEqual(first + 2, app.requests.items.len);
    try expectInput(p0, "");
    try app.flushEscape();
    try expect(!app.resizing());
    // Outside a kept map a suppressed key's repeat is still dropped.
    _ = try app.feedInput("\x02");
    _ = try app.feedInput("\x1b[122;1:1u"); // z: zoom, then its repeat
    try expect(app.zoom != null);
    _ = try app.feedInput("\x1b[122;1:2u");
    try expectInput(p0, "");
    _ = try app.feedInput("\x1b[122;1:3u");
}

test "a bracketed paste ends leader mode, so the next typed key reaches the pane" {
    var scene = try leaderScene(120);
    defer scene.deinit();
    const c = &scene.screen;
    const app = &c.app;
    const p0 = app.pane("p0").?;
    var t: i64 = 1000;
    for ([_][]const u8{ "\x02", "\x02w" }) |keys_in| {
        tickAt(app, t);
        _ = try app.feedInput(keys_in);
        tickAt(app, t + 1000);
        tickAt(app, t + 2000);
        try expect(app.popup.visible());
        _ = try app.feedInput("\x1b[200~text\x1b[201~");
        try expect(!app.leaderPending());
        tickAt(app, t + 2001);
        t += 5000;
        try expect(!app.popup.visible());
        try expectInput(p0, "text");
        _ = try app.feedInput("d");
        try expect(app.quit == null);
        try expectInput(p0, "d");
    }
    // A paste in lock mode keeps the lock.
    _ = try app.feedInput("\x02Q\x1b[200~text\x1b[201~");
    try expect(app.locked());
    try expectInput(p0, "text");
}

const surfaceText = harness.surfaceText;

test "an exec binding's child has no venomx token and placeholders are whole argv elements" {
    var scene = try harness.Scene.initWith(unsynced(80));
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
    defer a.free(base);
    const out = try std.fs.path.join(a, &.{ base, "child.txt" });
    defer a.free(out);
    // Spliced placeholders are refused, never expanded.
    var vconn = d.connection(
        try d.principal(
            &.{ .{ .right = .write, .scope = "*" }, .{ .right = .read, .scope = "*" } },
            "venom",
        ),
    );

    defer vconn.deinit();
    try d.expectCode(
        &vconn,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a x\",\"exec\":[\"venom\"," ++
            "\"--pane={pane}\"]}],\"labels\":[{\"map\":\"main\",\"keys\":\"a\"," ++
            "\"label\":\"venom\"}]}",
        "invalid_params.bindings",
    );

    const script = "env > \"$0\"; for x in \"$@\"; do printf '[%s]\\n' \"$x\"; done >> \"$0\"";
    const table = try std.fmt.allocPrint(
        a,
        "{{\"name\":\"venom\",\"binds\":[{{\"map\":\"main\",\"keys\":\"a x\"," ++
            "\"exec\":[\"/bin/sh\",\"-c\",\"{s}\",\"{s}\",\"{{pane}}\",\"--session\"," ++
            "\"{{session}}\",\"{{workspace}}\",\"x {{pane}} y\"]}}]}}",
        .{ try escape(script), out },
    );

    defer a.free(table);
    try d.expectCode(
        &vconn,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a x\"," ++
            "\"exec\":[\"/bin/sh\",\"x {pane} y\"]}],\"labels\":[{\"map\":\"main\"," ++
            "\"keys\":\"a\",\"label\":\"venom\"}]}",
        "invalid_params.bindings",
    );

    try d.expectCode(
        &vconn,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"a x\",\"exec\":[\"venom\"," ++
            "\"x{ticket}\"]}],\"labels\":[{\"map\":\"main\",\"keys\":\"a\",\"label\":\"venom\"}]}",
        "invalid_params.bindings",
    );

    // Literal text without a placeholder token stays literal.
    const literal = try std.mem.replaceOwned(u8, a, table, "x {pane} y", "{pan}e");
    defer a.free(literal);
    try d.expectCode(&vconn, "keys.register", literal, "ok");
    try c.sync(d);
    try c.app.requestKeys();
    try harness.answer(d, &d.owner, &c.app, .{});
    try live(&c.app, "p0", "");
    try live(&c.app, "p1", "");
    _ = try c.app.feedInput("\x02l\x02ax");
    try expectEqual(@as(usize, 1), c.app.execs.items.len);
    const argv = c.app.execs.items[0].argv;
    try expectEqualStrings("p1", argv[4]);
    try expectEqualStrings("s0", argv[6]);
    try expectEqualStrings("w0", argv[7]);
    try expectEqualStrings("{pan}e", argv[8]);
    // Run it as the screen does, with a token, a principal and a
    // credential-looking value in the screen environment.
    const env_in = [_:null]?[*:0]const u8{
        "HOME=/nonexistent",
        "VENOMX_TOKEN=vnt1.venomx.g7.abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ",
        "VENOMX_PRINCIPAL=g7",
        "LEAK=see vnt1.venomx.g7.abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ",
        "VENOMX_PANE=p9",
        "PATH=/usr/bin:/bin",
        "NOTE=keep",
    };

    var env_arena = std.heap.ArenaAllocator.init(a);
    defer env_arena.deinit();
    const env = try exec.childEnviron(env_arena.allocator(), .{ .block = .{ .slice = &env_in } });
    const pid = try exec.spawn(a, argv, env);
    var status: c_int = 0;
    _ = std.c.waitpid(pid, &status, 0);
    try expectEqual(@as(c_int, 0), status);
    const text = try tmp.dir.readFileAlloc(std.testing.io, "child.txt", a, .limited(1 << 20));
    defer a.free(text);
    try expect(std.mem.indexOf(u8, text, "VENOMX_TOKEN") == null);
    try expect(std.mem.indexOf(u8, text, "VENOMX_PRINCIPAL") == null);
    try expect(std.mem.indexOf(u8, text, "LEAK=") == null);
    try expect(std.mem.indexOf(u8, text, "vnt1.") == null);
    try expect(std.mem.indexOf(u8, text, "NOTE=keep") != null);
    try expect(std.mem.indexOf(u8, text, "[p1]\n[--session]\n[s0]\n[w0]\n[{pan}e]\n") != null);
    // A failing exec is reported, not silent.
    var children: exec.Children = .{};
    defer children.deinit(a);
    try children.pids.append(a, try exec.spawn(a, &.{"/nonexistent/venom"}, env));
    var failed: ?exec.Children.Exit = null;
    for (0..2000) |_| {
        failed = children.reap();
        if (failed != null or children.pids.items.len == 0) break;
        std.Io.sleep(std.testing.io, .fromMilliseconds(1), .awake) catch {};
    }

    try expectEqual(@as(u8, 127), failed.?.status);
}

fn escape(text: []const u8) ![]const u8 {
    const State = struct {
        var buf: [512]u8 = undefined;
    };
    var w: std.Io.Writer = .fixed(&State.buf);
    for (text) |ch| switch (ch) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        else => try w.writeByte(ch),
    };
    return w.buffered();
}

test "pane.resize moves a split's shared divider from either side of it, for every screen" {
    var screens = try harness.TwoScreens.init(.{
        .one = .{ .cols = 163, .rows = 26 },
        .two = .{ .cols = 83, .rows = 26 },
    });
    defer screens.deinit();
    const d = screens.d; // w0 = p0 | p1, each 80 wide until a screen attaches.
    const wide = &screens.one;
    const narrow = &screens.two;
    try expectEqual(@as(u16, 80), wide.app.pane("p0").?.rect.width);
    try expectEqual(@as(u16, 40), narrow.app.pane("p0").?.rect.width);
    var r = try d.call(&d.owner, "workspace.get", "{\"workspace\":\"w0\"}");
    const first_revision = r.value.object.get("ok").?.object.get("revision").?.integer;
    try expect(
        r.value.object.get("ok").?.object.get("nodes").?.array.items[0].object.get("ratio") == null,
    );

    r.deinit();
    // The divider follows the direction, from either side of it.
    var moved = try d.call(
        &d.owner,
        "pane.resize",
        "{\"pane\":\"p0\",\"direction\":\"right\",\"cells\":40}",
    );

    try expectEqual(@as(i64, 40), moved.value.object.get("ok").?.object.get("moved").?.integer);
    try expectEqual(
        first_revision + 1,
        moved.value.object.get("ok").?.object.get("revision").?.integer,
    );

    moved.deinit();
    try screens.sync();
    try expectEqual(@as(u16, 120), wide.app.pane("p0").?.rect.width);
    try expectEqual(@as(u16, 40), wide.app.pane("p1").?.rect.width);
    try expectEqual(@as(u16, 60), narrow.app.pane("p0").?.rect.width);
    try expectEqual(@as(u16, 20), narrow.app.pane("p1").?.rect.width);
    var from_right = try d.call(
        &d.owner,
        "pane.resize",
        "{\"pane\":\"p1\",\"direction\":\"left\",\"cells\":20}",
    );

    try expectEqual(
        @as(i64, 20),
        from_right.value.object.get("ok").?.object.get("moved").?.integer,
    );

    from_right.deinit();
    try wide.sync(d);
    try expectEqual(@as(u16, 100), wide.app.pane("p0").?.rect.width);
}

test "pane.resize stops at the child's last cell; then, or with no split on the axis, nothing moves and no event goes out" {
    var scene = try harness.Scene.init(161, 25);
    defer scene.deinit();
    const d = scene.d; // w0 = p0 | p1, each 80 wide.
    const wide = &scene.screen;
    // Stops at the last cell and says how far it went; then nothing moves.
    var far = try d.call(
        &d.owner,
        "pane.resize",
        "{\"pane\":\"p0\",\"direction\":\"right\",\"cells\":65535}",
    );

    try expectEqual(@as(i64, 79), far.value.object.get("ok").?.object.get("moved").?.integer);
    far.deinit();
    try wide.sync(d);
    try expectEqual(@as(u16, 1), wide.app.pane("p1").?.rect.width);
    const events = d.events.entries.items.len;
    var stuck = try d.call(
        &d.owner,
        "pane.resize",
        "{\"pane\":\"p0\",\"direction\":\"right\",\"cells\":1}",
    );

    try expectEqual(@as(i64, 0), stuck.value.object.get("ok").?.object.get("moved").?.integer);
    stuck.deinit();
    // No split on this axis: the same, and no event for either.
    var none = try d.call(
        &d.owner,
        "pane.resize",
        "{\"pane\":\"p0\",\"direction\":\"up\",\"cells\":1}",
    );

    try expectEqual(@as(i64, 0), none.value.object.get("ok").?.object.get("moved").?.integer);
    none.deinit();
    try expectEqual(events, d.events.entries.items.len);
}

test "pane.resize needs write on the workspace, a valid direction and count, and a tiled pane" {
    const d = try Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    // Split ratios are the workspace's: write on the pane alone is not enough.
    var reader = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "reader"));
    defer reader.deinit();
    try d.expectCode(
        &reader,
        "pane.resize",
        "{\"pane\":\"p0\",\"direction\":\"left\",\"cells\":1}",
        "denied.write",
    );

    var self_only = d.connection(
        try d.principal(
            &.{ .{ .right = .read, .scope = "*" }, .{ .right = .write, .scope = "pane:p0" } },
            "pane",
        ),
    );

    defer self_only.deinit();
    try d.expectCode(
        &self_only,
        "pane.resize",
        "{\"pane\":\"p0\",\"direction\":\"left\",\"cells\":1}",
        "denied.write",
    );

    // Parameters and layers.
    try d.expectCode(
        &d.owner,
        "pane.resize",
        "{\"pane\":\"p0\",\"direction\":\"sideways\",\"cells\":1}",
        "invalid_params.enum",
    );

    try d.expectCode(
        &d.owner,
        "pane.resize",
        "{\"pane\":\"p0\",\"direction\":\"up\",\"cells\":0}",
        "invalid_params.range",
    );

    try d.expectCode(
        &d.owner,
        "pane.resize",
        "{\"pane\":\"p99\",\"direction\":\"up\",\"cells\":1}",
        "not_found.pane",
    );

    try d.ok(&d.owner, "pane.float", "{\"workspace\":\"w0\",\"argv\":[\"true\"]}");
    const floating = d.product.panes.items[d.product.panes.items.len - 1].id;
    const params = try std.fmt.allocPrint(
        a,
        "{{\"pane\":\"{s}\",\"direction\":\"up\",\"cells\":1}}",
        .{floating},
    );

    defer a.free(params);
    try d.expectCode(&d.owner, "pane.resize", params, "conflict.layer");
}

test "splitting a pane at the minimum clamps the ratio, and pane.resize never moves against the direction" {
    var scene = try harness.Scene.init(163, 26);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try d.ok(&d.owner, "pane.resize", "{\"pane\":\"p0\",\"direction\":\"left\",\"cells\":65535}");
    try c.sync(d);
    try expectEqual(@as(u16, 1), c.app.pane("p0").?.rect.width);
    const wide = c.app.pane("p1").?.rect.width;
    try d.ok(&d.owner, "pane.split", "{\"pane\":\"p0\",\"axis\":\"cols\",\"argv\":[\"true\"]}");
    try c.sync(d);
    // Clamped: the two panes get a column each, all of it from p1.
    try expect(c.app.pane("p0").?.rect.width > 0);
    var w = try d.call(&d.owner, "workspace.get", "{\"workspace\":\"w0\"}");
    const nodes = w.value.object.get("ok").?.object.get("nodes").?.array.items;
    const new = nodes[1].object.get("second").?.integer;
    const new_id = nodes[@intCast(new)].object.get("pane").?.string;
    try expect(c.app.pane(new_id).?.rect.width > 0);
    const clamped = nodes[0].object.get("ratio").?.integer;
    try expect(clamped < 5000);
    try expect(c.app.pane("p1").?.rect.width >= wide - 2);
    w.deinit();
    const before = c.app.pane("p1").?.rect.width;
    var right = try d.call(
        &d.owner,
        "pane.resize",
        "{\"pane\":\"p1\",\"direction\":\"right\",\"cells\":1}",
    );

    try expectEqual(@as(i64, 1), right.value.object.get("ok").?.object.get("moved").?.integer);
    right.deinit();
    try c.sync(d);
    // Moved right: this harness's PTYs are wider than the screen, so it rounds.
    try expect(c.app.pane("p1").?.rect.width <= before);
    var after = try d.call(&d.owner, "workspace.get", "{\"workspace\":\"w0\"}");
    defer after.deinit();
    try expect(
        after.value.object.get("ok").?.object.get(
            "nodes",
        ).?.array.items[0].object.get("ratio").?.integer > clamped,
    );
}

test "leader r opens the resize map of h j k l and the arrows, sent as pane.resize, until esc" {
    var scene = try leaderScene(163);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const app = &c.app;
    const width = struct {
        fn f(x: *Screen, id: []const u8) u16 {
            return x.app.pane(id).?.rect.width;
        }
    }.f;

    var other = try Screen.init(163, 25);
    defer other.deinit();
    try other.sync(d);
    const step = struct {
        fn f(dm: *Daemon, x: *Screen, y: *Screen, key: []const u8) !void {
            _ = try x.app.feedInput(key);
            try harness.answer(dm, &dm.owner, &x.app, .{});
            try x.sync(dm);
            try y.sync(dm);
        }
    }.f;

    try expectEqual(@as(u16, 80), width(c, "p0"));
    // The map opens and stays, with no popup: the key line lists its keys.
    tickAt(app, 1000);
    _ = try app.feedInput("\x02r");
    tickAt(app, 1600);
    try expect(app.resizing());
    try expect(!app.popup.visible());
    // Each key runs and stays. Both screens follow.
    for ([_]struct { key: []const u8, want: u16 }{
        .{ .key = "l", .want = 81 },
        .{ .key = "l", .want = 82 },
        .{ .key = "\x1b[C", .want = 83 },
        .{ .key = "h", .want = 82 },
        .{ .key = "\x1b[D", .want = 81 },
    }) |t| {
        try step(d, c, &other, t.key);
        try expectEqual(t.want, width(c, "p0"));
        try expectEqual(t.want, width(&other, "p0"));
        tickAt(app, 2000);
        try expect(app.resizing());
        try expect(!app.popup.visible());
    }

    // Up and down have no rows split here: they move nothing and report nothing.
    const moves_before = d.events.entries.items.len;
    for ([_][]const u8{ "j", "k", "\x1b[A", "\x1b[B" }) |key| {
        try expect(app.resizing());
        try step(d, c, &other, key);
    }

    try expectEqual(moves_before, d.events.entries.items.len);
    try expectEqual(@as(usize, 0), app.message.items.len);
    // Holding a key repeats it, inside the map.
    try step(d, c, &other, "\x1b[108;1:1u\x1b[108;1:2u\x1b[108;1:2u\x1b[108;1:3u");
    try expectEqual(@as(u16, 84), width(c, "p0"));
    try step(d, c, &other, "\x1b[104;1:1u\x1b[104;1:2u\x1b[104;1:2u\x1b[104;1:3u");
    try expectEqual(@as(u16, 81), width(c, "p0"));
    // esc ends it, and keys reach the pane again.
    _ = try app.feedInput("\x1b");
    try app.flushEscape();
    try expect(!app.leaderPending() and !app.resizing());
    _ = try app.feedInput("l");
    try expectEqual(@as(usize, 0), app.requests.items.len);
    try expectEqual(@as(u16, 81), width(c, "p0"));
    // A rows split answers to j and k, on the focused pane's split.
    try d.ok(&d.owner, "pane.split", "{\"pane\":\"p0\",\"axis\":\"rows\",\"argv\":[\"true\"]}");
    try c.sync(d);
    // The new pane is live at the daemon's size, as an attached screen has it
    // (the title row makes this workspace's rows odd, which exposes the rounding
    // of a pane the screen still sizes by its own viewport).
    try liveAtDaemonSize(d, app);

    const before = app.pane("p0").?.rect.height;
    _ = try app.feedInput("\x02r");
    try step(d, c, &other, "j");
    try expectEqual(before + 1, app.pane("p0").?.rect.height);
    try step(d, c, &other, "\x1b[A");
    try expectEqual(before, app.pane("p0").?.rect.height);
    // The names work at the prompt too.
    try expect(keys.parseCommand("resize-left").? == .verb);
    try expectEqualStrings("pane.resize", keys.parseCommand("resize-up").?.verb.wire());
}

/// Give each of the screen's panes a live stream and a Vt of the PTY size the
/// daemon has for it, as a screen that is attached and settled has.
fn liveAtDaemonSize(d: *Daemon, app: *App) !void {
    for (app.panes.items) |p| {
        const size = d.product.pane(p.stream.pane).?.pane.vt.size();
        if (p.stream.vt == null)
            p.stream.vt = try Vt.init(a, .{ .cols = size.cols, .rows = size.rows });
        p.stream.pane_size = .{ .cols = size.cols, .rows = size.rows };
        p.stream.phase = .live;
        p.stream.writer = true;
    }
}

test "queued resize presses each move the divider on the pressing screen, on both axes, in both directions" {
    // The tall screen has twice the narrow one's cells each way, so a PTY cell
    // is half a cell for it on both axes.
    var screens = try harness.TwoScreens.init(.{
        .one = .{ .cols = 163, .rows = 50 },
        .two = .{ .cols = 83, .rows = 26 },
        .sync = false,
    });
    defer screens.deinit();
    const d = screens.d;
    const wide = &screens.one;
    const narrow = &screens.two;
    // w0 = p0 | p1, then p0 split.
    try d.ok(&d.owner, "pane.split", "{\"pane\":\"p0\",\"axis\":\"rows\",\"argv\":[\"true\"]}");
    const Probe = struct {
        fn extent(c: *Screen, axis: layout_axis) u16 {
            const r = c.app.pane("p0").?.rect;
            return if (axis == .cols) r.width else r.height;
        }
    };

    for ([_]*Screen{ wide, narrow }) |c| {
        try c.sync(d);
        try c.app.requestKeys();
        try harness.answer(d, &d.owner, &c.app, .{});
        try liveAtDaemonSize(d, &c.app);
        try expectEqualStrings("p0", c.app.focus.?);
    }

    // Presses before any answer: the tree each screen holds does not change.
    const cases = [_]struct { axis: layout_axis, plus: []const u8, minus: []const u8 }{
        .{ .axis = .cols, .plus = "l", .minus = "h" },
        .{ .axis = .rows, .plus = "j", .minus = "k" },
    };

    for ([_]*Screen{ wide, narrow }) |c| {
        _ = try c.app.feedInput("\x02r");
        for (cases) |case| for ([_]struct { key: []const u8, sign: i32 }{ .{
            .key = case.plus,
            .sign = 1,
        }, .{
            .key = case.minus,
            .sign = -1,
        } }) |dir| {
            const other: *Screen = if (c == wide) narrow else wide;
            const start: i32 = Probe.extent(c, case.axis);
            for (1..6) |n| {
                _ = try c.app.feedInput(dir.key);
                // Nothing is answered yet, so each press is one more request.
                try expectEqual(n, c.app.requests.items.len);
            }
            // Each answer moves the divider by at least one cell of this screen.
            var at = start;
            for (0..5) |_| {
                try harness.answerFirst(d, &d.owner, &c.app);
                try c.sync(d);
                try other.sync(d);
                const now: i32 = Probe.extent(c, case.axis);
                try expect((now - at) * dir.sign >= 1);
                at = now;
            }
            try expectEqual(start + dir.sign * 5, at);
            try expectEqual(@as(usize, 0), c.app.presses.items.len);
        };
    }
}

fn mouseAt(
    c: *Screen,
    comptime code: []const u8,
    comptime final: u8,
    x: u16,
    y: u16,
) !void {
    var buf: [32]u8 = undefined;
    const bytes = try std.fmt.bufPrint(&buf, "\x1b[<{s};{d};{d}{c}", .{ code, x + 1, y + 1, final });
    _ = try c.app.feedInput(bytes);
}

test "dragging the gap between two tiles moves the divider with the pointer" {
    var scene = try harness.Scene.initWith(.{
        .size = .{ .cols = 163, .rows = 26 },
        .topology = resizeTopology,
    });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    // The default gaps: a frame line, two empty columns, a frame line.
    d.product.gaps = .{};
    c.app.gaps = .{};
    c.app.fold_below = 0;
    try c.app.place();
    try liveAtDaemonSize(d, &c.app);
    const left = c.app.pane("p0").?.rect;
    const y = left.y + left.height / 2;
    const frame_x = left.x + left.width;

    // The frame line belongs to the tile: a press on it takes nothing.
    try mouseAt(c, "0", 'M', frame_x, y);
    try expect(c.app.split_drag == null);
    try mouseAt(c, "0", 'm', frame_x, y);

    try mouseAt(c, "0", 'M', frame_x + 1, y);
    try expect(c.app.split_drag != null);
    try mouseAt(c, "32", 'M', frame_x + 3, y);
    try mouseAt(c, "32", 'M', frame_x + 4, y);
    try mouseAt(c, "0", 'm', frame_x + 4, y);
    try expect(c.app.split_drag == null);
    // One request for each motion event, with the cells it moved.
    try expectEqual(@as(usize, 2), c.app.presses.items.len);
    for (0..2) |_| try harness.answerFirst(d, &d.owner, &c.app);
    try c.sync(d);
    try expectEqual(left.width + 3, c.app.pane("p0").?.rect.width);

    // Back to the left, past where it began.
    try mouseAt(c, "0", 'M', frame_x + 4, y);
    try mouseAt(c, "32", 'M', frame_x + 1, y);
    try mouseAt(c, "0", 'm', frame_x + 1, y);
    try harness.answerFirst(d, &d.owner, &c.app);
    try c.sync(d);
    try expectEqual(left.width, c.app.pane("p0").?.rect.width);
}

test "a drag on a screen narrower than the PTYs lands the divider under the pointer" {
    // 83 columns for two 80-wide PTYs: a screen cell is about two PTY cells.
    var scene = try harness.Scene.initWith(.{
        .size = .{ .cols = 83, .rows = 26 },
        .topology = resizeTopology,
    });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    d.product.gaps = .{};
    c.app.gaps = .{};
    c.app.fold_below = 0;
    try c.app.place();
    try liveAtDaemonSize(d, &c.app);
    const left = c.app.pane("p0").?.rect;
    const y = left.y + left.height / 2;
    const gap_x = left.x + left.width + 1;
    try mouseAt(c, "0", 'M', gap_x, y);
    try expect(c.app.split_drag != null);
    // Ten cells in one motion are one request.
    try mouseAt(c, "32", 'M', gap_x + 10, y);
    try mouseAt(c, "0", 'm', gap_x + 10, y);
    try expectEqual(@as(usize, 1), c.app.presses.items.len);
    try harness.answerFirst(d, &d.owner, &c.app);
    try c.sync(d);
    try expectEqual(left.width + 10, c.app.pane("p0").?.rect.width);
}

test "a float over a gap takes the press, and no split is dragged" {
    var scene = try harness.Scene.initWith(.{
        .size = .{ .cols = 163, .rows = 26 },
        .topology = resizeTopology,
    });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    d.product.gaps = .{};
    c.app.gaps = .{};
    c.app.fold_below = 0;
    try d.ok(
        &d.owner,
        "pane.float",
        "{\"workspace\":\"w0\",\"argv\":[\"true\"],\"width\":\"30\",\"height\":\"8\"," ++
            "\"anchor\":\"center\"}",
    );
    try c.sync(d);
    try c.app.place();
    const left = c.app.pane("p0").?.rect;
    const gap_x = left.x + left.width + 1;
    const y = left.y + left.height / 2;
    const o = c.app.overlays.list.items[0];
    try expect(o.outer.contains(gap_x, y));
    try mouseAt(c, "0", 'M', gap_x, y);
    try expect(c.app.split_drag == null);
    try mouseAt(c, "0", 'm', gap_x, y);
    try expectEqual(@as(usize, 0), c.app.presses.items.len);
}

test "a refused press among queued ones leaves the next presses moving, with no double count" {
    var scene = try harness.Scene.init(81, 25);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try c.app.requestKeys();
    try harness.answer(d, &d.owner, &c.app, .{});
    try liveAtDaemonSize(d, &c.app);
    _ = try c.app.feedInput("\x02r");
    // Two presses go out on a tree that is stale: another screen has already
    // pushed the divider to its limit, so the daemon refuses both.
    _ = try c.app.feedInput("l");

    _ = try c.app.feedInput("l");
    try d.ok(&d.owner, "pane.resize", "{\"pane\":\"p0\",\"direction\":\"right\",\"cells\":65535}");
    try harness.answer(d, &d.owner, &c.app, .{});
    try expectEqual(@as(usize, 0), c.app.presses.items.len);
    try c.sync(d);
    try expectEqual(@as(u16, 1), c.app.pane("p1").?.rect.width);
    // Left presses now queue; the refused ones must not shift them.
    for (0..3) |_| _ = try c.app.feedInput("h");
    var at: i32 = c.app.pane("p0").?.rect.width;
    for (0..3) |_| {
        try harness.answerFirst(d, &d.owner, &c.app);
        try c.sync(d);
        const now: i32 = c.app.pane("p0").?.rect.width;
        try expect(at - now >= 1);
        at = now;
    }

    try expectEqual(@as(usize, 0), c.app.presses.items.len);
}

test "another screen's layout change between presses neither drops a queued press nor counts it twice" {
    var scene = try harness.Scene.initWith(.{
        .size = .{ .cols = 83, .rows = 26 },
        .topology = resizeTopology,
    });
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try c.app.requestKeys();
    try harness.answer(d, &d.owner, &c.app, .{});
    try liveAtDaemonSize(d, &c.app);
    _ = try c.app.feedInput("\x02r");
    _ = try c.app.feedInput("l");
    _ = try c.app.feedInput("l");
    // A foreign resize lands, and this screen sees its event before its own answers.
    try d.ok(&d.owner, "pane.resize", "{\"pane\":\"p0\",\"direction\":\"left\",\"cells\":10}");
    try c.sync(d);
    try expectEqual(@as(usize, 2), c.app.presses.items.len);
    _ = try c.app.feedInput("l");
    var at: i32 = c.app.pane("p0").?.rect.width;
    for (0..3) |_| {
        try harness.answerFirst(d, &d.owner, &c.app);
        try c.sync(d);
        const now: i32 = c.app.pane("p0").?.rect.width;
        try expect(now - at >= 1);
        at = now;
    }
    try expectEqual(@as(usize, 0), c.app.presses.items.len);
    // 40 columns initially, minus 5 from the foreign 10-PTY-cell move,
    // plus exactly one viewport column for each of our three presses.
    try expectEqual(@as(i32, 38), at);
}

test "legacy control bytes reach the pane unchanged, and the router still reads them" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try c.app.requestKeys();
    try harness.answer(d, &d.owner, &c.app, .{});
    const kitty = "\x1b[>1u";
    try live(&c.app, "p0", "");
    try live(&c.app, "p1", kitty);
    const p0 = c.app.pane("p0").?;
    const p1 = c.app.pane("p1").?;
    try expectEqualStrings("p0", c.app.focus.?);
    const cases = [_]struct { host: []const u8, name: []const u8, csi_u: []const u8 }{
        .{ .host = "\x1c", .name = "ctrl+\\", .csi_u = "\x1b[92;5u" },
        .{ .host = "\x1d", .name = "ctrl+]", .csi_u = "\x1b[93;5u" },
        .{ .host = "\x1e", .name = "ctrl+^", .csi_u = "\x1b[94;5u" },
        .{ .host = "\x1f", .name = "ctrl+_", .csi_u = "\x1b[95;5u" },
        .{ .host = "\x1b\x00", .name = "ctrl+alt+space", .csi_u = "\x1b[32;7u" },
    };

    // A legacy pane gets the host's bytes, from a legacy or a Kitty host.
    for (cases) |case| {
        _ = try c.app.feedInput(case.host);
        try expectInput(p0, case.host);
        _ = try c.app.feedInput(case.csi_u);
        try expectInput(p0, case.host);
        try expectInput(p1, "");
    }

    // ESC and any other control byte too: only the leader stops here.
    var byte: u8 = 0x01;
    while (byte < 0x20) : (byte += 1) {
        const sent = [_]u8{ 0x1b, byte };
        _ = try c.app.feedInput(&sent);
        try expectInput(p0, &sent);
    }

    // A Kitty pane gets the key as Kitty names it.
    _ = try c.app.feedInput("\x02l");
    try expectEqualStrings("p1", c.app.focus.?);
    for (cases) |case| {
        _ = try c.app.feedInput(case.host);
        try expectInput(p1, case.csi_u);
    }

    _ = try c.app.feedInput("\x02h");
    try expectEqualStrings("p0", c.app.focus.?);
    // Each is the same chord to the router: as the leader it is intercepted,
    // and leader leader sends the pane the same bytes.
    for (cases) |case| {
        try setLeader(&c.app, case.name);
        _ = try c.app.feedInput(case.host);
        try expect(c.app.leaderPending());
        try expectInput(p0, "");
        _ = try c.app.feedInput(case.host);
        try expect(!c.app.leaderPending());
        try expectInput(p0, case.host);
        _ = try c.app.feedInput(case.csi_u);
        try expect(c.app.leaderPending());
        _ = try c.app.feedInput(case.csi_u);
        try expect(!c.app.leaderPending());
        try expectInput(p0, case.host);
    }
}

/// The screen's binds with `leader` as the leader, as a `keys.list` with
/// that leader would give it.
fn setLeader(app: *App, leader: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(a);
    errdefer arena.deinit();
    const all = try keys.collect(arena.allocator(), .{ .config = .{ .leader = leader } }, &.{});
    app.keyboard.map.deinit();
    app.keyboard.map = .{ .arena = arena, .settings = all.config.settings(), .keymap = all.keymap };
}

/// Resize needs authoritative trees and pane sizes, but no child processes.
/// Seed two split workspaces in the existing daemon harness with in-memory panes;
/// subsequent replies and events still come from the real Product/dispatcher.
fn resizeTopology(d: *Daemon) !void {
    const product = @import("product.zig");
    const Node = @import("../core/root.zig").layout.Node;
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    for (0..2) |i| {
        const w = try a.create(product.Workspace);
        w.* = .{
            .id = try std.fmt.allocPrint(a, "w{d}", .{i}),
            .name = try a.dupe(u8, "resize"),
            .session = d.product.sessions.items[0],
            .owner = g.owner,
            .nodes = try a.alloc(Node, 3),
            .number = @intCast(i + 1),
        };
        try d.product.workspaces.append(a, w);
        w.nodes[0] = .{ .kind = .split, .axis = .cols, .first = 1, .second = 2 };
        for (1..3) |j| {
            const pane = try d.server.createPane(.{ .cols = 80, .rows = 24 });
            const p = try a.create(product.Pane);
            p.* = .{
                .id = try a.dupe(u8, pane.id),
                .workspace = w,
                .owner = g.owner,
                .principal = g.owner,
                .pane = pane,
                .observation = @import("observation.zig").Observation.init(a, &d.events, pane.id),
                .exit_published = true,
            };
            // Exited panes permit workspace.remove to finish in the same turn.
            pane.status = .{ .code = 0 };
            try d.product.panes.append(a, p);
            w.nodes[j] = .{ .kind = .pane, .pane = p.id };
        }
        const resource = try std.fmt.allocPrint(a, "workspace:{s}", .{w.id});
        defer a.free(resource);
        try d.events.append(
            resource,
            "workspace.created",
            .{
                .workspace = w.id,
                .session = w.session.id,
                .name = w.name,
                .number = w.number,
                .revision = w.revision,
                .nodes = w.nodes,
            },
        );
    }

    d.product.next_workspace = 2;
}

/// A screen of 81 by 25 on `resizeTopology`, its panes live at the
/// daemon's sizes.
fn resizeScene() !harness.Scene {
    var scene = try harness.Scene.initWith(.{
        .size = .{ .cols = 83, .rows = 26 },
        .topology = resizeTopology,
    });
    errdefer scene.deinit();
    try liveAtDaemonSize(scene.d, &scene.screen.app);
    return scene;
}

// Keep setup outside the failure-injected operation: only the resize press
// allocates through the supplied allocator.
fn resizePressAllocationFailures(allocator: std.mem.Allocator, failed_request: *bool) !void {
    var scene = try resizeScene();
    defer scene.deinit();
    const c = &scene.screen;
    c.app.a = allocator;
    defer {
        // These queues start empty; account for all injected allocations before
        // restoring the allocator that owns the fixture's topology and streams.
        c.app.clearPresses();
        c.app.presses.deinit(allocator);
        c.app.presses = .empty;
        for (c.app.requests.items) |r| allocator.free(r.params);
        c.app.requests.deinit(allocator);
        c.app.requests = .empty;
        c.app.pending.deinit(allocator);
        c.app.pending = .empty;
        c.app.a = a;
    }

    c.app.run(.{ .verb = .resize_right }) catch |err| {
        // A retained capacity means pressCells appended successfully, so this
        // failure came from request and must have rolled back that press.
        if (c.app.presses.capacity > 0) failed_request.* = true;
        try expectEqual(@as(usize, 0), c.app.presses.items.len);
        try expectEqual(@as(usize, 0), c.app.requests.items.len);
        try expectEqual(@as(usize, 0), c.app.pending.items.len);
        return err;
    };

    try expectEqual(@as(usize, 1), c.app.presses.items.len);
    try expectEqual(@as(usize, 1), c.app.requests.items.len);
}

test "a failed resize request leaves no queued press at every allocation failure" {
    var failed_request = false;
    try std.testing.checkAllAllocationFailures(
        a,
        resizePressAllocationFailures,
        .{&failed_request},
    );
    try expect(failed_request);
}

test "an error reply drops only its queued resize press before any layout event" {
    var scene = try resizeScene();
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try c.app.run(.{ .verb = .resize_right });
    try c.app.run(.{ .verb = .resize_right });
    const remaining = c.app.presses.items[1].id;
    var reader = d.connection(try d.principal(&.{.{ .right = .read, .scope = "*" }}, "reader"));
    defer reader.deinit();
    try harness.answerFirst(d, &reader, &c.app);
    try expect(std.mem.indexOf(u8, reader.output.items, "denied.write") != null);
    try expectEqual(@as(usize, 1), c.app.presses.items.len);
    try expectEqual(remaining, c.app.presses.items[0].id);
    try expectEqual(@as(u16, 40), c.app.pane("p0").?.rect.width);
    try harness.answerFirst(d, &d.owner, &c.app);
    try c.sync(d);
    try expectEqual(@as(usize, 0), c.app.presses.items.len);
    try expectEqual(@as(u16, 41), c.app.pane("p0").?.rect.width);
}

test "workspace.removed prunes unanswered presses without waiting for their replies" {
    var scene = try resizeScene();
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try c.app.run(.{ .verb = .resize_right });
    try c.app.run(.{ .verb = .resize_right });
    try expectEqual(@as(usize, 2), c.app.presses.items.len);
    // Deliver the actual daemon event stream, leaving both requests unanswered.
    try d.ok(&d.owner, "workspace.remove", "{\"workspace\":\"w0\",\"recursive\":true}");
    try c.sync(d);
    try expectEqual(@as(usize, 0), c.app.presses.items.len);
    try expectEqual(@as(usize, 2), c.app.requests.items.len);
    try expectEqualStrings("w1", c.app.active.?);
}

test "presses in a second workspace do not enter the active workspace overlay" {
    var scene = try resizeScene();
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    try c.app.run(.{ .verb = .resize_right });
    try c.app.run(.{ .local = .workspace_next });
    try liveAtDaemonSize(d, &c.app);
    try expectEqualStrings("w1", c.app.active.?);
    const start = c.app.pane("p2").?.rect.width;
    for (0..3) |_| try c.app.run(.{ .verb = .resize_right });
    try expectEqual(@as(usize, 4), c.app.presses.items.len);
    try expectEqualStrings("w0", c.app.presses.items[0].workspace);
    for (c.app.presses.items[1..]) |press| try expectEqualStrings("w1", press.workspace);
    // Answer w0 while w1 is active; its reply must not drop w1's presses.
    try harness.answerFirst(d, &d.owner, &c.app);
    try c.sync(d);
    try expectEqual(start, c.app.pane("p2").?.rect.width);
    try expectEqual(@as(usize, 3), c.app.presses.items.len);
    for (1..4) |n| {
        try harness.answerFirst(d, &d.owner, &c.app);
        try c.sync(d);
        try expectEqual(start + @as(u16, @intCast(n)), c.app.pane("p2").?.rect.width);
    }
    try expectEqual(@as(usize, 0), c.app.presses.items.len);
}

test "real reconnect forgets unanswered resize presses" {
    var scene = try resizeScene();
    defer scene.deinit();
    const c = &scene.screen;
    try c.app.run(.{ .verb = .resize_right });
    try expectEqual(@as(usize, 1), c.app.presses.items.len);
    try expect(try harness.reconnect(&c.app));
    try expectEqual(@as(usize, 0), c.app.presses.items.len);
    try expect(!c.app.topology_ready);
    try expectEqualStrings("reconnected", c.app.message.items);
}

test "root keys run with or without the leader, and pass to the pane in lock" {
    var scene = try leaderScene(120);
    defer scene.deinit();
    const d = scene.d;
    const c = &scene.screen;
    const app = &c.app;
    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom\",\"binds\":[{\"map\":\"main\",\"keys\":\"v s\",\"exec\":[\"venom\"," ++
            "\"status\"]}],\"labels\":[{\"map\":\"main\",\"keys\":\"v\",\"label\":\"task\"}]," ++
            "\"bind\":\"daemon\"}",
        "ok",
    );

    // The built-in root binds move and swap; alt+g is not bound yet.
    _ = try app.feedInput("\x1bg");
    try expectInput(app.pane("p0").?, "\x1bg");
    try d.expectCode(
        &d.owner,
        "keys.register",
        "{\"name\":\"venom-global\",\"binds\":[{\"map\":\"root\",\"keys\":\"alt+g\"," ++
            "\"exec\":[\"venom\",\"cockpit\"],\"label\":\"cockpit\"}],\"bind\":\"daemon\"}",
        "ok",
    );

    {
        var listed = try d.call(&d.owner, "keys.list", "{}");
        defer listed.deinit();
        try expect(listedBind(listed.value, "registered", "root", "alt+g") != null);
    }

    try c.sync(d);
    try harness.answer(d, &d.owner, app, .{});
    try expectEqual(@as(usize, 2), registeredBinds(app)); // built-in and venom's
    const p0 = app.pane("p0").?;
    try expectEqual(keys.StartMode.insert, app.keyMode());
    // Insert: a root key runs, after the prefix too.
    _ = try app.feedInput("\x1bg");
    try expectEqual(@as(usize, 1), app.execs.items.len);
    try expectInput(p0, "");
    _ = try app.feedInput("\x02\x1bg");
    try expect(!app.leaderPending());
    try expectEqual(@as(usize, 2), app.execs.items.len);
    try expectInput(p0, "");
    // The built-in root keys: alt+l and alt+h move the focus.
    _ = try app.feedInput("\x1bl");
    try expectEqualStrings("p1", app.focus.?);
    _ = try app.feedInput("\x1bh");
    try expectEqualStrings("p0", app.focus.?);
    try expectInput(p0, "");
    // Lock: the global key goes to the pane too.
    _ = try app.feedInput("\x02Q\x1bg");
    try expect(app.locked());
    try expectEqual(@as(usize, 2), app.execs.items.len);
    try expectInput(p0, "\x1bg");
    _ = try app.feedInput("\x02Q");
    try expect(!app.locked());
    // `alt+escape` locks and unlocks too, reported unambiguously.
    _ = try app.feedInput("\x1b[27;3u");
    try expect(app.locked());
    _ = try app.feedInput("\x1b[27;3u");
    try expect(!app.locked());
    // At the root map with nothing open there is no key line; its
    // content still lists the root binds.
    try expect(app.keyLineRow() == null);

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const line = try app.keyLine(arena.allocator());
    var cockpit = false;
    for (line.hints) |h| cockpit = cockpit or std.mem.eql(u8, h.label, "cockpit");
    try expect(cockpit);
    const screen = try c.drawn();
    defer a.free(screen);
    try expect(std.mem.indexOf(u8, screen, "alt+g cockpit") == null);
    // Lock draws it over the bottom row; the pane keeps its size.
    const rect = p0.rect;
    _ = try app.feedInput("\x02Q");
    try expectEqual(@as(?u16, app.rows - 1), app.keyLineRow());
    try expectEqual(rect, p0.rect);
    _ = try app.feedInput("\x02Q");
    try expect(app.keyLineRow() == null);
}

test "every built-in bind to a verb passes that verb's schema" {
    // A bind with a param the verb does not declare fails each time its key is pressed.
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    var checked: usize = 0;
    for (keys.builtinList()) |b| {
        if (b.target != .do or !b.target.do.isVerb()) continue;
        const verb = for (manifest.model.verbs) |v| {
            if (std.mem.eql(u8, v.name, b.target.do.name)) break v;
        } else return error.UnknownVerb;
        const text = try std.json.Stringify.valueAlloc(aa, b.target.do.args orelse Value{ .object = .empty }, .{});
        var params = try std.json.parseFromSliceLeaky(Value, aa, text, .{});
        if (try proto.schema.validateParams(aa, verb.params, &params)) |failure| {
            std.debug.print("{s}: {s} {s}\n", .{ verb.name, failure.code(), failure.path });
            return error.TestUnexpectedResult;
        }
        checked += 1;
    }
    try expect(checked >= 3);
}
