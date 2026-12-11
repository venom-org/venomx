//! `pane.open`: start an app and let the server place it. Without placement
//! params it tiles the new pane into the target workspace by the dwindle rule
//! (`layout.autoSplit`). Matching placement rules (`rules` in config) and
//! the `layer`, `float`, `workspace`, `screen` and `stashed` params override
//! that; a param beats a rule, except that with `rules_first` a rule's
//! workspace or screen beats the `pane` param. A screen (param or rule)
//! names the workspace that screen shows, while it is attached to the
//! target session.

const std = @import("std");
const proto = @import("proto");
const fail = @import("../core/root.zig").error_text.fail;
const json = proto.json;
const floats = @import("floats.zig");
const screens = @import("screens.zig");
const layout = @import("../core/root.zig").layout;
const namespaces = @import("namespaces.zig");
const namespaced_id = @import("../core/root.zig").namespaced_id;
const Tag = @import("tags.zig").Tag;
const rules = @import("rules.zig");
const spawn_env = @import("spawn_env.zig");
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Workspace = product_mod.Workspace;
const Session = product_mod.Session;
const eq = std.mem.eql;

pub fn call(p: *Product, c: *proto.Call) !void {
    // `pane` and `workspace` are alternatives; with `rules_first` the pane
    // is only a default.
    if (c.str("pane") != null and c.str("workspace") != null and !c.flag("rules_first"))
        return c.fail(
            "invalid_params.target",
            "give pane or workspace, not both (unless rules_first)",
            .{ .param = "workspace", .reason = "exclusive" },
        );
    // A screen ticket says a human pressed a key on that screen: the pane
    // then belongs to the screen. It is admitted on the screen's rights,
    // and its principal is issued under the screen's with the grants a
    // pane opened from that screen's keys gets, so it outlives the caller
    // (a launchpad popup) and its process.
    const ticket: ?screens.Ticket = if (c.str("ticket")) |token|
        (try screens.liveTicket(p, c, token, .screen)) orelse return
    else
        null;
    var who = c.conn.identity;
    if (ticket) |t| {
        const screen = t.screen.conn orelse return c.fail(
            "not_found.screen",
            "the ticket's screen has detached",
            .{ .screen = t.screen.id },
        );
        if (json.get(c.params, "grants") != null)
            return c.fail(
                "denied.delegation",
                "a pane opened with a ticket gets the screen's grants; grants cannot be given",
                .{ .param = "grants" },
            );
        who = screen.identity;
    }
    const wanted = c.str("workspace");
    const by_id: ?*Workspace = if (wanted) |x| p.workspace(x) else null;
    // `screen`: the workspace an attached screen shows.
    const screen_shows: ?*Workspace = if (c.str("screen")) |ref|
        screens.screenWorkspace(p, ref)
    else
        null;
    const caller = callerPane(p, c);
    // `pane` names where to open: that pane is split as a `near` match
    // would be, and its session and workspace are the target.
    // A drawer or global popup is in no workspace: nothing opens beside it.
    const pane_param: ?*Pane = if (c.str("pane")) |id|
        (if (p.pane(id)) |x| (if (x.workspace != null) x else null) else null) orelse return fail(
            c,
            "not_found.pane",
        )
    else
        null;
    // The session: given, the named pane's, the named workspace's, the
    // named screen's, the ticket's, the caller pane's, or the one screen's
    // (`lastScreen`): the caller's own when it is a screen.
    const own = p.screens.of(c.conn);
    const s: *Session = if (c.str("session")) |sid|
        p.session(sid) orelse return fail(c, "not_found.session")
    else if (pane_param) |x|
        x.home()
    else if (by_id) |w|
        w.session
    else if (screen_shows) |w|
        w.session
    else if (ticket) |t|
        (if (t.session.removed) return fail(c, "not_found.session") else t.session)
    else if (caller) |x|
        x.home()
    else if (lastScreen(p, own, null)) |w|
        w.session
    else
        return c.fail(
            "invalid_params.target",
            "no session to open in: pass session or workspace, or call from a pane or with a " ++
                "screen open",
            .{ .param = "session", .reason = "missing" },
        );
    if (by_id) |w| if (w.session != s) return fail(c, "not_found.workspace");
    if (pane_param) |x| if (x.home() != s) return fail(c, "not_found.pane");
    // A screen on another session, or none, is ignored.
    const on_screen: ?*Workspace = if (wanted != null)
        null
    else if (screen_shows) |w|
        (if (w.session == s) w else null)
    else
        null;
    // A `near` match is split; the target workspace is then its own.
    const near_match: ?*Pane = if (pane_param != null)
        null
    else switch (try floats.nearSourceAs(p, c, s, who)) {
        .answered => return,
        .pane => |x| x,
        .none => null,
    };
    // With rules_first the pane param is only the caller's default.
    const rules_first = c.flag("rules_first");
    // Placement: each param, else the first matching rule's, else the default.
    const given_layer: ?rules.Layer = if (c.str("layer")) |l|
        std.meta.stringToEnum(rules.Layer, l)
    else
        null;
    const placement = rules.place(rules.effects(p.ruleView(), try subject(c)), .{
        .layer = given_layer,
        .float = c.str("float"),
        .stashed = if (json.get(c.params, "stashed")) |v| v == .bool and v.bool else null,
        .workspace = wanted != null or
            on_screen != null or
            near_match != null or
            (pane_param != null and !rules_first),
    });
    // The rule's screen, while it shows this session, beats its workspace.
    const rule_screen: ?*Workspace = if (placement.screen) |ref|
        if (screens.screenWorkspace(p, ref)) |w|
            (if (w.session == s) w else null)
        else
            null
    else
        null;
    // The pane param, unless (with rules_first) a rule's workspace or screen
    // beat it.
    const named: ?*Pane = if (placement.workspace != null or rule_screen != null)
        null
    else
        pane_param;
    // The named pane, when it is a live tile, or a `near` match is split.
    const near: ?*Pane = if (named) |x| (if (splittable(x)) x else null) else near_match;
    const shown_on = on_screen orelse rule_screen;
    const target = wanted orelse if (shown_on != null) null else placement.workspace;
    // The workspace: near's, the named pane's, the screen's (param, else
    // rule), the named or numbered one (null: create it), the rule's, the
    // ticket's, the caller pane's, the one screen's,
    // the session's lowest, or null for a new one.
    const wanted_number: ?u32 = if (by_id == null) if (target) |x| numberOf(x) else null else null;
    const w: ?*Workspace = if (near) |x|
        x.workspace
    else if (named) |x|
        x.workspace
    else if (shown_on) |x|
        x
    else if (target != null)
        by_id orelse if (wanted_number) |n|
            p.byNumber(s, n)
        else
            byName(p, s, target.?)
    else blk: {
        if (ticket) |t| if (!t.workspace.removed and
            t.workspace.session == s) break :blk t.workspace;
        if (caller) |x| if (x.home() == s) break :blk x.workspace;
        if (lastScreen(p, own, s)) |x| break :blk x;
        var lowest: ?*Workspace = null;
        for (p.workspaces.items) |x| if (!x.removed and
            x.session == s and
            (lowest == null or x.number < lowest.?.number))
        {
            lowest = x;
        };
        break :blk lowest;
    };
    const resource: proto.grants.Resource = if (named orelse near) |x|
        .{ .kind = "pane", .id = x.id }
    else if (w) |x|
        .{ .kind = "workspace", .id = x.id }
    else
        .{ .kind = "session", .id = s.id };
    if (!try admit(p, c, ticket != null, who, resource)) return;
    if (s.sealed > 0) return fail(c, "conflict.removing");
    if (w) |x| if (x.sealed > 0) return fail(c, "conflict.removing");

    const preset = placement.float;
    const float = placement.layer == .float;
    const stashed = placement.stashed;
    var place: floats.Place = .{
        .name = if (wanted_number != null) "" else target orelse "",
        .number = wanted_number,
        .report_layer = true,
    };
    if (ticket) |t| {
        place.ticket = t.token;
        place.parent = who;
    }
    defer if (place.float) |f| f.destroy(p.a);
    if (float) {
        if (preset) |name| if (!namespaced_id.valid(name)) return c.fail(
            "invalid_params.geometry",
            "invalid float preset",
            .{ .param = "float" },
        );
        place.float = try floats.Float.create(p.a, preset, .{});
        _ = try p.floats.place(place.float.?);
        place.float.?.z = p.floats.next_z + 1;
        const to: Product.Target = if (stashed)
            .{ .stashed = .{ .workspace = w } }
        else
            .{ .placed = .{ .layer = .float, .workspace = w, .new_workspace = w == null } };
        return p.spawn(c, .{ .session = s, .target = to, .place = &place });
    }
    // A tile: split near, else the workspace's pick by the dwindle rule,
    // on the given axis, else along the split pane's longer side.
    const split = near orelse if (w) |x| try pick(p, c.arena(), x) else null;
    const axis: ?layout.Axis = if (c.str("axis")) |x|
        std.meta.stringToEnum(layout.Axis, x)
    else
        null;
    if (split) |x| place.axis = axis orelse floats.autoAxis(x);
    const to: Product.Target = if (stashed)
        .{ .stashed = .{ .workspace = w, .beside = split } }
    else if (split) |x|
        .{ .split = x }
    else if (w) |x|
        .{ .first_tile = x }
    else
        .new_workspace;
    return p.spawn(c, .{ .session = s, .target = to, .place = &place });
}

/// What placement rules match for this call: its `app` tag (given, else
/// the program's name), its tags and its `owner`, as the spawn sets them.
fn subject(c: *proto.Call) !rules.Subject {
    var tags: std.ArrayList(Tag) = .empty;
    if (json.get(c.params, "tags")) |v| if (v == .array) for (v.array.items) |item| {
        if (item != .object) continue;
        const key = json.str(item, "key") orelse continue;
        const value = json.str(item, "value") orelse continue;
        try tags.append(c.arena(), .{ .key = key, .value = value });
    };
    try tags.append(c.arena(), .{ .key = "owner", .value = c.namespace() });
    var app: ?[]const u8 = for (tags.items) |t| {
        if (eq(u8, t.key, "app")) break t.value;
    } else null;
    if (app == null)
        if (json.get(c.params, "argv")) |v| if (v == .array and
            v.array.items.len > 0 and
            v.array.items[0] == .string)
        {
            app = spawn_env.appLabel(v.array.items[0].string);
            if (app) |x| try tags.append(c.arena(), .{ .key = "app", .value = x });
        };
    return .{ .app = app, .tags = tags.items };
}

/// Spawn on `resource` for the caller, or for `who` (the ticket's screen)
/// when `ticketed`.
fn admit(
    p: *Product,
    c: *proto.Call,
    ticketed: bool,
    who: proto.grants.Identity,
    resource: proto.grants.Resource,
) !bool {
    if (!ticketed) return p.admit(c, .spawn, resource);
    if (!p.registry.allows(who, .spawn, resource, proto.grants.nowSeconds())) {
        var buf: [24]u8 = undefined;
        const name = try std.fmt.allocPrint(c.arena(), "{s}:{s}", .{ resource.kind, resource.id });
        try c.fail(
            "denied.spawn",
            "the ticket's screen lacks the required grant",
            .{
                .right = "spawn",
                .resource = name,
                .principal = proto.grants.name(who.principal, &buf),
            },
        );
        return false;
    }
    if (p.lifecycle.stopping()) {
        try fail(c, "unavailable.shutdown");
        return false;
    }
    return true;
}

/// The tiled pane of `w` that the dwindle rule splits; null when the
/// workspace has none (the new pane starts its tree).
pub fn pick(p: *Product, a: std.mem.Allocator, w: *Workspace) !?*Pane {
    var found: std.ArrayList(*Pane) = .empty;
    var leaves: std.ArrayList(layout.Leaf) = .empty;
    for (w.nodes) |n| if (n.kind == .pane) {
        const x = p.pane(n.pane.?) orelse continue;
        try found.append(a, x);
        try leaves.append(a, floats.leafOf(x));
    };
    const choice = layout.autoSplit(leaves.items) orelse return null;
    return found.items[choice.index];
}

/// The pane the caller runs in (its principal's, or the nearest ancestor's),
/// when it is in a workspace (not a drawer or global popup).
fn callerPane(p: *Product, c: *proto.Call) ?*Pane {
    const x = ownPane(p, c) orelse return null;
    return if (x.workspace == null) null else x;
}

/// The pane the caller runs in: its principal's, or the nearest ancestor's.
pub fn ownPane(p: *Product, c: *proto.Call) ?*Pane {
    var at = c.conn.identity.principal;
    for (0..16) |_| {
        const e = p.registry.get(at) orelse return null;
        if (e.pane) |id| return p.pane(id);
        at = e.parent orelse return null;
    }
    return null;
}

/// The caller's session: its pane's, else the one its screen shows, else
/// the one the most recently active screen shows.
pub fn callerSession(p: *Product, c: *proto.Call) ?*Session {
    // A drawer's program is in the drawer's session.
    if (ownPane(p, c)) |x| if (x.session()) |s| return s;
    if (p.screens.of(c.conn)) |x| if (x.session.len > 0) if (p.session(
        x.session,
    )) |s| return s;
    return if (lastScreen(p, null, null)) |w| w.session else null;
}

/// The workspace shown by the one screen (`screens.oneScreen`, `pressing`
/// first) of those showing a workspace, of
/// session `s` when given.
fn lastScreen(p: *Product, pressing: ?*screens.Screen, s: ?*Session) ?*Workspace {
    const Want = struct {
        p: *Product,
        s: ?*Session,

        fn shown(want: @This(), x: *screens.Screen) ?*Workspace {
            if (x.workspace.len == 0) return null;
            const w = want.p.workspace(x.workspace) orelse return null;
            if (want.s) |in| if (w.session != in) return null;
            return w;
        }

        fn keep(want: @This(), x: *screens.Screen) bool {
            return want.shown(x) != null;
        }
    };
    const want: Want = .{ .p = p, .s = s };
    return want.shown(screens.oneScreenWhere(p, pressing, want, Want.keep) orelse return null);
}

/// A workspace number given as text: digits only, 1 to the highest number.
pub fn numberOf(text: []const u8) ?u32 {
    if (text.len == 0 or text.len > 3) return null;
    for (text) |ch| if (ch < '0' or ch > '9') return null;
    const n = std.fmt.parseInt(u32, text, 10) catch return null;
    return if (n >= 1 and n <= product_mod.max_number) n else null;
}

test numberOf {
    try std.testing.expectEqual(@as(?u32, 3), numberOf("3"));
    try std.testing.expectEqual(@as(?u32, 999), numberOf("999"));
    try std.testing.expectEqual(@as(?u32, null), numberOf("0"));
    try std.testing.expectEqual(@as(?u32, null), numberOf("w3"));
    try std.testing.expectEqual(@as(?u32, null), numberOf("+3"));
    try std.testing.expectEqual(@as(?u32, null), numberOf("1000"));
}

fn byName(p: *Product, s: *Session, name: []const u8) ?*Workspace {
    for (p.workspaces.items) |x| if (!x.removed and
        x.session == s and
        eq(u8, x.name, name)) return x;
    return null;
}

/// A pane `pane.open` may split: a live tile, not being removed.
fn splittable(x: *const Pane) bool {
    if (x.layer != .tile or x.archive != null or x.sealed > 0 or x.workspace.?.sealed > 0)
        return false;
    return !x.pane.terminating and x.pane.status == null;
}

test "rules_first: a rule's workspace and on_exit beat the pane and on_exit params" {
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.create();
    defer d.destroy();
    try harness.topology(d);
    const config_rules = [_]rules.Rule{.{
        .when = .{ .app = "mon" },
        .float = "user.big",
        .workspace = "9",
        .on_exit = .remove,
    }};
    d.product.rules = &config_rules;
    const open = "{\"argv\":[\"true\"],\"pane\":\"p0\",\"on_exit\":\"keep_failed\"," ++
        "\"tags\":[{\"key\":\"app\",\"value\":\"mon\"}]";
    // Without rules_first the params win; the rule's float applies either way.
    // The rule's workspace 9 doesn't exist yet: the first float creates it, the next joins it.
    // An empty on_exit: the call fails with that code, before anything spawns.
    inline for (.{
        .{ ",\"workspace\":\"w1\"}", "invalid_params.target", "" },
        .{ "}", "w0", "keep_failed" },
        .{ ",\"rules_first\":true}", "w2", "remove" },
        .{ ",\"rules_first\":true}", "w2", "remove" },
    }) |case| {
        if (case[2].len == 0) {
            const panes = d.product.panes.items.len;
            try d.expectCode(&d.owner, "pane.open", open ++ case[0], case[1]);
            try std.testing.expectEqual(panes, d.product.panes.items.len);
            continue;
        }
        var r = try harness.okValue(d, &d.owner, "pane.open", open ++ case[0]);
        defer r.deinit();
        const ok = r.value.object.get("ok").?.object;
        try std.testing.expectEqualStrings(case[1], ok.get("workspace").?.string);
        const params = try std.fmt.allocPrint(
            std.testing.allocator,
            "{{\"pane\":\"{s}\"}}",
            .{ok.get("pane").?.string},
        );
        defer std.testing.allocator.free(params);
        var got = try harness.okValue(d, &d.owner, "pane.get", params);
        defer got.deinit();
        const pane = got.value.object.get("ok").?.object;
        try std.testing.expectEqualStrings(case[2], pane.get("on_exit").?.string);
        try std.testing.expectEqualStrings("user.big", pane.get("float").?.string);
    }
}
