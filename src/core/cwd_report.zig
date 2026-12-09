//! The working directory a pane's program reports (OSC 7 or a bare path),
//! as `Vt.pwd` returns it. Shared by the screen (the title line) and the
//! server (`pane.list`, `cwd_from`). It is untrusted text from the pane.

const std = @import("std");

/// A reported working directory: the URI host (empty for a bare path) and the
/// percent-decoded path.
pub const Cwd = struct { host: []const u8, path: []const u8 };

/// `raw` as `Vt.pwd` returns it. A `file://host/path` URI is split and its path percent-decoded
/// into `buf` (at least `raw.len` bytes); a `kitty-shell-cwd://` path is taken verbatim
/// (kitty sends it unencoded, so no percent-decoding and no `?`/`#` cut). A string that starts with
/// `/` is a bare path,
/// used as is. Anything else (another scheme, a relative path) has no cwd.
pub fn parse(raw: []const u8, buf: []u8) ?Cwd {
    const schemes = [_][]const u8{ "file://", "kitty-shell-cwd://" };
    const scheme = for (schemes) |sc| {
        if (std.ascii.startsWithIgnoreCase(raw, sc)) break sc;
    } else return if (raw.len > 0 and raw[0] == '/') .{ .host = "", .path = raw } else null;
    const rest = raw[scheme.len..];
    const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return null;
    var encoded = rest[slash..];
    if (std.mem.eql(u8, scheme, "kitty-shell-cwd://")) {
        const n = @min(encoded.len, buf.len);
        @memcpy(buf[0..n], encoded[0..n]);
        return .{ .host = rest[0..slash], .path = buf[0..n] };
    }
    if (std.mem.indexOfAny(u8, encoded, "?#")) |end| encoded = encoded[0..end];
    var n: usize = 0;
    var i: usize = 0;
    while (i < encoded.len and n < buf.len) : (n += 1) {
        if (encoded[i] == '%' and
            i + 2 < encoded.len and
            hex(encoded[i + 1]) != null and
            hex(encoded[i + 2]) != null)
        {
            buf[n] = hex(encoded[i + 1]).? << 4 | hex(encoded[i + 2]).?;
            i += 3;
        } else {
            buf[n] = encoded[i];
            i += 1;
        }
    }
    return .{ .host = rest[0..slash], .path = buf[0..n] };
}

fn hex(c: u8) ?u8 {
    return std.fmt.charToDigit(c, 16) catch null;
}

/// A reported host names this machine: empty, `localhost` or `local_host`
/// (the hostname), case-insensitive.
pub fn isLocal(host: []const u8, local_host: []const u8) bool {
    return host.len == 0 or
        std.ascii.eqlIgnoreCase(host, "localhost") or
        (local_host.len > 0 and std.ascii.eqlIgnoreCase(host, local_host));
}

/// The path of `raw` when it names this host, allocated from `a`; null when
/// unset, unparsable or another host's.
pub fn local(a: std.mem.Allocator, raw: ?[]const u8, local_host: []const u8) !?[]const u8 {
    const r = raw orelse return null;
    const buf = try a.alloc(u8, r.len);
    defer a.free(buf);
    const cwd = parse(r, buf) orelse return null;
    if (!isLocal(cwd.host, local_host) or cwd.path.len == 0) return null;
    return try a.dupe(u8, cwd.path);
}

/// Interactive shells: a pane running one of these follows its `cd` across
/// a relaunch.
const shells = [_][]const u8{
    "sh",
    "bash",
    "zsh",
    "fish",
    "dash",
    "ksh",
    "mksh",
    "oksh",
    "yash",
    "tcsh",
    "csh",
    "nu",
    "elvish",
    "xonsh",
    "ion",
    "osh",
    "ysh",
    "pwsh",
};

/// Whether `argv` starts an interactive shell: one word naming a known shell
/// or `login_shell` (the server's `$SHELL`) by its file name (a login
/// shell's leading `-` ignored), followed only by `-l`, `--login` or `-i`.
pub fn isShell(argv: []const []const u8, login_shell: ?[]const u8) bool {
    if (argv.len == 0) return false;
    for (argv[1..]) |x| if (!(std.mem.eql(u8, x, "-l") or std.mem.eql(
        u8,
        x,
        "--login",
    ) or std.mem.eql(u8, x, "-i"))) return false;
    const name = std.mem.trimStart(u8, std.fs.path.basename(argv[0]), "-");
    if (name.len == 0) return false;
    for (shells) |x| if (std.mem.eql(u8, x, name)) return true;
    const own = login_shell orelse return false;
    return std.mem.eql(u8, std.fs.path.basename(own), name);
}

/// The working directory of process `pid`, allocated from `a`; null when
/// the platform has no source (only Linux has one), the process is gone, or
/// its directory was removed.
pub fn processCwd(a: std.mem.Allocator, pid: std.c.pid_t) !?[]const u8 {
    if (@import("builtin").os.tag != .linux) return null;
    var path: [32]u8 = undefined;
    const link = std.fmt.bufPrintSentinel(&path, "/proc/{d}/cwd", .{pid}, 0) catch return null;
    var buf: [std.posix.PATH_MAX]u8 = undefined;
    const n = std.c.readlink(link, &buf, buf.len);
    if (n <= 0 or @as(usize, @intCast(n)) >= buf.len) return null;
    const dir = buf[0..@intCast(n)];
    if (dir[0] != '/' or std.mem.endsWith(u8, dir, " (deleted)")) return null;
    return try a.dupe(u8, dir);
}

test "only a report naming this host has a local cwd" {
    const t = std.testing;
    const cases = [_]struct { raw: ?[]const u8, want: ?[]const u8 }{
        .{ .raw = "file:///tmp", .want = "/tmp" },
        .{ .raw = "file://box/tmp/a%20b", .want = "/tmp/a b" },
        .{ .raw = "file://BOX/srv", .want = "/srv" },
        .{ .raw = "file://localhost/srv", .want = "/srv" },
        .{ .raw = "kitty-shell-cwd://box/srv", .want = "/srv" },
        .{ .raw = "/home/u", .want = "/home/u" },
        .{ .raw = "file://other/tmp", .want = null },
        .{ .raw = "kitty-shell-cwd://other/tmp", .want = null },
        .{ .raw = "https://box/tmp", .want = null },
        .{ .raw = "relative", .want = null },
        .{ .raw = null, .want = null },
    };
    for (cases) |c| {
        const got = try local(t.allocator, c.raw, "box");
        defer if (got) |x| t.allocator.free(x);
        if (c.want) |w| try t.expectEqualStrings(w, got.?) else try t.expect(got == null);
    }
    // No hostname known: only an empty host or localhost is local.
    try t.expect(isLocal("", ""));
    try t.expect(isLocal("LocalHost", ""));
    try t.expect(!isLocal("box", ""));
}

test "only a plain or login shell argv is a shell" {
    const t = std.testing;
    try t.expect(isShell(&.{"/bin/zsh"}, null));
    try t.expect(isShell(&.{"-bash"}, null));
    try t.expect(isShell(&.{ "/usr/bin/fish", "-l" }, null));
    try t.expect(isShell(&.{"/opt/x/myshell"}, "/opt/x/myshell"));
    try t.expect(!isShell(&.{"/opt/x/myshell"}, "/bin/zsh"));
    try t.expect(!isShell(&.{ "bash", "-c", "make" }, null));
    try t.expect(!isShell(&.{"claude"}, "/bin/zsh"));
    try t.expect(!isShell(&.{}, null));
}

test "a live process has a cwd" {
    if (@import("builtin").os.tag != .linux) return error.SkipZigTest;
    const got = (try processCwd(std.testing.allocator, std.c.getpid())).?;
    defer std.testing.allocator.free(got);
    try std.testing.expect(got[0] == '/');
}
