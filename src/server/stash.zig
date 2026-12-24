//! Stash: a tiled pane hidden from its workspace's split tree while its process
//! keeps running. Shared state, like the layout: every screen sees a stashed
//! pane as hidden. The pane remembers its slot (the subtree it shared a split
//! with), so `pane.show` puts it back in place, or splits the workspace's largest
//! pane when that subtree is gone. Its PTY keeps its size, and its attention
//! still counts. A float stashes too: it keeps its float geometry and shows
//! again as a float, on top.

const std = @import("std");
const proto = @import("proto");
const layout = @import("../core/root.zig").layout;
const floats = @import("floats.zig");
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Batch = product_mod.Batch;
const eq = std.mem.eql;

/// A slot whose leaf IDs are owned by the pane.
pub fn own(a: std.mem.Allocator, slot: layout.Slot) !*layout.Slot {
    const first = try a.dupe(u8, slot.first);
    errdefer a.free(first);
    const last = try a.dupe(u8, slot.last);
    errdefer a.free(last);
    const out = try a.create(layout.Slot);
    out.* = slot;
    out.first = first;
    out.last = last;
    return out;
}

pub fn free(a: std.mem.Allocator, slot: *layout.Slot) void {
    a.free(slot.first);
    a.free(slot.last);
    a.destroy(slot);
}

/// `pane.stash` and `pane.show`.
pub fn call(p: *Product, c: *proto.Call, pane: *Pane) !void {
    const w = pane.workspace orelse return c.fail(
        "conflict.layer",
        "popups and drawers don't stash",
        .{ .layer = @tagName(pane.layer) },
    );
    if (!try c.authorize(.write, .{ .kind = "workspace", .id = w.id })) return;
    const show = eq(u8, c.verb.name, "pane.show");
    if (pane.layer == .popup or pane.layer == .drawer)
        return c.fail(
            "conflict.layer",
            "popups and drawers don't stash",
            .{ .layer = @tagName(pane.layer) },
        );
    // Already in the state asked for: nothing changes.
    if ((pane.layer == .stash) != show)
        return c.ok(.{ .pane = pane.id, .workspace = w.id, .stashed = !show });
    if (pane.sealed > 0 or w.sealed > 0)
        return c.fail("conflict.removing", "the pane or its workspace is being removed", null);
    return commit(p, c, c.arena(), pane, show);
}

/// Stash or show `pane`, answering `c` when given. The caller has checked
/// that the pane is tiled or a float (or stashed) and not being removed.
pub fn commit(p: *Product, c: ?*proto.Call, a: std.mem.Allocator, pane: *Pane, show: bool) !void {
    if (pane.float != null) return commitFloat(p, c, a, pane, show);
    const w = pane.workspace.?;
    if (w.revision == proto.events.max_seq) return error.Overflow;
    var slot: ?*layout.Slot = null;
    defer if (slot) |x| free(p.a, x);
    const nodes = if (show) try placeBack(p, pane) else blk: {
        if (layout.slotOf(w.nodes, pane.id)) |x| slot = try own(p.a, x);
        break :blk try layout.edit(p.a, w.nodes, pane.id, null);
    };

    var keep = false;
    defer if (!keep) p.a.free(nodes);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    const pres = try Product.resourceName(a, "pane", pane.id);
    const order = p.last_stash + 1;
    const layout_changed = .{
        .workspace = w.id,
        .session = w.session.id,
        .revision = w.revision + 1,
        .nodes = nodes,
    };

    if (show) {
        try batch.append(
            try Product.resourceName(a, "workspace", w.id),
            "workspace.layout_changed",
            layout_changed,
        );
        try batch.append(pres, "pane.shown", .{ .pane = pane.id, .workspace = w.id });
    } else {
        try batch.append(
            pres,
            "pane.stashed",
            .{ .pane = pane.id, .workspace = w.id, .stash_order = order },
        );
        try batch.append(
            try Product.resourceName(a, "workspace", w.id),
            "workspace.layout_changed",
            layout_changed,
        );
    }

    try batch.reserve();
    if (c) |x| try x.ok(.{ .pane = pane.id, .workspace = w.id, .stashed = !show });
    keep = true;
    p.a.free(w.nodes);
    w.nodes = nodes;
    w.revision += 1;
    std.mem.swap(?*layout.Slot, &slot, &pane.slot);
    pane.layer = if (show) .tile else .stash;
    if (!show) setOrder(p, pane, order);
    batch.commit();
}

/// Records that `pane` was stashed as number `order`, the last so far.
pub fn setOrder(p: *Product, pane: *Pane, order: u64) void {
    pane.stash_order = order;
    p.last_stash = @max(p.last_stash, order);
}

/// A float leaves its workspace's tree alone: stashed, it keeps its geometry;
/// shown, it is a float again, raised to the top.
fn commitFloat(p: *Product, c: ?*proto.Call, a: std.mem.Allocator, pane: *Pane, show: bool) !void {
    const w = pane.workspace.?;
    const f = pane.float.?;
    const z = p.floats.next_z + 1;
    const order = p.last_stash + 1;
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    const pres = try Product.resourceName(a, "pane", pane.id);
    if (show) {
        var wire = try f.wire(a);
        wire.z = z;
        try batch.append(
            pres,
            "pane.shown",
            .{
                .pane = pane.id,
                .workspace = w.id,
                .session = w.session.id,
                .layer = "float",
                .float = wire,
            },
        );
    } else try batch.append(
        pres,
        "pane.stashed",
        .{ .pane = pane.id, .workspace = w.id, .layer = "float", .stash_order = order },
    );

    try batch.reserve();
    if (c) |x| try x.ok(.{ .pane = pane.id, .workspace = w.id, .stashed = !show });
    if (show) {
        f.z = z;
        p.floats.next_z = z;
    }

    pane.layer = if (show) .float else .stash;
    if (!show) setOrder(p, pane, order);
    batch.commit();
}

/// The workspace's tree with `pane` back in its slot: next to the smallest
/// subtree holding the slot's leaves, or, when they are gone, split from the
/// workspace's largest tiled pane.
fn placeBack(p: *Product, pane: *Pane) ![]layout.Node {
    const nodes = pane.workspace.?.nodes;
    if (nodes.len == 0) return p.a.dupe(layout.Node, &.{.{ .kind = .pane, .pane = pane.id }});
    if (pane.slot) |s| {
        const first = if (p.pane(s.first) != null) s.first else s.last;
        const last = if (p.pane(s.last) != null) s.last else s.first;
        if (layout.subtreeOf(nodes, first, last)) |at| return layout.wrap(
            p.a,
            nodes,
            at,
            pane.id,
            s.axis,
            s.before,
            s.ratio,
        );
    }

    var found: std.ArrayList(*Pane) = .empty;
    defer found.deinit(p.a);
    var leaves: std.ArrayList(layout.Leaf) = .empty;
    defer leaves.deinit(p.a);
    for (nodes) |n| if (n.kind == .pane) {
        const x = p.pane(n.pane.?) orelse continue;
        try found.append(p.a, x);
        try leaves.append(p.a, floats.leafOf(x));
    };

    const pick = layout.autoSplit(leaves.items) orelse return p.a.dupe(layout.Node, nodes);
    return layout.editSplit(
        p.a,
        nodes,
        found.items[pick.index].id,
        .{ .kind = .pane, .pane = pane.id, .axis = pick.axis },
        Product.PaneSizes{ .product = p },
    );
}

/// The stashed panes of `w`, for `workspace.get`.
pub fn workspaceStashed(
    a: std.mem.Allocator,
    p: *Product,
    w: *const product_mod.Workspace,
) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (p.panes.items) |x| if (!x.removed and
        x.workspace == w and
        x.layer == .stash) try out.append(a, x.id);
    return out.items;
}

test "a pane removed while stashed frees its slot when its record is swept" {
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    try d.ok(&d.owner, "pane.stash", "{\"pane\":\"p1\"}");
    const pane = d.product.pane("p1").?;
    try std.testing.expect(pane.slot != null);
    pane.pane.status = .{ .code = 0 };
    try d.ok(&d.owner, "pane.remove", "{\"pane\":\"p1\"}");
    // Two newer events push the removal out of retention; the record goes.
    d.events.limits.count = 2;
    try d.ok(&d.owner, "session.create", "{}");
    try d.ok(&d.owner, "session.create", "{}");
    try d.product.tick();
    try std.testing.expectEqual(@as(usize, 0), d.product.removedRecords());
}
