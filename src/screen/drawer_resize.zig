//! Resizing a session drawer from this screen: dragging its gutter cell,
//! and the resize keys on a focused drawer. The new width goes to the
//! server as `drawer.resize`, so every screen of the session follows, in
//! the unit the drawer already had: cells, or a percent of this screen's
//! width. The drawer's geometry itself is `App.drawerRect`'s.

const std = @import("std");
const term = @import("venom-term");
const app_mod = @import("app.zig");
const float_geometry = @import("../core/root.zig").float_geometry;
const keys = @import("../core/root.zig").keys;
const App = app_mod.App;
const Overlay = app_mod.Overlay;
const Size = float_geometry.Size;
const Slot = float_geometry.Slot;

/// A drag on a drawer's gutter: the drawer's side, and its width when
/// the drag began (the unit the result is sent in).
pub const Drag = struct { slot: Slot, start: Size };

/// `cols` columns as a width in `like`'s unit: cells, or the percent of
/// `total` columns nearest to it (1 to 100).
pub fn widthLike(like: Size, cols: u16, total: u16) Size {
    return switch (like) {
        .cells => .{ .cells = @max(cols, 1) },
        .percent => .{ .percent = percentOf(cols, total) },
    };
}

fn percentOf(cols: u16, total: u16) u8 {
    if (total == 0) return 1;
    const p = (@as(u32, cols) * 100 + total / 2) / total;
    return @intCast(std.math.clamp(p, 1, 100));
}

/// The width one resize step of `delta` columns from `cols` gives. A
/// percent moves by at least one, so a step on a wide screen is seen.
pub fn stepped(like: Size, cols: u16, delta: i32, total: u16) Size {
    const want: u16 = @intCast(std.math.clamp(@as(i32, cols) + delta, 1, std.math.maxInt(u16)));
    const out = widthLike(like, want, total);
    if (like != .percent or delta == 0 or out.percent != like.percent) return out;
    const bumped = @as(i32, like.percent) + std.math.sign(delta);
    return .{ .percent = @intCast(std.math.clamp(bumped, 1, 100)) };
}

test widthLike {
    const t = std.testing;
    try t.expectEqual(Size{ .cells = 42 }, widthLike(.{ .cells = 30 }, 42, 200));
    try t.expectEqual(Size{ .percent = 21 }, widthLike(.{ .percent = 30 }, 42, 200));
    try t.expectEqual(Size{ .percent = 1 }, widthLike(.{ .percent = 30 }, 0, 200));
    try t.expectEqual(Size{ .percent = 100 }, widthLike(.{ .percent = 30 }, 300, 200));
}

test stepped {
    const t = std.testing;
    // 200 columns: one cell is half a percent, so the step takes a whole one.
    try t.expectEqual(Size{ .percent = 31 }, stepped(.{ .percent = 30 }, 60, 1, 200));
    try t.expectEqual(Size{ .percent = 29 }, stepped(.{ .percent = 30 }, 60, -1, 200));
    // 80 columns: one cell is more than a percent.
    try t.expectEqual(Size{ .percent = 31 }, stepped(.{ .percent = 30 }, 24, 1, 80));
    try t.expectEqual(Size{ .cells = 23 }, stepped(.{ .cells = 24 }, 24, -1, 80));
    try t.expectEqual(Size{ .cells = 1 }, stepped(.{ .cells = 1 }, 1, -1, 80));
    try t.expectEqual(Size{ .percent = 1 }, stepped(.{ .percent = 1 }, 1, -1, 80));
}

/// A resize key on a focused drawer: toward the panes grows it, toward
/// its own side shrinks it (`h` shrinks the left drawer, `l` grows it).
pub fn key(self: *App, o: *Overlay, v: keys.Verb) !void {
    const toward_right = switch (v) {
        .resize_right => true,
        .resize_left => false,
        else => return self.say("a drawer only gets wider or narrower", .{}),
    };
    return resizeBy(self, o, if (toward_right == (o.drawer.?.slot == .left)) 1 else -1);
}

/// Grow (`delta` > 0) or shrink drawer `o` by `delta` columns.
pub fn resizeBy(self: *App, o: *Overlay, delta: i32) !void {
    return apply(self, o, stepped(o.geometry.width, self.drawerCols(o), delta, self.drawerSpan()));
}

/// Shows `width` here at once and asks the server for it.
fn apply(self: *App, o: *Overlay, width: Size) !void {
    if (std.meta.eql(width, o.geometry.width)) return;
    o.geometry.width = width;
    try self.place();
    self.dirty = true;
    var buf: [8]u8 = undefined;
    const d = o.drawer.?;
    try self.request(
        "drawer.resize",
        .{ .session = d.session, .slot = @tagName(d.slot), .width = width.text(&buf) },
    );
}

/// A left press on a shown drawer's gutter takes hold of it. True when
/// the press was taken.
pub fn grab(self: *App, m: term.Input.Mouse) !bool {
    if (self.target != .session or
        m.action != .press or
        m.button != .left or
        m.x < 0 or
        m.y < 0) return false;

    for ([_]Slot{ .left, .right }) |slot| {
        const o = self.sessionDrawer(slot) orelse continue;
        if (!self.visibleNow(o.pane)) continue;
        const x = self.drawerGutter(o) orelse continue;
        if (m.x != x or m.y < o.outer.y or m.y >= o.outer.y + o.outer.height) continue;
        self.drawer_drag = .{ .slot = slot, .start = o.geometry.width };
        return true;
    }
    return false;
}

/// While held, the gutter follows the pointer here; the server hears of
/// it on release.
pub fn dragTo(self: *App, m: term.Input.Mouse) !void {
    const d = self.drawer_drag.?;
    const o = self.sessionDrawer(d.slot) orelse {
        self.drawer_drag = null;
        return;
    };
    const w: Size = .{ .cells = self.drawerColsAt(o, m.x) };
    if (std.meta.eql(w, o.geometry.width)) return;
    o.geometry.width = w;
    try self.place();
    self.dirty = true;
}

/// The release: the width the drag reached, in the drawer's unit.
pub fn drop(self: *App) !void {
    const d = self.drawer_drag orelse return;
    self.drawer_drag = null;
    const o = self.sessionDrawer(d.slot) orelse return;
    const width = widthLike(d.start, self.drawerCols(o), self.drawerSpan());
    o.geometry.width = d.start;
    if (std.meta.eql(width, d.start)) {
        try self.place();
        self.dirty = true;
        return;
    }
    try apply(self, o, width);
}
