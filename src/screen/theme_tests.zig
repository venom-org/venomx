//! The attach chrome with the default signal colour, for both
//! built-in themes and both colour modes.

const std = @import("std");
const term = @import("venom-term");
const app_mod = @import("app.zig");
const styles = @import("style.zig");
const chrome_theme = @import("../core/root.zig").theme;
const layout = @import("../core/root.zig").layout;
const proto = @import("proto");
const cfg = @import("cfg");
const manifest = @import("../manifest.zig");
const theme_verbs = @import("../testing/root.zig").theme_verbs;
const harness = @import("../testing/root.zig").harness;
const events = @import("../testing/root.zig").events;
const pane_stream = @import("pane_stream");
const App = app_mod.App;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// w0 = [p0 | p1] and w1 = [p2] in s0.
const topology = events.snapshot(&.{
    events.workspaceEntity(.{ .workspace = "w0", .nodes = events.split("cols", "p0", "p1") }),
    events.workspaceEntity(.{ .workspace = "w1", .number = 2, .nodes = events.lone("p2") }),
});

fn themedApp(name: chrome_theme.Name, mode: term.theme.Mode) !App {
    return themedAppAt(name, mode, 60);
}

fn themedAppAt(name: chrome_theme.Name, mode: term.theme.Mode, cols: u16) !App {
    var app = try harness.leaderApp(a, .{ .session = "s0" }, .{ .cols = cols, .rows = 10 }, .{});
    errdefer app.deinit();
    app.chrome = chrome_theme.chrome(name, mode);
    try app.control(topology);
    try app.control(events.checkpoint);
    return app;
}

/// `style` as the frame's line cells carry it: on the terminal ground.
fn onBg(c: term.theme.Chrome, style: term.Style) term.Style {
    var out = style;
    out.bg = c.color(c.theme.roles.bg);
    return out;
}

fn draw(app: *App) !term.Surface {
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var surface = try term.Surface.init(a, app.cols, app.rows);
    errdefer surface.deinit(&out.writer);
    try app.render(&surface);
    return surface;
}

fn find(surface: *const term.Surface, text: []const u8, y_from: u16) ?term.Cell {
    var y: u16 = y_from;
    while (y < surface.height) : (y += 1) {
        var x: u16 = 0;
        while (x < surface.width) : (x += 1) {
            const cell = surface.get(x, y) orelse continue;
            if (std.mem.eql(u8, cell.text, text)) return cell;
        }
    }
    return null;
}

test "the status line and borders are drawn in the theme, default signal, in both themes; a plain terminal gets the ANSI fallbacks" {
    for ([_]chrome_theme.Name{ .trve, .bone }) |name| {
        var app = try themedApp(name, .truecolor);
        defer app.deinit();
        var devnull: std.Io.Writer.Allocating = .init(a);
        defer devnull.deinit();
        var surface = try draw(&app);
        defer surface.deinit(&devnull.writer);
        const c = app.chrome;
        const t = c.theme;
        // The session block is a fill of the default signal with its on- text.
        const block = surface.get(0, 0).?;
        try std.testing.expectEqualStrings(" ", block.text);
        try expectEqual(c.sessionBlock(), block.style);
        try expectEqual(term.Color{ .rgb = t.hues.orange.rgb }, block.style.bg);
        try expectEqual(term.Color{ .rgb = t.roles.on_accent.rgb }, block.style.fg);
        try expect(block.style.bold);
        // The rest of the bar is bone-dim on grave.
        const last = surface.get(surface.width - 1, 0).?;
        try expectEqual(c.statusBar().bg, last.style.bg);
        try expectEqual(term.Color{ .rgb = t.roles.bg_bar.rgb }, last.style.bg);
        // The active workspace is bone and bold; the other is muted.
        const w0 = row0(&surface, "1", 0).?.cell;
        try expectEqual(term.Color{ .rgb = t.roles.fg.rgb }, w0.style.fg);
        try expect(w0.style.bold);
        // The unfocused pane's title line is `rule`; the focused pane's line and
        // the separator beside it are heavy, in the signal.
        const rule = find(&surface, "─", 1).?;
        try expectEqual(onBg(c, c.inactiveBorder()), rule.style);
        try expectEqual(onBg(c, c.focusedBorder()), find(&surface, "┃", 1).?.style);
        try expectEqual(onBg(c, c.focusedBorder()), find(&surface, "━", 1).?.style);
        // Nothing is drawn in a raw palette index or bare reverse video.
        for (0..surface.height) |y| for (0..surface.width) |x| {
            const style = surface.get(@intCast(x), @intCast(y)).?.style;
            try expect(!style.reverse);
            try expect(style.fg != .index and style.bg != .index);
        };
    }

    // The two themes differ; on a plain terminal the session block is the
    // signal's ANSI fallback, drawn as a reverse fill.
    var dark = try themedApp(.trve, .truecolor);
    defer dark.deinit();
    var light = try themedApp(.bone, .truecolor);
    defer light.deinit();
    try expect(!std.meta.eql(dark.chrome.sessionBlock(), light.chrome.sessionBlock()));
    var plain = try themedApp(.trve, .ansi16);
    defer plain.deinit();
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&plain);
    defer surface.deinit(&devnull.writer);
    const block = surface.get(0, 0).?;
    try expectEqual(plain.chrome.sessionBlock(), block.style);
    try expect(block.style.reverse);
}

test "config set switches the theme: theme.changed fires once and the next render uses it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
    defer a.free(base);
    const user = try std.fs.path.join(a, &.{ base, "config.json" });
    defer a.free(user);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config.json", .data = "{}" });
    var store = try ThemeStore.init(a, .{ .io = std.testing.io, .path = user });
    defer store.deinit();
    const d = try harness.Daemon.create();
    defer d.destroy();
    var themes: theme_verbs.Themes = .{ .product = &d.product, .io = std.testing.io };
    defer themes.deinit();
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    try expect(try themes.configure(scratch.allocator(), store.current().theme) == null);
    const bindings = d.product.bindings() ++
        .{proto.Binding{ .verb = "events", .handler = proto.VerbHandler.init(&d.events) }} ++
        themes.bindings();

    var dispatcher = try proto.Dispatcher.init(a, &theme_schema, &bindings, .{}, null);
    defer dispatcher.deinit();
    try harness.topology(d);
    // An attached screen, in truecolor, takes its theme from theme.get.
    var screen = d.connection(proto.grants.owner);
    defer screen.deinit();
    try d.ok(&screen, "screen.hello", "{\"session\":\"s0\",\"depth\":\"truecolor\"}");
    var c = try harness.Screen.init(60, 10);
    defer c.deinit();
    c.app.chrome.mode = .truecolor;
    try c.sync(d);
    try c.app.requestTheme();
    try answerThemes(&c.app, &dispatcher, &screen);
    try expectEqualStrings("trve", c.app.chrome.theme.name);
    try expectGround(&c.app, term.theme.trve.roles.pane().rgb);
    // config set, with no reload, read as the daemon reads it (twice:
    // the same value again changes nothing): one theme.changed.
    const before = countEvents(d, "theme.changed");

    try expect((try store.set("theme.mode", "\"light\"")).changed);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try expect(
        try themes.follow(arena.allocator(), try store.get(arena.allocator(), "theme")) == null,
    );

    try expect(
        try themes.follow(arena.allocator(), try store.get(arena.allocator(), "theme")) == null,
    );

    try expectEqual(before + 1, countEvents(d, "theme.changed"));
    // The screen reads the theme again on the event; its next render is bone.
    try c.sync(d);
    try answerThemes(&c.app, &dispatcher, &screen);
    try expectEqualStrings("bone", c.app.chrome.theme.name);
    try expectGround(&c.app, term.theme.bone.roles.pane().rgb);
    try expectEqual(term.theme.bone.hues.orange, c.app.chrome.signalSwatch());
    // A reply the client cannot read keeps the theme it has.
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"theme.changed\",\"data\":{\"name\":\"x\"," ++
            "\"kind\":\"dark\"}}}",
    );

    const r = c.app.requests.pop().?;
    a.free(r.params);
    const bad = try std.fmt.allocPrint(
        a,
        "{{\"id\":{d},\"ok\":{{\"name\":\"x\",\"kind\":\"purple\"}}}}",
        .{r.id},
    );

    defer a.free(bad);
    try c.app.control(bad);
    try expectEqualStrings("bone", c.app.chrome.theme.name);
}

test "theme.mode auto: dark while the host says nothing, light on its CSI ? 997 ; 2 n" {
    const d = try harness.Daemon.create();
    defer d.destroy();
    var themes: theme_verbs.Themes = .{ .product = &d.product, .io = std.testing.io };
    defer themes.deinit();
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    const settings: chrome_theme.Settings = .{ .mode = .auto };
    try expect(try themes.configure(scratch.allocator(), settings) == null);
    const bindings = d.product.bindings() ++
        .{proto.Binding{ .verb = "events", .handler = proto.VerbHandler.init(&d.events) }} ++
        themes.bindings();

    var dispatcher = try proto.Dispatcher.init(a, &theme_schema, &bindings, .{}, null);
    defer dispatcher.deinit();
    try harness.topology(d);
    var screen = d.connection(proto.grants.owner);
    defer screen.deinit();
    try d.ok(&screen, "screen.hello", "{\"session\":\"s0\",\"depth\":\"truecolor\"}");
    var c = try harness.Screen.init(60, 10);
    defer c.deinit();
    c.app.chrome.mode = .truecolor;
    c.app.screen_id = try a.dupe(u8, "scr0");
    try c.sync(d);
    // The probe got no answer from the host: dark.
    c.app.setHostScheme(null);
    try sendSizes(&c.app, &dispatcher, &screen);
    try expectEqual(@as(?chrome_theme.Scheme, null), d.product.screens.host_scheme);
    try c.app.requestTheme();
    try answerThemes(&c.app, &dispatcher, &screen);
    try expectEqualStrings("trve", c.app.chrome.theme.name);
    // The host turns light: its report is taken out of the input, and the
    // next screen.size carries it.
    const before = countEvents(d, "theme.changed");

    // Split across reads, the start is kept until the rest arrives.
    try expectEqual(@as(usize, 0), try c.app.feedInput("\x1b[?997;"));
    try expectEqual(@as(usize, 10), try c.app.feedInput("\x1b[?997;2nx"));
    try expectEqual(@as(?chrome_theme.Scheme, .light), c.app.host_scheme);
    try c.app.reportFocus();
    try sendSizes(&c.app, &dispatcher, &screen);
    try expectEqual(@as(?chrome_theme.Scheme, .light), d.product.screens.host_scheme);
    // The daemon picks the theme again, as its loop does on a new scheme.
    try expect(themes.host != d.product.screens.host_scheme);
    try expect(try themes.configure(scratch.allocator(), settings) == null);
    try expectEqual(before + 1, countEvents(d, "theme.changed"));
    // The screen reads the theme on the event and paints in bone.
    try c.sync(d);
    try answerThemes(&c.app, &dispatcher, &screen);
    try expectEqualStrings("bone", c.app.chrome.theme.name);
    try expectGround(&c.app, term.theme.bone.roles.pane().rgb);
    for (c.app.panes.items) |p| try expectEqual(
        chrome_theme.paneColors(&term.theme.bone),
        p.stream.colors.?,
    );
}

/// Send the app's queued `screen.size` requests through `dispatcher`.
fn sendSizes(app: *App, dispatcher: *proto.Dispatcher, conn: *proto.Connection) !void {
    var i: usize = 0;
    while (i < app.requests.items.len) {
        if (!std.mem.eql(u8, app.requests.items[i].verb, "screen.size")) {
            i += 1;
            continue;
        }
        const r = app.requests.orderedRemove(i);
        defer a.free(r.params);
        var reply = try call(dispatcher, conn, @intCast(r.id), r.verb, r.params);
        defer reply.deinit();
        try expect(reply.value.object.get("ok") != null);
    }
}

test "theme.get returns name, kind, the screen's colour depth, signal, roles, hues and ansi" {
    const d = try harness.Daemon.create();
    defer d.destroy();
    var themes: theme_verbs.Themes = .{ .product = &d.product, .io = std.testing.io };
    defer themes.deinit();
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    _ = try themes.configure(scratch.allocator(), .{ .mode = .light });
    const bindings = d.product.bindings() ++
        .{proto.Binding{ .verb = "events", .handler = proto.VerbHandler.init(&d.events) }} ++
        themes.bindings();

    var dispatcher = try proto.Dispatcher.init(a, &theme_schema, &bindings, .{}, null);
    defer dispatcher.deinit();
    try harness.topology(d);
    var screen = d.connection(proto.grants.owner);
    defer screen.deinit();
    try d.ok(&screen, "screen.hello", "{\"session\":\"s0\",\"depth\":\"256\"}");
    // A session tagged signal=blue has the theme's blue as its signal.
    try d.ok(
        &d.owner,
        "session.tag",
        "{\"session\":\"s0\",\"set\":[{\"key\":\"signal\",\"value\":\"blue\"}]}",
    );

    try d.ok(
        &screen,
        "screen.size",
        "{\"workspace\":\"w0\",\"cols\":80,\"rows\":24,\"area_cols\":80,\"area_rows\":22}",
    );

    var got = try call(&dispatcher, &screen, 1, "theme.get", "{}");
    defer got.deinit();
    const ok = got.value.object.get("ok").?.object;
    try expectEqualStrings("bone", ok.get("name").?.string);
    try expectEqualStrings("light", ok.get("kind").?.string);
    try expectEqualStrings("256", ok.get("depth").?.string);
    try expectEqualStrings("scr0", ok.get("screen").?.string);
    try expectEqualStrings(
        &chrome_theme.hex(term.theme.bone.hues.blue.rgb),
        ok.get("signal").?.string,
    );

    try expectEqualStrings("#f3f2f2", ok.get("roles").?.object.get("bg").?.string);
    try expectEqualStrings("#ebe7e6", ok.get("roles").?.object.get("bg_pane").?.string);
    try expectEqual(@as(usize, 18), ok.get("roles").?.object.count());
    try expectEqualStrings(
        &chrome_theme.hex(term.theme.bone.hues.orange.rgb),
        ok.get("hues").?.object.get("orange").?.string,
    );

    try expectEqual(@as(usize, 16), ok.get("ansi").?.array.items.len);
    // Another connection names the screen; with none and no screen of its
    // own it gets the most recently active one.
    var other = d.connection(proto.grants.owner);

    defer other.deinit();
    var named = try call(&dispatcher, &other, 2, "theme.get", "{\"screen\":\"scr0\"}");
    defer named.deinit();
    try expectEqualStrings("256", named.value.object.get("ok").?.object.get("depth").?.string);
    var unnamed = try call(&dispatcher, &other, 3, "theme.get", "{}");
    defer unnamed.deinit();
    try expectEqualStrings("scr0", unnamed.value.object.get("ok").?.object.get("screen").?.string);
    var missing = try call(&dispatcher, &other, 4, "theme.get", "{\"screen\":\"scr9\"}");
    defer missing.deinit();
    try expectEqualStrings(
        "not_found.screen",
        missing.value.object.get("error").?.object.get("code").?.string,
    );

    try expectEqualStrings("screen", ok.get("source").?.string);
    // A pane no screen shows (p2, on w1) gets the server's theme, saying so.
    var hidden = try call(&dispatcher, &other, 6, "theme.get", "{\"from_pane\":\"p2\"}");
    defer hidden.deinit();
    const h = hidden.value.object.get("ok").?.object;
    try expectEqualStrings("server", h.get("source").?.string);
    try expectEqualStrings("bone", h.get("name").?.string);
    try expect(h.get("screen") == null);
    try expectEqualStrings(
        &chrome_theme.hex(term.theme.bone.hues.blue.rgb),
        h.get("signal").?.string,
    );

    var listed = try call(&dispatcher, &other, 5, "theme.list", "{}");
    defer listed.deinit();
    const l = listed.value.object.get("ok").?.object;
    try expectEqualStrings("bone", l.get("current").?.string);
    try expectEqual(term.theme.builtins.len, l.get("themes").?.array.items.len);
}

test "a five-line theme file inheriting trve is the chrome's theme; theme.list shows it; config check names a bad colour's file and key" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
    defer a.free(base);
    const user = try std.fs.path.join(a, &.{ base, "config.json" });
    defer a.free(user);
    const dir = try std.fs.path.join(a, &.{ base, "themes" });
    defer a.free(dir);
    try tmp.dir.createDirPath(std.testing.io, "themes");
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "themes/mine.json", .data =
        \\{
        \\  "inherits": "trve",
        \\  "roles": { "bg": "#101820", "bg_bar": "#203040" },
        \\  "chrome": { "focus_border": "light" }
        \\}
    });

    try tmp.dir.writeFile(
        std.testing.io,
        .{
            .sub_path = "config.json",
            .data = "{ \"theme\": { \"dark\": \"mine\", \"signal\": \"green\" } }",
        },
    );

    var store = try ThemeStore.init(a, .{ .io = std.testing.io, .path = user });
    defer store.deinit();
    const d = try harness.Daemon.create();
    defer d.destroy();
    var themes: theme_verbs.Themes = .{ .product = &d.product, .io = std.testing.io, .dir = dir };
    defer themes.deinit();
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    try expect(try themes.configure(scratch.allocator(), store.current().theme) == null);
    var guard: theme_verbs.ConfigGuard(ThemeStore) = .{ .store = &store, .themes = &themes };
    var config_bindings = store.bindings();
    for (&config_bindings) |*b| if (std.mem.eql(u8, b.verb, "config.check") or
        std.mem.eql(u8, b.verb, "config.reload"))
    {
        b.handler = proto.VerbHandler.init(&guard);
    };

    const bindings = d.product.bindings() ++
        .{proto.Binding{ .verb = "events", .handler = proto.VerbHandler.init(&d.events) }} ++
        themes.bindings() ++
        config_bindings;

    const schema = comptime cfg.mergeWith(
        theme_schema,
        .{ .errors = &@import("../core/root.zig").theme_files.config_errors },
    );

    var dispatcher = try proto.Dispatcher.init(a, &schema, &bindings, .{}, null);
    defer dispatcher.deinit();
    try harness.topology(d);
    var screen = d.connection(proto.grants.owner);
    defer screen.deinit();
    try d.ok(&screen, "screen.hello", "{\"session\":\"s0\",\"depth\":\"truecolor\"}");
    var c = try harness.Screen.init(60, 10);
    defer c.deinit();
    c.app.chrome.mode = .truecolor;
    try c.sync(d);
    try c.app.requestTheme();
    try answerThemes(&c.app, &dispatcher, &screen);
    // The chrome paints the file's colours over trve's, its signal is
    // theme.signal, and the focused border is light.
    try expectEqualStrings("mine", c.app.chrome.theme.name);

    // The file sets bg, not bg_pane: the ground inside frames stays trve's.
    try expectGround(&c.app, term.theme.trve.roles.pane().rgb);
    try expectEqual(term.theme.trve.roles.fg, c.app.chrome.theme.roles.fg);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&c.app);
    defer surface.deinit(&devnull.writer);
    try expectEqual(
        term.Color{ .rgb = .{ 0x20, 0x30, 0x40 } },
        surface.get(surface.width - 1, 0).?.style.bg,
    );

    try expectEqual(term.theme.trve.hues.green, c.app.chrome.signalSwatch());
    try expect(find(&surface, "━", 1) == null and find(&surface, "┃", 1) == null);
    // theme.list: the built-ins, then the user file, and the active one.
    var listed = try call(&dispatcher, &screen, 7, "theme.list", "{}");
    defer listed.deinit();
    const l = listed.value.object.get("ok").?.object;
    try expectEqualStrings("mine", l.get("current").?.string);
    const items = l.get("themes").?.array.items;
    const n = term.theme.builtins.len;
    try expectEqual(n + 1, items.len);
    try expectEqualStrings("builtin", items[0].object.get("source").?.string);
    try expectEqualStrings("mine", items[n].object.get("name").?.string);
    try expectEqualStrings("user", items[n].object.get("source").?.string);
    try expectEqualStrings("dark", items[n].object.get("kind").?.string);
    // A bad colour: config check fails with the file and the key path.
    var ok_check = try call(&dispatcher, &d.owner, 8, "config.check", "{}");
    defer ok_check.deinit();
    try expect(ok_check.value.object.get("ok") != null);
    try tmp.dir.writeFile(
        std.testing.io,
        .{ .sub_path = "themes/mine.json", .data = "{ \"roles\": { \"accent\": \"#ff88\" } }" },
    );

    var bad = try call(&dispatcher, &d.owner, 9, "config.check", "{}");
    defer bad.deinit();
    const e = bad.value.object.get("error").?.object;
    try expectEqualStrings("invalid_params.theme_file", e.get("code").?.string);
    const data = e.get("data").?.object;
    try expectEqualStrings(
        try std.fs.path.join(scratch.allocator(), &.{ dir, "mine.json" }),
        data.get("path").?.string,
    );

    try expectEqualStrings("roles.accent", data.get("key").?.string);
    try expectEqualStrings("theme.dark", data.get("setting").?.string);
    // The daemon keeps the theme it has.
    try expect(try themes.configure(scratch.allocator(), store.current().theme) != null);
    try expectEqualStrings("mine", themes.theme.name);
}

const ThemeOnly = struct { theme: chrome_theme.Settings = .{} };
const ThemeStore = cfg.Store(ThemeOnly, &.{});

const theme_schema: proto.schema.Schema = .{
    .tool = "venomx",
    .summary = "theme",
    .verbs = &(manifest.product ++ manifest.theme_verbs ++ .{manifest.events}),
};

fn expectEqualStrings(expected: []const u8, actual: []const u8) !void {
    try std.testing.expectEqualStrings(expected, actual);
}

fn call(
    dispatcher: *proto.Dispatcher,
    conn: *proto.Connection,
    id: u64,
    verb: []const u8,
    params: []const u8,
) !std.json.Parsed(std.json.Value) {
    conn.output.clearRetainingCapacity();
    conn.sent = 0;
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":{d},\"verb\":\"{s}\",\"params\":{s}}}",
        .{ id, verb, params },
    );
    defer a.free(line);
    try dispatcher.message(conn, .{ .ndjson = line });
    return std.json.parseFromSlice(
        std.json.Value,
        a,
        std.mem.trimEnd(u8, conn.output.items, "\n"),
        .{},
    );
}

/// Answer the app's queued theme.get requests through `dispatcher`.
fn answerThemes(app: *App, dispatcher: *proto.Dispatcher, conn: *proto.Connection) !void {
    var answered: usize = 0;
    var i: usize = 0;
    while (i < app.requests.items.len) {
        if (!std.mem.eql(u8, app.requests.items[i].verb, "theme.get")) {
            i += 1;
            continue;
        }
        const r = app.requests.orderedRemove(i);
        defer a.free(r.params);
        var reply = try call(dispatcher, conn, @intCast(r.id), r.verb, r.params);
        defer reply.deinit();
        try app.control(std.mem.trimEnd(u8, conn.output.items, "\n"));
        answered += 1;
    }
    try expectEqual(@as(usize, 1), answered);
}

fn countEvents(d: *harness.Daemon, kind: []const u8) usize {
    var n: usize = 0;
    for (d.events.entries.items[d.events.head..]) |e| n += @intFromBool(
        std.mem.eql(u8, e.type, kind),
    );
    return n;
}

fn expectGround(app: *App, rgb: term.theme.Rgb) !void {
    var surface = try draw(app);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    defer surface.deinit(&devnull.writer);
    try expectEqual(term.Color{ .rgb = rgb }, surface.defaults.bg);
}

/// The cells of row 0 as (x, cell) for every cell whose text is `text`.
fn row0(
    surface: *const term.Surface,
    text: []const u8,
    nth: usize,
) ?struct { x: u16, cell: term.Cell } {
    var seen: usize = 0;
    var x: u16 = 0;
    while (x < surface.width) : (x += 1) {
        const cell = surface.get(x, 0).?;
        if (!std.mem.eql(u8, cell.text, text)) continue;
        if (seen == nth) return .{ .x = x, .cell = cell };
        seen += 1;
    }
    return null;
}

/// The fang cut as a host that draws it sees it.
const fang_glyph = @import("../core/root.zig").glyphs.Support.fangCut(.{});

/// The first column of row 0 past the session block.
fn blockEnd(surface: *const term.Surface, c: term.theme.Chrome) u16 {
    var x: u16 = 0;
    while (x < surface.width and std.meta.eql(surface.get(x, 0).?.style, c.sessionBlock())) x += 1;
    return x;
}

test "the fang cut follows the session block, once, with or without a message; the workspaces are on ash, the active one bone bold, with no marker" {
    for ([_]chrome_theme.Name{ .trve, .bone }) |name| {
        var app = try themedApp(name, .truecolor);
        defer app.deinit();
        // A status message on the right changes nothing on the left.
        if (name == .bone) app.say("hello", .{});
        var devnull: std.Io.Writer.Allocating = .init(a);
        defer devnull.deinit();
        var surface = try draw(&app);
        defer surface.deinit(&devnull.writer);
        const c = app.chrome;
        const signal = term.Color{ .rgb = c.theme.hues.orange.rgb };
        const grave = term.Color{ .rgb = c.theme.roles.bg_bar.rgb };
        const ash = term.Color{ .rgb = c.theme.roles.selection.rgb };
        // " s0 " is the block; the cut is in the signal on the workspaces' ash
        // right after it.
        const fang = row0(&surface, fang_glyph, 0).?;
        try expectEqual(blockEnd(&surface, c), fang.x);
        try expectEqual(signal, fang.cell.style.fg);
        try expectEqual(ash, fang.cell.style.bg);
        // The workspaces end with a cell of ash and a quieter cut in ash on grave.
        const cut = row0(&surface, fang_glyph, 1).?;
        try expect(row0(&surface, fang_glyph, 2) == null);
        try expectEqual(ash, surface.get(cut.x - 1, 0).?.style.bg);
        try expectEqual(ash, cut.cell.style.fg);
        try expectEqual(grave, cut.cell.style.bg);
        try expect(row0(&surface, "│", 0) == null or row0(&surface, "│", 0).?.x > fang.x);
        // The active workspace: its index in bone bold, no marker.
        try expect(row0(&surface, "▸", 0) == null);
        const mark = row0(&surface, "1", 0).?;
        try expect(mark.x > fang.x);
        const id = mark.cell;
        try expect(id.style.bold);
        try expectEqual(term.Color{ .rgb = c.theme.roles.fg.rgb }, id.style.fg);
        try expectEqual(ash, id.style.bg);
        // The other workspace, two cells on, is bone-dim and not bold.
        const other = surface.get(mark.x + 3, 0).?;
        try std.testing.expectEqualStrings("2", other.text);
        try expectEqual(c.color(c.theme.roles.fg_dim), other.style.fg);
        try expect(!other.style.bold);
        if (name == .bone) try expect(row0(&surface, "h", 0) != null);
    }
}

test "the mode chip is bold on the signal, with no glyph" {
    for ([_]chrome_theme.Name{ .trve, .bone }) |name| {
        var app = try themedApp(name, .truecolor);
        defer app.deinit();
        _ = try app.feedInput("\x02");
        var devnull: std.Io.Writer.Allocating = .init(a);
        defer devnull.deinit();
        var surface = try draw(&app);
        defer surface.deinit(&devnull.writer);
        const c = app.chrome;
        const l = row0(&surface, "L", 0).?;
        try std.testing.expectEqualStrings("E", surface.get(l.x + 1, 0).?.text);
        try expectEqual(c.signal(), l.cell.style.bg);
        try expectEqual(c.color(c.onSignalSwatch()), l.cell.style.fg);
        try expect(l.cell.style.bold);
        try expect(!std.meta.eql(l.cell.style.bg, c.color(c.theme.roles.danger)));
        // No `◆` precedes the label.
        try expect(row0(&surface, "◆", 0) == null);
        // It sits in the session zone a cell after the name, on the
        // screen's ground (the default background), and the fang closes the
        // zone after it.
        try std.testing.expectEqualStrings(" ", surface.get(l.x - 1, 0).?.text);
        try expect(surface.get(l.x - 1, 0).?.style.bg == .default);
        try expectEqual(c.sessionBlock().bg, surface.get(l.x - 2, 0).?.style.bg);
        try expectEqual(l.x + @as(u16, "LEADER".len), row0(&surface, fang_glyph, 0).?.x);
    }
}

test "lock mode uses the one mode chip, on the status line and the key line, and no danger fill" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    _ = try app.feedInput("\x02Q");
    try expect(app.locked());
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const chip = styles.modeChip(app.chrome);
    const danger = app.chrome.color(app.chrome.theme.roles.danger);
    const l = row0(&surface, "L", 0).?;
    try std.testing.expectEqualStrings("O", surface.get(l.x + 1, 0).?.text);
    try expectEqual(chip, l.cell.style);
    const y = app.keyLineRow().?;
    try std.testing.expectEqualStrings("L", surface.get(2, y).?.text);
    try expectEqual(chip, surface.get(2, y).?.style);
    var x: u16 = 0;
    while (x < surface.width) : (x += 1) {
        try expect(!std.meta.eql(surface.get(x, y).?.style.bg, danger));
        try expect(!std.meta.eql(surface.get(x, 0).?.style.bg, danger));
    }
}

test "info attention keeps a rule border; focus wins; urgent shows warn" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const c = app.chrome;
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p1\"," ++
            "\"level\":\"info\",\"reason\":\"\",\"revision\":1}}}",
    );
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    {
        var surface = try draw(&app);
        defer surface.deinit(&devnull.writer);
        // p1 has `info`: its title line stays `rule`, and only the mark shows it.
        const line = find(&surface, "─", 1).?;
        try expectEqual(onBg(c, c.inactiveBorder()), line.style);
        try expect(!std.meta.eql(line.style.fg, term.Color{ .rgb = c.theme.hues.orange.rgb }));
        try expect(find(&surface, "◆", 1) != null);
        // Focus wins on the shared separator.
        try expectEqual(onBg(c, c.focusedBorder()), find(&surface, "┃", 1).?.style);
    }
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p1\"," ++
            "\"level\":\"urgent\",\"reason\":\"\",\"revision\":2}}}",
    );
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    try expectEqual(onBg(c, c.text(c.theme.roles.warn)), find(&surface, "─", 1).?.style);
    try expectEqual(onBg(c, c.focusedBorder()), find(&surface, "┃", 1).?.style);
    try expect(find(&surface, "▲", 1) != null);
}

test "a tile that needs you is a light warn frame with needs you; an exited one has ✕, its code and its close key" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const c = app.chrome;
    try goLive(app.pane("p0").?, 29, 8);
    try goLive(app.pane("p1").?, 30, 8);
    try setPane(&app, "{\"pane\":\"p1\",\"session\":\"s0\",\"argv0\":\"codex\"}");
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p1\"," ++
            "\"level\":\"warn\",\"reason\":\"\",\"revision\":1}}}",
    );
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    {
        var surface = try draw(&app);
        defer surface.deinit(&devnull.writer);
        const row = try rowString(&surface, 1);
        defer a.free(row);
        try expect(std.mem.indexOf(u8, row, "─ ▲ codex ") != null);
        try expect(std.mem.indexOf(u8, row, " needs you ─┐") != null);
        // Light lines in warn, the focused tile beside it stays heavy.
        try expectEqual(onBg(c, c.text(c.theme.roles.warn)), find(&surface, "┐", 1).?.style);
        try expect(find(&surface, "┏", 1) != null);
    }

    // Exited with the warn still set: ✕, no `needs you`, the frame in `border`.
    app.pane("p1").?.stream.exit = .{ .code = 1 };
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const row = try rowString(&surface, 1);
    defer a.free(row);
    // The tile is narrow: the detail is cut first, the close key stays.
    try expect(std.mem.indexOf(u8, row, "─ ✕ codex") != null);
    try expect(std.mem.indexOf(u8, row, " alt+q close ─┐") != null);
    try expect(std.mem.indexOf(u8, row, "needs you") == null);
    try expectEqual(onBg(c, c.inactiveBorder()), find(&surface, "┐", 1).?.style);
}

fn send(app: *App, comptime fmt: []const u8, args: anytype) !void {
    const msg = try std.fmt.allocPrint(a, "{{\"id\":2,\"item\":{{\"type\":" ++ fmt ++ "}}}}", args);
    defer a.free(msg);
    try app.control(msg);
}

fn markOf(app: *App, id: []const u8) []const u8 {
    return app.paneMark(app.pane(id).?).glyph;
}

fn programRecords(app: *App, records: []const u8) !void {
    try send(
        app,
        "\"program.status_changed\",\"data\":{{\"pane\":\"p1\",\"reason\":\"report\"," ++
            "\"records\":{s}}}",
        .{records},
    );
}

fn exitCode(app: *App, code: []const u8) !void {
    try send(
        app,
        "\"command.finished\",\"data\":{{\"pane\":\"p1\",\"command\":\"c\"," ++
            "\"reason\":\"osc133\"{s}}}",
        .{code},
    );
}

test "OSC 7501 record states map by summary priority, and no report is idle" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try setPane(&app, "{\"pane\":\"p1\",\"session\":\"s0\"}");
    try expectEqualStrings("○", markOf(&app, "p1"));
    try programRecords(&app, "[{\"id\":\"x\",\"state\":\"working\"}]");
    try expectEqualStrings("◆", markOf(&app, "p1"));
    try programRecords(
        &app,
        "[{\"id\":\"x\",\"state\":\"working\"},{\"id\":\"y\",\"state\":\"error\"}]",
    );

    try expectEqualStrings("✕", markOf(&app, "p1"));
    try programRecords(
        &app,
        "[{\"id\":\"x\",\"state\":\"working\"},{\"id\":\"y\",\"state\":\"done\"}]",
    );

    try expectEqualStrings("●", markOf(&app, "p1"));
    try programRecords(&app, "[{\"id\":\"x\",\"state\":\"idle\"}]");
    try expectEqualStrings("○", markOf(&app, "p1"));
    try programRecords(
        &app,
        "[{\"id\":\"x\",\"state\":\"error\"},{\"id\":\"y\",\"state\":\"blocked\"},{\"id\":\"z\"," ++
            "\"state\":\"working\"}]",
    );

    try expectEqualStrings("▲", markOf(&app, "p1"));
    try programRecords(&app, "[]");
    try expectEqualStrings("○", markOf(&app, "p1"));
    // The mark is drawn on the title line.
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    try expect(find(&surface, "○", 1) != null);
}

test "the last OSC 133 exit, its precedence, and unknown exits" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try setPane(&app, "{\"pane\":\"p1\",\"session\":\"s0\"}");
    try exitCode(&app, ",\"exit_code\":0");
    try expectEqualStrings("●", markOf(&app, "p1"));
    try exitCode(&app, ",\"exit_code\":2");
    try expectEqualStrings("✕", markOf(&app, "p1"));
    try send(&app, "\"command.started\",\"data\":{{\"pane\":\"p1\",\"command\":\"c2\"}}", .{});
    try expectEqualStrings("○", markOf(&app, "p1"));
    // No exit_code: the status is unknown.
    try exitCode(&app, ",\"exit_code\":2");
    try exitCode(&app, "");
    try expectEqualStrings("○", markOf(&app, "p1"));
    // An OSC 7501 report outranks the last command.
    try exitCode(&app, ",\"exit_code\":1");
    try programRecords(&app, "[{\"id\":\"x\",\"state\":\"working\"}]");
    try expectEqualStrings("◆", markOf(&app, "p1"));
    // The process exit outranks both, and attention does not outrank the exit.
    try programRecords(&app, "[{\"id\":\"x\",\"state\":\"blocked\"}]");
    app.pane("p1").?.stream.exit = .{ .code = 0 };
    try expectEqualStrings("●", markOf(&app, "p1"));
    try send(
        &app,
        "\"pane.attention_changed\",\"data\":{{\"pane\":\"p1\",\"level\":\"info\"," ++
            "\"reason\":\"\",\"revision\":1}}",
        .{},
    );
    try expectEqualStrings("●", markOf(&app, "p1"));
    app.pane("p1").?.stream.exit = null;
    try expectEqualStrings("◆", markOf(&app, "p1"));
}

test "malformed reports keep the old state; no event or entity creates an unknown pane; pane.removed clears it" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try setPane(&app, "{\"pane\":\"p1\",\"session\":\"s0\"}");
    try programRecords(&app, "[{\"id\":\"x\",\"state\":\"working\"}]");
    try exitCode(&app, ",\"exit_code\":1");
    try std.testing.expectError(
        error.BadEvent,
        programRecords(
            &app,
            "[{\"id\":\"x\",\"state\":\"working\"},{\"id\":\"y\",\"state\":\"bogus\"}]",
        ),
    );

    try std.testing.expectError(error.BadEvent, programRecords(&app, "[{\"id\":\"x\"}]"));
    try std.testing.expectError(error.BadEvent, programRecords(&app, "\"nope\""));
    try expectEqualStrings("◆", markOf(&app, "p1"));
    try programRecords(&app, "[]");
    for ([_][]const u8{
        ",\"exit_code\":256",
        ",\"exit_code\":-1",
        ",\"exit_code\":\"0\"",
        ",\"exit_code\":1.5",
    }) |bad| {
        try std.testing.expectError(error.BadEvent, exitCode(&app, bad));
        try expectEqualStrings("✕", markOf(&app, "p1"));
    }

    const before = app.shared.panes.items.len;
    // A late event for a closed pane.
    try send(
        &app,
        "\"program.status_changed\",\"data\":{{\"pane\":\"p9\",\"records\":[{{\"id\":\"x\"," ++
            "\"state\":\"working\"}}]}}",
        .{},
    );

    try send(&app, "\"command.started\",\"data\":{{\"pane\":\"p9\",\"command\":\"c\"}}", .{});
    try send(&app, "\"command.finished\",\"data\":{{\"pane\":\"p9\",\"exit_code\":1}}", .{});
    try expect(app.shared.pane("p9") == null);
    // Rejected events create no pane either.
    try std.testing.expectError(
        error.BadEvent,
        send(&app, "\"pane.tags_changed\",\"data\":{{\"pane\":\"p9\"}}", .{}),
    );

    try std.testing.expectError(
        error.BadEvent,
        send(
            &app,
            "\"pane.attention_changed\",\"data\":{{\"pane\":\"p9\",\"level\":\"bogus\"}}",
            .{},
        ),
    );

    try std.testing.expectError(
        error.BadEvent,
        send(&app, "\"program.status_changed\",\"data\":{{\"pane\":\"p9\",\"records\":5}}", .{}),
    );

    try std.testing.expectError(
        error.BadEvent,
        send(&app, "\"command.finished\",\"data\":{{\"pane\":\"p9\",\"exit_code\":999}}", .{}),
    );

    try std.testing.expectError(
        error.BadEvent,
        send(&app, "\"pane.created\",\"data\":{{\"pane\":\"p9\",\"tags\":5}}", .{}),
    );

    {
        var bad = try std.json.parseFromSlice(
            std.json.Value,
            std.testing.allocator,
            "{\"pane\":\"p9\",\"attention\":{\"level\":\"bogus\"}}",
            .{},
        );
        defer bad.deinit();
        try std.testing.expectError(error.BadEvent, app.shared.paneEntity(bad.value));
    }

    try expect(app.shared.pane("p9") == null);
    try expectEqual(before, app.shared.panes.items.len);
    // A removed pane's state goes with it.
    try programRecords(&app, "[{\"id\":\"x\",\"state\":\"blocked\"}]");
    try std.testing.expect(app.shared.pane("p1").?.program == .blocked);
    try send(&app, "\"pane.removed\",\"data\":{{\"pane\":\"p1\"}}", .{});
    try std.testing.expect(app.shared.pane("p1") == null);
    // A late event for it creates nothing.
    try programRecords(&app, "[{\"id\":\"x\",\"state\":\"working\"}]");
    try expect(app.shared.pane("p1") == null);
}

test "the program_status snapshot entity seeds the mark, and the lone pane's border shows it" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const panes = ",{\"resource\":\"pane:p1\",\"entity_type\":\"pane\"," ++
        "\"content\":\"{\\\"pane\\\":\\\"p1\\\",\\\"session\\\":\\\"s0\\\"}\"," ++
        "\"event_types\":[]}" ++
        ",{\"resource\":\"pane:p2\",\"entity_type\":\"pane\"," ++
        "\"content\":\"{\\\"pane\\\":\\\"p2\\\",\\\"session\\\":\\\"s0\\\"}\"," ++
        "\"event_types\":[]}";
    const snap = topology[0 .. topology.len - 4] ++
        panes ++
        ",{\"resource\":\"pane:p1\",\"entity_type\":\"program_status\"," ++
        "\"content\":\"{\\\"pane\\\":\\\"p1\\\",\\\"records\\\":[{\\\"id\\\":\\\"x\\\"," ++
        "\\\"state\\\":\\\"blocked\\\"}]}\",\"event_types\":[]}" ++
        ",{\"resource\":\"pane:p2\",\"entity_type\":\"program_status\"," ++
        "\"content\":\"{\\\"pane\\\":\\\"p2\\\",\\\"records\\\":[{\\\"id\\\":\\\"x\\\"," ++
        "\\\"state\\\":\\\"working\\\"}]}\",\"event_types\":[]}]}}}";
    try app.control(snap);
    try app.control(events.checkpoint);
    try expectEqualStrings("▲", markOf(&app, "p1"));
    // p0 has no report.
    try expectEqualStrings("○", markOf(&app, "p0"));
    try app.run(.{ .local = .workspace_next });
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const border = try rowString(&surface, 1);
    defer a.free(border);
    try expect(std.mem.startsWith(u8, border, "┏━ ◆ ━"));
}

test "one bad program_status entity is skipped, the rest of the snapshot applies" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const bad = ",{\"resource\":\"pane:p1\",\"entity_type\":\"program_status\"," ++
        "\"content\":\"{\\\"pane\\\":\\\"p1\\\",\\\"records\\\":[{\\\"id\\\":\\\"x\\\"," ++
        "\\\"state\\\":\\\"future\\\"}]}\",\"event_types\":[]}" ++
        ",{\"resource\":\"pane:p1\",\"entity_type\":\"program_status\",\"content\":\"not json\"," ++
        "\"event_types\":[]}" ++
        ",{\"resource\":\"pane:p1\",\"entity_type\":\"program_status\",\"event_types\":[]}";

    const good = ",{\"resource\":\"pane:p2\",\"entity_type\":\"program_status\"," ++
        "\"content\":\"{\\\"pane\\\":\\\"p2\\\",\\\"records\\\":[{\\\"id\\\":\\\"x\\\"," ++
        "\\\"state\\\":\\\"working\\\"}]}\",\"event_types\":[]}" ++
        ",{\"resource\":\"pane:p0\",\"entity_type\":\"pane\"," ++
        "\"content\":\"{\\\"pane\\\":\\\"p0\\\",\\\"session\\\":\\\"s0\\\"}\"," ++
        "\"event_types\":[]}";

    const panes = ",{\"resource\":\"pane:p1\",\"entity_type\":\"pane\"," ++
        "\"content\":\"{\\\"pane\\\":\\\"p1\\\",\\\"session\\\":\\\"s0\\\"}\"," ++
        "\"event_types\":[]}" ++
        ",{\"resource\":\"pane:p2\",\"entity_type\":\"pane\"," ++
        "\"content\":\"{\\\"pane\\\":\\\"p2\\\",\\\"session\\\":\\\"s0\\\"}\"," ++
        "\"event_types\":[]}";

    // A bad pane, a bad status and a bad workspace entity, each followed by a good one.
    const more = ",{\"entity_type\":\"pane\",\"content\":\"{\\\"pane\\\":\\\"p7\\\"," ++
        "\\\"attention\\\":{\\\"level\\\":\\\"bogus\\\"}}\"}" ++
        ",{\"entity_type\":\"pane\",\"content\":\"{\\\"pane\\\":\\\"p3\\\"," ++
        "\\\"session\\\":\\\"s0\\\"}\"}" ++
        ",{\"entity_type\":\"status\",\"content\":\"{\\\"id\\\":\\\"bad\\\"}\"}" ++
        ",{\"entity_type\":\"status\"}" ++
        ",{\"entity_type\":\"status\",\"content\":\"{\\\"id\\\":\\\"ok\\\"," ++
        "\\\"text\\\":\\\"fine\\\"}\"}" ++
        ",{\"entity_type\":\"workspace\",\"content\":\"nope\"}";

    try app.control(topology[0 .. topology.len - 4] ++ panes ++ bad ++ more ++ good ++ "]}}}");
    try app.control(events.checkpoint);
    try expectEqualStrings("○", markOf(&app, "p1"));
    try expect(app.shared.pane("p2").?.program == .working);
    try expect(app.shared.pane("p0") != null);
    try expect(app.shared.pane("p7") == null);
    try expect(app.shared.pane("p3") != null);
    try expectEqual(@as(usize, 1), app.shared.segments.items.len);
    try expectEqualStrings("ok", app.shared.segments.items[0].id);
}

test "a picker is on bg_pane with a signal edge; its selected row is on bg_bar with a signal mark" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try app.control(
        events.workspaceCreated(.{ .workspace = "w2", .number = 3, .nodes = events.lone("p9") }),
    );
    try app.run(.{ .local = .workspace_picker });
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const t = app.chrome.theme;
    const corner = find(&surface, "╭", 0).?;
    try expectEqual(app.chrome.signal(), corner.style.fg);
    try expectEqual(term.Color{ .rgb = t.roles.pane().rgb }, corner.style.bg);
    const mark = find(&surface, "▌", 0).?;
    try expectEqual(app.chrome.signal(), mark.style.fg);
    try expectEqual(term.Color{ .rgb = t.roles.bg_bar.rgb }, mark.style.bg);
}

/// The foreground of each cell `a` to `p` in pane `pv`, which a program
/// wrote in ANSI 0 to 15 (`SGR 30-37`, `90-97`).
fn ansiCells(surface: *const term.Surface, pv: *const app_mod.PaneView) ![16]term.Color {
    var out: [16]term.Color = undefined;
    var found: u16 = 0;
    const r = pv.rect;
    for (r.y..r.y + r.height) |y| for (r.x..r.x + r.width) |x| {
        const cell = surface.get(@intCast(x), @intCast(y)) orelse continue;
        if (cell.text.len == 1 and cell.text[0] >= 'a' and cell.text[0] <= 'p') {
            out[cell.text[0] - 'a'] = cell.style.fg;
            found += 1;
        }
    };
    try expectEqual(@as(u16, 16), found);
    return out;
}

test "a truecolor screen paints ANSI 0 to 15 from the theme; a 16-colour one leaves the indices" {
    for ([_]chrome_theme.Name{ .trve, .bone }) |name| {
        for ([_]term.theme.Mode{ .truecolor, .ansi16 }) |mode| {
            var app = try themedApp(name, mode);
            defer app.deinit();
            const p = app.pane("p0").?;
            try goLive(p, p.rect.width, p.rect.height);
            try p.stream.vt.?.feed(
                "\x1b[30ma\x1b[31mb\x1b[32mc\x1b[33md\x1b[34me\x1b[35mf\x1b[36mg\x1b[37mh" ++
                    "\x1b[90mi\x1b[91mj\x1b[92mk\x1b[93ml\x1b[94mm\x1b[95mn\x1b[96mo\x1b[97mp" ++
                    "\x1b[0m",
            );
            app.dirty = true;
            var devnull: std.Io.Writer.Allocating = .init(a);
            defer devnull.deinit();
            var surface = try draw(&app);
            defer surface.deinit(&devnull.writer);
            const painted = try ansiCells(&surface, p);
            const ansi = chrome_theme.resolve(name).ansi;
            for (painted, 0..) |fg, i| try expectEqual(
                if (mode == .truecolor)
                    term.Color{ .rgb = ansi[i] }
                else
                    term.Color{ .index = @intCast(i) },
                fg,
            );
        }
    }
}

test "a truecolor screen reports the theme's colours to its panes; any other the host's, or none" {
    var app = try themedApp(.bone, .truecolor);
    defer app.deinit();
    const painted = chrome_theme.paneColors(chrome_theme.resolve(.bone));
    try expect(app.panes.items.len > 0);
    for (app.panes.items) |p| try expectEqual(painted, p.stream.colors.?);
    var plain = try themedApp(.bone, .ansi16);
    defer plain.deinit();
    for (plain.panes.items) |p| try expectEqual(@as(?pane_stream.Colors, null), p.stream.colors);
    const host: pane_stream.Colors = .{ .fg = .{ 9, 9, 9 }, .bg = .{ 1, 2, 3 } };
    try plain.setHostColors(host, .ansi16);
    for (plain.panes.items) |p| try expectEqual(host, p.stream.colors.?);
    // A 256-colour screen paints the palette entries nearest to the theme,
    // and keeps the host's cursor and ANSI 16.
    try plain.setHostColors(host, .ansi256);
    const entries = chrome_theme.paneColors256(chrome_theme.resolve(.bone), host);
    for (plain.panes.items) |p| try expectEqual(entries, p.stream.colors.?);
    // The host says it shows 24-bit colour: the screen paints the theme.
    try plain.setHostColors(host, .truecolor);
    for (plain.panes.items) |p| try expectEqual(painted, p.stream.colors.?);
}

test "a scheme report asks the host for its colours again, unless the screen paints them" {
    var plain = try themedApp(.trve, .ansi256);
    defer plain.deinit();
    try expectEqual(@as(usize, 9), try plain.feedInput("\x1b[?997;2n"));
    try expect(plain.reprobe_host);
    try expectEqual(@as(?chrome_theme.Scheme, .light), plain.host_scheme);
    var rich = try themedApp(.trve, .truecolor);
    defer rich.deinit();
    _ = try rich.feedInput("\x1b[?997;2n");
    try expect(!rich.reprobe_host);
}

test "on a 16-colour terminal the surface keeps the terminal's ground and no cell is RGB" {
    for ([_]chrome_theme.Name{ .trve, .bone }) |name| {
        var app = try themedApp(name, .ansi16);
        defer app.deinit();
        var devnull: std.Io.Writer.Allocating = .init(a);
        defer devnull.deinit();
        var surface = try draw(&app);
        defer surface.deinit(&devnull.writer);
        try expectEqual(term.Color.default, surface.defaults.fg);
        try expectEqual(term.Color.default, surface.defaults.bg);
        for (0..surface.height) |y| for (0..surface.width) |x| {
            const style = surface.get(@intCast(x), @intCast(y)).?.style;
            try expect(style.fg != .rgb and style.bg != .rgb);
        };
    }
}

test "a pane's corner label ends at its last column, measured in cells" {
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try term.Surface.init(a, 30, 3);
    defer surface.deinit(&devnull.writer);
    const Rect = @import("../core/root.zig").geometry.Rect;
    const rect: Rect = .{ .x = 5, .y = 1, .width = 20, .height = 2 };
    const style: term.Style = .{ .bold = true };
    // " ✕ exited 3 " is 12 cells but 14 bytes.
    try app_mod.cornerLabel(&surface, rect, " ✕ exited 3 ", style);
    try std.testing.expectEqualStrings(" ", surface.get(24, 1).?.text);
    try expect(surface.get(24, 1).?.style.bold and !surface.get(25, 1).?.style.bold);
    try std.testing.expectEqualStrings("✕", surface.get(24 - 10, 1).?.text);
    try expect(!surface.get(24 - 12, 1).?.style.bold);
    // A label wider than the pane is cut at its first column.
    try app_mod.cornerLabel(
        &surface,
        .{ .x = 0, .y = 0, .width = 4, .height = 1 },
        " ✕ exited 3 ",
        style,
    );
    try expect(!surface.get(4, 0).?.style.bold);
}

fn rowString(surface: *const term.Surface, y: u16) ![]u8 {
    return term.widgets.testing.rowText(a, surface, y);
}

test "a split workspace has framed panes, laid out inside the frames" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    // Row 0 is the status line, row 1 the frames' top lines, the panes start on row 2 and
    // end above the bottom lines.
    try expectEqual(@as(u16, 2), app.pane("p0").?.rect.y);
    try expectEqual(@as(u16, 7), app.pane("p0").?.rect.height);
    const title_row = try rowString(&surface, 1);
    defer a.free(title_row);
    // No pane IDs: each untitled pane shows its mark.
    // p0 is focused: its title line is heavy; p1's is light.
    try expect(std.mem.startsWith(u8, title_row, "┏━ ○ ━"));
    // The junction is heavy, with an arm into p1's light line.
    try expect(std.mem.indexOf(u8, title_row, "┳") != null);
    try expect(std.mem.indexOf(u8, title_row, "┳─ ○ ─") != null);
    // The frames have bottom and outer side lines.
    try std.testing.expect(find(&surface, "┗", 0) != null and find(&surface, "┘", 0) != null);
}

test "a lone pane has its border with its mark, its workspace is marked in the top line; zoom keeps the title row" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try app.run(.{ .local = .workspace_next });
    try expectEqualStrings("w1", app.active.?);
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p2\"," ++
            "\"level\":\"warn\",\"reason\":\"\",\"revision\":1}}}",
    );

    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    {
        var surface = try draw(&app);
        defer surface.deinit(&devnull.writer);
        // The pane is below its border.
        try expectEqual(@as(u16, 2), app.pane("p2").?.rect.y);
        try expectEqual(@as(u16, 7), app.pane("p2").?.rect.height);
        const status = try rowString(&surface, 0);
        defer a.free(status);
        try expect(std.mem.indexOf(u8, status, "1  2 ▲") != null);
        try expect(std.mem.indexOf(u8, status, " p2 ") != null);
        const border = try rowString(&surface, 1);
        defer a.free(border);
        try expect(std.mem.startsWith(u8, border, "┏━ ▲ ━") or std.mem.startsWith(u8, border, "┌─ ▲ ─"));
    }

    // Back in the split workspace, zoom keeps the title row and its other panes' titles are hidden.
    try app.run(.{ .local = .workspace_next });
    try app.run(.{ .local = .zoom });
    try expect(app.zoomed() != null);
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    try expectEqual(@as(u16, 2), app.pane("p0").?.rect.y);
    const title_row = try rowString(&surface, 1);
    defer a.free(title_row);
    try expect(std.mem.startsWith(u8, title_row, "┏━ ○ ━"));
    try expect(std.mem.count(u8, title_row, "○") == 1);
}

test "zoom draws the framed pane over the whole tiled area with a chip, and unzoom lays the tiles out again" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const before0 = app.pane("p0").?.rect;
    const before1 = app.pane("p1").?.rect;
    const area = app.tiledArea();
    try expect(before0.width < area.width or before0.height < area.height);

    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    try app.run(.{ .local = .zoom });
    const z = app.zoomed().?;
    try expect(std.meta.eql(area, z.rect));
    try expect(app.pane(if (z == app.pane("p0").?) "p1" else "p0").?.rect.width == 0);
    {
        var surface = try draw(&app);
        defer surface.deinit(&devnull.writer);
        // The frame is the area's edge: its top row holds the title and the chip at the right,
        // its bottom row is the lower border, and the sides sit beside the viewport.
        const top = try rowString(&surface, area.y - 1);
        defer a.free(top);
        try expect(std.mem.indexOf(u8, top, " ⤢ zoomed ") != null);
        try expect(std.mem.indexOf(u8, top, "┓") != null);
        const bottom = try rowString(&surface, area.y + area.height);
        defer a.free(bottom);
        try expect(std.mem.indexOf(u8, bottom, "┗") != null);
        const chip = find(&surface, "⤢", area.y - 1).?;
        try expectEqual(styles.signalFill(app.chrome), chip.style);
    }

    try app.run(.{ .local = .zoom });
    try expect(app.zoomed() == null);
    try expect(std.meta.eql(before0, app.pane("p0").?.rect));
    try expect(std.meta.eql(before1, app.pane("p1").?.rect));
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const top = try rowString(&surface, area.y - 1);
    defer a.free(top);
    try expect(std.mem.indexOf(u8, top, "⤢ zoomed") == null);
}

test "16-colour mode draws the same lines, and the minimum pane sizes hold on a tiny terminal" {
    var app = try themedApp(.trve, .ansi16);
    defer app.deinit();
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const c = app.chrome;
    try expectEqual(onBg(c, c.focusedBorder()), find(&surface, "┃", 1).?.style);
    try expectEqual(c.inactiveBorder(), find(&surface, "─", 1).?.style);
    // A 5-wide, 4-high terminal: the status line, the frames' two lines and one row, and one
    // column for each pane with the three frame lines.
    try app.resize(5, 4);
    try expectEqual(@as(u16, 1), app.pane("p0").?.rect.width);
    try expectEqual(@as(u16, 1), app.pane("p1").?.rect.width);
    try expect(app.pane("p0").?.rect.height >= 1);
    var tiny = try draw(&app);
    defer tiny.deinit(&devnull.writer);
}

fn goLive(p: *app_mod.PaneView, cols: u16, rows: u16) !void {
    p.stream.vt = try @import("vt").Vt.init(a, .{ .cols = cols, .rows = rows });
    p.stream.phase = .live;
    p.stream.writer = true;
}

test "a lone pane's changed title reaches its border on the next render" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try app.run(.{ .local = .workspace_next });
    const p = app.pane("p2").?;
    try goLive(p, 60, 9);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var surface = try term.Surface.init(a, app.cols, app.rows);
    defer surface.deinit(&out.writer);
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.title_changed\",\"data\":{\"pane\":\"p2\"," ++
            "\"title\":\"first\"}}}",
    );
    try p.stream.vt.?.feed("\x1b]2;first\x07");
    try app.render(&surface);
    {
        const border = try rowString(&surface, 1);
        defer a.free(border);
        try expect(std.mem.indexOf(u8, border, " first ") != null);
    }
    try p.stream.vt.?.feed("\x1b]2;second\x07");
    p.damaged = true;
    app.pane_damage = true;
    try app.render(&surface);
    const border = try rowString(&surface, 1);
    defer a.free(border);
    try expect(std.mem.indexOf(u8, border, " second ") != null);
    try expect(std.mem.indexOf(u8, border, "first") == null);
}

test "a long lone-pane title is cut in its border and stays off the top line" {
    var app = try harness.leaderApp(a, .{ .session = "s0" }, .{ .cols = 50, .rows = 10 }, .{});
    defer app.deinit();
    app.fixed_clock = "12:34";
    try app.control(topology);
    try app.control(events.checkpoint);
    try app.run(.{ .local = .workspace_next });
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p2\"," ++
            "\"level\":\"warn\",\"reason\":\"\",\"revision\":1}}}",
    );
    const p = app.pane("p2").?;
    try goLive(p, 50, 9);
    try p.stream.vt.?.feed(
        "\x1b]2;a very long title that would push everything else off the bar\x07",
    );
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const status = try rowString(&surface, 0);
    defer a.free(status);
    try expect(std.mem.indexOf(u8, status, "2 ▲") != null);
    try expect(std.mem.indexOf(u8, status, "12:34") != null);
    try expect(std.mem.indexOf(u8, status, "would push") == null);
    const border = try rowString(&surface, 1);
    defer a.free(border);
    try expect(std.mem.indexOf(u8, border, "…") != null);
}

test "a float in a split workspace stays on the damage-only render" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p9\"," ++
            "\"session\":\"s0\",\"workspace\":\"w0\",\"layer\":\"float\"," ++
            "\"float\":{\"width\":\"20\",\"height\":\"4\",\"anchor\":\"center\"," ++
            "\"border\":\"single\",\"x\":0,\"y\":0,\"min_cols\":1,\"min_rows\":1,\"z\":1}}}}",
    );

    try expect(app.overlay("p9") != null);
    try goLive(app.pane("p0").?, 29, 8);
    try goLive(app.pane("p1").?, 30, 8);
    const float = app.pane("p9").?;
    try goLive(float, 18, 2);
    // The float has a pane block, so its title is set before the
    // first render; a new one redraws the bar.
    try float.stream.vt.?.feed("\x1b]2;float title\x07");

    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var surface = try term.Surface.init(a, app.cols, app.rows);
    defer surface.deinit(&out.writer);
    try app.render(&surface);
    // A float's border shows its title too.
    try expect(app.pane("p0").?.has_title_line and float.has_title_line);
    // The float's own output is patched in place, not a full redraw.
    try float.stream.vt.?.feed("hi");
    float.damaged = true;
    app.pane_damage = true;
    surface.damage = null;
    try app.render(&surface);
    const d = surface.damage.?;
    try expect(@as(u32, d.width) * d.height < @as(u32, app.cols) * app.rows);
    // A tiled pane's new title is on the border, which only a full render draws.
    try app.pane("p0").?.stream.vt.?.feed("\x1b]2;changed\x07");
    app.pane("p0").?.damaged = true;
    app.pane_damage = true;
    surface.damage = null;
    try app.render(&surface);
    const row = try rowString(&surface, 1);
    defer a.free(row);
    try expect(std.mem.indexOf(u8, row, "━ ○ changed") != null);
}

test "a rows split keeps one row for each pane inside its frame, and tiny terminals do not fail" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try app.control(
        events.workspaceCreated(.{
            .workspace = "w2",
            .number = 3,
            .nodes = events.split("rows", "p7", "p8"),
        }),
    );
    try app.run(.{ .local = .workspace_next });
    try app.run(.{ .local = .workspace_next });
    try expectEqualStrings("w2", app.active.?);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    // Status line, p7's top line, a pane row, the shared line, a pane row, p8's bottom line.
    try app.resize(10, 6);
    try expectEqual(@as(u16, 1), app.pane("p7").?.rect.height);
    try expectEqual(@as(u16, 1), app.pane("p8").?.rect.height);
    // One to three rows: the lines never draw outside the workspace and never fail.
    for ([_]u16{ 1, 2, 3, 4 }) |rows| {
        try app.resize(10, rows);
        var surface = try draw(&app);
        surface.deinit(&devnull.writer);
    }
}

test "a wide-character title is cut by cells, and a lone-cell pane shows a line" {
    const border = @import("pane_border.zig");
    var buf: [32]u8 = undefined;
    try expectEqualStrings("ab", border.clean(&buf, "a\xc2\x85b\xc2\xa0"));
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    for (0..5) |w| {
        var s = try term.Surface.init(a, 12, 4);
        defer s.deinit(&out.writer);
        const lines = [_]border.Line{
            .{
                .rect = .{ .x = 1, .y = 1, .width = @intCast(w), .height = 1 },
                .title = "日本語のタイトル",
                .tag = "grp",
                .mark = if (w % 2 == 0) .{ .glyph = "▲", .style = .{} } else null,
            },
        };
        try border.draw(
            &s,
            .{
                .lines = &lines,
                .styles = .{
                    .rule = .{},
                    .needs = .{},
                    .focus = .{},
                    .title = .{},
                    .title_focus = .{},
                    .detail = .{},
                    .tag = .{},
                },
            },
        );
        // A one-column pane with no state shows its line cell, not the title.
        if (w == 1) try expectEqualStrings("─", s.get(1, 0).?.text);
    }

    var s = try term.Surface.init(a, 14, 3);
    defer s.deinit(&out.writer);
    const lines = [_]border.Line{
        .{
            .rect = .{ .x = 1, .y = 1, .width = 12, .height = 1 },
            .title = "日本語のタイトル",
            .mark = .{ .glyph = "○", .style = .{} },
        },
    };

    try border.draw(
        &s,
        .{
            .lines = &lines,
            .styles = .{
                .rule = .{},
                .needs = .{},
                .focus = .{},
                .title = .{},
                .title_focus = .{},
                .detail = .{},
                .tag = .{},
            },
        },
    );

    // "─ ○ " then the title: two wide characters and the ellipsis, before "─ ".
    try expectEqualStrings("日", s.get(5, 0).?.text);
    try expectEqualStrings("本", s.get(7, 0).?.text);
    try expectEqualStrings("…", s.get(9, 0).?.text);
}

fn scrolledPane(app: *App, id: []const u8) !struct {
    pv: *app_mod.PaneView,
    first: u64,
    second: u64,
    vt: term.Vt,
} {
    const pv = app.pane(id).?;
    pv.stream.vt = try term.Vt.init(a, .{ .cols = 20, .rows = 6 });
    pv.stream.phase = .live;
    const vt = pv.stream.vt.?;
    for (0..2) |_| try vt.feed(
        "\x1b]133;A\x07$ \x1b]133;B\x07cmd\r\n\x1b]133;C\x07out1\r\nout2\r\n\x1b]133;D;0\x07",
    );
    for (0..10) |_| try vt.feed("tail\r\n");
    const e = vt.rows().epoch;
    const first = vt.rows().oldest;
    try expectEqual(term.Vt.RowPrompt.start, try vt.rowPrompt(e, first));
    const second = (try vt.nextPromptRow(e, first)).?;
    pv.scroll = first;
    pv.scroll_epoch = e;
    app.dirty = true;
    return .{ .pv = pv, .first = first, .second = second, .vt = vt };
}

test "the held block is on grave; the mark of a pane at the left edge is on its frame line" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    {
        var s = try draw(&app);
        defer s.deinit(&out.writer);
        for (0..s.height) |y| for (0..s.width) |x| try expect(
            !std.mem.eql(u8, s.get(@intCast(x), @intCast(y)).?.text, "▌"),
        );
    }

    const sc = try scrolledPane(&app, "p0");
    var s = try draw(&app);
    defer s.deinit(&out.writer);
    const grave = term.Color{ .rgb = app.chrome.theme.roles.bg_bar.rgb };
    const r = sc.pv.rect;
    try expectEqual(@as(u16, 1), r.x);
    const block_rows: u16 = @intCast(@min(sc.second - sc.first, r.height));
    try expect(block_rows >= 2);
    for (0..r.height) |y| {
        const cell = s.get(r.x + 1, r.y + @as(u16, @intCast(y))).?;
        if (y < block_rows)
            try expectEqual(grave, cell.style.bg)
        else
            try expect(!std.meta.eql(grave, cell.style.bg));
    }

    // The first column still holds the program's `$`, and the prompt row's mark sits on the
    // frame line left of it, not over the program's cells.
    try std.testing.expectEqualStrings("$", s.get(r.x, r.y).?.text);
    try std.testing.expectEqualStrings("▌", s.get(r.x - 1, r.y).?.text);
}

test "beside a separator the signal marks the prompt row only" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const sc = try scrolledPane(&app, "p1");
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var s = try draw(&app);
    defer s.deinit(&out.writer);
    const r = sc.pv.rect;
    try expect(r.x > 0);
    const signal = term.Color{ .rgb = app.chrome.theme.hues.orange.rgb };
    const grave = term.Color{ .rgb = app.chrome.theme.roles.bg_bar.rgb };
    for (0..r.height) |y| {
        const edge = s.get(r.x - 1, r.y + @as(u16, @intCast(y))).?;
        const cell = s.get(r.x, r.y + @as(u16, @intCast(y))).?;
        if (y == 0) {
            try std.testing.expectEqualStrings("▌", edge.text);
            try expectEqual(signal, edge.style.fg);
            try expectEqual(grave, edge.style.bg);
            try std.testing.expectEqualStrings("$", cell.text);
        } else {
            try expect(!std.mem.eql(u8, edge.text, "▌"));
        }
    }
}

test "the signal shows beside the focused pane's heavy separator" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const sc = try scrolledPane(&app, "p1");
    if (app.focus) |f| a.free(f);
    app.focus = try a.dupe(u8, "p1");
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    const r = sc.pv.rect;
    {
        // Unscrolled, the separator beside the focused pane is heavy.
        sc.pv.scroll = null;
        var s = try draw(&app);
        defer s.deinit(&out.writer);
        try std.testing.expectEqualStrings("┃", s.get(r.x - 1, r.y + 1).?.text);
    }
    sc.pv.scroll = sc.first;
    app.dirty = true;
    var s = try draw(&app);
    defer s.deinit(&out.writer);
    try std.testing.expectEqualStrings("▌", s.get(r.x - 1, r.y).?.text);
    try expectEqual(
        term.Color{ .rgb = app.chrome.theme.hues.orange.rgb },
        s.get(r.x - 1, r.y).?.style.fg,
    );
    try std.testing.expectEqualStrings("┃", s.get(r.x - 1, r.y + 1).?.text);
}

test "the signal replaces a junction on the separator" {
    // p0 above p2 on the left, p1 on the right: the left split meets the
    // separator beside p1 on one of p1's rows.
    const three = "{\"id\":2,\"item\":{\"type\":\"state.snapshot\"," ++
        "\"data\":{\"entities\":[{\"resource\":\"workspace:w0\",\"entity_type\":\"workspace\"," ++
        "\"content\":\"{\\\"workspace\\\":\\\"w0\\\",\\\"session\\\":\\\"s0\\\"," ++
        "\\\"name\\\":\\\"\\\",\\\"number\\\":1,\\\"revision\\\":1," ++
        "\\\"nodes\\\":[{\\\"kind\\\":\\\"split\\\",\\\"axis\\\":\\\"cols\\\",\\\"first\\\":1," ++
        "\\\"second\\\":4},{\\\"kind\\\":\\\"split\\\",\\\"axis\\\":\\\"rows\\\"," ++
        "\\\"first\\\":2,\\\"second\\\":3},{\\\"kind\\\":\\\"pane\\\",\\\"pane\\\":\\\"p0\\\"}," ++
        "{\\\"kind\\\":\\\"pane\\\",\\\"pane\\\":\\\"p2\\\"},{\\\"kind\\\":\\\"pane\\\"," ++
        "\\\"pane\\\":\\\"p1\\\"}]}\",\"event_types\":[]}]}}}";

    var app = try harness.leaderApp(a, .{ .session = "s0" }, .{ .cols = 60, .rows = 14 }, .{});
    defer app.deinit();
    app.chrome = chrome_theme.chrome(.trve, .truecolor);
    try app.control(three);
    try app.control(events.checkpoint);
    const pv = app.pane("p1").?;
    const r = pv.rect;
    try expect(r.x > 0);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    // Find the junction row beside p1.
    app.dirty = true;
    const junction: u16 = blk: {
        var s = try draw(&app);
        defer s.deinit(&out.writer);
        for (0..r.height) |y| {
            const t = s.get(r.x - 1, r.y + @as(u16, @intCast(y))).?.text;
            if (!std.mem.eql(u8, t, "│") and !std.mem.eql(u8, t, "┃")) break :blk @intCast(y);
        }
        return error.TestUnexpectedResult;
    };

    try expect(junction > 0);
    pv.stream.vt = try term.Vt.init(a, .{ .cols = r.width, .rows = r.height });
    pv.stream.phase = .live;
    const vt = pv.stream.vt.?;
    // One command whose prompt runs over continuation lines (OSC 133 A
    // `k=c`) down past the junction row, then more history.
    try vt.feed("\x1b]133;A\x07$ \\\r\n");

    for (0..junction) |_| try vt.feed("\x1b]133;A;k=c\x07> \\\r\n");
    try vt.feed("\x1b]133;A;k=c\x07> \x1b]133;B\x07cmd\r\n\x1b]133;C\x07out\r\n\x1b]133;D;0\x07");
    for (0..2 * r.height) |_| try vt.feed("tail\r\n");
    const e = vt.rows().epoch;
    const start = vt.rows().oldest;
    try expectEqual(term.Vt.RowPrompt.start, try vt.rowPrompt(e, start));
    try expectEqual(term.Vt.RowPrompt.continuation, try vt.rowPrompt(e, start + junction));
    pv.scroll = start;
    pv.scroll_epoch = e;
    app.dirty = true;
    var s = try draw(&app);
    defer s.deinit(&out.writer);
    try std.testing.expectEqualStrings("▌", s.get(r.x - 1, r.y + junction).?.text);
    // The output row below the prompt keeps its separator.
    try expect(!std.mem.eql(u8, s.get(r.x - 1, r.y + junction + 2).?.text, "▌"));
}

test "a stale epoch draws no block; a top that is not a start row holds the block above" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const sc = try scrolledPane(&app, "p1");
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    const grave = term.Color{ .rgb = app.chrome.theme.roles.bg_bar.rgb };
    // Top one row below the start: still in the block.
    sc.pv.scroll = sc.first + 1;
    {
        var s = try draw(&app);
        defer s.deinit(&out.writer);
        try expectEqual(grave, s.get(sc.pv.rect.x + 1, sc.pv.rect.y).?.style.bg);
        try expect(!std.mem.eql(u8, s.get(sc.pv.rect.x - 1, sc.pv.rect.y).?.text, "▌"));
    }
    // A reset starts a new epoch: the old scroll row is void.
    try sc.vt.feed("\x1bc");
    var s = try draw(&app);
    defer s.deinit(&out.writer);
    try expect(sc.pv.scroll == null);
    for (0..s.height) |y| for (0..s.width) |x| try expect(
        !std.mem.eql(u8, s.get(@intCast(x), @intCast(y)).?.text, "▌"),
    );
}

test "the held block is searched again when a cropped active row is rewritten" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const pv = app.pane("p1").?;
    const r = pv.rect;
    // A terminal taller than the pane, so the live view is cropped.
    pv.stream.vt = try term.Vt.init(a, .{ .cols = r.width, .rows = r.height + 6 });
    pv.stream.phase = .live;
    const vt = pv.stream.vt.?;
    try vt.feed("\x1b]133;A\x07$ \x1b]133;B\x07cmd\r\n\x1b]133;C\x07");
    for (0..r.height + 4) |_| try vt.feed("out\r\n");
    const e = vt.rows().epoch;
    const start = vt.rows().active;
    try expectEqual(term.Vt.RowPrompt.start, try vt.rowPrompt(e, start));
    try expect(pv.topRow() > start);
    pv.scroll = start;
    pv.scroll_epoch = e;
    app.dirty = true;
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    const grave = term.Color{ .rgb = app.chrome.theme.roles.bg_bar.rgb };
    {
        var s = try draw(&app);
        defer s.deinit(&out.writer);
        try expectEqual(grave, s.get(r.x + 1, r.y).?.style.bg);
    }

    // The program repaints the screen in place: the row is no prompt now.
    try vt.feed("\x1b[H\x1b[2J");
    for (0..r.height + 5) |_| try vt.feed("new\r\n");
    try expectEqual(e, vt.rows().epoch);
    try expect(try vt.rowPrompt(e, start) != .start);
    try expect(try vt.prevPromptRow(e, start) == null);
    app.dirty = true;
    var s = try draw(&app);
    defer s.deinit(&out.writer);
    for (0..r.height) |y| try expect(
        !std.meta.eql(grave, s.get(r.x + 1, r.y + @as(u16, @intCast(y))).?.style.bg),
    );
}

test "trimming history keeps the held block's cached start" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    const pv = app.pane("p1").?;
    // A wide terminal keeps libghostty's pages short, so history is trimmed
    // a page at a time well before the block's start goes.
    pv.stream.vt = try term.Vt.init(a, .{ .cols = 500, .rows = 6, .scrollback_lines = 100 });

    pv.stream.phase = .live;
    const vt = pv.stream.vt.?;
    while (vt.rows().oldest == 0) try vt.feed("old\r\n");
    const page = vt.rows().oldest;
    // The prompt goes on the second page, which the next trim keeps.
    while (vt.rows().active + vt.cursor().y < 2 * page + 2) try vt.feed("old\r\n");
    try expectEqual(page, vt.rows().oldest);
    try vt.feed("\x1b]133;A\x07$ \x1b]133;B\x07cmd\r\n\x1b]133;C\x07");
    for (0..8) |_| try vt.feed("out\r\n");
    const e = vt.rows().epoch;
    const start = (try vt.prevPromptRow(e, vt.rows().active)).?;
    try expect(start >= 2 * page);
    pv.scroll = start + 2;
    pv.scroll_epoch = e;
    app.dirty = true;
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    {
        var s = try draw(&app);
        defer s.deinit(&out.writer);
    }

    const searched = pv.block_cache.?;
    try expectEqual(@as(?u64, start), searched.first);
    // Output trims history from the top, short of the block's start.
    const before = vt.rows().oldest;
    while (vt.rows().oldest == before) try vt.feed("more\r\n");
    try expect(vt.rows().oldest <= start and start + 2 < vt.rows().active);
    app.dirty = true;
    {
        var s = try draw(&app);
        defer s.deinit(&out.writer);
        try expectEqual(
            term.Color{ .rgb = app.chrome.theme.roles.bg_bar.rgb },
            s.get(pv.rect.x + 1, pv.rect.y).?.style.bg,
        );
    }

    // Not searched again: the entry still holds the oldest row of its search.
    try expectEqual(searched, pv.block_cache.?);
}

fn setPane(app: *App, json: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, a, json, .{});
    defer parsed.deinit();
    try app.shared.paneEntity(parsed.value);
}

fn titleRow(app: *App) ![]u8 {
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(app);
    defer surface.deinit(&devnull.writer);
    return rowString(&surface, 1);
}

test "the right label is the note tag, else the OSC 7 cwd; the detail is the group tag" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    app.home = "/home/u";
    app.local_host = "box";
    try goLive(app.pane("p0").?, 29, 8);
    try goLive(app.pane("p1").?, 30, 8);
    const vt = app.pane("p0").?.stream.vt.?;
    {
        const row = try titleRow(&app);
        defer a.free(row);
        try expect(
            std.mem.indexOf(u8, row, "/srv") == null and std.mem.indexOf(u8, row, "~") == null,
        );
    }

    try vt.feed("\x1b]7;file://other/srv/a%20b\x1b\\");
    app.pane("p0").?.damaged = true;
    app.pane_damage = true;
    {
        const row = try titleRow(&app);
        defer a.free(row);
        try expect(std.mem.indexOf(u8, row, "/srv/a b") != null);
    }

    // A local host and a path under $HOME is shortened with ~.
    try vt.feed("\x1b]7;file://box/home/u/src\x1b\\");
    {
        const row = try titleRow(&app);
        defer a.free(row);
        try expect(std.mem.indexOf(u8, row, "~/src") != null);
    }

    try vt.feed("\x1b]7;file:///home/user/src\x1b\\");
    {
        const row = try titleRow(&app);
        defer a.free(row);
        try expect(std.mem.indexOf(u8, row, "/home/user/src") != null);
    }

    // The group tag is at the right, next to a short cwd; a note tag wins over it.
    try vt.feed("\x1b]7;file:///t\x1b\\");
    try setPane(
        &app,
        "{\"pane\":\"p0\",\"session\":\"s0\",\"tags\":[{\"key\":\"group\"," ++
            "\"value\":\"thread-7\"}]}",
    );

    {
        const row = try titleRow(&app);
        defer a.free(row);
        try expect(std.mem.indexOf(u8, row, " /t ━") != null);
        try expect(std.mem.indexOf(u8, row, "○ thread-7 ") != null);
    }

    try setPane(
        &app,
        "{\"pane\":\"p0\",\"session\":\"s0\",\"tags\":[{\"key\":\"group\"," ++
            "\"value\":\"thread-7\"},{\"key\":\"note\",\"value\":\"B4\"}]}",
    );

    {
        const row = try titleRow(&app);
        defer a.free(row);
        try expect(std.mem.indexOf(u8, row, " B4 ━") != null);
        try expect(std.mem.indexOf(u8, row, " /t ") == null);
        try expect(std.mem.indexOf(u8, row, "○ thread-7 ") != null);
    }
}

test "copy mode puts its position at the right of the pane's top border" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try app.run(.{ .local = .workspace_next });
    const p = app.pane("p2").?;
    try goLive(p, 60, 9);
    for (0..3) |_| try p.stream.vt.?.feed("x\r\n");
    // Copy mode draws the key line over the bottom row; the pane keeps its size
    // and the frame's lower line covers its last row, which copy mode does not visit.
    try expect(app.keyLineRow() == null);
    const rect = p.rect;
    try app.run(.{ .local = .copy_mode });
    try expect(app.keyLineRow() != null);
    try expectEqual(rect, p.rect);
    const row = try titleRow(&app);
    defer a.free(row);
    try expect(std.mem.indexOf(u8, row, " line 4 of 6 · 66% · following on ━") != null);
}

test "a float at the bottom moves above the shown key line; a full-height one folds it" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p9\"," ++
            "\"session\":\"s0\",\"workspace\":\"w0\",\"layer\":\"float\"," ++
            "\"float\":{\"width\":\"20\",\"height\":\"4\",\"anchor\":\"bottom\"," ++
            "\"border\":\"single\",\"x\":0,\"y\":0,\"min_cols\":1,\"min_rows\":1,\"z\":1}}}}",
    );
    try goLive(app.pane("p0").?, 29, 8);
    try goLive(app.pane("p1").?, 30, 8);
    try goLive(app.pane("p9").?, 18, 2);
    const o = app.overlay("p9").?;
    const bottom = o.outer.y + o.outer.height;
    const inner = app.pane("p9").?.rect;
    try app.run(.{ .local = .copy_mode });
    const y = app.keyLineRow().?;
    try expectEqual(y + 1, bottom);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    // Moved up one row, same size.
    try expectEqual(y, o.outer.y + o.outer.height);
    try expectEqual(inner.y - 1, app.pane("p9").?.rect.y);
    try expectEqual(inner.height, app.pane("p9").?.rect.height);
    // As tall as the workspace area: no room above, so the line folds.
    o.geometry.height = .{ .percent = 100 };
    try app.place();
    try expect(app.keyLineRow() == null);
}

test "control and bidi characters never reach the title line" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try goLive(app.pane("p0").?, 29, 8);
    try goLive(app.pane("p1").?, 30, 8);
    try setPane(
        &app,
        "{\"pane\":\"p0\",\"session\":\"s0\",\"argv0\":\"a\\u001bb\\u202ec\\u0085d\"}",
    );
    try app.pane("p0").?.stream.vt.?.feed("\x1b]7;file:///t%1b%5b31m%e2%80%aex\x1b\\");
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const row = try rowString(&surface, 1);
    defer a.free(row);
    try expect(std.mem.indexOf(u8, row, "━ ○ abcd") != null);
    try expect(std.mem.indexOf(u8, row, "/t[31mx") != null);
    for (0..surface.width) |x| for (surface.get(@intCast(x), 1).?.text) |byte| try expect(
        byte >= 0x20 and byte != 0x7f,
    );
    try expect(std.mem.indexOf(u8, row, "\u{202e}") == null);
}

test "one invalid byte or an invisible character does not blank the cwd" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try goLive(app.pane("p0").?, 29, 8);
    try goLive(app.pane("p1").?, 30, 8);
    try app.pane("p0").?.stream.vt.?.feed("\x1b]7;file:///d%e9%ffx%e2%80%8by\x1b\\");
    const row = try titleRow(&app);
    defer a.free(row);
    try expect(std.mem.indexOf(u8, row, "/dxy") != null);
}

fn overlayCreated(buf: []u8, layer: []const u8, anchor: []const u8) ![]const u8 {
    return std.fmt.bufPrint(
        buf,
        "{{\"id\":2,\"item\":{{\"type\":\"pane.created\",\"data\":{{\"pane\":\"p9\"," ++
            "\"session\":\"s0\",\"workspace\":\"w0\",\"layer\":\"{s}\"," ++
            "\"float\":{{\"width\":\"20\",\"height\":\"4\",\"anchor\":\"{s}\"," ++
            "\"border\":\"rounded\",\"x\":0,\"y\":0,\"min_cols\":1,\"min_rows\":1,\"z\":1}}}}}}}}",
        .{ layer, anchor },
    );
}

fn fillTile(app: *App) !void {
    try goLive(app.pane("p0").?, 29, 8);
    try goLive(app.pane("p1").?, 30, 8);
    for ([_][]const u8{ "p0", "p1" }) |id| {
        var row: u16 = 1;
        while (row <= 8) : (row += 1) {
            var buf: [48]u8 = undefined;
            const line = try std.fmt.bufPrint(
                &buf,
                "\x1b[{d};1H{s}",
                .{ row, "xxxxxxxxxxxxxxxxxxxxxxxxxxxxx" },
            );
            try app.pane(id).?.stream.vt.?.feed(line);
        }
    }
}

test "a float keeps a moat of one row and two columns that text behind never crosses" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    var buf: [512]u8 = undefined;
    try app.control(try overlayCreated(&buf, "float", "center"));
    try fillTile(&app);
    try goLive(app.pane("p9").?, 18, 2);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);

    const o = app.overlay("p9").?.outer;
    const c = app.chrome;
    const y = o.y + 1;
    // The frame is drawn; the two columns left of it and the row above are empty.
    try expectEqualStrings("╭", surface.get(o.x, o.y).?.text);
    for ([_]u16{ 1, 2 }) |d| {
        const cell = surface.get(o.x - d, y).?;
        try expect(!std.mem.eql(u8, "x", cell.text));
        try expectEqual(c.color(c.theme.roles.bg), cell.style.bg);
        const right = surface.get(o.x + o.width - 1 + d, y).?;
        try expect(!std.mem.eql(u8, "x", right.text));
    }
    try expect(!std.mem.eql(u8, "x", surface.get(o.x + 2, o.y - 1).?.text));
    try expect(!std.mem.eql(u8, "x", surface.get(o.x + 2, o.y + o.height).?.text));
    // Beyond the moat the text is still there.
    try expectEqualStrings("x", surface.get(o.x - 3, y).?.text);
}

test "an overlay at the screen edge keeps the moat inside the workspace area only" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    var buf: [512]u8 = undefined;
    try app.control(try overlayCreated(&buf, "float", "top_left"));
    try fillTile(&app);
    try goLive(app.pane("p9").?, 18, 2);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const o = app.overlay("p9").?.outer;
    try expectEqual(@as(u16, 0), o.x);
    // The status line above the workspace is not part of the moat.
    try expect(o.y >= 1);
    const status = try rowString(&surface, 0);
    defer a.free(status);
    try expect(std.mem.trim(u8, status, " ").len > 0);
    try expectEqualStrings("╭", surface.get(o.x, o.y).?.text);
}

test "a popup dims what is behind it but not the status line; a float dims nothing" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try fillTile(&app);
    const c = app.chrome;
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();

    var before = try draw(&app);
    defer before.deinit(&devnull.writer);
    const tile_before = before.get(1, 3).?;
    try expectEqualStrings("x", tile_before.text);
    const status_before = before.get(0, 0).?;

    var buf: [512]u8 = undefined;
    try app.control(try overlayCreated(&buf, "float", "bottom_right"));
    try goLive(app.pane("p9").?, 18, 2);
    var with_float = try draw(&app);
    defer with_float.deinit(&devnull.writer);
    try expectEqual(tile_before.style, with_float.get(1, 3).?.style);

    // The same overlay as a popup.
    app.overlay("p9").?.layer = .popup;
    var with_popup = try draw(&app);
    defer with_popup.deinit(&devnull.writer);
    const dimmed = with_popup.get(1, 3).?;
    try expectEqualStrings("x", dimmed.text);
    try expectEqual(c.color(c.theme.roles.faint), dimmed.style.fg);
    try expectEqual(c.color(c.theme.roles.bg), dimmed.style.bg);
    try expectEqual(status_before.style, with_popup.get(0, 0).?.style);
}

test "focused float and popup titles use the signal; an unfocused float title uses fg" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    var buf: [512]u8 = undefined;
    try app.control(try overlayCreated(&buf, "float", "center"));
    try goLive(app.pane("p9").?, 18, 2);
    try app.pane("p9").?.stream.vt.?.feed("\x1b]2;float title\x07");

    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    const c = app.chrome;

    var unfocused = try draw(&app);
    defer unfocused.deinit(&devnull.writer);
    const outer = app.overlay("p9").?.outer;
    // The name follows the state mark: `╭─ ○ name`.
    const title = unfocused.get(outer.x + 5, outer.y).?;
    try expectEqual(c.color(c.theme.roles.fg), title.style.fg);
    try expect(title.style.bold);

    try app.setFocus("p9");
    var focused_float = try draw(&app);
    defer focused_float.deinit(&devnull.writer);
    const focused_title = focused_float.get(outer.x + 5, outer.y).?;
    try expectEqual(c.focusedBorder().fg, focused_title.style.fg);
    try expect(focused_title.style.bold);

    app.overlay("p9").?.layer = .popup;
    var focused_popup = try draw(&app);
    defer focused_popup.deinit(&devnull.writer);
    const popup_title = focused_popup.get(outer.x + 3, outer.y).?;
    try expectEqual(c.focusedBorder().fg, popup_title.style.fg);
    try expect(popup_title.style.bold);
}

/// A left drawer p8 shown in s0, drawn live.
fn openDrawer(app: *App) !void {
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p8\"," ++
            "\"session\":\"s0\",\"layer\":\"drawer\",\"drawer\":{\"slot\":\"left\"," ++
            "\"session\":\"s0\"},\"float\":{\"width\":\"24\",\"height\":\"100%\"," ++
            "\"anchor\":\"left\",\"border\":\"single\",\"x\":0,\"y\":0," ++
            "\"min_cols\":1,\"min_rows\":1,\"z\":1}}}}",
    );
    app.overlay("p8").?.shown = true;
    try app.reconcile();
    try goLive(app.pane("p8").?, 22, 8);
}

test "a popup dims an open drawer, pushing or overlay, like the tiles" {
    for ([_]u16{ 120, 60 }) |cols| {
        var app = try themedAppAt(.trve, .truecolor, cols);
        defer app.deinit();
        try fillTile(&app);
        try openDrawer(&app);
        const c = app.chrome;
        const faint = c.color(c.theme.roles.faint);
        const bg = c.color(c.theme.roles.bg);
        var devnull: std.Io.Writer.Allocating = .init(a);
        defer devnull.deinit();

        var before = try draw(&app);
        defer before.deinit(&devnull.writer);
        // The drawer's edge line (its inner side) and a cell of its strip.
        const o = app.overlay("p8").?.outer;
        var edge_x: u16 = 0;
        while (!std.mem.eql(u8, before.get(edge_x, o.y + 1).?.text, "│")) edge_x += 1;
        const edge_before = before.get(edge_x, o.y + 1).?;
        try expect(!std.meta.eql(edge_before.style.fg, faint));

        try app.control(try overlayPopup());
        var with_popup = try draw(&app);
        defer with_popup.deinit(&devnull.writer);
        for ([_]term.Cell{
            with_popup.get(edge_x, o.y + 1).?,
            with_popup.get(o.x + 2, o.y).?,
            with_popup.get(o.x + 3, o.y + 1).?,
        }) |cell| {
            try expectEqual(faint, cell.style.fg);
            try expectEqual(bg, cell.style.bg);
        }
    }
}

fn overlayPopup() ![]const u8 {
    return "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p9\"," ++
        "\"session\":\"s0\",\"workspace\":\"w0\",\"layer\":\"popup\",\"anchor\":\"p0\"," ++
        "\"float\":{\"width\":\"20\",\"height\":\"4\",\"anchor\":\"bottom_right\"," ++
        "\"border\":\"rounded\",\"x\":0,\"y\":0,\"min_cols\":1,\"min_rows\":1,\"z\":1}}}}";
}

fn toastEdge(app: *App, pane: ?[]const u8) !term.Style {
    var buf: [256]u8 = undefined;
    const subject = if (pane) |p| try std.fmt.bufPrint(&buf, ",\"subject\":\"{s}\"", .{p}) else "";
    try send(
        app,
        "\"notify.posted\",\"data\":{{\"id\":\"n1\",\"summary\":\"hi\",\"toast\":true," ++
            "\"style\":\"info\"{s}}}",
        .{subject},
    );
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(app);
    defer surface.deinit(&devnull.writer);
    const hit = app.toasts.hits[0];
    return surface.get(hit.x, hit.y).?.style;
}

test "a toast about a pane that needs you has a warn border; others keep the rule" {
    {
        var app = try themedApp(.trve, .truecolor);
        defer app.deinit();
        const c = app.chrome;
        try setPane(&app, "{\"pane\":\"p1\",\"session\":\"s0\"}");
        try programRecords(&app, "[{\"id\":\"x\",\"state\":\"blocked\"}]");
        try expectEqualStrings("▲", markOf(&app, "p1"));
        try expect(app.paneNeedsYou("p1"));
        const st = try toastEdge(&app, "p1");
        try expectEqual(c.color(c.theme.roles.warn), st.fg);
    }
    {
        // An exited pane no longer needs you, even with warn still set.
        var app = try themedApp(.trve, .truecolor);
        defer app.deinit();
        const c = app.chrome;
        try setPane(&app, "{\"pane\":\"p1\",\"session\":\"s0\"}");
        try programRecords(&app, "[{\"id\":\"x\",\"state\":\"blocked\"}]");
        app.pane("p1").?.stream.exit = .{ .code = 1 };
        try expect(!app.paneNeedsYou("p1"));
        const st = try toastEdge(&app, "p1");
        try expectEqual(c.inactiveBorder().fg, st.fg);
    }
    {
        var app = try themedApp(.trve, .truecolor);
        defer app.deinit();
        const c = app.chrome;
        try setPane(&app, "{\"pane\":\"p1\",\"session\":\"s0\"}");
        const st = try toastEdge(&app, "p1");
        try expectEqual(c.inactiveBorder().fg, st.fg);
    }
    {
        // A warn-styled notification about no pane keeps the plain border.
        var app = try themedApp(.trve, .truecolor);
        defer app.deinit();
        const c = app.chrome;
        const st = try toastEdge(&app, null);
        try expectEqual(c.inactiveBorder().fg, st.fg);
    }
}

test "a tile damaged under a float's moat does not patch text into it" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    var buf: [512]u8 = undefined;
    try app.control(try overlayCreated(&buf, "float", "right"));
    app.overlay("p9").?.geometry.width = .{ .cells = 30 };
    try app.place();
    try fillTile(&app);
    try goLive(app.pane("p9").?, 18, 2);
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var surface = try term.Surface.init(a, app.cols, app.rows);
    defer surface.deinit(&out.writer);
    try app.render(&surface);
    const o = app.overlay("p9").?.outer;
    const y = o.y + 1;
    // The tile reaches into the moat but not under the float itself.
    const tile = app.pane("p0").?.rect;
    try expect(tile.x + tile.width > o.x - 2 and tile.x + tile.width <= o.x);
    try expect(!std.mem.eql(u8, "x", surface.get(o.x - 1, y).?.text));
    // New output in the tile behind, then the damage-only render.
    var row: u16 = 1;
    while (row <= 8) : (row += 1) {
        var line: [48]u8 = undefined;
        const text = try std.fmt.bufPrint(&line, "\x1b[{d};1Hyyyyyyyyyyyyyyyyyyyyyyyyyyyyy", .{row});
        try app.pane("p0").?.stream.vt.?.feed(text);
    }
    app.pane("p0").?.damaged = true;
    app.pane_damage = true;
    try app.render(&surface);
    for ([_]u16{ 1, 2 }) |d| {
        const cell = surface.get(o.x - d, y).?;
        try expect(!std.mem.eql(u8, "y", cell.text) and !std.mem.eql(u8, "x", cell.text));
    }
}

/// The first tile's inside and the cell before it on its row: the frame
/// line and, one further, the left margin of the workspace.
/// `groundCellsWith` box-line frames.
fn groundCells(app: *App) !GroundCells {
    return groundCellsWith(app, .lines);
}

const GroundCells = struct {
    inside: term.Cell,
    margin: term.Cell,
    line: term.Cell,
    top: []const term.Cell,
    defaults: term.Color,
};

fn groundCellsWith(app: *App, frames: layout.Frames) !GroundCells {
    app.gaps = .{};
    app.frames = frames;
    try app.place();
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(app);
    defer surface.deinit(&devnull.writer);
    const r = app.panes.items[0].shown();
    try expect(r.x >= 2);
    const top = try a.alloc(term.Cell, r.width + 2);
    for (top, 0..) |*cell, i| cell.* = surface.get(@intCast(r.x - 1 + i), r.y - 1).?;
    return .{
        .inside = surface.get(r.x, r.y).?,
        .margin = surface.get(0, r.y).?,
        .line = surface.get(r.x - 1, r.y).?,
        .top = top,
        .defaults = surface.defaults.bg,
    };
}

test "frames are filled with bg_pane and the gaps and margins with bg, in every built-in theme" {
    for (term.theme.builtins) |t| {
        var app = try themedAppAt(.trve, .truecolor, 120);
        defer app.deinit();
        app.chrome = .{ .theme = t, .mode = .truecolor, .signal_swatch = chrome_theme.defaultSignal(t) };
        app.dirty = true;
        const cells = try groundCells(&app);
        defer a.free(cells.top);
        // The tile's default cells are painted in the surface's default ground.
        try expectEqual(term.Color.default, cells.inside.style.bg);
        try expectEqual(term.Color{ .rgb = t.roles.pane().rgb }, cells.defaults);
        try expectEqual(term.Color{ .rgb = t.roles.bg.rgb }, cells.margin.style.bg);
        // The frame's line cells, the title among them, are on bg too.
        try expectEqual(term.Color{ .rgb = t.roles.bg.rgb }, cells.line.style.bg);
        // So is the whole top border, the title, its marks and padding.
        for (cells.top) |cell| try expectEqual(term.Color{ .rgb = t.roles.bg.rgb }, cell.style.bg);
        try expect(cells.top[1].text.len > 0);
        // A pane's programs hear the same ground over OSC 11.
        try expectEqual(t.roles.pane().rgb, chrome_theme.paneColors(t).bg.?);
    }
}

test "a thin frame is the tile's outer edge: its line cells and title are on bg_pane" {
    for (term.theme.builtins) |t| {
        var app = try themedAppAt(.trve, .truecolor, 120);
        defer app.deinit();
        app.chrome = .{ .theme = t, .mode = .truecolor, .signal_swatch = chrome_theme.defaultSignal(t) };
        app.dirty = true;
        const cells = try groundCellsWith(&app, .thin);
        defer a.free(cells.top);
        try expectEqual(term.Color{ .rgb = t.roles.bg.rgb }, cells.margin.style.bg);
        // The line cells keep the default ground, which is bg_pane.
        try expectEqual(term.Color{ .rgb = t.roles.pane().rgb }, cells.defaults);
        try expectEqual(term.Color.default, cells.line.style.bg);
        for (cells.top) |cell| try expectEqual(term.Color.default, cell.style.bg);
    }
}

test "thin frames fall back to lines in ASCII, keeping the gap ground, and with no colour" {
    var app = try themedAppAt(.trve, .truecolor, 120);
    defer app.deinit();
    app.gaps = .{};
    app.frames = .thin;
    try expect(app.thinFrames());
    app.support.heavy = false;
    try expect(!app.thinFrames());
    app.chrome.theme = term.theme.byName("catppuccin-mocha").?;
    app.dirty = true;
    const cells = try groundCellsWith(&app, .thin);
    defer a.free(cells.top);
    const t = app.chrome.theme;
    try expectEqual(term.Color{ .rgb = t.roles.bg.rgb }, cells.line.style.bg);
    for (cells.top) |cell| try expectEqual(term.Color{ .rgb = t.roles.bg.rgb }, cell.style.bg);

    app.support.heavy = true;
    app.chrome.mode = .none;
    try expect(!app.thinFrames());
}

/// A cell's background as the terminal shows it: a default one is the
/// surface's default ground.
fn shownBg(cell: term.Cell, defaults: term.Surface.Defaults) term.Color {
    return if (std.meta.eql(cell.style.bg, term.Color.default)) defaults.bg else cell.style.bg;
}

test "a 256-colour screen paints bg, bg_pane and fg as palette entries" {
    var app = try themedAppAt(.trve, .ansi256, 120);
    defer app.deinit();
    app.dirty = true;
    const cells = try groundCells(&app);
    defer a.free(cells.top);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const d = surface.defaults;
    try expectEqual(term.Color{ .index = 255 }, d.fg);
    // Inside a frame bg_pane, which trve has black like bg (16); the
    // margin, the cells under the frame line and the whole top border are
    // bg.
    try expectEqual(term.Color{ .index = 16 }, shownBg(cells.inside, d));
    try expectEqual(term.Color{ .index = 16 }, shownBg(cells.margin, d));
    try expectEqual(term.Color{ .index = 16 }, shownBg(cells.line, d));
    for (cells.top) |cell| try expectEqual(term.Color{ .index = 16 }, shownBg(cell, d));
    // Every cell of the screen is on one of the two grounds, never the host's.
    var y: u16 = 0;
    while (y < surface.height) : (y += 1) {
        var x: u16 = 0;
        while (x < surface.width) : (x += 1) {
            const bg = shownBg(surface.get(x, y).?, d);
            try expect(std.meta.activeTag(bg) == .index);
        }
    }
}

test "a 256-colour screen tells programs the palette colours it paints" {
    var app = try themedAppAt(.trve, .ansi256, 120);
    defer app.deinit();
    const colors = app.paintedColors().?;
    try expectEqual([3]u8{ 0xee, 0xee, 0xee }, colors.fg.?);
    try expectEqual([3]u8{ 0, 0, 0 }, colors.bg.?);
}

test "a transparent 256-colour screen leaves both grounds and the text to the host" {
    var app = try themedAppAt(.trve, .ansi256, 120);
    defer app.deinit();
    app.look.transparent = true;
    app.host_colors = .{ .fg = .{ 1, 2, 3 }, .bg = .{ 4, 5, 6 } };
    app.dirty = true;
    try expectEqual(@as(?[3]u8, .{ 1, 2, 3 }), app.paintedColors().?.fg);
    try expectEqual(@as(?[3]u8, .{ 4, 5, 6 }), app.paintedColors().?.bg);
    const cells = try groundCells(&app);
    defer a.free(cells.top);
    try expectEqual(term.Color.default, cells.defaults);
    try expectEqual(term.Color.default, cells.margin.style.bg);
    try expectEqual(term.Color.default, cells.line.style.bg);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    try expectEqual(term.Color.default, surface.defaults.fg);
}

test "a transparent 256-colour screen leaves the grounds of floats and toasts to the host" {
    var app = try themedApp(.trve, .ansi256);
    defer app.deinit();
    app.look.transparent = true;
    var buf: [512]u8 = undefined;
    try app.control(try overlayCreated(&buf, "float", "center"));
    try goLive(app.pane("p9").?, 18, 2);
    try send(
        &app,
        "\"notify.posted\",\"data\":{{\"id\":\"n1\",\"summary\":\"hi\",\"toast\":true}}",
        .{},
    );
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const d = surface.defaults;
    try expectEqual(term.Color.default, d.bg);
    // Every cell of the float, its frame and padding among them, and of
    // the toast is shown on the host's ground (SGR 49).
    const Rect = @import("../core/root.zig").geometry.Rect;
    const float: Rect = app.overlay("p9").?.outer;
    const hit = app.toasts.hits[0];
    const boxes = [_]Rect{
        float,
        .{ .x = hit.x, .y = hit.y, .width = hit.layout.width, .height = hit.layout.height },
    };
    for (boxes) |box| {
        try expect(box.width > 2 and box.height > 2);
        var y = box.y;
        while (y < box.y + box.height) : (y += 1) {
            var x = box.x;
            while (x < box.x + box.width) : (x += 1)
                try expectEqual(term.Color.default, shownBg(surface.get(x, y).?, d));
        }
    }
}

test "16 colours leave the grounds to the host" {
    var app = try themedAppAt(.trve, .ansi16, 120);
    defer app.deinit();
    app.dirty = true;
    const cells = try groundCells(&app);
    defer a.free(cells.top);
    try expectEqual(term.Color.default, cells.defaults);
    try expectEqual(term.Color.default, cells.margin.style.bg);
}

test "a popup dims a 256-colour screen's grounds to bg's entry" {
    var app = try themedApp(.trve, .ansi256);
    defer app.deinit();
    try fillTile(&app);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var buf: [512]u8 = undefined;
    try app.control(try overlayCreated(&buf, "float", "bottom_right"));
    try goLive(app.pane("p9").?, 18, 2);
    app.overlay("p9").?.layer = .popup;
    var with_popup = try draw(&app);
    defer with_popup.deinit(&devnull.writer);
    const dimmed = with_popup.get(1, 3).?;
    try expectEqualStrings("x", dimmed.text);
    try expectEqual(term.Color{ .index = 16 }, shownBg(dimmed, with_popup.defaults));
}

test "a theme file's bg_pane gives a flat look and the same OSC 11 answer" {
    var t = term.theme.trve;
    t.roles.bg_pane = t.roles.bg;
    var app = try themedAppAt(.trve, .truecolor, 120);
    defer app.deinit();
    app.chrome = .{ .theme = &t, .mode = .truecolor, .signal_swatch = chrome_theme.defaultSignal(&t) };
    app.dirty = true;
    const cells = try groundCells(&app);
    defer a.free(cells.top);
    try expectEqual(term.Color{ .rgb = t.roles.bg.rgb }, cells.defaults);
    try expectEqual(cells.defaults, cells.margin.style.bg);
    try expectEqual(t.roles.bg.rgb, chrome_theme.paneColors(&t).bg.?);
}

test "a transparent theme leaves both grounds to the terminal" {
    var app = try themedAppAt(.trve, .truecolor, 120);
    defer app.deinit();
    app.look.transparent = true;
    app.dirty = true;
    const cells = try groundCells(&app);
    defer a.free(cells.top);
    try expectEqual(term.Color.default, cells.defaults);
    try expectEqual(term.Color.default, cells.inside.style.bg);
    try expectEqual(term.Color.default, cells.margin.style.bg);
}

test "a float is drawn on bg_pane" {
    for (term.theme.builtins) |t| {
        const c: term.theme.Chrome = .{ .theme = t, .mode = .truecolor };
        try expectEqual(term.Color{ .rgb = t.roles.pane().rgb }, styles.floatGround(c, false).bg);
    }
}

test "an empty workspace's hint and the too-small screen sit on bg, not bg_pane" {
    var app = try harness.leaderApp(a, .{ .session = "s0" }, .{ .cols = 60, .rows = 10 }, .{});
    defer app.deinit();
    app.chrome = chrome_theme.chrome(.trve, .truecolor);
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(&app);
    defer surface.deinit(&devnull.writer);
    const bg = term.Color{ .rgb = term.theme.trve.roles.bg.rgb };
    for (0..surface.width) |x| {
        const cell = surface.get(@intCast(x), 4).?;
        try expect(std.meta.eql(cell.style.bg, bg) or !std.meta.eql(cell.style.bg, term.Color.default));
    }
}

fn wideFloat(app: *App) !void {
    try sizedFloat(app, "60", "codex");
}

fn sizedFloat(app: *App, comptime width: []const u8, comptime argv0: []const u8) !void {
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p9\"," ++
            "\"session\":\"s0\",\"workspace\":\"w0\",\"layer\":\"float\"," ++
            "\"float\":{\"width\":\"" ++ width ++ "\",\"height\":\"4\",\"anchor\":\"center\"," ++
            "\"border\":\"rounded\",\"x\":0,\"y\":0,\"min_cols\":1,\"min_rows\":1,\"z\":1}}}}",
    );
    try goLive(app.pane("p9").?, 38, 2);
    try setPane(app, "{\"pane\":\"p9\",\"session\":\"s0\",\"argv0\":\"" ++ argv0 ++ "\"}");
}

fn floatTitleRow(app: *App) ![]u8 {
    var devnull: std.Io.Writer.Allocating = .init(a);
    defer devnull.deinit();
    var surface = try draw(app);
    defer surface.deinit(&devnull.writer);
    return rowString(&surface, app.overlay("p9").?.outer.y);
}

test "a float's title leads with the pane's state mark, its name and float i of n" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try wideFloat(&app);
    {
        // Idle: no report, no cwd; no key hints in the title.
        const row = try floatTitleRow(&app);
        defer a.free(row);
        try expect(std.mem.indexOf(u8, row, "─ ○ codex · float 1 of 1 ") != null);
        try expect(std.mem.indexOf(u8, row, "alt+") == null);
    }
    {
        // Running.
        try app.control(
            "{\"id\":3,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p9\"," ++
                "\"level\":\"info\",\"reason\":\"\",\"revision\":1}}}",
        );
        const row = try floatTitleRow(&app);
        defer a.free(row);
        try expect(std.mem.indexOf(u8, row, "─ ◆ codex · float 1 of 1 ") != null);
    }
    {
        // Needs you: ▲, and the label in warn.
        try app.control(
            "{\"id\":4,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p9\"," ++
                "\"level\":\"warn\",\"reason\":\"\",\"revision\":2}}}",
        );
        var devnull: std.Io.Writer.Allocating = .init(a);
        defer devnull.deinit();
        var surface = try draw(&app);
        defer surface.deinit(&devnull.writer);
        const row = try rowString(&surface, app.overlay("p9").?.outer.y);
        defer a.free(row);
        try expect(std.mem.indexOf(u8, row, "─ ▲ codex · float 1 of 1 ") != null);
        try expect(std.mem.indexOf(u8, row, " needs you ─╮") != null);
        const c = app.chrome;
        const o = app.overlay("p9").?.outer;
        const cell = surface.get(o.x + o.width - 5, o.y).?;
        try expectEqual(c.color(c.theme.roles.warn), cell.style.fg);
    }
    // Exited: ✕, the code in the detail, the close key at the right.
    app.pane("p9").?.stream.exit = .{ .code = 3 };
    const row = try floatTitleRow(&app);
    defer a.free(row);
    try expect(std.mem.indexOf(u8, row, "─ ✕ codex · exited 3 ") != null);
    try expect(std.mem.indexOf(u8, row, " alt+q close ─╮") != null);
    try expect(std.mem.indexOf(u8, row, "needs you") == null);
    try expect(std.mem.indexOf(u8, row, "float") == null);
}

test "a narrow float cuts its detail before its needs you label" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try sizedFloat(&app, "40", "claude-code");
    try app.control(
        "{\"id\":4,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p9\"," ++
            "\"level\":\"warn\",\"reason\":\"\",\"revision\":2}}}",
    );
    const row = try floatTitleRow(&app);
    defer a.free(row);
    try expect(std.mem.indexOf(u8, row, "─ ▲ claude-code") != null);
    try expect(std.mem.indexOf(u8, row, " needs you ─╮") != null);
    try expect(std.mem.indexOf(u8, row, "float 1 of 1") == null);
}

test "a narrow float cuts a wide-glyph name on a cell boundary and keeps the label" {
    var app = try themedApp(.trve, .truecolor);
    defer app.deinit();
    try sizedFloat(&app, "30", "日本語日本語日本語");
    try app.control(
        "{\"id\":4,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p9\"," ++
            "\"level\":\"warn\",\"reason\":\"\",\"revision\":2}}}",
    );
    const row = try floatTitleRow(&app);
    defer a.free(row);
    try expect(std.mem.indexOf(u8, row, "─ ▲ 日本") != null);
    try expect(std.mem.indexOf(u8, row, "… ") != null);
    try expect(std.mem.indexOf(u8, row, " needs you ─╮") != null);
}
