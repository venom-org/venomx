//! A toast: one open notification over the top right of the pane area, in
//! the kit's frame. The top border names the app and the pane in muted with
//! the age at the right; row 1 is the level glyph and the summary (bold);
//! row 2 the body, or the action buttons with the key that opens the
//! centre at the right. `layout` is pure, so the cut points are tested;
//! `draw` paints a layout; `hit` says what a click on it does. Toasts that
//! do not fit fold into one row (`drawFold`).

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const edges = @import("pane_border.zig");
const frame = @import("surface_frame.zig");
const Border = @import("../core/root.zig").float_geometry.Border;
const Surface = term.Surface;
const Style = term.Style;

/// A toast's width in cells, border included, before the pane area cuts it.
pub const width = 44;
/// Narrower than this, no toast is drawn.
pub const min_width = 16;
/// Toasts shown at once; the rest fold into one row.
pub const max_shown = 2;
pub const max_buttons = 4;
/// The height of the fold row's box.
pub const fold_height = 3;

/// What a toast shows, borrowed.
pub const Content = struct {
    app: []const u8,
    /// The title of the pane it is about; empty when none.
    where: []const u8 = "",
    summary: []const u8,
    body: []const u8 = "",
    labels: []const []const u8 = &.{},
    /// The age at the right of the top border (`now`, `5m`).
    age: []const u8 = "",
    /// The key that opens the centre, at the right of the buttons; may be
    /// empty.
    key: []const u8 = "",
};

pub const Button = struct {
    /// Columns from the toast's left edge.
    x: u16,
    width: u16,
    label: []const u8,
    /// `label` leaves text out: a `…` follows it.
    cut: bool,
};

/// The summary and the second row start here, after the glyph.
const text_x = 4;

/// Where everything goes in a toast of `width` columns. Text borrows from
/// the content and `head_buf`.
pub const Layout = struct {
    width: u16,
    /// 3 with the summary alone, 4 with a second row.
    height: u16,
    /// `app · where`, cut with `…` to leave the age room in the top border.
    head: []const u8,
    age: []const u8,
    summary: []const u8,
    summary_cut: bool,
    /// The first line of the body; empty when there are buttons.
    body: []const u8 = "",
    body_cut: bool = false,
    buttons: [max_buttons]Button = undefined,
    n_buttons: usize = 0,
    /// The centre key at the right of the buttons; empty when it does not
    /// fit or there are none.
    key: []const u8 = "",
};

/// The layout of `c` in a pane area `cols` wide, joining `app · where` in
/// `head_buf`; null when the area is too narrow for a toast.
pub fn layout(c: Content, cols: u16, head_buf: []u8) ?Layout {
    const w: u16 = @min(width, cols -| 2);
    if (w < min_width) return null;
    const room: usize = w - text_x - 2;
    // The title: `╭─ head ─ age ─╮` (see `surface_frame.fitTitle`).
    const age_w = text_width.width(c.age);
    const head_room: usize = if (age_w > 0) w -| (9 + age_w) else w - 5;
    const joined = if (c.where.len > 0)
        std.fmt.bufPrint(head_buf, "{s} · {s}", .{ c.app, c.where }) catch c.app
    else
        c.app;

    const head = if (text_width.width(joined) <= head_room) joined else blk: {
        const kept = text_width.fitPrefix(joined, head_room -| 1);
        // `kept` may live in `head_buf` already: move it, then add the `…`.
        std.mem.copyForwards(u8, head_buf[0..kept.len], kept);
        if (kept.len + "…".len > head_buf.len) break :blk head_buf[0..kept.len];
        @memcpy(head_buf[kept.len..][0.."…".len], "…");
        break :blk head_buf[0 .. kept.len + "…".len];
    };

    const summary_long = text_width.width(c.summary) > room;
    var out: Layout = .{
        .width = w,
        .height = 3,
        .head = head,
        .age = if (head_room >= 1) c.age else "",
        .summary = if (summary_long) text_width.fitPrefix(c.summary, room - 1) else c.summary,
        .summary_cut = summary_long,
    };

    if (c.labels.len > 0) {
        out.height = 4;
        const key_w = text_width.width(c.key);
        // The key needs room for at least one short button before it.
        const with_key = key_w > 0 and text_x + 6 + 2 + key_w <= w - 2;
        if (with_key) out.key = c.key;
        const end: usize = if (with_key) w - 2 - key_w - 2 else w - 2;
        var x: usize = text_x;
        for (c.labels[0..@min(c.labels.len, max_buttons)]) |label| {
            // `[ label ]`, two cells apart.
            const left = end -| x;
            if (left < 6) break;
            const long = text_width.width(label) + 4 > left;
            const shown = if (long) text_width.fitPrefix(label, left - 5) else label;
            const bw: u16 = @intCast(text_width.width(shown) + 4 + @intFromBool(long));
            out.buttons[out.n_buttons] = .{
                .x = @intCast(x),
                .width = bw,
                .label = shown,
                .cut = long,
            };
            out.n_buttons += 1;
            x += bw + 2;
        }
    } else if (c.body.len > 0) {
        out.height = 4;
        const nl = std.mem.indexOfScalar(u8, c.body, '\n');
        const first = c.body[0 .. nl orelse c.body.len];
        const long = text_width.width(first) > room or
            (nl != null and std.mem.trim(u8, c.body[nl.? + 1 ..], " \n").len > 0);
        out.body = if (long) text_width.fitPrefix(first, room - 1) else first;
        out.body_cut = long;
    }

    return out;
}

/// A toast's age: `now` under a minute, then `5m`, `3h`, `2d`.
pub fn age(buf: []u8, ms: i64) []const u8 {
    const sec = @max(@divFloor(ms, 1000), 0);
    if (sec < 60) return "now";
    if (sec < 3600) return std.fmt.bufPrint(buf, "{d}m", .{@divFloor(sec, 60)}) catch "";
    if (sec < 86400) return std.fmt.bufPrint(buf, "{d}h", .{@divFloor(sec, 3600)}) catch "";
    return std.fmt.bufPrint(buf, "{d}d", .{@divFloor(sec, 86400)}) catch "";
}

/// What a click on a toast does.
pub const Hit = union(enum) { open, act: usize };

/// The click at column `dx`, row `dy` of a toast laid out as `l`; null
/// outside it.
pub fn hit(l: *const Layout, dx: u16, dy: u16) ?Hit {
    if (dx >= l.width or dy >= l.height) return null;
    if (l.n_buttons > 0 and dy == 2) for (l.buttons[0..l.n_buttons], 0..) |b, i| {
        if (dx >= b.x and dx < b.x + b.width) return .{ .act = i };
    };
    return .open;
}

pub const Paint = struct {
    border: Border,
    /// The border: the rule colour, danger for a critical one.
    edge: Style,
    ground: Style,
    /// The level glyph and its colour.
    glyph: []const u8,
    glyph_style: Style,
    /// The summary (drawn bold).
    text: Style,
    /// The body.
    dim: Style,
    /// The head, the age and the key.
    muted: Style,
    /// The first button; the others are `dim`.
    button: Style,
};

/// Clears the box at `x`, `y` and paints `l` in it.
pub fn draw(surface: *Surface, l: *const Layout, x: u16, y: u16, p: Paint) !void {
    const w = l.width;
    try frame.draw(
        surface,
        .{ .x = x, .y = y, .width = w, .height = l.height },
        .{
            .border = p.border,
            .edge = p.edge,
            .name = p.muted,
            .right = p.muted,
            .ground = p.ground,
        },
        l.head,
        l.age,
    );

    try surface.text(.{ .x = x + 2, .y = y + 1, .width = 1, .height = 1 }, p.glyph, p.glyph_style);
    const room = w - text_x - 2;
    try line(surface, x + text_x, y + 1, room, l.summary, l.summary_cut, bold(p.text));
    if (l.height < 4) return;
    if (l.body.len > 0 or l.body_cut)
        try line(surface, x + text_x, y + 2, room, l.body, l.body_cut, p.dim);
    for (l.buttons[0..l.n_buttons], 0..) |b, i| {
        var buf: [96]u8 = undefined;
        const face = std.fmt.bufPrint(
            &buf,
            "[ {s}{s} ]",
            .{ b.label, if (b.cut) "…" else "" },
        ) catch continue;
        try surface.text(
            .{ .x = x + b.x, .y = y + 2, .width = b.width, .height = 1 },
            face,
            if (i == 0) bold(p.button) else p.dim,
        );
    }

    const kw: u16 = @intCast(text_width.width(l.key));
    if (kw > 0)
        try surface.text(
            .{ .x = x + w - 2 - kw, .y = y + 2, .width = kw, .height = 1 },
            l.key,
            p.muted,
        );
}

fn line(
    surface: *Surface,
    x: u16,
    y: u16,
    room: u16,
    text: []const u8,
    cut: bool,
    style: Style,
) !void {
    if (text.len > 0)
        try surface.text(.{ .x = x, .y = y, .width = room, .height = 1 }, text, style);
    if (cut)
        try surface.text(
            .{
                .x = x + @as(u16, @intCast(text_width.width(text))),
                .y = y,
                .width = 1,
                .height = 1,
            },
            "…",
            style,
        );
}

/// The fold row's text after `+n more`: the worst glyph with how many
/// of the folded ones have that level, then how to open them.
pub const Fold = struct {
    more: usize,
    glyph: []const u8,
    glyph_n: usize,
    /// The key that opens the centre; empty leaves out the hint.
    key: []const u8 = "",
};

/// Clears a box `w` wide at `x`, `y` and paints `+n more  ✕1 · alt+n
/// opens them` in it.
pub fn drawFold(surface: *Surface, x: u16, y: u16, w: u16, f: Fold, p: Paint) !void {
    try frame.draw(
        surface,
        .{ .x = x, .y = y, .width = w, .height = fold_height },
        .{
            .border = p.border,
            .edge = p.edge,
            .name = p.muted,
            .right = p.muted,
            .ground = p.ground,
        },
        "",
        "",
    );

    const end = x + w - 2;
    var cx = x + 2;
    var buf: [64]u8 = undefined;
    const parts = [_]struct { []const u8, Style }{
        .{ std.fmt.bufPrint(&buf, "+{d} more  ", .{f.more}) catch "", p.muted },
        .{ f.glyph, p.glyph_style },
        .{ std.fmt.bufPrint(buf[32..], "{d}", .{f.glyph_n}) catch "", p.glyph_style },
        .{ if (f.key.len > 0) " · " else "", p.muted },
        .{ f.key, p.muted },
        .{ if (f.key.len > 0) " opens them" else "", p.muted },
    };

    for (parts) |part| {
        if (part[0].len == 0 or cx >= end) continue;
        try surface.text(
            .{ .x = cx, .y = y + 1, .width = end - cx, .height = 1 },
            part[0],
            part[1],
        );
        cx +|= @intCast(text_width.width(part[0]));
    }
}

fn bold(s: Style) Style {
    var out = s;
    out.bold = true;
    return out;
}

const testing = std.testing;

fn expectButton(want: Button, got: Button) !void {
    try testing.expectEqual(want.x, got.x);
    try testing.expectEqual(want.width, got.width);
    try testing.expectEqualStrings(want.label, got.label);
    try testing.expectEqual(want.cut, got.cut);
}

test "a toast 44 columns wide: head and age, summary, buttons with the key" {
    var head: [128]u8 = undefined;
    const l = layout(.{
        .app = "deploy.sh",
        .where = "~/proj",
        .summary = "deploy to prod?",
        .body = "ignored while there are buttons",
        .labels = &.{ "Deploy", "Cancel" },
        .age = "now",
        .key = "alt+n",
    }, 120, &head).?;
    try testing.expectEqual(@as(u16, 44), l.width);
    try testing.expectEqual(@as(u16, 4), l.height);
    try testing.expectEqualStrings("deploy.sh · ~/proj", l.head);
    try testing.expectEqualStrings("now", l.age);
    try testing.expectEqualStrings("deploy to prod?", l.summary);
    try testing.expectEqualStrings("", l.body);
    try testing.expectEqualStrings("alt+n", l.key);
    try testing.expectEqual(@as(usize, 2), l.n_buttons);
    try expectButton(.{ .x = 4, .width = 10, .label = "Deploy", .cut = false }, l.buttons[0]);
    try expectButton(.{ .x = 16, .width = 10, .label = "Cancel", .cut = false }, l.buttons[1]);
    try testing.expectEqual(Hit{ .act = 1 }, hit(&l, 17, 2).?);
    try testing.expectEqual(Hit.open, hit(&l, 30, 2).?);
    try testing.expectEqual(Hit.open, hit(&l, 3, 1).?);
    try testing.expect(hit(&l, 44, 1) == null);
    try testing.expect(hit(&l, 1, 4) == null);
}

test "a toast keeps to two rows: the body's first line, cut to fit" {
    var head: [128]u8 = undefined;
    const l = layout(
        .{
            .app = "bash",
            .where = "~/proj",
            .summary = "tests failed",
            .body = "3 failures in render.zig\nand more",
        },
        120,
        &head,
    ).?;
    try testing.expectEqual(@as(u16, 4), l.height);
    try testing.expectEqualStrings("3 failures in render.zig", l.body);
    try testing.expect(l.body_cut);
    // The summary alone: three rows.
    try testing.expectEqual(
        @as(u16, 3),
        layout(.{ .app = "x", .summary = "y" }, 120, &head).?.height,
    );
}

test "a toast 20 columns wide: the head, summary and buttons are cut to fit" {
    var head: [128]u8 = undefined;
    // An area of 20 columns leaves a toast of 18: 12 cells of text.
    const l = layout(.{
        .app = "claude",
        .where = "a1 fix the parser",
        .summary = "needs your approval now",
        .labels = &.{ "Approve", "Deny" },
        .age = "now",
        .key = "alt+n",
    }, 20, &head).?;
    try testing.expectEqual(@as(u16, 18), l.width);
    // 18 - 9 - 3 = 6 cells for the head, its `…` included.
    try testing.expectEqualStrings("claud…", l.head);
    try testing.expectEqualStrings("needs your ", l.summary);
    try testing.expect(l.summary_cut);
    // No room for the key; `Approve` fits, `Deny` has no room left.
    try testing.expectEqualStrings("", l.key);
    try testing.expectEqual(@as(usize, 1), l.n_buttons);
    try expectButton(.{ .x = 4, .width = 11, .label = "Approve", .cut = false }, l.buttons[0]);
    try testing.expect(l.buttons[0].x + l.buttons[0].width <= l.width - 2);
    // Too narrow: no toast.
    try testing.expect(layout(.{ .app = "x", .summary = "y" }, 17, &head) == null);
}

test "an age reads now, then minutes, hours, days" {
    var buf: [16]u8 = undefined;
    try testing.expectEqualStrings("now", age(&buf, 59_000));
    try testing.expectEqualStrings("5m", age(&buf, 5 * 60_000));
    try testing.expectEqualStrings("3h", age(&buf, 3 * 3_600_000));
    try testing.expectEqualStrings("2d", age(&buf, 2 * 86_400_000));
}
