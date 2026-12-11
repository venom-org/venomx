//! Session drawers: a left and a right slot per session, outside every
//! workspace's split tree. A drawer pane is in no workspace (as global
//! popups are) and names its session and side; every
//! screen of that session shows it beside the tiled area (100+ columns)
//! or over it, and each screen opens and closes it on its own
//! (`screen.popup`, as for global popups).

const std = @import("std");
const proto = @import("proto");
const json = proto.json;
const product_mod = @import("product.zig");
const floats = @import("floats.zig");
const screens = @import("screens.zig");
const float_geometry = @import("../core/root.zig").float_geometry;
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Session = product_mod.Session;
const eq = std.mem.eql;

/// A column count param (the schema bounds it to 1..65535).
fn cols(v: ?std.json.Value) ?u16 {
    const x = v orelse return null;
    return if (x == .integer) std.math.cast(u16, x.integer) else null;
}

/// The live drawer in `slot` of `s`: the newest one not being cleared.
pub fn drawerOf(p: *Product, s: *const Session, slot: float_geometry.Slot) ?*Pane {
    var found: ?*Pane = null;
    for (p.panes.items) |x| if (!x.removed) if (x.float) |f| if (f.drawer) |d| {
        if (d.session == s and d.slot == slot and !f.orphaned) found = x;
    };
    return found;
}

pub fn call(p: *Product, c: *proto.Call) !void {
    const verb = c.verb.name;
    const sid = c.str("session").?;
    if (!try p.admit(c, c.verb.grant, .{ .kind = "session", .id = sid })) return;
    const s = p.session(sid) orelse return c.fail(
        "not_found.session",
        "no such session",
        .{ .session = sid },
    );

    const slot = std.meta.stringToEnum(
        float_geometry.Slot,
        c.str("slot") orelse "",
    ) orelse return c.fail(
        "invalid_params.slot",
        "slot is left or right",
        .{ .param = "slot" },
    );

    if (eq(u8, verb, "drawer.set")) return set(p, c, s, slot);
    const x = drawerOf(p, s, slot) orelse return c.fail(
        "not_found.drawer",
        "the session has no drawer on that side",
        .{ .session = s.id, .slot = @tagName(slot) },
    );

    if (eq(u8, verb, "drawer.resize")) return resize(p, c, x);

    if (eq(u8, verb, "drawer.clear")) {
        // Killed on the next turn and removed once it exits.
        x.float.?.orphaned = true;
        const bytes = try std.json.Stringify.valueAlloc(c.arena(), .{ .pane = x.id }, .{});
        return c.ok(try std.json.parseFromSliceLeaky(std.json.Value, c.arena(), bytes, .{}));
    }

    // drawer.toggle and drawer.focus: the screen decides; focus shows it.
    const show: ?bool = if (eq(u8, verb, "drawer.focus"))
        true
    else if (json.get(c.params, "show")) |v|
        (if (v == .bool) v.bool else null)
    else
        null;

    return floats.showOn(p, c, x, show);
}

/// Whether `width` is cells (`64`) or a percent (`30%`). False once the
/// call is answered.
fn validWidth(c: *proto.Call, width: []const u8) !bool {
    if (float_geometry.Size.parse(width) != null) return true;
    try c.fail(
        "invalid_params.geometry",
        "width is cells (64) or a percent (30%)",
        .{ .param = "width" },
    );
    return false;
}

/// `drawer.set`: start `argv` in the slot. A drawer already there is
/// replaced: killed once the new one is in.
fn set(p: *Product, c: *proto.Call, s: *Session, slot: float_geometry.Slot) !void {
    if (s.sealed > 0) return c.fail("conflict.removing", "the session is being removed", null);
    const width = c.str("width") orelse p.floats.config.drawers.of(slot);
    if (!try validWidth(c, width)) return;

    const min_width = cols(json.get(c.params, "min_width"));
    const max_width = cols(json.get(c.params, "max_width"));
    if (min_width != null and max_width != null and min_width.? > max_width.?)
        return c.fail(
            "invalid_params.geometry",
            "min_width is above max_width",
            .{ .param = "min_width" },
        );

    // A ticket's screen or the one `screen` names opens it at once.
    const picked = (try screens.pickScreens(p, c, .{ .unnamed = .none })) orelse return;
    if (picked.ticket == null and !try screens.admitScreens(p, c, picked.screens)) return;
    const shown_on = if (picked.screens.len > 0) picked.screens[0].id else null;
    const token = if (picked.ticket) |t| t.token else null;

    const old = drawerOf(p, s, slot);
    var place: floats.Place = .{ .ticket = token, .shown_on = shown_on };
    place.float = try floats.Float.create(
        p.a,
        null,
        .{
            .width = width,
            .height = "100%",
            .anchor = if (slot == .left) .left else .right,
            .x = 0,
            .y = 0,
            .min_cols = 1,
            .min_rows = 1,
            .border = .none,
        },
    );

    defer if (place.float) |f| f.destroy(p.a);
    _ = try p.floats.place(place.float.?);
    place.float.?.global = true;
    place.float.?.drawer = .{
        .session = s,
        .slot = slot,
        .min_width = min_width,
        .max_width = max_width,
    };

    place.float.?.z = p.floats.next_z + 1;
    try p.spawn(
        c,
        .{
            .session = s,
            .target = .{ .placed = .{ .layer = .drawer, .workspace = null } },
            .place = &place,
        },
    );
    if (old) |x| if (drawerOf(p, s, slot)) |now| if (now != x) {
        x.float.?.orphaned = true;
    };
}

/// `drawer.resize`: a new width for drawer `x`, sent to every screen as
/// `pane.placed`; its min and max still bound it where it is drawn.
fn resize(p: *Product, c: *proto.Call, x: *Pane) !void {
    const width = c.str("width").?;
    if (!try validWidth(c, width)) return;

    const f = x.float.?;
    f.explicit.width = try f.arena.allocator().dupe(u8, width);
    if (try p.floats.place(f)) {
        const a = c.arena();
        try p.events.append(
            try Product.resourceName(a, "pane", x.id),
            "pane.placed",
            // A drawer is in no workspace: the field is left out.
            .{
                .pane = x.id,
                .layer = "drawer",
                .float = try f.wire(a),
            },
        );
    }
    return c.ok(.{ .pane = x.id, .width = width });
}
