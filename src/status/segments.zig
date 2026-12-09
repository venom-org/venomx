//! Status segments: what `status.set`, status rules and exec sources put on
//! the status line, held by the server and drawn by every screen. Products
//! only write them with verbs; nothing here moves a screen's focus,
//! workspace, scroll or zoom.

const std = @import("std");
const omitNull = @import("proto").json.omitNull;
const proto = @import("proto");
const monotonicMs = @import("../core/root.zig").clock.monotonicMs;
const g = proto.grants;
const json = proto.json;
const product_mod = @import("../server/root.zig").product;
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Batch = product_mod.Batch;
const Value = std.json.Value;
const eq = std.mem.eql;
const rules_mod = @import("rules.zig");
const exec_mod = @import("exec.zig");
const ct = @import("term_chrome");
const tags = @import("../server/root.zig").tags;
const Tag = tags.Tag;
const namespaces = @import("../server/root.zig").namespaces;
const namespaced_id = @import("../core/root.zig").namespaced_id;
const keys = @import("../core/root.zig").keys;

// -------------------------------------------------------------- segments

/// `left`, `center` or `right`.
pub const Side = ct.status.Side;
pub const Style = ct.status.Style;
pub const Bind = enum { connection, daemon };
pub const max_segments_per_namespace = 32;
pub const max_segments = 128;
/// What produced a segment: `status.set`, a rule or an exec source.
pub const Origin = enum { pushed, rule, exec };
/// What a click on a pane's tray item does: `focus` moves the clicking
/// screen to the pane, `event` only tells the owner (`status.clicked`).
pub const OnClick = enum { focus, event };
/// The one tray item a pane may own: text of at most 8 cells.
pub const max_tray_text_cells = 8;

/// A segment's click target, written as a key bind is.
pub const Click = keys.Click;

pub fn cloneClick(self: Click, a: std.mem.Allocator) !Click {
    var out: Click = .{};
    errdefer deinitClick(&out, a);
    if (self.do) |x| out.do = try a.dupe(u8, x);
    if (self.args) |x| out.args = try a.dupe(u8, x);
    if (self.label) |x| out.label = try a.dupe(u8, x);
    if (self.exec) |argv| {
        const list = try a.alloc([]const u8, argv.len);
        var n: usize = 0;
        errdefer {
            for (list[0..n]) |x| a.free(x);
            a.free(list);
        }
        for (argv, list) |x, *dst| {
            dst.* = try a.dupe(u8, x);
            n += 1;
        }
        out.exec = list;
    }
    return out;
}

pub fn deinitClick(self: *Click, a: std.mem.Allocator) void {
    if (self.do) |x| a.free(x);
    if (self.args) |x| a.free(x);
    if (self.label) |x| a.free(x);
    if (self.exec) |argv| {
        for (argv) |x| a.free(x);
        a.free(argv);
    }
    self.* = .{};
}

/// A request's `click` object (schema-validated), borrowed from it.
pub fn clickFromJson(a: std.mem.Allocator, v: Value) !Click {
    const o = v.object;
    var out: Click = .{};
    if (o.get("do")) |x| out.do = x.string;
    if (o.get("args")) |x| out.args = x.string;
    if (o.get("label")) |x| out.label = x.string;
    if (o.get("exec")) |x| {
        const list = try a.alloc([]const u8, x.array.items.len);
        for (x.array.items, list) |item, *dst| dst.* = item.string;
        out.exec = list;
    }
    return out;
}

/// Exactly one of `do` (with optional `args`) or `exec`, by the key-bind
/// rules.
pub fn validClick(self: Click) bool {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    return (keys.clickTarget(arena.allocator(), self) catch return false) != null;
}

pub const validGroup = ct.status.validGroup;

/// A segment style: a theme role, a hue or `#rrggbb`, at most 32 bytes
/// of text. A name the theme doesn't know draws as the bar's own text.
pub fn validStyle(style: []const u8) bool {
    return tags.validText(style, 0, 32);
}

pub const validIcon = ct.status.validIcon;

pub const Segment = struct {
    id: []const u8,
    text: []const u8,
    side: Side,
    priority: u8,
    style: Style,
    when: []Tag,
    /// `server` or a session ID.
    scope: []const u8,
    ttl_ms: ?u64,
    bind: Bind,
    revision: u64,
    /// The setting connection for `bind = connection`.
    conn: ?*proto.Connection,
    principal: g.Id,
    expires: ?i64,
    group: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    click: ?Click = null,
    origin: Origin = .pushed,
    /// The pane that owns this tray item: it goes with the pane, shows on
    /// screens of the pane's session, and needs only rights on the pane.
    pane: ?[]const u8 = null,
    on_click: ?OnClick = null,

    fn destroy(self: *Segment, a: std.mem.Allocator) void {
        a.free(self.id);
        a.free(self.text);
        a.free(self.style);
        tags.freeTags(a, self.when);
        a.free(self.scope);
        if (self.group) |x| a.free(x);
        if (self.icon) |x| a.free(x);
        if (self.click) |*x| deinitClick(x, a);
        if (self.pane) |x| a.free(x);
        a.destroy(self);
    }

    pub const Json = struct {
        id: []const u8,
        text: []const u8,
        side: []const u8,
        priority: u8,
        style: []const u8,
        when: []Tag,
        scope: []const u8,
        ttl_ms: ?u64,
        bind: []const u8,
        revision: u64,
        group: ?[]const u8,
        icon: ?[]const u8,
        click: ?Click,
        pane: ?[]const u8,
        on_click: ?[]const u8,
    };

    pub fn json(self: *const Segment) Json {
        return .{
            .id = self.id,
            .text = self.text,
            .side = @tagName(self.side),
            .priority = self.priority,
            .style = self.style,
            .when = self.when,
            .scope = self.scope,
            .ttl_ms = self.ttl_ms,
            .bind = @tagName(self.bind),
            .revision = self.revision,
            .group = self.group,
            .icon = self.icon,
            .click = self.click,
            .pane = self.pane,
            .on_click = if (self.on_click) |x| @tagName(x) else null,
        };
    }

    /// A pane's tray item is checked on its pane; any other segment on
    /// its scope.
    pub fn resource(self: *const Segment) g.Resource {
        if (self.pane) |x| return .{ .kind = "pane", .id = x };
        return scopeResource(self.scope);
    }
};

/// The resource a status scope's grants are checked on: `status:root`
/// (inside `server:root`) for `server`, else the session.
pub const status_root: g.Resource = .{ .kind = "status", .id = "root" };

pub fn scopeResource(scope: []const u8) g.Resource {
    return if (eq(u8, scope, "server")) status_root else .{ .kind = "session", .id = scope };
}

// ----------------------------------------------------------------- state

/// The server's status line: segments, and the rules and exec sources that
/// make some of them.
pub const State = struct {
    segments: std.ArrayList(*Segment) = .empty,
    revision: u64 = 0,
    rules: rules_mod.Rules = .{},
    exec: exec_mod.Sources = .{},

    pub fn deinit(self: *State, a: std.mem.Allocator) void {
        self.rules.deinit(a);
        self.exec.deinit(a);
        for (self.segments.items) |s| s.destroy(a);
        self.segments.deinit(a);
    }

    /// Segments a rule or an exec source made, outside the segment limits.
    fn derivedCount(self: *const State) usize {
        var n: usize = 0;
        for (self.segments.items) |s| n += @intFromBool(s.origin != .pushed);
        return n;
    }

    pub fn segment(self: *const State, id: []const u8) ?*Segment {
        for (self.segments.items) |s| if (eq(u8, s.id, id)) return s;
        return null;
    }

    fn removeSegment(self: *State, s: *Segment) void {
        for (self.segments.items, 0..) |x, i| if (x == s) {
            _ = self.segments.orderedRemove(i);
            return;
        };
    }

    /// Resource containment for `status:<id>`. No segment id is `root`
    /// (ids have a dot), so `status:root` is free.
    pub fn parentOf(self: *const State, resource: g.Resource) ?g.Resource {
        const root: g.Resource = .{ .kind = "server", .id = "root" };
        if (!eq(u8, resource.kind, "status")) return null;
        if (eq(u8, resource.id, "root")) return root;
        return if (self.segment(resource.id)) |s| s.resource() else root;
    }
};

pub fn segmentInvalid(c: *proto.Call, param: []const u8) !void {
    return c.fail("invalid_params.segment", "invalid status segment", .{ .param = param });
}

pub fn call(p: *Product, c: *proto.Call) !void {
    const verb = c.verb.name;
    if (eq(u8, verb, "status.set")) return statusSet(p, c);
    if (eq(u8, verb, "status.clear")) return statusClear(p, c);
    if (eq(u8, verb, "status.list")) return statusList(p, c);
    if (eq(u8, verb, "status.click")) return statusClick(p, c);
    if (std.mem.startsWith(u8, verb, "status.rule.")) return rules_mod.call(p, c);
    unreachable;
}

/// Everything a segment is made from, borrowed.
pub const Spec = struct {
    id: []const u8,
    text: []const u8,
    side: Side = .right,
    priority: u8 = 50,
    style: Style = "",
    when: []const Tag = &.{},
    scope: []const u8 = "server",
    ttl_ms: ?u64 = null,
    bind: Bind = .daemon,
    conn: ?*proto.Connection = null,
    principal: g.Id = g.owner,
    group: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    click: ?Click = null,
    origin: Origin = .pushed,
    pane: ?[]const u8 = null,
    on_click: ?OnClick = null,
};

/// A new segment owning copies of `spec`, at `revision`.
fn newSegment(a: std.mem.Allocator, spec: Spec, revision: u64) !*Segment {
    const s = try a.create(Segment);
    errdefer a.destroy(s);
    const id = try a.dupe(u8, spec.id);
    errdefer a.free(id);
    const text = try a.dupe(u8, spec.text);
    errdefer a.free(text);
    const style = try a.dupe(u8, spec.style);
    errdefer a.free(style);
    const scope = try a.dupe(u8, spec.scope);
    errdefer a.free(scope);
    const when = try tags.cloneTags(a, spec.when);
    errdefer tags.freeTags(a, when);
    const group: ?[]const u8 = if (spec.group) |x| try a.dupe(u8, x) else null;
    errdefer if (group) |x| a.free(x);
    const icon: ?[]const u8 = if (spec.icon) |x| try a.dupe(u8, x) else null;
    errdefer if (icon) |x| a.free(x);
    const click: ?Click = if (spec.click) |x| try cloneClick(x, a) else null;
    errdefer if (click) |x| {
        var y = x;
        deinitClick(&y, a);
    };

    const owner: ?[]const u8 = if (spec.pane) |x| try a.dupe(u8, x) else null;
    s.* = .{
        .id = id,
        .text = text,
        .side = spec.side,
        .priority = spec.priority,
        .style = style,
        .when = when,
        .scope = scope,
        .ttl_ms = spec.ttl_ms,
        .bind = spec.bind,
        .revision = revision,
        .conn = if (spec.bind == .connection) spec.conn else null,
        .principal = spec.principal,
        .expires = if (spec.ttl_ms) |t| monotonicMs() + @as(i64, @intCast(t)) else null,
        .group = group,
        .icon = icon,
        .click = click,
        .origin = spec.origin,
        .pane = owner,
        .on_click = spec.on_click,
    };

    return s;
}

/// Replaces the segment with `s`'s id, or appends it (capacity reserved).
fn install(status: *State, a: std.mem.Allocator, s: *Segment) void {
    if (status.segment(s.id)) |old| {
        for (status.segments.items) |*slot| if (slot.* == old) {
            slot.* = s;
        };
        old.destroy(a);
    } else status.segments.appendAssumeCapacity(s);
}

/// Sets a segment outside a call, for rules and exec sources:
/// a new revision, `status.changed`, and a restarted ttl. They are
/// bounded by their own limits, not the segment limits.
pub fn publish(p: *Product, spec: Spec) !void {
    const status = &p.status;
    const s = try newSegment(p.a, spec, status.revision + 1);
    var committed = false;
    defer if (!committed) s.destroy(p.a);
    if (status.segment(spec.id) == null) try status.segments.ensureUnusedCapacity(p.a, 1);
    var scratch = std.heap.ArenaAllocator.init(p.a);
    defer scratch.deinit();
    try p.events.append(
        try Product.resourceName(scratch.allocator(), "status", spec.id),
        "status.changed",
        .{ .id = spec.id, .revision = s.revision, .segment = s.json() },
    );
    status.revision += 1;
    install(status, p.a, s);
    committed = true;
}

/// Removes a segment outside a call, if there is one.
pub fn unpublish(p: *Product, id: []const u8, reason: []const u8) void {
    if (p.status.segment(id)) |s| drop(p, s, reason);
}

/// `group`, `icon` and `click` of a `status.set` or `status.rule.set`
/// request; null once the call has been answered.
pub fn slotParams(c: *proto.Call) !?struct {
    group: ?[]const u8,
    icon: ?[]const u8,
    click: ?Click,
} {
    const group = c.str("group");
    if (group) |x| if (!validGroup(x)) {
        try segmentInvalid(c, "group");
        return null;
    };
    const icon = c.str("icon");
    if (icon) |x| if (!validIcon(x)) {
        try segmentInvalid(c, "icon");
        return null;
    };
    const click: ?Click = if (json.get(c.params, "click")) |v|
        try clickFromJson(c.arena(), v)
    else
        null;
    if (click) |x| if (!validClick(x)) {
        try segmentInvalid(c, "click");
        return null;
    };
    return .{ .group = group, .icon = icon, .click = click };
}

/// A pane's tray item asked for more than one item per pane, or for a
/// click target: those need a session or the server scope.
fn trayDenied(c: *proto.Call, reason: []const u8, id: []const u8) !void {
    return c.fail(
        "denied.tray_item",
        "a pane owns one tray item, whose click focuses the pane or tells its owner; more needs " ++
            "a session or server scope",
        .{ .reason = reason, .id = id },
    );
}

fn statusSet(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    // A pane's tray item needs write on the pane alone, and shows on
    // screens of the pane's session.
    const owner: ?*Pane = if (c.str("pane")) |pid| blk: {
        if (!try p.admit(c, .write, .{ .kind = "pane", .id = pid })) return;
        const x = p.pane(pid) orelse return c.fail("not_found.pane", "no such pane", struct {}{});
        // Its program has exited: the item would go at once.
        if (x.pane.status != null)
            return c.fail("not_found.pane", "the pane's program has exited", struct {}{});
        break :blk x;
    } else null;

    // A global popup's is server-wide, as the popup is.
    const scope = if (owner) |x| x.sessionId() orelse "server" else c.str("scope").?;
    if (owner == null) if (!try p.admit(c, .write, scopeResource(scope))) return;
    const id = c.str("id").?;
    if (!namespaced_id.valid(id)) return segmentInvalid(c, "id");
    if (!namespaces.mayUse(c.namespace(), id, namespaces.scope(c)))
        return namespaces.denied(c, id);
    const body = c.str("text").?;
    if (!tags.validText(body, 0, 256)) return segmentInvalid(c, "text");
    if (owner != null and ct.status.width(body) > max_tray_text_cells)
        return segmentInvalid(c, "text");
    const style = c.str("style").?;
    if (!validStyle(style)) return segmentInvalid(c, "style");
    const given_when = json.get(c.params, "when");
    const when: []Tag = if (given_when) |v| switch (try tags.parsePairs(a, v, "when", true)) {
        .ok => |pairs| pairs,
        .failed => return segmentInvalid(c, "when"),
    } else &.{};

    const slot = (try slotParams(c)) orelse return;
    const on_click: ?OnClick = if (c.str("on_click")) |x|
        std.meta.stringToEnum(OnClick, x).?
    else
        null;

    const status = &p.status;
    if (owner) |x| {
        if (slot.group) |name| if (!eq(u8, name, "tray")) return segmentInvalid(c, "group");
        if (slot.click != null) return trayDenied(c, "click", id);
        for (status.segments.items) |s| if (s.pane) |other| if (eq(u8, other, x.id) and
            !eq(u8, s.id, id)) return trayDenied(c, "count", s.id);
    } else {
        if (on_click != null) return segmentInvalid(c, "on_click");
        if (!eq(u8, scope, "server") and p.session(scope) == null)
            return c.fail("not_found.session", "no such session", struct {}{});
    }

    const existing = status.segment(id);
    // Replacing a segment needs write where it is now, too.
    if (existing) |old| {
        const was = old.resource();
        const now: g.Resource = if (owner) |x|
            .{ .kind = "pane", .id = x.id }
        else
            scopeResource(scope);
        if (!eq(u8, was.kind, now.kind) or !eq(u8, was.id, now.id))
            if (!try p.admit(c, .write, was)) return;
    }

    if (existing == null) {
        var same: usize = 0;
        const ns = namespaced_id.of(id);
        for (status.segments.items) |s| {
            if (s.origin == .pushed and eq(u8, namespaced_id.of(s.id), ns)) same += 1;
        }
        const total = status.segments.items.len - status.derivedCount();
        if (same >= max_segments_per_namespace or
            total >= max_segments) return c.fail(
            "conflict.segment_limit",
            "too many status segments",
            .{
                .namespace = namespaced_id.of(id),
                .limit = @as(
                    u64,
                    if (same >= max_segments_per_namespace)
                        max_segments_per_namespace
                    else
                        max_segments,
                ),
            },
        );
    }

    const pa = p.a;
    // A segment with `ttl_ms` already says when it ends, and a
    // CLI call's would otherwise go as soon as the call returns.
    // A pane's item goes with the pane.
    const bind: Bind = if (c.str("bind")) |b|
        std.meta.stringToEnum(Bind, b).?
    else if (c.int("ttl_ms") != null or owner != null)
        .daemon
    else
        .connection;

    const s = try newSegment(pa, .{
        .id = id,
        .text = body,
        .side = std.meta.stringToEnum(Side, c.str("side").?).?,
        .priority = @intCast(c.int("priority").?),
        .style = style,
        .when = when,
        .scope = scope,
        .ttl_ms = if (c.int("ttl_ms")) |v| @intCast(v) else null,
        .bind = bind,
        .conn = c.conn,
        .principal = c.conn.identity.principal,
        .group = if (owner != null) "tray" else slot.group,
        .icon = slot.icon,
        .click = slot.click,
        .pane = if (owner) |x| x.id else null,
        .on_click = if (owner != null) on_click orelse .focus else null,
    }, status.revision + 1);

    var committed = false;
    defer if (!committed) s.destroy(pa);
    if (existing == null) try status.segments.ensureUnusedCapacity(pa, 1);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(a, "status", id),
        "status.changed",
        .{ .id = id, .revision = s.revision, .segment = s.json() },
    );

    try batch.reserve();
    try c.ok(.{ .id = id, .revision = s.revision });
    status.revision += 1;
    install(status, pa, s);
    batch.commit();
    committed = true;
}

fn statusClear(p: *Product, c: *proto.Call) !void {
    const id = c.str("id").?;
    if (!namespaced_id.valid(id)) return segmentInvalid(c, "id");
    if (!namespaces.mayUse(c.namespace(), id, namespaces.scope(c)))
        return namespaces.denied(c, id);
    const s = p.status.segment(id) orelse {
        // Authorize against the status line before revealing absence.
        if (!try p.admit(c, .write, status_root)) return;
        return c.fail("not_found.segment", "no such status segment", .{ .id = id });
    };
    if (!try p.admit(c, .write, s.resource())) return;
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(c.arena(), "status", id),
        "status.cleared",
        .{ .id = id, .reason = "clear" },
    );
    try batch.reserve();
    try c.ok(struct {}{});
    p.status.removeSegment(s);
    s.destroy(p.a);
    batch.commit();
}

fn statusList(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    const scope = c.str("scope");
    if (scope) |x| if (!eq(u8, x, "server")) {
        if (!try c.authorize(.read, scopeResource(x))) return;
        if (p.session(x) == null)
            return c.fail("not_found.session", "no such session", struct {}{});
    };
    var out: std.ArrayList(Value) = .empty;
    for (p.status.segments.items) |s| {
        if (scope) |x| if (!eq(u8, x, s.scope)) continue;
        if (!p.registry.allows(c.conn.identity, .read, s.resource(), g.nowSeconds())) continue;
        try out.append(a, try Product.jsonValue(a, s.json()));
    }
    return c.ok(.{ .segments = out.items });
}

/// The human clicks a status segment or tray item from a screen
/// (`status.click`): the ticket's screen, every screen viewing `from_pane`,
/// the one `screen` names, else the caller's own. Readers of the segment get `status.clicked` with
/// the screen; that screen runs a segment's own click target, and a pane's
/// tray item with `on_click = focus` moves the screen to its pane, as
/// `notify.invoke` open does. Needs read on the segment.
fn statusClick(p: *Product, c: *proto.Call) !void {
    const screens_mod = @import("../server/root.zig").screens;
    const id = c.str("id").?;
    const s = p.status.segment(id) orelse {
        if (!try c.authorize(.read, status_root)) return;
        return c.fail("not_found.segment", "no such status segment", .{ .id = id });
    };

    if (!try c.authorize(.read, s.resource())) return;
    const picked = (try screens_mod.pickScreens(p, c, .{ .unnamed = .own_only })) orelse return;
    const named = c.str("from_pane") != null or c.str("screen") != null;
    if (named and !try screens_mod.admitScreens(p, c, picked.screens)) return;
    const screens = picked.screens;

    const screen = screens[0];
    var target: ?*Pane = null;
    if (s.pane) |pid| if (s.on_click == .focus) {
        const x = p.pane(pid) orelse return c.fail("not_found.pane", "no such pane", struct {}{});
        if (x.layer != .stash and x.layer != .popup and x.layer != .drawer) target = x;
    };

    const moved = if (target) |x|
        try screens_mod.pinnedMove(p, c.arena(), screens, x)
    else
        screens;

    for (moved) |x| if (std.mem.indexOfScalar(*screens_mod.Screen, screens, x) == null)
        if (!try p.admit(c, .write, .{ .kind = "screen", .id = x.id })) return;
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(c.arena(), "status", id),
        "status.clicked",
        .{ .id = id, .screen = screen.id, .pane = s.pane },
    );

    if (target) |x| {
        const session_res = try Product.resourceName(c.arena(), "session", x.home().id);
        for (moved) |y| try batch.append(
            session_res,
            "screen.moved",
            .{
                .screen = y.id,
                .session = x.home().id,
                .workspace = x.workspace.?.id,
                .pane = x.id,
            },
        );
    }

    try batch.reserve();
    try c.ok(.{ .id = id, .screen = screen.id });
    batch.commit();
    if (picked.ticket) |t| screens_mod.consume(p, t.token);
}

/// Drops a segment outside a call (ttl, disconnect, revoked).
fn drop(p: *Product, s: *Segment, reason: []const u8) void {
    var buf: [128]u8 = undefined;
    if (std.fmt.bufPrint(&buf, "status:{s}", .{s.id})) |resource| {
        p.events.append(resource, "status.cleared", .{ .id = s.id, .reason = reason }) catch {};
    } else |_| {}
    p.status.removeSegment(s);
    s.destroy(p.a);
}

/// One reactor turn: expire segments and drop segments whose setting
/// principal was revoked.
pub fn tick(p: *Product) void {
    const now = monotonicMs();
    var i: usize = 0;
    while (i < p.status.segments.items.len) {
        const s = p.status.segments.items[i];
        if (s.expires) |e| if (now >= e) {
            drop(p, s, "ttl");
            continue;
        };
        if (s.principal != g.owner) if (p.registry.get(s.principal)) |entry| if (entry.revoked) {
            drop(p, s, "revoked");
            continue;
        };
        // A pane's tray item goes when its program exits or the pane
        // goes, and follows it to another session.
        if (s.pane) |pid| {
            const owner = p.pane(pid) orelse {
                drop(p, s, "pane");
                continue;
            };
            if (owner.pane.status != null) {
                drop(p, s, "pane");
                continue;
            }
            const session_id = owner.sessionId() orelse "server";
            if (!eq(u8, s.scope, session_id)) rescope(p, s, session_id) catch {};
        }
        i += 1;
    }
}

/// Shows a pane's tray item in `session_id` from now on.
fn rescope(p: *Product, s: *Segment, session_id: []const u8) !void {
    const scope = try p.a.dupe(u8, session_id);
    errdefer p.a.free(scope);
    var buf: [128]u8 = undefined;
    const resource = try std.fmt.bufPrint(&buf, "status:{s}", .{s.id});
    const old = s.scope;
    const old_revision = s.revision;
    s.scope = scope;
    s.revision = p.status.revision + 1;
    p.events.append(
        resource,
        "status.changed",
        .{ .id = s.id, .revision = s.revision, .segment = s.json() },
    ) catch |err| {
        s.scope = old;
        s.revision = old_revision;
        return err;
    };
    p.status.revision += 1;
    p.a.free(old);
}

/// The stream server's connection-closed hook: `bind = connection`
/// segments go with their connection.
pub fn closed(p: *Product, conn: *proto.Connection) void {
    rules_mod.closed(p, conn);
    var i: usize = 0;
    while (i < p.status.segments.items.len) {
        const s = p.status.segments.items[i];
        if (s.conn == conn) {
            drop(p, s, "disconnect");
            continue;
        }
        i += 1;
    }
}

// --------------------------------------------------------------- snapshot

pub fn appendSnapshot(
    p: *Product,
    a: std.mem.Allocator,
    out: *std.ArrayList(proto.events.Entity),
) !void {
    try rules_mod.appendSnapshot(p, a, out);
    for (p.status.segments.items) |s| try out.append(
        a,
        .{
            .resource = try Product.resourceName(a, "status", s.id),
            .entity_type = "status",
            .content = try omitNull(a, s.json()),
            .event_types = &.{ "status.changed", "status.cleared" },
        },
    );
}
