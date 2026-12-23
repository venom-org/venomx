//! Immutable flat preorder topology. Edits allocate a replacement; callers
//! validate and stage all other state before exchanging the published slice.

const std = @import("std");
pub const Axis = enum { cols, rows };
/// A split's `ratio` is the first child's share of the cells the separator
/// leaves, in 1/10000. Null is an equal split, and `moveDivider` never stores
/// the equal value, so a layout nobody resized reads as it always did.
pub const ratio_scale: u32 = 10000;

/// The empty cells between and around tiles, per axis: `rows` between tiles
/// stacked on each other, `cols` between tiles side by side.
pub const Gap = struct { rows: u8 = 1, cols: u8 = 2 };

/// The `layout` config section: `inner` is the gap between two neighbouring
/// frames, `outer` the one between the frames and the workspace area's edges.
/// A cell is about twice as tall as wide, so 1 row by 2 columns looks even.
pub const Config = struct {
    gaps: GapSettings = .{},
    frames: Frames = .thin,

    /// The key of the first value out of range, or null.
    pub fn failure(self: Config) ?[]const u8 {
        const g = self.gaps;
        if (g.inner.rows > Gaps.max) return "layout.gaps.inner.rows";
        if (g.inner.cols > Gaps.max) return "layout.gaps.inner.cols";
        if (g.outer.rows > Gaps.max) return "layout.gaps.outer.rows";
        if (g.outer.cols > Gaps.max) return "layout.gaps.outer.cols";
        return null;
    }
};

/// How tiles' frames are drawn. `thin`: a one-eighth line on the outer edge
/// of the frame's cells, so the space around a frame looks as wide as its
/// gap; it needs every inner gap, since frames that share a line meet in
/// junctions only box lines have. `lines`: box-drawing lines through the
/// middle of the cells.
pub const Frames = enum { thin, lines };

/// `layout.gaps` as the file has it. The sizes stay while `enabled` is false,
/// so turning the gaps on again brings back the ones that were there. While
/// it is false tiles have no frames either: screens part them by hairlines.
pub const GapSettings = struct {
    enabled: bool = true,
    inner: Gap = .{},
    outer: Gap = .{},

    pub const enabled_key = "layout.gaps.enabled";

    /// The gaps to lay out and measure with.
    pub fn gaps(self: GapSettings) Gaps {
        return if (self.enabled) .{ .inner = self.inner, .outer = self.outer } else .none;
    }
};

pub const Gaps = struct {
    inner: Gap = .{},
    outer: Gap = .{},

    pub const max: u8 = 16;
    /// No gaps: one shared line between two tiles.
    pub const none: Gaps = .{ .inner = .{ .rows = 0, .cols = 0 }, .outer = .{ .rows = 0, .cols = 0 } };

    /// The cells a split along `axis` spends on its separator: the inner gap
    /// and the two frame lines it parts, or the one shared line when the gap
    /// is 0.
    pub fn separator(self: Gaps, axis: Axis) u32 {
        const gap: u32 = if (axis == .cols) self.inner.cols else self.inner.rows;
        return if (gap == 0) 1 else gap + 2;
    }
};

test "gaps turned off are none and keep their sizes" {
    var settings: GapSettings = .{ .inner = .{ .rows = 3, .cols = 4 } };
    try std.testing.expectEqual(Gap{ .rows = 3, .cols = 4 }, settings.gaps().inner);
    try std.testing.expectEqual(Gap{}, settings.gaps().outer);
    settings.enabled = false;
    try std.testing.expectEqual(Gaps.none, settings.gaps());
    try std.testing.expectEqual(Gap{ .rows = 3, .cols = 4 }, settings.inner);
}

/// The cells a separator takes along `axis`. A `sizes` value passed to the
/// functions below may declare `separator(axis)` to say; without it a
/// separator is one cell.
pub fn separator(sizes: anytype, axis: Axis) u32 {
    const T = @TypeOf(sizes);
    const S = switch (@typeInfo(T)) {
        .pointer => |p| p.child,
        else => T,
    };
    if (@hasDecl(S, "separator")) return sizes.separator(axis);
    return 1;
}

pub const Node = struct {
    kind: enum { pane, split },
    pane: ?[]const u8 = null,
    axis: ?Axis = null,
    first: ?usize = null,
    second: ?usize = null,
    ratio: ?u16 = null,
};

pub fn validRatio(ratio: u64) bool {
    return ratio >= 1 and ratio < ratio_scale;
}

/// The first child's cells out of `avail`; the second child gets the rest.
/// Rounding up gives the first child the extra cell of an equal split. A child
/// keeps at least one cell while there are two to share.
pub fn firstShare(ratio: ?u16, avail: u32) u32 {
    if (avail < 2) return avail;
    const r: u64 = ratio orelse ratio_scale / 2;
    const share: u32 = @intCast((avail * r + ratio_scale - 1) / ratio_scale);
    return std.math.clamp(share, 1, avail - 1);
}

pub fn valid(nodes: []const Node) bool {
    if (nodes.len == 0) return true;
    var next: usize = 0;
    if (!walk(nodes, 0, &next) or next != nodes.len) return false;
    for (nodes, 0..) |n, i| if (n.kind == .pane) {
        for (nodes[0..i]) |prev| if (prev.pane != null and
            std.mem.eql(u8, prev.pane.?, n.pane.?)) return false;
    };
    return true;
}

fn walk(nodes: []const Node, index: usize, next: *usize) bool {
    if (index != next.* or index >= nodes.len) return false;
    const n = nodes[index];
    next.* += 1;
    return switch (n.kind) {
        .pane => n.pane != null and
            n.axis == null and
            n.first == null and
            n.second == null and
            n.ratio == null,
        .split => n.pane == null and
            n.axis != null and
            n.first != null and
            n.second != null and
            (n.ratio == null or validRatio(n.ratio.?)) and
            walk(nodes, n.first.?, next) and
            walk(nodes, n.second.?, next),
    };
}

/// `old` with the leaf `pane` removed, or with `addition` split from it: a new
/// split on `addition.axis` with the old leaf first and `addition.pane` second,
/// `addition.ratio` being the old leaf's share.
pub fn edit(a: std.mem.Allocator, old: []const Node, target: []const u8, addition: ?Node) ![]Node {
    var out: std.ArrayList(Node) = .empty;
    errdefer out.deinit(a);
    if (old.len > 0) try copy(a, &out, old, 0, target, addition);
    const owned = try out.toOwnedSlice(a);
    std.debug.assert(valid(owned));
    return owned;
}

/// Relaunch: the same tree with one leaf's pane ID exchanged.
pub fn replace(
    a: std.mem.Allocator,
    old: []const Node,
    target: []const u8,
    pane: []const u8,
) ![]Node {
    const out = try a.dupe(Node, old);
    var found = false;
    for (out) |*n| if (isTarget(n.*, target)) {
        n.pane = pane;
        found = true;
    };
    std.debug.assert(found and valid(out));
    return out;
}

/// The same tree with leaves `x` and `y` exchanged; null when either is absent.
pub fn swap(a: std.mem.Allocator, old: []const Node, x: []const u8, y: []const u8) !?[]Node {
    var ix: ?usize = null;
    var iy: ?usize = null;
    for (old, 0..) |n, i| {
        if (isTarget(n, x)) ix = i;
        if (isTarget(n, y)) iy = i;
    }
    const i = ix orelse return null;
    const j = iy orelse return null;
    const out = try a.dupe(Node, old);
    std.mem.swap(?[]const u8, &out[i].pane, &out[j].pane);
    return out;
}

/// The same tree with the axis of the split holding leaf `pane` flipped (cols
/// to rows and back); null when `pane` is absent or the lone leaf. The split
/// keeps its ratio unless a child would get fewer cells than its minimum on
/// the new axis: then the divider moves just far enough, and back to equal
/// when the cells can't hold both minimums. The flipped subtree needs more
/// cells on the new axis, so its ancestors are clamped as `editSplit` does.
/// `sizes` is as `moveDivider` takes it.
pub fn flip(a: std.mem.Allocator, old: []const Node, pane: []const u8, sizes: anytype) !?[]Node {
    for (old, 0..) |n, i| {
        if (n.kind != .split or
            !(isTarget(old[n.first.?], pane) or isTarget(old[n.second.?], pane))) continue;
        const out = try a.dupe(Node, old);
        const axis: Axis = if (n.axis.? == .cols) .rows else .cols;
        out[i].axis = axis;
        const cells = clampPath(old, out, i, sizes);
        const avail = cells[@backingInt(axis)] -| separator(sizes, axis);
        const min_first = minExtent(old, n.first.?, axis, sizes);
        const min_second = minExtent(old, n.second.?, axis, sizes);
        const share = firstShare(n.ratio, avail);
        if (share < min_first or avail - share < min_second) {
            out[i].ratio = if (avail < min_first + min_second)
                null
            else if (share < min_first)
                clampedRatio(avail, min_first, true)
            else
                clampedRatio(avail, min_second, false);
        }
        std.debug.assert(valid(out));
        return out;
    }
    return null;
}

fn isTarget(n: Node, target: []const u8) bool {
    return n.kind == .pane and std.mem.eql(u8, n.pane.?, target);
}

fn copy(
    a: std.mem.Allocator,
    out: *std.ArrayList(Node),
    old: []const Node,
    index: usize,
    target: []const u8,
    addition: ?Node,
) !void {
    const n = old[index];
    if (isTarget(n, target)) {
        if (addition) |new| {
            const start = out.items.len;
            try out.appendSlice(
                a,
                &.{
                    .{
                        .kind = .split,
                        .axis = new.axis,
                        .first = start + 1,
                        .second = start + 2,
                        .ratio = new.ratio,
                    },
                    n,
                    .{ .kind = .pane, .pane = new.pane },
                },
            );
        }
        return;
    }

    if (n.kind == .pane) return out.append(a, n);
    if (addition == null) {
        if (isTarget(old[n.first.?], target)) return copy(a, out, old, n.second.?, target, null);
        if (isTarget(old[n.second.?], target)) return copy(a, out, old, n.first.?, target, null);
    }

    const start = out.items.len;
    try out.append(a, .{ .kind = .split, .axis = n.axis, .first = start + 1, .ratio = n.ratio });
    try copy(a, out, old, n.first.?, target, addition);
    out.items[start].second = out.items.len;
    try copy(a, out, old, n.second.?, target, addition);
}

/// A tiled pane that auto-placement may split, by its size in cells.
pub const Leaf = struct { cols: u32, rows: u32 };
/// Where auto-placement puts a new tiled pane: split `leaves[index]` on `axis`,
/// the new pane second.
pub const AutoSplit = struct { index: usize, axis: Axis };

/// The dwindle rule: split the largest leaf (the first of equals) along its
/// longer side. Null when there is none.
pub fn autoSplit(leaves: []const Leaf) ?AutoSplit {
    var best: ?usize = null;
    var best_area: u64 = 0;
    for (leaves, 0..) |x, i| {
        const area = @as(u64, x.cols) * x.rows;
        if (best == null or area > best_area) {
            best = i;
            best_area = area;
        }
    }
    const i = best orelse return null;
    return .{ .index = i, .axis = longerSide(leaves[i]) };
}

/// `cols` (side by side) when the pane is at least as wide as it is tall, a
/// cell counting as twice as tall as wide; else `rows`.
pub fn longerSide(leaf: Leaf) Axis {
    return if (leaf.cols >= @as(u64, leaf.rows) * 2) .cols else .rows;
}

/// Where a stashed pane sat: the subtree it shared a split with, named by
/// that subtree's first and last leaf, and that split's axis, ratio and order.
pub const Slot = struct {
    first: []const u8,
    last: []const u8,
    axis: Axis,
    before: bool,
    ratio: ?u16,
};

/// The slot of leaf `pane`, borrowing from `nodes`; null when it is absent or
/// the only leaf.
pub fn slotOf(nodes: []const Node, pane: []const u8) ?Slot {
    const t = for (nodes, 0..) |n, i| {
        if (isTarget(n, pane)) break i;
    } else return null;
    for (nodes[0..t]) |n| if (n.kind == .split and (n.first.? == t or n.second.? == t)) {
        const before = n.first.? == t;
        const sibling = if (before) n.second.? else n.first.?;
        var first = sibling;
        while (nodes[first].kind == .split) first = nodes[first].first.?;
        var last = sibling;
        while (nodes[last].kind == .split) last = nodes[last].second.?;
        return .{
            .first = nodes[first].pane.?,
            .last = nodes[last].pane.?,
            .axis = n.axis.?,
            .before = before,
            .ratio = n.ratio,
        };
    };
    return null;
}

/// The index of the smallest subtree holding leaves `x` and `y`; null when
/// either is absent.
pub fn subtreeOf(nodes: []const Node, x: []const u8, y: []const u8) ?usize {
    var ix: ?usize = null;
    var iy: ?usize = null;
    for (nodes, 0..) |n, i| {
        if (isTarget(n, x)) ix = i;
        if (isTarget(n, y)) iy = i;
    }
    const lo = @min(ix orelse return null, iy orelse return null);
    const hi = @max(ix.?, iy.?);
    var i: usize = 0;
    while (nodes[i].kind == .split) {
        const n = nodes[i];
        if (hi < n.second.?) {
            i = n.first.?;
        } else if (lo >= n.second.?) {
            i = n.second.?;
        } else break;
    }
    return i;
}

/// `old` with the subtree at `at` and a new leaf `pane` put under a new split,
/// the leaf first when `before`. An empty `old` gives the lone leaf.
pub fn wrap(
    a: std.mem.Allocator,
    old: []const Node,
    at: usize,
    pane: []const u8,
    axis: Axis,
    before: bool,
    ratio: ?u16,
) ![]Node {
    var out: std.ArrayList(Node) = .empty;
    errdefer out.deinit(a);
    const leaf: Node = .{ .kind = .pane, .pane = pane };
    if (old.len == 0)
        try out.append(a, leaf)
    else
        try copyWrap(
            a,
            &out,
            old,
            0,
            .{ .at = at, .leaf = leaf, .axis = axis, .before = before, .ratio = ratio },
        );
    const owned = try out.toOwnedSlice(a);
    std.debug.assert(valid(owned));
    return owned;
}

const Wrap = struct { at: ?usize, leaf: Node, axis: Axis, before: bool, ratio: ?u16 };

fn copyWrap(
    a: std.mem.Allocator,
    out: *std.ArrayList(Node),
    old: []const Node,
    index: usize,
    w: Wrap,
) !void {
    const start = out.items.len;
    if (w.at == index) {
        var inner = w;
        inner.at = null;
        try out.append(
            a,
            .{ .kind = .split, .axis = w.axis, .first = start + 1, .ratio = w.ratio },
        );
        if (w.before) try out.append(a, w.leaf) else try copyWrap(a, out, old, index, inner);
        out.items[start].second = out.items.len;
        if (w.before) try copyWrap(a, out, old, index, inner) else try out.append(a, w.leaf);
        return;
    }
    const n = old[index];
    if (n.kind == .pane) return out.append(a, n);
    try out.append(a, .{ .kind = .split, .axis = n.axis, .first = start + 1, .ratio = n.ratio });
    try copyWrap(a, out, old, n.first.?, w);
    out.items[start].second = out.items.len;
    try copyWrap(a, out, old, n.second.?, w);
}

/// What moving a divider changes: `nodes[split].ratio` becomes `ratio`.
pub const Move = struct { split: usize, ratio: ?u16, moved: u32 };

/// `pane.resize`: move the divider of `pane`'s nearest ancestor
/// split on `axis` by `delta` cells, positive toward the end of the axis (right
/// or down), stopping at a child's minimum and never moving against `delta`,
/// even when the divider already sits past that minimum. Null when nothing
/// moves. `sizes.extent(pane_id, axis)` gives a leaf's cells: the tree holds
/// shares and no viewport, so a cell here is one on the viewport the panes last
/// took, and another screen's viewport moves the same share.
pub fn moveDivider(
    nodes: []const Node,
    pane: []const u8,
    axis: Axis,
    delta: i64,
    sizes: anytype,
) ?Move {
    const split = nearestSplit(nodes, pane, axis) orelse return null;
    const n = nodes[split];
    const avail = extent(nodes, n.first.?, axis, sizes) + extent(nodes, n.second.?, axis, sizes);
    const min_first = minExtent(nodes, n.first.?, axis, sizes);
    const min_second = minExtent(nodes, n.second.?, axis, sizes);
    if (avail < min_first + min_second) return null;
    const current = firstShare(n.ratio, avail);
    const limit = if (delta < 0)
        @min(current, @max(@as(i64, current) + delta, min_first))
    else
        @max(current, @min(@as(i64, current) + delta, avail - min_second));
    const scaled: u16 = @intCast(
        std.math.clamp(@as(u64, @intCast(limit)) * ratio_scale / avail, 1, ratio_scale - 1),
    );
    // Past 10000 cells a ratio can't name every cell: what it reads back counts.
    const share = firstShare(scaled, avail);
    if (if (delta < 0) share >= current or share < min_first else share <= current) return null;
    const ratio: ?u16 = if (share == firstShare(null, avail)) null else scaled;
    return .{
        .split = split,
        .ratio = ratio,
        .moved = @max(share, current) - @min(share, current),
    };
}

/// `edit` adding a split, for a new pane next to `target`. Space
/// is what the tree already had. Walking the target's ancestors from the root
/// down, on the panes' current sizes, an ancestor with a ratio whose child
/// holding `target` the split raised above its cells gets its ratio clamped:
/// the divider moves just far enough, taking cells only from the other child,
/// which keeps its own minimum. The ratio goes back to equal only when the
/// cells can't hold both minimums. Every other ancestor keeps its ratio, even
/// one whose other child is already below its minimum.
pub fn editSplit(
    a: std.mem.Allocator,
    old: []const Node,
    target: []const u8,
    addition: Node,
    sizes: anytype,
) ![]Node {
    const out = try edit(a, old, target, addition);
    const t = for (old, 0..) |n, i| {
        if (isTarget(n, target)) break i;
    } else return out;
    _ = clampPath(old, out, t, sizes);
    std.debug.assert(valid(out));
    return out;
}

/// `editSplit`'s walk from the root down to node `t` of `old`: clamps the
/// ratios in `out` of the ancestors whose child holding `t` now needs more
/// cells than it gets. `out` keeps the ancestors at their index in `old`.
/// Returns the cells of the subtree at `t`, on each axis.
fn clampPath(old: []const Node, out: []Node, t: usize, sizes: anytype) [2]u32 {
    // The cells of the subtree on the path, on each axis, as the splits above it divide them.
    var cells = [2]u32{ extent(old, 0, .cols, sizes), extent(old, 0, .rows, sizes) };
    // Preorder: the ancestors of `t` precede it and keep their index in `out`,
    // and `t` is in an ancestor's first subtree exactly when it precedes the second.
    var i: usize = 0;

    while (i != t) {
        const n = old[i];
        const axis = n.axis.?;
        const in_first = t < n.second.?;
        const avail = cells[@backingInt(axis)] -| separator(sizes, axis);
        var share = firstShare(n.ratio, avail);
        if (n.ratio != null) {
            const min_first = minExtent(out, out[i].first.?, axis, sizes);
            const min_second = minExtent(out, out[i].second.?, axis, sizes);
            const raised = if (in_first)
                min_first > minExtent(old, n.first.?, axis, sizes)
            else
                min_second > minExtent(old, n.second.?, axis, sizes);
            const short = if (in_first) share < min_first else avail - share < min_second;
            if (raised and short) {
                out[i].ratio = if (avail < min_first + min_second)
                    null
                else
                    clampedRatio(avail, if (in_first) min_first else min_second, in_first);
                share = firstShare(out[i].ratio, avail);
            }
        }
        cells[@backingInt(axis)] = if (in_first) share else avail - share;
        i = if (in_first) n.first.? else n.second.?;
    }

    return cells;
}

/// The ratio that gives the child holding the new pane at least `need` of `avail`
/// cells, null when that is the equal split. Past 10000 cells a ratio can't name
/// every cell, and rounding favors that child.
fn clampedRatio(avail: u32, need: u32, in_first: bool) ?u16 {
    // First: the smallest ratio whose rounded-up share reaches `need`.
    // Second: the largest whose share leaves it `need`.
    const r: u64 = if (in_first)
        @as(u64, need - 1) * ratio_scale / avail + 1
    else
        @as(u64, avail - need) * ratio_scale / avail;
    const scaled: u16 = @intCast(std.math.clamp(r, 1, ratio_scale - 1));
    return if (firstShare(scaled, avail) == firstShare(null, avail)) null else scaled;
}

/// The divider move, toward the end of `axis` (+1) or its start (-1), that
/// grows `pane`: +1 when it is in the first child of its nearest split on
/// `axis`, -1 in the second. +1 when it has no such split.
pub fn growDirection(nodes: []const Node, pane: []const u8, axis: Axis) i64 {
    const split = nearestSplit(nodes, pane, axis) orelse return 1;
    // Preorder: the first subtree holds every index before the second.
    for (nodes[split..], split..) |n, i| if (isTarget(n, pane))
        return if (i < nodes[split].second.?)
            1
        else
            -1;
    return 1;
}

fn nearestSplit(nodes: []const Node, pane: []const u8, axis: Axis) ?usize {
    var child = for (nodes, 0..) |n, i| {
        if (isTarget(n, pane)) break i;
    } else return null;
    // Preorder: a parent always precedes its children.
    var i = child;
    while (i > 0) {
        i -= 1;
        const n = nodes[i];
        if (n.kind != .split or (n.first.? != child and n.second.? != child)) continue;
        if (n.axis.? == axis) return i;
        child = i;
    }
    return null;
}

fn extent(nodes: []const Node, index: usize, axis: Axis, sizes: anytype) u32 {
    const n = nodes[index];
    if (n.kind == .pane) return sizes.extent(n.pane.?, axis);
    const one = extent(nodes, n.first.?, axis, sizes);
    const two = extent(nodes, n.second.?, axis, sizes);
    return if (n.axis.? == axis) one + separator(sizes, axis) + two else @max(one, two);
}

fn minExtent(nodes: []const Node, index: usize, axis: Axis, sizes: anytype) u32 {
    const n = nodes[index];
    if (n.kind == .pane) return 1;
    const one = minExtent(nodes, n.first.?, axis, sizes);
    const two = minExtent(nodes, n.second.?, axis, sizes);
    return if (n.axis.? == axis) one + separator(sizes, axis) + two else @max(one, two);
}

test "nested topology edits, collapse, empty workspace and allocation rollback" {
    const a = std.testing.allocator;
    const initial = [_]Node{.{ .kind = .pane, .pane = "p0" }};
    const split = try edit(a, &initial, "p0", .{ .kind = .pane, .pane = "p1", .axis = .cols });
    defer a.free(split);
    const nested = try edit(a, split, "p1", .{ .kind = .pane, .pane = "p2", .axis = .rows });
    defer a.free(nested);
    try std.testing.expect(valid(nested));
    try std.testing.expectEqual(@as(usize, 5), nested.len);
    const removed = try edit(a, nested, "p1", null);
    defer a.free(removed);
    try std.testing.expectEqualStrings("p2", removed[2].pane.?);
    const sole = try edit(a, removed, "p0", null);
    defer a.free(sole);
    const empty = try edit(a, sole, "p2", null);
    defer a.free(empty);
    try std.testing.expectEqual(@as(usize, 0), empty.len);
    const swapped = try replace(a, nested, "p1", "p9");
    defer a.free(swapped);
    try std.testing.expectEqual(nested.len, swapped.len);
    try std.testing.expectEqualStrings("p9", swapped[3].pane.?);
    try std.testing.expectEqualStrings("p1", nested[3].pane.?);
    try std.testing.checkAllAllocationFailures(a, allocationEdit, .{});
}

fn allocationEdit(a: std.mem.Allocator) !void {
    const old = [_]Node{.{ .kind = .pane, .pane = "p0" }};
    const result = try edit(a, &old, "p0", .{ .kind = .pane, .pane = "p1", .axis = .cols });
    defer a.free(result);
    try std.testing.expect(valid(result));
}

const TestSizes = struct {
    each: u32,

    pub fn extent(self: TestSizes, _: []const u8, _: Axis) u32 {
        return self.each;
    }
};

test "firstShare keeps equal splits and a cell for each child" {
    const expectEqual = std.testing.expectEqual;
    for ([_]u32{ 0, 1, 2, 3, 79, 80, 65535 }) |avail| try expectEqual(
        avail - avail / 2,
        firstShare(null, avail),
    );
    try expectEqual(@as(u32, 1), firstShare(1, 80));
    try expectEqual(@as(u32, 79), firstShare(9999, 80));
    try expectEqual(@as(u32, 20), firstShare(2500, 80));
}

test "growDirection: which way the divider moves to grow a pane" {
    const expectEqual = std.testing.expectEqual;
    // [p0 | [p1 / p2]]
    const nodes = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .split, .axis = .rows, .first = 3, .second = 4 },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p2" },
    };
    try expectEqual(@as(i64, 1), growDirection(&nodes, "p0", .cols));
    try expectEqual(@as(i64, -1), growDirection(&nodes, "p1", .cols));
    try expectEqual(@as(i64, 1), growDirection(&nodes, "p1", .rows));
    try expectEqual(@as(i64, -1), growDirection(&nodes, "p2", .rows));
    // No split on the axis.
    try expectEqual(@as(i64, 1), growDirection(&nodes, "p0", .rows));
}

test "moveDivider moves the nearest split on the axis and stops at the edges" {
    const expectEqual = std.testing.expectEqual;
    // p0 | (p1 over (p2 | p3)), each pane 10 cells each way.
    var nodes = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .split, .axis = .rows, .first = 3, .second = 4 },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .split, .axis = .cols, .first = 5, .second = 6 },
        .{ .kind = .pane, .pane = "p2" },
        .{ .kind = .pane, .pane = "p3" },
    };

    try std.testing.expect(valid(&nodes));
    const sizes: TestSizes = .{ .each = 10 };
    // The divider moves with the direction, whichever side the pane is on.
    const right = moveDivider(&nodes, "p0", .cols, 2, sizes).?;
    try expectEqual(@as(usize, 0), right.split);
    try expectEqual(@as(u32, 2), right.moved);
    const avail = 10 + 21;
    try expectEqual(firstShare(null, avail) + 2, firstShare(right.ratio, avail));
    try expectEqual(@as(usize, 4), moveDivider(&nodes, "p3", .cols, 1, sizes).?.split);
    // p1 has no cols split of its own, so its ancestor's divider moves.
    try expectEqual(@as(usize, 0), moveDivider(&nodes, "p1", .cols, -1, sizes).?.split);
    try expectEqual(@as(usize, 2), moveDivider(&nodes, "p3", .rows, 1, sizes).?.split);
    // Clamped at the minimum of the subtree: p2 | p3 needs three columns.
    const far = moveDivider(&nodes, "p0", .cols, 1000, sizes).?;
    try expectEqual(avail - 3, firstShare(far.ratio, avail));
    try expectEqual(avail - 3 - firstShare(null, avail), far.moved);
    nodes[0].ratio = far.ratio;
    try std.testing.expect(valid(&nodes));
    try std.testing.expect(moveDivider(&nodes, "p0", .cols, 1, sizes) == null);
    const back = moveDivider(&nodes, "p0", .cols, -1000, sizes).?;
    try expectEqual(@as(u32, 1), firstShare(back.ratio, avail));
    // Back to equal is no ratio at all.
    nodes = .{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2, .ratio = 6000 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p1" },
        nodes[3],
        nodes[4],
        nodes[5],
        nodes[6],
    };

    const even = moveDivider(nodes[0..3], "p0", .cols, -2, sizes).?;
    try expectEqual(@as(u32, 2), even.moved);
    try expectEqual(@as(u32, 10), firstShare(even.ratio, 20));
    try std.testing.expect(even.ratio == null);
    // No split on the axis, or a lone pane, moves nothing.
    const lone = [_]Node{.{ .kind = .pane, .pane = "p0" }};
    try std.testing.expect(moveDivider(&lone, "p0", .cols, 1, sizes) == null);
    try std.testing.expect(moveDivider(nodes[0..3], "p0", .rows, 1, sizes) == null);
    // Edits keep the ratios of the splits they leave alone.
    const edited = try edit(
        std.testing.allocator,
        nodes[0..3],
        "p1",
        .{ .kind = .pane, .pane = "p9", .axis = .rows },
    );

    defer std.testing.allocator.free(edited);
    try expectEqual(@as(?u16, 6000), edited[0].ratio);
    try expectEqual(@as(?u16, null), edited[2].ratio);
    var bad = nodes;
    bad[0].ratio = 0;
    try std.testing.expect(!valid(bad[0..3]));
    bad[0].ratio = 10000;
    try std.testing.expect(!valid(bad[0..3]));
}

test "moveDivider never crosses the divider against the direction, past a minimum on either side" {
    const expectEqual = std.testing.expectEqual;
    // (p0 | p2) | p1: the first child needs three columns, and has one.
    const left = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 4, .ratio = 62 },
        .{ .kind = .split, .axis = .cols, .first = 2, .second = 3 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p2" },
        .{ .kind = .pane, .pane = "p1" },
    };

    const each: TestSizes = .{ .each = 53 };
    const avail = 53 + 1 + 53 + 53;
    try expectEqual(@as(u32, 1), firstShare(62, avail));
    try std.testing.expect(moveDivider(&left, "p1", .cols, -1, each) == null);
    // Toward the minimum is allowed, a cell at a time, and short of it too.
    const up = moveDivider(&left, "p1", .cols, 1, each).?;
    try expectEqual(@as(u32, 1), up.moved);
    try expectEqual(@as(u32, 2), firstShare(up.ratio, avail));
    // The mirror: p1 | (p0 | p2), the second child with one column of three.
    const right = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2, .ratio = 9990 },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .split, .axis = .cols, .first = 3, .second = 4 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p2" },
    };

    try expectEqual(@as(u32, avail - 1), firstShare(9990, avail));
    try std.testing.expect(moveDivider(&right, "p1", .cols, 1, each) == null);
    const down = moveDivider(&right, "p1", .cols, -1, each).?;
    try expectEqual(@as(u32, 1), down.moved);
    try expectEqual(@as(u32, avail - 2), firstShare(down.ratio, avail));
    // Shrink: a tiny viewport puts both children under their minimums at once.
    const tiny: TestSizes = .{ .each = 1 };
    const small = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 4 },
        .{ .kind = .split, .axis = .cols, .first = 2, .second = 3 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p2" },
        .{ .kind = .split, .axis = .rows, .first = 5, .second = 6 },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p3" },
    };

    // avail 4 fits the minimums 3 + 1 exactly; equal gives the first child 2.
    try expectEqual(@as(u32, 2), firstShare(null, 4));
    const fits = moveDivider(&small, "p1", .cols, -1, tiny);
    try std.testing.expect(fits == null);
    const grows = moveDivider(&small, "p1", .cols, 5, tiny).?;
    try expectEqual(@as(u32, 1), grows.moved);
    try expectEqual(@as(u32, 3), firstShare(grows.ratio, 4));
}

test "moveDivider reports what the ratio reads back, past the ratio's resolution" {
    const expectEqual = std.testing.expectEqual;
    const nodes = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p1" },
    };
    const huge: TestSizes = .{ .each = 10000 };
    // A cell is less than 1/10000 of 20000, so one cell up moves nothing.
    try std.testing.expect(moveDivider(&nodes, "p0", .cols, 1, huge) == null);
    // Down, the floor lands on the next ratio it can name; moved says so.
    const back = moveDivider(&nodes, "p0", .cols, -1, huge).?;
    try expectEqual(@as(u32, 2), back.moved);
    try expectEqual(@as(u32, 9998), firstShare(back.ratio, 20000));
    const two = moveDivider(&nodes, "p0", .cols, 2, huge).?;
    try expectEqual(@as(u32, 2), two.moved);
    try expectEqual(@as(?u16, 5001), two.ratio);
    try expectEqual(@as(u32, 10002), firstShare(two.ratio, 20000));
    // Up to 10000 cells every cell has a ratio.
    const fine: TestSizes = .{ .each = 5000 };
    for ([_]i64{ -3, -1, 1, 7 }) |delta| {
        const m = moveDivider(&nodes, "p0", .cols, delta, fine).?;
        try expectEqual(@as(u32, @intCast(@abs(delta))), m.moved);
        try expectEqual(@as(i64, 5000) + delta, @as(i64, firstShare(m.ratio, 10000)));
    }
}

test "a split that would leave a child below its minimum clamps that ratio" {
    const a = std.testing.allocator;
    const expectEqual = std.testing.expectEqual;
    const sizes: TestSizes = .{ .each = 40 };
    const old = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2, .ratio = 125 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p1" },
    };

    try expectEqual(@as(u32, 1), firstShare(125, 80));
    // p0 has one column, and two panes need three: they come from p1 alone.
    const across = try editSplit(
        a,
        &old,
        "p0",
        .{ .kind = .pane, .pane = "p2", .axis = .cols },
        sizes,
    );

    defer a.free(across);
    try expectEqual(@as(u32, 3), firstShare(across[0].ratio, 80));
    // Down it needs no more columns, and p1 has plenty: the ratio stays.
    const down = try editSplit(
        a,
        &old,
        "p0",
        .{ .kind = .pane, .pane = "p2", .axis = .rows },
        sizes,
    );

    defer a.free(down);
    try expectEqual(@as(?u16, 125), down[0].ratio);
    const beside = try editSplit(
        a,
        &old,
        "p1",
        .{ .kind = .pane, .pane = "p2", .axis = .cols },
        sizes,
    );

    defer a.free(beside);
    try expectEqual(@as(?u16, 125), beside[0].ratio);
    // The mirror: the second child short of columns takes them from the first.
    var mirror = old;
    mirror[0].ratio = 9875;
    try expectEqual(@as(u32, 79), firstShare(9875, 80));
    const second = try editSplit(
        a,
        &mirror,
        "p1",
        .{ .kind = .pane, .pane = "p2", .axis = .cols },
        sizes,
    );

    defer a.free(second);
    try expectEqual(@as(u32, 77), firstShare(second[0].ratio, 80));
    // Only the ancestors that are short: an outer ratio with room stays.
    const nested = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 4, .ratio = 7000 },
        .{ .kind = .split, .axis = .cols, .first = 2, .second = 3, .ratio = 100 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p2" },
    };

    const inner = try editSplit(
        a,
        &nested,
        "p0",
        .{ .kind = .pane, .pane = "p3", .axis = .cols },
        sizes,
    );

    defer a.free(inner);
    try std.testing.expect(valid(inner));
    try expectEqual(@as(?u16, 7000), inner[0].ratio);
    // The inner split divides the 84 columns the outer ratio gives it.
    try expectEqual(@as(u32, 85), firstShare(7000, 40 * 3 + 1));
    try expectEqual(@as(u32, 3), firstShare(inner[1].ratio, 84));
    // A viewport too small for both minimums goes back to equal shares.
    const tiny = try editSplit(
        a,
        &old,
        "p0",
        .{ .kind = .pane, .pane = "p2", .axis = .cols },
        TestSizes{ .each = 1 },
    );

    defer a.free(tiny);
    try expectEqual(@as(?u16, null), tiny[0].ratio);
    // A layout nobody resized stays without ratios, clipped or not.
    var equal = old;
    equal[0].ratio = null;
    const plain = try editSplit(
        a,
        &equal,
        "p0",
        .{ .kind = .pane, .pane = "p2", .axis = .cols },
        TestSizes{ .each = 1 },
    );

    defer a.free(plain);
    try expectEqual(@as(?u16, null), plain[0].ratio);
}

/// Each pane's own size, the same on both axes.
const PaneTestSizes = struct {
    names: []const []const u8,
    cells: []const u32,

    pub fn extent(self: PaneTestSizes, pane: []const u8, _: Axis) u32 {
        for (self.names, self.cells) |name, n| if (std.mem.eql(u8, name, pane)) return n;
        unreachable;
    }
};

/// Lays the tree out top-down on `cells` columns, as a screen draws it.
fn drawCols(
    nodes: []const Node,
    index: usize,
    cells: u32,
    names: []const []const u8,
    out: []u32,
) void {
    const n = nodes[index];
    if (n.kind == .pane) {
        for (names, 0..) |name, k| if (std.mem.eql(u8, name, n.pane.?)) {
            out[k] = cells;
        };
        return;
    }
    const avail = cells -| 1;
    const share = firstShare(n.ratio, avail);
    drawCols(nodes, n.first.?, share, names, out);
    drawCols(nodes, n.second.?, avail - share, names, out);
}

test "a split clamps an ancestor without clipping panes on its other side" {
    const a = std.testing.allocator;
    const expectEqual = std.testing.expectEqual;
    // p0 | (pa | (pb | pc)) at 161 columns, ratios 62 and 9807.
    const old = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2, .ratio = 62 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .split, .axis = .cols, .first = 3, .second = 4, .ratio = 9807 },
        .{ .kind = .pane, .pane = "pa" },
        .{ .kind = .split, .axis = .cols, .first = 5, .second = 6 },
        .{ .kind = .pane, .pane = "pb" },
        .{ .kind = .pane, .pane = "pc" },
    };

    const names = [_][]const u8{ "p0", "pa", "pb", "pc", "pn" };
    var drawn: [names.len]u32 = undefined;
    drawCols(&old, 0, 161, names[0..4], drawn[0..4]);
    try std.testing.expectEqualSlices(u32, &.{ 1, 155, 1, 1 }, drawn[0..4]);
    const sizes: PaneTestSizes = .{ .names = names[0..4], .cells = drawn[0..4] };
    const split = try editSplit(
        a,
        &old,
        "p0",
        .{ .kind = .pane, .pane = "pn", .axis = .cols },
        sizes,
    );

    defer a.free(split);
    try std.testing.expect(valid(split));
    try expectEqual(@as(?u16, 9807), split[4].ratio);
    drawCols(split, 0, 161, &names, &drawn);
    // p0 and the new pane take their column each from pa; pb and pc keep theirs.
    try std.testing.expectEqualSlices(u32, &.{ 1, 153, 1, 1, 1 }, &drawn);
}

test "a split keeps the ratio of an ancestor already clipped on its other side" {
    const a = std.testing.allocator;
    const expectEqual = std.testing.expectEqual;
    // p1 | (p0 | p2): the second child needs three columns, and has one.
    const old = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2, .ratio = 9990 },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .split, .axis = .cols, .first = 3, .second = 4 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p2" },
    };

    const each: TestSizes = .{ .each = 53 };
    try expectEqual(@as(u32, 159), firstShare(9990, 160));
    // p1 has room for two panes: the clipped side is not this split's to fix.
    const across = try editSplit(
        a,
        &old,
        "p1",
        .{ .kind = .pane, .pane = "p3", .axis = .cols },
        each,
    );

    defer a.free(across);
    try expectEqual(@as(?u16, 9990), across[0].ratio);
    // Splitting the clipped side itself, down, raises no column minimum.
    const down = try editSplit(
        a,
        &old,
        "p0",
        .{ .kind = .pane, .pane = "p3", .axis = .rows },
        each,
    );

    defer a.free(down);
    try expectEqual(@as(?u16, 9990), down[0].ratio);
    // Across, it does: the clipped side takes the five columns it now needs.
    const more = try editSplit(
        a,
        &old,
        "p0",
        .{ .kind = .pane, .pane = "p3", .axis = .cols },
        each,
    );

    defer a.free(more);
    try expectEqual(@as(u32, 155), firstShare(more[0].ratio, 160));
}

test "a stashed leaf's slot puts it back where it was" {
    const a = std.testing.allocator;
    // p0 | (p1 over p2), the outer split resized.
    const nodes = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2, .ratio = 3000 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .split, .axis = .rows, .first = 3, .second = 4 },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p2" },
    };

    for ([_][]const u8{ "p0", "p1", "p2" }) |id| {
        const slot = slotOf(&nodes, id).?;
        const gone = try edit(a, &nodes, id, null);
        defer a.free(gone);
        const back = try wrap(
            a,
            gone,
            subtreeOf(gone, slot.first, slot.last).?,
            id,
            slot.axis,
            slot.before,
            slot.ratio,
        );
        defer a.free(back);
        try std.testing.expectEqual(nodes.len, back.len);
        for (nodes, back) |x, y| {
            try std.testing.expectEqual(x.kind, y.kind);
            try std.testing.expectEqual(x.ratio, y.ratio);
            if (x.kind == .pane) try std.testing.expectEqualStrings(x.pane.?, y.pane.?);
        }
    }

    const lone = [_]Node{.{ .kind = .pane, .pane = "p0" }};
    try std.testing.expect(slotOf(&lone, "p0") == null);
    try std.testing.expect(subtreeOf(&nodes, "p1", "p9") == null);
    const sole = try wrap(a, &.{}, 0, "p3", .cols, false, null);
    defer a.free(sole);
    try std.testing.expectEqualStrings("p3", sole[0].pane.?);
}

test "autoSplit splits the largest leaf along its longer side" {
    const expectEqual = std.testing.expectEqual;
    try expectEqual(@as(?AutoSplit, null), autoSplit(&.{}));
    // One wide pane splits side by side; a tall one, one above the other.
    try expectEqual(
        AutoSplit{ .index = 0, .axis = .cols },
        autoSplit(&.{.{ .cols = 200, .rows = 50 }}).?,
    );
    try expectEqual(
        AutoSplit{ .index = 0, .axis = .rows },
        autoSplit(&.{.{ .cols = 99, .rows = 50 }}).?,
    );
    // A cell is twice as tall as wide: 100x50 is square, so it splits cols.
    try expectEqual(Axis.cols, longerSide(.{ .cols = 100, .rows = 50 }));
    // The largest wins; the first of equals.
    try expectEqual(
        AutoSplit{ .index = 1, .axis = .rows },
        autoSplit(
            &.{
                .{ .cols = 100, .rows = 24 },
                .{ .cols = 99, .rows = 50 },
                .{ .cols = 50, .rows = 24 },
            },
        ).?,
    );
    try expectEqual(
        @as(usize, 0),
        autoSplit(&.{ .{ .cols = 80, .rows = 24 }, .{ .cols = 80, .rows = 24 } }).?.index,
    );
}

test "flip turns the split holding a pane between cols and rows, keeping its ratio" {
    const a = std.testing.allocator;
    const sizes: TestSizes = .{ .each = 40 };
    const initial = [_]Node{.{ .kind = .pane, .pane = "p0" }};
    try std.testing.expectEqual(@as(?[]Node, null), try flip(a, &initial, "p0", sizes));
    const split = try edit(
        a,
        &initial,
        "p0",
        .{ .kind = .pane, .pane = "p1", .axis = .cols, .ratio = 3000 },
    );
    defer a.free(split);
    const nested = try edit(a, split, "p1", .{ .kind = .pane, .pane = "p2", .axis = .cols });
    defer a.free(nested);
    const once = (try flip(a, nested, "p2", sizes)).?;
    defer a.free(once);
    try std.testing.expect(valid(once));
    try std.testing.expectEqual(Axis.cols, once[0].axis.?);
    try std.testing.expectEqual(Axis.rows, once[2].axis.?);
    const outer = (try flip(a, once, "p0", sizes)).?;
    defer a.free(outer);
    try std.testing.expectEqual(Axis.rows, outer[0].axis.?);
    try std.testing.expectEqual(@as(?u16, 3000), outer[0].ratio);
    const back = (try flip(a, outer, "p0", sizes)).?;
    defer a.free(back);
    try std.testing.expectEqual(Axis.cols, back[0].axis.?);
    try std.testing.expectEqual(@as(?[]Node, null), try flip(a, nested, "p9", sizes));
}

test "flip clamps the ratio so both sides keep their minimum on the new axis" {
    const a = std.testing.allocator;
    const expectEqual = std.testing.expectEqual;
    const sizes: TestSizes = .{ .each = 40 };
    // p0 over p1 beside p2, the stack one column wide: stacked, it needs three rows.
    const short_first = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 4, .ratio = 125 },
        .{ .kind = .split, .axis = .rows, .first = 2, .second = 3 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p2" },
    };

    const one = (try flip(a, &short_first, "p2", sizes)).?;
    defer a.free(one);
    try expectEqual(Axis.rows, one[0].axis.?);
    try expectEqual(@as(u32, 3), firstShare(one[0].ratio, 80));
    // The mirror: the second side short takes rows from the first.
    const short_second = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2, .ratio = 9875 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .split, .axis = .rows, .first = 3, .second = 4 },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p2" },
    };

    const two = (try flip(a, &short_second, "p0", sizes)).?;
    defer a.free(two);
    try expectEqual(@as(u32, 77), firstShare(two[0].ratio, 80));
    // Room on both sides: the ratio stays.
    var roomy = short_first;
    roomy[0].ratio = 3000;
    const three = (try flip(a, &roomy, "p2", sizes)).?;
    defer a.free(three);
    try expectEqual(@as(?u16, 3000), three[0].ratio);
    // Too few cells for both minimums: back to equal.
    const tiny = (try flip(a, &short_first, "p2", TestSizes{ .each = 1 })).?;
    defer a.free(tiny);
    try expectEqual(@as(?u16, null), tiny[0].ratio);
    // A side by side pair one row high, stacked, needs three rows: the
    // split above gives them from its other child.
    const outer = [_]Node{
        .{ .kind = .split, .axis = .rows, .first = 1, .second = 4, .ratio = 125 },
        .{ .kind = .split, .axis = .cols, .first = 2, .second = 3 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p2" },
    };

    const four = (try flip(a, &outer, "p0", sizes)).?;
    defer a.free(four);
    try std.testing.expect(valid(four));
    try expectEqual(Axis.rows, four[1].axis.?);
    try expectEqual(@as(u32, 3), firstShare(four[0].ratio, 80));
}

test "separators of more than one cell count in minimums, clamping and resize" {
    const expectEqual = std.testing.expectEqual;
    const Wide = struct {
        sep: u32,

        pub fn separator(self: @This(), _: Axis) u32 {
            return self.sep;
        }

        pub fn extent(_: @This(), _: []const u8, _: Axis) u32 {
            return 20;
        }
    };

    // p0 | (p1 | p2)
    const nodes = [_]Node{
        .{ .kind = .split, .axis = .cols, .first = 1, .second = 2 },
        .{ .kind = .pane, .pane = "p0" },
        .{ .kind = .split, .axis = .cols, .first = 3, .second = 4 },
        .{ .kind = .pane, .pane = "p1" },
        .{ .kind = .pane, .pane = "p2" },
    };

    // A pane keeps one cell inside its frame; the inner split holds a separator.
    try expectEqual(@as(u32, 3), minExtent(&nodes, 2, .cols, Wide{ .sep = 1 }));
    try expectEqual(@as(u32, 6), minExtent(&nodes, 2, .cols, Wide{ .sep = 4 }));
    try expectEqual(@as(u32, 11), minExtent(&nodes, 0, .cols, Wide{ .sep = 4 }));
    // The cells of the whole tree: three 20-cell panes and two separators.
    try expectEqual(@as(u32, 68), extent(&nodes, 0, .cols, Wide{ .sep = 4 }));

    // Moving the outer divider right as far as it goes leaves the second child its minimum.
    const far = moveDivider(&nodes, "p0", .cols, 1000, Wide{ .sep = 4 }).?;
    // The two children share 20 + 44 cells and the second keeps 6: p0 gets 58 of 64, from 32.
    try expectEqual(@as(u32, 26), far.moved);
    try expectEqual(@as(u32, 58), firstShare(far.ratio, 64));
    // With one-cell separators it keeps 3 of 61.
    const one = moveDivider(&nodes, "p0", .cols, 1000, Wide{ .sep = 1 }).?;
    try expectEqual(@as(u32, 58), firstShare(one.ratio, 61));
}
