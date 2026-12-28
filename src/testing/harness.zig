//! Test support for the screen and daemon tests: an in-process daemon (a real
//! `Product` and dispatcher), screens fed its event log, the shared topology,
//! request pumps and error-code helpers, and the seams that drive `attach`'s
//! reconnect and re-attach loops with no server. It holds no test; each test
//! file imports what it needs.

const std = @import("std");
const proto = @import("proto");
const cli = @import("cli");
const term = @import("venom-term");
const g = proto.grants;
const streams = @import("../stream/root.zig").server;
const supervisor = @import("supervisor");
const manifest = @import("../manifest.zig");
const Product = @import("../server/root.zig").product.Product;
const Emitter = @import("../server/root.zig").principal_events.Emitter;
const attach = @import("../screen/root.zig").attach;
const app_mod = @import("../screen/root.zig").app;
const keys = @import("../core/root.zig").keys;
const layout = @import("../core/root.zig").layout;
const App = app_mod.App;
const a = std.testing.allocator;
const Value = std.json.Value;

/// The `keys` config the test daemon reports: the leader recipe of
/// `docs/example/leader.json`, the leader `ctrl+b` and a `main` map of
/// venomx's actions after it.
pub fn leaderLayers(x: std.mem.Allocator) !keys.ConfigLayers {
    const File = struct { keys: keys.Config = .{} };
    const parsed = try @import("cfg").json.parseValue(File, x, @embedFile("example_leader"), null);
    return .{ .config = parsed.keys };
}

fn leaderKeys(_: *anyopaque, x: std.mem.Allocator) anyerror!keys.ConfigLayers {
    return leaderLayers(x);
}

/// A screen that keys by the leader `ctrl+b`, as the test daemon reports,
/// before any `keys.list` reply.
pub fn leaderApp(
    alloc: std.mem.Allocator,
    target: app_mod.Target,
    size: App.Size,
    options: App.InitOptions,
) !App {
    var app = try App.init(alloc, target, size, options);
    errdefer app.deinit();
    app.gaps = layout.Gaps.none;
    var arena = std.heap.ArenaAllocator.init(alloc);
    errdefer arena.deinit();
    const all = try keys.collect(arena.allocator(), try leaderLayers(arena.allocator()), &.{});
    app.keyboard.map.deinit();
    app.keyboard.map = .{ .arena = arena, .settings = all.config.settings(), .keymap = all.keymap };
    return app;
}

/// A daemon in process: a real `Product`, grants registry, event log and
/// dispatcher, with the owner's connection.
pub const Daemon = struct {
    events: proto.events.Log,
    registry: g.Registry,
    server: streams.Server,
    leaders: supervisor.Leaders,
    product: Product,
    bindings: [manifest.product.len + 1]proto.Binding,
    dispatcher: proto.Dispatcher,
    owner: proto.Connection,
    /// The principal event emitter, when `Options.principal_events` asked for it.
    emitter: ?Emitter = null,
    next_id: i64 = 0,
    /// The error codes `code` returned, kept until `destroy`.
    codes: std.heap.ArenaAllocator,

    pub const Options = struct {
        /// What the product side (log, registry, streams, product) allocates
        /// with: a `FailingAllocator` in fault tests. The dispatcher and the
        /// connections always use the testing allocator.
        allocator: std.mem.Allocator = a,
        /// The event log's retention.
        limits: proto.events.Limits = .{},
        /// Announce principals as the server does: an emitter observes the
        /// registry and the product silences rolled-back spawns through it.
        principal_events: bool = false,
    };

    pub fn create() !*Daemon {
        return createWith(.{});
    }

    pub fn createWith(o: Options) !*Daemon {
        const x = o.allocator;
        const d = try a.create(Daemon);
        errdefer a.destroy(d);
        d.events = try proto.events.Log.init(x, "venomx", o.limits, null);
        errdefer d.events.deinit();
        d.events.catalog = &manifest.catalog;
        d.registry = try g.Registry.init(x, "venomx", .{});
        errdefer d.registry.deinit();
        d.server = streams.Server.init(x, d.events.source);
        d.leaders = supervisor.Leaders.init(x, .{});
        d.product = .{
            .a = x,
            .streams = &d.server,
            .registry = &d.registry,
            .events = &d.events,
            .environ = .empty,
            .leaders = &d.leaders,
            // Tests that are not about gaps count in shared lines.
            .gaps = layout.Gaps.none,
        };
        // Screen tests key by the leader `ctrl+b`.
        d.product.keytables.source = .{ .ptr = d, .f = leaderKeys };
        d.registry.containment = g.Containment.init(&d.product);
        d.server.on_closed = .{ .context = &d.product, .f = Product.connectionClosed };
        d.emitter = null;
        if (o.principal_events) {
            d.emitter = .{ .events = &d.events, .registry = &d.registry };
            d.registry.observer = d.emitter.?.observer();
            d.product.principals = &d.emitter.?;
        }
        const events_handler = proto.VerbHandler.init(&d.events);
        const events: proto.Binding = .{ .verb = "events", .handler = events_handler };
        d.bindings = d.product.bindings() ++ .{events};
        d.dispatcher = try proto.Dispatcher.init(a, &manifest.core_model, &d.bindings, .{}, null);
        d.owner = d.connection(g.owner);
        d.next_id = 0;
        d.codes = .init(a);
        return d;
    }

    pub fn destroy(d: *Daemon) void {
        if (d.emitter) |*e| e.deinit();
        d.codes.deinit();
        d.owner.deinit();
        d.dispatcher.deinit();
        d.product.deinit();
        d.leaders.deinit();
        d.server.deinit();
        d.registry.deinit();
        d.events.deinit();
        a.destroy(d);
    }

    pub fn connection(d: *Daemon, who: g.Id) proto.Connection {
        var conn = proto.Connection.init(a, -1);
        conn.protocol = .ndjson;
        conn.ready = true;
        conn.version = 1;
        conn.registry = &d.registry;
        conn.identity = .{ .principal = who };
        return conn;
    }

    /// A token principal issued by the owner with these grants and namespace.
    pub fn principal(d: *Daemon, grants: []const g.Grant, namespace: ?[]const u8) !g.Id {
        const issued = try d.registry.issueChild(
            .{ .principal = g.owner },
            .{ .kind = .token, .grants = grants, .namespace = namespace },
            g.nowSeconds(),
        );
        a.free(issued.token);
        return issued.principal;
    }

    /// One request; returns the parsed response line (caller deinits).
    pub fn call(
        d: *Daemon,
        conn: *proto.Connection,
        verb: []const u8,
        params: []const u8,
    ) !std.json.Parsed(Value) {
        conn.output.clearRetainingCapacity();
        conn.sent = 0;
        d.next_id += 1;
        const line = try std.fmt.allocPrint(
            a,
            "{{\"id\":{d},\"verb\":\"{s}\",\"params\":{s}}}",
            .{ d.next_id, verb, params },
        );
        defer a.free(line);
        try d.dispatcher.message(conn, .{ .ndjson = line });
        const out = std.mem.trimEnd(u8, conn.output.items, "\n");
        return std.json.parseFromSlice(Value, a, out, .{});
    }

    pub fn ok(d: *Daemon, conn: *proto.Connection, verb: []const u8, params: []const u8) !void {
        var r = try d.call(conn, verb, params);
        defer r.deinit();
        if (r.value.object.get("ok") == null) {
            std.debug.print("{s} failed: {s}\n", .{ verb, conn.output.items });
            return error.CallFailed;
        }
    }

    /// Before a screen-only request, `conn` says `screen.hello` as the
    /// attach transport does at connect (once per connection).
    pub fn helloFor(d: *Daemon, conn: *proto.Connection, verb: []const u8) !void {
        const screen_only = std.mem.eql(u8, verb, "screen.ticket") or
            std.mem.eql(u8, verb, "screen.size");
        if (!screen_only) return;
        if (d.product.screens.of(conn) == null) try d.ok(conn, "screen.hello", "{}");
    }

    /// The error code of one request, or "ok"; it lives until `destroy`.
    pub fn code(
        d: *Daemon,
        conn: *proto.Connection,
        verb: []const u8,
        params: []const u8,
    ) ![]const u8 {
        var r = try d.call(conn, verb, params);
        defer r.deinit();
        const e = r.value.object.get("error") orelse return "ok";
        return d.codes.allocator().dupe(u8, e.object.get("code").?.string);
    }

    /// Fail unless one request's error code is `want` ("ok" for none).
    pub fn expectCode(
        d: *Daemon,
        conn: *proto.Connection,
        verb: []const u8,
        params: []const u8,
        want: []const u8,
    ) !void {
        const got = try d.code(conn, verb, params);
        if (!std.mem.eql(u8, got, want)) {
            const out = conn.output.items;
            std.debug.print("{s} {s}: want {s}, got {s}: {s}\n", .{ verb, params, want, got, out });
            return error.TestUnexpectedResult;
        }
    }
};

/// A screen of session s0 that has seen the daemon's log up
/// to `seen`.
pub const Screen = struct {
    app: App,
    seen: usize = 0,

    pub fn init(cols: u16, rows: u16) !Screen {
        var app = try leaderApp(a, .{ .session = "s0" }, .{ .cols = cols, .rows = rows }, .{});
        app.fixed_clock = "14:02";
        app.fixed_now = 1000;
        try app.control(
            "{\"id\":2,\"item\":{\"type\":\"state.snapshot\",\"data\":{\"entities\":[]}}}",
        );
        try app.control("{\"id\":2,\"item\":{\"type\":\"stream.checkpoint\",\"data\":{}}}");
        return .{ .app = app };
    }

    pub fn deinit(self: *Screen) void {
        self.app.deinit();
    }

    /// Deliver every retained event the screen has not seen.
    pub fn sync(self: *Screen, d: *Daemon) !void {
        const entries = d.events.entries.items[d.events.head..];
        for (entries[@min(self.seen, entries.len)..]) |e| {
            const line = try std.fmt.allocPrint(a, "{{\"id\":2,\"item\":{s}}}", .{e.bytes});
            defer a.free(line);
            try self.app.control(line);
        }
        self.seen = entries.len;
    }

    /// Send the screen's queued verb requests under `conn`'s identity.
    pub fn flush(self: *Screen, d: *Daemon, conn: *proto.Connection) !void {
        for (self.app.requests.items) |r| {
            defer a.free(r.params);
            if (std.mem.eql(u8, r.verb, "config.get")) continue;
            try d.helloFor(conn, r.verb);
            try d.ok(conn, r.verb, r.params);
        }
        self.app.requests.clearRetainingCapacity();
    }

    pub fn drawn(self: *Screen) ![]u8 {
        return appText(&self.app);
    }

    /// The status line (the top row by default).
    pub fn status(self: *Screen) ![]u8 {
        const all = try self.drawn();
        defer a.free(all);
        const y = self.app.statusRow() orelse return a.dupe(u8, "");
        var rows = std.mem.splitScalar(u8, all, '\n');
        for (0..y) |_| _ = rows.next();
        return a.dupe(u8, rows.next() orelse "");
    }
};

/// A screen's size in cells.
pub const Size = struct {
    cols: u16 = 100,
    rows: u16 = 32,
};

/// The opening most screen tests share: a daemon with `topology` (or
/// another), one screen of s0 that has seen its log, and an owner
/// connection of the screen's own to answer its requests on.
pub const Scene = struct {
    d: *Daemon,
    screen: Screen,
    conn: proto.Connection,

    pub const Options = struct {
        size: Size = .{},
        /// False for a test that sets up before the screen sees the log:
        /// it calls `screen.sync` itself.
        sync: bool = true,
        /// What the daemon holds before the screen opens.
        topology: *const fn (*Daemon) anyerror!void = topology,
    };

    pub fn init(cols: u16, rows: u16) !Scene {
        return initWith(.{ .size = .{ .cols = cols, .rows = rows } });
    }

    pub fn initWith(o: Options) !Scene {
        const d = try Daemon.create();
        errdefer d.destroy();
        try o.topology(d);
        var screen = try Screen.init(o.size.cols, o.size.rows);
        errdefer screen.deinit();
        if (o.sync) try screen.sync(d);
        return .{ .d = d, .screen = screen, .conn = d.connection(g.owner) };
    }

    pub fn deinit(self: *Scene) void {
        self.conn.deinit();
        self.screen.deinit();
        self.d.destroy();
    }
};

/// `Scene` with two screens of s0, `one` and `two`, each with an owner
/// connection of its own.
pub const TwoScreens = struct {
    d: *Daemon,
    one: Screen,
    two: Screen,
    one_conn: proto.Connection,
    two_conn: proto.Connection,

    pub const Options = struct {
        one: Size = .{},
        two: Size = .{},
        /// False for a test that sets up before the screens see the log:
        /// it calls `sync` itself.
        sync: bool = true,
    };

    pub fn init(o: Options) !TwoScreens {
        const d = try Daemon.create();
        errdefer d.destroy();
        try topology(d);
        var one = try Screen.init(o.one.cols, o.one.rows);
        errdefer one.deinit();
        var two = try Screen.init(o.two.cols, o.two.rows);
        errdefer two.deinit();
        var self: TwoScreens = .{
            .d = d,
            .one = one,
            .two = two,
            .one_conn = d.connection(g.owner),
            .two_conn = d.connection(g.owner),
        };
        errdefer for ([_]*proto.Connection{ &self.one_conn, &self.two_conn }) |c| c.deinit();
        if (o.sync) try self.sync();
        return self;
    }

    /// Deliver every retained event to both screens.
    pub fn sync(self: *TwoScreens) !void {
        try self.one.sync(self.d);
        try self.two.sync(self.d);
    }

    pub fn deinit(self: *TwoScreens) void {
        self.two_conn.deinit();
        self.one_conn.deinit();
        self.two.deinit();
        self.one.deinit();
        self.d.destroy();
    }
};

/// What `app` draws on a fresh surface of its size, as `surfaceText`.
pub fn appText(app: *App) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var surface = try term.Surface.init(a, app.cols, app.rows);
    defer surface.deinit(&out.writer);
    try app.render(&surface);
    return surfaceText(&surface);
}

/// Every row of `surface`, each ended by a newline; blank cells add
/// nothing. Caller frees.
pub fn surfaceText(surface: *const term.Surface) ![]u8 {
    var text: std.ArrayList(u8) = .empty;
    errdefer text.deinit(a);
    for (0..surface.height) |y| {
        for (0..surface.width) |x| {
            try text.appendSlice(a, surface.get(@intCast(x), @intCast(y)).?.text);
        }
        try text.append(a, '\n');
    }
    return text.toOwnedSlice(a);
}

/// s0 with w0 = [p0 | p1] and w1 = [p2], all created by the owner.
pub fn topology(d: *Daemon) !void {
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    try d.ok(
        &d.owner,
        "workspace.create",
        "{\"session\":\"s0\",\"argv\":[\"true\"],\"tags\":[{\"key\":\"role\"," ++
            "\"value\":\"agent\"}]}",
    );
    try d.ok(
        &d.owner,
        "pane.split",
        "{\"pane\":\"p0\",\"axis\":\"cols\",\"argv\":[\"true\"],\"tags\":[{\"key\":\"role\"," ++
            "\"value\":\"agent\"},{\"key\":\"group\",\"value\":\"thread-7\"}]}",
    );
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"true\"]}");
}

/// Lists the pane blocks and the attention count, which the default top
/// line leaves out.
pub const with_panes = "{ \"left\": [\"venomx.session\", \"venomx.nested\", \"venomx.mode\", " ++
    "\"venomx.workspaces\", \"venomx.panes\", \"venomx.pane\"], \"right\": [\"venomx.message\", " ++
    "\"venomx.notify\", \"venomx.tray\", \"venomx.attention\", \"venomx.sessions\", " ++
    "\"venomx.clock\"] }";

pub fn withPanes(c: *Screen) !void {
    try c.app.shared.applyConfig("status", with_panes);
}

/// Pane `id` of `app` with a fresh terminal of `cols` x `rows`, live and
/// writable, so bytes fed to its terminal act as its program's output.
pub fn paneLive(app: *App, id: []const u8, cols: u16, rows: u16) !*app_mod.PaneView {
    const p = app.pane(id).?;
    p.stream.vt = try @import("vt").Vt.init(a, .{ .cols = cols, .rows = rows });
    p.stream.phase = .live;
    p.stream.writer = true;
    return p;
}

/// Whether the screen's drawn cells hold `text`.
pub fn screenHas(c: *Screen, text: []const u8) !bool {
    const all = try c.drawn();
    defer a.free(all);
    return std.mem.indexOf(u8, all, text) != null;
}

/// Whether `row` holds each of `parts`, left to right, none overlapping.
pub fn inOrder(row: []const u8, parts: []const []const u8) bool {
    var at: usize = 0;
    for (parts) |part| {
        const found = std.mem.indexOfPos(u8, row, at, part) orelse return false;
        at = found + part.len;
    }
    return true;
}

// ---- request pumps --------------------------------------------------------

pub const AnswerOptions = struct {
    /// Answer `keys.list` too; off, the screen keeps the leader recipe it
    /// started with.
    keys_list: bool = true,
};

/// Calls `verb` and returns its parsed reply; fails (printing the reply)
/// unless it is `ok`.
pub fn okValue(
    d: *Daemon,
    conn: *proto.Connection,
    verb: []const u8,
    params: []const u8,
) !std.json.Parsed(Value) {
    const r = try d.call(conn, verb, params);
    if (r.value.object.get("ok") == null) {
        std.debug.print("{s} failed: {s}\n", .{ verb, conn.output.items });
        r.deinit();
        return error.CallFailed;
    }
    return r;
}

/// A ticket minted by the screen's own `{ticket}` exec binding (owned).
pub fn mint(c: *Screen, d: *Daemon, conn: *proto.Connection) ![]u8 {
    const argv = [_][]const u8{ "demo", "settings", "--ticket", "{ticket}" };
    try c.app.runTarget(.{ .exec = &argv });
    try std.testing.expectEqual(@as(usize, 0), c.app.execs.items.len);
    try answer(d, conn, &c.app, .{ .keys_list = false });
    try std.testing.expectEqual(@as(usize, 1), c.app.execs.items.len);
    const x = c.app.execs.orderedRemove(0);
    defer x.deinit(a);
    try std.testing.expectEqualStrings("--ticket", x.argv[2]);
    try std.testing.expectEqual(@as(usize, 32), x.argv[3].len);
    return a.dupe(u8, x.argv[3]);
}

/// Answer the screen's queued requests through the daemon under `conn`, each
/// reply fed back to the screen, until none is left. `config.get` is not
/// served by this harness, so the screen keeps the defaults.
pub fn answer(d: *Daemon, conn: *proto.Connection, app: *App, o: AnswerOptions) !void {
    while (app.requests.items.len > 0) {
        const reqs = try app.requests.toOwnedSlice(a);
        defer a.free(reqs);
        for (reqs) |r| {
            defer a.free(r.params);
            if (std.mem.eql(u8, r.verb, "config.get")) continue;
            if (!o.keys_list and std.mem.eql(u8, r.verb, "keys.list")) continue;
            try answerRequest(d, conn, app, r);
        }
    }
}

/// Answer only the oldest queued request.
pub fn answerFirst(d: *Daemon, conn: *proto.Connection, app: *App) !void {
    const r = app.requests.orderedRemove(0);
    defer a.free(r.params);
    try answerRequest(d, conn, app, r);
}

/// Send one screen request under `conn`, as the attach transport does, and
/// feed the reply back to the screen.
fn answerRequest(d: *Daemon, conn: *proto.Connection, app: *App, r: app_mod.Request) !void {
    try d.helloFor(conn, r.verb);
    conn.output.clearRetainingCapacity();
    conn.sent = 0;
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":{d},\"verb\":\"{s}\",\"params\":{s}}}",
        .{ r.id, r.verb, r.params },
    );
    defer a.free(line);
    try d.dispatcher.message(conn, .{ .ndjson = line });
    try app.control(std.mem.trimEnd(u8, conn.output.items, "\n"));
}

// ---- attach seams ---------------------------------------------------------

/// Run `attach`'s real reconnect lifecycle on `app` over an in-memory
/// connection, with no socket and no hello server.
pub fn reconnect(app: *App) !bool {
    attach.test_connect = offlineClient;
    defer attach.test_connect = null;
    var link: attach.Link = .{ .client = offlineClient(app.a) };
    defer link.client.deinit();
    var stopped: std.atomic.Value(bool) = .init(false);
    var env: std.process.Environ.Map = .init(app.a);
    defer env.deinit();
    const ctx: attach.Context = .{
        .gpa = app.a,
        .io = std.testing.io,
        .environ = .empty,
        .environ_map = &env,
        .stopped = &stopped,
    };
    const args: attach.Args = .{ .target = app.target, .path = .{}, .history = 0, .raw = false };
    return attach.reconnect(ctx, args, null, &link, app);
}

fn offlineClient(allocator: std.mem.Allocator) proto.Client {
    var conn = proto.Connection.init(allocator, -1);
    conn.protocol = .binary;
    conn.ready = true;
    return .{
        .connection = conn,
        .options = .{
            .tool = "venomx",
            .hello = .{ .identity = .{ .name = "test", .version = "0" } },
        },
    };
}

/// `attach`'s re-attach loop over scripted sessions, with no server: s0 (the
/// start) switches to s1, which has vanished; back on s0 it switches to s2,
/// which detaches. `calls`, `notices` and `images` record each attach.
pub const Present = struct {
    pub var calls: std.ArrayList([]const u8) = .empty;
    pub var notices: std.ArrayList(?[]const u8) = .empty;
    /// Whether each attach knew from the one before that images show.
    pub var images: std.ArrayList(bool) = .empty;
    /// s1 fails with `unavailable` instead of `not_found.session`.
    var broken = false;

    /// Run the loop from s0. The caller runs `deinit` afterwards.
    pub fn run(arena: std.mem.Allocator, with_broken: bool) !cli.Local.Outcome {
        broken = with_broken;
        defer broken = false;
        calls = .empty;
        notices = .empty;
        images = .empty;
        var stopped: std.atomic.Value(bool) = .init(false);
        var env: std.process.Environ.Map = .init(a);
        defer env.deinit();
        const ctx: attach.Context = .{
            .gpa = a,
            .io = std.testing.io,
            .environ = .empty,
            .environ_map = &env,
            .stopped = &stopped,
        };
        const first: attach.Args = .{
            .target = .{ .session = "s0" },
            .path = .{},
            .history = 0,
            .raw = false,
        };
        return attach.presentWith(ctx, arena, first, script);
    }

    pub fn deinit() void {
        calls.deinit(a);
        notices.deinit(a);
        images.deinit(a);
    }

    fn script(
        _: attach.Context,
        args: attach.Args,
        keep: ?std.mem.Allocator,
    ) anyerror!attach.Ended {
        try calls.append(a, args.target.session);
        try notices.append(a, args.notice);
        try images.append(a, if (args.host) |host| host.images else false);
        const id = args.target.session;
        if (std.mem.eql(u8, id, "s1")) {
            const code = if (broken) "unavailable" else "not_found.session";
            return .{ .outcome = attach.failure(code, "no such session") };
        }
        if (std.mem.eql(u8, id, "s2")) return .{ .outcome = .{ .status = 0 }, .detached = true };
        const next: []const u8 = switch (calls.items.len) {
            1 => "s1",
            3 => "s2",
            else => return .{ .outcome = .{ .status = 0 }, .detached = true },
        };
        return .{
            .outcome = .{ .status = 0 },
            .switch_to = try keep.?.dupe(u8, next),
            .host = .{ .images = true, .depth = .truecolor },
        };
    }
};
