//! The resolved theme for apps: `theme.get` answers for one screen (its
//! colour depth and its session's signal), `theme.list` names the themes,
//! and `theme.changed` fires once when the `theme` config key changes (any
//! setting in it, also one that changes nothing on screen).
//! Bound by the server beside the product verbs, since the theme data
//! lives in the renderer library.

const std = @import("std");
const proto = @import("proto");
const term = @import("venom-term");
const chrome_theme = @import("../core/root.zig").theme;
const screens_mod = @import("screens.zig");
const manifest = @import("../manifest.zig");
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Screen = screens_mod.Screen;
pub const theme_files = @import("../core/root.zig").theme_files;
const cfg = @import("cfg");
const eq = std.mem.eql;
const fail = @import("../core/root.zig").error_text.fail;

/// The active theme (the `theme` config object, user theme files) and the
/// verbs that read it.
pub const Themes = struct {
    product: *Product,
    io: std.Io,
    /// The user theme files' directory (`themes/` in venomx's
    /// config directory); null: built-ins only.
    dir: ?[]const u8 = null,
    /// The active theme and what venomx draws beside it.
    theme: *const term.theme.Theme = &term.theme.trve,
    look: chrome_theme.Look = .{},
    /// The `theme` settings it was configured with.
    settings: chrome_theme.Settings = .{},
    /// Owns `theme` and `settings` once one was configured.
    arena: ?std.heap.ArenaAllocator = null,
    /// `configure` ran before: a change from now on raises `theme.changed`.
    started: bool = false,
    /// The theme files may have changed (`config reload`): read them again
    /// even when the config file is the same.
    stale: bool = false,
    /// The host colour scheme the active theme was picked with (`theme.mode`
    /// `auto`); the server configures again when screens report another.
    host: ?chrome_theme.Scheme = null,

    pub fn deinit(self: *Themes) void {
        if (self.arena) |*x| x.deinit();
        self.arena = null;
        self.settings = .{};
        self.product.screens.theme = &term.theme.trve;
    }

    pub fn bindings(self: *Themes) [manifest.theme_verbs.len]proto.Binding {
        var out: [manifest.theme_verbs.len]proto.Binding = undefined;
        for (manifest.theme_verbs, &out) |v, *b| b.* = .{
            .verb = v.name,
            .handler = proto.VerbHandler.init(self),
        };
        return out;
    }

    pub fn call(self: *Themes, c: *proto.Call) anyerror!void {
        const dispatcher = c.dispatcher;
        const ticket = c.ticket;
        self.dispatch(c) catch |err| switch (err) {
            error.OutOfMemory => if (dispatcher.get(ticket)) |open| try fail(open, "internal"),
            else => return err,
        };
    }

    fn dispatch(self: *Themes, c: *proto.Call) !void {
        if (eq(u8, c.verb.name, "theme.get")) return get(self, c);
        return list(self, c);
    }

    /// The theme becomes the one the config file names: `text` is the
    /// `theme` object as `config get` reads it, so a `config set` applies
    /// at once, without a reload. An unreadable value keeps the theme; a
    /// theme that does not load keeps it too and returns why (in `scratch`).
    pub fn follow(
        self: *Themes,
        scratch: std.mem.Allocator,
        text: []const u8,
    ) !?theme_files.Failure {
        const settings = cfg.json.parseValue(
            chrome_theme.Settings,
            scratch,
            text,
            null,
        ) catch |err| return if (err == error.OutOfMemory)
            err
        else
            null;
        return self.configure(scratch, settings);
    }

    /// The active theme becomes the one `settings` picks, `auto` by the host
    /// scheme screens last reported (`screen.size`). A change (of
    /// theme, its colours, its look, or any setting, also the slot not in
    /// use, so a settings view shows it) raises one `theme.changed`; the
    /// first call and the same theme and settings again raise none. A theme
    /// that does not load keeps the active one and returns why, in
    /// `scratch`.
    pub fn configure(
        self: *Themes,
        scratch: std.mem.Allocator,
        settings: chrome_theme.Settings,
    ) !?theme_files.Failure {
        self.stale = false;
        const first = !self.started;
        self.started = true;
        self.host = self.product.screens.host_scheme;
        var failure: theme_files.Failure = .{};
        const loaded = theme_files.load(
            scratch,
            self.io,
            self.dir,
            settings.active(self.host),
            &failure,
        ) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadTheme => return failure,
        };

        const look: chrome_theme.Look = .{
            .signal = chrome_theme.Signal.parse(settings.signal),
            .transparent = settings.transparent,
            .float_border = loaded.float_border,
            .focus_border = loaded.focus_border,
        };

        if (!first and same(self.theme, &loaded.theme) and sameLook(self.look, look) and
            sameSettings(self.settings, settings)) return null;
        var next = std.heap.ArenaAllocator.init(self.product.a);
        errdefer next.deinit();
        const na = next.allocator();
        const slot = try na.create(term.theme.Theme);
        slot.* = loaded.theme;
        slot.name = try na.dupe(u8, loaded.theme.name);
        var kept = settings;
        kept.dark = try na.dupe(u8, settings.dark);
        kept.light = try na.dupe(u8, settings.light);
        kept.signal = try na.dupe(u8, settings.signal);
        self.deinit();
        self.arena = next;
        self.theme = slot;
        self.product.screens.theme = slot;
        self.look = look;
        self.settings = kept;
        if (!first)
            self.product.events.append(
                "theme:root",
                "theme.changed",
                .{ .name = slot.name, .kind = @tagName(slot.kind) },
            ) catch {};

        return null;
    }
};

/// The same colours and kind under the same name.
fn same(x: *const term.theme.Theme, y: *const term.theme.Theme) bool {
    var copy = x.*;
    copy.name = y.name;
    return eq(u8, x.name, y.name) and std.meta.eql(copy, y.*);
}

fn sameLook(x: chrome_theme.Look, y: chrome_theme.Look) bool {
    return eq(u8, x.signal.text(), y.signal.text()) and
        x.transparent == y.transparent and
        x.float_border == y.float_border and
        x.focus_border == y.focus_border;
}

fn sameSettings(x: chrome_theme.Settings, y: chrome_theme.Settings) bool {
    return eq(u8, x.dark, y.dark) and eq(u8, x.light, y.light) and x.mode == y.mode and
        eq(u8, x.signal, y.signal) and x.transparent == y.transparent;
}

/// Wraps `config.check` and `config.reload`: the themes `theme.dark` and
/// `theme.light` name must load (`invalid_params.theme_file` names the
/// theme, its file, the key in it and why), and a reload reads the theme
/// files again. A config that does not parse is left to the store.
pub fn ConfigGuard(comptime Store: type) type {
    return struct {
        store: *Store,
        themes: *Themes,

        pub fn call(self: *@This(), c: *proto.Call) anyerror!void {
            const reload = eq(u8, c.verb.name, "config.reload");
            if (!try c.authorize(
                if (reload) .admin else .read,
                .{ .kind = "config", .id = "root" },
            )) return;
            const a = c.arena();
            const text = self.store.get(a, "theme") catch |err| {
                if (err == error.OutOfMemory) return err;
                return self.store.call(c);
            };
            const settings = cfg.json.parseValue(chrome_theme.Settings, a, text, null) catch |err| {
                if (err == error.OutOfMemory) return err;
                return self.store.call(c);
            };
            inline for (.{ "dark", "light" }) |which| {
                var failure: theme_files.Failure = .{};
                _ = theme_files.load(
                    a,
                    self.themes.io,
                    self.themes.dir,
                    @field(settings, which),
                    &failure,
                ) catch |err| switch (err) {
                    error.OutOfMemory => return err,
                    error.BadTheme => return c.fail(
                        "invalid_params.theme_file",
                        "a theme does not load",
                        .{
                            .param = "",
                            .setting = "theme." ++ which,
                            .theme = failure.theme,
                            .path = failure.path,
                            .key = failure.key,
                            .line = if (failure.line == 0) null else failure.line,
                            .column = if (failure.column == 0) null else failure.column,
                            .why = failure.why,
                        },
                    ),
                };
            }
            if (reload) self.themes.stale = true;
            return self.store.call(c);
        }
    };
}

/// `theme.get`: the theme as the screen the call names paints it (a
/// ticket's, the most recent viewer of `from_pane`, a screen ID), else the
/// caller's own screen, else `screens_mod.oneScreen`. Without any screen (also
/// when no screen shows `from_pane`), it answers with the server's theme:
/// no `screen`, no `depth`, and `source` says which it is.
fn get(themes: *Themes, c: *proto.Call) !void {
    const p = themes.product;
    const picked = (try screens_mod.pickScreens(
        p,
        c,
        .{ .unnamed = .own, .use = .read },
    )) orelse return;

    var session: ?*product_mod.Session = if (picked.ticket) |t| t.session else null;
    const from = c.str("from_pane");
    const screen: ?*Screen = if (from != null)
        recent(picked.screens)
    else if (picked.screens.len > 0)
        picked.screens[0]
    else
        null;
    // No screen shows from_pane: the server's theme, with its session's signal.
    if (screen == null) if (from) |pid| {
        session = p.pane(pid).?.session();
    };

    if (session == null) if (screen) |x| if (p.workspace(x.workspace)) |w| {
        session = w.session;
    };

    const t = themes.theme;
    const tag = chrome_theme.Signal.parse(if (session) |s| s.tags.get("signal") else null);
    const look: term.theme.Chrome = .{
        .theme = t,
        .signal_swatch = tag.swatch(t, themes.look.defaultSignal(t)),
    };

    return c.ok(
        Reply{
            .theme = t,
            .look = &themes.look,
            .signal = chrome_theme.hex(look.signalSwatch().rgb),
            .screen = if (screen) |x| x.id else null,
            .depth = if (screen) |x| @tagName(x.depth) else null,
            .source = if (screen != null) "screen" else "server",
        },
    );
}

/// The connected screen that called the server last.
fn recent(screens: []const *Screen) ?*Screen {
    var best: ?*Screen = null;
    for (screens) |x| if (x.conn != null) {
        if (best == null or x.active > best.?.active) best = x;
    };
    return best;
}

const Reply = struct {
    theme: *const term.theme.Theme,
    look: *const chrome_theme.Look,
    signal: [7]u8,
    screen: ?[]const u8,
    depth: ?[]const u8,
    source: []const u8,

    pub fn jsonStringify(self: Reply, jw: anytype) !void {
        try jw.beginObject();
        try jw.objectField("name");
        try jw.write(self.theme.name);
        try self.theme.writeJsonFields(jw);
        try jw.objectField("signal");
        try jw.write(&self.signal);
        try jw.objectField("transparent");
        try jw.write(self.look.transparent);
        try jw.objectField("chrome");
        try jw.write(
            .{
                .signal = self.look.signal.text(),
                .float_border = @tagName(self.look.float_border),
                .focus_border = @tagName(self.look.focus_border),
            },
        );
        if (self.screen) |s| {
            try jw.objectField("screen");
            try jw.write(s);
        }
        if (self.depth) |d| {
            try jw.objectField("depth");
            try jw.write(d);
        }
        try jw.objectField("source");
        try jw.write(self.source);
        try jw.endObject();
    }
};

/// `theme.list`: the built-in themes and the user theme files, and the
/// active one.
fn list(themes: *Themes, c: *proto.Call) !void {
    const items = try theme_files.list(c.arena(), themes.io, themes.dir);
    return c.ok(.{ .current = themes.theme.name, .themes = items });
}

test "the schema's role and hue names are the theme's public names" {
    const fields = .{
        .{ term.theme.Roles, &manifest.role_names },
        .{ term.theme.Hues, &manifest.hue_names },
    };
    inline for (fields) |pair| {
        const names = @typeInfo(pair[0]).@"struct".field_names;
        try std.testing.expectEqual(names.len, pair[1].len);
        inline for (names, 0..) |n, i| try std.testing.expectEqualStrings(n, pair[1][i]);
    }
}

test "the screen depth names are the colour depths' protocol names" {
    inline for (.{ .none, .ansi16, .ansi256, .truecolor }, .{
        screens_mod.Depth.none,
        .@"16",
        .@"256",
        .truecolor,
    }) |m, d| {
        try std.testing.expectEqualStrings(@tagName(d), chrome_theme.depthName(m));
    }
}

test "a screen.size with a raised depth changes theme.get's depth and fires theme.changed once" {
    const a = std.testing.allocator;
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.create();
    defer d.destroy();
    var themes: Themes = .{ .product = &d.product, .io = std.testing.io };
    defer themes.deinit();
    var scratch = std.heap.ArenaAllocator.init(a);
    defer scratch.deinit();
    _ = try themes.configure(scratch.allocator(), .{ .mode = .light });
    const schema: proto.schema.Schema = .{
        .tool = "venomx",
        .summary = "theme",
        .verbs = &(manifest.product ++ manifest.theme_verbs ++ .{manifest.events}),
    };
    const bindings = d.product.bindings() ++
        .{proto.Binding{ .verb = "events", .handler = proto.VerbHandler.init(&d.events) }} ++
        themes.bindings();
    var dispatcher = try proto.Dispatcher.init(a, &schema, &bindings, .{}, null);
    defer dispatcher.deinit();
    try harness.topology(d);
    var screen = d.connection(proto.grants.owner);
    defer screen.deinit();

    const size = "{\"workspace\":\"w0\",\"cols\":80,\"rows\":24,\"area_cols\":80," ++
        "\"area_rows\":22,\"depth\":\"truecolor\"}";
    try d.ok(&screen, "screen.hello", "{\"session\":\"s0\",\"depth\":\"16\"}");
    // The host's RGB answer came after the hello; the same depth again is no change.
    try d.ok(&screen, "screen.size", size);
    try d.ok(&screen, "screen.size", size);

    var replay: [160]u8 = undefined;
    const lines = [_][]const u8{
        "{\"id\":1,\"verb\":\"theme.get\",\"params\":{}}",
        try std.fmt.bufPrint(
            &replay,
            "{{\"id\":2,\"verb\":\"events\",\"params\":{{\"after\":\"{s}:0\",\"follow\":false}}}}",
            .{d.events.source},
        ),
    };
    var seen: [2][]u8 = undefined;
    for (lines, &seen) |line, *out| {
        screen.output.clearRetainingCapacity();
        screen.sent = 0;
        try dispatcher.message(&screen, .{ .ndjson = line });
        out.* = try a.dupe(u8, screen.output.items);
    }
    defer for (seen) |x| a.free(x);
    try std.testing.expect(std.mem.indexOf(u8, seen[0], "\"depth\":\"truecolor\"") != null);
    try std.testing.expectEqual(1, std.mem.count(u8, seen[1], "\"theme.changed\""));
    try std.testing.expect(std.mem.indexOf(u8, seen[1], "\"screen\":\"scr0\"") != null);
}

test "a change to the theme slot not in use fires theme.changed once" {
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.create();
    defer d.destroy();
    var themes: Themes = .{ .product = &d.product, .io = std.testing.io };
    defer themes.deinit();
    var scratch = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer scratch.deinit();
    _ = try themes.configure(scratch.allocator(), .{ .mode = .light });
    // theme.dark while light is in use: the look is the same, but a settings
    // view shows the slot, so listeners hear of it; the same again is quiet.
    _ = try themes.configure(scratch.allocator(), .{ .mode = .light, .dark = "bone" });
    _ = try themes.configure(scratch.allocator(), .{ .mode = .light, .dark = "bone" });
    try std.testing.expectEqualStrings("bone", themes.theme.name);
    try std.testing.expectEqualStrings("bone", themes.settings.dark);
    var n: usize = 0;
    for (d.events.entries.items[d.events.head..]) |e| {
        n += @intFromBool(eq(u8, e.type, "theme.changed"));
    }
    try std.testing.expectEqual(1, n);
}
