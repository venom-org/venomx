//! venomx's CLI output, drawn by venom-std's shared renderers: `--version`
//! and the `doctor` report in venomx's section order. `--help` and errors are
//! drawn by the generated CLI once `main` hands it a look.

const std = @import("std");
const cli = @import("cli");
const info = @import("build_options");
const screens = cli.screens;

pub const version = info.version;

/// One line on what venomx is: the `--version`, `--help` and `doctor` caption.
pub const description = @import("../manifest.zig").tool_summary;

/// The palette with venomx's signal, orange: bright yellow (11) in 16 colours.
pub const palette = screens.Palette.ansi16(.{ .index = 11 });

/// The look for output on `fd`: fang and colour only on a terminal without
/// `NO_COLOR`.
pub fn look(env: *const std.process.Environ.Map, fd: std.c.fd_t) screens.Look {
    return screens.Look.detect(env, std.c.isatty(fd) == 1, palette);
}

/// doctor's sections, in order, by check id prefix.
pub const sections = [_]screens.Section{
    .{ .title = "DAEMON", .prefixes = &.{ "daemon", "runtime", "schema" } },
    .{
        .title = "CONFIG",
        .prefixes = &.{ "config", "keys", "status", "notify", "floats", "rules" },
    },
    .{
        .title = "PANES",
        .prefixes = &.{
            "resources",
            "panes",
            "process",
            "spawn",
            "run",
            "capture_rows",
            "pane_stream",
            "attach",
        },
    },
    .{ .title = "RECOVERY", .prefixes = &.{"recovery"} },
    .{ .title = "GRANTS", .prefixes = &.{"grants"} },
    .{ .title = "EVENTS", .prefixes = &.{"events"} },
};

// ---------------------------------------------------------------- argv

/// What the screens here take over from the generated CLI.
pub const Request = union(enum) {
    /// `--version`, alone or with `--short` or `--json`.
    version: screens.VersionMode,
    /// A human `doctor`: the arguments to run it with `--json`, and
    /// whether `--verbose` was given.
    doctor: struct { args: []const []const u8, verbose: bool },
};

/// The command's verb: the first argument that is not an option, skipping
/// the values of `--socket` and `--server`.
fn verbOf(args: []const []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--socket") or std.mem.eql(u8, args[i], "--server")) {
            i += 1;
        } else if (!std.mem.startsWith(u8, args[i], "-")) return args[i];
    }
    return null;
}

pub fn classify(a: std.mem.Allocator, args: []const []const u8) !?Request {
    var version_flag = false;
    var short = false;
    var json = false;
    var other = false;
    for (args) |x| {
        if (std.mem.eql(u8, x, "--version"))
            version_flag = true
        else if (std.mem.eql(u8, x, "--short"))
            short = true
        else if (std.mem.eql(u8, x, "--json"))
            json = true
        else
            other = true;
    }
    if (version_flag and
        !other) return .{ .version = if (json) .json else if (short) .short else .auto };
    const verb = verbOf(args) orelse return null;
    if (!std.mem.eql(u8, verb, "doctor")) return null;
    var out: std.ArrayList([]const u8) = .empty;
    var verbose = false;
    for (args) |x| {
        if (std.mem.startsWith(u8, x, "--json") or
            std.mem.eql(u8, x, "--help") or
            std.mem.eql(u8, x, "-h")) return null;
        if (std.mem.eql(u8, x, "--verbose")) verbose = true else try out.append(a, x);
    }
    try out.append(a, "--json");
    return .{ .doctor = .{ .args = out.items, .verbose = verbose } };
}

// ---------------------------------------------------------------- --version

pub fn writeVersion(w: *std.Io.Writer, lk: screens.Look, mode: screens.VersionMode) !void {
    try screens.writeVersion(w, lk, .{
        .name = "venomx",
        .version = version,
        .description = description,
        .branch = info.branch,
        .commit = info.commit,
        .date = info.date,
    }, mode);
}

// ---------------------------------------------------------------- doctor

/// Draws what `doctor --json` printed: the report, or the error it failed
/// with. Returns the exit code.
pub fn writeDoctor(
    a: std.mem.Allocator,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    out_look: screens.Look,
    err_look: screens.Look,
    home: ?[]const u8,
    verbose: bool,
    captured: []const u8,
) !u8 {
    const parsed = std.json.parseFromSliceLeaky(
        std.json.Value,
        a,
        std.mem.trim(u8, captured, " \r\n"),
        .{},
    ) catch {
        try out.writeAll(captured);
        return 1;
    };
    if (parsed == .object)
        if (parsed.object.get("error")) |e| return writeFailure(err, err_look, home, e);
    const items = screens.parseDoctor(a, parsed) catch {
        try out.writeAll(captured);
        return 1;
    };
    try screens.writeDoctor(
        out,
        out_look,
        .{
            .name = "venomx",
            .version = version,
            .description = description,
            .sections = &sections,
            .items = items,
            .home = home,
            .verbose = verbose,
        },
    );
    return screens.exitCode(items);
}

fn writeFailure(w: *std.Io.Writer, lk: screens.Look, home: ?[]const u8, e: std.json.Value) !u8 {
    const s = struct {
        fn get(v: ?std.json.Value, key: []const u8) ?[]const u8 {
            const obj = v orelse return null;
            if (obj != .object) return null;
            const x = obj.object.get(key) orelse return null;
            return if (x == .string) x.string else null;
        }
    }.get;
    const code = s(e, "code") orelse "internal";
    const data = if (e == .object) e.object.get("data") else null;
    try screens.writeError(
        w,
        lk,
        .{
            .title = s(e, "message") orelse code,
            .code = code,
            .path = s(data, "path"),
            .why = s(data, "why"),
            .fix = s(data, "fix") orelse "",
            .home = home,
        },
    );
    return screens.errorExit(code);
}

const testing = std.testing;

test "classify: --version alone or with --short/--json, a human doctor, else the generated CLI" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqual(screens.VersionMode.auto, (try classify(a, &.{"--version"})).?.version);
    try testing.expectEqual(
        screens.VersionMode.short,
        (try classify(a, &.{ "--short", "--version" })).?.version,
    );
    try testing.expectEqual(
        screens.VersionMode.json,
        (try classify(a, &.{ "--json", "--version" })).?.version,
    );
    try testing.expect((try classify(a, &.{ "doctor", "--version" })).? != .version);
    try testing.expect(try classify(a, &.{"ping"}) == null);
    const d = (try classify(a, &.{ "--socket", "x", "doctor", "--verbose" })).?.doctor;
    try testing.expect(d.verbose);
    try testing.expectEqual(@as(usize, 4), d.args.len);
    try testing.expectEqualStrings("--json", d.args[3]);
    try testing.expect(try classify(a, &.{ "doctor", "--json" }) == null);
    try testing.expect(try classify(a, &.{ "doctor", "--help" }) == null);
    try testing.expect(try classify(a, &.{ "attach", "doctor" }) == null);
}

test "doctor: venomx's sections in order, ok ones folded, a warning with its fix, the exit code" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const captured =
        \\{"status":0,"checks":[{"id":"events.log","status":"ok","message":"m","fix":"x"},
        \\{"id":"recovery.store","status":"ok","message":"m","fix":"x"},{"id":"daemon.lifetime","status":"ok","message":"m","fix":"x"},
        \\{"id":"keys.prefix","status":"warn","message":"prefix is an ordinary key","fix":"venomx config set --key=keys.prefix --value='\"ctrl+b\"'"},
        \\{"id":"panes.stuck","status":"ok","message":"m","fix":"x"},{"id":"grants.audit","status":"ok","message":"m","fix":"x"}]}
    ;
    var buf: [4096]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var ebuf: [256]u8 = undefined;
    var ew: std.Io.Writer = .fixed(&ebuf);
    const plain: screens.Look = .{ .tty = false };
    try testing.expectEqual(
        @as(u8, 0),
        try writeDoctor(arena.allocator(), &w, &ew, plain, plain, null, false, captured),
    );
    const got = w.buffered();
    try testing.expect(std.mem.startsWith(u8, got, "venomx " ++ version ++ " doctor\n"));
    var at: usize = 0;
    for ([_][]const u8{ "DAEMON", "CONFIG", "PANES", "RECOVERY", "GRANTS", "EVENTS" }) |title| {
        const i = std.mem.indexOfPos(u8, got, at, title).?;
        at = i;
    }
    try testing.expect(std.mem.indexOf(u8, got, "daemon.lifetime") == null);
    try testing.expect(std.mem.indexOf(u8, got, "▲ keys.prefix") != null);
    try testing.expect(std.mem.indexOf(u8, got, "fix   venomx config set") != null);
    try testing.expect(std.mem.indexOf(u8, got, "fix   x") == null);
    try testing.expect(std.mem.indexOf(u8, got, "OTHER") == null);
}

test "doctor: an error answer is the ✕ screen with its class exit code" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var ebuf: [512]u8 = undefined;
    var ew: std.Io.Writer = .fixed(&ebuf);
    const plain: screens.Look = .{ .tty = false };
    const code = try writeDoctor(arena.allocator(), &w, &ew, plain, plain, null, false,
        \\{"error":{"code":"unavailable.not_running","message":"No server","data":{"fix":"venomx serve"}}}
    );
    try testing.expectEqual(@as(u8, 6), code);
    try testing.expect(std.mem.startsWith(u8, ew.buffered(), "✕ No server"));
    try testing.expect(
        std.mem.indexOf(u8, ew.buffered(), "code unavailable.not_running · exit 6") != null,
    );
}

test "--version: one line piped, JSON without decoration" {
    var buf: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try writeVersion(&w, .{ .tty = false }, .auto);
    try testing.expect(std.mem.startsWith(u8, w.buffered(), "venomx " ++ version));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, w.buffered(), "\n"));
    w = .fixed(&buf);
    try writeVersion(&w, .{ .tty = false }, .json);
    try testing.expect(
        std.mem.startsWith(
            u8,
            w.buffered(),
            "{\"name\":\"venomx\",\"version\":\"" ++ version ++ "\"",
        ),
    );
    try testing.expect(std.mem.indexOf(u8, w.buffered(), "\x1b") == null);
}
