//! Tiles without frames, for a screen with the gaps off: panes lie edge to
//! edge, parted by one-cell separators, with one title row above them. A
//! pane's title is on the line above it, which is the title row or the
//! separator between it and the pane above. Nothing is drawn at the outer
//! left, right and bottom edges. Frames, and the text of a title line, are
//! `pane_border.zig`'s. Free of App state so it can be tested on a bare surface.

const std = @import("std");
const term = @import("venom-term");
const edges = @import("pane_border.zig");
const geometry = @import("layout.zig");
const Surface = term.Surface;
const Rect = @import("../core/root.zig").geometry.Rect;
const Look = edges.Look;

pub const Input = struct {
    /// The panes' titles and looks, and how lines are drawn; `thin` does not
    /// apply, since the separators meet in junctions.
    base: edges.Input,
    /// One cell wide each.
    separators: []const geometry.Separator = &.{},
    /// The row above the tiles, height 1.
    title_row: Rect,
    /// Resize mode: the line under the focused pane has its look too, so
    /// every separator of that pane is in the signal.
    focus_edges: bool = false,
};

fn isVertical(in: Input, x: i32, y: i32) bool {
    for (in.separators) |s| if (s.vertical and s.rect.contains(x, y)) return true;
    return false;
}

fn isHorizontal(in: Input, x: i32, y: i32) bool {
    if (in.title_row.contains(x, y)) return true;
    for (in.separators) |s| if (!s.vertical and s.rect.contains(x, y)) return true;
    return false;
}

fn isLine(in: Input, x: i32, y: i32) bool {
    return isVertical(in, x, y) or isHorizontal(in, x, y);
}

fn paneLook(in: Input, x: i32, y: i32) Look {
    for (in.base.lines) |l| if (l.rect.contains(x, y)) return l.look;
    return .rule;
}

/// A horizontal cell belongs to the pane it is the title line of; a vertical
/// one is shared by the panes on either side.
fn cellLook(in: Input, x: i32, y: i32) Look {
    for ([_]i32{ y, y + 1 }) |row| if (isVertical(in, x, row))
        return edges.maxLook(paneLook(in, x - 1, row), paneLook(in, x + 1, row));
    if (in.focus_edges and paneLook(in, x, y - 1) == .focus) return .focus;
    return paneLook(in, x, y + 1);
}

const vertical_arms: u4 = 1 | 2;
const horizontal_arms: u4 = 4 | 8;

fn lineCell(in: Input, surface: *Surface, x: i32, y: i32) !void {
    const look = cellLook(in, x, y);
    const vertical = isVertical(in, x, y);
    var mask: u4 = 0;
    for (edges.arms) |arm| {
        const nx = x + arm.dx;
        const ny = y + arm.dy;
        // Two title lines side by side are parted by a separator, so an arm
        // up or down from a horizontal cell only ever meets a vertical one.
        const along = arm.bit & vertical_arms != 0;
        const meets = if (along and !vertical) isVertical(in, nx, ny) else if (along)
            isLine(in, nx, ny)
        else
            isHorizontal(in, nx, ny);
        if (meets) mask |= arm.bit;
    }
    // A line one cell long is still a line.
    const own = if (vertical) vertical_arms else horizontal_arms;
    if (mask & own == 0) mask |= own;

    // A junction takes the strongest look of the panes it touches, and a cell
    // has one colour: an arm toward a weaker line would carry that look half
    // a cell into it. Drop such an arm: `┳` becomes `┓`.
    if (mask & vertical_arms != 0 and mask & horizontal_arms != 0) for (edges.arms) |arm| {
        const nx = x + arm.dx;
        const ny = y + arm.dy;
        if (mask & arm.bit == 0 or !isLine(in, nx, ny)) continue;
        if (@backingInt(cellLook(in, nx, ny)) < @backingInt(look)) mask &= ~arm.bit;
    };
    try edges.putLine(in.base, surface, x, y, mask, look);
}

fn lineCells(in: Input, surface: *Surface, r: Rect) !void {
    for (0..r.height) |dy| for (0..r.width) |dx|
        try lineCell(in, surface, @intCast(r.x + dx), @intCast(r.y + dy));
}

/// Draws the title row, the separators with their junctions, and every title
/// line. Panes are drawn by the caller.
pub fn draw(surface: *Surface, in: Input) !void {
    try lineCells(in, surface, in.title_row);
    for (in.separators) |s| try lineCells(in, surface, s.rect);
    for (in.base.lines) |l| try edges.title(surface, in.base, l);
}

const testing = std.testing;

fn testStyles() edges.Styles {
    return .{
        .rule = .{ .fg = .{ .index = 8 } },
        .needs = .{ .fg = .{ .index = 3 } },
        .focus = .{ .fg = .{ .index = 11 } },
        .title = .{},
        .title_focus = .{ .fg = .{ .index = 11 } },
        .detail = .{},
        .tag = .{},
    };
}

test "hairlines of p0 | (p1 / p2): titles, junctions and the look of each line" {
    const a = testing.allocator;
    const idle: edges.Mark = .{ .glyph = "○", .style = .{} };
    const rects = [3]Rect{
        .{ .x = 0, .y = 1, .width = 10, .height = 7 },
        .{ .x = 11, .y = 1, .width = 10, .height = 3 },
        .{ .x = 11, .y = 5, .width = 10, .height = 3 },
    };
    const names = [3][]const u8{ "zsh", "vim", "git" };
    const seps = [_]geometry.Separator{
        .{ .rect = .{ .x = 10, .y = 1, .width = 1, .height = 7 }, .vertical = true, .split = 0 },
        .{ .rect = .{ .x = 11, .y = 4, .width = 10, .height = 1 }, .vertical = false, .split = 2 },
    };
    const Case = struct {
        looks: [3]Look = @splat(.rule),
        focus_edges: bool = false,
        ascii: bool = false,
        /// The title row, a row inside the panes, and the row of p2's title.
        want: [3][]const u8,
    };
    for ([_]Case{
        .{ .want = .{ "─ ○ zsh ──┬─ ○ vim ──", "          │", "          ├─ ○ git ──" } },
        // A focused pane's junction has no arm into a weaker line.
        .{
            .looks = .{ .focus, .rule, .rule },
            .want = .{ "━ ○ zsh ━━┓─ ○ vim ──", "          ┃", "          ┃─ ○ git ──" },
        },
        .{
            .looks = .{ .rule, .focus, .rule },
            .want = .{ "─ ○ zsh ──┏━ ○ vim ━━", "          ┃", "          ├─ ○ git ──" },
        },
        // In resize mode the line under the focused pane is its too.
        .{
            .looks = .{ .rule, .focus, .rule },
            .focus_edges = true,
            .want = .{ "─ ○ zsh ──┏━ ○ vim ━━", "          ┃", "          ├━ ○ git ━━" },
        },
        .{
            .ascii = true,
            .want = .{ "- ○ zsh --+- ○ vim --", "          |", "          +- ○ git --" },
        },
    }) |case| {
        var sink: std.Io.Writer.Allocating = .init(a);
        defer sink.deinit();
        var s = try Surface.init(a, 21, 8);
        defer s.deinit(&sink.writer);
        var lines: [3]edges.Line = undefined;
        for (&lines, rects, names, case.looks) |*l, r, name, look|
            l.* = .{ .rect = r, .title = name, .mark = idle, .look = look };
        // p2's title is drawn in its own look, whatever the line's.
        try draw(&s, .{
            .base = .{ .lines = &lines, .styles = testStyles(), .ascii = case.ascii },
            .separators = &seps,
            .title_row = .{ .width = 21, .height = 1 },
            .focus_edges = case.focus_edges,
        });
        for ([_]u16{ 0, 2, 4 }, case.want) |y, want| {
            const got = try term.widgets.testing.rowText(a, &s, y);
            defer a.free(got);
            try testing.expectEqualStrings(want, got);
        }
        // Nothing at the outer edges: the last row is panes and the separator.
        for (0..21) |x| if (x != 10) {
            const text = s.get(@intCast(x), 7).?.text;
            try testing.expect(std.mem.trim(u8, text, " ").len == 0);
        };
    }
}
