//! Pane frames: every tiled pane is a box of line cells around its
//! rectangle. The top border holds its state mark, name and detail at the
//! left and a label (a chip, a note, the cwd) at the right. Frames that
//! share a line (no gap between them) meet in junctions. Free of App state so
//! it can be tested on a bare surface.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const Surface = term.Surface;
const Style = term.Style;
const Rect = @import("../core/root.zig").geometry.Rect;

/// How a border is drawn, weakest first: the highest of the panes sharing a
/// cell wins (focused, else a tile that needs you, else `rule`).
pub const Look = enum { rule, needs, focus };

pub const Mark = struct { glyph: []const u8, style: Style };

/// One pane's frame and the title in its top border.
pub const Line = struct {
    /// The pane's rectangle, the inside of its frame; its title line is the row above.
    rect: Rect = .{},
    /// The pane's name.
    title: []const u8 = "",
    /// Muted, after the name: `exited 1`, the group tag.
    detail: []const u8 = "",
    /// At the right: a chip, the note, else the cwd.
    tag: []const u8 = "",
    /// The state mark, which always stays.
    mark: ?Mark = null,
    /// The app's own glyph, after the name.
    mark_tag: ?Mark = null,
    look: Look = .rule,
    /// The right label's own style (a filled chip, `needs you` in warn).
    tag_style: ?Style = null,
};

pub const Styles = struct {
    rule: Style,
    needs: Style,
    focus: Style,
    title: Style,
    title_focus: Style,
    detail: Style,
    tag: Style,
};

pub const Input = struct {
    /// Every tiled pane with its frame; a pane's `rect` is the inside.
    lines: []const Line,
    styles: Styles,
    /// Whether a focused frame is drawn with heavy lines (the screen can and
    /// the theme allows it); else it is light, in the signal.
    heavy: bool = true,
    /// Frames in ASCII: `+`, `-` and `|` (the Linux console, a non-UTF-8 locale).
    ascii: bool = false,
    /// Thin frames: a one-eighth line on the outer edge of the frame's
    /// cells, so the space around a frame looks as wide as its gap. Only
    /// for frames that share no line; focus is shown by colour alone.
    /// `ascii` wins.
    thin: bool = false,
};

/// A frame: the cells around a pane's rectangle.
const Frame = struct { x0: i32, y0: i32, x1: i32, y1: i32 };

fn frameOf(l: Line) Frame {
    return .{
        .x0 = @as(i32, l.rect.x) - 1,
        .y0 = @as(i32, l.rect.y) - 1,
        .x1 = @as(i32, l.rect.x) + l.rect.width,
        .y1 = @as(i32, l.rect.y) + l.rect.height,
    };
}

fn onFrame(f: Frame, x: i32, y: i32) bool {
    if (x < f.x0 or x > f.x1 or y < f.y0 or y > f.y1) return false;
    return x == f.x0 or x == f.x1 or y == f.y0 or y == f.y1;
}

fn drawn(l: Line) bool {
    return l.rect.width > 0 and l.rect.height > 0;
}

/// The strongest look of the frames that have a line cell at `x`, `y`, or
/// null when none does. Where frames share a line (no gap) it is one cell.
fn lookAt(in: Input, x: i32, y: i32) ?Look {
    var found: ?Look = null;
    for (in.lines) |l| if (drawn(l) and onFrame(frameOf(l), x, y)) {
        found = if (found) |f| maxLook(f, l.look) else l.look;
    };
    return found;
}

pub fn maxLook(a: Look, b: Look) Look {
    return if (@backingInt(a) >= @backingInt(b)) a else b;
}

const light = [16][]const u8{
    " ",
    "│",
    "│",
    "│",
    "─",
    "┘",
    "┐",
    "┤",
    "─",
    "└",
    "┌",
    "├",
    "─",
    "┴",
    "┬",
    "┼",
};

const heavy = [16][]const u8{
    " ",
    "┃",
    "┃",
    "┃",
    "━",
    "┛",
    "┓",
    "┫",
    "━",
    "┗",
    "┏",
    "┣",
    "━",
    "┻",
    "┳",
    "╋",
};

fn styleOf(in: Input, look: Look) Style {
    return switch (look) {
        .rule => in.styles.rule,
        .needs => in.styles.needs,
        .focus => in.styles.focus,
    };
}

/// One line cell of a frame. Its arms reach the neighbouring line cells, so
/// frames that share a line meet in junctions. A junction takes the strongest
/// look of the frames it touches and has all its arms, so where a heavy line
/// meets a light one the junction is the heavy glyph (`┣`).
fn lineCell(in: Input, surface: *Surface, x: i32, y: i32, look: Look) !void {
    var mask: u4 = 0;
    for (arms) |a| {
        if (lookAt(in, x + a.dx, y + a.dy) != null) mask |= a.bit;
    }
    try putLine(in, surface, x, y, mask, look);
}

/// A line cell's arm: its bit in a glyph mask and the neighbour it reaches.
const Arm = struct { bit: u4, dx: i32, dy: i32 };
pub const arms = [_]Arm{
    .{ .bit = 1, .dx = 0, .dy = -1 },
    .{ .bit = 2, .dx = 0, .dy = 1 },
    .{ .bit = 4, .dx = -1, .dy = 0 },
    .{ .bit = 8, .dx = 1, .dy = 0 },
};

/// Puts the line glyph with the arms of `mask` at `x`, `y`, in `look`.
pub fn putLine(in: Input, surface: *Surface, x: i32, y: i32, mask: u4, look: Look) !void {
    if (in.ascii) {
        const glyph = switch (mask) {
            0 => " ",
            1, 2, 3 => "|",
            4, 8, 12 => "-",
            else => "+",
        };
        return surface.put(@intCast(x), @intCast(y), .{ .text = glyph, .style = styleOf(in, look) });
    }
    // Hairlines; the focused pane's are heavy too, a cue that needs no colour.
    const set = if (look == .focus and in.heavy) &heavy else &light;
    try surface.put(@intCast(x), @intCast(y), .{ .text = set[mask], .style = styleOf(in, look) });
}

/// Draws every pane's frame and its title line, in the top border. Panes are
/// drawn by the caller, inside.
pub fn draw(surface: *Surface, in: Input) !void {
    for (in.lines) |l| {
        if (!drawn(l)) continue;
        const f = frameOf(l);
        if (in.thin and !in.ascii) {
            try thinFrame(surface, f, styleOf(in, l.look));
            continue;
        }
        var y = f.y0;
        while (y <= f.y1) : (y += 1) {
            var x = f.x0;
            // Between the vertical edges only the edges themselves are line cells.
            const step: i32 = if (y == f.y0 or y == f.y1) 1 else f.x1 - f.x0;
            while (x <= f.x1) : (x += step) {
                if (x < 0 or y < 0) continue;
                try lineCell(in, surface, x, y, lookAt(in, x, y) orelse l.look);
            }
        }
    }
    for (in.lines) |l| try title(surface, in, l);
}

/// The glyphs of a thin frame: one-eighth lines on the outer edge of each
/// cell, the corners from Symbols for Legacy Computing.
const thin = struct {
    const top = "▔";
    const bottom = "▁";
    const left = "▏";
    const right = "▕";
    const top_left = "\u{1FB7D}";
    const top_right = "\u{1FB7E}";
    const bottom_left = "\u{1FB7C}";
    const bottom_right = "\u{1FB7F}";
};

/// Frame `f` drawn thin, in `style`.
fn thinFrame(surface: *Surface, f: Frame, style: Style) !void {
    var y = f.y0;
    while (y <= f.y1) : (y += 1) {
        var x = f.x0;
        const edge = y == f.y0 or y == f.y1;
        const step: i32 = if (edge) 1 else f.x1 - f.x0;
        while (x <= f.x1) : (x += step) {
            if (x < 0 or y < 0) continue;
            const glyph = if (y == f.y0)
                (if (x == f.x0) thin.top_left else if (x == f.x1) thin.top_right else thin.top)
            else if (y == f.y1)
                (if (x == f.x0) thin.bottom_left else if (x == f.x1) thin.bottom_right else thin.bottom)
            else if (x == f.x0) thin.left else thin.right;
            try surface.put(@intCast(x), @intCast(y), .{ .text = glyph, .style = style });
        }
    }
}

/// Bidi marks, embeddings, overrides and isolates, and the other invisible
/// format characters (zero-width space, line and paragraph separators, word
/// joiner and invisible operators, deprecated format characters, soft hyphen,
/// combining grapheme joiner, Mongolian vowel separator, Hangul fillers, BOM,
/// interlinear annotations, tags and variation selectors supplement). U+200C
/// and U+200D stay: Persian and Indic scripts and emoji ZWJ sequences need them.
fn isInvisible(c: u21) bool {
    return c == 0x00ad or
        c == 0x034f or
        c == 0x061c or
        c == 0x115f or
        c == 0x1160 or
        c == 0x17b4 or
        c == 0x17b5 or
        c == 0x180e or
        c == 0x2800 or
        c == 0xffa0 or
        (c >= 0x1d173 and c <= 0x1d17a) or
        c == 0x200b or
        c == 0x200e or
        c == 0x200f or
        (c >= 0x2028 and c <= 0x202e) or
        (c >= 0x2060 and c <= 0x2064) or
        (c >= 0x2066 and c <= 0x206f) or
        c == 0x3164 or
        c == 0xfeff or
        (c >= 0xfff9 and c <= 0xfffb) or
        (c >= 0xe0000 and c <= 0xe007f) or
        (c >= 0xe0100 and c <= 0xe01ef);
}

/// Drops control characters (C0, DEL and C1), U+00A0, the invisible and bidi
/// characters of `isInvisible` and each byte that is not
/// valid UTF-8: a title is program-controlled, and one bad byte must not blank
/// the rest.
pub fn clean(buf: []u8, s: []const u8) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch {
            i += 1;
            continue;
        };
        if (i + len > s.len) {
            i += 1;
            continue;
        }
        const cp = s[i..][0..len];
        const c = std.unicode.utf8Decode(cp) catch {
            i += 1;
            continue;
        };
        i += len;
        if (c < 0x20 or c == 0x7f or (c >= 0x80 and c <= 0x9f) or c == 0xa0 or isInvisible(c))
            continue;
        if (n + cp.len > buf.len) break;
        @memcpy(buf[n..][0..cp.len], cp);
        n += cp.len;
    }
    return buf[0..n];
}

/// What of a title line fits in `width` cells (the frame's inside). The line
/// is the leading line cell and a space, the state mark, the left side (name,
/// the app's glyph, detail), the right label between line cells, and a space
/// and a line cell before the corner. When it is too long the left side is
/// cut from its end with `…` (down to a first cell and `…`), then the label
/// goes and the left side takes the room, then everything after the mark,
/// and last the leading line cell: the state mark always stays.
pub const Fit = struct {
    lead: bool,
    /// Cells of the left side that show, a final `…` included.
    left: usize,
    /// The left side is cut; its last cell is `…`.
    cut: bool,
    label: bool,
};

/// A line cell and a space before the mark, the mark itself.
const head_w: usize = 3;
/// The space after the left side and the line cell before the corner.
const tail_w: usize = 2;
/// The space, at least one line cell and the space around the gap before the label.
const gap_w: usize = 3;

/// `ell` is the width of the ellipsis (3 in ASCII).
pub fn fit(width: usize, left_w: usize, label_w: usize, ell: usize) Fit {
    var f: Fit = .{ .lead = false, .left = 0, .cut = false, .label = false };
    if (width < head_w) return f;
    f.lead = true;
    // The space between the mark and the left side.
    const sp: usize = if (left_w > 0) 1 else 0;
    if (label_w > 0) {
        const chrome = head_w + sp + gap_w + label_w + tail_w;
        if (chrome + left_w <= width) {
            f.left = left_w;
            f.label = true;
            return f;
        }
        // Room for a first cell and `…`.
        if (chrome + @min(left_w, 1 + ell) <= width) {
            f.label = true;
            if (left_w > 0) {
                f.left = width - chrome;
                f.cut = true;
            }
            return f;
        }
    }
    const room = width -| (head_w + sp + tail_w);
    if (left_w <= room) {
        f.left = left_w;
    } else if (room >= 1 + ell) {
        f.left = room;
        f.cut = true;
    }
    return f;
}

/// One run of the title's left side, in one style.
const Piece = struct { text: []const u8, style: Style };

/// The separator before the detail.
const detail_sep = " · ";
const detail_sep_ascii = " - ";

pub fn title(surface: *Surface, in: Input, l: Line) !void {
    if (l.rect.width == 0 or l.rect.height == 0 or l.rect.y == 0) return;
    const y = l.rect.y - 1;
    const w: usize = l.rect.width;
    var tbuf: [256]u8 = undefined;
    const name = clean(&tbuf, l.title);
    var gbuf: [1024]u8 = undefined;
    const tag = clean(&gbuf, l.tag);
    var dbuf: [1024]u8 = undefined;
    const detail = clean(&dbuf, l.detail);
    const focus = l.look == .focus;
    const line = styleOf(in, l.look);
    const name_style = if (focus) in.styles.title_focus else in.styles.title;

    const sep = if (in.ascii) detail_sep_ascii else detail_sep;
    // `…` is not ASCII.
    const ell = if (in.ascii) "..." else "…";
    const ell_w = text_width.width(ell);
    // The left side after the state mark, in the order of its pieces.
    var pieces: [5]Piece = undefined;
    var n: usize = 0;
    var left_w: usize = 0;
    if (name.len > 0) {
        pieces[n] = .{ .text = name, .style = name_style };
        n += 1;
    }
    if (l.mark_tag) |m| {
        if (name.len > 0) {
            pieces[n] = .{ .text = " ", .style = line };
            n += 1;
        }
        pieces[n] = .{ .text = m.glyph, .style = m.style };
        n += 1;
    }
    // The separator and the detail are cut together.
    const detail_at = n;
    if (detail.len > 0) {
        if (n > 0) {
            pieces[n] = .{ .text = sep, .style = in.styles.detail };
            n += 1;
        }
        pieces[n] = .{ .text = detail, .style = in.styles.detail };
        n += 1;
    }
    for (pieces[0..n]) |p| left_w += text_width.width(p.text);

    // A line with nothing to show has no title.
    if (l.mark == null and left_w == 0) return;
    const label_w = text_width.width(tag);
    const f = fit(w, left_w, label_w, ell_w);
    var x: u16 = l.rect.x;
    const right = l.rect.x + l.rect.width;
    if (!f.lead) {
        if (l.mark) |m| try surface.text(.{ .x = x, .y = y, .width = 1, .height = 1 }, m.glyph, m.style);
        return;
    }
    try surface.text(.{ .x = x + 1, .y = y, .width = 1, .height = 1 }, " ", line);
    x +|= 2;
    if (l.mark) |m| {
        try surface.text(.{ .x = x, .y = y, .width = 1, .height = 1 }, m.glyph, m.style);
        x +|= 1;
    }

    if (f.left > 0) {
        try surface.text(.{ .x = x, .y = y, .width = 1, .height = 1 }, " ", line);
        x +|= 1;
        var room = f.left - if (f.cut) ell_w else 0;
        var last = name_style;
        for (pieces[0..n], 0..) |p, i| {
            // A cut detail needs its separator, a cell of text and the `…`.
            if (f.cut and i == detail_at and room < text_width.width(sep) + 1) break;
            const shown = if (f.cut) text_width.fitPrefix(p.text, room) else p.text;
            const sw: u16 = @intCast(text_width.width(shown));
            try surface.text(.{ .x = x, .y = y, .width = right - x, .height = 1 }, shown, p.style);
            x +|= sw;
            room -|= sw;
            last = p.style;
            if (shown.len < p.text.len) break;
        }
        if (f.cut) {
            try surface.text(.{ .x = x, .y = y, .width = right - x, .height = 1 }, ell, last);
            x +|= @intCast(ell_w);
        }
    }

    // A drawn piece is followed by one space in the line's style.
    if (x < right) {
        try surface.text(.{ .x = x, .y = y, .width = right - x, .height = 1 }, " ", line);
    }

    if (f.label) {
        const tw: u16 = @intCast(label_w);
        // The label sits at the right with a space and one line cell after it.
        const at = right - 2 - tw;
        try surface.text(.{ .x = at - 1, .y = y, .width = 1, .height = 1 }, " ", line);
        try surface.text(
            .{ .x = at, .y = y, .width = tw, .height = 1 },
            tag,
            l.tag_style orelse in.styles.tag,
        );
        try surface.text(.{ .x = at + tw, .y = y, .width = 1, .height = 1 }, " ", line);
    }
}

/// Resize mode's tag: the pane's size, `cols×rows`, padded when it is a
/// filled label.
pub fn sizeTag(buf: []u8, cols: u16, rows: u16, filled: bool) []const u8 {
    const pad = if (filled) " " else "";
    return std.fmt.bufPrint(buf, "{s}{d}×{d}{s}", .{ pad, cols, rows, pad }) catch "";
}

/// A zoomed pane's tag, a filled label like the size: ` ⤢ zoomed `.
pub const zoom_tag = " ⤢ zoomed ";

/// The top line's float count: `◰ n floats`, empty with none.
pub fn floatCount(buf: []u8, n: usize) []const u8 {
    if (n == 0) return "";
    return std.fmt.bufPrint(buf, "◰ {d} float{s}", .{ n, if (n == 1) "" else "s" }) catch "";
}

/// The index in `ids` after `focus` (wrapping), or the first when `focus`
/// is none of them; null when `ids` is empty.
pub fn nextAfter(ids: []const []const u8, focus: ?[]const u8) ?usize {
    if (ids.len == 0) return null;
    const f = focus orelse return 0;
    for (ids, 0..) |id, i| if (std.mem.eql(u8, id, f)) return (i + 1) % ids.len;
    return 0;
}

test "float count and focus cycle" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("◰ 2 floats", floatCount(&buf, 2));
    try std.testing.expectEqualStrings("◰ 1 float", floatCount(&buf, 1));
    try std.testing.expectEqualStrings("", floatCount(&buf, 0));
    const ids = [_][]const u8{ "p1", "p2", "p3" };
    try std.testing.expectEqual(@as(?usize, 0), nextAfter(&ids, null));
    try std.testing.expectEqual(@as(?usize, 0), nextAfter(&ids, "p0"));
    try std.testing.expectEqual(@as(?usize, 2), nextAfter(&ids, "p2"));
    try std.testing.expectEqual(@as(?usize, 0), nextAfter(&ids, "p3"));
    try std.testing.expectEqual(@as(?usize, null), nextAfter(&.{}, "p1"));
}

test "resize and zoom tags" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("94×47", sizeTag(&buf, 94, 47, false));
    try std.testing.expectEqualStrings(" 95×47 ", sizeTag(&buf, 95, 47, true));
    try std.testing.expectEqualStrings(" ⤢ zoomed ", zoom_tag);
}

fn testStyles() Styles {
    return .{
        .rule = .{ .fg = .{ .index = 8 } },
        .needs = .{ .fg = .{ .index = 3 } },
        .focus = .{ .fg = .{ .index = 11 } },
        .title = .{ .bold = true },
        .title_focus = .{ .bold = true, .fg = .{ .index = 11 } },
        .detail = .{ .dim = true },
        .tag = .{ .dim = true },
    };
}

const Opts = struct { heavy: bool = true, ascii: bool = false };

/// The top row of one tile `outer` columns wide (its frame included).
fn topRow(a: std.mem.Allocator, outer: u16, l: Line, o: Opts) ![]u8 {
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, outer, 4);
    defer s.deinit(&sink.writer);
    var line = l;
    line.rect = .{ .x = 1, .y = 1, .width = outer - 2, .height = 2 };
    try draw(&s, .{
        .lines = &.{line},
        .styles = testStyles(),
        .heavy = o.heavy,
        .ascii = o.ascii,
    });
    return term.widgets.testing.rowText(a, &s, 0);
}

fn expectTop(outer: u16, l: Line, o: Opts, want: []const u8) !void {
    const a = std.testing.allocator;
    const got = try topRow(a, outer, l, o);
    defer a.free(got);
    try std.testing.expectEqualStrings(want, got);
}

const mark_info: Mark = .{ .glyph = "◆", .style = .{ .fg = .{ .index = 4 } } };
const mark_warn: Mark = .{ .glyph = "▲", .style = .{ .fg = .{ .index = 3 } } };
const mark_idle: Mark = .{ .glyph = "○", .style = .{ .dim = true } };
const mark_ok: Mark = .{ .glyph = "●", .style = .{ .fg = .{ .index = 2 } } };
const mark_bad: Mark = .{ .glyph = "✕", .style = .{ .fg = .{ .index = 1 } } };

test "fit cuts the left side, then drops the label, then all but the mark" {
    const t = std.testing;
    // Whole: "─ ● " + left + " ─ " + label + " ─".
    var f = fit(40, 10, 5, 1);
    try t.expect(f.lead and f.label and f.left == 10 and !f.cut);
    // The left side is cut first, down to a first cell and `…`.
    f = fit(20, 10, 5, 1);
    try t.expect(f.label and f.cut and f.left == 6);
    f = fit(16, 10, 5, 1);
    try t.expect(f.label and f.cut and f.left == 2);
    // Then the label goes and the left side takes the room.
    f = fit(15, 10, 5, 1);
    try t.expect(!f.label and f.cut and f.left == 9);
    f = fit(12, 10, 5, 1);
    try t.expect(!f.label and f.cut and f.left == 6);
    f = fit(9, 10, 5, 1);
    try t.expect(!f.label and f.cut and f.left == 3);
    // Then everything after the mark.
    f = fit(5, 10, 5, 1);
    try t.expect(f.lead and !f.label and f.left == 0 and !f.cut);
    // Last the leading line cell.
    f = fit(2, 10, 5, 1);
    try t.expect(!f.lead and f.left == 0 and !f.label);
    // A mark alone with a label.
    f = fit(13, 0, 5, 1);
    try t.expect(f.lead and f.label and f.left == 0);
}

test "two framed panes with a gap between them" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 26, 5);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{
            .rect = .{ .x = 1, .y = 1, .width = 10, .height = 3 },
            .title = "zsh",
            .mark = mark_idle,
            .look = .focus,
        },
        .{
            .rect = .{ .x = 15, .y = 1, .width = 10, .height = 3 },
            .title = "vim",
            .mark = mark_idle,
        },
    };

    try draw(&s, .{ .lines = &lines, .styles = testStyles(), .heavy = false });
    var out: std.ArrayList([]u8) = .empty;
    defer {
        for (out.items) |r| a.free(r);
        out.deinit(a);
    }

    try rowsOf(a, &s, 0, 5, &out);
    try std.testing.expectEqualStrings("┌─ ○ zsh ──┐  ┌─ ○ vim ──┐", out.items[0]);
    try std.testing.expectEqualStrings("│          │  │          │", out.items[1]);
    try std.testing.expectEqualStrings("└──────────┘  └──────────┘", out.items[4]);
    // The focused frame is in the signal, the other in the rule colour.
    try std.testing.expectEqual(Style{ .fg = .{ .index = 11 } }, s.get(0, 2).?.style);
    try std.testing.expectEqual(Style{ .fg = .{ .index = 8 } }, s.get(14, 2).?.style);
}

test "thin frames: one-eighth lines on the outer edge, focus by colour alone" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 26, 5);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{
            .rect = .{ .x = 1, .y = 1, .width = 10, .height = 3 },
            .title = "zsh",
            .mark = mark_idle,
            .look = .focus,
        },
        .{
            .rect = .{ .x = 15, .y = 1, .width = 10, .height = 3 },
            .title = "vim",
            .mark = mark_idle,
        },
    };

    // Heavy is asked for, but a thin line has one weight.
    try draw(&s, .{ .lines = &lines, .styles = testStyles(), .heavy = true, .thin = true });
    var out: std.ArrayList([]u8) = .empty;
    defer {
        for (out.items) |r| a.free(r);
        out.deinit(a);
    }

    try rowsOf(a, &s, 0, 5, &out);
    try std.testing.expectEqualStrings("\u{1FB7D}▔ ○ zsh ▔▔\u{1FB7E}  \u{1FB7D}▔ ○ vim ▔▔\u{1FB7E}", out.items[0]);
    try std.testing.expectEqualStrings("▏          ▕  ▏          ▕", out.items[1]);
    try std.testing.expectEqualStrings("\u{1FB7C}▁▁▁▁▁▁▁▁▁▁\u{1FB7F}  \u{1FB7C}▁▁▁▁▁▁▁▁▁▁\u{1FB7F}", out.items[4]);
    try std.testing.expectEqual(Style{ .fg = .{ .index = 11 } }, s.get(0, 2).?.style);
    try std.testing.expectEqual(Style{ .fg = .{ .index = 8 } }, s.get(14, 2).?.style);
    // Every glyph is one cell wide.
    try std.testing.expectEqual(@as(usize, 26), text_width.width(out.items[0]));

    // ASCII wins over thin.
    try draw(&s, .{ .lines = &lines, .styles = testStyles(), .thin = true, .ascii = true });
    try std.testing.expectEqualStrings("+", s.get(0, 0).?.text);
}

test "a focused frame is heavy" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 6, 4);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{ .rect = .{ .x = 1, .y = 1, .width = 4, .height = 2 }, .look = .focus },
    };

    try draw(&s, .{ .lines = &lines, .styles = testStyles() });
    try std.testing.expectEqualStrings("┏", s.get(0, 0).?.text);
    try std.testing.expectEqualStrings("┓", s.get(5, 0).?.text);
    try std.testing.expectEqualStrings("┃", s.get(0, 1).?.text);
    try std.testing.expectEqualStrings("┗", s.get(0, 3).?.text);
    try std.testing.expectEqualStrings("┛", s.get(5, 3).?.text);
}

test "frames that share their lines meet in junctions" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 13, 8);
    defer s.deinit(&sink.writer);
    // p0 left; p1 top right; p2 bottom right; no gaps.
    const lines = [_]Line{
        .{ .rect = .{ .x = 1, .y = 1, .width = 5, .height = 6 }, .title = "zsh" },
        .{ .rect = .{ .x = 7, .y = 1, .width = 5, .height = 2 }, .title = "vim" },
        .{ .rect = .{ .x = 7, .y = 4, .width = 5, .height = 3 }, .title = "git" },
    };

    try draw(&s, .{ .lines = &lines, .styles = testStyles(), .heavy = false });
    try std.testing.expectEqualStrings("┬", s.get(6, 0).?.text);
    try std.testing.expectEqualStrings("├", s.get(6, 3).?.text);
    try std.testing.expectEqualStrings("┤", s.get(12, 3).?.text);
    try std.testing.expectEqualStrings("┴", s.get(6, 7).?.text);
}

test "a junction of a heavy and a light line is the heavy glyph" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 13, 8);
    defer s.deinit(&sink.writer);
    var lines = [_]Line{
        .{ .rect = .{ .x = 1, .y = 1, .width = 5, .height = 6 }, .look = .focus },
        .{ .rect = .{ .x = 7, .y = 1, .width = 5, .height = 2 } },
        .{ .rect = .{ .x = 7, .y = 4, .width = 5, .height = 3 } },
    };

    try draw(&s, .{ .lines = &lines, .styles = testStyles() });
    try std.testing.expectEqualStrings("┳", s.get(6, 0).?.text);
    // The vertical keeps its arm where p2's top line meets it.
    try std.testing.expectEqualStrings("┣", s.get(6, 3).?.text);
    // Equal looks draw the light junction.
    lines[0].look = .rule;
    try draw(&s, .{ .lines = &lines, .styles = testStyles() });
    try std.testing.expectEqualStrings("┬", s.get(6, 0).?.text);
    try std.testing.expectEqualStrings("├", s.get(6, 3).?.text);
}

test "the states of a tile, as the top borders of tiles 64 columns wide" {
    const o: Opts = .{};
    try expectTop(64, .{
        .title = "claude-code",
        .detail = "venomx-201",
        .tag = "~/venom-org/venomx",
        .mark = mark_info,
        .look = .focus,
    }, o, "┏━ ◆ claude-code · venomx-201 ━━━━━━━━━━━━ ~/venom-org/venomx ━┓");
    // Resize mode: the size chip.
    try expectTop(64, .{
        .title = "claude-code",
        .detail = "venomx-201",
        .tag = " 62×19 ",
        .tag_style = .{ .reverse = true },
        .mark = mark_info,
        .look = .focus,
    }, o, "┏━ ◆ claude-code · venomx-201 ━━━━━━━━━━━━━━━━━━━━━━━  62×19  ━┓");
    try expectTop(64, .{
        .title = "zsh",
        .tag = "~/venom-org",
        .mark = mark_idle,
    }, o, "┌─ ○ zsh ──────────────────────────────────────── ~/venom-org ─┐");
    try expectTop(64, .{
        .title = "opencode",
        .detail = "venom-terminal-themes",
        .tag = "done 2m ago",
        .mark = mark_ok,
    }, o, "┌─ ● opencode · venom-terminal-themes ─────────── done 2m ago ─┐");
    try expectTop(64, .{
        .title = "codex",
        .detail = "venom-desk-88",
        .tag = "needs you",
        .mark = mark_warn,
        .look = .needs,
    }, o, "┌─ ▲ codex · venom-desk-88 ──────────────────────── needs you ─┐");
    try expectTop(64, .{
        .title = "zig",
        .detail = "exited 1",
        .tag = "alt+q close",
        .mark = mark_bad,
    }, o, "┌─ ✕ zig · exited 1 ───────────────────────────── alt+q close ─┐");
}

test "the app's glyph follows the name" {
    try expectTop(40, .{
        .title = "codex",
        .detail = "ops",
        .mark = mark_idle,
        .mark_tag = .{ .glyph = "★", .style = .{} },
    }, .{}, "┌─ ○ codex ★ · ops ────────────────────┐");
}

test "a long title is cut before the right label, and the state mark stays" {
    const l: Line = .{
        .title = "opencode",
        .detail = "venom-terminal-themes",
        .tag = "done 2m ago",
        .mark = mark_ok,
    };
    const o: Opts = .{};
    try expectTop(64, l, o, "┌─ ● opencode · venom-terminal-themes ─────────── done 2m ago ─┐");
    try expectTop(40, l, o, "┌─ ● opencode · venom-… ─ done 2m ago ─┐");
    try expectTop(24, l, o, "┌─ ● o… ─ done 2m ago ─┐");
    try expectTop(16, l, o, "┌─ ● opencod… ─┐");
    try expectTop(7, l, o, "┌─ ● ─┐");
    try expectTop(3, l, o, "┌●┐");
    // The detail goes whole once its first cell would not fit.
    try expectTop(33, l, o, "┌─ ● opencode… ─── done 2m ago ─┐");
}

test "the detail is cut by cells: a separator and a cell of text, then the ellipsis" {
    const l: Line = .{
        .title = "opencode",
        .detail = "venom-terminal-themes",
        .tag = "done 2m ago",
        .mark = mark_ok,
    };
    try expectTop(36, l, .{}, "┌─ ● opencode · ve… ─ done 2m ago ─┐");
    try expectTop(35, l, .{}, "┌─ ● opencode · v… ─ done 2m ago ─┐");
}

test "ASCII frames use - and ... for the separator and the cut" {
    const l: Line = .{
        .title = "opencode",
        .detail = "venom-terminal-themes",
        .tag = "done 2m ago",
        .mark = mark_ok,
    };
    const o: Opts = .{ .ascii = true };
    try expectTop(64, l, o, "+- ● opencode - venom-terminal-themes ----------- done 2m ago -+");
    try expectTop(40, l, o, "+- ● opencode - veno... - done 2m ago -+");
    try expectTop(24, l, o, "+- ● opencode - ve... -+");
    try expectTop(16, l, o, "+- ● openc... -+");
}

test "ASCII frames" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 13, 8);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{
            .rect = .{ .x = 1, .y = 1, .width = 5, .height = 6 },
            .title = "zsh",
            .mark = mark_idle,
            .look = .focus,
        },
        .{ .rect = .{ .x = 7, .y = 1, .width = 5, .height = 2 } },
        .{ .rect = .{ .x = 7, .y = 4, .width = 5, .height = 3 } },
    };
    try draw(&s, .{ .lines = &lines, .styles = testStyles(), .ascii = true });
    var out: std.ArrayList([]u8) = .empty;
    defer {
        for (out.items) |r| a.free(r);
        out.deinit(a);
    }

    try rowsOf(a, &s, 0, 8, &out);
    try std.testing.expectEqualStrings("+- ○ -+-----+", out.items[0]);
    try std.testing.expectEqualStrings("|     |     |", out.items[1]);
    try std.testing.expectEqualStrings("|     +-----+", out.items[3]);
    try std.testing.expectEqualStrings("+-----+-----+", out.items[7]);
    // The focused frame keeps its colour.
    try std.testing.expectEqual(Style{ .fg = .{ .index = 11 } }, s.get(0, 3).?.style);
}

test "a light focus keeps the signal colour" {
    try expectTop(12, .{ .title = "zsh", .mark = mark_idle, .look = .focus }, .{ .heavy = false }, "┌─ ○ zsh ──┐");
}

test "title styles: the name bold, the signal when focused, the detail dim" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 40, 4);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{
            .rect = .{ .x = 1, .y = 1, .width = 38, .height = 2 },
            .title = "claude",
            .detail = "grp",
            .tag = "B4 · 14m",
            .mark = mark_info,
            .look = .focus,
        },
    };
    try draw(&s, .{ .lines = &lines, .styles = testStyles() });
    try std.testing.expectEqual(Style{ .fg = .{ .index = 4 } }, s.get(3, 0).?.style);
    try std.testing.expectEqual(testStyles().title_focus, s.get(5, 0).?.style);
    try std.testing.expect(s.get(15, 0).?.style.dim);
    try std.testing.expectEqual(Style{ .fg = .{ .index = 11 } }, s.get(25, 0).?.style);
    try std.testing.expect(s.get(30, 0).?.style.dim);
}

test "a one-column pane shows only its mark" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 5, 3);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{
            .rect = .{ .x = 1, .y = 1, .width = 1, .height = 1 },
            .title = "zsh",
            .mark = .{ .glyph = "▲", .style = .{} },
        },
    };
    try draw(&s, .{ .lines = &lines, .styles = testStyles() });
    try std.testing.expectEqualStrings("▲", s.get(1, 0).?.text);
    try std.testing.expectEqualStrings("┌", s.get(0, 0).?.text);
    try std.testing.expectEqualStrings("┐", s.get(2, 0).?.text);
}

fn rowsOf(a: std.mem.Allocator, s: *Surface, from: u16, to: u16, out: *std.ArrayList([]u8)) !void {
    for (from..to) |y| try out.append(a, try term.widgets.testing.rowText(a, s, @intCast(y)));
}

test "clean drops only the bad bytes and the invisible characters" {
    const t = std.testing;
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("ab", clean(&buf, "a\xe9b"));
    try t.expectEqualStrings("ab", clean(&buf, "a\xffb"));
    try t.expectEqualStrings("ab", clean(&buf, "ab\xe2\x82"));
    try t.expectEqualStrings(
        "ab",
        clean(&buf, "a\u{200b}\u{2028}\u{2029}\u{2060}\u{2064}\u{feff}\u{fff9}\u{e0041}b"),
    );
    try t.expectEqualStrings("ab", clean(&buf, "a\u{202e}\u{2066}\u{61c}b"));
    try t.expectEqualStrings(
        "ab",
        clean(
            &buf,
            "a\u{206a}\u{206f}\u{ad}\u{34f}\u{180e}\u{115f}\u{1160}\u{3164}\u{e0100}\u{e01ef}b",
        ),
    );
    // ZWNJ and ZWJ stay, for Persian, Indic scripts and emoji sequences.
    try t.expectEqualStrings("a\u{200c}b\u{200d}c", clean(&buf, "a\u{200c}b\u{200d}c"));
    try t.expectEqualStrings("é€λ", clean(&buf, "é€λ"));
}
