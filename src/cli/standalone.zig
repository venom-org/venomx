//! Standalone entry point, client side: `venomx` / `venomx new`,
//! the selector-less `attach` choice and the last-used session file. Every
//! effect is an ordinary server verb sent through a normal connection; the
//! only server-side policy here is starting an on-demand server the way the
//! lifecycle module does, with `--origin interactive`.

const std = @import("std");
const c = std.c;
const state_file = @import("../core/root.zig").state_file;
const server_name = @import("../core/root.zig").server_name;
const Value = std.json.Value;
const eq = std.mem.eql;

/// Client-side settings read from the persisted config (restart-only for the
/// server; the client reads them only when it needs them).
pub const Settings = struct {
    interactive_start: bool = true,
    startup_timeout_ms: u32 = 5000,
    /// "exit" or "next".
    on_session_end: []const u8 = "exit",
};

/// What `new` needs from the binary that it cannot build itself: the config
/// store (owned by main) and the on-demand server launcher.
pub const Host = struct {
    ptr: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        settings: *const fn (*anyopaque, std.mem.Allocator, std.process.Environ) anyerror!Settings,
        /// Fork the on-demand candidate on the absolute `socket`.
        launch: *const fn (
            *anyopaque,
            std.mem.Allocator,
            []const u8,
            std.process.Environ,
        ) anyerror!void,
        /// Observe the candidate; true once it failed (the winner of a race
        /// is absorbed as not failed).
        failed: *const fn (*anyopaque) anyerror!bool,
    };
};

// ------------------------------------------------------------ argv shim

/// Command-line forms the shared parser does not have: bare
/// `venomx` (optionally with only `--server`, `--socket`, `--config` or
/// `--json`) means `new --join=true`. The same options before a command go
/// after its first word, so the forms below hold for it too. Inside
/// `new`, `-A`, `-d` and bare `--nested` are the boolean flags and a
/// trailing `-- program args...` becomes `--argv=<json>`. Everything else
/// is passed through unchanged to the generated parser.
pub fn rewriteArgs(a: std.mem.Allocator, argv: []const []const u8) ![]const []const u8 {
    const lead = leading(argv);
    if (lead > 0 and lead < argv.len and argv[lead].len > 0 and argv[lead][0] != '-') {
        const rest = try rewriteArgs(a, argv[lead..]);
        const out = try a.alloc([]const u8, argv.len - argv[lead..].len + rest.len);
        out[0] = rest[0];
        @memcpy(out[1..][0..lead], argv[0..lead]);
        @memcpy(out[1 + lead ..], rest[1..]);
        return out;
    }

    if (lead == argv.len) {
        const out = try a.alloc([]const u8, argv.len + 2);
        out[0] = "new";
        out[1] = "--join=true";
        @memcpy(out[2..], argv);
        return out;
    }

    // Bare `launchpad` (flags only) is `launchpad menu`.
    if (argv.len >= 1 and
        eq(u8, argv[0], "launchpad") and
        (argv.len == 1 or std.mem.startsWith(u8, argv[1], "-")))
    {
        const out = try a.alloc([]const u8, argv.len + 1);
        out[0] = "launchpad";
        out[1] = "menu";
        @memcpy(out[2..], argv[1..]);
        return out;
    }

    // `launchpad run <id>` is `launchpad run --id=<id>`.
    if (argv.len >= 3 and
        eq(u8, argv[0], "launchpad") and
        eq(u8, argv[1], "run") and
        !std.mem.startsWith(u8, argv[2], "-"))
    {
        const out = try a.alloc([]const u8, argv.len);
        out[0] = "launchpad";
        out[1] = "run";
        out[2] = try std.fmt.allocPrint(a, "--id={s}", .{argv[2]});
        @memcpy(out[3..], argv[3..]);
        return out;
    }

    // Only a leading `new` command is rewritten.
    if (argv.len == 0 or !eq(u8, argv[0], "new")) return argv;
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(a, "new");
    var i: usize = 1;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (eq(u8, arg, "--")) {
            const rest = argv[i + 1 ..];
            if (rest.len > 0)
                try out.append(
                    a,
                    try std.fmt.allocPrint(a, "--argv={f}", .{std.json.fmt(rest, .{})}),
                );
            break;
        }
        if (eq(u8, arg, "-A")) {
            try out.append(a, "--attach-existing=true");
        } else if (eq(u8, arg, "-d")) {
            try out.append(a, "--detached=true");
        } else if (eq(u8, arg, "-Ad") or eq(u8, arg, "-dA")) {
            try out.append(a, "--attach-existing=true");
            try out.append(a, "--detached=true");
        } else if (eq(u8, arg, "--nested")) {
            try out.append(a, "--nested=true");
        } else try out.append(a, arg);
    }

    return out.items;
}

/// How many arguments at the start are options of bare `venomx`, with their
/// values.
fn leading(argv: []const []const u8) usize {
    var i: usize = 0;
    next: while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (eq(u8, arg, "--json")) continue;
        for ([_][]const u8{ "--server", "--socket", "--config" }) |option| {
            if (!std.mem.startsWith(u8, arg, option)) continue;
            if (arg.len > option.len and arg[option.len] == '=') continue :next;
            if (arg.len == option.len and i + 1 < argv.len) {
                i += 1;
                continue :next;
            }
        }
        break;
    }
    return i;
}

// ------------------------------------------------------------ defaults

/// `$SHELL` if absolute and executable, else the password database's login
/// shell, else /bin/sh.
pub fn defaultShell(a: std.mem.Allocator, environ: std.process.Environ) ![]const u8 {
    if (environ.getPosix("SHELL")) |sh| if (executable(a, sh)) return a.dupe(u8, sh);
    if (getpwuid(c.getuid())) |pw| if (pw.shell) |s| {
        const sh = std.mem.span(s);
        if (executable(a, sh)) return a.dupe(u8, sh);
    };
    return "/bin/sh";
}

fn executable(a: std.mem.Allocator, path: []const u8) bool {
    if (!std.fs.path.isAbsolute(path) or path.len >= std.posix.PATH_MAX) return false;
    const z = a.dupeSentinel(u8, path, 0) catch return false;
    defer a.free(z);
    return c.access(z, c.X_OK) == 0;
}

/// The argv that starts `shell` as a login shell, with
/// `program` naming the file: `/bin/zsh` runs as `-zsh`.
pub fn loginArgv(a: std.mem.Allocator, shell: []const u8) ![]const []const u8 {
    const out = try a.alloc([]const u8, 1);
    out[0] = try std.fmt.allocPrint(a, "-{s}", .{std.fs.path.basename(shell)});
    return out;
}

/// Basename of `cwd`, `/` gives `root`, truncated to 128 UTF-8 bytes on a
/// code point boundary. Control characters (which resource names reject)
/// become `_`.
pub fn defaultName(a: std.mem.Allocator, cwd: []const u8) ![]const u8 {
    const trimmed = std.mem.trimEnd(u8, cwd, "/");
    if (trimmed.len == 0) return "root";
    var base = std.fs.path.basename(trimmed);
    if (base.len > 128) {
        var end: usize = 128;
        while (end > 0 and (base[end] & 0xc0) == 0x80) end -= 1;
        base = base[0..end];
    }
    if (!std.unicode.utf8ValidateSlice(base)) return "root";
    const out = try a.dupe(u8, base);
    for (out) |*ch| if (ch.* < 32 or ch.* == 127) {
        ch.* = '_';
    };
    return out;
}

pub fn currentDir(a: std.mem.Allocator) ![]const u8 {
    var buf: [std.posix.PATH_MAX]u8 = undefined;
    if (c.getcwd(&buf, buf.len) == null) return error.NoCwd;
    return a.dupe(u8, std.mem.sliceTo(&buf, 0));
}

// ------------------------------------------------------------ last session

pub const Last = struct { epoch: []const u8, session: []const u8 };

/// `$XDG_STATE_HOME/venomx/last-session-<key>.json`, else
/// `$HOME/.local/state/...`: one file per server, by its `socket`. Null
/// without a state directory or when the socket's directory is gone.
pub fn lastPath(
    a: std.mem.Allocator,
    environ: std.process.Environ,
    socket: []const u8,
) !?[]const u8 {
    const absolute = server_name.absoluteSocket(a, socket) catch |err|
        return if (err == error.OutOfMemory) err else null;
    const key = server_name.socketKey(absolute);
    const name = try std.fmt.allocPrint(a, "last-session-{s}.json", .{key[0..16]});
    return state_file.path(a, environ, name);
}

/// Bounded read; any malformed or oversized file reads as absent.
pub fn readLast(
    a: std.mem.Allocator,
    environ: std.process.Environ,
    socket: []const u8,
) !?Last {
    const path = (try lastPath(a, environ, socket)) orelse return null;
    const bytes = try state_file.read(a, path, 1024) orelse return null;
    const parsed = std.json.parseFromSliceLeaky(
        Value,
        a,
        std.mem.trim(u8, bytes, " \n"),
        .{},
    ) catch return null;
    if (parsed != .object) return null;
    const epoch = parsed.object.get("epoch") orelse return null;
    const session = parsed.object.get("session") orelse return null;
    if (epoch != .string or session != .string) return null;
    return .{ .epoch = epoch.string, .session = session.string };
}

/// Best effort: private directory and file, written whole then renamed.
pub fn writeLast(
    a: std.mem.Allocator,
    environ: std.process.Environ,
    socket: []const u8,
    epoch: []const u8,
    session: []const u8,
) void {
    writeLastFallible(a, environ, socket, epoch, session) catch {};
}

fn writeLastFallible(
    a: std.mem.Allocator,
    environ: std.process.Environ,
    socket: []const u8,
    epoch: []const u8,
    session: []const u8,
) !void {
    const path = (try lastPath(a, environ, socket)) orelse return;
    const body = try std.fmt.allocPrint(
        a,
        "{f}\n",
        .{std.json.fmt(.{ .epoch = epoch, .session = session }, .{})},
    );
    try state_file.write(path, body);
}

// ------------------------------------------------------------ choosing

/// Session IDs are `s<n>`; a higher n is more recently created.
fn number(id: []const u8) ?u64 {
    if (id.len < 2 or id[0] != 's') return null;
    return std.fmt.parseInt(u64, id[1..], 10) catch null;
}

/// Selector-less attach: the last-attached session if it still
/// exists on this server (same epoch), else the most recently created one,
/// skipping `exclude`.
pub fn choose(
    sessions: []const Value,
    last: ?Last,
    epoch: []const u8,
    exclude: ?[]const u8,
) ?[]const u8 {
    if (last) |l| if (eq(u8, l.epoch, epoch)) for (sessions) |s| {
        const id = s.object.get("session").?.string;
        if ((exclude != null and eq(u8, exclude.?, id))) continue;
        if (eq(u8, id, l.session)) return id;
    };
    var best: ?[]const u8 = null;
    var best_n: u64 = 0;
    for (sessions) |s| {
        const id = s.object.get("session").?.string;
        if ((exclude != null and eq(u8, exclude.?, id))) continue;
        const n = number(id) orelse continue;
        if (best == null or n > best_n) {
            best = id;
            best_n = n;
        }
    }
    return best;
}

test "standalone: argv shim" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bare = try rewriteArgs(a, &.{});
    try t.expectEqual(@as(usize, 2), bare.len);
    try t.expectEqualStrings("new", bare[0]);
    try t.expectEqualStrings("--join=true", bare[1]);
    const sock = try rewriteArgs(a, &.{ "--socket", "/x", "--json" });
    try t.expectEqualStrings("new", sock[0]);
    try t.expectEqualStrings("/x", sock[3]);
    const named = try rewriteArgs(a, &.{ "--server", "work", "--config=/c.json" });
    try t.expectEqualStrings("--join=true", named[1]);
    try t.expectEqual(@as(usize, 5), named.len);
    const lead = try rewriteArgs(a, &.{ "--server", "work", "new", "-d", "--", "htop" });
    for ([_][]const u8{ "new", "--server", "work", "--detached=true", "--argv=[\"htop\"]" }, lead) |want, got|
        try t.expectEqualStrings(want, got);
    const verb = try rewriteArgs(a, &.{ "--server=work", "session", "list" });
    for ([_][]const u8{ "session", "--server=work", "list" }, verb) |want, got|
        try t.expectEqualStrings(want, got);
    const help = try rewriteArgs(a, &.{"--help"});
    try t.expectEqualStrings("--help", help[0]);
    const n = try rewriteArgs(
        a,
        &.{ "new", "-A", "--name", "work", "-d", "--nested", "--", "htop", "-d", "5" },
    );
    try t.expectEqualStrings("--attach-existing=true", n[1]);
    try t.expectEqualStrings("--detached=true", n[4]);
    try t.expectEqualStrings("--nested=true", n[5]);
    try t.expectEqualStrings("--argv=[\"htop\",\"-d\",\"5\"]", n[6]);
    const other = try rewriteArgs(a, &.{ "session", "list" });
    try t.expectEqualStrings("session", other[0]);
}

test "standalone: login argv is the shell's basename after a dash" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const argv = try loginArgv(arena.allocator(), "/usr/bin/zsh");
    try t.expectEqual(@as(usize, 1), argv.len);
    try t.expectEqualStrings("-zsh", argv[0]);
}

test "standalone: default names" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("root", try defaultName(a, "/"));
    try t.expectEqualStrings("venomx", try defaultName(a, "/home/u/src/venomx"));
    try t.expectEqualStrings("venomx", try defaultName(a, "/home/u/src/venomx/"));
    var long_buf: [141]u8 = undefined;
    long_buf[0] = '/';
    for (0..70) |i| @memcpy(long_buf[1 + 2 * i ..][0..2], "\xc3\xa9");
    const long: []const u8 = &long_buf; // 140 name bytes; truncation keeps whole code points
    const name = try defaultName(a, long);
    try t.expectEqual(@as(usize, 128), name.len);
    try t.expect(std.unicode.utf8ValidateSlice(name));
    try t.expectEqualStrings("a_b", try defaultName(a, "/a\x01b"));
}

test "standalone: choosing a session" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try std.json.parseFromSliceLeaky(
        Value,
        a,
        "[{\"session\":\"s2\",\"name\":\"\"},{\"session\":\"s10\",\"name\":\"\"}," ++
            "{\"session\":\"s3\",\"name\":\"\"}]",
        .{},
    );
    const items = list.array.items;
    try t.expectEqualStrings("s10", choose(items, null, "e1", null).?);
    try t.expectEqualStrings(
        "s3",
        choose(items, .{ .epoch = "e1", .session = "s3" }, "e1", null).?,
    );
    // A stale epoch is ignored.
    try t.expectEqualStrings(
        "s10",
        choose(items, .{ .epoch = "e0", .session = "s3" }, "e1", null).?,
    );
    try t.expectEqualStrings("s3", choose(items, null, "e1", "s10").?);
    try t.expectEqual(@as(?[]const u8, null), choose(items[0..0], null, "e1", null));
}

const Passwd = extern struct {
    name: ?[*:0]const u8,
    passwd: ?[*:0]const u8,
    uid: c.uid_t,
    gid: c.gid_t,
    gecos: ?[*:0]const u8,
    dir: ?[*:0]const u8,
    shell: ?[*:0]const u8,
};

extern "c" fn getpwuid(uid: c.uid_t) ?*const Passwd;
