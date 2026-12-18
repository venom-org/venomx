//! Panes whose reader thread reads a real PTY: exit after the last byte,
//! destroy and shutdown while the thread reads or waits, and resize in a
//! flood. The queue itself is tested in reader.zig.

const std = @import("std");
const c = std.c;
const s = @import("stream.zig");
const Server = @import("server.zig").Server;
const Vt = @import("vt").Vt;
const monotonicMs = @import("../core/root.zig").clock.monotonicMs;
const a = std.testing.allocator;

/// This process's thread count, as /proc/self/status reports it.
fn threads() !usize {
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
fn expectThreads(want: usize) !void {
    const deadline = monotonicMs() + 2000;
    while (try threads() != want) {
        if (monotonicMs() >= deadline) {
            std.debug.print("threads: {d}, want {d}\n", .{ try threads(), want });
            return error.TestUnexpectedResult;
        }
        var pause: c.timespec = .{ .sec = 0, .nsec = 1_000_000 };
        _ = c.nanosleep(&pause, null);
    }
}

/// What `seq 1 n` writes through a terminal, which turns each \n into \r\n.
fn seqBytes(n: usize) u64 {
    var total: u64 = 0;
    for (1..n + 1) |i| total += std.fmt.count("{d}", .{i}) + 2;
    return total;
}

test "a reaped leader's output is all emulated before its exit, though a descendant holds the PTY" {
    const lines = 20000;
    const p = try s.Pane.create(a, "p0", .{ .cols = 80, .rows = 24 }, .{});
    defer p.destroy();
    // The background sleep keeps the terminal open: no EOF, so only an
    // empty read after the reap proves every byte was read.
    const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", "sleep 30 & seq 1 20000" };
    try p.spawn(&argv, null);
    const pid = p.pty.?.pid;
    defer _ = c.kill(-pid, .KILL);
    // As supervisor.Leaders would: the test reaps and reports the leader.
    p.pty.?.supervised = true;
    const before = try threads();

    var reaped_at: ?i64 = null;
    const deadline = monotonicMs() + 10_000;
    while (p.status == null) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        if (reaped_at == null) {
            var status: c_int = 0;
            if (c.waitpid(pid, &status, c.W.NOHANG) == pid) {
                p.pty.?.reaped = true;
                p.reaped = .{ .code = 0 };
                reaped_at = monotonicMs();
            }
        }
        try p.service(monotonicMs());
    }

    try std.testing.expectEqual(seqBytes(lines), p.ring.head);
    // Published on the drain proof, not at the exit_drain_ms deadline.
    try std.testing.expect(monotonicMs() - reaped_at.? < s.exit_drain_ms);
    // An exited pane's master is no longer read.
    try std.testing.expect(p.pty.?.reader == null);
    try expectThreads(before - 1);
}

test "a pane destroyed while its program floods stops its reader, full queue or not" {
    const baseline = try threads();
    for ([_]bool{ false, true }) |fill| {
        const p = try s.Pane.create(a, "p0", .{ .cols = 80, .rows = 24 }, .{});
        const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", "exec yes flood" };
        p.spawn(&argv, null) catch |err| {
            p.destroy();
            return err;
        };
        try expectThreads(baseline + 1);
        const reader = p.pty.?.reader.?;
        const deadline = monotonicMs() + 10_000;
        if (fill) {
            // Nothing emulates: the reader fills its queue and waits for room.
            while (reader.queue.free() != 0 or !reader.waiting.load(.seq_cst)) {
                if (monotonicMs() >= deadline) return error.TestTimeout;
                std.Thread.yield() catch {};
            }
        } else while (p.ring.head < 256 * 1024) {
            if (monotonicMs() >= deadline) return error.TestTimeout;
            try p.service(monotonicMs());
        }
        p.destroy();
        try expectThreads(baseline);
    }
}

test "panes created and destroyed in a loop leave no reader thread behind" {
    const baseline = try threads();
    var app = Server.init(a, "venomx/test");
    defer app.deinit();
    for (0..50) |i| {
        const p = try app.createPane(.{ .cols = 80, .rows = 24 });
        const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", "echo ready; exec cat" };
        try p.spawn(&argv, try app.readerWake());
        // Every few panes, destroy one while its reader sleeps in poll.
        if (i % 5 == 0) {
            const deadline = monotonicMs() + 10_000;
            while (p.ring.head == 0) {
                if (monotonicMs() >= deadline) return error.TestTimeout;
                try app.pump(monotonicMs());
            }
        }
        app.removePane(p);
        try app.pump(monotonicMs());
        try std.testing.expectEqual(@as(usize, 0), app.panes.items.len);
    }
    try expectThreads(baseline);
}

test "shutdown joins readers that sleep on an idle PTY" {
    const baseline = try threads();
    var app = Server.init(a, "venomx/test");
    for (0..8) |_| {
        const p = try app.createPane(.{ .cols = 80, .rows = 24 });
        const argv = [_:null]?[*:0]const u8{ "/bin/sleep", "30" };
        p.spawn(&argv, try app.readerWake()) catch |err| {
            app.deinit();
            return err;
        };
    }
    try expectThreads(baseline + 8);
    const start = monotonicMs();
    app.deinit();
    // Each pane's kill waits at most 200 ms to reap; the joins take none.
    try std.testing.expect(monotonicMs() - start < 8 * 200);
    try expectThreads(baseline);
}

/// A client's emulator, fed the stream's PTY bytes and RESIZE markers.
const Replica = struct {
    vt: Vt,
    offset: u64 = 0,

    fn apply(self: *Replica, frame: s.OwnedFrame) !void {
        switch (frame.kind) {
            s.Kind.pty => {
                const at = std.mem.readInt(u64, frame.payload[0..8], .big);
                try std.testing.expectEqual(self.offset, at);
                try self.vt.feed(frame.payload[8..]);
                self.offset += frame.payload.len - 8;
            },
            s.Kind.resize => {
                const parsed = try std.json.parseFromSlice(
                    struct { offset: u64, cols: u16, rows: u16 },
                    a,
                    frame.payload,
                    .{ .ignore_unknown_fields = true },
                );
                defer parsed.deinit();
                try std.testing.expectEqual(self.offset, parsed.value.offset);
                try self.vt.resize(parsed.value.cols, parsed.value.rows);
            },
            s.Kind.resync => return error.TestUnexpectedResync,
            else => {},
        }
    }
};

test "resizes in a flood land where the client applies them: both screens match" {
    const sizes = [_]s.Size{
        .{ .cols = 100, .rows = 30 },
        .{ .cols = 60, .rows = 20 },
        .{ .cols = 132, .rows = 43 },
        .{ .cols = 80, .rows = 24 },
        .{ .cols = 41, .rows = 50 },
    };
    const start: s.Size = .{ .cols = 80, .rows = 24 };
    const p = try s.Pane.create(a, "p0", start, .{ .resize_coalesce_ms = 0 });
    defer p.destroy();
    const writer = try s.Stream.create(
        p,
        "venomx/test",
        .{ .format = .vt, .size = start },
        .{ .write = true },
        monotonicMs(),
    );
    defer writer.destroy();
    var replica: Replica = .{ .vt = try Vt.init(a, .{
        .cols = start.cols,
        .rows = start.rows,
        .scrollback_lines = p.config.max_history_rows,
    }) };
    defer replica.vt.deinit();

    const argv = [_:null]?[*:0]const u8{ "/bin/sh", "-c", "seq 1 60000; printf 'done\\n'" };
    try p.spawn(&argv, null);
    var next_size: usize = 0;
    const deadline = monotonicMs() + 20_000;
    while (true) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        try p.service(monotonicMs());
        // A new size about every 64 KiB of output, while it floods.
        if (next_size < sizes.len and p.ring.head >= (next_size + 1) * 65536) {
            try writer.viewport(sizes[next_size], monotonicMs());
            next_size += 1;
        }
        while (try writer.next(4096, monotonicMs())) |frame| {
            defer frame.deinit(a);
            try replica.apply(frame);
        }
        if (p.status != null and replica.offset == p.ring.head) break;
    }

    try std.testing.expectEqual(sizes.len, next_size);
    try std.testing.expectEqual(seqBytes(60000) + "done\r\n".len, p.ring.head);
    const limits: Vt.PlainLimits = .{ .max_rows = 100, .max_bytes = 1 << 20 };
    const server = (try p.vt.exportPlain(a, limits)).?;
    defer server.deinit(a);
    const client = (try replica.vt.exportPlain(a, limits)).?;
    defer client.deinit(a);
    try std.testing.expectEqual(server.text.screen.len, client.text.screen.len);
    for (server.text.screen, client.text.screen) |want, got| {
        try std.testing.expectEqualStrings(want, got);
    }
}

test "pacing: a stuck screen holds a pane for its credit only, a slow one still resyncs, a detached pane never waits" {
    const total = 4 << 20;
    const Screen = enum { detached, stuck, slow };
    // A stuck screen takes nothing; a slow one a 4 KiB frame a millisecond.
    for ([_]Screen{ .detached, .stuck, .slow }) |kind| {
        const p = try s.Pane.create(a, "p0", .{ .cols = 80, .rows = 24 }, .{});
        defer p.destroy();
        const screen: ?*s.Stream = if (kind == .detached)
            null
        else
            try s.Stream.create(p, "venomx/test", .{}, .{ .write = true }, 0);
        defer if (screen) |st| st.destroy();
        if (screen) |st| while (st.phase != .live) (try st.next(4096, 0)).?.deinit(a);

        const argv = [_:null]?[*:0]const u8{
            "/bin/sh",
            "-c",
            "head -c 4194304 /dev/zero | tr '\\000' x",
        };
        try p.spawn(&argv, null);
        var resyncs: usize = 0;
        // Time spent in turns that held, and whether the last turn held.
        var held_us: i64 = 0;
        var turn = s.nowUs();
        var taken = monotonicMs();
        const deadline = monotonicMs() + 20_000;
        while (p.status == null) {
            if (monotonicMs() >= deadline) return error.TestTimeout;
            const was_holding = p.pace.holding;
            try p.service(monotonicMs());
            const now = s.nowUs();
            if (was_holding) held_us += now - turn;
            turn = now;
            if (kind != .slow or monotonicMs() == taken) continue;
            taken = monotonicMs();
            const frame = try screen.?.next(4096, taken) orelse continue;
            defer frame.deinit(a);
            if (frame.kind == s.Kind.resync) resyncs += 1;
        }
        try std.testing.expectEqual(@as(u64, total), p.ring.head);
        switch (kind) {
            .detached => try std.testing.expectEqual(@as(i64, 0), held_us),
            // The credit once, plus one turn's overshoot.
            .stuck => try std.testing.expect(held_us <= s.Pace.credit_us + 5000),
            .slow => try std.testing.expect(resyncs > 0),
        }
    }
}
