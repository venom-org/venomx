//! Pane state machine. All calls belong to one reactor thread.
//! Frames are generated lazily: one in-flight frame per connection, never a
//! per-client copy of PTY output. Call next only after the prior frame drains.

const std = @import("std");
const omitNull = @import("proto").json.omitNull;
const Vt = @import("vt").Vt;
const Pty = @import("pty.zig").Pty;
const Wake = @import("reader.zig").Wake;
const cwd_report = @import("../core/cwd_report.zig");
const signalName = @import("../core/os.zig").signalName;
pub const Size = Vt.Size;

pub const Kind = struct {
    pub const attach = 0x100;
    pub const attached = 0x101;
    pub const snapshot = 0x102;
    pub const ready = 0x103;
    pub const pty = 0x104;
    pub const scrollback = 0x105;
    pub const input = 0x106;
    pub const resize = 0x107;
    pub const resync = 0x108;
    pub const exit = 0x109;
};

pub const Policy = enum { latest, smallest, fixed };

pub const Config = struct {
    raw_clipboard: enum { external, off } = .external,
    ring_bytes: usize = 1048576,
    client_backlog_bytes: usize = 1048576,
    size_policy: Policy = .latest,
    fixed_size: Size = .{ .cols = 120, .rows = 40 },
    latest_hold_ms: u32 = 1000,
    resize_coalesce_ms: u32 = 30,
    /// The scrollback each new pane keeps at least, set when the pane is
    /// made. Once full, a pane holds up to about a tenth plus two pages
    /// more: the emulator trims whole pages.
    max_history_rows: u64 = 2000,

    pub fn check(self: Config) !void {
        if (self.ring_bytes < 65536 or
            self.client_backlog_bytes > self.ring_bytes or
            self.fixed_size.cols == 0 or
            self.fixed_size.rows == 0 or
            self.latest_hold_ms > 10000 or
            self.resize_coalesce_ms > 10000) return error.InvalidConfig;
    }
};

pub const Mode = enum { emulate, raw };
/// Reactor fairness. A pane's reader thread reads its PTY; each turn the
/// reactor emulates at most `read_burst` bytes of what it read, in slices
/// that start at `feed_chunk_min` and double up to `feed_chunk_max`, until
/// the pane's per-turn time budget is spent; the rest waits in the reader's
/// queue for the next turn. Doubling keeps the overshoot near the budget
/// when bytes are slow and the call count low when they are fast. Emulation
/// cost per byte varies by orders of magnitude (short lines, controls, Debug
/// builds), so only a time bound guarantees sockets a turn while `yes` floods.
pub const read_burst = 65536;
pub const feed_chunk_min = 64;
pub const feed_chunk_max = 16384;
pub const service_budget_us = 4000;
/// Largest PTY frame payload, whatever `max_frame` allows. The
/// overflow check runs between frames and a connection's other streams wait
/// behind a frame, so this bounds both for a slow reader: 1 s at 256 KiB/s. It
/// also bounds the send buffer that PTY output leaves on a connection. A pane
/// produces at most `read_burst` per turn, so one stream's frames keep up.
pub const pty_frame_max = 262144;
/// What a SCROLLBACK payload holds before its bytes.
const scrollback_header = 21;
/// Largest piece of a record that takes several SCROLLBACK frames, for the
/// same reason: output of this pane and of its connection's others goes
/// between two pieces. Only the pixels of images make such records.
pub const record_piece_max = 262144;
/// After the leader is reaped, unread output is emulated for at most this
/// long before the exit is published (a kill's time is bounded). It
/// also bounds an escaped descendant that keeps the terminal flooded.
pub const exit_drain_ms = 500;

/// Pacing. The reactor can emulate a flood faster than an attached screen
/// takes it for a moment, while the screen draws: a screen more than
/// `client_backlog_bytes` behind is dropped to a resync, which costs it a
/// snapshot and its scrollback. So when the fastest live stream of a pane
/// is more than half that behind, the pane may skip emulating while the
/// stream catches up, spending a small credit of time: at most `credit_us`,
/// earned back at `earn_percent` of the time that passes. While a pane
/// holds, the reactor sleeps no longer than its credit left, rounded up to a
/// millisecond, so a hold lasts at most the credit plus one such turn. A
/// stream that spends it all, or overflows, is slower than the program: for
/// it the resync is the fast path, so the pane stops holding until no live
/// stream has been more than half its backlog behind for `calm_us`, and it
/// overflows and resyncs as it would without pacing. A stuck screen costs a pane its
/// credit once; a pane with no screen never waits. Only the fastest stream
/// counts: a slow watcher next to a fast writer holds nothing.
pub const Pace = struct {
    pub const credit_us = 4000;
    pub const earn_percent = 5;
    pub const calm_us = 150_000;

    /// How far the fastest live stream is behind the head.
    pub const Lag = enum {
        /// No live stream.
        none,
        within,
        /// More than half its backlog.
        behind,
    };

    credit: i64 = credit_us,
    /// When `credit` was last brought up to date.
    at: i64 = 0,
    /// Whether the last turn held.
    holding: bool = false,
    /// All the time spent holding.
    held_us: i64 = 0,
    /// The credit ran out or the fastest stream overflowed: no holding
    /// until no live stream has been behind since `calm_since` for
    /// `calm_us`.
    resting: bool = false,
    calm_since: ?i64 = null,

    /// Whether to skip emulating this turn.
    pub fn hold(self: *Pace, lag: Lag, now: i64) bool {
        const elapsed = now - self.at;
        self.at = now;
        if (self.holding) {
            self.credit -= elapsed;
            self.held_us += elapsed;
        }
        self.credit = @min(credit_us, self.credit + @divTrunc(elapsed * earn_percent, 100));
        self.holding = false;

        switch (lag) {
            // A stream resyncing after an overflow counts as calm: waiting
            // for it to be live and keep up for `calm_us` first left most
            // floods without pacing and cost styled ones an overflow more,
            // while the credit already bounds holds for a stream that
            // overflows every time.
            .none, .within => {
                const since = self.calm_since orelse now;
                self.calm_since = since;
                if (now - since >= calm_us) self.resting = false;
                return false;
            },
            .behind => self.calm_since = null,
        }
        if (self.resting) return false;
        if (self.credit <= 0) {
            self.resting = true;
            return false;
        }
        self.holding = true;
        return true;
    }

    /// The longest the reactor may sleep while this pane holds.
    pub fn sleepUs(self: *const Pace) ?i64 {
        return if (self.holding) @max(0, self.credit) else null;
    }

    /// The fastest stream overflowed: rest, as when the credit runs out.
    pub fn overflowed(self: *Pace) void {
        self.resting = true;
        self.holding = false;
    }
};

test "Pace spends its credit, rests until a stream keeps up, and earns it back" {
    var pace: Pace = .{};
    // Behind and staying behind (a slow or stuck screen): holds while the
    // credit lasts, then rests however long it stays behind.
    var now: i64 = 0;
    while (now < 1_000_000) : (now += 500) _ = pace.hold(.behind, now);
    try std.testing.expect(pace.held_us >= Pace.credit_us and pace.held_us <= Pace.credit_us + 1000);

    // Keeps up for less than `calm_us`: still resting.
    try std.testing.expect(!pace.hold(.within, now));
    try std.testing.expect(!pace.hold(.behind, now + Pace.calm_us / 2));
    // Behind again restarts the calm.
    try std.testing.expect(!pace.hold(.none, now + Pace.calm_us + 1));
    try std.testing.expect(!pace.hold(.within, now + Pace.calm_us + 2));
    try std.testing.expect(!pace.hold(.behind, now + Pace.calm_us + 3));
    // Keeps up for `calm_us`, which also earns the credit back.
    now += 2 * Pace.calm_us;
    try std.testing.expect(!pace.hold(.within, now));
    now += Pace.calm_us;
    try std.testing.expect(!pace.hold(.within, now));
    try std.testing.expectEqual(@as(i64, Pace.credit_us), pace.credit);
    try std.testing.expect(pace.hold(.behind, now));
    try std.testing.expectEqual(@as(?i64, Pace.credit_us), pace.sleepUs());

    // An overflow rests it the same way, credit or not.
    pace.overflowed();
    try std.testing.expectEqual(@as(?i64, null), pace.sleepUs());
    try std.testing.expect(!pace.hold(.behind, now + 1));
    try std.testing.expect(!pace.hold(.within, now + 2));
    try std.testing.expect(!pace.hold(.within, now + 2 + Pace.calm_us));
    try std.testing.expect(pace.hold(.behind, now + 3 + Pace.calm_us));
}

/// The rate limit on the snapshots one stream gets for one cause: a token
/// bucket. A snapshot costs one token, and one more for each
/// `bytes_per_token` it holds, as images make large ones. Its size is known
/// only once it is encoded, so a stream may take one whenever it has a token
/// and then owes the rest. A stream may take `burst` small snapshots back to
/// back and earns a token every `refill_ms`. Without images a snapshot costs
/// the reactor up to 1.5 ms, with them 2 to 3 ms for each token, so a client
/// that always wants the next costs 1 to 3% of its time.
pub const SnapshotBudget = struct {
    pub const burst = 4;
    pub const refill_ms = 100;
    pub const bytes_per_token = 8 << 20;

    /// Negative while the stream owes for a large snapshot.
    tokens: i64 = burst,
    /// When the bucket last earned a token, or last started to spend.
    since: i64 = 0,

    /// Whether the stream may take a snapshot at `now` (ms).
    pub fn ready(self: *SnapshotBudget, now: i64) bool {
        if (self.tokens < burst) {
            const earned = @divFloor(now - self.since, refill_ms);
            if (earned > 0) {
                self.tokens = @min(burst, self.tokens + earned);
                self.since += earned * refill_ms;
            }
        }
        return self.tokens > 0;
    }

    /// The stream took a snapshot of `bytes` at `now`.
    pub fn spend(self: *SnapshotBudget, now: i64, bytes: u64) void {
        // Time that passed with a full bucket pays off nothing.
        _ = self.ready(now);
        if (self.tokens == burst) self.since = now;
        self.tokens -= @intCast(1 + bytes / bytes_per_token);
    }
};

test "SnapshotBudget: a full bucket earns nothing towards a snapshot that comes late" {
    var budget: SnapshotBudget = .{};
    budget.spend(0, 0);
    // Granted at 0, encoded only at 5000: four tokens by then, and four owed.
    budget.spend(5000, 7 * SnapshotBudget.bytes_per_token);
    try std.testing.expect(!budget.ready(5499));
    try std.testing.expect(budget.ready(5500));
}

test "SnapshotBudget spends a burst, then earns one token per refill" {
    const large = 7 * SnapshotBudget.bytes_per_token;
    // (now, bytes, granted): four at once, then one per 100 ms, then a full
    // bucket. A large snapshot needs one token and is paid off after it.
    const steps = [_]struct { i64, u64, bool }{
        .{ 0, 0, true },        .{ 0, 1 << 20, true },  .{ 0, 0, true },
        .{ 0, 0, true },        .{ 0, 0, false },       .{ 99, 0, false },
        .{ 100, 0, true },      .{ 150, 0, false },     .{ 210, 0, true },
        .{ 299, 0, false },     .{ 300, 0, true },      .{ 2000, 0, true },
        .{ 2000, 0, true },     .{ 2000, 0, true },     .{ 2000, 0, true },
        .{ 2000, 0, false },    .{ 2100, large, true }, .{ 2899, 0, false },
        .{ 2900, large, true }, .{ 3699, 0, false },    .{ 9000, large, true },
        .{ 9499, 0, false },    .{ 9500, 0, true },
    };
    var budget: SnapshotBudget = .{};
    for (steps, 0..) |step, i| {
        errdefer std.debug.print("step {d}\n", .{i});
        const granted = budget.ready(step[0]);
        try std.testing.expectEqual(step[2], granted);
        if (granted) budget.spend(step[0], step[1]);
    }
}

/// Where the first ESC c at or after `from` starts, if any. Styled output
/// has an ESC every few bytes and almost never ESC c, so this compares each
/// byte and the one after it a vector at a time instead of stopping at
/// every ESC.
fn findReset(bytes: []const u8, from: usize) ?usize {
    const n = std.simd.suggestVectorLength(u8) orelse 16;
    const V = @Vector(n, u8);
    var i = from;
    while (i + n < bytes.len) : (i += n) {
        const here: V = bytes[i..][0..n].*;
        const after: V = bytes[i + 1 ..][0..n].*;
        const miss = (here ^ @as(V, @splat(0x1b))) | (after ^ @as(V, @splat('c')));
        const hit = miss == @as(V, @splat(0));
        if (@reduce(.Or, hit)) return i + std.simd.firstTrue(hit).?;
    }

    while (i + 1 < bytes.len) : (i += 1) {
        if (bytes[i] == 0x1b and bytes[i + 1] == 'c') return i;
    }
    return null;
}

test findReset {
    // Longer than one vector, with an ESC every few bytes and no ESC c.
    const sgr = "\x1b[38;5;196m\x1b[1mw\x1b[0m\x1b[38;5;21mx\x1b[0m\x1b[1;4myz\x1b[0m";
    // (bytes, from, expected): the vector loop, its scalar tail, and both.
    const cases = [_]struct { []const u8, usize, ?usize }{
        .{ "", 0, null },
        .{ "\x1b", 0, null },
        .{ "c\x1b", 0, null },
        .{ "\x1bc", 0, 0 },
        .{ "\x1bc", 1, null },
        .{ "\x1b\x1bc", 0, 1 },
        .{ sgr, 0, null },
        .{ sgr ++ "\x1bc", 0, sgr.len },
        .{ "\x1bc" ++ sgr, 0, 0 },
        .{ sgr ++ "\x1bc" ++ sgr ++ "\x1bc", sgr.len + 2, 2 * sgr.len + 2 },
        .{ @as([63]u8, @splat('x')) ++ "\x1bc", 0, 63 },
        .{ @as([64]u8, @splat('x')) ++ "\x1b", 0, null },
    };
    for (cases, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        try std.testing.expectEqual(case[2], findReset(case[0], case[1]));
    }
}

pub fn nowUs() i64 {
    var ts: std.c.timespec = undefined;
    if (std.c.clock_gettime(std.c.CLOCK.MONOTONIC, &ts) != 0) unreachable;
    return @as(i64, @intCast(ts.sec)) * 1000000 + @divTrunc(ts.nsec, 1000);
}

pub const Format = enum {
    ghostty,
    vt,

    pub fn name(self: Format) []const u8 {
        return if (self == .ghostty) Vt.ghostty_format else "vt";
    }
};

/// An in-band notification's strings are cut to this many bytes.
pub const inband_max = 256;
/// In-band notifications kept between two product ticks.
pub const inband_queue = 16;
/// An OSC 9 or OSC 777 notification; `title` is empty for OSC 9.
pub const Inband = struct { title: []u8, body: []u8 };
/// The most bytes a clipboard write may carry; a larger one is dropped.
/// `clipboard.max_bytes` is at most this.
pub const clipboard_max = 1 << 20;
/// A clipboard write from the pane's program (OSC 52 and kin): the
/// selection and its decoded bytes, owned. Empty `data` clears it.
pub const Clipboard = struct { selection: Vt.ClipboardSelection, data: []u8 };
pub const Grants = struct { read: bool = true, write: bool = false };
pub const Resume = struct { source: []const u8, offset: u64 };

pub const Options = struct {
    mode: Mode = .emulate,
    format: Format = .ghostty,
    size: Size = .{ .cols = 80, .rows = 24 },
    history: u64 = 10000,
    claim: bool = true,
    @"resume": ?Resume = null,
    colors: ?Vt.QueryColors = null,
    /// The host's cell size in pixels.
    cell: ?Vt.CellSize = null,
    /// The client draws images on its host terminal. It never changes which
    /// bytes the client receives.
    images: bool = false,
};

/// The options that decide what a snapshot holds and how it is written.
const Contents = struct {
    mode: Mode,
    format: Format,
    history: u64,

    fn of(options: Options) Contents {
        return .{ .mode = options.mode, .format = options.format, .history = options.history };
    }

    fn apply(self: Contents, options: Options) Options {
        var out = options;
        out.mode = self.mode;
        out.format = self.format;
        out.history = self.history;
        return out;
    }
};

pub const OwnedFrame = struct {
    kind: u16,
    payload: []u8,

    pub fn deinit(self: OwnedFrame, a: std.mem.Allocator) void {
        a.free(self.payload);
    }
};

fn json(a: std.mem.Allocator, kind: u16, value: anytype) !OwnedFrame {
    return .{
        .kind = kind,
        .payload = try omitNull(a, value),
    };
}

const Ring = struct {
    bytes: []u8,
    head: u64 = 0,
    tail: u64 = 0,

    fn append(self: *Ring, bytes: []const u8) !void {
        const end = try std.math.add(u64, self.head, bytes.len);
        const keep = @min(bytes.len, self.bytes.len);
        const at: usize = @intCast((end - keep) % self.bytes.len);
        const first = @min(keep, self.bytes.len - at);
        const kept = bytes[bytes.len - keep ..];
        @memcpy(self.bytes[at..][0..first], kept[0..first]);
        @memcpy(self.bytes[0 .. keep - first], kept[first..]);
        self.head = end;
        self.tail = @max(self.tail, end -| self.bytes.len);
    }

    fn copy(self: Ring, at: u64, out: []u8) void {
        std.debug.assert(at >= self.tail and at + out.len <= self.head);
        const start: usize = @intCast(at % self.bytes.len);
        const first = @min(out.len, self.bytes.len - start);
        @memcpy(out[0..first], self.bytes[start..][0..first]);
        @memcpy(out[first..], self.bytes[0 .. out.len - first]);
    }
};

const Marker = struct {
    offset: u64,
    seq: u64,
    size: Size,
    /// Zero: unknown.
    cell: Vt.CellSize,
    rows: Vt.Rows,
};

/// `unknown`: an interrupted restored archive, whose historical exit was
/// never observed; EXIT then carries neither exit_code nor signal.
pub const Exit = union(enum) { code: u8, signal: []const u8, unknown };

pub const Images = struct { bytes: u64, replies: bool };

pub const Pane = struct {
    allocator: std.mem.Allocator,
    id: []u8,
    vt: Vt,
    pty: ?Pty = null,
    ring: Ring,
    config: Config,
    markers: std.ArrayList(Marker) = .empty,
    marker_seq: u64 = 0,
    streams: std.ArrayList(*Stream) = .empty,
    input: std.ArrayList(u8) = .empty,
    input_sent: usize = 0,
    callback_failed: bool = false,
    /// Query replies dropped because the program does not read its input.
    replies_dropped: u64 = 0,
    status: ?Exit = null,
    /// A supervised leader's reaped status; becomes `status` once the PTY
    /// output already written has been read, so it precedes EXIT.
    reaped: ?Exit = null,
    /// Input is frozen; query replies still flow.
    terminating: bool = false,
    /// Caller input bytes discarded by the freeze (doctor).
    discarded_input: u64 = 0,
    active: ?*Stream = null,
    active_at: i64 = 0,
    colors_seq: u64 = 0,
    cell_seq: u64 = 0,
    /// The pane's answers to XTVERSION, XTGETTCAP `TN` and the colour
    /// scheme query; `terminfo_name` borrows `terminfo_buf`.
    replies: Vt.Replies = .{ .xtversion = xtversion },
    /// The pane is focused on a screen whose host terminal has focus, as
    /// the last `setFocused` said.
    focused: bool = false,
    /// The last colour scheme the pane knew, which a change is reported
    /// against.
    scheme_known: ?Vt.ColorScheme = null,
    terminfo_buf: [128]u8 = undefined,
    /// What `setImages` last gave the `Vt`; null for a `Vt` it has not seen.
    images: ?Images = null,
    observers: Vt.Callbacks = .{},
    /// The pane's program rang a BEL since the product's last tick.
    /// An observation: it never carries approval or identity.
    bell_pending: bool = false,
    /// OSC 9 and OSC 777 notifications the program wrote since the product's
    /// last tick, oldest first, each string cut to `inband_max` bytes. An
    /// observation: it never carries approval or identity.
    inband: std.ArrayList(Inband) = .empty,
    /// The program's latest clipboard write since the product's last
    /// tick; an earlier one it replaced never mattered. An observation: it
    /// never carries approval or identity. Reads are never reported, so
    /// they go unanswered.
    clipboard: ?Clipboard = null,
    reset_observer: ?*const fn (?*anyopaque) void = null,
    previous_escape: bool = false,
    last_resize: ?i64 = null,
    pending_size: ?Size = null,
    /// A size the PTY already has, which the emulator takes once every byte
    /// the reader had queued by then is emulated (see `applySize`).
    resize_to: ?struct { size: Size, at: u64 } = null,
    resync_count: u64 = 0,
    removed: bool = false,
    /// When `service` first saw `reaped` (see `exit_drain_ms`), and how
    /// many bytes the reader had queued by then.
    reaped_at: ?i64 = null,
    reap_mark: u64 = 0,
    pace: Pace = .{},

    /// Heap allocation keeps the Vt's callback context stable.
    pub fn create(a: std.mem.Allocator, id: []const u8, size: Size, config: Config) !*Pane {
        try config.check();
        const p = try a.create(Pane);
        errdefer a.destroy(p);
        const owned_id = try a.dupe(u8, id);
        errdefer a.free(owned_id);
        const ring = try a.alloc(u8, config.ring_bytes);
        errdefer a.free(ring);
        p.* = .{
            .allocator = a,
            .id = owned_id,
            .vt = undefined,
            .ring = .{ .bytes = ring },
            .config = config,
        };

        const initial = if (config.size_policy == .fixed) config.fixed_size else size;
        p.vt = try Vt.init(
            a,
            .{
                .cols = initial.cols,
                .rows = initial.rows,
                .scrollback_lines = @import(
                    "../server/seam.zig",
                ).scrollback_lines orelse config.max_history_rows,
                .callbacks = .{
                    .context = p,
                    .write_pty = queryReply,
                    .program_status = programStatus,
                    .semantic_prompt = semanticPrompt,
                    .bell = bell,
                    .notification = notification,
                    .clipboard_write = clipboardWrite,
                },
                .replies = p.replies,
            },
        );

        return p;
    }

    /// The `TERM` the pane's program runs under, for XTGETTCAP `TN`. Longer
    /// than a terminfo name can be, or empty: no answer.
    pub fn setTerminfo(self: *Pane, name: []const u8) !void {
        const n = if (name.len > self.terminfo_buf.len) "" else name;
        @memcpy(self.terminfo_buf[0..n.len], n);
        self.replies.terminfo_name = self.terminfo_buf[0..n.len];
        try self.vt.setReplies(self.replies);
    }

    /// Bytes of image pixels the pane stores for each terminal screen (zero:
    /// none, and the ones it has go), and whether its program gets answers to
    /// its graphics commands.
    pub fn setImages(self: *Pane, images: Images) !void {
        if (std.meta.eql(self.images, @as(?Images, images))) return;
        try self.vt.setImageLimit(images.bytes);
        self.vt.setImageReplies(images.replies);
        self.images = images;
    }

    pub fn destroy(self: *Pane) void {
        std.debug.assert(self.streams.items.len == 0);
        if (self.pty) |*p| p.deinit();
        self.vt.deinit();
        self.allocator.free(self.id);
        self.allocator.free(self.ring.bytes);
        self.markers.deinit(self.allocator);
        self.streams.deinit(self.allocator);
        self.input.deinit(self.allocator);
        self.clearInband();
        self.inband.deinit(self.allocator);
        self.clearClipboard();
        self.allocator.destroy(self);
    }

    /// The working directory the program last reported (OSC 7 or a bare
    /// path), allocated from `a`; null when it reported none or named a host
    /// other than this one (`local_host`).
    pub fn cwd(self: *const Pane, a: std.mem.Allocator, local_host: []const u8) !?[]const u8 {
        return cwd_report.local(a, self.vt.pwd() catch null, local_host);
    }

    /// Config changes sizing on next activity; ring storage changes on next feed.
    pub fn reconfigure(self: *Pane, config: Config) !void {
        try config.check();
        self.config = config;
    }

    /// Runs `argv` on a new PTY; `wake` is raised when its reader has news.
    pub fn spawn(self: *Pane, argv: [*:null]const ?[*:0]const u8, wake: ?*Wake) !void {
        if (self.pty != null or self.status != null) return error.AlreadySpawned;
        var pty = try Pty.spawn(argv, self.vt.size());
        errdefer pty.deinit();
        try pty.startReader(self.allocator, wake);
        self.pty = pty;
    }

    fn programStatus(ctx: ?*anyopaque, value: Vt.ProgramStatus) void {
        const p: *Pane = @ptrCast(@alignCast(ctx.?));
        if (p.observers.program_status) |cb| cb(p.observers.context, value);
    }

    fn bell(ctx: ?*anyopaque) void {
        const p: *Pane = @ptrCast(@alignCast(ctx.?));
        p.bell_pending = true;
    }

    fn notification(ctx: ?*anyopaque, value: Vt.Notification) void {
        const p: *Pane = @ptrCast(@alignCast(ctx.?));
        // A flood waits for the product's limit, which folds what is past
        // it; past `inband_queue` in one turn the rest is dropped.
        if (p.inband.items.len >= inband_queue) return;
        const a = p.allocator;
        const title = a.dupe(u8, value.title[0..@min(value.title.len, inband_max)]) catch return;
        const body = a.dupe(u8, value.body[0..@min(value.body.len, inband_max)]) catch {
            a.free(title);
            return;
        };
        p.inband.append(a, .{ .title = title, .body = body }) catch {
            a.free(title);
            a.free(body);
        };
    }

    fn clipboardWrite(ctx: ?*anyopaque, value: Vt.ClipboardWrite) void {
        const p: *Pane = @ptrCast(@alignCast(ctx.?));
        // An oversized write still replaces the one before it: the
        // program meant neither to stay.
        p.clearClipboard();
        if (value.data.len > clipboard_max) return;
        const data = p.allocator.dupe(u8, value.data) catch return;
        p.clipboard = .{ .selection = value.selection, .data = data };
    }

    /// Forgets the pending clipboard write.
    pub fn clearClipboard(self: *Pane) void {
        if (self.clipboard) |c| self.allocator.free(c.data);
        self.clipboard = null;
    }

    /// Forgets the queued in-band notifications.
    pub fn clearInband(self: *Pane) void {
        for (self.inband.items) |x| {
            self.allocator.free(x.title);
            self.allocator.free(x.body);
        }
        self.inband.clearRetainingCapacity();
    }

    fn semanticPrompt(ctx: ?*anyopaque, value: Vt.SemanticPrompt) void {
        const p: *Pane = @ptrCast(@alignCast(ctx.?));
        if (p.observers.semantic_prompt) |cb| cb(p.observers.context, value);
    }

    pub fn updateColors(self: *Pane) void {
        var colors: Vt.QueryColors = .{};
        var latest: u64 = 0;
        for (self.streams.items) |client| if (client.grants.write and
            !client.closed and
            client.options.colors != null and
            client.colors_at > latest)
        {
            colors = client.options.colors.?;
            latest = client.colors_at;
        };

        if (self.active) |active| if (!active.closed) {
            if (active.options.colors) |host| {
                colors.fg = host.fg orelse colors.fg;
                colors.bg = host.bg orelse colors.bg;
                colors.cursor = host.cursor orelse colors.cursor;
                colors.palette = host.palette orelse colors.palette;
            }
        };

        self.vt.setQueryColors(colors);
        // CSI ? 996 n follows the background programs are told (OSC 11).
        const scheme: ?Vt.ColorScheme = if (colors.bg) |bg|
            (if (luma(bg) < 128) .dark else .light)
        else
            null;

        if (scheme != self.replies.color_scheme) {
            self.replies.color_scheme = scheme;
            // Only fails for an over-long name, which setTerminfo refuses.
            self.vt.setReplies(self.replies) catch {};
        }

        // A program that turned on mode 2031 hears of a new scheme unasked.
        if (scheme) |now| if (now != self.scheme_known) {
            self.scheme_known = now;
            if (self.vt.colorSchemeReports() catch false) queryReply(
                self,
                if (now == .dark) "\x1b[?997;1n" else "\x1b[?997;2n",
            );
        };
    }

    /// Whether the pane is focused on a screen whose host terminal has
    /// focus. A change tells a program that asked for focus reports (mode
    /// 1004): CSI I when it gains focus, CSI O when it loses it.
    pub fn setFocused(self: *Pane, on: bool) void {
        if (self.focused == on) return;
        self.focused = on;
        if (self.status == null and
            (self.vt.focusReports() catch false)) queryReply(self, if (on) "\x1b[I" else "\x1b[O");
    }

    fn queryReply(ctx: ?*anyopaque, bytes: []const u8) void {
        const p: *Pane = @ptrCast(@alignCast(ctx.?));
        p.queueInput(bytes) catch |err| switch (err) {
            // Replies to a program that never reads its input are worthless:
            // drop them rather than fail the pane or the server.
            error.InputBacklog => {
                if (p.replies_dropped == 0)
                    std.log.warn(
                        "pane {s}: input backlog full, dropping terminal query replies",
                        .{p.id},
                    );
                p.replies_dropped += bytes.len;
            },
            error.OutOfMemory => p.callback_failed = true,
        };
    }

    pub fn queueInput(self: *Pane, bytes: []const u8) !void {
        // Bounded, ordered queue. Never block output on a program not reading.
        if (self.input.items.len - self.input_sent + bytes.len > 1024 * 1024)
            return error.InputBacklog;
        if (self.input_sent != 0) {
            const rest = self.input.items[self.input_sent..];
            std.mem.copyForwards(u8, self.input.items, rest);
            self.input.items.len = rest.len;
            self.input_sent = 0;
        }
        try self.input.appendSlice(self.allocator, bytes);
    }

    /// Caller input (pane.send, INPUT frames). Discarded while terminating.
    pub fn userInput(self: *Pane, bytes: []const u8) !void {
        if (self.terminating) {
            self.discarded_input += bytes.len;
            return;
        }
        return self.queueInput(bytes);
    }

    /// Enter `terminating`: queued caller bytes never reach the PTY.
    pub fn freezeInput(self: *Pane) void {
        self.terminating = true;
        self.discarded_input += self.input.items.len - self.input_sent;
        self.input.clearRetainingCapacity();
        self.input_sent = 0;
    }

    /// Mark a pane whose PTY or emulator failed as exited with an unknown
    /// status: it is no longer read and the normal exit path runs.
    pub fn retire(self: *Pane) void {
        if (self.status != null) return;
        self.status = .unknown;
        self.terminating = false;
        self.pending_size = null;
        self.resize_to = null;
        self.pace.holding = false;
        self.input.clearRetainingCapacity();
        self.input_sent = 0;
        if (self.pty) |*p| p.stopReading();
    }

    pub fn feed(self: *Pane, bytes: []const u8) !void {
        if (self.status != null) return error.Exited;
        if (self.ring.bytes.len != self.config.ring_bytes) {
            const storage = try self.allocator.alloc(u8, self.config.ring_bytes);
            const tail = @max(self.ring.tail, self.ring.head -| storage.len);
            for (tail..self.ring.head) |offset|
                storage[offset % storage.len] = self.ring.bytes[offset % self.ring.bytes.len];
            self.allocator.free(self.ring.bytes);
            self.ring.bytes = storage;
            self.ring.tail = tail;
        }

        self.updateColors();
        if (self.reset_observer) |reset| {
            // Stop the emulator at every candidate RIS, including one split
            // across reads, so the reset is observed between the callbacks
            // of the bytes before and after it.
            var start: usize = 0;
            if (self.previous_escape and bytes.len > 0 and bytes[0] == 'c') {
                try self.feedReset(bytes[0..1], reset);
                start = 1;
            }
            while (findReset(bytes, start)) |escape| {
                try self.feedReset(bytes[start .. escape + 2], reset);
                start = escape + 2;
            }
            if (bytes.len > 0) self.previous_escape = bytes[bytes.len - 1] == 0x1b;
            try self.vt.feed(bytes[start..]);
        } else try self.vt.feed(bytes);

        try self.ring.append(bytes);
        while (self.markers.items.len > 0 and
            self.markers.items[0].offset < self.ring.tail) _ = self.markers.orderedRemove(0);
        if (self.callback_failed) return error.OutOfMemory;
    }

    /// Feeds `bytes`, which end in a candidate RIS, and observes a reset
    /// only if the emulator started a new epoch on its last byte.
    fn feedReset(self: *Pane, bytes: []const u8, reset: *const fn (?*anyopaque) void) !void {
        try self.vt.feed(bytes[0 .. bytes.len - 1]);
        const epoch = self.vt.rows().epoch;
        try self.vt.feed(bytes[bytes.len - 1 ..]);
        if (self.vt.rows().epoch != epoch) reset(self.observers.context);
    }

    /// The pane's reader has news, PTY output above all: the reactor must
    /// not sleep.
    /// Not while it holds for a stream: the screen's socket wakes it.
    pub fn backlogged(self: *const Pane) bool {
        const p = self.pty orelse return false;
        return self.status == null and !self.pace.holding and p.news();
    }

    /// How far the live stream nearest the head is behind (see `Pace`).
    fn lag(self: *const Pane) Pace.Lag {
        var best: ?u64 = null;
        for (self.streams.items) |st| if (!st.closed and st.phase == .live) {
            best = @max(best orelse 0, st.send_offset);
        };
        const offset = best orelse return .none;
        if (self.ring.head - offset > self.config.client_backlog_bytes / 2) return .behind;
        return .within;
    }

    /// Fair bounded PTY work; call even if no clients can write their sockets.
    pub fn service(self: *Pane, now: i64) !void {
        try self.tick(now);
        const p = if (self.pty) |*p| p else return;
        // An exited pane's master is no longer read: an escaped
        // descendant may still hold the terminal open.
        if (self.status != null) {
            self.pace.holding = false;
            p.stopReading();
            return self.settleSize();
        }
        if (self.reaped != null and self.reaped_at == null) {
            self.reaped_at = now;
            self.reap_mark = p.queuedTo();
            // Only a read after the reap shows the PTY drained.
            p.askDrain();
        }

        // Emulate within this pane's time budget, at least one slice per
        // turn, so every pane and socket gets a turn.
        const start = nowUs();
        const held = self.pace.hold(self.lag(), start);
        const deadline = start + service_budget_us;
        var left: usize = if (held) 0 else read_burst;
        var slice: usize = feed_chunk_min;
        while (left > 0) {
            try self.settleSize();
            const ready = try p.output();
            if (ready.len == 0) break;
            var n = @min(ready.len, slice, left);
            // Not past a pending size's position: it applies there.
            if (self.resize_to) |r| n = @min(n, r.at - p.consumedTo());
            try self.feed(ready[0..n]);
            p.consume(n);
            left -= n;
            if (nowUs() >= deadline) break;
            slice = @min(slice * 2, feed_chunk_max);
        }
        try self.settleSize();

        if (!p.eof and self.input_sent < self.input.items.len) {
            self.input_sent += try p.write(self.input.items[self.input_sent..]);
            if (self.input_sent == self.input.items.len) {
                self.input.clearRetainingCapacity();
                self.input_sent = 0;
            }
        }

        if (p.supervised) {
            // Reaped: publish once every byte the PTY held at the reap is
            // emulated (EOF, or an empty read since), without waiting on
            // escaped holders. After exit_drain_ms, once every byte queued
            // by the reap is emulated: only later output, a descendant's,
            // is cut off.
            if (self.reaped) |status| if (p.eof or
                p.drained() or
                (now - self.reaped_at.? >= exit_drain_ms and p.consumedTo() >= self.reap_mark))
            {
                self.status = status;
                self.pace.holding = false;
                self.terminating = false;
                self.input.clearRetainingCapacity();
                self.input_sent = 0;
                p.stopReading();
                try self.settleSize();
            };
        } else if (p.eof) if (try p.exited()) |status| {
            const signal = status & 0x7f;
            self.status = if (signal == 0)
                .{ .code = @intCast((status >> 8) & 255) }
            else
                .{ .signal = signalName(signal) };
            self.pace.holding = false;
            self.input.clearRetainingCapacity();
            self.input_sent = 0;
            p.stopReading();
            try self.settleSize();
        };
    }

    pub fn tick(self: *Pane, now: i64) !void {
        if (self.status != null) {
            self.pending_size = null;
            return;
        }
        if (self.pending_size) |sz| if (self.last_resize == null or
            now - self.last_resize.? >= self.config.resize_coalesce_ms) try self.applySize(sz, now);
    }

    /// The PTY takes the size at once. Output the reader had queued by then
    /// was written for the old size, so the emulator and the RESIZE marker
    /// take it once that output is emulated (`settleSize`); only output still
    /// in the kernel's buffer lands after the marker, and a program that
    /// redraws on SIGWINCH repaints over it. A second size before that
    /// replaces the first at the first one's position.
    fn applySize(self: *Pane, sz: Size, now: i64) !void {
        self.pending_size = null;
        if (std.meta.eql(self.ptySize(), sz)) return;
        if (self.pty) |p| if (!p.eof) try p.resize(sz, self.vt.cellSize());
        self.last_resize = now;
        const at = if (self.resize_to) |r| r.at else if (self.pty) |*p| p.queuedTo() else 0;
        self.resize_to = .{ .size = sz, .at = at };
        try self.settleSize();
    }

    /// The size the program was told: a pending one (see `applySize`) or
    /// the emulator's.
    pub fn ptySize(self: *const Pane) Size {
        return if (self.resize_to) |r| r.size else self.vt.size();
    }

    /// Resizes the emulator and records the marker once every byte queued
    /// before the size was emulated, or nothing more will be.
    fn settleSize(self: *Pane) !void {
        const r = self.resize_to orelse return;
        if (self.pty) |*p| if (p.reader != null and p.consumedTo() < r.at) return;
        try self.markers.ensureUnusedCapacity(self.allocator, 1);
        self.resize_to = null;
        if (std.meta.eql(self.vt.size(), r.size)) return;
        try self.vt.resize(r.size.cols, r.size.rows);
        self.mark();
    }

    /// Records the emulator's size and cell size at the head, for a RESIZE
    /// at that point of every stream. The caller reserved the marker.
    fn mark(self: *Pane) void {
        self.marker_seq += 1;
        const marker: Marker = .{
            .offset = self.ring.head,
            .seq = self.marker_seq,
            .size = self.vt.size(),
            .cell = self.vt.cellSize(),
            .rows = self.vt.rows(),
        };
        // Several resizes with no intervening bytes have the same effect as
        // the last one. This also bounds marker memory for idle panes.
        if (self.markers.items.len > 0 and
            self.markers.items[self.markers.items.len - 1].offset == self.ring.head)
        {
            self.markers.items[self.markers.items.len - 1] = marker;
        } else self.markers.appendAssumeCapacity(marker);
    }

    fn desiredSize(self: *Pane, now: i64, force: bool) !void {
        if (self.status != null) return;
        var sz = self.ptySize();
        switch (self.config.size_policy) {
            .fixed => sz = self.config.fixed_size,
            .latest => if (self.active) |s| {
                sz = s.options.size;
            },
            .smallest => {
                var found = false;
                for (self.streams.items) |s| if (s.grants.write and !s.closed) {
                    if (!found) {
                        sz = s.options.size;
                        found = true;
                    } else {
                        sz.cols = @min(sz.cols, s.options.size.cols);
                        sz.rows = @min(sz.rows, s.options.size.rows);
                    }
                };
            },
        }
        if (!force and
            self.last_resize != null and
            now - self.last_resize.? < self.config.resize_coalesce_ms)
        {
            self.pending_size = sz;
        } else try self.applySize(sz, now);
    }

    pub fn activity(self: *Pane, s: *Stream, now: i64) !void {
        if (!s.grants.write) return;
        // A closed writer holds nothing: the screen showing the pane now sizes it.
        if (self.active == null or
            self.active == s or
            self.active.?.closed or
            now - self.active_at >= self.config.latest_hold_ms)
        {
            self.active = s;
            self.active_at = now;
        }
        try self.desiredSize(now, false);
        try self.updateCell();
    }

    /// The cell size of the active writer, else of the most recent writer
    /// that sent one, into the Vt and the PTY.
    pub fn updateCell(self: *Pane) !void {
        var cell: Vt.CellSize = .{};
        var latest: u64 = 0;
        for (self.streams.items) |client| if (client.grants.write and
            !client.closed and
            client.options.cell != null and
            client.cell_at > latest)
        {
            cell = client.options.cell.?;
            latest = client.cell_at;
        };
        if (self.active) |active| if (!active.closed) if (active.options.cell) |c| {
            cell = c;
        };
        if (std.meta.eql(cell, self.vt.cellSize())) return;
        try self.markers.ensureUnusedCapacity(self.allocator, 1);
        try self.vt.setCellSize(cell);
        self.mark();
        if (self.pty) |p| if (!p.eof) try p.resize(self.ptySize(), cell);
    }
};

/// XTVERSION's answer: `venomx <version>`, as `venomx --version` prints.
pub const xtversion = "venomx " ++ @import("../core/version.zig").version;

/// Rec. 601 luma, 0 to 255.
fn luma(rgb: [3]u8) u32 {
    return (@as(u32, rgb[0]) * 299 + @as(u32, rgb[1]) * 587 + @as(u32, rgb[2]) * 114) / 1000;
}

pub const Stream = struct {
    pane: *Pane,
    source: []const u8,
    grants: Grants,
    options: Options,
    send_offset: u64,
    marker_seq: u64,
    resumed: bool,
    snap: u32 = 0,
    snap_offset: u64 = 0,
    ready: Vt.Ready = undefined,
    snapshot: ?Vt.SnapshotStream = null,
    replay: ?Vt.VtReplay = null,
    prefix_at: usize = 0,
    history_end: u64 = 0,
    history_done: bool = false,
    /// What is left of a record that takes several frames, in `snapshot`,
    /// and whether the snapshot ends with it.
    record: []const u8 = "",
    record_last: bool = false,
    /// Set by the server before each `next`: the most bytes a new snapshot
    /// may hold, and whether another stream of the connection waits for
    /// this one's to go.
    room: u64 = std.math.maxInt(u64),
    hurry: bool = false,
    /// The last snapshot did not fit in `room`, and its size: the next try
    /// is when that much fits.
    waiting: bool = false,
    wanted: u64 = 0,
    /// The bytes of the snapshot that `next` encoded, whether or not it could
    /// be sent. The server clears it before each call.
    encoded: ?u64 = null,
    /// The last frame in a hurry was backfill, so output is next.
    backfilled: bool = false,
    exit_sent: bool = false,
    phase: enum { attached, prepare, snapshot, ready, live, resync, closed } = .attached,
    reason: []const u8 = "requested",
    /// What the client's RESYNC asked for while a snapshot with other
    /// contents was on its way: the next snapshot, after that one's READY.
    asked: ?Contents = null,
    failure: ?[]const u8 = null,
    closed: bool = false,
    /// Bounds the snapshots after an overflow, and those the client asks
    /// for. Two, so that asking never delays an overflow's.
    overflows: SnapshotBudget = .{},
    requests: SnapshotBudget = .{},
    /// Which of the two the next snapshot is charged to. None for the attach
    /// snapshot and for a changed policy, neither of which a live client can
    /// repeat.
    charge: enum { none, overflows, requests } = .none,
    colors_at: u64 = 0,
    cell_at: u64 = 0,
    published_input: bool = false,
    published_clipboard: bool = false,

    pub fn create(
        p: *Pane,
        source: []const u8,
        options: Options,
        grants: Grants,
        now: i64,
    ) !*Stream {
        if (!grants.read) return error.DeniedRead;
        if (options.size.cols == 0 or options.size.rows == 0) return error.InvalidSize;
        const s = try p.allocator.create(Stream);
        errdefer p.allocator.destroy(s);
        const resumed = if (options.@"resume") |r|
            std.mem.eql(u8, source, r.source) and
                r.offset >= p.ring.tail and
                r.offset <= p.ring.head
        else
            false;

        s.* = .{
            .pane = p,
            .source = source,
            .grants = grants,
            .options = options,
            .send_offset = if (resumed) options.@"resume".?.offset else p.ring.head,
            .marker_seq = if (resumed) 0 else p.marker_seq,
            .resumed = resumed,
        };

        if (options.colors != null and grants.write) {
            p.colors_seq += 1;
            s.colors_at = p.colors_seq;
        }

        if (options.cell != null and grants.write) s.noteCell();
        // Never retain a borrowed JSON resume source.
        s.options.@"resume" = null;
        try p.streams.append(p.allocator, s);
        errdefer _ = p.streams.pop();
        errdefer if (p.active == s) {
            p.active = null;
        };

        if (options.claim)
            try p.activity(s, now)
        else if (p.config.size_policy == .smallest and grants.write)
            try p.desiredSize(now, false);

        try p.updateCell();
        return s;
    }

    /// This stream just sent a cell size: it is now the most recent one.
    pub fn noteCell(self: *Stream) void {
        self.pane.cell_seq += 1;
        self.cell_at = self.pane.cell_seq;
    }

    fn clearSnapshot(self: *Stream) void {
        if (self.snapshot) |*s| s.deinit(self.pane.allocator);
        if (self.replay) |s| s.deinit(self.pane.allocator);
        self.snapshot = null;
        self.replay = null;
        self.record = "";
    }

    /// The next call of `next` tries to encode a snapshot.
    pub fn wantsEncode(self: *const Stream) bool {
        return self.phase == .prepare and self.failure == null and !self.closed;
    }

    /// The bytes of the snapshot this stream holds.
    pub fn held(self: *const Stream) u64 {
        if (self.snapshot) |s| return s.bytes.len;
        if (self.replay) |s| return s.bytes.len;
        return 0;
    }

    pub fn destroy(self: *Stream) void {
        const p = self.pane;
        self.clearSnapshot();
        for (p.streams.items, 0..) |s, i| if (s == self) {
            _ = p.streams.orderedRemove(i);
            break;
        };
        const was_active = p.active == self;
        if (was_active) p.active = null;
        p.allocator.destroy(self);
        // The newest writer left sizes the pane now, so a pane another
        // screen took over gets that screen's size without a keystroke.
        if (was_active and p.config.size_policy == .latest) {
            var i = p.streams.items.len;
            while (i > 0) : (i -= 1) {
                const s = p.streams.items[i - 1];
                if (!s.grants.write or s.closed or !s.options.claim) continue;
                p.activity(s, @divTrunc(nowUs(), 1000)) catch {};
                break;
            }
        }
        // The cell size falls back to another writer's; best effort, as a
        // failed TIOCSWINSZ only leaves the old pixel size.
        p.updateCell() catch {};
    }

    pub fn inputBytes(self: *Stream, bytes: []const u8, now: i64) !void {
        if (!self.grants.write) {
            self.failure = "denied.write";
            self.closed = true;
            return;
        }
        if (self.pane.status != null) return;
        // Apply held geometry before input, then serialize this complete frame.
        try self.pane.activity(self, now);
        try self.pane.desiredSize(now, true);
        try self.pane.userInput(bytes);
    }

    pub fn viewport(self: *Stream, sz: Size, now: i64) !void {
        if (sz.cols == 0 or sz.rows == 0) return error.InvalidSize;
        self.options.size = sz;
        if (self.grants.write) try self.pane.desiredSize(now, false);
    }

    /// The options as the client last asked for them.
    pub fn askedOptions(self: *const Stream) Options {
        return if (self.asked) |asked| asked.apply(self.options) else self.options;
    }

    /// The client asked for a new snapshot, by `options`. It gets one, or
    /// the one on its way when that has the same contents.
    pub fn requestResync(self: *Stream, options: Options) void {
        const contents = Contents.of(self.options);
        const asked = Contents.of(options);
        const other = !std.meta.eql(contents, asked);
        self.options = options;
        switch (self.phase) {
            .live => {
                self.reason = "requested";
                self.charge = .requests;
                self.phase = .resync;
            },
            // The client has not heard of this one yet.
            .resync => if (other) {
                self.reason = "requested";
            },
            .attached, .prepare, .snapshot, .ready => {
                self.options = contents.apply(options);
                self.asked = if (other) asked else null;
            },
            .closed => {},
        }
    }

    fn budget(self: *Stream) ?*SnapshotBudget {
        return switch (self.charge) {
            .none => null,
            .overflows => &self.overflows,
            .requests => &self.requests,
        };
    }

    fn prepare(self: *Stream, now: i64, max_frame: usize) !void {
        const p = self.pane;
        self.clearSnapshot();
        self.waiting = self.wanted > self.room;
        if (self.waiting) return error.SnapshotUnavailable;
        self.prefix_at = 0;
        self.history_done = false;
        self.exit_sent = false;
        if (self.options.format == .ghostty) {
            self.snapshot = p.vt.streamSnapshot(p.allocator) catch |err| switch (err) {
                // Inside a sequence longer than the emulator keeps, such as an
                // image sent in one piece: there is a snapshot after its end,
                // which an exited program never writes.
                error.Unavailable => return if (p.status == null) error.SnapshotUnavailable else err,
                else => return err,
            };
            self.encoded = self.held();
            // Up to every row the pane holds, so the client's oldest row
            // matches the server's. The pane's scrollback bounds the work, not
            // `max_history_rows`: the pane keeps more than that, and the
            // config may have changed since.
            try self.snapshot.?.limitHistory(
                p.allocator,
                self.options.history,
                max_frame - scrollback_header,
            );
            self.ready = self.snapshot.?.ready;
            self.snap_offset = p.ring.head;
        } else {
            self.replay = try p.vt.vtSnapshot(
                p.allocator,
                .{ .history = if (self.options.mode == .raw) self.options.history else 0 },
            );
            // Far more than it holds: the text leaves out images and history.
            self.encoded = self.replay.?.encoded;
            self.snap_offset = p.ring.head - self.replay.?.unfinished;
            // A continuation older than the ring cannot be replayed exactly.
            if (self.snap_offset < p.ring.tail) {
                self.clearSnapshot();
                return error.SnapshotUnavailable;
            }
            const r = p.vt.rows();
            const sz = p.vt.size();
            self.ready = .{
                .epoch = r.epoch,
                .oldest = r.oldest,
                .top = r.active,
                .active = r.active,
                .cols = sz.cols,
                .rows = sz.rows,
            };
        }

        self.wanted = self.held();
        // Also for one that does not fit: encoding it is what costs.
        if (self.budget()) |b| b.spend(now, self.encoded.?);
        if (self.wanted > self.room) {
            self.waiting = true;
            self.clearSnapshot();
            return error.SnapshotUnavailable;
        }

        self.history_end = self.ready.top;
        self.send_offset = self.snap_offset;
        self.marker_seq = p.marker_seq;
        self.snap += 1;
        self.phase = .snapshot;
    }

    /// A returned frame owns its payload. No frame means idle or throttled.
    pub fn next(self: *Stream, max_frame: usize, now: i64) anyerror!?OwnedFrame {
        const p = self.pane;
        const a = p.allocator;
        if (max_frame < 4096) return error.InvalidFrameLimit;
        if (self.failure) |code| {
            self.failure = null;
            self.phase = .closed;
            self.clearSnapshot();
            return try json(
                a,
                3,
                .{ .code = code, .message = @import("../core/error_text.zig").plain(code) },
            );
        }

        if (self.closed) return null;
        if (self.phase == .live and (self.published_input != self.grants.write or
            (self.options.mode == .raw and
                self.published_clipboard != (p.config.raw_clipboard == .external))))
        {
            // Publish changed filtering permissions before any further PTY
            // bytes. RESYNC's optional metadata is ignored by older clients.
            self.reason = "policy_changed";
            self.charge = .none;
            self.phase = .resync;
        }

        switch (self.phase) {
            .closed => return null,
            .attached => {
                self.phase = if (self.resumed) .live else .prepare;
                self.history_done = self.resumed;
                self.published_input = self.grants.write;
                self.published_clipboard = p.config.raw_clipboard == .external;
                return try json(
                    a,
                    Kind.attached,
                    .{
                        .source = self.source,
                        .pane = p.id,
                        .mode = @tagName(self.options.mode),
                        .format = self.options.format.name(),
                        .resumed = self.resumed,
                        .offset = if (self.resumed) @as(?u64, self.send_offset) else null,
                        .input = self.grants.write,
                        .raw_clipboard = @tagName(p.config.raw_clipboard),
                        .size = p.vt.size(),
                        .policy = @tagName(p.config.size_policy),
                    },
                );
            },
            .prepare => {
                self.prepare(now, max_frame) catch |err| {
                    if (err == error.SnapshotUnavailable) return null;
                    // The largest allocation there is: without memory for it
                    // this stream ends, not the server.
                    return if (err == error.OutOfMemory) error.SnapshotTooLarge else err;
                };
                return self.next(max_frame, now);
            },
            .resync => {
                self.clearSnapshot();
                // Throttled: send nothing on this stream until it earns a token.
                if (self.budget()) |b| if (!b.ready(now)) return null;
                self.phase = .prepare;
                p.resync_count += 1;
                self.published_input = self.grants.write;
                self.published_clipboard = p.config.raw_clipboard == .external;
                return try json(
                    a,
                    Kind.resync,
                    .{
                        .reason = self.reason,
                        .snap = self.snap + 1,
                        .offset = self.send_offset,
                        .input = self.grants.write,
                        .raw_clipboard = @tagName(p.config.raw_clipboard),
                    },
                );
            },
            .snapshot => {
                const bytes = if (self.snapshot) |s| s.prefix else self.replay.?.bytes;
                const n = @min(max_frame - 12, bytes.len - self.prefix_at);
                const payload = try a.alloc(u8, 12 + n);
                std.mem.writeInt(u32, payload[0..4], self.snap, .big);
                std.mem.writeInt(u64, payload[4..12], self.snap_offset, .big);
                @memcpy(payload[12..], bytes[self.prefix_at..][0..n]);
                self.prefix_at += n;
                if (self.prefix_at == bytes.len) self.phase = .ready;
                return .{ .kind = Kind.snapshot, .payload = payload };
            },
            .ready => {
                self.phase = .live;
                if (self.asked) |asked| {
                    self.asked = null;
                    self.requestResync(asked.apply(self.options));
                }
                const r = self.ready;
                return try json(
                    a,
                    Kind.ready,
                    .{
                        .snap = self.snap,
                        .offset = self.snap_offset,
                        .epoch = r.epoch,
                        .oldest = r.oldest,
                        .top = r.top,
                        .active = r.active,
                        .cols = r.cols,
                        .rows = r.rows,
                    },
                );
            },
            .live => {},
        }

        if (self.send_offset < p.ring.tail or
            p.ring.head - self.send_offset > p.config.client_backlog_bytes)
        {
            // Only the fastest stream's overflow shows the pane outruns
            // every screen: a slow watcher's says nothing about a writer.
            const fastest = for (p.streams.items) |st| {
                if (st != self and !st.closed and st.phase == .live and
                    st.send_offset > self.send_offset) break false;
            } else true;
            if (fastest) p.pace.overflowed();
            self.reason = "overflow";
            self.charge = .overflows;
            self.phase = .resync;
            return self.next(max_frame, now);
        }

        // Backfill waits for output, but not while another stream waits for
        // this snapshot's memory: under a flood it would never end.
        self.backfilled = self.hurry and !self.history_done and !self.backfilled;
        if (self.backfilled) return try self.backfillFrame(max_frame);

        var marker: ?Marker = null;
        for (p.markers.items) |m| if (m.seq > self.marker_seq and m.offset >= self.send_offset) {
            marker = m;
            break;
        };

        if (marker) |m| if (m.offset == self.send_offset) {
            self.marker_seq = m.seq;
            return try json(
                a,
                Kind.resize,
                .{
                    .offset = m.offset,
                    .cols = m.size.cols,
                    .rows = m.size.rows,
                    .epoch = m.rows.epoch,
                    .oldest = m.rows.oldest,
                    .active = m.rows.active,
                    .cell = if (m.cell.width == 0 or m.cell.height == 0) null else @as(
                        ?Vt.CellSize,
                        m.cell,
                    ),
                },
            );
        };

        const end = if (marker) |m| m.offset else p.ring.head;
        if (self.send_offset < end) {
            const n: usize = @intCast(
                @min(end - self.send_offset, @min(max_frame, pty_frame_max) - 8),
            );
            const bytes = try a.alloc(u8, n + 8);
            std.mem.writeInt(u64, bytes[0..8], self.send_offset, .big);
            p.ring.copy(self.send_offset, bytes[8..]);
            self.send_offset += n;
            return .{ .kind = Kind.pty, .payload = bytes };
        }

        if (p.status) |status| if (!self.exit_sent) {
            self.exit_sent = true;
            return switch (status) {
                .code => |code| try json(
                    a,
                    Kind.exit,
                    .{ .offset = p.ring.head, .exit_code = code },
                ),
                .signal => |sig| try json(a, Kind.exit, .{ .offset = p.ring.head, .signal = sig }),
                .unknown => try json(a, Kind.exit, .{ .offset = p.ring.head }),
            };
        };

        return if (self.history_done) null else try self.backfillFrame(max_frame);
    }

    /// The next frame of images and history after READY, or the end of them.
    fn backfillFrame(self: *Stream, max_frame: usize) !OwnedFrame {
        const p = self.pane;
        const aborted = p.vt.rows().epoch != self.ready.epoch;
        if (aborted or
            self.options.mode == .raw or
            self.snapshot == null) return try self.endHistory(aborted);
        if (self.record.len > 0) return try self.recordFrame(max_frame);

        // The images on screen come first, then the rows, then the images
        // that no row brings.
        const room = max_frame - scrollback_header;
        const chunk = (try self.snapshot.?.nextHistory(room)) orelse
            return try self.endHistory(false);
        // Rows go in whole records that fit; an image may take several frames.
        if (chunk.bytes.len > room) {
            std.debug.assert(chunk.rows == 0);
            self.record = chunk.bytes;
            self.record_last = chunk.last;
            return try self.recordFrame(max_frame);
        }
        const frame = try self.historyFrame(
            chunk.bytes,
            chunk.end_row,
            chunk.rows,
            if (chunk.last) 1 else 0,
        );
        self.history_end = chunk.end_row - chunk.rows;
        if (chunk.last) {
            self.history_done = true;
            self.clearSnapshot();
        }
        return frame;
    }

    /// The next piece of `record`.
    fn recordFrame(self: *Stream, max_frame: usize) !OwnedFrame {
        const n = @min(self.record.len, max_frame - scrollback_header, record_piece_max);
        const last = self.record_last and n == self.record.len;
        const frame = try self.historyFrame(
            self.record[0..n],
            self.history_end,
            0,
            if (last) 1 else 0,
        );
        self.record = self.record[n..];
        if (last) {
            self.history_done = true;
            self.clearSnapshot();
        }
        return frame;
    }

    fn historyFrame(self: *Stream, bytes: []const u8, end: u64, rows: u32, flags: u8) !OwnedFrame {
        const epoch = std.math.cast(u32, self.ready.epoch) orelse return error.EpochOverflow;
        const payload = try self.pane.allocator.alloc(u8, scrollback_header + bytes.len);
        std.mem.writeInt(u32, payload[0..4], self.snap, .big);
        std.mem.writeInt(u32, payload[4..8], epoch, .big);
        std.mem.writeInt(u64, payload[8..16], end, .big);
        std.mem.writeInt(u32, payload[16..20], rows, .big);
        payload[20] = flags;
        @memcpy(payload[scrollback_header..], bytes);
        return .{ .kind = Kind.scrollback, .payload = payload };
    }

    fn endHistory(self: *Stream, aborted: bool) !OwnedFrame {
        const f = try self.historyFrame("", self.history_end, 0, if (aborted) 3 else 1);
        self.history_done = true;
        self.clearSnapshot();
        return f;
    }
};

test "ring bulk copies preserve wrap, oversized writes and absolute offsets" {
    const a = std.testing.allocator;
    const storage = try a.alloc(u8, 7);
    defer a.free(storage);
    var ring: Ring = .{ .bytes = storage };
    try ring.append("abcde");
    try ring.append("fgh");
    var out: [7]u8 = undefined;
    ring.copy(1, &out);
    try std.testing.expectEqualStrings("bcdefgh", &out);
    try ring.append("0123456789");
    try std.testing.expectEqual(@as(u64, 18), ring.head);
    try std.testing.expectEqual(@as(u64, 11), ring.tail);
    ring.copy(11, &out);
    try std.testing.expectEqualStrings("3456789", &out);
    var subset: [3]u8 = undefined;
    ring.copy(13, &subset);
    try std.testing.expectEqualStrings("567", &subset);
}
