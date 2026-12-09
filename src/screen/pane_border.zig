//! Pane borders: hairlines in tmux's `pane-border-status top` model. A
//! pane's top border is the line above it, which is the separator between
//! it and the pane above, or the workspace's title row for a top-row pane. It
//! holds the pane's title and a dim detail on the left, and an app-set note
//! on the right. Vertical separators are one cell and carry no title.
//! Free of App state so it can be tested on a bare surface.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const geometry = @import("layout.zig");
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
    /// The pane's rectangle; its title line is the row above.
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
    lines: []const Line,
    separators: []const geometry.Separator = &.{},
    /// The workspace's title row (a full-width rectangle of height 1), null for
    /// a lone pane.
    title_row: ?Rect = null,
    styles: Styles,
    support: Support = .{},
    /// Resize mode: the line under a focused pane is the focus look too, so
    /// every separator of the focused pane is in the signal.
    focus_edges: bool = false,
};

fn isV(in: Input, x: i32, y: i32) bool {
    for (in.separators) |s| if (s.vertical and s.rect.contains(x, y)) return true;
    return false;
}

fn isH(in: Input, x: i32, y: i32) bool {
    if (in.title_row) |t| if (t.contains(x, y)) return true;
    for (in.separators) |s| if (!s.vertical and s.rect.contains(x, y)) return true;
    return false;
}

fn lookAt(in: Input, x: i32, y: i32) Look {
    for (in.lines) |l| if (l.rect.contains(x, y)) return l.look;
    return .rule;
}

fn maxLook(a: Look, b: Look) Look {
    return if (@backingInt(a) >= @backingInt(b)) a else b;
}

/// A border cell belongs to the pane it is the title line of; a vertical
/// cell is shared by the panes on either side.
fn cellLook(in: Input, x: i32, y: i32) Look {
    if (isV(in, x, y)) return maxLook(lookAt(in, x - 1, y), lookAt(in, x + 1, y));
    if (isV(in, x, y + 1)) return maxLook(lookAt(in, x - 1, y + 1), lookAt(in, x + 1, y + 1));
    if (in.focus_edges and lookAt(in, x, y - 1) == .focus) return .focus;
    return lookAt(in, x, y + 1);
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

fn lineCell(in: Input, surface: *Surface, x: i32, y: i32, vertical: bool) !void {
    const look = cellLook(in, x, y);
    var mask: u4 = 0;
    if (vertical) {
        if (isV(in, x, y - 1) or isH(in, x, y - 1)) mask |= 1;
        if (isV(in, x, y + 1) or isH(in, x, y + 1)) mask |= 2;
        // A vertical cell with no vertical neighbours is still a vertical line.
        if (mask == 0) mask = 3;
    } else {
        if (isV(in, x, y - 1)) mask |= 1;
        if (isV(in, x, y + 1)) mask |= 2;
        if (isH(in, x - 1, y)) mask |= 4;
        if (isH(in, x + 1, y)) mask |= 8;
        if (mask & 12 == 0) mask |= 12;
    }

    if (vertical) {
        if (isH(in, x - 1, y)) mask |= 4;
        if (isH(in, x + 1, y)) mask |= 8;
    }

    // A junction takes the strongest look of the panes it touches, and a
    // cell has one colour: an arm toward a weaker line would carry that look
    // half a cell into it. Drop such an arm: `┳` becomes `┓`.
    if (mask & 3 != 0 and mask & 12 != 0) {
        const Arm = struct { bit: u4, dx: i32, dy: i32 };
        const arms = [_]Arm{
            .{ .bit = 1, .dx = 0, .dy = -1 },
            .{ .bit = 2, .dx = 0, .dy = 1 },
            .{ .bit = 4, .dx = -1, .dy = 0 },
            .{ .bit = 8, .dx = 1, .dy = 0 },
        };
        for (arms) |a| {
            const nx = x + a.dx;
            const ny = y + a.dy;
            if (mask & a.bit == 0 or !(isV(in, nx, ny) or isH(in, nx, ny))) continue;
            if (@backingInt(cellLook(in, nx, ny)) < @backingInt(look)) mask &= ~a.bit;
        }
    }

    // Hairlines; the focused pane's are heavy too, a cue that needs no colour.
    const set = if (look == .focus and in.support.heavy) &heavy else &light;
    try surface.put(@intCast(x), @intCast(y), .{ .text = set[mask], .style = styleOf(in, look) });
}

/// Draws separators, junctions, the title row and every title line. Panes
/// are drawn by the caller.
pub fn draw(surface: *Surface, in: Input) !void {
    if (in.title_row) |t| for (0..t.width) |dx| try lineCell(
        in,
        surface,
        t.x + @as(i32, @intCast(dx)),
        t.y,
        false,
    );
    for (in.separators) |s| {
        const r = s.rect;
        for (0..r.height) |dy| for (0..r.width) |dx| try lineCell(
            in,
            surface,
            r.x + @as(i32, @intCast(dx)),
            r.y + @as(i32, @intCast(dy)),
            s.vertical,
        );
        // Where the line above or below a vertical separator is a horizontal
        // line, the cell there is a junction.
        if (s.vertical and r.width > 0 and r.height > 0) {
            for ([_]i32{ @as(i32, r.y) - 1, @as(i32, r.y) + r.height }) |y| {
                if (isH(in, r.x, y) and !isV(in, r.x, y)) try lineCell(in, surface, r.x, y, false);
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

test "two panes: titles on the title row, one separator, junction on top" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 21, 5);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{
            .rect = .{ .x = 0, .y = 1, .width = 10, .height = 4 },
            .title = "zsh",
            .look = .focus,
            .mark = .{ .glyph = "●", .style = .{} },
        },
        .{ .rect = .{ .x = 11, .y = 1, .width = 10, .height = 4 }, .title = "vim", .look = .rule },
    };

    const seps = [_]geometry.Separator{
        .{ .rect = .{ .x = 10, .y = 1, .width = 1, .height = 4 }, .vertical = true },
    };

    try draw(
        &s,
        .{
            .lines = &lines,
            .separators = &seps,
            .title_row = .{ .x = 0, .y = 0, .width = 21, .height = 1 },
            .styles = testStyles(),
        },
    );

    const top = try term.widgets.testing.rowText(a, &s, 0);
    defer a.free(top);
    // The junction has no arm into p1's weaker line.
    try std.testing.expectEqualStrings("━ zsh ● ━━┓─ vim ────", top);
    const mid = try term.widgets.testing.rowText(a, &s, 2);
    defer a.free(mid);
    try std.testing.expectEqualStrings("          ┃", mid);
    // The focused pane's separator is heavy and in the signal.
    try std.testing.expectEqual(Style{ .fg = .{ .index = 11 } }, s.get(10, 2).?.style);
}

test "a nested split: junctions on the separators between panes" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 21, 8);
    defer s.deinit(&sink.writer);
    // p0 left; p1 top right; p2 bottom right (title on the horizontal separator).
    const lines = [_]Line{
        .{ .rect = .{ .x = 0, .y = 1, .width = 10, .height = 7 }, .title = "zsh" },
        .{ .rect = .{ .x = 11, .y = 1, .width = 10, .height = 3 }, .title = "vim" },
        .{
            .rect = .{ .x = 11, .y = 5, .width = 10, .height = 3 },
            .title = "git",
            .look = .urgent,
        },
    };

    const seps = [_]geometry.Separator{
        .{ .rect = .{ .x = 10, .y = 1, .width = 1, .height = 7 }, .vertical = true },
        .{ .rect = .{ .x = 11, .y = 4, .width = 10, .height = 1 }, .vertical = false },
    };

    try draw(
        &s,
        .{
            .lines = &lines,
            .separators = &seps,
            .title_row = .{ .x = 0, .y = 0, .width = 21, .height = 1 },
            .styles = testStyles(),
            .support = .{ .heavy = false },
        },
    );

    const top = try term.widgets.testing.rowText(a, &s, 0);
    defer a.free(top);
    try std.testing.expectEqualStrings("─ zsh ────┬─ vim ────", top);
    const sep = try term.widgets.testing.rowText(a, &s, 4);
    defer a.free(sep);
    try std.testing.expectEqualStrings("          ├─ git ────", sep);
    // The urgent pane's title line is in warn.
    try std.testing.expectEqual(Style{ .fg = .{ .index = 3 } }, s.get(17, 4).?.style);
}

test "a focused junction has no arm into a weaker line" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 21, 8);
    defer s.deinit(&sink.writer);
    // p0 left, focused; p1 top right; p2 bottom right.
    var lines = [_]Line{
        .{ .rect = .{ .x = 0, .y = 1, .width = 10, .height = 7 }, .title = "zsh", .look = .focus },
        .{ .rect = .{ .x = 11, .y = 1, .width = 10, .height = 3 }, .title = "vim" },
        .{ .rect = .{ .x = 11, .y = 5, .width = 10, .height = 3 }, .title = "git" },
    };
    const seps = [_]geometry.Separator{
        .{ .rect = .{ .x = 10, .y = 1, .width = 1, .height = 7 }, .vertical = true },
        .{ .rect = .{ .x = 11, .y = 4, .width = 10, .height = 1 }, .vertical = false },
    };
    try draw(
        &s,
        .{
            .lines = &lines,
            .separators = &seps,
            .title_row = .{ .x = 0, .y = 0, .width = 21, .height = 1 },
            .styles = testStyles(),
        },
    );
    try std.testing.expectEqualStrings("┓", s.get(10, 0).?.text);
    // The vertical stays whole where p2's line meets it.
    try std.testing.expectEqualStrings("┃", s.get(10, 4).?.text);

    // Focus on the right: the junction turns the other way.
    lines[0].look = .rule;
    lines[1].look = .focus;
    try draw(
        &s,
        .{
            .lines = &lines,
            .separators = &seps,
            .title_row = .{ .x = 0, .y = 0, .width = 21, .height = 1 },
            .styles = testStyles(),
        },
    );
    try std.testing.expectEqualStrings("┏", s.get(10, 0).?.text);
    try std.testing.expectEqual(Style{ .fg = .{ .index = 11 } }, s.get(10, 0).?.style);
    // Equal looks keep the full junction.
    lines[1].look = .rule;
    try draw(
        &s,
        .{
            .lines = &lines,
            .separators = &seps,
            .title_row = .{ .x = 0, .y = 0, .width = 21, .height = 1 },
            .styles = testStyles(),
        },
    );
    try std.testing.expectEqualStrings("┬", s.get(10, 0).?.text);
    try std.testing.expectEqualStrings("├", s.get(10, 4).?.text);
}

test "the top border holds title, dim detail and the note at the right" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 40, 3);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{
            .rect = .{ .x = 0, .y = 1, .width = 40, .height = 2 },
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
            .title_row = .{ .x = 0, .y = 0, .width = 40, .height = 1 },
            .styles = testStyles(),
            .support = .{ .heavy = false },
        },
    );

    const top = try term.widgets.testing.rowText(a, &s, 0);
    defer a.free(top);
    try std.testing.expectEqualStrings("─ claude ~/src ────────────── B4 · 14m ─", top);
    // The title in the focused style, the detail dim, the line in the signal.
    try std.testing.expect(s.get(2, 0).?.style.bold);
    try std.testing.expect(s.get(9, 0).?.style.dim);
    try std.testing.expectEqual(Style{ .fg = .{ .index = 11 } }, s.get(20, 0).?.style);
}

test "a one-column pane shows only its mark" {
    const a = std.testing.allocator;
    var sink: std.Io.Writer.Allocating = .init(a);
    defer sink.deinit();
    var s = try Surface.init(a, 5, 3);
    defer s.deinit(&sink.writer);
    const lines = [_]Line{
        .{
            .rect = .{ .x = 0, .y = 1, .width = 1, .height = 2 },
            .title = "zsh",
            .mark = .{ .glyph = "▲", .style = .{} },
        },
    };
    try draw(
        &s,
        .{
            .lines = &lines,
            .title_row = .{ .x = 0, .y = 0, .width = 5, .height = 1 },
            .styles = testStyles(),
        },
    );
    try std.testing.expectEqualStrings("▲", s.get(0, 0).?.text);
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
