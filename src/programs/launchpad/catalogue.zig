//! The launchpad's catalogue: well-known terminal apps, listed when their
//! program is on PATH and no config entry has their name, so a first run
//! is not empty. It is data, not code: a strict JSON file
//!
//!     { "apps": [ { "name": "lazygit", "description": "git", "keywords": ["git"],
//!                   "categories": ["Development"] },
//!                 { "name": "notes", "argv": ["nvim", "~/notes"] } ] }
//!
//! (`argv` defaults to the name). The first file found is the catalogue,
//! whole: the user's `$XDG_CONFIG_HOME/venomx/launchpad-catalogue.json`
//! (else `~/.config/venomx/...`), then the first
//! `venomx/launchpad-catalogue.json` in `$XDG_CONFIG_DIRS` (default
//! /etc/xdg), which a distribution ships, then the one built in. A file with
//! `"apps": []` empties it; `launchpad.sources` without `catalogue` turns it
//! off without reading any file.

const std = @import("std");
const cfg = @import("cfg");
const xdg = @import("xdg");
const launchpad = @import("model.zig");
const c = std.c;

pub const file_name = "launchpad-catalogue.json";
pub const max_apps = 256;
/// The largest file read.
const max_bytes = 256 * 1024;

pub const builtin_text = @embedFile("catalogue.json");

/// One known app.
pub const App = struct {
    /// Shown, matched, the id `launchpad run` takes; unique.
    name: []const u8,
    /// What runs; default: the name.
    argv: ?[]const []const u8 = null,
    description: ?[]const u8 = null,
    keywords: []const []const u8 = &.{},
    /// Freedesktop category names (`TextEditor`, `Monitor`, ...): they
    /// choose the app's glyph in the top line.
    categories: []const []const u8 = &.{},

    pub fn command(self: *const App) []const []const u8 {
        return self.argv orelse (&self.name)[0..1];
    }
};

pub const File = struct { apps: []const App = &.{} };

/// Parses and checks a catalogue file; `why` says what is wrong.
pub fn parse(a: std.mem.Allocator, text: []const u8, why: *[]const u8) ![]const App {
    var diag: cfg.json.Diagnostic = .{};
    const file = cfg.json.parse(File, a, text, &diag) catch |err| {
        if (err == error.OutOfMemory) return err;
        why.* = if (diag.key.len > 0)
            try std.fmt.allocPrint(a, "{s}: {s}", .{ diag.key, diag.message() })
        else
            diag.message();
        return error.InvalidCatalogue;
    };
    if (file.apps.len > max_apps) {
        why.* = "apps: too many";
        return error.InvalidCatalogue;
    }
    for (file.apps, 0..) |*x, i| if (!valid(x, file.apps[0..i])) {
        why.* = try std.fmt.allocPrint(a, "apps.{d}: invalid or repeated", .{i});
        return error.InvalidCatalogue;
    };
    return file.apps;
}

fn valid(x: *const App, before: []const App) bool {
    if (!launchpad.validName(x.name) or !launchpad.validArgv(x.command())) return false;
    if (x.description) |d| if (!launchpad.clean(d)) return false;
    for (x.keywords) |k| if (!launchpad.clean(k)) return false;
    for (x.categories) |k| if (k.len == 0 or k.len > 64 or !launchpad.clean(k)) return false;
    for (before) |o| if (std.mem.eql(u8, o.name, x.name)) return false;
    return true;
}

/// Where a catalogue file may be, the user's first. Caller owns them
/// (allocated with `a`).
pub fn paths(a: std.mem.Allocator, environ: std.process.Environ) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const options: xdg.Options = .{ .environ = environ, .uid = 0 };
    if (xdg.toolPath(a, .config, "venomx", file_name, options)) |user|
        try out.append(a, user)
    else |err| if (err != error.NoHome) return err;
    try out.appendSlice(a, try xdg.configDirs(a, "venomx", file_name, options));
    return out.items;
}

pub const Loaded = union(enum) { ok: []const App, failure: []const u8 };

/// The catalogue: the first of `files` that exists, else the built-in one.
/// A file that exists but does not read or parse is a failure naming it.
/// Results are allocated with `a` (an arena).
pub fn loadFrom(a: std.mem.Allocator, files: []const []const u8) !Loaded {
    for (files) |path| {
        const text = switch (try readFile(a, path)) {
            .missing => continue,
            .failed => return .{
                .failure = try std.fmt.allocPrint(a, "{s} cannot be read", .{path}),
            },
            .ok => |x| x,
        };
        var why: []const u8 = "";
        const apps = parse(a, text, &why) catch |err| {
            if (err == error.OutOfMemory) return err;
            return .{ .failure = try std.fmt.allocPrint(a, "{s}: {s}", .{ path, why }) };
        };
        return .{ .ok = apps };
    }
    var why: []const u8 = "";
    return .{ .ok = try parse(a, builtin_text, &why) };
}

pub fn load(a: std.mem.Allocator, environ: std.process.Environ) !Loaded {
    return loadFrom(a, try paths(a, environ));
}

const Read = union(enum) { missing, failed, ok: []u8 };

fn readFile(a: std.mem.Allocator, path: []const u8) !Read {
    const z = try a.dupeSentinel(u8, path, 0);
    defer a.free(z);
    const fd = c.open(z, .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (fd < 0)
        return if (std.posix.errno(fd) == .NOENT or std.posix.errno(fd) == .NOTDIR)
            .missing
        else
            .failed;
    defer _ = c.close(fd);
    var text: std.ArrayList(u8) = .empty;
    var buf: [16384]u8 = undefined;
    while (true) {
        const n = c.read(fd, &buf, buf.len);
        if (n < 0) return .failed;
        if (n == 0) break;
        if (text.items.len + @as(usize, @intCast(n)) > max_bytes) return .failed;
        try text.appendSlice(a, buf[0..@intCast(n)]);
    }
    return .{ .ok = text.items };
}

const testing = std.testing;

test "the built-in catalogue parses and names its programs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const loaded = try loadFrom(arena.allocator(), &.{});
    try testing.expect(loaded.ok.len > 0);
    for (loaded.ok) |x| try testing.expectEqualStrings(x.name, x.command()[0]);
}

test "the first file found replaces the catalogue, and an empty one empties it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const base = try tmp.dir.realPathFileAlloc(testing.io, ".", a);
    const user = try std.fs.path.join(a, &.{ base, "user.json" });
    const system = try std.fs.path.join(a, &.{ base, "system.json" });
    try tmp.dir.writeFile(
        testing.io,
        .{
            .sub_path = "system.json",
            .data = "{ \"apps\": [ { \"name\": \"notes\", \"argv\": [\"nvim\", \"~/notes\"] } ] }",
        },
    );

    const sys = try loadFrom(a, &.{ user, system });
    try testing.expectEqual(@as(usize, 1), sys.ok.len);
    try testing.expectEqualStrings("nvim", sys.ok[0].command()[0]);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "user.json", .data = "{ \"apps\": [] }" });
    try testing.expectEqual(@as(usize, 0), (try loadFrom(a, &.{ user, system })).ok.len);
    try tmp.dir.writeFile(
        testing.io,
        .{
            .sub_path = "user.json",
            .data = "{ \"apps\": [ { \"name\": \"x\" }, { \"name\": \"x\" } ] }",
        },
    );

    try testing.expect(std.mem.indexOf(u8, (try loadFrom(a, &.{user})).failure, "apps.1") != null);
    try tmp.dir.writeFile(
        testing.io,
        .{ .sub_path = "user.json", .data = "{ \"apps\": [ { \"nmae\": \"x\" } ] }" },
    );

    try testing.expect((try loadFrom(a, &.{user})) == .failure);
}

test "categories are read, checked and carried by every built-in app" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ((try loadFrom(a, &.{})).ok) |x| try testing.expect(x.categories.len > 0);

    var why: []const u8 = "";
    const apps = try parse(a, "{ \"apps\": [ { \"name\": \"x\", \"categories\": [\"Monitor\"] } ] }", &why);
    try testing.expectEqualStrings("Monitor", apps[0].categories[0]);
    try testing.expectError(
        error.InvalidCatalogue,
        parse(a, "{ \"apps\": [ { \"name\": \"x\", \"categories\": [\"\"] } ] }", &why),
    );
}
