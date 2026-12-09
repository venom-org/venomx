//! `pane.move`: a pane goes to another workspace, of its own session or of
//! another one. A tiled pane is tiled there by the dwindle rule, as
//! `pane.open` places a new one; a float keeps its geometry. A workspace
//! number nobody uses is created. The workspace the pane leaves goes when
//! the move empties it and no screen shows it, and a session whose last
//! pane leaves ends (unless it was made on_empty=keep).

const std = @import("std");
const proto = @import("proto");
const fail = @import("../core/root.zig").error_text.fail;
const floats = @import("floats.zig");
const screens = @import("screens.zig");
const layout = @import("../core/root.zig").layout;
const pane_open = @import("pane_open.zig");
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Workspace = product_mod.Workspace;
const Session = product_mod.Session;
const Batch = product_mod.Batch;
const Node = layout.Node;

pub fn call(p: *Product, c: *proto.Call, pane: *Pane) !void {
    const a = c.arena();
    const from = pane.workspace orelse return c.fail(
        "conflict.layer",
        "a drawer or global popup is in no workspace",
        .{ .layer = @tagName(pane.layer) },
    );
    if (!try c.authorize(.write, .{ .kind = "workspace", .id = from.id })) return;
    if (pane.layer == .popup or pane.layer == .drawer)
        return c.fail(
            "conflict.layer",
            "popups and drawers cannot be moved",
            .{ .layer = @tagName(pane.layer) },
        );
    if (pane.layer == .stash)
        return c.fail("conflict.stashed", "the pane is stashed; show it first", null);
    if (pane.sealed > 0 or from.sealed > 0 or from.session.sealed > 0 or p.inOp(pane))
        return fail(c, "conflict.removing");
    // The target: a workspace id, or a number in the given session (default
    // the pane's own).
    const wanted = c.str("workspace").?;
    const by_id = p.workspace(wanted);
    const s: *Session = if (c.str("session")) |sid|
        p.session(sid) orelse return fail(c, "not_found.session")
    else if (by_id) |w| w.session else from.session;
    if (by_id) |w| if (w.session != s) return fail(c, "not_found.workspace");
    const number: ?u32 = if (by_id == null)
        pane_open.numberOf(wanted) orelse return fail(c, "not_found.workspace")
    else
        null;
    const existing: ?*Workspace = by_id orelse p.byNumber(s, number.?);
    if (existing == from)
        return c.ok(
            .{
                .pane = pane.id,
                .workspace = from.id,
                .session = s.id,
                .number = from.number,
                .created = false,
            },
        );
    // Writing the target: the workspace, or the session it is created in.
    if (!try c.authorize(
        .write,
        if (existing) |w|
            .{ .kind = "workspace", .id = w.id }
        else
            .{ .kind = "session", .id = s.id },
    )) return;
    if (s.sealed > 0) return fail(c, "conflict.removing");
    if (existing) |w| if (w.sealed > 0 or p.inOpWorkspace(w)) return fail(c, "conflict.removing");
    const tile = pane.layer == .tile;
    if (tile and from.revision == proto.events.max_seq) return error.Overflow;
    if (existing) |w| if (tile and w.revision == proto.events.max_seq) return error.Overflow;

    var committed = false;
    // The split trees after the move: the source without the pane, the
    // target with it (the dwindle rule's pick split, or its only tile).
    const from_nodes: ?[]Node = if (tile) try layout.edit(p.a, from.nodes, pane.id, null) else null;
    defer if (!committed) if (from_nodes) |n| p.a.free(n);
    const to_nodes: []Node = if (!tile)
        (if (existing) |w| w.nodes else try p.a.alloc(Node, 0))
    else if (existing) |w|
        (if (try pane_open.pick(p, a, w)) |x|
            try layout.editSplit(
                p.a,
                w.nodes,
                x.id,
                .{ .kind = .pane, .pane = pane.id, .axis = floats.autoAxis(x) },
                Product.PaneSizes{ .product = p },
            )
        else
            try p.a.dupe(
                Node,
                &.{.{ .kind = .pane, .pane = pane.id }},
            ))
    else
        try p.a.dupe(Node, &.{.{ .kind = .pane, .pane = pane.id }});
    defer if (!committed and (tile or existing == null)) p.a.free(to_nodes);
    // A new workspace for an unused number.
    if (existing == null) try p.workspaces.ensureUnusedCapacity(p.a, 1);
    const created: ?*Workspace = if (existing == null) try p.a.create(Workspace) else null;
    defer if (!committed) if (created) |w| p.a.destroy(w);
    const wid = if (existing) |w| w.id else try p.allocateId('w', &p.next_workspace);
    defer if (!committed and existing == null) p.a.free(wid);
    // What the move leaves behind: an empty workspace no screen shows goes
    // unless it is the last of a session the pane leaves, and the session's
    // last pane leaving an on_empty=remove session ends it.
    var from_empty = (if (from_nodes) |n| n.len else from.nodes.len) == 0;
    if (from_empty) for (p.panes.items) |x| if (x != pane and !x.removed and x.workspace == from) {
        from_empty = false;
        break;
    };
    const ends = s != from.session and from_empty and p.sessionEnds(from.session, &.{}, pane);
    const from_gone = ends or
        (from_empty and !screens.shown(p, from) and (s == from.session or p.workspacesLeft(
            from.session,
            &.{from},
        )));

    var batch = try Batch.init(p.events);
    defer batch.deinit();
    const wres = try Product.resourceName(a, "workspace", wid);
    if (existing == null)
        try batch.append(
            wres,
            "workspace.created",
            .{
                .workspace = wid,
                .session = s.id,
                .name = "",
                .number = number.?,
                .revision = @as(u64, 1),
                .nodes = to_nodes,
            },
        );
    try batch.append(
        try Product.resourceName(a, "pane", pane.id),
        "pane.moved",
        .{ .pane = pane.id, .session = s.id, .from_workspace = from.id, .to_workspace = wid },
    );
    // A float's screens follow it by its `pane.placed`.
    if (pane.float) |f| try batch.append(
        try Product.resourceName(a, "pane", pane.id),
        "pane.placed",
        .{
            .pane = pane.id,
            .workspace = wid,
            .layer = @tagName(pane.layer),
            .float = try f.wire(a),
        },
    );
    if (existing) |w| if (tile) try batch.append(
        wres,
        "workspace.layout_changed",
        .{ .workspace = w.id, .session = s.id, .revision = w.revision + 1, .nodes = to_nodes },
    );
    const fres = try Product.resourceName(a, "workspace", from.id);
    if (ends) {
        try p.endWorkspaces(&batch, a, from.session, &.{});
        try batch.append(
            try Product.resourceName(a, "session", from.session.id),
            "session.removed",
            .{ .session = from.session.id, .reason = "empty" },
        );
    } else if (from_gone) {
        try batch.append(
            fres,
            "workspace.removed",
            .{ .workspace = from.id, .session = from.session.id, .reason = "empty" },
        );
    } else if (from_nodes) |n| try batch.append(
        fres,
        "workspace.layout_changed",
        .{
            .workspace = from.id,
            .session = from.session.id,
            .revision = from.revision + 1,
            .nodes = n,
        },
    );
    try batch.reserve();
    // Answering frees the call: read the caller first.
    const creator = c.conn.identity.principal;
    const to_number = if (existing) |w| w.number else number.?;
    // The pane's run records name where it goes.
    var runs_moved = try p.runs.prepareMove(p.a, pane.id, wid, s.id);
    defer runs_moved.deinit(p.a);
    try c.ok(
        .{
            .pane = pane.id,
            .workspace = wid,
            .session = s.id,
            .number = to_number,
            .created = existing == null,
        },
    );
    // The response is queued; from here nothing fails.
    committed = true;
    const to = existing orelse created.?;
    if (created) |w| {
        w.* = .{
            .id = wid,
            .name = "",
            .session = s,
            .owner = creator,
            .nodes = to_nodes,
            .number = number.?,
        };
        p.workspaces.appendAssumeCapacity(w);
    } else if (tile) {
        p.a.free(to.nodes);
        to.nodes = to_nodes;
        to.revision += 1;
    }
    if (from_nodes) |n| {
        p.a.free(from.nodes);
        from.nodes = n;
        from.revision += 1;
    }
    const from_session = from.session;
    pane.workspace = to;
    p.runs.applyMove(&runs_moved);
    if (from_gone) from.removed = true;
    if (ends) p.endSession(from_session);
    batch.commit();
    if (ends) p.lifecycle.removed(p.liveSessions());
}
