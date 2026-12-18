//! PTY output read on a thread of its own. Each live PTY has one reader
//! thread that reads the master into a bounded queue; the reactor emulates
//! from the queue in place. Reading a PTY costs about as much system time as
//! emulating what it read, and a read sleeps while the kernel moves bytes
//! from the program's side, so on the reactor it halved a flood's speed.
//!
//! The reader only reads: the reactor writes input, sets the terminal size,
//! queries the foreground process and owns the master's lifetime. The reader
//! never allocates, logs or touches a pane. When the queue is full it stops
//! reading, so the kernel's buffer fills and the program blocks in `write`.

const std = @import("std");
const builtin = @import("builtin");
const c = std.c;
const pipe2 = @import("../core/os.zig").pipe2;
const Atomic = std.atomic.Value;

/// The queue between a reader and the reactor. Big enough that the reader
/// stays ahead of the reactor through a few scheduling delays; it holds
/// bytes the program wrote before a resize that the emulator applies after
/// it (see `Pane.applySize`), so it is no bigger than that needs.
pub const queue_bytes = 1 << 18;
/// The most one `read` asks for. A PTY rarely returns more than a few KiB.
const read_max = 65536;
/// A reader waiting for room resumes once this share of the queue is free:
/// waking it for every slice the reactor emulates would cost a syscall each.
const room_divisor = 2;
/// A reader thread's stack, address space only: the thread runs one small
/// loop, never logs, and touches a few pages of it. glibc also carves the
/// thread's static TLS out of it, which holds std's 256 KiB alternate signal
/// stack and comes to about 600 KiB in a Debug build.
const stack_bytes = 1 << 20;

/// A bounded single-producer, single-consumer byte queue. One thread
/// writes (`writable`, `commit`) and one reads (`readable`, `release`);
/// neither blocks the other. Positions count every byte ever queued.
pub const Queue = struct {
    bytes: []u8,
    /// Bytes ever committed. Only the producer stores it.
    head: Atomic(u64) = .init(0),
    /// Bytes ever released. Only the consumer stores it.
    tail: Atomic(u64) = .init(0),

    /// The producer's free run after the newest byte: contiguous, so near the
    /// end of the storage it is shorter than all the free room. Empty when full.
    pub fn writable(self: *Queue) []u8 {
        const head = self.head.load(.monotonic);
        const unused = self.bytes.len - (head - self.tail.load(.seq_cst));
        const at: usize = @intCast(head % self.bytes.len);
        return self.bytes[at..][0..@min(unused, self.bytes.len - at)];
    }

    /// Publishes `n` bytes written into the last `writable` slice.
    pub fn commit(self: *Queue, n: usize) void {
        self.head.store(self.head.load(.monotonic) + n, .seq_cst);
    }

    /// The consumer's oldest unreleased bytes, contiguous: at the end of the
    /// storage the rest follows in the next call. Empty when empty.
    pub fn readable(self: *const Queue) []const u8 {
        const tail = self.tail.load(.monotonic);
        const used = self.head.load(.seq_cst) - tail;
        const at: usize = @intCast(tail % self.bytes.len);
        return self.bytes[at..][0..@min(used, self.bytes.len - at)];
    }

    /// Frees the first `n` bytes of the last `readable` slice.
    pub fn release(self: *Queue, n: usize) void {
        self.tail.store(self.tail.load(.monotonic) + n, .seq_cst);
    }

    /// Room left, as either side sees it.
    pub fn free(self: *const Queue) u64 {
        return self.bytes.len - (self.head.load(.seq_cst) - self.tail.load(.seq_cst));
    }
};

/// A wakeup another thread can poll: an eventfd on Linux, a pipe elsewhere.
/// Raising it twice before it is cleared wakes the poller once.
pub const Signal = struct {
    rx: c_int = -1,
    tx: c_int = -1,

    pub fn open(self: *Signal) !void {
        if (builtin.os.tag == .linux) {
            const flags = std.os.linux.EFD.CLOEXEC | std.os.linux.EFD.NONBLOCK;
            const fd = c.eventfd(0, flags);
            if (fd < 0) return error.SystemResources;
            self.* = .{ .rx = fd, .tx = fd };
            return;
        }
        var fds: [2]c_int = undefined;
        if (pipe2(&fds, .{ .CLOEXEC = true, .NONBLOCK = true }) != 0)
            return error.SystemResources;
        self.* = .{ .rx = fds[0], .tx = fds[1] };
    }

    pub fn close(self: *Signal) void {
        if (self.rx >= 0) _ = c.close(self.rx);
        if (self.tx >= 0 and self.tx != self.rx) _ = c.close(self.tx);
        self.* = .{};
    }

    /// A full pipe or a saturated eventfd is already readable: nothing lost.
    pub fn raise(self: *const Signal) void {
        const one: u64 = 1;
        const bytes = std.mem.asBytes(&one);
        const len: usize = if (self.rx == self.tx) 8 else 1;
        _ = c.write(self.tx, bytes.ptr, len);
    }

    pub fn clear(self: *const Signal) void {
        var sink: [64]u8 = undefined;
        while (c.read(self.rx, &sink, sink.len) > 0) if (self.rx == self.tx) break;
    }
};

/// How readers wake the reactor: one signal they all share. The reactor
/// arms it just before it sleeps, and a reader raises it only while armed,
/// so a busy reactor costs readers no syscall.
pub const Wake = struct {
    signal: Signal = .{},
    armed: Atomic(bool) = .init(false),

    /// Opens the signal on first use.
    pub fn open(self: *Wake) !*Wake {
        if (self.signal.rx < 0) try self.signal.open();
        return self;
    }

    pub fn close(self: *Wake) void {
        self.signal.close();
    }

    /// Before the reactor sleeps. The caller then checks every reader for
    /// news: a reader that published after that check sees `armed`.
    pub fn arm(self: *Wake) void {
        self.armed.store(true, .seq_cst);
    }

    /// After the reactor's sleep; `raised` is whether the poll saw the signal.
    pub fn disarm(self: *Wake, raised: bool) void {
        self.armed.store(false, .seq_cst);
        if (raised) self.signal.clear();
    }

    fn raise(self: *Wake) void {
        if (self.armed.load(.seq_cst) and self.armed.swap(false, .seq_cst)) self.signal.raise();
    }
};

/// Why a reader stopped reading.
pub const End = enum(u8) {
    reading,
    /// The master hung up (EOF or EIO once no process holds the terminal).
    eof,
    /// A read failed otherwise.
    failed,
};

/// One PTY master's reader thread and its queue. Created and destroyed by
/// the reactor, which keeps the fd open until `destroy` has joined the thread.
pub const Reader = struct {
    allocator: std.mem.Allocator,
    fd: c_int,
    queue: Queue,
    end: Atomic(End) = .init(.reading),
    /// Set by the reactor; the thread exits at its next wakeup.
    stop: Atomic(bool) = .init(false),
    /// The thread waits for room: the reactor raises `self.signal` once
    /// `room_divisor` of the queue is free.
    waiting: Atomic(bool) = .init(false),
    /// How many times the reactor asked for proof that the master is drained.
    drain_asked: Atomic(u64) = .init(0),
    /// The last of those asks an empty read answered, and the queue's head
    /// at that read: every byte the master held when asked is before it.
    drain_seen: Atomic(u64) = .init(0),
    drained_at: Atomic(u64) = .init(0),
    /// Wakes the thread: stop, room, a drain ask.
    signal: Signal = .{},
    reactor: ?*Wake,
    thread: std.Thread = undefined,

    /// Starts reading `fd`, which must be nonblocking and stay open until
    /// `destroy`. `wake`, when given, is raised when there is news.
    pub fn create(a: std.mem.Allocator, fd: c_int, capacity: usize, wake: ?*Wake) !*Reader {
        const self = try a.create(Reader);
        errdefer a.destroy(self);
        const bytes = try a.alloc(u8, capacity);
        errdefer a.free(bytes);
        self.* = .{ .allocator = a, .fd = fd, .queue = .{ .bytes = bytes }, .reactor = wake };
        try self.signal.open();
        errdefer self.signal.close();
        self.thread = try std.Thread.spawn(.{ .stack_size = stack_bytes }, run, .{self});
        return self;
    }

    /// Stops and joins the thread, then frees everything; the fd stays open.
    /// Bounded: the thread only ever sleeps in `poll` on its signal too.
    pub fn destroy(self: *Reader) void {
        self.stop.store(true, .seq_cst);
        self.signal.raise();
        self.thread.join();
        self.signal.close();
        self.allocator.free(self.queue.bytes);
        self.allocator.destroy(self);
    }

    // ---- reactor side ----

    /// Output read but not yet taken, oldest first (see `Queue.readable`).
    pub fn readable(self: *const Reader) []const u8 {
        return self.queue.readable();
    }

    /// Frees `n` bytes of the last `readable`, waking a thread that waits
    /// for room once enough is free.
    pub fn release(self: *Reader, n: usize) void {
        self.queue.release(n);
        if (self.waiting.load(.seq_cst) and
            self.queue.free() >= self.queue.bytes.len / room_divisor and
            self.waiting.swap(false, .seq_cst)) self.signal.raise();
    }

    /// Why the thread stopped reading. Every byte it read is readable
    /// before this reports an end.
    pub fn ended(self: *const Reader) End {
        return self.end.load(.seq_cst);
    }

    /// Asks the thread for one more read: once it reads nothing, `drained`
    /// holds as soon as every byte before that read is released.
    pub fn askDrain(self: *Reader) void {
        _ = self.drain_asked.fetchAdd(1, .seq_cst);
        self.signal.raise();
    }

    /// Whether the last `askDrain` was answered and every byte the master
    /// held then has been released.
    pub fn drained(self: *const Reader) bool {
        const asked = self.drain_asked.load(.monotonic);
        if (asked == 0 or self.drain_seen.load(.seq_cst) != asked) return false;
        return self.queue.tail.load(.monotonic) >= self.drained_at.load(.monotonic);
    }

    // ---- reader thread ----

    fn run(self: *Reader) void {
        var polls = [2]c.pollfd{
            .{ .fd = self.fd, .events = c.POLL.IN, .revents = 0 },
            .{ .fd = self.signal.rx, .events = c.POLL.IN, .revents = 0 },
        };
        // An empty read answers a drain ask only after a second one: the
        // kernel may still be moving bytes the program wrote just before.
        var probed = false;
        while (!self.stop.load(.seq_cst)) {
            const room = self.queue.writable();
            if (room.len == 0) {
                self.awaitRoom(&polls[1]);
                continue;
            }

            // Loaded before the read, so an empty read answers this ask.
            const asked = self.drain_asked.load(.seq_cst);
            const n = c.read(self.fd, room.ptr, @min(room.len, read_max));
            if (n > 0) {
                probed = false;
                self.queue.commit(@intCast(n));
                self.wakeReactor();
                continue;
            }

            // A master reads EOF (macOS) or EIO (Linux) once no process
            // holds the terminal.
            if (n == 0) return self.finish(.eof);
            switch (c.errno(n)) {
                .INTR => continue,
                .AGAIN => {
                    if (asked != self.drain_seen.load(.monotonic)) {
                        if (!probed) {
                            probed = true;
                            var master = [1]c.pollfd{.{ .fd = self.fd, .events = c.POLL.IN, .revents = 0 }};
                            _ = c.poll(&master, 1, 1);
                            continue;
                        }
                        self.answerDrain(asked);
                    }
                    probed = false;
                    self.sleep(&polls);
                },
                .IO => return self.finish(.eof),
                else => return self.finish(.failed),
            }
        }
    }

    /// Sleeps until the master is readable or the signal is raised.
    fn sleep(self: *Reader, polls: *[2]c.pollfd) void {
        polls[0].revents = 0;
        polls[1].revents = 0;
        const n = c.poll(polls, polls.len, -1);
        if (n < 0) return;
        if (polls[1].revents != 0) self.signal.clear();
        // A master that is no longer valid would poll ready forever.
        if (polls[0].revents & c.POLL.NVAL != 0) self.finish(.failed);
    }

    /// Sleeps until the reactor frees room, or stops or asks for a drain.
    fn awaitRoom(self: *Reader, signal: *c.pollfd) void {
        self.waiting.store(true, .seq_cst);
        // The reactor may have freed room before it could see `waiting`.
        if (self.queue.free() >= self.queue.bytes.len / room_divisor) {
            self.waiting.store(false, .seq_cst);
            return;
        }
        signal.revents = 0;
        if (c.poll(signal[0..1], 1, -1) > 0) self.signal.clear();
    }

    fn answerDrain(self: *Reader, asked: u64) void {
        if (asked == self.drain_seen.load(.monotonic)) return;
        self.drained_at.store(self.queue.head.load(.monotonic), .seq_cst);
        self.drain_seen.store(asked, .seq_cst);
        self.wakeReactor();
    }

    fn finish(self: *Reader, why: End) void {
        self.end.store(why, .seq_cst);
        self.stop.store(true, .seq_cst);
        self.wakeReactor();
    }

    fn wakeReactor(self: *Reader) void {
        if (self.reactor) |w| w.raise();
    }
};

test "Queue wraps, fills and empties, contiguous on each side" {
    var storage: [8]u8 = undefined;
    var q: Queue = .{ .bytes = &storage };
    try std.testing.expectEqual(@as(usize, 0), q.readable().len);
    try std.testing.expectEqual(@as(usize, 8), q.writable().len);

    @memcpy(q.writable()[0..6], "abcdef");
    q.commit(6);
    try std.testing.expectEqualStrings("abcdef", q.readable());
    q.release(4);
    // The free run stops at the end of the storage; the rest wraps.
    try std.testing.expectEqual(@as(usize, 2), q.writable().len);
    @memcpy(q.writable(), "gh");
    q.commit(2);
    try std.testing.expectEqual(@as(usize, 4), q.writable().len);
    @memcpy(q.writable(), "ijkl");
    q.commit(4);

    // Full.
    try std.testing.expectEqual(@as(usize, 0), q.writable().len);
    try std.testing.expectEqual(@as(u64, 0), q.free());
    try std.testing.expectEqualStrings("efgh", q.readable());
    q.release(4);
    try std.testing.expectEqualStrings("ijkl", q.readable());
    q.release(4);

    // Empty again, past one lap.
    try std.testing.expectEqual(@as(usize, 0), q.readable().len);
    try std.testing.expectEqual(@as(u64, 12), q.tail.load(.monotonic));
    try std.testing.expectEqual(@as(usize, 4), q.writable().len);
}

test "Queue carries many MiB between two threads in order" {
    const total = 48 << 20;
    var storage: [4093]u8 = undefined;
    var q: Queue = .{ .bytes = &storage };
    const Producer = struct {
        /// The byte at stream position `i`: no short period, so a lost,
        /// repeated or reordered run shows.
        fn pattern(i: u64) u8 {
            return @truncate(i *% 31 +% (i >> 13));
        }

        fn run(queue: *Queue) void {
            var sent: u64 = 0;
            var step: usize = 1;
            while (sent < total) {
                const room = queue.writable();
                if (room.len == 0) {
                    std.Thread.yield() catch {};
                    continue;
                }
                // Odd write sizes cross the wrap at every offset.
                const n = @min(room.len, step, total - sent);
                for (room[0..n], sent..) |*b, i| b.* = pattern(i);
                queue.commit(n);
                sent += n;
                step = step % 997 + 7;
            }
        }
    };

    const producer = try std.Thread.spawn(.{}, Producer.run, .{&q});
    var got: u64 = 0;
    var step: usize = 1;
    var bad: u64 = 0;
    while (got < total) {
        const ready = q.readable();
        if (ready.len == 0) {
            std.Thread.yield() catch {};
            continue;
        }
        const n = @min(ready.len, step);
        for (ready[0..n], got..) |b, i| bad += @intFromBool(b != Producer.pattern(i));
        q.release(n);
        got += n;
        step = step % 1543 + 3;
    }
    producer.join();
    try std.testing.expectEqual(@as(u64, 0), bad);
    try std.testing.expectEqual(@as(u64, total), q.head.load(.monotonic));
}
