//! A snapshot of the host terminal's own colors, whether it shows
//! 24-bit color and images, and whether it is dark or light. Raw attach
//! restores the colors on the way out;
//! every attach reports the ones the host paints a pane in when the screen does
//! not paint the pane itself (see `Snapshot.paneColors`).
//!
//! `queries` goes to the host before any pane output. A terminal handles
//! output in order, so its answers describe the host from before the pane
//! could change anything, however late they arrive. That is why attach never
//! waits for them: `Probe.feed` sits on stdin, takes the replies out and keeps
//! everything else as input, so replies cannot reach a pane and typed bytes
//! cannot be lost. DA1 is the last query and nearly every terminal answers it,
//! so its reply ends the probe. A terminal that answers nothing costs no delay
//! on attach, and `window_ms` ends the probe.

const std = @import("std");
const pane_stream = @import("pane_stream");

/// How long replies are expected. Only exact reply shapes are removed, so a
/// long wait costs nothing on a terminal that answers.
pub const window_ms: i64 = 5000;
/// A lone ESC may be the start of a reply or the Escape key. Replies arrive in
/// bursts, so one that has no continuation by now is the key.
pub const lone_escape_ms: i64 = 100;
/// Detach's bound on waiting for replies still outstanding.
pub const settle_ms: i64 = 200;

/// xterm dynamic colors worth restoring. Their reset is the code plus 100.
pub const dynamic_codes = [_]u16{ 10, 11, 12, 17, 19 };
/// xterm special colors: bold, underline, blink, reverse, italic.
pub const special_count = 5;

pub fn dynamicIndex(code: u16) ?u3 {
    for (dynamic_codes, 0..) |c, i| if (c == code) return @intCast(i);
    return null;
}

/// A color exactly as the host reported it, safe to write back: only
/// `rgb:h/h/h` with one to four hex digits per channel.
pub const Spec = struct {
    len: u8 = 0,
    bytes: [18]u8 = undefined,

    pub fn text(self: *const Spec) ?[]const u8 {
        return if (self.len == 0) null else self.bytes[0..self.len];
    }

    pub fn parse(s: []const u8) ?Spec {
        if (s.len > 18 or !std.mem.startsWith(u8, s, "rgb:")) return null;
        var channels = std.mem.splitScalar(u8, s[4..], '/');
        var count: usize = 0;
        while (channels.next()) |c| : (count += 1) {
            if (c.len < 1 or c.len > 4) return null;
            for (c) |h| if (!std.ascii.isHex(h)) return null;
        }
        if (count != 3) return null;
        var spec: Spec = .{ .len = @intCast(s.len) };
        @memcpy(spec.bytes[0..s.len], s);
        return spec;
    }

    /// The color as 8 bits a channel, scaled from however many digits the
    /// host wrote.
    pub fn rgb(self: *const Spec) ?[3]u8 {
        const t = self.text() orelse return null;
        var out: [3]u8 = undefined;
        var channels = std.mem.splitScalar(u8, t[4..], '/');
        for (&out) |*c| {
            const digits = channels.next() orelse return null;
            const v = std.fmt.parseInt(u32, digits, 16) catch return null;
            const max = (@as(u32, 1) << @intCast(4 * digits.len)) - 1;
            c.* = @intCast((v * 255 + max / 2) / max);
        }
        return out;
    }
};

/// What the host reported. An entry that stays empty is reset to the
/// terminal's default on undo, which is all that can be done for it.
pub const Snapshot = struct {
    palette: [256]Spec = @splat(.{}),
    special: [special_count]Spec = @splat(.{}),
    dynamic: [dynamic_codes.len]Spec = @splat(.{}),
    cursor_shape: ?u8 = null,
    /// The host answered XTGETTCAP `RGB`: it shows 24-bit color.
    rgb: bool = false,
    /// The host answered OK to the query for the kitty graphics protocol.
    graphics: bool = false,
    /// It draws an image where a program prints placeholder cells: it said
    /// so, or its name says it does.
    placeholders: bool = false,
    /// The host's answer to `CSI ? 996 n`, its color scheme.
    scheme: ?Scheme = null,
    /// Replies may still come, so an undo now can't be the last word.
    pending: bool = false,

    /// The host's default foreground, background and cursor (OSC 10/11/12)
    /// and, when it reported all of them, ANSI 0 to 15. Null when it
    /// reported none of these.
    pub fn paneColors(self: *const Snapshot) ?pane_stream.Colors {
        var out: pane_stream.Colors = .{
            .fg = self.dynamic[0].rgb(),
            .bg = self.dynamic[1].rgb(),
            .cursor = self.dynamic[2].rgb(),
        };
        var ansi: [16][3]u8 = undefined;
        out.palette = for (self.palette[0..16], &ansi) |*spec, *c| {
            c.* = spec.rgb() orelse break null;
        } else ansi;
        return if (std.meta.eql(out, pane_stream.Colors{})) null else out;
    }

    /// Whether the host can show images the way screens draw them, given
    /// 24-bit color: a cell's color says which image it is part of.
    /// WezTerm has the protocol without placeholders.
    pub fn showsImages(self: *const Snapshot) bool {
        return self.graphics and self.placeholders;
    }

    /// Whether the host is dark or light: its answer to `CSI ? 996 n`,
    /// else its background's luma (OSC 11), else unknown.
    pub fn hostScheme(self: *const Snapshot) ?Scheme {
        if (self.scheme) |x| return x;
        const bg = self.dynamic[1].rgb() orelse return null;
        const luma = (299 * @as(u32, bg[0]) + 587 * @as(u32, bg[1]) + 114 * @as(u32, bg[2])) / 1000;
        return if (luma < 128) .dark else .light;
    }
};

/// A terminal's color scheme (`CSI ? 997 ; 1 n` dark, `2 n` light).
pub const Scheme = @import("../../core/root.zig").theme.Scheme;

/// A color scheme report at the start of `bytes`, `CSI ? 997 ; 1|2 n`, and
/// its length; null when `bytes` starts with anything else or only part
/// of one. A host with mode 2031 on sends one whenever its scheme changes.
pub fn schemeReport(bytes: []const u8) ?struct { len: usize, scheme: Scheme } {
    const head = "\x1b[?997;";
    if (bytes.len < head.len + 2 or
        !std.mem.startsWith(u8, bytes, head) or
        bytes[head.len + 1] != 'n') return null;
    return .{ .len = head.len + 2, .scheme = switch (bytes[head.len]) {
        '1' => .dark,
        '2' => .light,
        else => return null,
    } };
}

/// XTGETTCAP `RGB` (hex `524742`): a terminal that shows 24-bit color says so.
const rgb_query = "\x1bP+q524742\x1b\\";
/// The kitty graphics protocol's own query: may one pixel be sent?
const graphics_query = "\x1b_Gi=" ++ graphics_id ++ ",s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\";
/// Asks whether placeholder cells are known. A terminal that takes the query
/// repeats the keys it knows, `U=1` among them.
const placeholder_query = "\x1b_Gi=" ++ placeholder_id ++ ",a=q,e=T,U=1\x1b\\";
/// XTVERSION. Ghostty draws placeholders but refuses the query for them, so
/// its name has to do.
const name_query = "\x1b[>0q";
const image_queries = graphics_query ++ placeholder_query ++ name_query;
/// The image ids of the queries, which their replies name.
const graphics_id = "7601";
const placeholder_id = "7602";
/// A terminal that knows whether it is dark or light answers
/// `CSI ? 997 ; 1|2 n`.
const scheme_query = "\x1b[?996n";

/// Cursor style, special and dynamic colors, palette, images, 24-bit color,
/// color scheme, then DA1 as sentinel.
pub const queries = blk: {
    @setEvalBranchQuota(1_000_000);
    var q: []const u8 = "\x1bP$q q\x1b\\";
    for (0..special_count) |i| q = q ++ std.fmt.comptimePrint("\x1b]5;{d};?\x1b\\", .{i});
    for (dynamic_codes) |c| q = q ++ std.fmt.comptimePrint("\x1b]{d};?\x1b\\", .{c});
    for (0..256) |i| q = q ++ std.fmt.comptimePrint("\x1b]4;{d};?\x1b\\", .{i});
    const all = q ++ image_queries ++ rgb_query ++ scheme_query ++ "\x1b[c";
    break :blk all;
};

/// The colours a pane is told (`Snapshot.paneColors`), then DA1 as
/// sentinel: asked again when the host's scheme changes, as its colours
/// likely changed with it.
pub const colour_queries = blk: {
    @setEvalBranchQuota(100_000);
    var q: []const u8 = "\x1b]10;?\x1b\\\x1b]11;?\x1b\\\x1b]12;?\x1b\\";
    for (0..16) |i| q = q ++ std.fmt.comptimePrint("\x1b]4;{d};?\x1b\\", .{i});
    const all = q ++ "\x1b[c";
    break :blk all;
};

const Shape = enum { partial, complete, mismatch };

/// Whether `s`, which starts with ESC, is a reply this probe asked for.
fn classify(s: []const u8) Shape {
    if (s.len < 2) return .partial;
    switch (s[1]) {
        '[' => {
            if (s.len == 2) return .partial;
            if (s[2] != '?') return .mismatch;
            for (s[3..]) |b| switch (b) {
                '0'...'9', ';' => {},
                // DA1, or the color scheme (`n`).
                'c', 'n' => return .complete,
                else => return .mismatch,
            };
            return .partial;
        },
        ']' => {
            var i: usize = 2;
            while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
            if (i == s.len) return .partial;
            if (s[i] != ';') return .mismatch;
            const code = std.fmt.parseInt(u16, s[2..i], 10) catch return .mismatch;
            if (code != 4 and code != 5 and dynamicIndex(code) == null) return .mismatch;
            return stringBody(s[i + 1 ..]);
        },
        '_' => {
            // A reply names the query's image: `Gi=<id>`, more keys, `;`.
            const head = s[2..@min(s.len, 5)];
            if (!std.mem.startsWith(u8, "Gi=", head)) return .mismatch;
            if (s.len < 6) return .partial;
            const end = std.mem.indexOfAnyPos(u8, s, 5, ",;") orelse {
                for ([_][]const u8{ graphics_id, placeholder_id }) |id|
                    if (std.mem.startsWith(u8, id, s[5..])) return .partial;
                return .mismatch;
            };
            if (!isImageId(s[5..end])) return .mismatch;
            return stringBody(s[end..]);
        },
        'P' => {
            // XTVERSION (`>|name`).
            if (s.len > 2 and s[2] == '>') {
                if (s.len == 3) return .partial;
                return if (s[3] == '|') stringBody(s[4..]) else .mismatch;
            }
            // DECRQSS (`1$r`) or XTGETTCAP (`1+r`); `0` for no answer.
            for (s[2..@min(s.len, 5)], "1$r"[0..@min(s.len - 2, 3)], 0..) |b, want, i| {
                if (b != want and !(i == 0 and b == '0') and !(i == 1 and b == '+'))
                    return .mismatch;
            }
            if (s.len < 5) return .partial;
            return stringBody(s[5..]);
        },
        else => return .mismatch,
    }
}

fn isImageId(id: []const u8) bool {
    return std.mem.eql(u8, id, graphics_id) or std.mem.eql(u8, id, placeholder_id);
}

fn stringBody(body: []const u8) Shape {
    for (body, 0..) |b, i| {
        if (b == 0x07 or b == 0x9c) return .complete;
        if (b == 0x1b) {
            if (i + 1 == body.len) return .partial;
            return if (body[i + 1] == '\\') .complete else .mismatch;
        }
        if (b < 0x20 or b > 0x7e) return .mismatch;
    }
    return .partial;
}

pub const Probe = struct {
    snapshot: Snapshot = .{},
    /// Inert until `start`: bytes pass through untouched.
    done: bool = true,
    deadline: i64 = 0,
    held: [max_held]u8 = undefined,
    held_len: usize = 0,
    held_at: i64 = 0,
    /// The queries asked for the scheme and its answer has not come yet.
    scheme_owed: bool = false,
    /// A scheme report was taken as the answer. An answer and a switch report
    /// are the same bytes, but the answer is the last reply before DA1's: if
    /// another reply follows, the report came unasked.
    scheme_taken: bool = false,
    /// A scheme report came that the queries did not ask for: the host
    /// switched scheme while the probe ran, so the colours it collected may
    /// be from before the switch.
    switched: bool = false,

    /// Longer than any reply this probe asks for: a refused graphics query
    /// comes back with a message.
    pub const max_held = 256;

    /// Call after writing `queries`.
    pub fn start(self: *Probe, now: i64) void {
        self.done = false;
        self.deadline = now + window_ms;
        self.held_len = 0;
        self.snapshot.pending = true;
        self.scheme_owed = true;
        self.scheme_taken = false;
        self.switched = false;
    }

    /// Call after writing `colour_queries`, which do not ask for the scheme.
    pub fn startColours(self: *Probe, now: i64) void {
        self.start(now);
        self.scheme_owed = false;
    }

    /// Writes `bytes` to `dest` without the replies and returns the length.
    /// A reply may span calls. `dest` must hold `bytes.len + max_held`.
    pub fn feed(self: *Probe, bytes: []const u8, dest: []u8, now: i64) usize {
        std.debug.assert(dest.len >= bytes.len + max_held);
        var n: usize = 0;
        for (bytes) |b| n = self.byte(b, dest, n, now);
        return n;
    }

    /// Gives back held bytes that time showed to be input, and ends the probe
    /// at its deadline. Writes at most `max_held` bytes to `dest`.
    pub fn tick(self: *Probe, dest: []u8, now: i64) usize {
        if (self.done) return 0;
        if (now >= self.deadline) {
            self.finish();
        } else if (!(self.held_len == 1 and now - self.held_at >= lone_escape_ms)) return 0;
        const n = self.held_len;
        @memcpy(dest[0..n], self.held[0..n]);
        self.held_len = 0;
        return n;
    }

    /// When `tick` next has something to do.
    pub fn nextWake(self: *const Probe) ?i64 {
        if (self.done) return null;
        return if (self.held_len == 1)
            @min(self.deadline, self.held_at + lone_escape_ms)
        else
            self.deadline;
    }

    /// Stops expecting replies; anything held is dropped with the session.
    pub fn giveUp(self: *Probe) void {
        self.finish();
        self.held_len = 0;
    }

    fn finish(self: *Probe) void {
        self.done = true;
        self.snapshot.pending = false;
    }

    fn byte(self: *Probe, b: u8, dest: []u8, at: usize, now: i64) usize {
        if (self.done or (self.held_len == 0 and b != 0x1b)) {
            dest[at] = b;
            return at + 1;
        }
        if (self.held_len == 0) self.held_at = now;
        self.held[self.held_len] = b;
        self.held_len += 1;
        const seq = self.held[0..self.held_len];
        switch (if (self.held_len == 1) Shape.partial else classify(seq)) {
            .partial => if (self.held_len < max_held)
                return at
            else
                return self.spill(dest, at, now),
            .complete => {
                self.apply(seq);
                self.held_len = 0;
                return at;
            },
            .mismatch => return self.spill(dest, at, now),
        }
    }

    /// Not a reply: its first byte is input, and a reply may start after it.
    fn spill(self: *Probe, dest: []u8, at: usize, now: i64) usize {
        const copy = self.held;
        const len = self.held_len;
        self.held_len = 0;
        dest[at] = copy[0];
        var n = at + 1;
        for (copy[1..len]) |b| n = self.byte(b, dest, n, now);
        return n;
    }

    fn apply(self: *Probe, seq: []const u8) void {
        var body = seq[2..];
        for ([_][]const u8{ "\x1b\\", "\x07", "\x9c" }) |st| if (std.mem.endsWith(u8, body, st)) {
            body = body[0 .. body.len - st.len];
            break;
        };

        if (seq[1] != '[' and self.scheme_taken) {
            self.switched = true;
            self.scheme_taken = false;
            self.scheme_owed = true;
        }
        const snap = &self.snapshot;
        switch (seq[1]) {
            '[' => if (seq[seq.len - 1] == 'c') self.finish() else if (schemeReport(seq)) |r| {
                snap.scheme = r.scheme;
                if (!self.scheme_owed) self.switched = true;
                self.scheme_taken = self.scheme_owed;
                self.scheme_owed = false;
            },
            'P' => if (std.mem.startsWith(u8, body, "1$r") and std.mem.endsWith(u8, body, " q")) {
                snap.cursor_shape = std.fmt.parseInt(u8, body[3 .. body.len - 2], 10) catch null;
            } else if (std.mem.startsWith(u8, body, "1+r") and
                std.ascii.startsWithIgnoreCase(body[3..], "524742"))
            {
                snap.rgb = true;
            } else if (std.mem.startsWith(u8, body, ">|")) {
                if (std.ascii.startsWithIgnoreCase(body[2..], "ghostty")) snap.placeholders = true;
            },
            '_' => {
                const cut = std.mem.indexOfScalar(u8, body, ';') orelse return;
                var fields = std.mem.splitScalar(u8, body["G".len..cut], ',');
                const id = fields.first()["i=".len..];
                if (std.mem.eql(u8, id, graphics_id)) {
                    if (std.mem.eql(u8, body[cut + 1 ..], "OK")) snap.graphics = true;
                } else while (fields.next()) |field| {
                    if (std.mem.eql(u8, field, "U=1")) snap.placeholders = true;
                }
            },
            ']' => {
                var fields = std.mem.splitScalar(u8, body, ';');
                const code = std.fmt.parseInt(u16, fields.first(), 10) catch return;
                if (dynamicIndex(code)) |d| {
                    snap.dynamic[d] = Spec.parse(fields.next() orelse return) orelse return;
                    return;
                }
                const index = std.fmt.parseInt(u16, fields.next() orelse return, 10) catch return;
                const spec = Spec.parse(fields.next() orelse return) orelse return;
                // xterm numbers its special colors after the palette in OSC 4.
                const special = if (code == 5) index else index -| 256;
                if (code == 4 and index < 256) {
                    snap.palette[index] = spec;
                } else if (special < special_count) {
                    snap.special[special] = spec;
                }
            },
            else => {},
        }
    }
};

const testing = std.testing;

fn everySplit(input: []const u8, expected: []const u8, check: anytype) !void {
    for (0..input.len + 1) |split| {
        var p: Probe = .{};
        p.start(0);
        var dest: [4096]u8 = undefined;
        var n = p.feed(input[0..split], &dest, 0);
        n += p.feed(input[split..], dest[n..], 0);
        try testing.expectEqualStrings(expected, dest[0..n]);
        try check.run(&p);
    }
}

test "queries end with the DA1 sentinel and ask for everything undo restores" {
    try testing.expect(std.mem.endsWith(u8, queries, "\x1b[c"));
    for ([_][]const u8{
        "\x1bP$q q\x1b\\",
        "\x1b]5;4;?\x1b\\",
        "\x1b]10;?\x1b\\",
        "\x1b]11;?\x1b\\",
        "\x1b]12;?\x1b\\",
        "\x1b]17;?\x1b\\",
        "\x1b]19;?\x1b\\",
        "\x1b]4;0;?\x1b\\",
        "\x1b]4;255;?\x1b\\",
    }) |q| {
        try testing.expect(std.mem.indexOf(u8, queries, q) != null);
    }
}

test "replies are recorded and removed at every read boundary, input is kept in order" {
    // Typed bytes before, between and after replies, including keys that
    // look like the start of one.
    const input = "ls\x1b[A" ++
        "\x1b]11;rgb:10/20/30\x1b\\" ++
        "x\x1b" ++
        "\x1b]4;1;rgb:aaaa/bbbb/cccc\x07" ++
        "\x1bOP" ++
        "\x1bP1$r2 q\x1b\\" ++
        "\x1b]5;3;rgb:1/2/3\x1b\\" ++
        "\x1b]4;258;rgb:4/5/6\x1b\\" ++
        "\x1b]17;rgb:7/8/9\x9c" ++
        "y" ++
        "\x1b[?62;22c" ++
        "\x1b]11;rgb:ff/ff/ff\x1b\\z";
    try everySplit(input, "ls\x1b[Ax\x1b\x1bOPy\x1b]11;rgb:ff/ff/ff\x1b\\z", struct {
        fn run(p: *Probe) !void {
            try testing.expect(p.done and !p.snapshot.pending);
            const s = &p.snapshot;
            // The reply after the sentinel was input; the first answer stands.
            try testing.expectEqualStrings("rgb:10/20/30", s.dynamic[1].text().?);
            try testing.expectEqualStrings("rgb:aaaa/bbbb/cccc", s.palette[1].text().?);
            try testing.expectEqualStrings("rgb:1/2/3", s.special[3].text().?);
            try testing.expectEqualStrings("rgb:4/5/6", s.special[2].text().?);
            try testing.expectEqualStrings("rgb:7/8/9", s.dynamic[3].text().?);
            try testing.expectEqual(@as(?u8, 2), s.cursor_shape);
            try testing.expectEqual(@as(?[]const u8, null), s.dynamic[0].text());
        }
    });
}

test "a reply that cannot be written back is removed and not recorded" {
    const input = "\x1b]11;rgb:10/20/30;\x1b[31m\x1b\\" ++
        "\x1b]10;#ffffff\x1b\\" ++
        "\x1b]12;rgb:1/2\x1b\\" ++
        "\x1b]4;999;rgb:1/2/3\x1b\\" ++
        "\x1bP0$r\x1b\\" ++
        "\x1bP1$rfoo q\x1b\\" ++
        "\x1b[?1c";
    var p: Probe = .{};
    p.start(0);
    var dest: [1024]u8 = undefined;
    const n = p.feed(input, &dest, 0);
    // The first aborts at its embedded ESC, so it is treated as input up to
    // there; the rest is exact reply shapes and goes.
    try testing.expectEqualStrings("\x1b]11;rgb:10/20/30;\x1b[31m\x1b\\", dest[0..n]);
    try testing.expectEqual(@as(?[]const u8, null), p.snapshot.dynamic[1].text());
    try testing.expectEqual(@as(?[]const u8, null), p.snapshot.dynamic[0].text());
    try testing.expectEqual(@as(?[]const u8, null), p.snapshot.dynamic[2].text());
    try testing.expectEqual(@as(?u8, null), p.snapshot.cursor_shape);
    for (&p.snapshot.palette) |*s| try testing.expectEqual(@as(?[]const u8, null), s.text());
}

test "an inert probe passes every byte through" {
    var p: Probe = .{};
    var dest: [1024]u8 = undefined;
    const input = "\x1b]11;rgb:10/20/30\x1b\\\x1b[?1c";
    const n = p.feed(input, &dest, 0);
    try testing.expectEqualStrings(input, dest[0..n]);
    try testing.expectEqual(@as(?i64, null), p.nextWake());
    try testing.expectEqual(@as(usize, 0), p.tick(&dest, 1_000_000));
}

test "a lone ESC comes back as the Escape key, a started reply waits for the deadline" {
    var p: Probe = .{};
    p.start(1000);
    var dest: [1024]u8 = undefined;
    try testing.expectEqual(@as(usize, 0), p.feed("\x1b", &dest, 1000));
    try testing.expectEqual(@as(?i64, 1000 + lone_escape_ms), p.nextWake());
    try testing.expectEqual(@as(usize, 0), p.tick(&dest, 1000 + lone_escape_ms - 1));
    const n = p.tick(&dest, 1000 + lone_escape_ms);
    try testing.expectEqualStrings("\x1b", dest[0..n]);
    try testing.expect(!p.done);
    // A reply cut in two is not mistaken for typing just because time passed.
    try testing.expectEqual(@as(usize, 0), p.feed("\x1b]11;rgb:10", &dest, 1200));
    try testing.expectEqual(@as(usize, 0), p.tick(&dest, 3000));
    try testing.expectEqual(@as(usize, 0), p.feed("/20/30\x07", &dest, 3000));
    try testing.expectEqualStrings("rgb:10/20/30", p.snapshot.dynamic[1].text().?);
}

test "a terminal that never answers ends the probe at the deadline, input intact" {
    var p: Probe = .{};
    p.start(0);
    try testing.expect(p.snapshot.pending);
    var dest: [1024]u8 = undefined;
    var n = p.feed("a\x1b]", &dest, 10);
    try testing.expectEqualStrings("a", dest[0..n]);
    try testing.expectEqual(@as(?i64, window_ms), p.nextWake());
    n = p.tick(&dest, window_ms);
    try testing.expectEqualStrings("\x1b]", dest[0..n]);
    try testing.expect(p.done and !p.snapshot.pending);
    n = p.feed("\x1b[?1c", &dest, window_ms);
    try testing.expectEqualStrings("\x1b[?1c", dest[0..n]);
}

test "held bytes never grow past the bound" {
    var p: Probe = .{};
    p.start(0);
    const body: [Probe.max_held * 2]u8 = @splat('x');
    var dest: [Probe.max_held * 4]u8 = undefined;
    var n = p.feed("\x1b]11;", &dest, 0);
    n += p.feed(&body, dest[n..], 0);
    try testing.expectEqual(@as(usize, 5 + body.len), n);
    try testing.expectEqual(@as(usize, 0), p.held_len);
}

test "XTGETTCAP RGB is asked before the sentinel; a yes means 24-bit color" {
    try testing.expect(std.mem.endsWith(u8, queries, rgb_query ++ scheme_query ++ "\x1b[c"));
    for ([_]struct { reply: []const u8, rgb: bool }{
        .{ .reply = "\x1bP1+r524742=382F382F38\x1b\\", .rgb = true },
        .{ .reply = "\x1bP1+r524742\x1b\\", .rgb = true },
        .{ .reply = "\x1bP0+r524742\x1b\\", .rgb = false },
    }) |case| {
        var p: Probe = .{};
        p.start(0);
        var dest: [1024]u8 = undefined;
        const n = p.feed(case.reply, &dest, 0);
        try testing.expectEqual(@as(usize, 0), n);
        try testing.expectEqual(case.rgb, p.snapshot.rgb);
    }
}

test "the host's colors as a pane's: 8 bits a channel, the palette only when complete" {
    var snap: Snapshot = .{};
    try testing.expectEqual(@as(?pane_stream.Colors, null), snap.paneColors());
    snap.dynamic[1] = Spec.parse("rgb:1212/3434/5656").?;
    snap.dynamic[0] = Spec.parse("rgb:f/8/0").?;
    try testing.expectEqual(
        pane_stream.Colors{ .fg = .{ 0xff, 0x88, 0x00 }, .bg = .{ 0x12, 0x34, 0x56 } },
        snap.paneColors().?,
    );
    for (0..15) |i| snap.palette[i] = Spec.parse("rgb:10/20/30").?;
    try testing.expectEqual(@as(?[16][3]u8, null), snap.paneColors().?.palette);
    snap.palette[15] = Spec.parse("rgb:ff/ff/ff").?;
    const palette = snap.paneColors().?.palette.?;
    try testing.expectEqual([3]u8{ 0x10, 0x20, 0x30 }, palette[0]);
    try testing.expectEqual([3]u8{ 0xff, 0xff, 0xff }, palette[15]);
}

test "the host's scheme: its CSI ? 997 answer, else its background, else none" {
    var p: Probe = .{};
    p.start(0);
    var dest: [1024]u8 = undefined;
    try testing.expectEqual(@as(?Scheme, null), p.snapshot.hostScheme());
    var n = p.feed("\x1b]11;rgb:f0/f0/f0\x1b\\", &dest, 0);
    try testing.expectEqual(@as(?Scheme, .light), p.snapshot.hostScheme());
    n += p.feed("a\x1b[?997;1n\x1b[?62;22c", dest[n..], 0);
    try testing.expectEqualStrings("a", dest[0..n]);
    try testing.expect(p.done);
    try testing.expectEqual(@as(?Scheme, .dark), p.snapshot.hostScheme());
    // A later report, in host input.
    try testing.expectEqual(Scheme.light, schemeReport("\x1b[?997;2nx").?.scheme);
    try testing.expectEqual(@as(usize, 9), schemeReport("\x1b[?997;2nx").?.len);
    for ([_][]const u8{
        "\x1b[?997;2",
        "\x1b[?997;3n",
        "\x1b[?996;2n",
        "x\x1b[?997;2n",
    }) |bytes| try testing.expect(schemeReport(bytes) == null);
}

test "a scheme report the queries did not ask for means the host switched during the probe" {
    const dark = "\x1b[?997;1n";
    const light = "\x1b[?997;2n";
    const colour = "\x1b]4;1;rgb:1/2/3\x1b\\";
    const tcap = "\x1bP1+r524742\x1b\\";
    const da1 = "\x1b[?62;22c";
    for ([_]struct { colours: bool = false, replies: []const u8, switched: bool, scheme: Scheme }{
        .{ .replies = colour ++ tcap ++ light ++ da1, .switched = false, .scheme = .light },
        .{ .replies = dark ++ light ++ da1, .switched = true, .scheme = .light },
        // The scheme query goes unanswered: a reply after the report shows it came unasked.
        .{ .replies = light ++ colour ++ tcap ++ da1, .switched = true, .scheme = .light },
        .{ .replies = colour ++ dark ++ tcap ++ light ++ da1, .switched = true, .scheme = .light },
        .{ .colours = true, .replies = colour ++ da1, .switched = false, .scheme = .dark },
        .{ .colours = true, .replies = colour ++ light ++ da1, .switched = true, .scheme = .light },
    }) |case| {
        var p: Probe = .{};
        p.snapshot.scheme = .dark;
        p.switched = true;
        if (case.colours) p.startColours(0) else p.start(0);
        var dest: [1024]u8 = undefined;
        try testing.expectEqual(@as(usize, 0), p.feed(case.replies, &dest, 0));
        try testing.expect(p.done);
        try testing.expectEqual(case.switched, p.switched);
        try testing.expectEqual(@as(?Scheme, case.scheme), p.snapshot.scheme);
    }
}

test "images: the graphics query answered OK, and placeholders by answer or by name" {
    const ok = "\x1b_Gi=7601;OK\x1b\\";
    const refused = "\x1b_Gi=7602;EINVAL: dimensions required\x1b\\";
    const da1 = "\x1b[?62;22;52c";
    for ([_]struct { replies: []const u8, shows: bool }{
        // kitty 0.51, Ghostty 1.4, then one that has the protocol only.
        .{
            .replies = ok ++ "\x1b_Gi=7602,e=T,U=1;OK\x1b\\\x1bP>|kitty(0.51.1)\x1b\\",
            .shows = true,
        },
        .{ .replies = ok ++ refused ++ "\x1bP>|ghostty 1.4.0-arch2.1\x1b\\", .shows = true },
        .{
            .replies = ok ++ refused ++ "\x1bP>|WezTerm 20240203-110809-5046fc22\x1b\\",
            .shows = false,
        },
        .{ .replies = ok ++ "\x1b_Gi=7602;OK\x1b\\", .shows = false },
        .{
            .replies = "\x1b_Gi=7601;ENOTSUPPORTED:no\x1b\\\x1bP>|ghostty 1.4.0\x1b\\",
            .shows = false,
        },
        .{ .replies = "\x1bP>|XTerm(390)\x1b\\", .shows = false },
        .{ .replies = "", .shows = false },
    }) |case| {
        const input = try std.mem.concat(testing.allocator, u8, &.{ "a", case.replies, "b", da1 });
        defer testing.allocator.free(input);
        for (0..input.len + 1) |split| {
            var p: Probe = .{};
            p.start(0);
            var dest: [1024]u8 = undefined;
            var n = p.feed(input[0..split], &dest, 0);
            n += p.feed(input[split..], dest[n..], 0);
            try testing.expectEqualStrings("ab", dest[0..n]);
            try testing.expect(p.done);
            try testing.expectEqual(case.shows, p.snapshot.showsImages());
        }
    }
    // An answer to somebody else's query is input.
    var p: Probe = .{};
    p.start(0);
    var dest: [1024]u8 = undefined;
    const other = "\x1b_Gi=76;OK\x1b\\\x1b_Gi=31;OK\x1b\\";
    try testing.expectEqualStrings(other, dest[0..p.feed(other, &dest, 0)]);
}
