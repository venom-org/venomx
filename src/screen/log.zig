//! A screen's log file. A screen owns its terminal, so warnings
//! written to stderr (such as the renderer replacing bad cell content)
//! would land under the frames it draws and vanish. While a screen runs,
//! `std.log` records go to `$XDG_STATE_HOME/venomx/attach.log` (else
//! `$HOME/.local/state/venomx/attach.log`) instead, appended, one line each.
//! The file is bounded: past `max_bytes` it is moved to `attach.log.1` when
//! the next screen opens it, and one process writes at most `max_bytes`.

const std = @import("std");
const c = std.c;
const log = @import("log");

pub const max_bytes: u64 = 512 * 1024;

var fd: std.atomic.Value(c.fd_t) = .init(-1);
var written: std.atomic.Value(u64) = .init(0);
/// The verb this process runs (`attach`, `notify.center`, ...): the screen
/// and the popups share the file, so each record names its writer.
var verb_buf: [32]u8 = undefined;
var verb_len: usize = 0;

/// The log file's path; null without an absolute XDG_STATE_HOME or HOME.
pub fn path(a: std.mem.Allocator, environ: std.process.Environ) !?[]const u8 {
    return @import("../core/root.zig").state_file.path(a, environ, "attach.log");
}

/// Sends this process's `std.log` records to the log file from now on,
/// rotating it first when it is full, each naming `verb` and the process.
/// Without a usable path or file, records stay on stderr.
pub fn open(a: std.mem.Allocator, environ: std.process.Environ, verb: []const u8) void {
    if (fd.load(.acquire) >= 0) return;
    verb_len = @min(verb.len, verb_buf.len);
    @memcpy(verb_buf[0..verb_len], verb[0..verb_len]);
    const file = (path(a, environ) catch return) orelse return;
    defer a.free(file);
    var opened = log.openFile(a, file) catch return;
    if (c.lseek(opened, 0, c.SEEK.END) > max_bytes) rotate: {
        const old = std.fmt.allocPrintSentinel(a, "{s}.1", .{file}, 0) catch break :rotate;
        defer a.free(old);
        const now = a.dupeSentinel(u8, file, 0) catch break :rotate;
        defer a.free(now);
        if (c.rename(now, old) != 0) break :rotate;
        _ = c.close(opened);
        opened = log.openFile(a, file) catch return;
    }
    fd.store(opened, .release);
}

/// `std.options.logFn`: the log file while one is open, else stderr.
pub fn logFn(
    comptime level: std.log.Level,
    comptime scope: @EnumLiteral(),
    comptime format: []const u8,
    args: anytype,
) void {
    const target = fd.load(.acquire);
    if (target < 0) return std.log.defaultLog(level, scope, format, args);
    var msg_buf: [2048]u8 = undefined;
    const prefix = if (scope == .default) "" else "[" ++ @tagName(scope) ++ "] ";
    const msg = std.fmt.bufPrint(&msg_buf, prefix ++ format, args) catch msg_buf[0..];
    var line_buf: [4096]u8 = undefined;
    const line = record(&line_buf, log.realtimeMs(), level, msg, verb_buf[0..verb_len], c.getpid());
    if (written.fetchAdd(line.len, .monotonic) + line.len > max_bytes) return;
    _ = c.write(target, line.ptr, line.len);
}

fn record(
    buf: []u8,
    ts_ms: i64,
    level: std.log.Level,
    msg: []const u8,
    verb: []const u8,
    pid: c.pid_t,
) []const u8 {
    const as: log.Level = switch (level) {
        .err => .err,
        .warn => .warn,
        .info => .info,
        .debug => .debug,
    };
    return log.render(buf, .text, ts_ms, as, "venomx", msg, .{ .verb = verb, .pid = pid });
}

test "a record is one timestamped line with its scope" {
    var buf: [256]u8 = undefined;
    const line = record(&buf, 0, .warn, "[surface] replaced content", "notify.center", 42);
    try std.testing.expectEqualStrings(
        "1970-01-01T00:00:00.000Z WARN  [surface] replaced content verb=notify.center pid=42\n",
        line,
    );
}
