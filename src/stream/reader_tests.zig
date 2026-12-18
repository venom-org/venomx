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
const threads = @import("../testing/threads.zig").count;
const expectThreads = @import("../testing/threads.zig").expect;

/// As the product's supervisor does: it, not the pane, reaps the leader.
fn supervise(p: *s.Pane) void {
    p.pty.?.supervised = true;
}

/// Reaps the leader if it exited and reports it to the pane, as the
/// supervisor would. True once reaped.
fn reapLeader(p: *s.Pane) bool {
    if (p.reaped != null) return true;
    var status: c_int = 0;
    if (c.waitpid(p.pty.?.pid, &status, c.W.NOHANG) != p.pty.?.pid) return false;
    p.pty.?.reaped = true;
    p.reaped = .{ .code = 0 };
    return true;
}

/// Waits for the reader to have queued `n` bytes, nothing emulated.
fn awaitQueued(p: *s.Pane, n: u64) !void {
    const deadline = monotonicMs() + 10_000;
    while (p.pty.?.queuedTo() < n) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        var pause: c.timespec = .{ .sec = 0, .nsec = 1_000_000 };
        _ = c.nanosleep(&pause, null);
    }
}

/// The size the PTY reports to its program.
fn ptySize(p: *const s.Pane) !s.Size {
    var ws: std.posix.winsize = undefined;
    if (c.ioctl(p.pty.?.fd, @import("../core/os.zig").TIOCGWINSZ, @intFromPtr(&ws)) != 0)
        return error.SystemResources;
    return .{ .cols = ws.col, .rows = ws.row };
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
    supervise(p);
    const before = try threads();

    var reaped_at: ?i64 = null;
    const deadline = monotonicMs() + 10_000;
    while (p.status == null) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        if (reaped_at == null and reapLeader(p)) reaped_at = monotonicMs();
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
        var taken = monotonicMs();
        const deadline = monotonicMs() + 20_000;
        while (p.status == null) {
            if (monotonicMs() >= deadline) return error.TestTimeout;
            try p.service(monotonicMs());
            if (kind != .slow or monotonicMs() == taken) continue;
            taken = monotonicMs();
            const frame = try screen.?.next(4096, taken) orelse continue;
            defer frame.deinit(a);
            if (frame.kind == s.Kind.resync) resyncs += 1;
        }
        try std.testing.expectEqual(@as(u64, total), p.ring.head);
        switch (kind) {
            .detached => try std.testing.expectEqual(@as(i64, 0), p.pace.held_us),
            // The credit once, plus one turn's overshoot and what it earned
            // meanwhile.
            .stuck => try std.testing.expect(p.pace.held_us <= s.Pace.credit_us + 2000),
            .slow => try std.testing.expect(resyncs > 0),
        }
    }
}

test "a reactor that sleeps while a pane holds for a stuck screen holds it for the credit only" {
    var app = Server.init(a, "venomx/test");
    defer app.deinit();
    const p = try app.createPane(.{ .cols = 80, .rows = 24 });
    const screen = try s.Stream.create(p, "venomx/test", .{}, .{ .write = true }, 0);
    defer screen.destroy();
    while (screen.phase != .live) (try screen.next(4096, 0)).?.deinit(a);
    const argv = [_:null]?[*:0]const u8{
        "/bin/sh",
        "-c",
        "head -c 4194304 /dev/zero | tr '\\000' x",
    };
    try p.spawn(&argv, try app.readerWake());

    // The reactor's loop, as the daemon runs it, with a screen that never
    // takes a frame.
    const deadline = monotonicMs() + 20_000;
    while (p.status == null) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        try app.pump(monotonicMs());
        if (!app.sleeping()) continue;
        var wake = [1]c.pollfd{.{ .fd = app.wakeFd().?, .events = c.POLL.IN, .revents = 0 }};
        const n = c.poll(&wake, 1, app.holdTimeoutMs() orelse 10);
        app.woke(n > 0);
    }
    try std.testing.expectEqual(@as(u64, 4 << 20), p.ring.head);
    // The credit, plus at most one turn capped at a millisecond and what
    // the credit earned meanwhile.
    try std.testing.expect(p.pace.held_us > 0);
    try std.testing.expect(p.pace.held_us <= s.Pace.credit_us + 2000);
}

test "a resize applies after every byte queued before it, and a second one before that replaces it" {
    const p = try s.Pane.create(a, "p0", .{ .cols = 80, .rows = 24 }, .{ .resize_coalesce_ms = 0 });
    defer p.destroy();
    const writer = try s.Stream.create(p, "venomx/test", .{ .size = .{ .cols = 80, .rows = 24 } }, .{ .write = true }, 0);
    defer writer.destroy();
    const total = 300_000;
    const argv = [_:null]?[*:0]const u8{
        "/bin/sh",
        "-c",
        "head -c 300000 /dev/zero | tr '\\000' x; exec sleep 30",
    };
    try p.spawn(&argv, null);
    defer _ = c.kill(p.pty.?.pid, .KILL);

    // Fill the queue without emulating, so it holds output for the old size.
    try awaitQueued(p, @import("reader.zig").queue_bytes);
    const at = p.pty.?.queuedTo();
    try writer.viewport(.{ .cols = 100, .rows = 30 }, monotonicMs());
    try writer.viewport(.{ .cols = 60, .rows = 20 }, monotonicMs());
    try std.testing.expectEqual(@as(usize, 0), p.markers.items.len);
    try std.testing.expectEqual(@as(u16, 80), p.vt.size().cols);

    const deadline = monotonicMs() + 10_000;
    while (p.ring.head < total) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        try p.service(monotonicMs());
        // Until the queued bytes are emulated, the emulator keeps the old size.
        if (p.ring.head < at) try std.testing.expectEqual(@as(u16, 80), p.vt.size().cols);
    }
    try std.testing.expectEqual(@as(usize, 1), p.markers.items.len);
    try std.testing.expectEqual(at, p.markers.items[0].offset);
    try std.testing.expectEqual(@as(u16, 60), p.markers.items[0].size.cols);
    try std.testing.expectEqual(@as(u16, 60), p.vt.size().cols);
    try std.testing.expectEqual(p.vt.size(), try ptySize(p));
}

test "a cell size change while a resize is pending keeps the PTY at the new size" {
    const p = try s.Pane.create(a, "p0", .{ .cols = 80, .rows = 24 }, .{ .resize_coalesce_ms = 0 });
    defer p.destroy();
    const writer = try s.Stream.create(p, "venomx/test", .{ .size = .{ .cols = 80, .rows = 24 } }, .{ .write = true }, 0);
    defer writer.destroy();
    const argv = [_:null]?[*:0]const u8{
        "/bin/sh",
        "-c",
        "head -c 300000 /dev/zero | tr '\\000' x; exec sleep 30",
    };
    try p.spawn(&argv, null);
    defer _ = c.kill(p.pty.?.pid, .KILL);
    try awaitQueued(p, @import("reader.zig").queue_bytes);

    // As a VIEWPORT frame with a new size and a new cell size (font zoom).
    writer.options.cell = .{ .width = 9, .height = 18 };
    writer.noteCell();
    try writer.viewport(.{ .cols = 100, .rows = 30 }, monotonicMs());
    try p.updateCell();
    try std.testing.expectEqual(s.Size{ .cols = 100, .rows = 30 }, try ptySize(p));
    try std.testing.expectEqual(s.Size{ .cols = 100, .rows = 30 }, p.ptySize());

    const deadline = monotonicMs() + 10_000;
    while (p.ring.head < 300_000) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        try p.service(monotonicMs());
    }
    try std.testing.expectEqual(s.Size{ .cols = 100, .rows = 30 }, p.vt.size());
    try std.testing.expectEqual(p.vt.size(), try ptySize(p));
}

test "a pane that exits while it holds for a stream no longer caps the reactor's sleep" {
    var app = Server.init(a, "venomx/test");
    defer app.deinit();
    const p = try app.createPane(.{ .cols = 80, .rows = 24 });
    const screen = try s.Stream.create(p, "venomx/test", .{}, .{ .write = true }, 0);
    defer screen.destroy();
    while (screen.phase != .live) (try screen.next(4096, 0)).?.deinit(a);
    const argv = [_:null]?[*:0]const u8{
        "/bin/sh",
        "-c",
        "head -c 2097152 /dev/zero | tr '\\000' x",
    };
    try p.spawn(&argv, try app.readerWake());

    // The screen takes nothing, so the pane holds once its output is ahead.
    const deadline = monotonicMs() + 10_000;
    while (!p.pace.holding) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        try app.pump(monotonicMs());
    }
    try std.testing.expect(app.holdTimeoutMs() != null);
    p.retire();
    try std.testing.expectEqual(@as(?i32, null), app.holdTimeoutMs());
    try std.testing.expect(!p.pace.holding);
}

test "an exit past its drain deadline still waits for every byte queued before the reap" {
    const total = 200_000;
    const p = try s.Pane.create(a, "p0", .{ .cols = 80, .rows = 24 }, .{});
    defer p.destroy();
    // The background sleep keeps the terminal open: no EOF.
    const argv = [_:null]?[*:0]const u8{
        "/bin/sh",
        "-c",
        "sleep 30 & head -c 200000 /dev/zero | tr '\\000' x",
    };
    try p.spawn(&argv, null);
    defer _ = c.kill(-p.pty.?.pid, .KILL);
    supervise(p);
    try awaitQueued(p, total);
    const deadline = monotonicMs() + 10_000;
    while (!reapLeader(p)) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        var pause: c.timespec = .{ .sec = 0, .nsec = 1_000_000 };
        _ = c.nanosleep(&pause, null);
    }

    // The reap is seen, then every later turn is past the deadline; each
    // emulates at most one burst.
    const t0 = monotonicMs();
    try p.service(t0);
    var turns: usize = 1;
    while (p.status == null) : (turns += 1) {
        if (monotonicMs() >= deadline) return error.TestTimeout;
        try p.service(t0 + s.exit_drain_ms + 1);
    }
    try std.testing.expectEqual(@as(u64, total), p.ring.head);
    try std.testing.expect(turns > total / s.read_burst);
}
