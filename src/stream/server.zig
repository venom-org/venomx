//! Adapter for venom-std's negotiated binary connections. CONTROL/NDJSON
//! delegates to the product dispatcher; pane streams share its socket.

const std = @import("std");
const stream_capability = @import("../core/root.zig").version.stream_capability;
const proto = @import("proto");
const monotonicMs = @import("../core/root.zig").clock.monotonicMs;
const json = proto.json;
const s = @import("stream.zig");
const Wake = @import("reader.zig").Wake;
const Vt = @import("vt").Vt;
const Value = std.json.Value;
const Attachment = struct { conn: *proto.Connection, id: u32, stream: *s.Stream };
const Peer = struct {
    conn: *proto.Connection,
    high: u32 = 0,
    turn: u32 = 0,
    /// Whether the client draws images on its host terminal, as its latest
    /// ATTACH, RESIZE or RESYNC said; null before the first ATTACH.
    images: ?bool = null,
    encodes: EncodeBudget = .{},
    /// The stream that last tried to encode. They take turns, apart from
    /// `turn`, or one that is always ready first would take all of `encodes`.
    encode_turn: u32 = 0,
    /// Panes this connection had a snapshot of.
    seen: std.AutoHashMapUnmanaged(*const s.Pane, void) = .empty,

    /// Whether a stream may encode a snapshot of `pane` at `now` (ms).
    fn mayEncode(self: *Peer, pane: *const s.Pane, now: i64) bool {
        return self.encodes.ready(now) or !self.seen.contains(pane);
    }

    /// A stream encoded a snapshot of `pane`. The first of each pane is free,
    /// so a screen gets all its panes at once however large they are. `seen`
    /// has room for one more.
    fn encoded(self: *Peer, pane: *const s.Pane, now: i64, bytes: u64) void {
        if (self.seen.getOrPutAssumeCapacity(pane).found_existing) self.encodes.spend(now, bytes);
    }
};

/// The rate limit on the snapshots of all streams of one connection, on top
/// of each stream's own (`s.SnapshotBudget`): a client may attach in a loop
/// or open many streams on one pane. It counts bytes, as they decide what an
/// encode costs, and may go into debt for the last one. It refills as fast as
/// one stream's does, so streams that all fall behind on images share that,
/// while 16 on text get what each would get alone.
const EncodeBudget = struct {
    /// Switching between workspaces attaches their panes again each time:
    /// enough for a few switches in a row between panes full of images.
    const burst = 1 << 30;
    const refill_per_ms = s.SnapshotBudget.bytes_per_token / s.SnapshotBudget.refill_ms;
    /// What the smallest snapshot counts as, for the work around it.
    const least = 512 << 10;

    left: i64 = burst,
    /// When `left` was last brought up to date.
    at: i64 = 0,

    fn ready(self: *EncodeBudget, now: i64) bool {
        const elapsed: i64 = @max(0, now -| self.at);
        self.at = now;
        self.left = @min(burst, self.left +| elapsed *| refill_per_ms);
        return self.left > 0;
    }

    fn spend(self: *EncodeBudget, now: i64, bytes: u64) void {
        _ = self.ready(now);
        self.left -= @intCast(@max(bytes, least));
    }
};

test EncodeBudget {
    const burst = EncodeBudget.burst;
    const rate = EncodeBudget.refill_per_ms;
    var budget: EncodeBudget = .{};
    // (now, bytes, granted): one past the burst is still granted, and paid
    // off before the next. A full budget saves up nothing.
    for ([_]struct { i64, u64, bool }{
        .{ 5000, burst - 1, true },
        .{ 5000, 100 * rate, true },
        .{ 5099, 0, false },
        .{ 5100, 0, true },
        .{ 5100, 0, false },
        .{ 60_000, burst, true },
        .{ 60_000, 0, false },
    }, 0..) |step, i| {
        errdefer std.debug.print("step {d}\n", .{i});
        const granted = budget.ready(step[0]);
        try std.testing.expectEqual(step[2], granted);
        if (granted) budget.spend(step[0], step[1]);
    }
}
/// Open streams of one connection. A screen has one for each pane it shows.
pub const max_streams = 256;
/// The snapshots of one connection's streams, all but the largest, hold at
/// most this many bytes. The largest is as large as its pane makes it.
pub const snapshot_budget = 64 << 20;

pub const Authorize = *const fn (?*anyopaque, *const proto.Connection, []const u8) s.Grants;

pub const Server = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    config: s.Config = .{},
    /// Bytes of image pixels each pane stores for each of its two screens;
    /// zero turns images off. A change reaches the panes at the next `pump`.
    image_bytes: u64 = 0,
    /// Programs get answers to their graphics commands (`noteImages`).
    images_shown: bool = false,
    max_streams: usize = max_streams,
    snapshot_budget: u64 = snapshot_budget,
    panes: std.ArrayList(*s.Pane) = .empty,
    attachments: std.ArrayList(Attachment) = .empty,
    peers: std.ArrayList(Peer) = .empty,
    next_pane: u64 = 0,
    /// Raised by the panes' reader threads while the reactor sleeps.
    wake: Wake = .{},
    authorize: ?Authorize = null,
    auth_context: ?*anyopaque = null,
    control: ?proto.Handler = null,
    /// Runs for every closed connection before the control handler's own
    /// hook (connection-bound state).
    on_closed: ?struct {
        context: *anyopaque,
        f: *const fn (*anyopaque, *proto.Connection) void,
    } = null,

    pub fn init(a: std.mem.Allocator, source: []const u8) Server {
        // source is the server's lifetime UUID identity, owned by its caller.
        return .{ .allocator = a, .source = source };
    }

    pub fn deinit(self: *Server) void {
        for (self.attachments.items) |a| a.stream.destroy();
        // Joins every reader thread, which may still raise the wake.
        for (self.panes.items) |p| p.destroy();
        self.attachments.deinit(self.allocator);
        self.panes.deinit(self.allocator);
        for (self.peers.items) |*p| p.seen.deinit(self.allocator);
        self.peers.deinit(self.allocator);
        self.wake.close();
    }

    /// The wake for a new pane's reader thread, opened on first use.
    pub fn readerWake(self: *Server) !*Wake {
        return self.wake.open();
    }

    /// The fd that wakes a sleeping reactor when a pane's reader has news;
    /// null while no reader ever ran.
    pub fn wakeFd(self: *const Server) ?std.c.fd_t {
        return if (self.wake.signal.rx >= 0) self.wake.signal.rx else null;
    }

    /// Whether some pane has PTY work: the reactor must not sleep.
    pub fn busy(self: *const Server) bool {
        for (self.panes.items) |p| if (p.backlogged()) return true;
        return false;
    }

    /// Emulates what the panes' readers still hold, until `deadline` (ms):
    /// before a final checkpoint, so it has each pane's last output.
    pub fn drainReaders(self: *Server, deadline: i64) !void {
        while (monotonicMs() < deadline) {
            const pending = for (self.panes.items) |p| {
                const pty = p.pty orelse continue;
                const r = pty.reader orelse continue;
                if (p.status == null and r.readable().len > 0) break true;
            } else false;
            if (!pending) return;
            try self.pump(monotonicMs());
        }
    }

    /// The longest the reactor may sleep while a pane holds for a stream
    /// (see `Pace`): the least credit left, rounded up to a millisecond.
    pub fn holdTimeoutMs(self: *const Server) ?i32 {
        var least: ?i64 = null;
        for (self.panes.items) |p| if (p.status == null and p.pty != null) if (p.pace.sleepUs()) |us| {
            least = @min(least orelse us, us);
        };
        const us = least orelse return null;
        return @intCast(@max(1, @divTrunc(us + 999, 1000)));
    }

    /// Call just before the reactor sleeps on `wakeFd`: true when it may.
    /// Readers raise the wake only from here to `woke`, so while the reactor
    /// is busy they make no syscall for it.
    pub fn sleeping(self: *Server) bool {
        if (self.wakeFd() == null) return true;
        self.wake.arm();
        // A reader that had news before the arm is seen here; one after it
        // sees the arm and raises the wake.
        if (!self.busy()) return true;
        self.wake.disarm(false);
        return false;
    }

    /// After the reactor's sleep; `raised` is whether `wakeFd` was readable.
    pub fn woke(self: *Server, raised: bool) void {
        if (self.wakeFd() != null) self.wake.disarm(raised);
    }

    pub fn handler(self: *Server) proto.Handler {
        return proto.Handler.init(self);
    }

    pub fn createPane(self: *Server, size: s.Size) !*s.Pane {
        const id = try std.fmt.allocPrint(self.allocator, "p{d}", .{self.next_pane});
        defer self.allocator.free(id);
        self.next_pane = try std.math.add(u64, self.next_pane, 1);
        const p = try s.Pane.create(self.allocator, id, size, self.config);
        errdefer p.destroy();
        try p.setImages(self.paneImages());
        try self.panes.append(self.allocator, p);
        return p;
    }

    pub fn removePane(self: *Server, p: *s.Pane) void {
        p.removed = true;
        // Close the master in the removal turn (hangs up the
        // terminal); the Vt and ring stay until streams have their CLOSE.
        if (p.pty) |*pty| pty.deinit();
        p.pty = null;
        // CLOSE follows any already-partially-written frame, through pump.
        for (self.attachments.items) |a| if (a.stream.pane == p) {
            a.stream.closed = true;
            a.stream.failure = "pane_removed";
        };
    }

    pub fn tick(self: *Server) anyerror!void {
        if (self.control) |h| if (h.tick) |f| try f(h.ptr);
    }

    pub fn allowFrame(_: *Server, conn: *const proto.Connection, kind: u16) bool {
        return conn.hasCap(stream_capability) and kind >= s.Kind.attach and kind <= s.Kind.exit;
    }

    fn peer(self: *Server, conn: *proto.Connection) !*Peer {
        for (self.peers.items) |*p| if (p.conn == conn) return p;
        try self.peers.append(self.allocator, .{ .conn = conn });
        return &self.peers.items[self.peers.items.len - 1];
    }

    fn paneImages(self: *const Server) s.Images {
        return .{ .bytes = self.image_bytes, .replies = self.images_shown };
    }

    /// `conn` draws images on its host terminal or does not. Programs in all
    /// panes get answers while some client does, whichever panes it shows:
    /// a program asks once, and may be on screen later. A client that only
    /// watches counts too, as it draws the same images.
    fn noteImages(self: *Server, conn: *proto.Connection, on: bool) !void {
        (try self.peer(conn)).images = on;
        self.updateImagesShown();
    }

    /// With no client attached, the one that left last decides.
    fn updateImagesShown(self: *Server) void {
        var attached = false;
        for (self.peers.items) |p| if (p.images) |on| {
            if (on) {
                self.images_shown = true;
                return;
            }
            attached = true;
        };
        if (attached) self.images_shown = false;
    }

    pub fn closed(self: *Server, conn: *proto.Connection) void {
        var i: usize = 0;
        while (i < self.attachments.items.len) {
            if (self.attachments.items[i].conn == conn) {
                self.attachments.orderedRemove(i).stream.destroy();
            } else i += 1;
        }
        for (self.peers.items, 0..) |*p, j| if (p.conn == conn) {
            p.seen.deinit(self.allocator);
            _ = self.peers.orderedRemove(j);
            break;
        };
        self.updateImagesShown();
        if (self.on_closed) |hook| hook.f(hook.context, conn);
        if (self.control) |h| h.vtable.closed(h.ptr, conn);
    }

    /// Open streams of `conn`, with those that still owe it an error.
    fn openStreams(self: *const Server, conn: *const proto.Connection) usize {
        var n: usize = 0;
        for (self.attachments.items) |x| {
            if (x.conn == conn and (!x.stream.closed or x.stream.failure != null)) n += 1;
        }
        return n;
    }

    /// What the snapshots of `conn`'s streams hold now.
    fn snapshots(self: *const Server, conn: *const proto.Connection) Snapshots {
        var out: Snapshots = .{};
        for (self.attachments.items) |x| if (x.conn == conn) {
            const held = x.stream.held();
            out.sum += held;
            out.largest = @max(out.largest, held);
            if (x.stream.waiting and !x.stream.closed) out.waiting = true;
        };
        return out;
    }

    /// The stream whose turn it is to encode, of those that want to and may.
    fn nextToEncode(self: *const Server, peer_state: *Peer, now: i64) ?u32 {
        var after: ?u32 = null;
        var first: ?u32 = null;
        for (self.attachments.items) |x| {
            if (x.conn != peer_state.conn or !x.stream.wantsEncode()) continue;
            if (!peer_state.mayEncode(x.stream.pane, now)) continue;
            first = @min(first orelse x.id, x.id);
            if (x.id > peer_state.encode_turn) after = @min(after orelse x.id, x.id);
        }
        return after orelse first;
    }

    fn fail(self: *Server, conn: *proto.Connection, stream: u32, code: []const u8) !void {
        const bytes = try std.json.Stringify.valueAlloc(
            self.allocator,
            .{
                .code = code,
                .message = @import("../core/error_text.zig").plain(code),
                .data = .{ .supported = [_][]const u8{ Vt.ghostty_format, "vt" } },
            },
            .{},
        );
        defer self.allocator.free(bytes);
        try conn.sendMessage(
            .{ .frame = .{ .kind = proto.Kind.err, .stream = stream, .payload = bytes } },
        );
        if (stream == 0) conn.closing = true;
    }

    pub fn message(self: *Server, conn: *proto.Connection, msg: proto.Message) anyerror!void {
        if (msg == .ndjson) {
            if (self.control) |h| return h.vtable.message(h.ptr, conn, msg);
            // The embedding product supplies its schema dispatcher.
            return;
        }

        const f = msg.frame;
        if (!conn.hasCap(stream_capability)) return self.fail(conn, 0, "protocol.bad_frame");
        const now = monotonicMs();
        var found: ?*s.Stream = null;
        for (self.attachments.items) |a| if (a.conn == conn and a.id == f.stream) {
            found = a.stream;
            break;
        };

        if (f.kind == s.Kind.attach) {
            const p = try self.peer(conn);
            if (f.stream == 0 or f.stream % 2 == 0 or f.stream <= p.high)
                return self.fail(conn, 0, "protocol.bad_frame");
            p.high = f.stream;
            if (self.openStreams(conn) >= self.max_streams)
                return self.fail(conn, f.stream, "conflict.stream_limit");
            const parsed = std.json.parseFromSlice(
                Value,
                self.allocator,
                f.payload,
                .{},
            ) catch return self.fail(conn, f.stream, "invalid_params");
            defer parsed.deinit();
            const id = json.str(parsed.value, "pane") orelse return self.fail(
                conn,
                f.stream,
                "invalid_params",
            );
            const grants = if (self.authorize) |auth|
                auth(self.auth_context, conn, id)
            else
                s.Grants{};
            if (!grants.read) return self.fail(conn, f.stream, "denied.read");
            var pane: ?*s.Pane = null;
            for (self.panes.items) |candidate| if (!candidate.removed and
                std.mem.eql(u8, id, candidate.id))
            {
                pane = candidate;
                break;
            };
            const target = pane orelse return self.fail(conn, f.stream, "not_found.pane");
            const options = parseOptions(parsed.value, null) catch |err| return self.fail(
                conn,
                f.stream,
                parseCode(err),
            );
            const stream = s.Stream.create(
                target,
                self.source,
                options,
                grants,
                now,
            ) catch |err| return self.fail(
                conn,
                f.stream,
                if (err == error.DeniedRead) "denied.read" else "invalid_params",
            );
            errdefer stream.destroy();
            try self.noteImages(conn, options.images);
            try self.attachments.append(
                self.allocator,
                .{ .conn = conn, .id = f.stream, .stream = stream },
            );
            return;
        }

        const stream = found orelse {
            const p = try self.peer(conn);
            return self.fail(conn, if (f.stream != 0 and
                f.stream % 2 == 1 and
                f.stream <= p.high) f.stream else 0, "protocol.bad_frame");
        };

        if (self.authorize) |auth| {
            stream.grants = auth(self.auth_context, conn, stream.pane.id);
            if (!stream.grants.read) {
                stream.failure = "denied.read";
                stream.closed = true;
            }
        }

        if (stream.closed) return;
        if (f.kind == proto.Kind.close or f.kind == proto.Kind.err) {
            stream.closed = true;
            return;
        }

        if (stream.phase == .attached) {
            stream.failure = "protocol.bad_frame";
            stream.closed = true;
            return;
        }

        switch (f.kind) {
            s.Kind.input => stream.inputBytes(f.payload, now) catch {
                stream.failure = "unavailable.input";
                stream.closed = true;
            },
            s.Kind.resize, s.Kind.resync => {
                const parsed = std.json.parseFromSlice(
                    Value,
                    self.allocator,
                    f.payload,
                    .{},
                ) catch {
                    stream.failure = "invalid_params";
                    stream.closed = true;
                    return;
                };
                defer parsed.deinit();
                if (f.kind == s.Kind.resize) {
                    const sz = parseSize(parsed.value) catch {
                        stream.failure = "invalid_params";
                        stream.closed = true;
                        return;
                    };
                    // The colours the screen paints changed: they reach
                    // the pane's answers now, with no resync.
                    if (json.get(parsed.value, "colors")) |colors| {
                        stream.options.colors = parseColors(colors) catch {
                            stream.failure = "invalid_params";
                            stream.closed = true;
                            return;
                        };
                        if (stream.grants.write) {
                            stream.pane.colors_seq += 1;
                            stream.colors_at = stream.pane.colors_seq;
                        }
                        stream.pane.updateColors();
                    }
                    if (json.get(parsed.value, "images")) |on| {
                        if (on != .bool) {
                            stream.failure = "invalid_params";
                            stream.closed = true;
                            return;
                        }
                        stream.options.images = on.bool;
                        try self.noteImages(conn, on.bool);
                    }
                    try stream.viewport(sz, now);
                } else {
                    var options = parseOptions(parsed.value, stream.askedOptions()) catch |err| {
                        stream.failure = parseCode(err);
                        stream.closed = true;
                        return;
                    };
                    options.@"resume" = null;
                    if (json.get(parsed.value, "colors") != null and stream.grants.write) {
                        stream.pane.colors_seq += 1;
                        stream.colors_at = stream.pane.colors_seq;
                    }
                    if (json.get(parsed.value, "cell") != null and stream.grants.write)
                        stream.noteCell();
                    stream.requestResync(options);
                    try self.noteImages(conn, options.images);
                    try stream.viewport(options.size, now);
                    // Only INPUT and a frame that itself says
                    // claim: true make a writer active; the ATTACH value is not reused.
                    const claims = if (json.get(parsed.value, "claim")) |c|
                        c == .bool and c.bool
                    else
                        false;
                    if (claims) try stream.pane.activity(stream, now);
                    try stream.pane.updateCell();
                }
            },
            else => {
                stream.failure = "protocol.bad_frame";
                stream.closed = true;
            },
        }
    }

    /// Service panes regardless of socket readiness, then queue at most one
    /// frame per empty connection. Call around proto.Server.poll(0); the owner
    /// may poll PTY masters alongside the transport fd with its next deadline.
    pub fn pump(self: *Server, now: i64) !void {
        // Before the panes read more output, which may ask about images.
        for (self.panes.items) |p| p.setImages(self.paneImages()) catch |err| {
            if (err == error.OutOfMemory) return err;
            std.log.warn("pane {s}: image limit not set: {s}", .{ p.id, @errorName(err) });
        };
        for (self.panes.items) |p| p.service(now) catch |err| {
            if (err == error.OutOfMemory) return err;
            // One pane's PTY or emulator failure must not end the loop:
            // retire the pane as exited so its fd leaves the poll set.
            std.log.warn("pane {s} retired: {s}", .{ p.id, @errorName(err) });
            p.retire();
        };

        for (self.peers.items) |*peer_state| {
            const conn = peer_state.conn;
            if (conn.closing or conn.output.items.len != 0) continue;
            // Round-robin streams, including idle ones, for split-pane peers.
            var chosen: ?usize = null;
            var fallback: ?usize = null;
            for (self.attachments.items, 0..) |a, i| {
                if (a.conn != conn or (a.stream.closed and a.stream.failure == null)) continue;
                if (fallback == null or a.id < self.attachments.items[fallback.?].id) fallback = i;
                if (a.id > peer_state.turn and
                    (chosen == null or a.id < self.attachments.items[chosen.?].id)) chosen = i;
            }
            const start = chosen orelse fallback orelse continue;
            const snapshots_held = self.snapshots(conn);
            // An encode can take tens of milliseconds, and nothing is served
            // meanwhile: a turn has one, also when its snapshot does not fit.
            var encoded = false;
            const due = self.nextToEncode(peer_state, now);
            // Try every stream once; an idle first stream must not starve others.
            for (0..self.attachments.items.len) |delta| {
                const a = self.attachments.items[(start + delta) % self.attachments.items.len];
                if (a.conn != conn) continue;
                if (a.stream.failure) |code| if (std.mem.eql(u8, code, "pane_removed")) {
                    a.stream.failure = null;
                    try conn.sendMessage(
                        .{
                            .frame = .{
                                .kind = proto.Kind.close,
                                .stream = a.id,
                                .payload = "{\"reason\":\"pane_removed\"}",
                            },
                        },
                    );
                    peer_state.turn = a.id;
                    break;
                };
                if (self.authorize) |auth| {
                    a.stream.grants = auth(self.auth_context, conn, a.stream.pane.id);
                    if (!a.stream.grants.read) {
                        a.stream.failure = "denied.read";
                        a.stream.closed = true;
                    }
                }
                if (a.stream.wantsEncode()) {
                    if (encoded or a.id != due) continue;
                    // Also when it then has to wait for room.
                    peer_state.encode_turn = a.id;
                    try peer_state.seen.ensureUnusedCapacity(self.allocator, 1);
                }
                a.stream.encoded = null;
                a.stream.room = snapshots_held.room(self.snapshot_budget);
                a.stream.hurry = snapshots_held.waiting;
                const next_frame = a.stream.next(conn.max_frame, now) catch |err| blk: {
                    if (err == error.OutOfMemory) return err;
                    // A failed snapshot/stream cannot terminate other peers.
                    a.stream.failure = "internal.snapshot";
                    a.stream.closed = true;
                    break :blk try a.stream.next(conn.max_frame, now);
                };
                if (a.stream.encoded) |bytes| {
                    encoded = true;
                    peer_state.encoded(a.stream.pane, now, bytes);
                }
                if (next_frame) |frame| {
                    defer frame.deinit(self.allocator);
                    try conn.sendMessage(
                        .{
                            .frame = .{
                                .kind = frame.kind,
                                .stream = a.id,
                                .payload = frame.payload,
                            },
                        },
                    );
                    peer_state.turn = a.id;
                    break;
                }
            }
        }

        // Closed attachments no longer retain snapshot buffers or affect size.
        var i: usize = 0;
        while (i < self.attachments.items.len) {
            const a = self.attachments.items[i];
            if (a.stream.closed and a.stream.failure == null) {
                self.attachments.orderedRemove(i).stream.destroy();
            } else i += 1;
        }

        i = 0;
        while (i < self.panes.items.len) {
            const p = self.panes.items[i];
            if (p.removed and p.streams.items.len == 0) {
                _ = self.panes.orderedRemove(i);
                for (self.peers.items) |*peer_state| _ = peer_state.seen.remove(p);
                p.destroy();
            } else i += 1;
        }
    }
};

const Snapshots = struct {
    sum: u64 = 0,
    largest: u64 = 0,
    /// A stream waits for room.
    waiting: bool = false,

    /// The most bytes one more snapshot may hold, so that all but the
    /// largest stay within `budget`.
    fn room(self: Snapshots, budget: u64) u64 {
        if (self.sum <= budget) return std.math.maxInt(u64);
        return budget -| (self.sum - self.largest);
    }
};

test "one more snapshot leaves all but the largest within the budget" {
    // (sum, largest, room) for a budget of 100.
    const all = std.math.maxInt(u64);
    for ([_][3]u64{
        .{ 0, 0, all },
        .{ 100, 60, all },
        .{ 101, 60, 59 },
        .{ 900, 900, 100 },
        .{ 1000, 900, 0 },
    }) |c| {
        const held: Snapshots = .{ .sum = c[0], .largest = c[1] };
        try std.testing.expectEqual(c[2], held.room(100));
    }
}

fn uint(v: Value) !u64 {
    if (v != .integer or v.integer < 0 or v.integer > 9007199254740991) return error.InvalidParams;
    return @intCast(v.integer);
}

fn parseSize(v: Value) !s.Size {
    const cols = try uint(json.get(v, "cols") orelse return error.InvalidParams);
    const rows = try uint(json.get(v, "rows") orelse return error.InvalidParams);
    if (cols == 0 or rows == 0 or cols > 65535 or rows > 65535) return error.InvalidParams;
    return .{ .cols = @intCast(cols), .rows = @intCast(rows) };
}

fn parseCode(err: anyerror) []const u8 {
    return switch (err) {
        error.UnsupportedMode => "unsupported.mode",
        error.UnsupportedFormat => "unsupported.snapshot_format",
        else => "invalid_params",
    };
}

/// The colours a screen paints a pane in: `fg`, `bg`, `cursor` and a
/// `palette` of 16, each `#rrggbb`. An empty object is none.
fn parseColors(v: Value) !?Vt.QueryColors {
    if (v != .object) return error.InvalidParams;
    var out: Vt.QueryColors = .{};
    inline for (.{ "fg", "bg", "cursor" }) |key| {
        if (json.get(v, key)) |color| @field(out, key) = try parseRgb(color);
    }
    if (json.get(v, "palette")) |palette| {
        if (palette != .array or palette.array.items.len != 16) return error.InvalidParams;
        var ansi: [16][3]u8 = undefined;
        for (palette.array.items, 0..) |color, i| ansi[i] = try parseRgb(color);
        out.palette = ansi;
    }
    return if (std.meta.eql(out, Vt.QueryColors{})) null else out;
}

fn parseRgb(color: Value) ![3]u8 {
    if (color != .string or color.string.len != 7 or color.string[0] != '#')
        return error.InvalidParams;
    var rgb: [3]u8 = undefined;
    for (0..3) |i| rgb[i] = std.fmt.parseInt(
        u8,
        color.string[1 + 2 * i ..][0..2],
        16,
    ) catch return error.InvalidParams;
    return rgb;
}

fn parseOptions(v: Value, current: ?s.Options) !s.Options {
    if (v != .object) return error.InvalidParams;
    var out = current orelse s.Options{};
    if (json.get(v, "mode")) |mode| {
        if (mode != .string) return error.InvalidParams;
        out.mode = std.meta.stringToEnum(s.Mode, mode.string) orelse return error.UnsupportedMode;
    } else if (current == null) return error.InvalidParams;

    if (json.get(v, "formats")) |formats| {
        if (formats != .array or formats.array.items.len == 0) return error.InvalidParams;
        var selected: ?s.Format = null;
        for (formats.array.items) |f| {
            if (f != .string) return error.InvalidParams;
            if (selected == null and std.mem.eql(u8, f.string, "vt")) selected = .vt;
            if (selected == null and
                out.mode != .raw and
                std.mem.eql(u8, f.string, Vt.ghostty_format)) selected = .ghostty;
        }
        out.format = selected orelse return error.UnsupportedFormat;
    } else if (current == null) return error.InvalidParams;

    if (out.mode == .raw and out.format != .vt) return error.UnsupportedFormat;
    if (json.get(v, "size")) |size| {
        out.size = try parseSize(size);
    } else if (current == null) return error.InvalidParams;

    if (json.get(v, "history")) |h| out.history = try uint(h);
    if (json.get(v, "claim")) |claim| {
        if (claim != .bool) return error.InvalidParams;
        out.claim = claim.bool;
    }
    if (json.get(v, "images")) |on| {
        if (on != .bool) return error.InvalidParams;
        out.images = on.bool;
    }

    if (json.get(v, "resume")) |r| {
        if (current != null) return error.InvalidParams;
        out.@"resume" = .{
            .source = json.str(r, "source") orelse return error.InvalidParams,
            .offset = try uint(json.get(r, "offset") orelse return error.InvalidParams),
        };
    }

    if (json.get(v, "colors")) |colors| out.colors = try parseColors(colors);
    if (json.get(v, "cell")) |cell| {
        if (cell != .object) return error.InvalidParams;
        const w = try uint(json.get(cell, "width") orelse return error.InvalidParams);
        const h = try uint(json.get(cell, "height") orelse return error.InvalidParams);
        // 8.1: each at least 1. 4096 px is far past any real cell.
        if (w == 0 or h == 0 or w > 4096 or h > 4096) return error.InvalidParams;
        out.cell = .{ .width = @intCast(w), .height = @intCast(h) };
    }

    return out;
}

test "ATTACH.cell is parsed and checked" {
    const base = "{\"mode\":\"emulate\",\"formats\":[\"vt\"],\"size\":{\"cols\":80,\"rows\":24}";
    const good = try std.json.parseFromSlice(
        Value,
        std.testing.allocator,
        base ++ ",\"cell\":{\"width\":9,\"height\":18}}",
        .{},
    );
    defer good.deinit();
    try std.testing.expectEqual(
        Vt.CellSize{ .width = 9, .height = 18 },
        (try parseOptions(good.value, null)).cell.?,
    );
    for ([_][]const u8{
        "{\"width\":0,\"height\":18}",
        "{\"width\":9}",
        "{\"width\":9,\"height\":5000}",
        "[9,18]",
        "{\"width\":-1,\"height\":1}",
    }) |bad| {
        const json_text = try std.mem.concat(
            std.testing.allocator,
            u8,
            &.{ base, ",\"cell\":", bad, "}" },
        );
        defer std.testing.allocator.free(json_text);
        const parsed = try std.json.parseFromSlice(Value, std.testing.allocator, json_text, .{});
        defer parsed.deinit();
        try std.testing.expectError(error.InvalidParams, parseOptions(parsed.value, null));
    }
}
