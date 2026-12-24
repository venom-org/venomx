//! What tells one server from another: its name, and the key of the state
//! files it does not share. A server's name is its socket's file name in the
//! runtime directory; `venomx` is the default server.

const std = @import("std");
const xdg = @import("xdg");

pub const default = "venomx";
pub const suffix = ".sock";

/// The name of the server on the absolute `socket`; null for a socket
/// elsewhere, which only its path selects. A slice of `socket`.
pub fn of(
    a: std.mem.Allocator,
    socket: []const u8,
    environ: std.process.Environ,
) error{OutOfMemory}!?[]const u8 {
    const own = xdg.serverSocket(
        a,
        default,
        default,
        .{ .environ = environ, .uid = std.c.getuid() },
    ) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    defer a.free(own);
    const dir = std.fs.path.dirname(socket) orelse return null;
    if (!std.mem.eql(u8, dir, std.fs.path.dirname(own).?)) return null;
    return fromFile(std.fs.path.basename(socket));
}

/// The name in a socket's file name, if it is one.
pub fn fromFile(file: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, file, suffix)) return null;
    const name = file[0 .. file.len - suffix.len];
    return if (xdg.validServer(name)) name else null;
}

/// The socket's path with its directory resolved, as `socketKey` takes it.
pub fn absoluteSocket(a: std.mem.Allocator, socket: []const u8) ![]u8 {
    const dir = std.fs.path.dirname(socket) orelse ".";
    const dz = try a.dupeSentinel(u8, dir, 0);
    defer a.free(dz);
    var buf: [4096]u8 = undefined;
    const resolved = std.c.realpath(dz, &buf) orelse return error.InsecurePath;
    const parent = std.mem.span(resolved);
    return std.fmt.allocPrint(
        a,
        "{s}{s}{s}",
        .{ parent, if (std.mem.eql(u8, parent, "/")) "" else "/", std.fs.path.basename(socket) },
    );
}

/// Lowercase SHA-256 of the absolute socket path: the key of a server's own
/// state files.
pub fn socketKey(socket: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(socket, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

test "a server's name is its socket's in the runtime directory" {
    const t = std.testing;
    const environ: std.process.Environ = .{
        .block = .{ .slice = &[_:null]?[*:0]const u8{"XDG_RUNTIME_DIR=/run/u"} },
    };
    const cases = .{
        .{ "/run/u/venomx/venomx.sock", "venomx" },
        .{ "/run/u/venomx/work.sock", "work" },
        .{ "/run/u/venomx/a.b.sock", null },
        .{ "/run/u/venomx/work", null },
        .{ "/run/u/work.sock", null },
        .{ "/tmp/x/work.sock", null },
    };
    inline for (cases) |case| {
        const name = try of(t.allocator, case[0], environ);
        if (@as(?[]const u8, case[1])) |want|
            try t.expectEqualStrings(want, name.?)
        else
            try t.expect(name == null);
    }
}
