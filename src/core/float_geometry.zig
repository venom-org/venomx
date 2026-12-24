//! Float geometry both the server and the screens read: layers and drawer
//! slots, the geometry spec of a float (sizes, anchors, borders, presets)
//! as config and verbs give it and as the server resolves it, its wire
//! form, and where a screen draws it in a workspace area. Pure: no float
//! records, verbs or drawing.

const std = @import("std");
const json = @import("proto").json;
const validText = @import("term_chrome").tags.validText;
const Rect = @import("geometry.zig").Rect;
const Value = std.json.Value;
const eq = std.mem.eql;

/// `stash`: a tiled pane hidden from its workspace's split tree, or a float
/// hidden with its geometry kept; on the wire it is a `tile` (or `float`)
/// pane with `stashed: true`. `drawer`: a session drawer (`drawer.set`),
/// a pane outside every workspace's split tree that each screen shows beside
/// or over its session's workspaces.
pub const Layer = enum { tile, float, popup, stash, drawer };

/// A session drawer's side.
pub const Slot = enum { left, right };

/// A drawer's columns: `want` clamped to `min`/`max` (min wins over max),
/// then to `1..most`.
pub fn drawerCols(want: u16, min: ?u16, max: ?u16, most: u16) u16 {
    var w = want;
    if (max) |m| w = @min(w, m);
    if (min) |m| w = @max(w, m);
    return std.math.clamp(w, 1, @max(most, 1));
}

pub const Anchor = enum {
    center,
    top,
    bottom,
    left,
    right,
    top_left,
    top_right,
    bottom_left,
    bottom_right,
};

pub const Border = enum { none, single, rounded, heavy };

/// A size: cells (`"80"`) or percent of the workspace area (`"60%"`). Config
/// and verbs give it as a string so one field type carries both forms.
pub const Size = union(enum) {
    cells: u16,
    percent: u8,

    pub fn parse(t: []const u8) ?Size {
        if (t.len == 0 or t.len > 6) return null;
        if (t[t.len - 1] == '%') {
            const n = std.fmt.parseInt(u8, t[0 .. t.len - 1], 10) catch return null;
            if (n < 1 or n > 100 or t[0] == '+') return null;
            return .{ .percent = n };
        }
        if (t[0] == '+') return null;
        const n = std.fmt.parseInt(u16, t, 10) catch return null;
        if (n < 1) return null;
        return .{ .cells = n };
    }

    pub fn text(self: Size, buf: []u8) []const u8 {
        return switch (self) {
            .cells => |n| std.fmt.bufPrint(buf, "{d}", .{n}) catch unreachable,
            .percent => |n| std.fmt.bufPrint(buf, "{d}%", .{n}) catch unreachable,
        };
    }

    /// Cells of an extent of `total` cells.
    pub fn of(self: Size, total: u16) u16 {
        return switch (self) {
            .cells => |n| n,
            .percent => |n| @intCast((@as(u32, total) * n + 50) / 100),
        };
    }

    /// `cols` of an extent of `total` cells in `self`'s unit: cells, or
    /// the nearest percent (1 to 100). The inverse of `of`.
    pub fn like(self: Size, cols: u16, total: u16) Size {
        return switch (self) {
            .cells => .{ .cells = @max(cols, 1) },
            .percent => .{ .percent = percentOf(cols, total) },
        };
    }

    fn percentOf(cols: u16, total: u16) u8 {
        if (total == 0) return 1;
        const p = (@as(u32, cols) * 100 + total / 2) / total;
        return @intCast(std.math.clamp(p, 1, 100));
    }
};

/// One layer of geometry fields (config default, a preset, explicit params).
/// Absent fields fall through to the layer below.
pub const Spec = struct {
    width: ?[]const u8 = null,
    height: ?[]const u8 = null,
    anchor: ?Anchor = null,
    x: ?i32 = null,
    y: ?i32 = null,
    min_cols: ?u16 = null,
    min_rows: ?u16 = null,
    /// Under this many columns the float fills the area; 0: never.
    full_below: ?u16 = null,
    border: ?Border = null,
    title: ?[]const u8 = null,

    /// Null when valid, else the failing field.
    pub fn invalid(self: Spec) ?[]const u8 {
        if (self.width) |w| if (Size.parse(w) == null) return "width";
        if (self.height) |h| if (Size.parse(h) == null) return "height";
        if (self.x) |x| if (x < -max_offset or x > max_offset) return "x";
        if (self.y) |y| if (y < -max_offset or y > max_offset) return "y";
        if (self.min_cols) |n| if (n == 0) return "min_cols";
        if (self.min_rows) |n| if (n == 0) return "min_rows";
        if (self.title) |t| if (!validTitle(t)) return "title";
        return null;
    }

    pub fn dupe(self: Spec, a: std.mem.Allocator) !Spec {
        var out = self;
        if (self.width) |w| out.width = try a.dupe(u8, w);
        if (self.height) |h| out.height = try a.dupe(u8, h);
        if (self.title) |t| out.title = try a.dupe(u8, t);
        return out;
    }
};

pub const max_offset = 4096;

pub fn validTitle(t: []const u8) bool {
    return t.len <= 128 and validText(t, 0, 128);
}

pub const builtin_default: Spec = .{
    .width = "70%",
    .height = "70%",
    .anchor = .center,
    .x = 0,
    .y = 0,
    .border = .rounded,
    .min_cols = 20,
    .min_rows = 5,
};

/// Presets venomx names itself; a registered or config preset of the same
/// name is applied over one. `venomx.launchpad`: the launchpad, 76x18 cells two rows below
/// the top, the whole workspace area under 60x14; no title, so its frame shows the mode the
/// launchpad is in.
/// `venomx.palette`: the command palette, 120x26 cells one row below the top, so it has two
/// sides on a wide screen; the whole workspace area under 60x14.
/// `venomx.notify`: the notification centre, a shade at the right: 72
/// columns, two thirds of the height, the whole area under 100 columns.
/// `venomx.settings`: the settings popup, two thirds of the area each way,
/// centred, and the whole area under 100 columns.
pub const builtin_presets = [_]struct { name: []const u8, spec: Spec }{
    .{
        .name = "venomx.launchpad",
        .spec = .{
            .width = "76",
            .height = "18",
            .anchor = .top,
            .x = 0,
            .y = 2,
            .min_cols = 60,
            .min_rows = 14,
        },
    },
    .{
        .name = "venomx.palette",
        .spec = .{
            .width = "120",
            .height = "26",
            .anchor = .top,
            .x = 0,
            .y = 1,
            .min_cols = 60,
            .min_rows = 14,
            .title = "palette",
        },
    },
    .{
        .name = "venomx.notify",
        .spec = .{
            .width = "72",
            .height = "66%",
            .anchor = .top_right,
            .x = -1,
            .y = 1,
            .min_rows = 12,
            .full_below = 100,
            .title = "notifications",
        },
    },
    .{
        .name = "venomx.settings",
        .spec = .{
            .width = "66%",
            .height = "66%",
            .anchor = .center,
            .x = 0,
            .y = 0,
            .min_rows = 12,
            .full_below = 100,
            .title = "settings",
        },
    },
};

pub fn builtinPreset(name: []const u8) ?Spec {
    for (builtin_presets) |b| if (eq(u8, b.name, name)) return b.spec;
    return null;
}

/// A fully resolved spec, as the server publishes it and screens read it.
pub const Geometry = struct {
    width: Size = .{ .percent = 70 },
    height: Size = .{ .percent = 70 },
    anchor: Anchor = .center,
    x: i32 = 0,
    y: i32 = 0,
    min_cols: u16 = 20,
    min_rows: u16 = 5,
    /// Under this many columns the float fills the area; 0: never.
    full_below: u16 = 0,
    border: Border = .rounded,
    /// Empty: the pane's OSC 2 title is shown.
    title: []const u8 = "",

    pub fn apply(self: *Geometry, s: Spec) void {
        if (s.width) |w| if (Size.parse(w)) |v| {
            self.width = v;
        };
        if (s.height) |h| if (Size.parse(h)) |v| {
            self.height = v;
        };
        if (s.anchor) |v| self.anchor = v;
        if (s.x) |v| self.x = v;
        if (s.y) |v| self.y = v;
        if (s.min_cols) |v| self.min_cols = @max(v, 1);
        if (s.min_rows) |v| self.min_rows = @max(v, 1);
        if (s.full_below) |v| self.full_below = v;
        if (s.border) |v| self.border = v;
        if (s.title) |v| self.title = v;
    }

    pub fn eql(x: Geometry, y: Geometry) bool {
        return std.meta.eql(x.width, y.width) and
            std.meta.eql(x.height, y.height) and
            x.anchor == y.anchor and
            x.x == y.x and
            x.y == y.y and
            x.min_cols == y.min_cols and
            x.min_rows == y.min_rows and
            x.full_below == y.full_below and
            x.border == y.border and
            eq(u8, x.title, y.title);
    }

    /// The wire form (events, snapshots, pane.list); strings in `a`.
    pub fn wire(self: Geometry, a: std.mem.Allocator, preset: ?[]const u8, z: u64) !Wire {
        var wb: [8]u8 = undefined;
        var hb: [8]u8 = undefined;
        return .{
            .preset = preset,
            .width = try a.dupe(u8, self.width.text(&wb)),
            .height = try a.dupe(u8, self.height.text(&hb)),
            .anchor = @tagName(self.anchor),
            .x = self.x,
            .y = self.y,
            .min_cols = self.min_cols,
            .min_rows = self.min_rows,
            .border = @tagName(self.border),
            .title = if (self.title.len > 0) self.title else null,
            .full_below = if (self.full_below > 0) self.full_below else null,
            .z = z,
        };
    }

    /// Reads a wire object. `title` borrows from `v`.
    pub fn fromWire(v: Value) ?struct { geometry: Geometry, z: u64 } {
        if (v != .object) return null;
        var out: Geometry = .{};
        out.width = Size.parse(json.str(v, "width") orelse return null) orelse return null;
        out.height = Size.parse(json.str(v, "height") orelse return null) orelse return null;
        out.anchor = std.meta.stringToEnum(
            Anchor,
            json.str(v, "anchor") orelse return null,
        ) orelse return null;
        out.border = std.meta.stringToEnum(
            Border,
            json.str(v, "border") orelse return null,
        ) orelse return null;
        out.x = @intCast(std.math.clamp(json.int(v, "x") orelse 0, -max_offset, max_offset));
        out.y = @intCast(std.math.clamp(json.int(v, "y") orelse 0, -max_offset, max_offset));
        out.min_cols = @intCast(std.math.clamp(json.int(v, "min_cols") orelse 1, 1, 65535));
        out.min_rows = @intCast(std.math.clamp(json.int(v, "min_rows") orelse 1, 1, 65535));
        out.full_below = @intCast(std.math.clamp(json.int(v, "full_below") orelse 0, 0, 65535));
        out.title = json.str(v, "title") orelse "";
        const z = json.int(v, "z") orelse 0;
        return .{ .geometry = out, .z = @intCast(@max(z, 0)) };
    }
};

pub const Wire = struct {
    preset: ?[]const u8 = null,
    width: []const u8,
    height: []const u8,
    anchor: []const u8,
    x: i32,
    y: i32,
    min_cols: u16,
    min_rows: u16,
    border: []const u8,
    title: ?[]const u8 = null,
    /// Absent: never full for its width alone.
    full_below: ?u16 = null,
    z: u64,
};

/// Where a screen draws a float in its workspace area `area`: the outer
/// rectangle (with border) and the inner one (the pane's viewport). Below
/// `min_cols`/`min_rows`, or under `full_below` columns, the float fills
/// the area without a border.
pub const Placed = struct { outer: Rect, inner: Rect, full: bool };

pub fn rect(geo: Geometry, area: Rect) Placed {
    if (area.width == 0 or area.height == 0) return .{ .outer = area, .inner = area, .full = true };
    if (area.width < geo.min_cols or area.width < geo.full_below or area.height < geo.min_rows)
        return .{ .outer = area, .inner = area, .full = true };
    const w = std.math.clamp(@max(geo.width.of(area.width), geo.min_cols), 1, area.width);
    const h = std.math.clamp(@max(geo.height.of(area.height), geo.min_rows), 1, area.height);
    const free_x: i32 = area.width - w;
    const free_y: i32 = area.height - h;
    const ax: i32 = switch (geo.anchor) {
        .left, .top_left, .bottom_left => 0,
        .right, .top_right, .bottom_right => free_x,
        .center, .top, .bottom => @divFloor(free_x, 2),
    };
    const ay: i32 = switch (geo.anchor) {
        .top, .top_left, .top_right => 0,
        .bottom, .bottom_left, .bottom_right => free_y,
        .center, .left, .right => @divFloor(free_y, 2),
    };
    const x = std.math.clamp(ax + geo.x, 0, free_x);
    const y = std.math.clamp(ay + geo.y, 0, free_y);
    const outer: Rect = .{
        .x = area.x + @as(u16, @intCast(x)),
        .y = area.y + @as(u16, @intCast(y)),
        .width = w,
        .height = h,
    };
    var inner = outer;
    if (geo.border != .none and w >= 3 and h >= 3)
        inner = .{ .x = outer.x + 1, .y = outer.y + 1, .width = w - 2, .height = h - 2 };
    return .{ .outer = outer, .inner = inner, .full = false };
}

/// The area a screen resolves a popup anchored to a pane against: the
/// pane's rectangle `pane`, or the workspace area `workspace` when the pane
/// is smaller than the popup's minimum size (or not laid out here).
pub fn anchoredArea(geo: Geometry, pane: Rect, workspace: Rect) Rect {
    if (pane.width < @max(geo.min_cols, 1) or pane.height < @max(geo.min_rows, 1))
        return workspace;
    return pane;
}

/// The top row of a float or popup placed at `r` that keeps clear of
/// `row`, a line drawn over the bottom of the area: `r.y` when `r` does
/// not reach it, else moved up just above it, or null when that would
/// cross `top`, the area's first row.
pub fn clearOfRow(r: Rect, row: u16, top: u16) ?u16 {
    if (r.y > row or @as(u32, r.y) + r.height <= row) return r.y;
    const up = @as(u32, r.y) + r.height - row;
    if (r.y < @as(u32, top) + up) return null;
    return @intCast(r.y - up);
}

/// `p`, a float, popup or drawer, kept clear of `row`, a line drawn over
/// the bottom of the area: a float or popup that reaches it moves up just
/// above it, keeping its size (`clearOfRow`); a drawer (`shrink`), which
/// spans the area's height, ends above it. Unchanged when it does not reach
/// the row, or is a float with no room above (the line folds instead).
pub fn clearOfLine(p: Placed, row: u16, top: u16, shrink: bool) Placed {
    var out = p;
    if (shrink) {
        out.outer = endAbove(p.outer, row);
        out.inner = endAbove(p.inner, row);
        return out;
    }
    const y = clearOfRow(p.outer, row, top) orelse return p;
    const up = p.outer.y - y;
    out.outer.y = y;
    out.inner.y -|= up;
    return out;
}

/// The rectangle a drag or a resize key starts from for a float shown at
/// `shown`: its `pinned` one while a drag or resize is in flight, else
/// `placed`, where its spec puts it before any move clear of the key line,
/// so the daemon never stores that move. `shown` when `placed` is not that
/// float moved up (another size or column).
pub fn heldRect(pinned: ?Rect, placed: Rect, shown: Rect) Rect {
    if (pinned) |r| return r;
    const moved_up = placed.x == shown.x and placed.width == shown.width and
        placed.height == shown.height and placed.y >= shown.y;
    return if (moved_up) placed else shown;
}

/// `r` cut to end above `row` when it reaches it from above.
fn endAbove(r: Rect, row: u16) Rect {
    if (r.y >= row or @as(u32, r.y) + r.height <= row) return r;
    var out = r;
    out.height = row - r.y;
    return out;
}

/// The position after (`forward`) or before `at` among `n` screens in
/// screen order, wrapping around at either end.
pub fn screenStep(n: usize, at: usize, forward: bool) usize {
    std.debug.assert(at < n);
    return if (forward) (at + 1) % n else (at + n - 1) % n;
}

test "sizes, specs and screen rectangles" {
    const t = std.testing;
    try t.expectEqual(Size{ .percent = 60 }, Size.parse("60%").?);
    try t.expectEqual(Size{ .cells = 80 }, Size.parse("80").?);
    for ([_][]const u8{
        "",
        "0",
        "0%",
        "101%",
        "-3",
        "+3",
        "x%",
        "70000",
        "%",
    }) |bad| try t.expect(Size.parse(bad) == null);

    try t.expectEqual(Size{ .cells = 42 }, (Size{ .cells = 30 }).like(42, 200));
    try t.expectEqual(Size{ .percent = 21 }, (Size{ .percent = 30 }).like(42, 200));
    try t.expectEqual(Size{ .percent = 1 }, (Size{ .percent = 30 }).like(0, 200));
    try t.expectEqual(Size{ .percent = 100 }, (Size{ .percent = 30 }).like(300, 200));

    try t.expectEqualStrings("width", (Spec{ .width = "big" }).invalid().?);
    try t.expect((Spec{ .width = "100%", .x = -2, .title = "t" }).invalid() == null);
    var geo: Geometry = .{};
    geo.apply(builtin_default);
    // 70% of 100x30 centred, rounded border inside.
    var r = rect(geo, .{ .y = 1, .width = 100, .height = 30 });
    try t.expectEqual(Rect{ .x = 15, .y = 1 + 4, .width = 70, .height = 21 }, r.outer);
    try t.expectEqual(Rect{ .x = 16, .y = 6, .width = 68, .height = 19 }, r.inner);
    // Anchors and offsets clamp to the area.
    geo.anchor = .bottom_right;
    geo.x = 5;
    r = rect(geo, .{ .width = 100, .height = 30 });
    try t.expectEqual(@as(u16, 30), r.outer.x);
    try t.expectEqual(@as(u16, 9), r.outer.y);
    geo.anchor = .top;
    geo.x = 0;
    geo.y = 2;
    r = rect(geo, .{ .width = 100, .height = 30 });
    try t.expectEqual(@as(u16, 2), r.outer.y);
    // Below the minimums: full workspace, no border.
    r = rect(geo, .{ .width = 19, .height = 30 });
    try t.expect(r.full);
    try t.expectEqual(@as(u16, 19), r.inner.width);
    // Cells clamp to the area; minimums raise small sizes.
    geo.width = .{ .cells = 500 };
    geo.height = .{ .cells = 1 };
    geo.border = .none;
    r = rect(geo, .{ .width = 100, .height = 30 });
    try t.expectEqual(@as(u16, 100), r.inner.width);
    try t.expectEqual(@as(u16, 5), r.inner.height);
    // full_below: the whole area under it, the own size from it up.
    var l: Geometry = .{};
    l.apply(builtinPreset("venomx.settings").?);
    try t.expectEqual(@as(u16, 100), l.full_below);
    r = rect(l, .{ .width = 99, .height = 30 });
    try t.expect(r.full);
    try t.expectEqual(Rect{ .width = 99, .height = 30 }, r.outer);
    r = rect(l, .{ .width = 100, .height = 30 });
    try t.expect(!r.full);
    try t.expectEqual(@as(u16, 66), r.outer.width);
    l.apply(builtinPreset("venomx.notify").?);
    try t.expect(rect(l, .{ .width = 99, .height = 30 }).full);
    try t.expectEqual(@as(u16, 72), rect(l, .{ .width = 100, .height = 30 }).outer.width);
}

test "an anchored popup is sized against its pane" {
    const t = std.testing;
    var geo: Geometry = .{};
    geo.apply(builtin_default);
    const ws: Rect = .{ .y = 1, .width = 100, .height = 30 };
    const pane: Rect = .{ .x = 50, .y = 1, .width = 50, .height = 20 };
    // 70% of the pane's 50x20, centred over the pane.
    const r = rect(geo, anchoredArea(geo, pane, ws));
    try t.expectEqual(Rect{ .x = 57, .y = 1 + 3, .width = 35, .height = 14 }, r.outer);
    // Narrower or shorter than the minimum, or not laid out: the workspace area.
    try t.expectEqual(ws, anchoredArea(geo, .{ .width = 19, .height = 20 }, ws));
    try t.expectEqual(ws, anchoredArea(geo, .{ .width = 50, .height = 4 }, ws));
    try t.expectEqual(ws, anchoredArea(geo, .{}, ws));
}

fn testPlaced(y: u16, h: u16, drawer: bool) Placed {
    const outer: Rect = .{ .y = y, .width = 30, .height = h };
    const inner: Rect = if (drawer)
        .{ .y = y, .width = 29, .height = h }
    else
        .{ .x = 1, .y = y + 1, .width = 28, .height = h - 2 };
    return .{ .outer = outer, .inner = inner, .full = drawer };
}

test "floats, popups and drawers keep clear of a line over the area's bottom row" {
    const t = std.testing;
    // Area rows 1..20, the line on row 20. A float's pane is inside its
    // border; a drawer's spans its rows.
    const Case = struct { y: u16, h: u16, drawer: bool = false, want_y: u16, want_h: u16 };
    const cases = [_]Case{
        // Above the line: stays.
        .{ .y = 5, .h = 10, .want_y = 5, .want_h = 10 },
        // Reaches it: moves up one row with its pane, same size.
        .{ .y = 11, .h = 10, .want_y = 10, .want_h = 10 },
        .{ .y = 2, .h = 19, .want_y = 1, .want_h = 19 },
        // As tall as the area: stays, and the line folds.
        .{ .y = 1, .h = 20, .want_y = 1, .want_h = 20 },
        // A drawer over the panes: ends above the line.
        .{ .y = 1, .h = 20, .drawer = true, .want_y = 1, .want_h = 19 },
    };
    for (cases) |c| {
        const in = testPlaced(c.y, c.h, c.drawer);
        const want = testPlaced(c.want_y, c.want_h, c.drawer);
        try t.expectEqual(want, clearOfLine(in, 20, 1, c.drawer));
    }

    // A popup anchored to a float is resolved against the float's moved
    // pane, so it stays inside it, above the line.
    var float: Geometry = .{};
    float.apply(builtin_default);
    float.height = .{ .cells = 10 };
    float.anchor = .bottom;
    const ws: Rect = .{ .y = 1, .width = 100, .height = 20 };
    const f = clearOfLine(rect(float, ws), 20, 1, false);
    try t.expectEqual(@as(u16, 20), f.outer.y + f.outer.height);
    var popup: Geometry = .{};
    popup.apply(builtin_default);
    popup.min_cols = 1;
    popup.min_rows = 1;
    const p = clearOfLine(rect(popup, anchoredArea(popup, f.inner, ws)), 20, 1, false);
    try t.expect(p.outer.y >= f.inner.y);
    try t.expect(p.outer.y + p.outer.height <= f.inner.y + f.inner.height);
}

test "a drag or resize key starts from the float's rect before the key line moved it" {
    const shown: Rect = .{ .x = 4, .y = 10, .width = 20, .height = 10 };
    const placed: Rect = .{ .x = 4, .y = 11, .width = 20, .height = 10 };
    const pinned: Rect = .{ .x = 7, .y = 3, .width = 20, .height = 10 };
    const Case = struct { pinned: ?Rect = null, placed: Rect, want: Rect };
    const cases = [_]Case{
        // Moved up a row clear of the line: the row it was placed on.
        .{ .placed = placed, .want = placed },
        // Not moved.
        .{ .placed = shown, .want = shown },
        // A drag or resize in flight: its pinned rect.
        .{ .pinned = pinned, .placed = placed, .want = pinned },
        // The spec puts it elsewhere: what is shown.
        .{ .placed = .{ .x = 4, .y = 11, .width = 30, .height = 10 }, .want = shown },
        .{ .placed = .{ .x = 4, .y = 9, .width = 20, .height = 10 }, .want = shown },
    };
    for (cases) |c| try std.testing.expectEqual(c.want, heldRect(c.pinned, c.placed, shown));
}

test "screen step wraps around both ends" {
    try std.testing.expectEqual(@as(usize, 1), screenStep(3, 0, true));
    try std.testing.expectEqual(@as(usize, 0), screenStep(3, 2, true));
    try std.testing.expectEqual(@as(usize, 2), screenStep(3, 0, false));
    try std.testing.expectEqual(@as(usize, 1), screenStep(2, 0, false));
    try std.testing.expectEqual(@as(usize, 0), screenStep(1, 0, true));
}
