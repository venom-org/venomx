//! `workspace.apply` builds a workspace from a declarative split tree in one call;
//! `pane.swap` exchanges two tiled panes of a workspace; `pane.flip` turns the
//! split holding a tiled pane between side by side and stacked.
//!
//! A tree node is a split `{axis, ratio?, children: [first, second]}` or a
//! leaf `{argv, program?, cwd?, env?, env_unset?, tags?, on_exit?, stash?, restore?,
//! restore_env?}`. Filling an existing workspace, the first leaf is `{pane}`: the workspace's lone
//! tiled pane. The workspace is built leaf by leaf, each new leaf wrapping the
//! subtree of the split's first child; stashed leaves are stashed at the end,
//! so they remember their slot for `pane.show`.

const std = @import("std");
const proto = @import("proto");
const layout = @import("../core/root.zig").layout;
const stash = @import("stash.zig");
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Workspace = product_mod.Workspace;
const Session = product_mod.Session;
const Batch = product_mod.Batch;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const eq = std.mem.eql;

pub const max_leaves = 32;

/// A leaf of the tree, in leaf order (depth first, first child first). Every
/// leaf but the first joins the workspace after the subtree spanning leaves
/// `first` to `last`, under a new split on `axis` with `ratio`.
pub const Leaf = struct {
    spec: ObjectMap,
    path: []const u8,
    stash: bool,
    first: usize = 0,
    last: usize = 0,
    axis: layout.Axis = .cols,
    ratio: ?u16 = null,
};

pub const Invalid = struct { path: []const u8, reason: []const u8 };

const Join = struct {
    first: usize = 0,
    last: usize = 0,
    axis: layout.Axis = .cols,
    ratio: ?u16 = null,
};

const Span = struct { first: usize, last: usize };

/// The leaves of `tree` with how each joins the workspace, or why it is invalid.
pub fn plan(a: std.mem.Allocator, tree: Value, leaves: *std.ArrayList(Leaf)) !?Invalid {
    var span: Span = undefined;
    return walk(a, tree, "", .{}, leaves, &span);
}

fn walk(
    a: std.mem.Allocator,
    v: Value,
    path: []const u8,
    join: Join,
    leaves: *std.ArrayList(Leaf),
    span: *Span,
) !?Invalid {
    if (v != .object) return .{ .path = path, .reason = "object" };
    const o = v.object;
    const argv = o.get("argv");
    const pane = o.get("pane");
    if (o.get("children")) |ch| {
        if (argv != null or pane != null) return .{ .path = path, .reason = "exclusive" };
        if (ch != .array or ch.array.items.len != 2) return .{ .path = path, .reason = "children" };
        const axis_v = o.get("axis") orelse return .{ .path = path, .reason = "axis" };
        const axis = std.meta.stringToEnum(
            layout.Axis,
            if (axis_v == .string) axis_v.string else "",
        ) orelse return .{ .path = path, .reason = "axis" };
        const ratio: ?u16 = if (o.get("ratio")) |r| blk: {
            if (r != .integer or !layout.validRatio(@intCast(@max(r.integer, 0))))
                return .{ .path = path, .reason = "ratio" };
            break :blk @intCast(r.integer);
        } else null;
        var one: Span = undefined;
        if (try walk(a, ch.array.items[0], try child(a, path, 0), join, leaves, &one)) |x| return x;
        var two: Span = undefined;
        if (try walk(
            a,
            ch.array.items[1],
            try child(a, path, 1),
            .{ .first = one.first, .last = one.last, .axis = axis, .ratio = ratio },
            leaves,
            &two,
        )) |x| return x;
        span.* = .{ .first = one.first, .last = two.last };
        return null;
    }

    if (o.get("axis") != null or o.get("ratio") != null)
        return .{ .path = path, .reason = "misplaced" };
    if (argv != null and pane != null) return .{ .path = path, .reason = "exclusive" };
    if (argv == null and pane == null) return .{ .path = path, .reason = "argv" };
    // Only the first leaf names the workspace's existing pane.
    if (pane != null and leaves.items.len != 0) return .{ .path = path, .reason = "pane" };
    if (leaves.items.len == max_leaves) return .{ .path = path, .reason = "count" };
    const stashed = if (o.get("stash")) |x| x == .bool and x.bool else false;
    try leaves.append(
        a,
        .{
            .spec = o,
            .path = path,
            .stash = stashed,
            .first = join.first,
            .last = join.last,
            .axis = join.axis,
            .ratio = join.ratio,
        },
    );

    span.* = .{ .first = leaves.items.len - 1, .last = leaves.items.len - 1 };
    return null;
}

fn child(a: std.mem.Allocator, path: []const u8, i: usize) ![]const u8 {
    return if (path.len == 0)
        std.fmt.allocPrint(a, "{d}", .{i})
    else
        std.fmt.allocPrint(a, "{s}.{d}", .{ path, i });
}

/// One leaf's spawn params: the leaf's process fields and the call's size and name.
fn leafParams(a: std.mem.Allocator, top: ObjectMap, spec: ObjectMap) !ObjectMap {
    var out: ObjectMap = .empty;
    for ([_][]const u8{ "name", "cols", "rows" }) |k| if (top.get(k)) |v| try out.put(a, k, v);
    for ([_][]const u8{
        "argv",
        "program",
        "cwd",
        "env",
        "env_unset",
        "tags",
        "on_exit",
        "restore",
        "restore_env",
    }) |k| if (spec.get(k)) |v| try out.put(a, k, v);
    return out;
}

pub fn call(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    const sid = c.str("session");
    const wid = c.str("workspace");
    if ((sid == null) == (wid == null)) return c.fail(
        "invalid_params.target",
        "give exactly one of session or workspace",
        .{ .param = "session", .reason = if (sid == null) "missing" else "exclusive" },
    );
    var session: *Session = undefined;
    var workspace: ?*Workspace = null;
    if (sid) |id| {
        if (!try p.admit(c, .spawn, .{ .kind = "session", .id = id })) return;
        session = p.session(id) orelse return c.fail(
            "not_found.session",
            "no such session",
            struct {}{},
        );
    } else {
        if (!try p.admit(c, .spawn, .{ .kind = "workspace", .id = wid.? })) return;
        workspace = p.workspace(wid.?) orelse return c.fail(
            "not_found.workspace",
            "no such workspace",
            struct {}{},
        );
        session = workspace.?.session;
        if (workspace.?.sealed > 0)
            return c.fail("conflict.removing", "the workspace is being removed", null);
    }
    if (session.sealed > 0)
        return c.fail("conflict.removing", "the session is being removed", null);
    var leaves: std.ArrayList(Leaf) = .empty;
    if (try plan(a, proto.json.get(c.params, "tree").?, &leaves)) |bad| return c.fail(
        "invalid_params.tree",
        "invalid layout tree",
        .{ .param = "tree", .path = bad.path, .reason = bad.reason },
    );
    const first = leaves.items[0].spec.get("pane");
    if (workspace) |w| {
        const keep = first orelse return c.fail(
            "conflict.not_empty",
            "the workspace has a pane: name it as the tree's first leaf, {\"pane\": id}",
            .{ .workspace = w.id },
        );
        if (keep != .string or w.nodes.len != 1 or !eq(u8, w.nodes[0].pane.?, keep.string))
            return c.fail(
                "conflict.not_empty",
                "the workspace must hold exactly one tiled pane, named by the tree's first leaf",
                .{ .workspace = w.id },
            );
    } else if (first != null)
        return c.fail(
            "invalid_params.tree",
            "invalid layout tree",
            .{ .param = "tree", .path = leaves.items[0].path, .reason = "pane" },
        );

    const ids = try a.alloc([]const u8, leaves.items.len);
    const saved = c.params;
    for (leaves.items, 0..) |leaf, i| {
        if (i == 0) if (first) |keep| {
            ids[0] = keep.string;
            continue;
        };
        var apply: Product.Apply = .{
            .workspace = workspace,
            .axis = leaf.axis,
            .ratio = leaf.ratio,
        };
        if (workspace) |w| apply.at = layout.subtreeOf(w.nodes, ids[leaf.first], ids[leaf.last]).?;
        c.params = .{ .object = try leafParams(a, saved.object, leaf.spec) };
        var created: ?[]const u8 = null;
        try p.spawn(c, .{ .session = session, .target = .{ .apply = apply }, .created = &created });
        // A leaf that failed answered the call, which has ended; the panes
        // already made stay.
        ids[i] = created orelse return;
        c.params = saved;
        if (workspace == null) workspace = p.pane(ids[i]).?.workspace;
    }
    for (leaves.items, ids) |leaf, id| if (leaf.stash) {
        const x = p.pane(id).?;
        if (x.layer == .tile) try stash.commit(p, null, a, x, false);
    };
    const Entry = struct { path: []const u8, pane: []const u8, stashed: ?bool };
    const out = try a.alloc(Entry, leaves.items.len);
    for (leaves.items, ids, out) |leaf, id, *e| e.* = .{
        .path = leaf.path,
        .pane = id,
        .stashed = if (leaf.stash) true else null,
    };
    return c.ok(.{ .workspace = workspace.?.id, .session = session.id, .panes = out });
}

/// `pane.swap`: `pane` and `with` exchange places in their workspace's tree.
pub fn paneSwap(p: *Product, c: *proto.Call, pane: *Pane) !void {
    const w = pane.workspace orelse return c.fail(
        "conflict.layer",
        "a drawer or global popup is in no workspace",
        .{ .layer = @tagName(pane.layer) },
    );

    if (!try c.authorize(.write, .{ .kind = "workspace", .id = w.id })) return;
    const other = p.pane(c.str("with").?) orelse return c.fail(
        "not_found.pane",
        "no such pane",
        .{ .param = "with" },
    );

    if (other.workspace != w)
        return c.fail(
            "conflict.workspace",
            "the panes are in different workspaces",
            .{ .workspace = w.id },
        );

    if (pane.layer != .tile or
        other.layer != .tile) return c.fail(
        "conflict.layer",
        "only tiled panes swap",
        .{ .layer = @tagName(if (pane.layer != .tile) pane.layer else other.layer) },
    );

    if (pane.sealed > 0 or other.sealed > 0 or w.sealed > 0)
        return c.fail("conflict.removing", "a pane or the workspace is being removed", null);
    if (w.revision == proto.events.max_seq) return error.Overflow;
    const nodes = (try layout.swap(p.a, w.nodes, pane.id, other.id)).?;
    var keep = false;
    defer if (!keep) p.a.free(nodes);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(c.arena(), "workspace", w.id),
        "workspace.layout_changed",
        .{ .workspace = w.id, .session = w.session.id, .revision = w.revision + 1, .nodes = nodes },
    );

    try batch.reserve();
    try c.ok(.{ .workspace = w.id, .revision = w.revision + 1 });
    keep = true;
    p.a.free(w.nodes);
    w.nodes = nodes;
    w.revision += 1;
    batch.commit();
}

/// `pane.flip`: the split holding `pane` swaps its axis, its ratio kept
/// unless a side would fall below its minimum on the new axis.
pub fn paneFlip(p: *Product, c: *proto.Call, pane: *Pane) !void {
    const w = pane.workspace orelse return c.fail(
        "conflict.layer",
        "a drawer or global popup is in no workspace",
        .{ .layer = @tagName(pane.layer) },
    );

    if (!try c.authorize(.write, .{ .kind = "workspace", .id = w.id })) return;
    if (pane.layer != .tile)
        return c.fail(
            "conflict.layer",
            "only tiled panes flip",
            .{ .layer = @tagName(pane.layer) },
        );

    if (pane.sealed > 0 or w.sealed > 0)
        return c.fail("conflict.removing", "the pane or the workspace is being removed", null);
    if (w.revision == proto.events.max_seq) return error.Overflow;
    const nodes = (try layout.flip(
        p.a,
        w.nodes,
        pane.id,
        Product.PaneSizes{ .product = p },
    )) orelse return c.fail(
        "conflict.no_split",
        "the pane is its workspace's only tiled pane",
        null,
    );

    var keep = false;
    defer if (!keep) p.a.free(nodes);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(c.arena(), "workspace", w.id),
        "workspace.layout_changed",
        .{ .workspace = w.id, .session = w.session.id, .revision = w.revision + 1, .nodes = nodes },
    );

    try batch.reserve();
    try c.ok(.{ .workspace = w.id, .revision = w.revision + 1 });
    keep = true;
    p.a.free(w.nodes);
    w.nodes = nodes;
    w.revision += 1;
    batch.commit();
}

test "a tree plans leaves that rebuild it by wrapping" {
    const a = std.testing.allocator;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const aa = arena.allocator();
    // (L0 | (L1 over L2)) over L3, with ratios.
    const json =
        \\{"axis":"rows","ratio":7000,"children":[
        \\  {"axis":"cols","ratio":3000,"children":[{"argv":["a"]},{"axis":"rows","children":[{"argv":["b"]},{"argv":["c"],"stash":true}]}]},
        \\  {"argv":["d"]}]}
    ;

    const tree = try std.json.parseFromSliceLeaky(Value, aa, json, .{});
    var leaves: std.ArrayList(Leaf) = .empty;
    try std.testing.expect(try plan(aa, tree, &leaves) == null);
    try std.testing.expectEqual(@as(usize, 4), leaves.items.len);
    try std.testing.expectEqualStrings("0.1.1", leaves.items[2].path);
    try std.testing.expect(leaves.items[2].stash);
    const ids = [_][]const u8{ "L0", "L1", "L2", "L3" };
    var nodes: []layout.Node = try aa.dupe(layout.Node, &.{.{ .kind = .pane, .pane = ids[0] }});
    for (leaves.items[1..], 1..) |leaf, i| {
        nodes = try layout.wrap(
            aa,
            nodes,
            layout.subtreeOf(nodes, ids[leaf.first], ids[leaf.last]).?,
            ids[i],
            leaf.axis,
            false,
            leaf.ratio,
        );
    }

    const expected = [_]layout.Node{
        .{ .kind = .split, .axis = .rows, .first = 1, .second = 6, .ratio = 7000 },
        .{ .kind = .split, .axis = .cols, .first = 2, .second = 3, .ratio = 3000 },
        .{ .kind = .pane, .pane = "L0" },
        .{ .kind = .split, .axis = .rows, .first = 4, .second = 5 },
        .{ .kind = .pane, .pane = "L1" },
        .{ .kind = .pane, .pane = "L2" },
        .{ .kind = .pane, .pane = "L3" },
    };

    try std.testing.expectEqual(expected.len, nodes.len);
    for (expected, nodes) |x, y| {
        try std.testing.expectEqual(x.kind, y.kind);
        try std.testing.expectEqual(x.ratio, y.ratio);
        try std.testing.expectEqual(x.first, y.first);
        if (x.kind == .pane) try std.testing.expectEqualStrings(x.pane.?, y.pane.?);
    }

    // Bad shapes name their path.
    for ([_][2][]const u8{
        .{ "{\"axis\":\"cols\",\"children\":[{\"argv\":[\"a\"]}]}", "children" },
        .{ "{\"children\":[{\"argv\":[\"a\"]},{\"argv\":[\"b\"]}]}", "axis" },
        .{ "{\"axis\":\"cols\",\"children\":[{\"argv\":[\"a\"]},{\"pane\":\"p1\"}]}", "pane" },
        .{ "{\"ratio\":5000,\"argv\":[\"a\"]}", "misplaced" },
        .{ "{}", "argv" },
    }) |case| {
        var none: std.ArrayList(Leaf) = .empty;
        const bad = (try plan(
            aa,
            try std.json.parseFromSliceLeaky(Value, aa, case[0], .{}),
            &none,
        )).?;
        try std.testing.expectEqualStrings(case[1], bad.reason);
    }
}
