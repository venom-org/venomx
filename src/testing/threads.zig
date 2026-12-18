//! This process's thread count, for tests that check threads are joined.

const std = @import("std");
const c = std.c;
const monotonicMs = @import("../core/root.zig").clock.monotonicMs;

/// This process's thread count, as /proc/self/status reports it.
pub fn count() !usize {
    const fd = c.open("/proc/self/status", .{ .ACCMODE = .RDONLY });
    if (fd < 0) return error.ProcUnreadable;
    defer _ = c.close(fd);
    var buf: [8192]u8 = undefined;
    const n = c.read(fd, &buf, buf.len);
    if (n <= 0) return error.ProcUnreadable;
    const text = buf[0..@intCast(n)];
    const at = std.mem.indexOf(u8, text, "\nThreads:") orelse return error.ProcUnreadable;
    var words = std.mem.tokenizeAny(u8, text[at + "\nThreads:".len ..], " \t\n");
    return std.fmt.parseInt(usize, words.next() orelse return error.ProcUnreadable, 10);
}

/// Waits for the thread count to come back to `want`: a joined thread
/// leaves the kernel's list a moment after `join` returns.
pub fn expect(want: usize) !void {
    const deadline = monotonicMs() + 2000;
    while (try count() != want) {
        if (monotonicMs() >= deadline) {
            std.debug.print("threads: {d}, want {d}\n", .{ try count(), want });
            return error.TestUnexpectedResult;
        }
        var pause: c.timespec = .{ .sec = 0, .nsec = 1_000_000 };
        _ = c.nanosleep(&pause, null);
    }
}
