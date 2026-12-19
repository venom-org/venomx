//! Placing floats from this screen: `toggle-pane-float`, the resize keys
//! on a focused float, and moving or resizing one with the mouse. What this
//! screen shows is pinned on its `Overlay` until the daemon's `pane.placed`
//! for every `pane.place` it sent lands. `App` keeps one `float_drag`.

const std = @import("std");
const term = @import("venom-term");
const app_mod = @import("app.zig");
const geometry = @import("layout.zig");
const keys = @import("../core/root.zig").keys;
const float_geometry = @import("../core/root.zig").float_geometry;
const Rect = @import("../core/root.zig").geometry.Rect;
const App = app_mod.App;
const Overlay = app_mod.Overlay;
const Verb = keys.Verb;
const idLess = app_mod.idLess;

/// A float being moved or resized with the mouse. `edges` names the
/// borders that follow the pointer; none moves the whole float.
pub const FloatDrag = struct {
    pane: []u8,
    edges: Edges = .{},
    from_x: i16,
    from_y: i16,
    start: Rect,
    const Edges = struct { left: bool = false, right: bool = false, bottom: bool = false };

    fn moving(self: FloatDrag) bool {
        return !self.edges.left and !self.edges.right and !self.edges.bottom;
    }
};

/// `leader e`: float the focused tiled pane with `floats.default`,
/// or tile the focused float back. A float splits the largest tiled pane
/// of the workspace as this screen lays it out (ties: lowest ID), along its
/// longer side (cells are about twice as tall as wide); with no tile
/// left it becomes the workspace's only one. Focus stays on the pane.
pub fn togglePaneFloat(self: *App) !void {
    if (self.target != .session)
        return self.needSession("toggle-pane-float");
    const f = self.focus orelse return self.say("no pane to float", .{});
    const w = self.activeWorkspace() orelse return;
    if (self.overlay(f)) |o| {
        if (o.layer == .popup) return self.say("popups cannot be placed", .{});
        var l = try geometry.compute(self.a, w.nodes, self.tiledArea(), self.liveGaps());
        defer l.deinit(self.a);
        var best: ?geometry.Leaf = null;
        for (l.leaves.items) |leaf| {
            const area = @as(u32, leaf.rect.width) * leaf.rect.height;
            const better = if (best) |b| blk: {
                const best_area = @as(u32, b.rect.width) * b.rect.height;
                break :blk area > best_area or
                    (area == best_area and idLess(leaf.pane, b.pane));
            } else true;
            if (better) best = leaf;
        }
        const t = best orelse return self.request(
            Verb.toggle_pane_float.wire(),
            .{ .pane = f, .tile = struct {}{} },
        );
        const axis: []const u8 = if (@as(u32, t.rect.width) >= 2 * @as(u32, t.rect.height))
            "cols"
        else
            "rows";
        return self.request(
            Verb.toggle_pane_float.wire(),
            .{ .pane = f, .tile = .{ .target = t.pane, .axis = axis } },
        );
    }

    // A float this screen hides would vanish from under the human.
    if (self.overlays.floats_hidden) {
        self.overlays.floats_hidden = false;
        try self.reconcile();
    }

    try self.request(Verb.toggle_pane_float.wire(), .{ .pane = f, .float = struct {}{} });
}

/// The geometry this screen draws a float with: the daemon's, or the
/// pinned rectangle of a drag or resize key as cells from the top left
/// of the workspace area.
pub fn shownGeometry(self: *const App, o: *const Overlay) float_geometry.Geometry {
    var geo = o.geometry;
    const r = o.pinned orelse return geo;
    const area = self.paneArea();
    geo.width = .{ .cells = r.width };
    geo.height = .{ .cells = r.height };
    geo.anchor = .top_left;
    geo.x = @as(i32, r.x) - area.x;
    geo.y = @as(i32, r.y) - area.y;
    return geo;
}

/// Where float `o` stands for the daemon (`float_geometry.heldRect`).
fn heldRect(self: *const App, o: *const Overlay) Rect {
    return float_geometry.heldRect(o.pinned, self.overlayPlaced(o, null).outer, o.outer);
}

/// The fewest cells a float keeps on one axis: its `min_cols` or
/// `min_rows`, and room for a border with one cell inside.
fn floatMin(n: u16, border: float_geometry.Border) u16 {
    return @max(n, if (border != .none) @as(u16, 3) else 1);
}

/// A resize key on a focused float resizes the float, not a
/// divider: right and down grow it by one cell, left and up shrink it,
/// with its top-left corner fixed. It stays inside the workspace area
/// (growing at an edge pushes it back in) and keeps its minimum size.
pub fn resizeFloat(self: *App, o: *Overlay, v: Verb) !void {
    if (o.layer == .popup) return self.say("popups cannot be resized", .{});
    if (o.full)
        return self.say("the float fills the workspace; widen the terminal to resize it", .{});
    const area = self.paneArea();
    const was = heldRect(self, o);
    var r = was;
    const min_w = @min(floatMin(o.geometry.min_cols, o.geometry.border), r.width);
    const min_h = @min(floatMin(o.geometry.min_rows, o.geometry.border), r.height);
    switch (v) {
        .resize_right => r.width = @min(r.width +| 1, area.width),
        .resize_left => r.width = @max(r.width -| 1, min_w),
        .resize_down => r.height = @min(r.height +| 1, area.height),
        .resize_up => r.height = @max(r.height -| 1, min_h),
        else => unreachable,
    }
    r.x = @max(area.x, @min(r.x, area.x + area.width - r.width));
    r.y = @max(area.y, @min(r.y, area.y + area.height - r.height));
    if (std.meta.eql(r, was)) return;
    o.pinned = r;
    try self.place();
    self.dirty = true;
    try sendFloat(self, o.pane);
}

/// `pane.place` with the pinned geometry of float `id`, in cells, so
/// every screen draws it where this one does.
fn sendFloat(self: *App, id: []const u8) !void {
    const o = self.overlay(id) orelse return;
    const geo = shownGeometry(self, o);
    var wb: [8]u8 = undefined;
    var hb: [8]u8 = undefined;
    const w = geo.width.text(&wb);
    const h = geo.height.text(&hb);
    const border = @tagName(geo.border);
    const req = self.next_request;
    if (geo.title.len > 0) {
        try self.requestKeyed(
            "pane.place",
            .float_fix,
            .{
                .pane = o.pane,
                .float = .{
                    .width = w,
                    .height = h,
                    .anchor = "top_left",
                    .x = geo.x,
                    .y = geo.y,
                    .border = border,
                    .min_cols = geo.min_cols,
                    .min_rows = geo.min_rows,
                    .full_below = geo.full_below,
                    .title = geo.title,
                },
            },
        );
    } else {
        try self.requestKeyed(
            "pane.place",
            .float_fix,
            .{
                .pane = o.pane,
                .float = .{
                    .width = w,
                    .height = h,
                    .anchor = "top_left",
                    .x = geo.x,
                    .y = geo.y,
                    .border = border,
                    .min_cols = geo.min_cols,
                    .min_rows = geo.min_rows,
                    .full_below = geo.full_below,
                },
            },
        );
    }

    o.placing += 1;
    o.place_id = req;
}

pub fn dragging(self: *const App, id: []const u8) bool {
    const d = self.float_drag orelse return false;
    return std.mem.eql(u8, d.pane, id);
}

pub fn endFloatDrag(self: *App) void {
    if (self.float_drag) |d| self.a.free(d.pane);
    self.float_drag = null;
}

/// A left press that takes hold of the topmost float under the
/// pointer. Its top border (the title line) moves it; its left, right
/// and bottom borders and bottom corners resize it. After the leader a
/// press anywhere inside it moves it too (or resizes, on those borders).
/// Popups stay where they are. True when the press was taken.
pub fn floatGrab(self: *App, m: term.Input.Mouse) !bool {
    if (self.target != .session or
        m.action != .press or
        m.button != .left or
        m.x < 0 or
        m.y < 0) return false;

    const x: u16 = @intCast(m.x);
    const y: u16 = @intCast(m.y);
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const order = try self.overlayOrder(arena.allocator());
    var i = order.len;
    const o = while (i > 0) {
        i -= 1;
        if (order[i].outer.contains(x, y)) break order[i];
    } else return false;

    if (o.layer != .float or o.full) return false;
    const r = o.outer;
    var grip: FloatDrag.Edges = .{};
    var on_border = false;
    if (o.geometry.border != .none and r.width >= 3 and r.height >= 3) {
        const top = y == r.y;
        grip.left = x == r.x and !top;
        grip.right = x == r.x + r.width - 1 and !top;
        grip.bottom = y == r.y + r.height - 1;
        on_border = top or grip.left or grip.right or grip.bottom;
    }

    const leader = self.leaderPending();
    if (!on_border and !leader) return false;
    if (leader) self.endLeader();
    self.releaseMouse();
    endFloatDrag(self);
    const start = heldRect(self, o);
    self.float_drag = .{
        .pane = try self.a.dupe(u8, o.pane),
        .edges = grip,
        .from_x = m.x,
        .from_y = m.y,
        .start = start,
    };

    o.pinned = start;
    try self.setFocus(self.float_drag.?.pane);
    self.dirty = true;
    return true;
}

/// The held float follows the pointer, inside the workspace area and no
/// smaller than its minimum.
pub fn floatDragTo(self: *App, m: term.Input.Mouse) !void {
    const d = self.float_drag.?;
    const o = self.overlay(d.pane) orelse return endFloatDrag(self);
    const area = self.paneArea();
    const s = d.start;
    const dx: i32 = @as(i32, m.x) - d.from_x;
    const dy: i32 = @as(i32, m.y) - d.from_y;
    const ax0: i32 = area.x;
    const ay0: i32 = area.y;
    const ax1: i32 = @as(i32, area.x) + area.width;
    const ay1: i32 = @as(i32, area.y) + area.height;
    const min_w: i32 = @min(floatMin(o.geometry.min_cols, o.geometry.border), s.width);
    const min_h: i32 = @min(floatMin(o.geometry.min_rows, o.geometry.border), s.height);
    var x: i32 = s.x;
    var y: i32 = s.y;
    var w: i32 = s.width;
    var h: i32 = s.height;
    if (d.moving()) {
        x = std.math.clamp(x + dx, ax0, @max(ax0, ax1 - w));
        y = std.math.clamp(y + dy, ay0, @max(ay0, ay1 - h));
    } else {
        if (d.edges.right) w = std.math.clamp(w + dx, min_w, @max(min_w, ax1 - x));
        if (d.edges.left) {
            x = std.math.clamp(x + dx, @min(ax0, x), x + w - min_w);
            w = @as(i32, s.x) + s.width - x;
        }
        if (d.edges.bottom) h = std.math.clamp(h + dy, min_h, @max(min_h, ay1 - y));
    }

    const r: Rect = .{
        .x = @intCast(x),
        .y = @intCast(y),
        .width = @intCast(w),
        .height = @intCast(h),
    };

    if (o.pinned) |p| if (std.meta.eql(p, r)) return;
    o.pinned = r;
    try self.place();
    self.dirty = true;
}

/// The drag ends: a float that moved or changed size is placed there;
/// one that did not goes back to the daemon's geometry.
pub fn dropFloat(self: *App) !void {
    const d = self.float_drag orelse return;
    defer endFloatDrag(self);
    const o = self.overlay(d.pane) orelse return;
    const moved = if (o.pinned) |p| !std.meta.eql(p, d.start) else false;
    if (moved) return sendFloat(self, d.pane);
    if (o.placing == 0) o.pinned = null;
    try self.place();
    self.dirty = true;
}
