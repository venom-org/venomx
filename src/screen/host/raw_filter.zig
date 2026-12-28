//! Raw attach output tokenizer. Ordinary runs are written in one call;
//! only control sequences are buffered, across arbitrarily split PTY frames.
//!
//! The host terminal belongs to the user: colors, cursor style and tab stops
//! they set before attaching (e.g. a shell theme via OSC 4/10/11) must
//! survive. So the filter never forwards RIS, which would wipe them, and it
//! records which of that host state forwarded output changed, so `undo` can
//! put it back on detach. Colors and cursor style return to what
//! `host_probe` found on the host. What the host didn't report goes
//! to the terminal's defaults, and so do tab stops and the Kitty-only colors,
//! which have no such snapshot.
//!
//! A sequence reaches the host only whole and as the filter read it, so the
//! two cannot disagree on where one starts or ends: control characters inside
//! it are executed before it or left out, and it is rewritten where hosts read
//! it in different ways. Of the strings only titles and other OSC, sixel
//! images and graphics commands pass; see `finish`.

const std = @import("std");
const host_probe = @import("probe.zig");
const pane_stream = @import("pane_stream");
const Vt = @import("vt").Vt;
const Images = @import("../../core/root.zig").images.Config;

/// RIS without the parts of the host terminal that belong to the user:
/// palette, dynamic colors, cursor style, tab stops. Synchronized output off
/// so the rest shows, soft reset (modes, SGR, margins, charsets, keypad),
/// autowrap on, mouse/paste/focus reports and keyboard flags off, then a
/// cleared screen with the cursor home.
pub const soft_reset = "\x1b[?2026l\x1b[!p\x1b[?7h\x1b[?1l\x1b>\x1b(B\x0f\x1b[r" ++
    "\x1b[?1000l\x1b[?1002l\x1b[?1003l\x1b[?1005l\x1b[?1006l\x1b[?1015l\x1b[?1016l\x1b[?1004l" ++
    "\x1b[?2004l\x1b[=0u\x1b[H\x1b[2J";

/// Host modes `attach` turns off on exit, whichever ones it or a raw pane
/// turned on. The alternate screen is left separately.
pub const restore_modes = "\x1b[?2026l\x1b[?2031l\x1b[?2004l\x1b[?1004l\x1b[?1000l\x1b[?1003l" ++
    "\x1b[?1016l\x1b[?1015l\x1b[?1005l\x1b[>4;0m\x1b[r\x1b[?1006l\x1b[?1002l\x1b[0m\x1b[?25h";

/// Gives the host terminal back on exit. `presented`: this screen
/// drew on the host's alternate screen with Kitty keyboard flags pushed
/// there. `raw`: the filter of a raw stream that forwarded pane output to
/// the host; what that output changed is undone, and nothing else. Colors
/// the user set before attaching come back from the filter's snapshot.
pub fn restoreHost(out: *std.Io.Writer, presented: bool, raw: ?*Filter) !void {
    if (raw) |f| try f.endTransfer(out);
    if (presented) try out.writeAll("\x1b[<u");
    try out.writeAll(restore_modes);
    if (presented) try out.writeAll("\x1b[?1049l");
    const f = raw orelse return;
    // Leaving the presentation's alternate screen already left the raw one.
    if (presented) f.touched.alt_screen = false;
    try f.undo(out);
    // Raw output may have left keypad, cursor-key, charset, origin or wrap
    // modes on the primary screen, and keyboard flags (pushed per screen).
    try out.writeAll("\x1b[!p\x1b[?7h\x1b[?1l\x1b>\x1b(B\x0f\x1b[=0u");
}

/// A raw pane stream's `pane_stream.Passthrough`: pane output goes through
/// `filter` to the host terminal `out`.
pub const Host = struct {
    filter: Filter = .{},
    out: *std.Io.Writer,
    /// The screen's settings, which can change at any time.
    images: ?*const Images = null,

    pub fn passthrough(self: *Host) pane_stream.Passthrough {
        return .{ .ctx = self, .begin = begin, .feed = feed };
    }

    /// A soft reset establishes the baseline the VT replay expects. Not RIS:
    /// that also wipes the colors, cursor style and tab stops the user set on
    /// the host. No alternate screen: replayed history belongs to
    /// host scrollback.
    fn begin(ctx: *anyopaque) anyerror!void {
        const self: *Host = @ptrCast(@alignCast(ctx));
        self.filter.reset();
        try self.filter.hostReset(self.out);
    }

    /// Follows the settings; images on the host go when they are hidden.
    pub fn syncImages(self: *Host) !void {
        const images = self.images orelse return;
        if (self.filter.images and !images.show) _ = try self.filter.removeImages(self.out);
        self.filter.images = images.show;
    }

    fn feed(ctx: *anyopaque, bytes: []const u8, clipboard: bool) anyerror!void {
        const self: *Host = @ptrCast(@alignCast(ctx));
        self.filter.clipboard = clipboard;
        try self.syncImages();
        try self.filter.feed(self.out, bytes);
    }
};

/// OSC 21 keys with no xterm code. Undo can only reset them.
const kitty_keys = [_][]const u8{
    "cursor_text",
    "visual_bell",
    "transparent_background_color1",
    "transparent_background_color2",
    "transparent_background_color3",
    "transparent_background_color4",
    "transparent_background_color5",
    "transparent_background_color6",
    "transparent_background_color7",
};

/// The CSI sequences with intermediate bytes that pass: these bytes and the
/// final one.
const csi_intermediate = [_][]const u8{
    " @", " A", // Scroll sideways.
    " q", " t", " u", // Cursor style, bell volumes.
    "!p", "\"p", "\"q", // Soft reset, conformance level, protected text.
    "$r", "$t", "$v", "$x", "$z", "${", "*x", // Rectangles.
    "$}", "$~", // Status line.
    "'}", "'~", // Columns.
    "#{", "#}", "#p", "#q", "#P", "#Q", // Stacks of attributes and colors.
};

/// The OSC 1337 keys that pass. The others ask the host something, write its
/// clipboard, request files or change its settings.
const iterm_keys = [_][]const u8{
    "SetMark",         "CurrentDir",              "RemoteHost",       "SetUserVar",
    "File",            "MultipartFile",           "FilePart",         "FileEnd",
    "CursorShape",     "ShellIntegrationVersion", "SetBadgeFormat",   "HighlightCursorLine",
    "ClearScrollback", "AddAnnotation",           "RequestAttention", "UnicodeVersion",
};

const no_snapshot: host_probe.Snapshot = .{};

/// Host state that forwarded output changed and detach must undo.
pub const Touched = struct {
    /// One bit per palette index.
    palette: u256 = 0,
    /// One bit per xterm special color (OSC 5).
    special: u5 = 0,
    /// One bit per entry of `host_probe.dynamic_codes`.
    dynamic: u5 = 0,
    /// One bit per entry of `kitty_keys`.
    kitty: u9 = 0,
    cursor_shape: bool = false,
    tabstops: bool = false,
    /// Current state, not history: the host is on its alternate screen.
    alt_screen: bool = false,
};

pub const Filter = struct {
    const State = enum { ground, escape, csi, osc, dcs, string };

    state: State = .ground,
    pending: [65536]u8 = undefined,
    len: usize = 0,
    overflow: bool = false,
    /// In a string, after an ESC: a `\\` ends it, anything else aborts it.
    escaped: bool = false,
    /// The sequence cannot pass, whatever follows.
    bad: bool = false,
    clipboard: bool = false,
    /// Graphics commands pass, those a host may not get excepted.
    images: bool = true,
    /// The rest of a removed image is on its way, in commands of its own.
    dropping: bool = false,
    /// The host waits for the rest of an image.
    open: bool = false,
    /// Graphics commands reached the host.
    sent: bool = false,
    utf8_left: u3 = 0,
    /// The first byte of a two-byte character waits for the second: together
    /// they can be a C1 control, which some hosts obey.
    held: bool = false,
    /// Survives `reset`, which only drops a partial sequence.
    touched: Touched = .{},
    /// The host's own colors, for a raw stream that probed them.
    snapshot: ?*const host_probe.Snapshot = null,

    /// Puts back what forwarded output changed: leaves an alternate screen
    /// it entered, restores colors and cursor style to the snapshot's, and
    /// resets whatever it lacks, and tab stops, to the terminal's defaults.
    /// Writes nothing when output changed none of them.
    pub fn undo(self: *Filter, out: *std.Io.Writer) !void {
        const t = self.touched;
        const snap = self.snapshot orelse &no_snapshot;
        if (t.alt_screen) try out.writeAll("\x1b[?1049l");
        try restoreTable(out, t.palette, &snap.palette, 4, 104);
        try restoreTable(out, t.special, &snap.special, 5, 105);
        for (host_probe.dynamic_codes, 0..) |code, i| if (t.dynamic >> @intCast(i) & 1 != 0) {
            if (snap.dynamic[i].text()) |spec| {
                try out.print("\x1b]{d};{s}\x1b\\", .{ code, spec });
            } else try out.print("\x1b]{d}\x1b\\", .{code + 100});
        };
        for (kitty_keys, 0..) |key, i| if (t.kitty >> @intCast(i) & 1 != 0) {
            // A key with no `=` resets it; `key=` would select a dynamic color.
            try out.print("\x1b]21;{s}\x1b\\", .{key});
        };
        if (t.cursor_shape) try out.print("\x1b[{d} q", .{snap.cursor_shape orelse 0});
        if (t.tabstops) try out.writeAll("\x1b[?5W");
        self.touched = .{};
        // The answers can still come: a later undo, at the latest on detach,
        // restores these once more from what they say.
        if (snap.pending) {
            self.touched.palette = t.palette;
            self.touched.special = t.special;
            self.touched.dynamic = t.dynamic;
            self.touched.cursor_shape = t.cursor_shape;
        }
    }

    fn restoreTable(
        out: *std.Io.Writer,
        mask: anytype,
        specs: []const host_probe.Spec,
        set: u16,
        unset: u16,
    ) !void {
        if (mask == 0) return;
        const known = for (specs, 0..) |*s, i| {
            if (mask >> @intCast(i) & 1 != 0 and s.len > 0) break true;
        } else false;
        if (!known and mask == std.math.maxInt(@TypeOf(mask)))
            return out.print("\x1b]{d}\x1b\\", .{unset});
        for (specs, 0..) |*s, i| if (mask >> @intCast(i) & 1 != 0) {
            if (s.text()) |spec| {
                try out.print("\x1b]{d};{d};{s}\x1b\\", .{ set, i, spec });
            } else try out.print("\x1b]{d};{d}\x1b\\", .{ unset, i });
        };
    }

    /// The baseline a VT replay expects, in place of RIS.
    pub fn hostReset(self: *Filter, out: *std.Io.Writer) !void {
        try self.endTransfer(out);
        // What follows need not hold the rest of the image that was cut.
        self.dropping = false;
        try self.undo(out);
        try out.writeAll(soft_reset);
    }

    /// Ends an image the host got only a part of, so that it takes the next
    /// one for a new image. Too short, this one is never shown.
    fn endTransfer(self: *Filter, out: *std.Io.Writer) !void {
        if (!self.open) return;
        self.open = false;
        self.dropping = true;
        try out.writeAll("\x1b_Gm=0,q=2\x1b\\");
    }

    /// Takes the images of forwarded output off the host's screen. False when
    /// there was none.
    pub fn removeImages(self: *Filter, out: *std.Io.Writer) !bool {
        try self.endTransfer(out);
        if (!self.sent) return false;
        self.sent = false;
        try out.writeAll("\x1b_Ga=d,d=A,q=2\x1b\\");
        return true;
    }

    pub fn reset(self: *Filter) void {
        self.state = .ground;
        self.len = 0;
        self.overflow = false;
        self.escaped = false;
        self.bad = false;
        self.utf8_left = 0;
        self.held = false;
    }

    pub fn feed(self: *Filter, out: *std.Io.Writer, bytes: []const u8) !void {
        var i: usize = 0;
        while (i < bytes.len) switch (self.state) {
            .ground => i += try self.feedText(out, bytes[i..]),
            .escape, .csi => if (try self.feedSequence(out, bytes[i])) {
                i += 1;
            },
            .osc, .dcs, .string => if (try self.feedString(out, bytes[i])) {
                i += 1;
            },
        };
    }

    /// Writes text up to the next sequence, and returns how much it took.
    fn feedText(self: *Filter, out: *std.Io.Writer, bytes: []const u8) !usize {
        if (self.held) {
            self.held = false;
            if (bytes[0] >= 0x80 and bytes[0] <= 0x9f) {
                self.utf8_left = 0;
                return 1;
            }
            try out.writeByte(0xc2);
        }
        var i: usize = 0;
        while (i < bytes.len) : (i += 1) {
            // Most raw output is ASCII. Skip it a vector at a time;
            // scalar tokenization starts only at ESC or UTF-8/C1.
            const vec_len = std.simd.suggestVectorLength(u8) orelse 16;
            const Vec = @Vector(vec_len, u8);
            while (self.utf8_left == 0 and bytes.len - i >= vec_len) {
                const v: Vec = bytes[i..][0..vec_len].*;
                const escapes = v == @as(Vec, @splat(0x1b));
                const special = escapes | (v >= @as(Vec, @splat(0x80)));
                if (std.simd.firstTrue(special)) |at| {
                    i += at;
                    break;
                }
                i += vec_len;
            }
            if (i == bytes.len) break;
            const b = bytes[i];
            const control = self.isControl(b);
            const starts = b == 0x1b or (control and introduced(b) != null);
            if (!starts and b != 0xc2) continue;
            try out.writeAll(bytes[0..i]);
            if (starts) self.start(b) else self.held = true;
            return i + 1;
        }
        try out.writeAll(bytes);
        return bytes.len;
    }

    /// Starts the sequence that ESC or a C1 control introduces. A C1 byte is
    /// no control on a UTF-8 terminal, the server's emulator included, so
    /// what one introduces never passes.
    fn start(self: *Filter, b: u8) void {
        self.reset();
        self.state = introduced(b) orelse .escape;
        self.bad = b != 0x1b;
        self.push(b);
    }

    fn introduced(b: u8) ?State {
        return switch (b) {
            0x90 => .dcs,
            0x9b => .csi,
            0x9d => .osc,
            0x98, 0x9e, 0x9f => .string,
            else => null,
        };
    }

    fn push(self: *Filter, b: u8) void {
        if (self.len == self.pending.len) {
            self.overflow = true;
            return;
        }
        self.pending[self.len] = b;
        self.len += 1;
    }

    /// One byte of an ESC or CSI sequence; false when it is not part of it.
    fn feedSequence(self: *Filter, out: *std.Io.Writer, b: u8) !bool {
        switch (b) {
            0x1b => self.start(b),
            0x18, 0x1a => self.reset(), // CAN and SUB cancel any sequence.
            // Other controls take effect at once, and the sequence goes on.
            0...0x17, 0x19, 0x1c...0x1f => try out.writeByte(b),
            0x7f => {},
            0x80...0xff => {
                self.reset();
                return false;
            },
            else => {
                self.push(b);
                if (self.state == .escape and self.len == 2) switch (b) {
                    '[' => self.state = .csi,
                    ']' => self.state = .osc,
                    'P' => self.state = .dcs,
                    '_', '^', 'X' => self.state = .string,
                    0x30...0x4f, 0x51...0x57, 0x59, 0x5a, 0x5c, 0x60...0x7e => {
                        try self.finish(out, "");
                    },
                    else => {},
                } else if (b >= @as(u8, if (self.state == .csi) 0x40 else 0x30)) {
                    try self.finish(out, "");
                }
            },
        }
        return true;
    }

    /// One byte of an OSC, DCS, APC, PM or SOS string; false when it is not
    /// part of it.
    fn feedString(self: *Filter, out: *std.Io.Writer, b: u8) !bool {
        if (self.escaped) {
            if (b == '\\') {
                try self.finish(out, "\x1b\\");
                return true;
            }
            // ESC followed by a non-ST byte aborts the string and starts
            // a new escape. Do not pass an embedded query hidden inside
            // an aborted DCS/OSC/APC to the host.
            self.start(0x1b);
            return false;
        }
        const control = self.isControl(b);
        if (control and introduced(b) != null) {
            self.start(b);
            return true;
        }
        switch (b) {
            0x1b => self.escaped = true,
            0x18, 0x1a => self.reset(),
            0x07 => if (self.state == .osc) try self.finish(out, "\x07") else self.push(b),
            0...0x06, 0x08...0x17, 0x19, 0x1c...0x1f => {
                // Terminals leave these out of an OSC, others keep them.
                if (self.state != .osc) self.push(b);
            },
            0x80...0x9f => if (control and b == 0x9c) {
                try self.finish(out, "\x1b\\");
            } else {
                // Encoded in UTF-8, a C1 control may end the string.
                const encoded = self.pending[self.len - 1] == 0xc2;
                if (control or encoded) self.bad = true;
                self.push(b);
            },
            else => self.push(b),
        }
        return true;
    }

    /// C1 bytes inside UTF-8 characters are text, including across frames.
    fn isControl(self: *Filter, b: u8) bool {
        if (b >= 0x80 and b <= 0xbf and self.utf8_left > 0) {
            self.utf8_left -= 1;
            return false;
        }
        self.utf8_left = if (b >= 0xc2 and b <= 0xdf)
            1
        else if (b >= 0xe0 and b <= 0xef)
            2
        else if (b >= 0xf0 and b <= 0xf4)
            3
        else
            0;
        return b >= 0x80 and b <= 0x9f;
    }

    /// The sequence in `pending` is whole but for `terminator`: passes it on,
    /// or not. Overlong ones are dropped with bounded storage.
    fn finish(self: *Filter, out: *std.Io.Writer, terminator: []const u8) !void {
        defer self.reset();
        const p = self.pending[0..self.len];
        if (self.state == .string) {
            // An application program command is for graphics, or for nothing
            // known; hosts take PM and SOS strings for one too.
            if (self.bad or !std.mem.startsWith(u8, p, "\x1b_G")) return;
            return self.finishGraphics(out, p[3..]);
        }
        if (self.bad or self.overflow or self.remove()) return;
        if (std.mem.eql(u8, p, "\x1bc")) {
            // A program's RIS resets the host to defaults, which here
            // are the user's settings from before attaching.
            return self.hostReset(out);
        }
        self.track(p);
        try out.writeAll(p);
        try out.writeAll(terminator);
    }

    /// Passes a graphics command on, so written that the host never answers:
    /// the server's emulator already did. A query is dropped for the same
    /// reason, and what names a file or shared memory because the host must
    /// not read those for a pane's program. So is what is not plain
    /// `key=value` pairs and base64, which a host might read in another way.
    fn finishGraphics(self: *Filter, out: *std.Io.Writer, command: []const u8) !void {
        const end = std.mem.indexOfScalar(u8, command, ';') orelse command.len;
        var buf: [512]u8 = undefined;
        var kept = std.Io.Writer.fixed(&buf);
        var pass = self.images and !self.dropping and !self.overflow;
        var more: ?bool = null;
        var first = false;
        if (end < command.len) for (command[end + 1 ..]) |b| switch (b) {
            'A'...'Z', 'a'...'z', '0'...'9', '+', '/', '=' => {},
            else => pass = false,
        };
        var pairs = std.mem.splitScalar(u8, command[0..end], ',');
        while (pairs.next()) |pair| {
            if (pair.len == 0 and end == 0) break;
            const value = if (pair.len > 2 and pair[1] == '=') pair[2..] else "";
            for (value) |b| if (!std.ascii.isAlphanumeric(b) and b != '-') {
                pass = false;
            };
            if (value.len == 0 or !std.ascii.isAlphabetic(pair[0])) {
                pass = false;
                continue;
            }
            if (pair[0] != 'q' and pair[0] != 'm') first = true;
            switch (pair[0]) {
                'q' => continue,
                'a' => if (std.mem.eql(u8, value, "q")) {
                    pass = false;
                },
                't' => if (!std.mem.eql(u8, value, "d")) {
                    pass = false;
                },
                'm' => {
                    if (value.len != 1 or value[0] > '1') pass = false;
                    more = !std.mem.eql(u8, value, "0");
                },
                else => {},
            }
            kept.print("{s},", .{pair}) catch {
                pass = false;
            };
        }
        // Only `m`: a later part, of an image whose first one is not there.
        if (more != null and !first and !self.open) pass = false;
        if (!pass) {
            try self.endTransfer(out);
            self.dropping = more orelse false;
            return;
        }
        self.sent = true;
        self.dropping = false;
        self.open = more orelse false;
        try out.print("\x1b_G{s}q=2{s}\x1b\\", .{ kept.buffered(), command[end..] });
    }

    fn track(self: *Filter, p: []const u8) void {
        const t = &self.touched;
        switch (self.state) {
            .escape => if (p.len == 2 and p[1] == 'H') {
                t.tabstops = true;
            },
            .csi => {
                const final = p[p.len - 1];
                const body = p[2 .. p.len - 1];
                switch (final) {
                    'q' => if (std.mem.endsWith(u8, body, " ")) {
                        t.cursor_shape = true;
                    },
                    'g' => t.tabstops = true,
                    'h', 'l' => if (body.len > 0 and body[0] == '?') {
                        var modes = std.mem.splitScalar(u8, body[1..], ';');
                        while (modes.next()) |m| {
                            if (std.mem.eql(u8, m, "1049") or
                                std.mem.eql(u8, m, "1047") or
                                std.mem.eql(u8, m, "47")) t.alt_screen = final == 'h';
                        }
                    },
                    else => {},
                }
            },
            .osc => {
                var fields = std.mem.splitScalar(u8, p[2..], ';');
                const code = std.fmt.parseInt(u16, fields.first(), 10) catch return;
                switch (code) {
                    4, 5 => while (fields.next()) |index| {
                        const color = fields.next() orelse break;
                        if (isColor(color)) markIndex(t, code, index);
                    },
                    104, 105 => {
                        var any = false;
                        while (fields.next()) |index| {
                            if (index.len > 0) any = true;
                            markIndex(t, code - 100, index);
                        }
                        if (!any and code == 104) t.palette = std.math.maxInt(u256);
                        if (!any and code == 105) t.special = std.math.maxInt(u5);
                    },
                    // OSC 10 to 19 may carry the following dynamic colors too.
                    // An empty field skips one, and leaves it as it was.
                    10...19 => {
                        var next = code;
                        while (fields.next()) |color| : (next += 1) {
                            if (isColor(color)) markDynamic(t, next);
                        }
                    },
                    110, 111, 112, 117, 119 => markDynamic(t, code - 100),
                    21 => while (fields.next()) |field| markKitty(t, field),
                    else => {},
                }
            },
            else => {},
        }
    }

    fn isColor(field: []const u8) bool {
        return field.len > 0 and !std.mem.eql(u8, field, "?");
    }

    /// `code` is 4 or 5. OSC 4 numbers the special colors after the palette.
    fn markIndex(t: *Touched, code: u16, field: []const u8) void {
        const index = std.fmt.parseInt(u16, field, 10) catch return;
        const special = if (code == 5) index else index -| 256;
        if (code == 4 and index < 256) {
            t.palette |= @as(u256, 1) << @intCast(index);
        } else if (special < host_probe.special_count) {
            t.special |= @as(u5, 1) << @intCast(special);
        }
    }

    fn markDynamic(t: *Touched, code: u16) void {
        if (host_probe.dynamicIndex(code)) |i| t.dynamic |= @as(u5, 1) << i;
    }

    /// Kitty colour protocol. `key=color`, `key=` (dynamic color) and `key`
    /// (reset) all change the host; `key=?` is a query and never gets here.
    fn markKitty(t: *Touched, field: []const u8) void {
        const key = field[0 .. std.mem.indexOfScalar(u8, field, '=') orelse field.len];
        if (std.mem.eql(u8, field[key.len..], "=?")) return;
        const named = [_]struct { []const u8, u16 }{
            .{ "foreground", 10 },
            .{ "background", 11 },
            .{ "cursor", 12 },
            .{ "selection_background", 17 },
            .{ "selection_foreground", 19 },
        };
        for (named) |n| if (std.mem.eql(u8, key, n[0])) return markDynamic(t, n[1]);
        for (kitty_keys, 0..) |k, i| if (std.mem.eql(u8, key, k)) {
            t.kitty |= @as(u9, 1) << @intCast(i);
            return;
        };
        if (std.ascii.isDigit(if (key.len > 0) key[0] else 0)) markIndex(t, 4, key);
    }

    fn remove(self: *const Filter) bool {
        const p = self.pending[0..self.len];
        switch (self.state) {
            .csi => {
                const final = p[p.len - 1];
                const body = p[2 .. p.len - 1];
                const mid = std.mem.indexOfAny(u8, body, " !\"#$%&'()*+,-./") orelse body.len;
                if (mid < body.len) {
                    // Many of these ask for a report, so only known ones pass,
                    // and none with a private marker (`CSI > SP q` asks).
                    if (std.mem.indexOfAny(u8, body[0..mid], "<=>?") != null) return true;
                    for (csi_intermediate) |known| {
                        if (std.mem.eql(u8, p[2 + mid ..], known)) return false;
                    }
                    return true;
                }
                return switch (final) {
                    // Terminal parameters.
                    'c', 'n', 'x' => true,
                    // With a `?` it asks how keys are modified.
                    'm' => std.mem.indexOfScalar(u8, body, '?') != null,
                    'q' => std.mem.indexOfScalar(u8, body, '>') != null,
                    // With a `?` it asks for the limits of graphics.
                    'S' => std.mem.indexOfScalar(u8, body, '?') != null,
                    'u' => std.mem.indexOfScalar(u8, body, '?') != null,
                    // Keep resize operations; remove the terminal's size and state reports.
                    't' => blk: {
                        var parts = std.mem.splitScalar(u8, body, ';');
                        const code = std.fmt.parseInt(u16, parts.first(), 10) catch break :blk true;
                        break :blk code >= 11;
                    },
                    else => false,
                };
            },
            .escape => return switch (p[1]) {
                // Asks what terminal this is; leaves UTF-8, where C1 bytes
                // are controls.
                'Z', '%' => true,
                else => false,
            },
            .dcs => return !isSixel(p[2..]),
            .osc => {
                var fields = std.mem.splitScalar(u8, p[2..], ';');
                const first = fields.first();
                // Hosts read the digits a string starts with as its code,
                // whatever follows them.
                for (first) |b| if (!std.ascii.isDigit(b)) return true;
                const code = std.fmt.parseInt(u16, first, 10) catch return true;
                const query = std.mem.indexOfScalar(u8, p[2..], '?') != null;
                return switch (code) {
                    // Titles, directories, links, notifications, text sizes,
                    // prompt marks, color stacks and resets, program status.
                    0...2, 6...9, 66, 133, 633, 697, 777 => false,
                    3008, 30001, 30101 => false,
                    7501 => std.mem.startsWith(u8, fields.rest(), "?"),
                    // Any color this filter tracks, the pointer and the
                    // font: a reply would reach the pane.
                    4, 5, 10...19, 21, 22, 50, 104, 105, 110...119 => query,
                    52 => query or !self.clipboard,
                    99 => asksNotifications(fields.next() orelse ""),
                    1337 => for (iterm_keys) |known| {
                        const body = p[2 + first.len ..];
                        if (std.mem.eql(u8, body[@min(1, body.len)..itermKeyEnd(body)], known))
                            break false;
                    } else true,
                    // Others may read the clipboard (5522), move files (5113)
                    // or ask something.
                    else => true,
                };
            },
            else => return false,
        }
    }

    /// Where the key of `;key=value` ends.
    fn itermKeyEnd(body: []const u8) usize {
        return std.mem.indexOfAnyPos(u8, body, @min(1, body.len), "=;:") orelse body.len;
    }

    /// Whether the metadata of a kitty notification (`key=value`, separated
    /// by colons) asks what the host supports or which ones are open.
    fn asksNotifications(metadata: []const u8) bool {
        var pairs = std.mem.splitScalar(u8, metadata, ':');
        while (pairs.next()) |pair| {
            const trimmed = std.mem.trim(u8, pair, " ");
            if (!std.mem.startsWith(u8, trimmed, "p")) continue;
            const value = std.mem.trimStart(u8, trimmed[1..], " =");
            if (std.mem.startsWith(u8, value, "?") or std.mem.startsWith(u8, value, "alive"))
                return true;
        }
        return false;
    }

    /// Numbers, a `q` and printable data. Other DCS strings ask the host
    /// something, or are for the program that runs in it.
    fn isSixel(body: []const u8) bool {
        const q = std.mem.indexOfNone(u8, body, "0123456789;") orelse return false;
        if (body[q] != 'q') return false;
        for (body[q + 1 ..]) |b| switch (b) {
            ' '...'~', '\r', '\n' => {},
            else => return false,
        };
        return true;
    }
};

test "raw tokenizer filters queries and clipboard at every frame boundary" {
    const input = "plain λ\x1b[31mred\x1b[0m\x1b[c\x1b[>c\x1b[=c\x1b[6n\x1b[?6n\x1b[?1$p\x1bP$qm" ++
        "\x1b\\\x1bP+q544e\x1b\\\x1b[>q\x1b[?u\x1b[18t\x1b]4;0;?\x07\x1b]10;?\x1b\\\x1b]11;?\x07" ++
        "\x1b]12;?\x07\x1b]104;?\x07\x1b]52;c;?\x07\x1b]52;c;eA==\x07\x1b]2;title\x07" ++
        "\x1b_Ga=T,f=24,s=1,v=1,q=1;AAAA\x1b\\tail";
    const normal = "plain λ\x1b[31mred\x1b[0m";
    const tail = "\x1b]2;title\x07\x1b_Ga=T,f=24,s=1,v=1,q=2;AAAA\x1b\\tail";
    for ([_]bool{ false, true }) |clipboard| {
        for (0..input.len + 1) |split| {
            var filter: Filter = .{ .clipboard = clipboard };
            var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
            defer out.deinit();
            try filter.feed(&out.writer, input[0..split]);
            try filter.feed(&out.writer, input[split..]);
            try std.testing.expectEqualStrings(
                if (clipboard) normal ++ "\x1b]52;c;eA==\x07" ++ tail else normal ++ tail,
                out.written(),
            );
        }
    }
}

test "what a host may answer or read is dropped, and its neighbours pass" {
    const Case = struct { []const u8, bool };
    for ([_]Case{
        // Hosts take the digits for the code without a `;` after them.
        .{ "\x1b]52c;?\x07", false },
        .{ "\x1b]52p;?\x07", false },
        .{ "\x1b]52c;eA==\x07", false },
        .{ "\x1b]11?\x07", false },
        .{ "\x1b]4?\x07", false },
        .{ "\x1b]11red\x07", false },
        .{ "\x1b]21foreground=?\x07", false },
        .{ "\x1b]5522type=read;Lg==\x07", false },
        .{ "\x1b]5_2;c;eA==\x07", false },
        .{ "\x1b]+52;c;eA==\x07", false },
        .{ "\x1b]65588;c;?\x07", false },
        .{ "\x1b];x\x07", false },
        .{ "\x1b]052;c;?\x07", false },
        // Files, the clipboard and questions.
        .{ "\x1b]5113;ac=receive;id=x;sz=1\x07", false },
        .{ "\x1b]5522;type=read;Lg==\x07", false },
        .{ "\x1b]60;?\x07", false },
        .{ "\x1b]22;?__current__\x07", false },
        .{ "\x1b]22;pointer\x07", true },
        .{ "\x1b]50;?\x07", false },
        .{ "\x1b]99;i=1:p=?;\x07", false },
        .{ "\x1b]99;i=1:p=alive;\x07", false },
        .{ "\x1b]99;i=1:p=title;Done?\x07", true },
        .{ "\x1b]1337;ReportCellSize\x07", false },
        .{ "\x1b]1337;ReportVariable=bmFtZQ==\x07", false },
        .{ "\x1b]1337;RequestUpload=format=tgz\x07", false },
        .{ "\x1b]1337;Copy=:eA==\x07", false },
        .{ "\x1b]1337\x07", false },
        .{ "\x1b]1337;SetMark\x07", true },
        .{ "\x1b]1337;File=inline=1:AAAA\x07", true },
        .{ "\x1b[x", false },
        .{ "\x1b[1x", false },
        .{ "\x1b[?4m", false },
        .{ "\x1b[>4;2m", true },
        .{ "\x1b[1;1;1;1;2;2*y", false },
        .{ "\x1b[1$w", false },
        .{ "\x1b[1$u", false },
        .{ "\x1b[&u", false },
        .{ "\x1b[1;1;2;2#|", false },
        .{ "\x1b[?1$p", false },
        .{ "\x1b[> q", false },
        .{ "\x1b[>100 q", false },
        .{ "\x1b]110;?\x07", false },
        .{ "\x1b]117;?\x07", false },
        .{ "\x1b]7501;?\x1b\\", false },
        .{ "\x1b]7501;state=blocked:why=ok?\x1b\\", true },
        .{ "\x1b[2 q", true },
        .{ "\x1b[!p", true },
        .{ "\x1b[65;1;1;2;2$x", true },
        .{ "\x1b[#{", true },
        // What ordinary programs send.
        .{ "\x1b[4:3;58:2::1:2:3m", true },
        .{ "\x1b[>1u", true },
        .{ "\x1b[?2026h", true },
        .{ "\x1b]0;what?\x07", true },
        .{ "\x1b]7;file://h/a?b\x07", true },
        .{ "\x1b]8;id=1;https://e.org/?q=1\x1b\\", true },
        .{ "\x1b]9;4;1;50\x07", true },
        .{ "\x1b]66;s=2;Big?\x07", true },
        .{ "\x1b]133;A\x07", true },
        .{ "\x1b]777;notify;a;b?\x07", true },
        .{ "\x1b]104\x07", true },
        .{ "\x1b]112\x07", true },
        .{ "\x1b]52;c;eA==\x07", true },
    }) |case| {
        for (0..case[0].len + 1) |split| {
            errdefer std.debug.print("{x} split at {d}\n", .{ case[0], split });
            var f: Filter = .{ .clipboard = true };
            var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
            defer out.deinit();
            try f.feed(&out.writer, case[0][0..split]);
            try f.feed(&out.writer, case[0][split..]);
            try std.testing.expectEqualStrings(if (case[1]) case[0] else "", out.written());
        }
    }
}

test "C1 queries are filtered without mistaking UTF-8 continuation bytes" {
    // Encoded in UTF-8 the controls go, and the text after them stays.
    const input = "a\x9b6n\x9d52;c;?\x9c\x90$qm\x9c\xc2\x9b6n\xc2\x9d52;c;?\xc2\x9cZ" ++
        "\xc2\xb5\xe2\x9f\xb5";
    for (0..input.len + 1) |split| {
        var f: Filter = .{};
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        try f.feed(&out.writer, input[0..split]);
        try f.feed(&out.writer, input[split..]);
        try std.testing.expectEqualStrings("a6n52;c;?Z\xc2\xb5\xe2\x9f\xb5", out.written());
    }
}

test "overlong strings are dropped through terminator, then text resumes" {
    var f: Filter = .{};
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try f.feed(&out.writer, "\x1b]52;c;");
    const data: [65536]u8 = @splat('x');
    try f.feed(&out.writer, &data);
    try f.feed(&out.writer, "\x07after");
    try std.testing.expectEqualStrings("after", out.written());
}

test "graphics commands pass without an answer, or not at all" {
    const APC = "\x1b_G";
    const ST = "\x1b\\";
    const long: [65536]u8 = @splat('A');
    const Case = struct { in: []const u8, out: []const u8 = "", images: bool = true };
    for ([_]Case{
        .{
            .in = APC ++ "a=T,f=100,i=3;QUJD" ++ ST,
            .out = APC ++ "a=T,f=100,i=3,q=2;QUJD" ++ ST,
        },
        .{ .in = APC ++ "q=0,a=p,i=3,z=-1" ++ ST, .out = APC ++ "a=p,i=3,z=-1,q=2" ++ ST },
        .{ .in = APC ++ "a=d,d=A\x9c", .out = APC ++ "a=d,d=A,q=2" ++ ST },
        .{ .in = APC ++ ";QUJD" ++ ST, .out = APC ++ "q=2;QUJD" ++ ST },
        // Every part of an image goes the way of the first.
        .{
            .in = APC ++ "a=t,m=1;QUJD" ++ ST ++ APC ++ "m=0;QUJD" ++ ST,
            .out = APC ++ "a=t,m=1,q=2;QUJD" ++ ST ++ APC ++ "m=0,q=2;QUJD" ++ ST,
        },
        .{
            .in = APC ++ "a=q,m=1;QUJD" ++ ST ++ APC ++ "m=1;QUJD" ++ ST ++
                APC ++ "m=0;QUJD" ++ ST ++ APC ++ "a=d" ++ ST,
            .out = APC ++ "a=d,q=2" ++ ST,
        },
        .{
            .in = APC ++ "a=t,m=1;" ++ long ++ ST ++ APC ++ "m=0;QUJD" ++ ST ++ "text",
            .out = "text",
        },
        // The host must neither answer nor read what a program names.
        .{ .in = APC ++ "i=31,s=1,v=1,a=q,t=d,f=24;AAAA" ++ ST },
        .{ .in = APC ++ "a=T,t=f;L2V0Yy9wYXNzd2Q=" ++ ST },
        .{ .in = APC ++ "a=T,t=t;L2V0Yy9wYXNzd2Q=" ++ ST },
        .{ .in = APC ++ "a=T,t=s;c2htCg==" ++ ST },
        .{ .in = APC ++ "a=T,t=d,t=f;L2V0Yy9wYXNzd2Q=" ++ ST },
        .{ .in = APC ++ "a=T, t=f;L2V0Yy9wYXNzd2Q=" ++ ST },
        .{ .in = APC ++ "a=T,f=24,s=1,v=1;AAAA" ++ ST, .images = false },
        .{ .in = APC ++ "a=T,f=24,s=1,v=1;AA AA" ++ ST },
        // A part of an image without the first one.
        .{ .in = APC ++ "m=1;QUJD" ++ ST ++ APC ++ "m=0;QUJD" ++ ST },
        // Other strings are no graphics.
        .{ .in = "\x1b_Hello" ++ ST },
    }) |case| {
        var filter: Filter = .{ .images = case.images };
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        try filter.feed(&out.writer, case.in);
        try std.testing.expectEqualStrings(case.out, out.written());
    }
}

/// The host of the tests: what it was asked to show, answer or read.
const TestHost = struct {
    vt: Vt,
    answers: std.Io.Writer.Allocating,
    clipboard: usize = 0,

    fn init(self: *TestHost) !void {
        self.* = .{
            .answers = .init(std.testing.allocator),
            .vt = try .init(std.testing.allocator, .{
                .cols = 40,
                .rows = 10,
                .cell = .{ .width = 10, .height = 20 },
                .image_bytes = 1 << 20,
                .callbacks = .{
                    .context = self,
                    .write_pty = answered,
                    .clipboard_read = read,
                },
            }),
        };
    }

    fn deinit(self: *TestHost) void {
        self.vt.deinit();
        self.answers.deinit();
    }

    fn answered(ctx: ?*anyopaque, bytes: []const u8) void {
        const self: *TestHost = @ptrCast(@alignCast(ctx.?));
        self.answers.writer.writeAll(bytes) catch unreachable;
    }

    fn read(ctx: ?*anyopaque, _: Vt.ClipboardRead) void {
        const self: *TestHost = @ptrCast(@alignCast(ctx.?));
        self.clipboard += 1;
    }

    fn images(self: *TestHost) !usize {
        const r = self.vt.rows();
        const list = try self.vt.imagePlacements(std.testing.allocator, r.epoch, r.active);
        defer std.testing.allocator.free(list);
        return list.len;
    }
};

test "a host shows, answers and reads nothing it should not, however it is hidden" {
    const ST = "\x1b\\";
    // One pixel, an image in a file (refused, with an answer), a query and
    // a clipboard read, each as the start of a sequence in disguise.
    const commands = [_][]const u8{
        "Ga=T,i=1,f=24,s=1,v=1,t=d;AAAA",
        "Ga=T,i=1,f=100,t=f;L2V0Yy9wYXNzd2Q=",
        "Ga=q,i=1,f=24,s=1,v=1,t=d;AAAA",
    };
    const apcs = [_][]const u8{
        "\x1b^",
        "\x1bX",
        "\x98",
        "\x9e",
        "\x9f",
        "\xc2\x9f",
        "\x1b\xc2\x9f",
        "\x1b(\xc2\x9f",
        "\x1b[\xc2\x9f",
        "\x1b[1;\xc2\x9f",
        "\x1b[>\xc2\x98",
        "\x1b[ \xc2\x9e",
        "\x1b[\x9f",
        "\x1b[\xe2\x9f",
        "\x1bP\xc2\x9f",
        "\x1bP1$\xc2\x9f",
        "\x1b_x\xc2\x9f",
        "\x1b_Ga=d;\xc2\x9f",
        "\x1b_Ga=d;\xc2\x9b\xc2\x9f",
        "\x1b_Ga=\xc2\x9f",
        "\x1b_G\xc2=1,a=d;\x9f",
        "\x1b^\xe2\x9f",
        "\x1b]2;\xc2\x9c\x1b\\\xc2\x9f",
        "\x1bP\x1b\x00^",
    };
    const queries = [_][]const u8{
        "\x1b\x00[6n",
        "\x1b\x7f[6n",
        "\x1b[\x006\x7fn",
        "\x1b[\x1b\x07[6n",
        "\x1b_Ga=d;\xc2\x9b6n" ++ ST,
        "\x1b^\xc2\x9b6n" ++ ST,
        "\x1bP\xc2\x9b6n" ++ ST,
        "\x1bP$\x00qm" ++ ST,
        "\x1bP\x00$qm" ++ ST,
        "\x1bP\x7f+q544e" ++ ST,
        "\x1bP1$qm" ++ ST,
        "\x1b\x00]52;c;?\x07",
        "\x1b]\x0052;c;?\x07",
        "\x1b]5\x002;c;?\x07",
        "\x1b\x7f]11;?\x07",
        "\x1b_Ga=d;\xc2\x9d52;c;?\x07" ++ ST,
        "\x1b[\xc2\x9d52;c;?\x07",
        "\x1bZ",
        "\x1b\x00Z",
        "\x1b[?2;1S",
        "\x1b]5522;type=read;Lg==\x07",
    };
    var buf: [128]u8 = undefined;
    for (apcs) |apc| for (commands) |command| {
        const input = try std.fmt.bufPrint(&buf, "{s}{s}" ++ ST, .{ apc, command });
        try expectInert(input);
    };
    for (queries) |query| try expectInert(query);
}

/// `input`, in two frames split anywhere, leaves a host without an image,
/// and it answers nothing and is not asked for the clipboard.
fn expectInert(input: []const u8) !void {
    errdefer std.debug.print("input: {x}\n", .{input});
    for (0..input.len + 1) |split| {
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        var filter: Filter = .{ .clipboard = true };
        try filter.feed(&out.writer, input[0..split]);
        try filter.feed(&out.writer, input[split..]);

        var host: TestHost = undefined;
        try host.init();
        defer host.deinit();
        try host.vt.feed(out.written());
        try std.testing.expectEqual(0, try host.images());
        try std.testing.expectEqualStrings("", host.answers.written());
        try std.testing.expectEqual(0, host.clipboard);

        // And it is ready for what follows.
        out.clearRetainingCapacity();
        try filter.feed(&out.writer, "\x1b\\\x1b_Ga=T,i=2,f=24,s=1,v=1;AAAA\x1b\\");
        try host.vt.feed(out.written());
        try std.testing.expectEqual(1, try host.images());
    }
}

test "random output never makes the host answer, read or load a file" {
    const parts = [_][]const u8{
        "\x1b",   "\x00",     "\x7f",     "\x18",     "\xc2", "\x9f",
        "\x9b",   "\x9d",     "\x9c",     "\x90",     "\x98", "\xe2",
        "_",      "^",        "X",        "P",        "[",    "]",
        "\\",     "G",        "a=T,t=f;", "a=T,i=1;", "a=q;", "L2V0Yy9wYXNzd2Q=",
        "\x1b_G", "\x1b\\",   "\xc2\x9f", "\xc2\x9b", "6n",   "52;c;?",
        "\x07",   "$q",       "+q",       "m",        "m=1;", "AAAA",
        ";",      "\x1b]2;x", "?",        "c",        " ",    "(",
        "1",      "\x1a",     "f=24,",    "s=1,v=1,", "a=d;", "Z",
    };
    var prng: std.Random.DefaultPrng = .init(1);
    const random = prng.random();
    for (0..3000) |_| {
        var input: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer input.deinit();
        for (0..random.uintLessThan(usize, 24)) |_| {
            try input.writer.writeAll(parts[random.uintLessThan(usize, parts.len)]);
        }
        errdefer std.debug.print("input: {x}\n", .{input.written()});
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        var filter: Filter = .{ .clipboard = true };
        const split = random.uintAtMost(usize, input.written().len);
        try filter.feed(&out.writer, input.written()[0..split]);
        try filter.feed(&out.writer, input.written()[split..]);
        var host: TestHost = undefined;
        try host.init();
        defer host.deinit();
        try host.vt.feed(out.written());
        try std.testing.expectEqualStrings("", host.answers.written());
        try std.testing.expectEqual(0, host.clipboard);
    }
}

test "an image cut short does not swallow the next one" {
    const first = "\x1b_Ga=T,i=1,f=24,s=2,v=1,m=1;AAAA\x1b\\";
    const rest = "\x1b_Gm=0;AAAA\x1b\\";
    const next = "\x1b_Ga=T,i=2,f=24,s=1,v=1;AAAA\x1b\\";
    const end = "\x1b_Gm=0,q=2\x1b\\";
    const Cut = enum { none, begin, reset, hidden, removed, restored, refused };
    for (std.enums.values(Cut)) |cut| {
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        var images: Images = .{};
        var host: Host = .{ .out = &out.writer, .images = &images };
        const pass = host.passthrough();
        try pass.feed(pass.ctx, first, false);
        const sent = out.written().len;
        switch (cut) {
            .none => {},
            .begin => try pass.begin(pass.ctx),
            .reset => try pass.feed(pass.ctx, "\x1bc", false),
            .hidden => {
                images.show = false;
                try host.syncImages();
                images.show = true;
            },
            .removed => try std.testing.expect(try host.filter.removeImages(&out.writer)),
            .restored => try restoreHost(&out.writer, false, &host.filter),
            .refused => try pass.feed(pass.ctx, "\x1b_Gm=1; \x1b\\", false),
        }
        const ended = std.mem.startsWith(u8, out.written()[sent..], end);
        try std.testing.expectEqual(cut != .none, ended);
        // The rest of the image that was cut comes to nothing.
        const cut_at = out.written().len;
        try pass.feed(pass.ctx, rest, false);
        try std.testing.expectEqual(cut != .none, out.written().len == cut_at);
        try pass.feed(pass.ctx, next, false);

        var term: TestHost = undefined;
        try term.init();
        defer term.deinit();
        try term.vt.feed(out.written());
        try std.testing.expectEqual(@as(usize, if (cut == .none) 2 else 1), try term.images());
        try std.testing.expect((try term.vt.image(2)) != null);
        try std.testing.expectEqualStrings("", term.answers.written());
    }
}

test "an image right after a reset passes when the one before was cut short" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var f: Filter = .{};
    try f.feed(&out.writer, "\x1b_Ga=T,i=1,f=24,s=2,v=1,m=1;AAAA\x1b\\\x1bc");
    out.clearRetainingCapacity();
    try f.feed(&out.writer, "\x1b_Ga=T,i=2,f=24,s=1,v=1;AAAA\x1b\\");
    try std.testing.expectEqualStrings(
        "\x1b_Ga=T,i=2,f=24,s=1,v=1,q=2;AAAA\x1b\\",
        out.written(),
    );
}

test "aborted strings and repeated ESC cannot hide queries or clipboard reads" {
    const input = "\x1bPignored\x1b[6n\x1b\x1b]52;c;?\x07\x1b]ignored\x1b]52;c;?\x07" ++
        "\x1bPignored\x9b6nvisible";
    for (0..input.len + 1) |split| {
        var f: Filter = .{ .clipboard = true };
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        try f.feed(&out.writer, input[0..split]);
        try f.feed(&out.writer, input[split..]);
        try std.testing.expectEqualStrings("visible", out.written());
    }
}

test "undo resets only host state forwarded output changed" {
    const input = "a\x1b]4;1;rgb:ff/00/00\x07\x1b]11;#000000\x1b\\\x1b]10;?\x07\x1b[5 " ++
        "q\x1b[?1049;1004h\x1bHb";
    for (0..input.len + 1) |split| {
        var f: Filter = .{};
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        try f.feed(&out.writer, input[0..split]);
        try f.feed(&out.writer, input[split..]);
        // Queries are neither forwarded nor counted as changes.
        try std.testing.expectEqualStrings(
            "a\x1b]4;1;rgb:ff/00/00\x07\x1b]11;#000000\x1b\\\x1b[5 q\x1b[?1049;1004h\x1bHb",
            out.written(),
        );
        out.clearRetainingCapacity();
        try f.undo(&out.writer);
        try std.testing.expectEqualStrings(
            "\x1b[?1049l\x1b]104;1\x1b\\\x1b]111\x1b\\\x1b[0 q\x1b[?5W",
            out.written(),
        );
        // Undone state is not undone twice.
        out.clearRetainingCapacity();
        try f.undo(&out.writer);
        try std.testing.expectEqualStrings("", out.written());
    }
}

test "OSC 10 with several colors, resets and left alternate screens" {
    var f: Filter = .{};
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try f.feed(&out.writer, "\x1b]10;red;blue;green\x07\x1b[?1049h\x1b[?1049l\x1b]104\x07");
    out.clearRetainingCapacity();
    try f.undo(&out.writer);
    try std.testing.expectEqualStrings(
        "\x1b]104\x1b\\\x1b]110\x1b\\\x1b]111\x1b\\\x1b]112\x1b\\",
        out.written(),
    );
    // Plain output and SGR leave the user's host colors alone.
    try f.feed(&out.writer, "\x1b[31;48;5;4mx\x1b[0m\x1b[?25l");
    out.clearRetainingCapacity();
    try f.undo(&out.writer);
    try std.testing.expectEqualStrings("", out.written());
}

test "a program's RIS never reaches the host" {
    const input = "\x1b]11;#101010\x07x\x1bcy";
    for (0..input.len + 1) |split| {
        var f: Filter = .{};
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        try f.feed(&out.writer, input[0..split]);
        try f.feed(&out.writer, input[split..]);
        try std.testing.expectEqualStrings(
            "\x1b]11;#101010\x07x\x1b]111\x1b\\" ++ soft_reset ++ "y",
            out.written(),
        );
        try std.testing.expect(std.mem.indexOf(u8, out.written(), "\x1bc") == null);
        try std.testing.expectEqual(Touched{}, f.touched);
    }
}

fn undone(f: *Filter, input: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try f.feed(&out.writer, input);
    out.clearRetainingCapacity();
    try f.undo(&out.writer);
    return out.toOwnedSlice();
}

fn expectUndo(input: []const u8, expected: []const u8) !void {
    var f: Filter = .{};
    const got = try undone(&f, input);
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(expected, got);
}

test "every color code is tracked and reset by its own code" {
    try expectUndo("\x1b]5;1;red;3;blue\x07", "\x1b]105;1\x1b\\\x1b]105;3\x1b\\");
    try expectUndo("\x1b]105;2\x07", "\x1b]105;2\x1b\\");
    try expectUndo("\x1b]105\x07", "\x1b]105\x1b\\");
    try expectUndo("\x1b]4;258;red\x07", "\x1b]105;2\x1b\\");
    try expectUndo("\x1b]17;red\x07", "\x1b]117\x1b\\");
    try expectUndo("\x1b]19;red\x07", "\x1b]119\x1b\\");
    try expectUndo("\x1b]117\x07\x1b]119\x07", "\x1b]117\x1b\\\x1b]119\x1b\\");
    try expectUndo("\x1b]104;7;9\x07", "\x1b]104;7\x1b\\\x1b]104;9\x1b\\");
    try expectUndo("\x1b]104\x07", "\x1b]104\x1b\\");
    try expectUndo("\x1b]104;\x07", "\x1b]104\x1b\\");
    try expectUndo("\x1b]4;1;red;2;blue\x07", "\x1b]104;1\x1b\\\x1b]104;2\x1b\\");
    // Colors nothing restores are not tracked.
    try expectUndo("\x1b]13;red\x07\x1b]14;red\x07\x1b]18;red\x07", "");
    try expectUndo("\x1b]4;999;red\x07\x1b]4;x;red\x07", "");
}

test "OSC 21 sets, dynamic values and resets count, by key" {
    try expectUndo(
        "\x1b]21;foreground=red;cursor=;background\x07",
        "\x1b]110\x1b\\\x1b]111\x1b\\\x1b]112\x1b\\",
    );
    try expectUndo(
        "\x1b]21;selection_background=red;selection_foreground=blue\x07",
        "\x1b]117\x1b\\\x1b]119\x1b\\",
    );
    try expectUndo("\x1b]21;7=red;255=blue\x07", "\x1b]104;7\x1b\\\x1b]104;255\x1b\\");
    // A key with no `=` is the reset form. `key=` would pick a dynamic color.
    try expectUndo(
        "\x1b]21;cursor_text=red;visual_bell;transparent_background_color3=\x07",
        "\x1b]21;cursor_text\x1b\\\x1b]21;visual_bell\x1b\\\x1b]21;transparent_background_color3" ++
            "\x1b\\",
    );
    try expectUndo("\x1b]21;nonsense=red;999=blue;=red\x07", "");
}

test "empty and query fields in multi-color OSC are not changes" {
    try expectUndo("\x1b]10;;blue\x07", "\x1b]111\x1b\\");
    try expectUndo("\x1b]10;red;;green\x07", "\x1b]110\x1b\\\x1b]112\x1b\\");
    try expectUndo("\x1b]11;\x07", "");
    try expectUndo("\x1b]11;;red\x07", "\x1b]112\x1b\\");
    try expectUndo("\x1b]10;;;\x07", "");
    // Field by field the chain runs from 10 up to 19.
    try expectUndo("\x1b]17;;;blue\x07", "\x1b]119\x1b\\");
    try expectUndo("\x1b]10;;;;;;;;;;blue;red\x07", "\x1b]119\x1b\\");
    try expectUndo("\x1b]4;1;\x07", "");
    // A field holding a query takes the whole sequence off the wire, so it
    // changes nothing on the host and must not count.
    for ([_][]const u8{
        "\x1b]10;?;blue\x07",
        "\x1b]11;red;?\x07",
        "\x1b]5;1;?\x07",
        "\x1b]17;?\x07",
        "\x1b]19;?\x1b\\",
        "\x1b]13;?\x07",
        "\x1b]21;foreground=?\x07",
        "\x1b]21;7=?;cursor=?\x07",
        "\x1b]105;?\x07",
    }) |query| {
        var f: Filter = .{};
        var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer out.deinit();
        try f.feed(&out.writer, query);
        try std.testing.expectEqualStrings("", out.written());
        try std.testing.expectEqual(Touched{}, f.touched);
    }
}

test "undo restores what the host reported, resets the rest" {
    var snap: host_probe.Snapshot = .{};
    snap.palette[1] = host_probe.Spec.parse("rgb:01/02/03").?;
    snap.special[2] = host_probe.Spec.parse("rgb:04/05/06").?;
    snap.dynamic[1] = host_probe.Spec.parse("rgb:10/20/30").?;
    snap.dynamic[3] = host_probe.Spec.parse("rgb:07/08/09").?;
    snap.cursor_shape = 4;
    var f: Filter = .{ .snapshot = &snap };
    const got = try undone(
        &f,
        "\x1b]4;1;red;2;red\x07\x1b]5;2;red\x07\x1b]10;red\x07\x1b]11;red\x07\x1b]17;red\x07" ++
            "\x1b[2 q\x1b[3g",
    );
    defer std.testing.allocator.free(got);
    try std.testing.expectEqualStrings(
        "\x1b]4;1;rgb:01/02/03\x1b\\\x1b]104;2\x1b\\\x1b]5;2;rgb:04/05/06\x1b\\" ++
            "\x1b]110\x1b\\\x1b]11;rgb:10/20/30\x1b\\\x1b]17;rgb:07/08/09\x1b\\\x1b[4 q\x1b[?5W",
        got,
    );
    try std.testing.expectEqual(Touched{}, f.touched);

    // A pane that resets everything: known entries come back one by one.
    var g: Filter = .{ .snapshot = &snap };
    const all = try undone(&g, "\x1b]104\x07");
    defer std.testing.allocator.free(all);
    try std.testing.expect(std.mem.indexOf(u8, all, "\x1b]4;1;rgb:01/02/03\x1b\\") != null);
    try std.testing.expect(std.mem.indexOf(u8, all, "\x1b]104;255\x1b\\") != null);
    try std.testing.expect(std.mem.indexOf(u8, all, "\x1b]104\x1b\\") == null);
}

test "an undo before the replies came stays due" {
    var snap: host_probe.Snapshot = .{ .pending = true };
    var f: Filter = .{ .snapshot = &snap };
    const early = try undone(&f, "\x1b]11;red\x07\x1b[?1049h\x1b[2 q\x1b]21;visual_bell=red\x07");
    defer std.testing.allocator.free(early);
    try std.testing.expectEqualStrings(
        "\x1b[?1049l\x1b]111\x1b\\\x1b]21;visual_bell\x1b\\\x1b[0 q",
        early,
    );
    snap.dynamic[1] = host_probe.Spec.parse("rgb:10/20/30").?;
    snap.cursor_shape = 3;
    snap.pending = false;
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try f.undo(&out.writer);
    // The alternate screen and the Kitty key were left and reset for good.
    try std.testing.expectEqualStrings("\x1b]11;rgb:10/20/30\x1b\\\x1b[3 q", out.written());
    try std.testing.expectEqual(Touched{}, f.touched);
}

test "soft reset and the detach restore turn off every mouse encoding and synchronized output" {
    for ([_][]const u8{
        "\x1b[?1005l",
        "\x1b[?1006l",
        "\x1b[?1015l",
        "\x1b[?1016l",
        "\x1b[?1000l",
        "\x1b[?1002l",
        "\x1b[?1003l",
        "\x1b[?2026l",
    }) |mode| {
        try std.testing.expect(std.mem.indexOf(u8, soft_reset, mode) != null);
        try std.testing.expect(std.mem.indexOf(u8, restore_modes, mode) != null);
    }
}
