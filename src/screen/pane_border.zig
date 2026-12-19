//! Pane frames: every tiled pane is a box of line cells around its
//! rectangle, with its title and a dim detail on the left of the top border and
//! an app-set note on the right. Frames that share a line (no gap between
//! them) meet in junctions. Free of App state so it can be tested on a bare
//! surface.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const Surface = term.Surface;
const Style = term.Style;
const Rect = @import("../core/root.zig").geometry.Rect;

const Support = @import("../core/root.zig").glyphs.Support;

/// How a border is drawn, weakest first: the highest of the panes sharing a
/// cell wins (focused, else `urgent`, else `rule`).
pub const Look = enum { rule, urgent, focus };

pub const Mark = struct { glyph: []const u8, style: Style };

/// One pane's title line.
pub const Line = struct {
    /// The pane's rectangle, the inside of its frame; its title line is the row above.
    rect: Rect,
    title: []const u8 = "",
    /// Drawn dim after the title, e.g. the cwd.
    detail: []const u8 = "",
    /// At the right: the pane's `note` tag, else its `group` tag.
    tag: []const u8 = "",
    mark: ?Mark = null,
    look: Look = .rule,
    /// The tag as a filled label (resize mode's focused size, zoom).
    tag_style: ?Style = null,
};

pub const Styles = struct {
    rule: Style,
    urgent: Style,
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
    support: Support = .{},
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

fn maxLook(a: Look, b: Look) Look {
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
        .urgent => in.styles.urgent,
        .focus => in.styles.focus,
    };
}

/// One line cell of a frame. Its arms reach the neighbouring line cells, so
/// frames that share a line meet in junctions. A junction takes the strongest
/// look of the frames it touches, and a cell has one colour: an arm toward a
/// weaker line would carry that look half a cell into it, so it is dropped
/// (`┳` becomes `┓`).
fn lineCell(in: Input, surface: *Surface, x: i32, y: i32, look: Look) !void {
    const Arm = struct { bit: u4, dx: i32, dy: i32 };
    const arms = [_]Arm{
        .{ .bit = 1, .dx = 0, .dy = -1 },
        .{ .bit = 2, .dx = 0, .dy = 1 },
        .{ .bit = 4, .dx = -1, .dy = 0 },
        .{ .bit = 8, .dx = 1, .dy = 0 },
    };
    var mask: u4 = 0;
    for (arms) |a| {
        const near = lookAt(in, x + a.dx, y + a.dy) orelse continue;
        if (@backingInt(near) >= @backingInt(look)) mask |= a.bit;
    }

    // Hairlines; the focused pane's are heavy too, a cue that needs no colour.
    const set = if (look == .focus and in.support.heavy) &heavy else &light;
    try surface.put(@intCast(x), @intCast(y), .{ .text = set[mask], .style = styleOf(in, look) });
}

/// Draws every pane's frame and its title line, in the top border. Panes are
/// drawn by the caller, inside.
pub fn draw(surface: *Surface, in: Input) !void {
    for (in.lines) |l| {
        if (!drawn(l)) continue;
        const f = frameOf(l);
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

/// What of a title line fits in `width` cells, in this
/// drop order: the right part, then the detail, then the title (cut with
/// `…`, then dropped), then the leading line cell and its space. The mark
/// always stays. A line shows no pane ID.
pub const Fit = struct {
    lead: bool,
    title: usize,
    ellipsis: bool,
    detail: bool = false,
    tag: bool,
    mark: bool,
};

pub fn fit(width: usize, title_w: usize, detail_w: usize, tag_w: usize, has_mark: bool) Fit {
    var f: Fit = .{
        .lead = title_w > 0 or has_mark,
        .title = 0,
        .ellipsis = false,
        .tag = false,
        .mark = has_mark,
    };

    if (!f.lead) return f;
    const lead_w: usize = 2;
    // " ▲" after the title takes two cells, the mark alone one.
    const mark_w: usize = if (!has_mark) 0 else if (title_w > 0) 2 else 1;
    if (lead_w + title_w + mark_w <= width) {
        f.title = title_w;
        var left = lead_w + title_w + mark_w;
        // " detail ": a space before it and one after.
        if (detail_w > 0 and left + 1 + detail_w + 1 <= width) {
            f.detail = true;
            left += 1 + detail_w;
        }
        // " tag ─": a space, the tag, a space and a line cell.
        if (tag_w > 0 and left + 1 + tag_w + 2 <= width) f.tag = true;
        return f;
    }

    if (title_w > 0) {
        // Room for at least one character plus `…`, then " ▲".
        const after: usize = if (has_mark) 2 else 0;
        if (width >= lead_w + after + 2) {
            f.title = width - lead_w - after - 1;
            f.ellipsis = true;
            return f;
        }
    }

    if (lead_w + @as(usize, @intFromBool(has_mark)) <= width) return f;
    f.lead = false;
    return f;
}

fn title(surface: *Surface, in: Input, l: Line) !void {
    if (l.rect.width == 0 or l.rect.height == 0 or l.rect.y == 0) return;
    const y = l.rect.y - 1;
    const w: usize = l.rect.width;
    var tbuf: [256]u8 = undefined;
    const t = clean(&tbuf, l.title);
    var gbuf: [1024]u8 = undefined;
    const tag = clean(&gbuf, l.tag);
    var dbuf: [1024]u8 = undefined;
    const detail = clean(&dbuf, l.detail);
    const f = fit(
        w,
        text_width.width(t),
        text_width.width(detail),
        text_width.width(tag),
        l.mark != null,
    );
    const focus = l.look == .focus;
    const line = styleOf(in, l.look);
    var x: u16 = l.rect.x;
    const right = l.rect.x + l.rect.width;
    if (f.lead) {
        try surface.text(.{ .x = l.rect.x + 1, .y = y, .width = 1, .height = 1 }, " ", line);
        x +|= 2;
    }

    const start = x;
    if (f.title > 0 or f.ellipsis) {
        const shown = text_width.fitPrefix(t, f.title);
        const ts = if (focus) in.styles.title_focus else in.styles.title;
        try surface.text(.{ .x = x, .y = y, .width = right - x, .height = 1 }, shown, ts);
        x +|= @intCast(text_width.width(shown));
        if (f.ellipsis) {
            try surface.text(.{ .x = x, .y = y, .width = right - x, .height = 1 }, "…", ts);
            x +|= 1;
        }
    }

    if (l.mark) |m| if (x < right) {
        if (x > start) {
            try surface.text(.{ .x = x, .y = y, .width = right - x, .height = 1 }, " ", line);
            x +|= 1;
        }
        try surface.text(.{ .x = x, .y = y, .width = right - x, .height = 1 }, m.glyph, m.style);
        x +|= 1;
    };

    if (f.detail) {
        try surface.text(.{ .x = x, .y = y, .width = 1, .height = 1 }, " ", line);
        x +|= 1;
        try surface.text(
            .{ .x = x, .y = y, .width = right - x, .height = 1 },
            detail,
            in.styles.detail,
        );
        x +|= @intCast(text_width.width(detail));
    }

    // A drawn piece is followed by one space in the line's style.
    if (x > start and x < right) {
        try surface.text(.{ .x = x, .y = y, .width = right - x, .height = 1 }, " ", line);
        x +|= 1;
    }

    if (f.tag) {
        const tw: u16 = @intCast(text_width.width(tag));
        // The tag sits at the right with one line cell after it.
        const at = right - 1 - 1 - tw;
        if (at > x) {
            try surface.text(.{ .x = at - 1, .y = y, .width = 1, .height = 1 }, " ", line);
            try surface.text(
                .{ .x = at, .y = y, .width = tw, .height = 1 },
                tag,
                l.tag_style orelse in.styles.tag,
            );
            try surface.text(.{ .x = at + tw, .y = y, .width = 1, .height = 1 }, " ", line);
        }
    }
}

/// Resize mode's tag: the pane's size, `cols×rows`, padded when it is a
/// filled label.
pub fn sizeTag(buf: []u8, cols: u16, rows: u16, filled: bool) []const u8 {
    const pad = if (filled) " " else "";
    return std.fmt.bufPrint(buf, "{s}{d}×{d}{s}", .{ pad, cols, rows, pad }) catch "";
}

/// A zoomed pane's tag, a filled label: ` zoomed · n more panes `.
pub fn zoomTag(buf: []u8, more: usize) []const u8 {
    if (more == 0) return " zoomed ";
    return std.fmt.bufPrint(
        buf,
        " zoomed · {d} more pane{s} ",
        .{ more, if (more == 1) "" else "s" },
    ) catch " zoomed ";
}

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
    try std.testing.expectEqualStrings(" zoomed · 2 more panes ", zoomTag(&buf, 2));
    try std.testing.expectEqualStrings(" zoomed · 1 more pane ", zoomTag(&buf, 1));
    try std.testing.expectEqualStrings(" zoomed ", zoomTag(&buf, 0));
}

fn testStyles() Styles {
    return .{
        .rule = .{ .fg = .{ .index = 8 } },
        .urgent = .{ .fg = .{ .index = 3 } },
        .focus = .{ .fg = .{ .index = 11 } },
        .title = .{},
        .title_focus = .{ .bold = true },
        .detail = .{ .dim = true },
        .tag = .{},
    };
}

test "fit drops the right part, the detail, the title, then the lead cell; the mark stays" {
    const t = std.testing;
    // Everything: "─ codex ▲ ~/src " + " git ─"
    var f = fit(40, 5, 5, 3, true);
    try t.expect(f.lead and f.tag and f.detail and f.title == 5 and !f.ellipsis);
    // No room for the tag; the detail stays.
    f = fit(17, 5, 5, 3, true);
    try t.expect(f.lead and !f.tag and f.detail and f.title == 5);
    // No room for the detail either.
    f = fit(11, 5, 5, 3, true);
    try t.expect(f.lead and !f.tag and !f.detail and f.title == 5);
    // The title is cut with an ellipsis.
    f = fit(8, 9, 0, 0, true);
    try t.expect(f.lead and f.ellipsis and f.title == 3);
    // The title is dropped.
    f = fit(5, 9, 0, 0, true);
    try t.expect(f.lead and f.title == 0 and !f.ellipsis);
    // The lead cell is dropped; the mark stays.
    f = fit(2, 9, 0, 0, true);
    try t.expect(!f.lead and f.title == 0 and f.mark);
    f = fit(1, 3, 0, 0, true);
    try t.expect(!f.lead and f.mark);
    // Nothing to show: no lead either.
    f = fit(10, 0, 0, 0, false);
    try t.expect(!f.lead);
}

fn rowsOf(a: std.mem.Allocator, s: *Surface, from: u16, to: u16, out: *std.ArrayList([]u8)) !void {
    for (from..to) |y| try out.append(a, try term.widgets.testing.rowText(a, s, @intCast(y)));
}

test "two framed panes with a gap between them" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 22, 5);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{ .rect = .{ .x = 1, .y = 1, .width = 8, .height = 3 }, .title = "zsh", .look = .focus },
        .{ .rect = .{ .x = 13, .y = 1, .width = 8, .height = 3 }, .title = "vim" },
    };

    try draw(&s, .{ .lines = &lines, .styles = testStyles(), .support = .{ .heavy = false } });
    var out: std.ArrayList([]u8) = .empty;
    defer {
        for (out.items) |r| a.free(r);
        out.deinit(a);
    }

    try rowsOf(a, &s, 0, 5, &out);
    try std.testing.expectEqualStrings("┌─ zsh ──┐  ┌─ vim ──┐", out.items[0]);
    try std.testing.expectEqualStrings("│        │  │        │", out.items[1]);
    try std.testing.expectEqualStrings("└────────┘  └────────┘", out.items[4]);
    // The focused frame is in the signal, the other in the rule colour.
    try std.testing.expectEqual(Style{ .fg = .{ .index = 11 } }, s.get(0, 2).?.style);
    try std.testing.expectEqual(Style{ .fg = .{ .index = 8 } }, s.get(12, 2).?.style);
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

    try draw(&s, .{ .lines = &lines, .styles = testStyles(), .support = .{ .heavy = false } });
    try std.testing.expectEqualStrings("┬", s.get(6, 0).?.text);
    try std.testing.expectEqualStrings("├", s.get(6, 3).?.text);
    try std.testing.expectEqualStrings("┤", s.get(12, 3).?.text);
    try std.testing.expectEqualStrings("┴", s.get(6, 7).?.text);
}

test "a junction has no arm into a weaker line" {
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
    try std.testing.expectEqualStrings("┓", s.get(6, 0).?.text);
    // The vertical stays whole where p2's top line meets it.
    try std.testing.expectEqualStrings("┃", s.get(6, 3).?.text);
    // Equal looks keep the full junction.
    lines[0].look = .rule;
    try draw(&s, .{ .lines = &lines, .styles = testStyles() });
    try std.testing.expectEqualStrings("┬", s.get(6, 0).?.text);
    try std.testing.expectEqualStrings("├", s.get(6, 3).?.text);
}

test "the top border holds title, dim detail and the note at the right" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 40, 4);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{
            .rect = .{ .x = 1, .y = 1, .width = 38, .height = 2 },
            .title = "claude",
            .detail = "~/src",
            .tag = "B4 · 14m",
            .look = .focus,
        },
    };

    try draw(
        &s,
        .{
            .lines = &lines,
            .styles = testStyles(),
            .support = .{ .heavy = false },
        },
    );

    const top = try term.widgets.testing.rowText(a, &s, 0);
    defer a.free(top);
    try std.testing.expectEqualStrings("┌─ claude ~/src ──────────── B4 · 14m ─┐", top);
    // The title in the focused style, the detail dim, the line in the signal.
    try std.testing.expect(s.get(3, 0).?.style.bold);
    try std.testing.expect(s.get(10, 0).?.style.dim);
    try std.testing.expectEqual(Style{ .fg = .{ .index = 11 } }, s.get(21, 0).?.style);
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
