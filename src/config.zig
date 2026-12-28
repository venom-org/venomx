//! The server's configuration: `config.json` and `defaults.json`, read and
//! written by venom-std's config store.

const std = @import("std");
const cfg = @import("cfg");
const proto = @import("proto");
const log = @import("log");
const stream = @import("stream/root.zig").stream;
const lifecycle = @import("server/root.zig").lifecycle;
const recovery = @import("recovery/root.zig").recovery;
const run_mod = @import("server/root.zig").run;
const attention = @import("server/root.zig").attention;
const notify = @import("notify/root.zig").notify;
const status_config = @import("status/root.zig").config;
const status_layout = @import("core/root.zig").status_layout;
const keys = @import("core/root.zig").keys;
const layout = @import("core/root.zig").layout;
const floats = @import("server/root.zig").floats;
const screens = @import("server/root.zig").screens;
const chrome_theme = @import("core/root.zig").theme;
const autostart = @import("server/root.zig").autostart;
const launchpad = @import("programs/launchpad/root.zig").model;
const rules = @import("server/root.zig").rules;

pub const Config = struct {
    grants: Grants = .{},
    pane_stream: stream.Config = .{},
    log: log.Config = .{},
    daemon: lifecycle.Settings = .{},
    recovery: recovery.Settings = .{},
    run: run_mod.Settings = .{},
    attach: lifecycle.AttachSettings = .{},
    status: status_layout.StatusConfig = .{},
    attention: attention.AttentionConfig = .{},
    keys: keys.Config = .{},
    floats: floats.Config = .{},
    screens: screens.Config = .{},
    theme: chrome_theme.Settings = .{},
    layout: layout.Config = .{},
    notify: notify.Config = .{},
    clipboard: @import("server/root.zig").clipboard.Config = .{},
    images: @import("core/root.zig").images.Config = .{},
    autostart: autostart.Config = .{},
    launchpad: launchpad.Config = .{},
    rules: []const rules.Rule = &.{},
};

/// The `grants` section: the registry's policy with venomx's defaults,
/// field by field, so a file that sets one key keeps the others.
pub const Grants = struct {
    unknown: []const proto.grants.Grant = (proto.grants.Policy{}).unknown,
    interactive: []const proto.grants.Grant = &interactive_grants,
    max_token_ttl: u32 = (proto.grants.Policy{}).max_token_ttl,
    isolation: bool = false,

    pub fn policy(self: Grants) proto.grants.Policy {
        return .{
            .unknown = self.unknown,
            .interactive = self.interactive,
            .max_token_ttl = self.max_token_ttl,
            .isolation = self.isolation,
        };
    }

    pub fn check(self: Grants) !void {
        return self.policy().check();
    }
};

/// `grants.interactive`'s default: a pane the owner opens with no `grants`
/// reads itself and its own session (`{session}`, filled in at open), and
/// writes and spawns only within `self` (write implies read). The theme
/// needs no grant: theme.get is open and theme.changed reaches everyone.
pub const interactive_grants = [_]proto.grants.Grant{
    .{
        .right = .read,
        .scope = "session:" ++ @import("server/root.zig").product.Product.session_placeholder,
    },
    .{ .right = .write, .scope = "self" },
    .{ .right = .spawn, .scope = "self" },
};

pub const policies = lifecycle.policies ++ [_]cfg.FieldPolicy{
    .{
        .key = "autostart.exec",
        .restart = true,
        .description = "Programs the server starts once when it starts: argv, cwd, grants.",
    },
    .{
        .key = "autostart.sessions",
        .restart = true,
        .description = "Sessions the server creates when it starts, each with its workspaces.",
    },
    .{
        .key = "grants.isolation",
        .restart = true,
        .description = "Give every caller only the rights it was granted; off, every process of " ++
            "yours may do anything. A change applies when the server restarts.",
    },
} ++ @import("config_help.zig").descriptions;

pub fn validate(config: Config) ?cfg.Validation {
    config.grants.check() catch return .{ .key = "grants" };
    config.pane_stream.check() catch return .{ .key = "pane_stream" };
    config.daemon.check() catch return .{ .key = "daemon" };
    config.recovery.check() catch return .{ .key = "recovery" };
    config.run.check() catch return .{ .key = "run" };
    config.attach.check() catch return .{ .key = "attach" };
    if (status_layout.statusFailure(config.status)) |code|
        return .{ .key = "status", .code = code };
    if (status_config.segmentsFailure(config.status)) |code|
        return .{ .key = "status.segments", .code = code };
    config.attention.check() catch return .{ .key = "attention" };
    if (keys.validation(config.keys, .merged)) |v| return v;
    if (config.floats.drawers.failure()) |key| return .{ .key = key };
    config.floats.check() catch return .{ .key = "floats" };
    if (config.screens.failure()) |key| return .{ .key = key };
    if (@import("notify/root.zig").rules.failure(config.notify.rules)) |key| return .{ .key = key };
    if (@import("notify/root.zig").on.failure(config.notify.on)) |key| return .{ .key = key };
    config.notify.check() catch return .{ .key = "notify" };
    config.clipboard.check() catch return .{ .key = "clipboard" };
    config.images.check() catch return .{ .key = "images.max_bytes" };
    config.autostart.check() catch return .{ .key = "autostart.exec" };
    if (@import("server/root.zig").autostart_sessions.failure(
        config.autostart.sessions,
    )) |why| return .{
        .key = "autostart.sessions",
        .why = why,
    };
    if (config.theme.failure()) |key| return .{ .key = key };
    if (config.layout.failure()) |key| return .{ .key = key };
    if (config.launchpad.failure()) |key| return .{ .key = key };
    if (rules.failure(config.rules)) |key| return .{ .key = key };
    return null;
}

test "layout gaps above 16 cells are refused, naming the key" {
    var config: Config = .{};
    try std.testing.expect(validate(config) == null);
    config.layout.gaps.inner.cols = 16;
    try std.testing.expect(validate(config) == null);
    config.layout.gaps.inner.cols = 17;
    try std.testing.expectEqualStrings("layout.gaps.inner.cols", validate(config).?.key);
    config.layout.gaps.inner.cols = 2;
    config.layout.gaps.outer.rows = 200;
    try std.testing.expectEqualStrings("layout.gaps.outer.rows", validate(config).?.key);
}

test "the example config parses and is valid" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var diag: cfg.json.Diagnostic = .{};
    const config = cfg.json.parse(
        Config,
        arena.allocator(),
        @embedFile("example_config"),
        &diag,
    ) catch |err| {
        std.debug.print(
            "docs/example/config.json:{d}:{d}: {s}: {s}\n",
            .{ diag.line, diag.column, diag.key, diag.message() },
        );
        return err;
    };
    if (validate(config)) |v| {
        std.debug.print("docs/example/config.json: {s}: {s}\n", .{ v.key, v.code });
        return error.InvalidConfig;
    }
    // Dark mode: trve even on a light host.
    try std.testing.expectEqualStrings("trve", config.theme.active(.light));
    try std.testing.expectEqualStrings("trve", config.theme.active(null));
}

test "an unknown key under theme is reported with its full path and position" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(base);
    const path = try std.fs.path.join(std.testing.allocator, &.{ base, "config.json" });
    defer std.testing.allocator.free(path);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config.json", .data = "{}" });
    var store = try cfg.Store(Config, &policies).init(
        std.testing.allocator,
        .{ .io = std.testing.io, .path = path, .validate = validate },
    );
    defer store.deinit();
    try tmp.dir.writeFile(
        std.testing.io,
        .{
            .sub_path = "config.json",
            .data = "{\n  \"theme\": {\n    \"mdoe\": \"light\"\n  }\n}\n",
        },
    );
    try std.testing.expectError(error.InvalidConfig, store.check());
    try std.testing.expectEqualStrings("theme.mdoe", store.failure.key());
    try std.testing.expectEqual(@as(usize, 3), store.failure.line);
    try std.testing.expectEqual(@as(usize, 5), store.failure.column);
}

test "config check rejects a bad notify rule by its key, and a set elsewhere keeps the rules in order" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(std.testing.io, ".", std.testing.allocator);
    defer std.testing.allocator.free(base);
    const path = try std.fs.path.join(std.testing.allocator, &.{ base, "config.json" });
    defer std.testing.allocator.free(path);
    const rules_json =
        \\{ "notify": { "rules": [
        \\  { "when": { "app": "zeta" }, "mute": true },
        \\  { "when": { "app": "alpha", "origin": "osc" }, "urgency": "critical", "ttl_ms": 0 },
        \\  { "when": { "summary_prefix": "mid" }, "forward": false }
        \\] } }
    ;
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "config.json", .data = rules_json });
    var store = try cfg.Store(Config, &policies).init(
        std.testing.allocator,
        .{ .io = std.testing.io, .path = path, .validate = validate },
    );
    defer store.deinit();
    _ = try store.set("theme.mode", "light");
    const bytes = try tmp.dir.readFileAlloc(
        std.testing.io,
        "config.json",
        std.testing.allocator,
        .limited(1 << 20),
    );
    defer std.testing.allocator.free(bytes);
    const zeta = std.mem.indexOf(u8, bytes, "zeta").?;
    const alpha = std.mem.indexOf(u8, bytes, "alpha").?;
    const mid = std.mem.indexOf(u8, bytes, "\"mid\"").?;
    try std.testing.expect(zeta < alpha and alpha < mid);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"light\"") != null);

    // A rule with no effect, and one with an unknown origin.
    try tmp.dir.writeFile(
        std.testing.io,
        .{
            .sub_path = "config.json",
            .data = "{ \"notify\": { \"rules\": [ { \"mute\": true }, { \"when\": { \"app\": " ++
                "\"x\" } } ] } }",
        },
    );
    try std.testing.expectError(error.InvalidConfig, store.check());
    try std.testing.expectEqualStrings("notify.rules.1.mute", store.failure.key());
    try tmp.dir.writeFile(
        std.testing.io,
        .{
            .sub_path = "config.json",
            .data = "{ \"notify\": { \"rules\": [ { \"when\": { \"origin\": \"fax\" }, " ++
                "\"mute\": true } ] } }",
        },
    );
    try std.testing.expectError(error.InvalidConfig, store.check());
}
