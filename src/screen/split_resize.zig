//! Resizing a split from this screen with the mouse: a press on the gap
//! between two tiles takes hold of that split's divider, and each motion of
//! the pointer is one `pane.resize` on a pane whose nearest split on the axis
//! is that split, for the cells that move the divider as far as the pointer
//! went on this screen, so the server and the other screens follow as they do
//! for the keys. Where the gap is 0 the two frames share one
//! line, and that line is the grip. The frame lines of a gap are not: they
//! belong to the tiles.

const std = @import("std");
const term = @import("venom-term");
const app_mod = @import("app.zig");
const geometry = @import("layout.zig");
const layout = @import("../core/root.zig").layout;
const keys = @import("../core/root.zig").keys;
const App = app_mod.App;

/// A drag on a gap: the split, and the pointer's last cell along its axis.
pub const Drag = struct { split: usize, axis: layout.Axis, last: i32 };

/// A pane whose nearest split on `axis` is `split`, so that a resize press on it moves that
/// split's divider; null when every pane of the split has a closer one (two splits of the same
/// axis side by side under it).
pub fn dividerPane(nodes: []const layout.Node, split: usize) ?[]const u8 {
    const n = nodes[split];
    const axis = n.axis orelse return null;
    return reach(nodes, n.first.?, axis) orelse reach(nodes, n.second.?, axis);
}

fn reach(nodes: []const layout.Node, index: usize, axis: layout.Axis) ?[]const u8 {
    const n = nodes[index];
    if (n.kind == .pane) return n.pane;
    if (n.axis.? == axis) return null;
    return reach(nodes, n.first.?, axis) orelse reach(nodes, n.second.?, axis);
}

/// The gap of `sep` (its cells between the two frames' lines) holds `x`, `y`.
fn onGap(sep: geometry.Separator, gaps: layout.Gaps, x: i32, y: i32) bool {
    if (!sep.rect.contains(x, y)) return false;
    const axis: layout.Axis = if (sep.vertical) .cols else .rows;
    // A shared line is its own grip; otherwise the two frame lines are the tiles'.
    if (gaps.separator(axis) == 1) return true;
    const from: i32 = if (sep.vertical) sep.rect.x else sep.rect.y;
    const at: i32 = if (sep.vertical) x else y;
    const len: i32 = if (sep.vertical) sep.rect.width else sep.rect.height;
    return at > from and at < from + len - 1;
}

/// A left press on a gap between tiled panes takes hold of its divider. True when the press
/// was taken.
pub fn grab(self: *App, m: term.Input.Mouse) !bool {
    if (self.target != .session or
        self.zoomed() != null or
        m.action != .press or
        m.button != .left or
        m.x < 0 or
        m.y < 0) return false;
    const w = self.activeWorkspace() orelse return false;
    // A float, popup or drawer over the gap takes the click.
    {
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const order = try self.overlayOrder(arena.allocator());
        for (order) |o| if (o.outer.contains(m.x, m.y)) return false;
    }
    var l = try geometry.compute(self.a, w.nodes, self.tiledArea(), self.liveGaps());
    defer l.deinit(self.a);
    for (l.separators.items) |sep| {
        if (!onGap(sep, self.liveGaps(), m.x, m.y)) continue;
        if (dividerPane(w.nodes, sep.split) == null) return false;
        self.split_drag = .{
            .split = sep.split,
            .axis = if (sep.vertical) .cols else .rows,
            .last = if (sep.vertical) m.x else m.y,
        };
        return true;
    }
    return false;
}

/// While held, a motion along the axis is one press of as many screen cells.
pub fn dragTo(self: *App, m: term.Input.Mouse) !void {
    var d = self.split_drag orelse return;
    const w = self.activeWorkspace() orelse return drop(self);
    if (d.split >= w.nodes.len or w.nodes[d.split].kind != .split) return drop(self);
    const pane = dividerPane(w.nodes, d.split) orelse return drop(self);
    const at: i32 = if (d.axis == .cols) m.x else m.y;
    const steps = at - d.last;
    const verb: keys.Verb = switch (d.axis) {
        .cols => if (steps > 0) .resize_right else .resize_left,
        .rows => if (steps > 0) .resize_down else .resize_up,
    };
    d.last = at;
    self.split_drag = d;
    if (steps != 0) try self.resizePress(pane, verb, @abs(steps));
}

/// The release.
pub fn drop(self: *App) void {
    self.split_drag = null;
}

test "dividerPane skips panes that have a nearer split on the axis" {
    const Node = layout.Node;
    // p0 | (p1 | p2): the outer split's divider is p0's.
    const nodes = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .split, .axis = .cols, .first = 3, .second = 4 },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p2" },
    };

    try std.testing.expectEqualStrings("p0", dividerPane(&nodes, 0).?);
    try std.testing.expectEqualStrings("p1", dividerPane(&nodes, 2).?);

    // (p0 | p1) | (p2 | p3): no pane has the outer split as its nearest.
    const four = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 4 },
        .{ .kind = .split, .axis = .cols, .first = 2, .second = 3 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .split, .axis = .cols, .first = 5, .second = 6 },
        .{ .kind = .pane, .pane = "p2" },
        .{ .kind = .pane, .pane = "p3" },
    };

    try std.testing.expect(dividerPane(&four, 0) == null);

    // A rows split inside the first child does not hide it.
    const mixed = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 4 },
        .{ .kind = .split, .axis = .rows, .first = 2, .second = 3 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p2" },
    };

    try std.testing.expectEqualStrings("p0", dividerPane(&mixed, 0).?);
}
