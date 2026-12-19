//! Private state files: small files kept across restarts, by default in
//! `$XDG_STATE_HOME/venomx/` (else `~/.local/state/venomx/`). Each is read
//! whole up to a bound, and written whole: a 0600 temporary file in a 0700
//! directory, renamed over the old one, so a reader never sees a part. Not
//! for checkpoints (the recovery store writes through a directory fd, with
//! fsync and a fault seam) nor for theme files (the user's, not state).

const std = @import("std");
const sys = @import("sys");
const xdg = @import("xdg");

/// `<state>/venomx/<name>`, or the directory itself without `name`; null
/// without an absolute `$XDG_STATE_HOME` or `$HOME`.
pub fn path(a: std.mem.Allocator, environ: std.process.Environ, name: ?[]const u8) !?[]u8 {
    return xdg.toolPath(a, .state, "venomx", name, .{ .environ = environ, .uid = 0 }) catch |err|
        switch (err) {
            error.NoHome => null,
            else => |e| e,
        };
}

/// The bytes of `file`; null when it is missing, a symlink, not a regular file,
/// unreadable or over `max` bytes. The caller frees.
pub fn read(a: std.mem.Allocator, file: []const u8, max: usize) error{OutOfMemory}!?[]u8 {
    const z = try a.dupeSentinel(u8, file, 0);
    defer a.free(z);
    return sys.fs.readFileBounded(a, sys.c.AT.FDCWD, z, max) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}

/// Replaces `file` with `bytes`, creating missing directories (0700). A
/// failed write leaves the old file as it was.
pub fn write(file: []const u8, bytes: []const u8) sys.fs.Error!void {
    return sys.fs.writeFileAtomic(file, bytes, .{ .mode = 0o600, .dir_mode = 0o700 });
}
