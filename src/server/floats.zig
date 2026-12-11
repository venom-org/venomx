//! Floating panes, popups (a screen's, opened with its ticket; anchored
//! to a pane; global) and drawers' placement records, float presets and
//! placement intent. Screens and their tickets are `screens.zig`'s; the
//! pure geometry types and math are `core/float_geometry.zig`'s.
//!
//! The server keeps the geometry *spec* of every float (preset name, explicit
//! fields, and the spec resolved from `floats.default`, registered presets and
//! config presets) and its z-order. Each screen resolves the spec against
//! its own workspace area (`rect`; an anchored popup against its pane's
//! rectangle, `anchoredArea`), so one spec works on every
//! terminal size; the pane stream then sizes the PTY from the writers' rectangles.
//! A config reload re-resolves every float and announces changes with
//! `pane.placed`.

const std = @import("std");
const proto = @import("proto");
const cfg = @import("cfg");
const cli = @import("cli");
const g = proto.grants;
const json = proto.json;
const fail = @import("../core/root.zig").error_text.fail;
const namespaces = @import("namespaces.zig");
const namespaced_id = @import("../core/root.zig").namespaced_id;
const segments = @import("../status/root.zig").segments;
const parsePairs = @import("tags.zig").parsePairs;
const layout = @import("../core/root.zig").layout;
const float_geometry = @import("../core/root.zig").float_geometry;
const Slot = float_geometry.Slot;
const Anchor = float_geometry.Anchor;
const Border = float_geometry.Border;
const Size = float_geometry.Size;
const Spec = float_geometry.Spec;
const Geometry = float_geometry.Geometry;
const Wire = float_geometry.Wire;
const builtin_default = float_geometry.builtin_default;
const builtinPreset = float_geometry.builtinPreset;
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Workspace = product_mod.Workspace;
const Session = product_mod.Session;
const Batch = product_mod.Batch;
const screens_mod = @import("screens.zig");
const Screen = screens_mod.Screen;
const Value = std.json.Value;
const eq = std.mem.eql;

// ---------------------------------------------------------------- geometry

/// The session and side a drawer pane belongs to.
pub const Drawer = struct {
    session: *Session,
    slot: Slot,
    /// Columns the width is clamped to (`drawer.set` min_width/max_width).
    min_width: ?u16 = null,
    max_width: ?u16 = null,

    pub const Out = struct {
        session: []const u8,
        slot: []const u8,
        min_width: ?u16 = null,
        max_width: ?u16 = null,
    };

    pub fn wire(self: Drawer) Out {
        return .{
            .session = self.session.id,
            .slot = @tagName(self.slot),
            .min_width = self.min_width,
            .max_width = self.max_width,
        };
    }
};

/// The layer screens see: a stashed pane is still a tiled pane, or a float
/// when it keeps float geometry.
pub fn wireLayer(pane: *const Pane) []const u8 {
    if (pane.layer == .stash) return if (pane.float != null) "float" else "tile";
    return @tagName(pane.layer);
}

// ------------------------------------------------------------------ config

/// The `floats` config. Preset names are namespaced like segment ids.
pub const Config = struct {
    default: Spec = builtin_default,
    presets: cfg.Map(Spec) = .{},
    drawers: DrawerWidths = .{},

    pub fn check(self: Config) !void {
        if (self.default.invalid() != null) return error.InvalidConfig;
        if (self.drawers.failure() != null) return error.InvalidConfig;
        for (self.presets.entries) |e| {
            if (!namespaced_id.valid(e.name)) return error.InvalidConfig;
            if (e.value.invalid() != null) return error.InvalidConfig;
        }
    }
};

/// `floats.drawers`: the width a drawer gets when `drawer.set` names
/// none, per side, as a percent of the screen's width.
pub const DrawerWidths = struct {
    left_width: []const u8 = "30%",
    right_width: []const u8 = "30%",

    pub fn of(self: DrawerWidths, slot: Slot) []const u8 {
        return switch (slot) {
            .left => self.left_width,
            .right => self.right_width,
        };
    }

    /// The first key that is not a percent (`30%`), or null.
    pub fn failure(self: DrawerWidths) ?[]const u8 {
        if (!percent(self.left_width)) return "floats.drawers.left_width";
        if (!percent(self.right_width)) return "floats.drawers.right_width";
        return null;
    }

    fn percent(text: []const u8) bool {
        const size = Size.parse(text) orelse return false;
        return size == .percent;
    }
};

test "a drawer's default width is a percent per side" {
    const t = std.testing;
    try t.expectEqualStrings("30%", (DrawerWidths{}).of(.right));
    try t.expectEqualStrings("45%", (DrawerWidths{ .left_width = "45%" }).of(.left));
    try t.expectEqual(@as(?[]const u8, null), (DrawerWidths{ .right_width = "100%" }).failure());
    const cases = [_]DrawerWidths{
        .{ .left_width = "40" },
        .{ .left_width = "0%" },
        .{ .right_width = "101%" },
        .{ .right_width = "" },
    };
    for (cases) |c| try t.expect(c.failure() != null);
}

// ------------------------------------------------------------------- state

/// A float's or popup's placement record, owned by its pane.
pub const Float = struct {
    arena: std.heap.ArenaAllocator,
    preset: ?[]const u8 = null,
    explicit: Spec = .{},
    geometry: Geometry = .{},
    z: u64 = 0,
    /// The preset names nothing (falls back to floats.default; doctor).
    unknown: bool = false,
    /// Popups: the screen they were opened for.
    screen: ?*Screen = null,
    /// A popup opened without a ticket by the program in a pane: that
    /// pane's ID (in `arena`). Screens show it while they show the pane.
    anchor: ?[]const u8 = null,
    /// Popup whose screen detached: hung up and removed once it exits.
    orphaned: bool = false,
    /// A global popup: owned by no screen, in no workspace or session;
    /// each screen shows or hides it (`popup.toggle`).
    global: bool = false,
    /// A session drawer (layer `drawer`, also `global`): its session and side.
    drawer: ?Drawer = null,
    hung_up: bool = false,

    pub fn create(a: std.mem.Allocator, preset: ?[]const u8, explicit: Spec) !*Float {
        const f = try a.create(Float);
        errdefer a.destroy(f);
        f.* = .{ .arena = .init(a) };
        errdefer f.arena.deinit();
        const x = f.arena.allocator();
        f.preset = if (preset) |p| try x.dupe(u8, p) else null;
        f.explicit = try explicit.dupe(x);
        return f;
    }

    pub fn destroy(self: *Float, a: std.mem.Allocator) void {
        self.arena.deinit();
        a.destroy(self);
    }

    pub fn wire(self: *const Float, a: std.mem.Allocator) !Wire {
        return self.geometry.wire(a, self.preset, self.z);
    }

    pub fn drawerWire(self: *const Float) ?Drawer.Out {
        return if (self.drawer) |d| d.wire() else null;
    }
};

pub const max_registered = 64;

/// A `floats.register` preset (registered layer; config presets win).
pub const Registered = struct {
    arena: std.heap.ArenaAllocator,
    name: []const u8,
    spec: Spec,
    conn: ?*proto.Connection,
    principal: g.Id,

    fn destroy(self: *Registered, a: std.mem.Allocator) void {
        self.arena.deinit();
        a.destroy(self);
    }
};

pub const State = struct {
    /// The active `floats` config (the cfg store's, set every reactor turn).
    config: Config = .{},
    registered: std.ArrayList(*Registered) = .empty,
    next_z: u64 = 0,

    pub fn deinit(self: *State, a: std.mem.Allocator) void {
        for (self.registered.items) |r| r.destroy(a);
        self.registered.deinit(a);
    }

    pub fn registeredPreset(self: *const State, name: []const u8) ?*Registered {
        for (self.registered.items) |r| if (eq(u8, r.name, name)) return r;
        return null;
    }

    /// floats.default, then the built-in preset, the registered preset, the
    /// config preset, then the explicit fields. Strings borrow from the layers.
    pub fn resolve(
        self: *const State,
        preset: ?[]const u8,
        explicit: Spec,
    ) struct { geometry: Geometry, unknown: bool } {
        var geo: Geometry = .{};
        geo.apply(builtin_default);
        geo.apply(self.config.default);
        var unknown = false;
        if (preset) |name| {
            const builtin = builtinPreset(name);
            const reg = self.registeredPreset(name);
            const conf = self.config.presets.get(name);
            if (builtin) |s| geo.apply(s);
            if (reg) |r| geo.apply(r.spec);
            if (conf) |s| geo.apply(s);
            unknown = builtin == null and reg == null and conf == null;
        }
        geo.apply(explicit);
        return .{ .geometry = geo, .unknown = unknown };
    }

    /// Resolve into `f`, copying borrowed strings into its arena. True when
    /// the geometry changed.
    pub fn place(self: *const State, f: *Float) !bool {
        const r = self.resolve(f.preset, f.explicit);
        f.unknown = r.unknown;
        if (r.geometry.eql(f.geometry)) return false;
        var geo = r.geometry;
        geo.title = try f.arena.allocator().dupe(u8, geo.title);
        f.geometry = geo;
        return true;
    }
};

// ------------------------------------------------------------------ params

/// Geometry fields of a params object (`pane.float`, `pane.popup`,
/// `floats.register`, `pane.place`'s `float`). Strings borrow from `o`.
pub fn specOf(o: Value) union(enum) { ok: Spec, failed: []const u8 } {
    var s: Spec = .{};
    s.width = json.str(o, "width");
    s.height = json.str(o, "height");
    if (json.str(o, "anchor")) |t| s.anchor = std.meta.stringToEnum(Anchor, t) orelse return .{
        .failed = "anchor",
    };
    if (json.str(o, "border")) |t| s.border = std.meta.stringToEnum(Border, t) orelse return .{
        .failed = "border",
    };
    if (json.int(o, "x")) |n| s.x = std.math.cast(i32, n) orelse return .{ .failed = "x" };
    if (json.int(o, "y")) |n| s.y = std.math.cast(i32, n) orelse return .{ .failed = "y" };
    if (json.int(o, "min_cols")) |n| s.min_cols = std.math.cast(u16, n) orelse return .{
        .failed = "min_cols",
    };
    if (json.int(o, "min_rows")) |n| s.min_rows = std.math.cast(u16, n) orelse return .{
        .failed = "min_rows",
    };
    if (json.int(o, "full_below")) |n| s.full_below = std.math.cast(u16, n) orelse return .{
        .failed = "full_below",
    };
    s.title = json.str(o, "title");
    if (s.invalid()) |f| return .{ .failed = f };
    return .{ .ok = s };
}

fn geometryInvalid(c: *proto.Call, param: []const u8) !void {
    return c.fail("invalid_params.geometry", "unparsable float geometry", .{ .param = param });
}

/// A float record from params; null once the call has been answered.
fn floatOf(p: *Product, c: *proto.Call, o: Value) !?*Float {
    const spec = switch (specOf(o)) {
        .ok => |s| s,
        .failed => |param| {
            try geometryInvalid(c, param);
            return null;
        },
    };
    const preset = json.str(o, "preset");
    if (preset) |name| if (!namespaced_id.valid(name)) {
        try geometryInvalid(c, "preset");
        return null;
    };
    const f = try Float.create(p.a, preset, spec);
    errdefer f.destroy(p.a);
    _ = try p.floats.place(f);
    return f;
}

// ------------------------------------------------------------------- verbs

/// How `Product.spawn` sets up a new pane, beside where it goes (`Product.Target`).
pub const Place = struct {
    /// Ownership moves to the pane at commit (then this is null).
    float: ?*Float = null,
    /// A popup's or a ticketed `pane.open`'s ticket, consumed at commit.
    ticket: ?[32]u8 = null,
    /// Whom the pane's principal is issued under, and who owns the pane:
    /// the ticket's screen for a ticketed `pane.open`; null for the caller.
    parent: ?g.Identity = null,
    /// A global popup: the screen it opens on (`pane.created`'s `screen`).
    shown_on: ?[]const u8 = null,
    /// `near` placement of workspace.create, and `pane.open`: split this axis.
    axis: ?layout.Axis = null,
    /// A new workspace's name when the call has no `name` (`pane.open`).
    name: ?[]const u8 = null,
    /// A new workspace's number (default: the session's lowest free one).
    number: ?u32 = null,
    /// The reply carries the pane's layer and stashed flag (`pane.open`).
    report_layer: bool = false,
};

pub fn call(p: *Product, c: *proto.Call) !void {
    const verb = c.verb.name;
    if (eq(u8, verb, "pane.float")) return paneFloat(p, c);
    if (eq(u8, verb, "pane.popup")) return panePopup(p, c);
    if (eq(u8, verb, "popup.toggle")) return toggle(p, c);
    if (eq(u8, verb, "floats.register")) return register(p, c);
    unreachable;
}

fn paneFloat(p: *Product, c: *proto.Call) !void {
    const wid = c.str("workspace").?;
    if (!try p.admit(c, .spawn, .{ .kind = "workspace", .id = wid })) return;
    const w = p.workspace(wid) orelse return fail(c, "not_found.workspace");
    if (w.sealed > 0 or w.session.sealed > 0) return fail(c, "conflict.removing");
    var place: Place = .{};
    place.float = (try floatOf(p, c, c.params)) orelse return;
    defer if (place.float) |f| f.destroy(p.a);
    place.float.?.z = p.floats.next_z + 1;
    return p.spawn(
        c,
        .{
            .session = w.session,
            .target = .{ .placed = .{ .layer = .float, .workspace = w } },
            .place = &place,
        },
    );
}

/// A popup needs a screen-minted, single-use ticket valid for 10 s, or
/// a caller in a pane: then it is anchored to that pane.
fn panePopup(p: *Product, c: *proto.Call) !void {
    if (eq(u8, c.str("scope") orelse "screen", "global"))
        return globalPopup(p, c);
    const token = c.str("ticket") orelse "";
    if (token.len == 0)
        if (@import("pane_open.zig").ownPane(p, c)) |own| return anchoredPopup(p, c, own);
    const index = screens_mod.findTicket(p, token) orelse return screens_mod.ticketDenied(
        p,
        c,
        if (token.len == 0) "missing" else "unknown",
    );

    const t = p.screens.tickets.items[index];
    if (p.leaders.now() >= t.expires) {
        _ = p.screens.tickets.orderedRemove(index);
        return screens_mod.ticketDenied(p, c, "expired");
    }

    if (!try p.admit(c, .spawn, .{ .kind = "session", .id = t.session.id })) return;
    // Only that human may cause one: another screen cannot
    // spend a ticket that was minted for someone else's screen.
    if (screens_mod.spendProblem(p, c.conn, t)) |reason|
        return screens_mod.ticketDenied(p, c, reason);

    if (t.screen.conn == null)
        return c.fail(
            "not_found.screen",
            "the ticket's screen has detached",
            .{ .screen = t.screen.id },
        );

    if (t.session.removed) return fail(c, "not_found.session");
    const w = if (!t.workspace.removed) t.workspace else for (p.workspaces.items) |x| {
        if (!x.removed and x.session == t.session) break x;
    } else return fail(c, "not_found.workspace");

    if (w.sealed > 0 or w.session.sealed > 0) return fail(c, "conflict.removing");
    var place: Place = .{ .ticket = t.token };
    place.float = (try floatOf(p, c, c.params)) orelse return;
    defer if (place.float) |f| f.destroy(p.a);
    place.float.?.screen = t.screen;
    place.float.?.z = p.floats.next_z + 1;
    return p.spawn(
        c,
        .{
            .session = w.session,
            .target = .{ .placed = .{ .layer = .popup, .workspace = w } },
            .place = &place,
        },
    );
}

/// A popup the program in `own` opens without a ticket, anchored to its
/// own pane: no key press asked for it, so it is limited. It opens only
/// while a screen shows the pane, and screens show it only while they
/// show the pane; one at a time per pane; its principal is the caller's
/// child, and it is hung up when the pane goes or its program exits.
fn anchoredPopup(p: *Product, c: *proto.Call, own: *Pane) !void {
    if (!try p.admit(c, .spawn, .{ .kind = "pane", .id = own.id })) return;
    if (own.layer != .tile and own.layer != .float)
        return c.fail(
            "conflict.layer",
            "a popup anchors only to a tiled or floating pane",
            .{ .layer = wireLayer(own) },
        );
    if (own.sealedUp()) return fail(c, "conflict.removing");
    if (own.pane.status != null) return fail(c, "conflict.pane_exited");
    var viewers: std.ArrayList(*Screen) = .empty;
    try screens_mod.viewersOf(p, c.arena(), own, &viewers);
    if (viewers.items.len == 0)
        return c.fail("not_found.viewer", "no screen is showing the pane", .{ .pane = own.id });
    if (anchoredTo(p, own.id)) |open| return c.fail(
        "conflict.popup_open",
        "the pane already has a popup open",
        .{ .pane = own.id, .popup = open.id },
    );
    var place: Place = .{};
    place.float = (try floatOf(p, c, c.params)) orelse return;
    defer if (place.float) |f| f.destroy(p.a);
    place.float.?.anchor = try place.float.?.arena.allocator().dupe(u8, own.id);
    place.float.?.z = p.floats.next_z + 1;
    return p.spawn(
        c,
        .{
            .session = own.home(),
            .target = .{ .placed = .{ .layer = .popup, .workspace = own.workspace } },
            .place = &place,
        },
    );
}

/// The popup anchored to pane `id`, while it is not removed.
pub fn anchoredTo(p: *Product, id: []const u8) ?*Pane {
    for (p.panes.items) |x| if (!x.removed) if (x.float) |f| if (f.anchor) |at| if (eq(
        u8,
        at,
        id,
    )) return x;
    return null;
}

/// `pane.popup --scope=global`: a popup owned by no workspace or session.
/// It runs while no screen shows it. A ticket opens it on its
/// screen at once; without one it starts hidden everywhere.
fn globalPopup(p: *Product, c: *proto.Call) !void {
    if (!try p.admit(c, .spawn, .{ .kind = "popup", .id = "global" })) return;
    var shown_on: ?[]const u8 = null;
    var token: ?[32]u8 = null;
    if (c.str("ticket")) |given| {
        const t = (try screens_mod.liveTicket(p, c, given, .popup)) orelse return;
        if (t.screen.conn == null)
            return c.fail(
                "not_found.screen",
                "the ticket's screen has detached",
                .{ .screen = t.screen.id },
            );
        shown_on = t.screen.id;
        token = t.token;
    }
    var place: Place = .{ .ticket = token, .shown_on = shown_on };
    place.float = (try floatOf(p, c, c.params)) orelse return;
    defer if (place.float) |f| f.destroy(p.a);
    place.float.?.global = true;
    place.float.?.z = p.floats.next_z + 1;
    return p.spawn(
        c,
        .{
            .session = null,
            .target = .{ .placed = .{ .layer = .popup, .workspace = null } },
            .place = &place,
        },
    );
}

/// The launch parent of `c`: the live screen popup whose own program
/// makes the call (the popup pane's principal, not one it issued). A
/// popup opened with a screen ticket launches for that screen: the panes
/// its program opens with `pane.open`, `pane.split`, `pane.float`,
/// `workspace.create` or `run` are issued under the screen, so they
/// outlive the popup (a run's record and key stay the caller's). Only
/// while the popup runs and its screen is attached. Null when the caller
/// is no such popup.
///
/// The check binds to the popup's token, not to one process: whatever
/// runs in the popup pane with the token it inherits counts, as a
/// launchpad written as a script calls the CLI from child processes. That
/// is no wider than the popup itself: the token already carries every
/// right the popup has, and what it launches is bounded by those rights.
///
/// A global popup, a drawer or a popup whose screen detached is none: a
/// global popup is shown on many screens and outlives the key press that
/// opened it, so it belongs to no one screen, even when a ticket opened it.
pub fn launchParent(p: *Product, c: *const proto.Call) ?*Pane {
    const verb = c.verb.name;
    if (!eq(u8, verb, "pane.open") and
        !eq(u8, verb, "pane.split") and
        !eq(u8, verb, "pane.float") and
        !eq(u8, verb, "workspace.create") and
        !eq(u8, verb, "run")) return null;
    const who = c.conn.identity.principal;
    for (p.panes.items) |x| if (!x.removed and x.principal == who) {
        if (x.layer != .popup or x.pane.status != null) return null;
        const f = x.float orelse return null;
        if (f.global or f.orphaned or f.drawer != null) return null;
        const screen = f.screen orelse return null;
        return if (screen.conn != null) x else null;
    };
    return null;
}

/// Whether launch parent `popup`, called on `identity`, itself holds
/// grant `x` that a pane it opens would get: the delegation bound.
/// `self` is held when the popup may use the right on its own pane, a
/// `kind:id` scope when it may on that resource, and `*` only when every
/// principal of its chain holds the right on `*`.
pub fn launchpadHolds(p: *Product, identity: g.Identity, popup: *const Pane, x: g.Grant) bool {
    const now = g.nowSeconds();
    if (eq(u8, x.scope, "self"))
        return p.registry.allows(identity, x.right, .{ .kind = "pane", .id = popup.id }, now);
    if (!eq(u8, x.scope, "*")) {
        const colon = std.mem.indexOfScalar(u8, x.scope, ':') orelse return false;
        return p.registry.allows(
            identity,
            x.right,
            .{ .kind = x.scope[0..colon], .id = x.scope[colon + 1 ..] },
            now,
        );
    }
    if (!p.registry.connectionLive(identity, now)) return false;
    if (!chainHoldsAll(p, identity.principal, x.right)) return false;
    return switch (identity.floor) {
        .outside => true,
        .orphan => chainHoldsAll(p, g.unknown, x.right),
        .bound => |id| chainHoldsAll(p, id, x.right),
    };
}

fn chainHoldsAll(p: *Product, id: g.Id, right: g.Right) bool {
    var next: ?g.Id = id;
    for (0..128) |_| {
        const n = next orelse return true;
        const e = p.registry.get(n) orelse return false;
        for (e.grants) |held| {
            if (g.implies(held.right, right) and eq(u8, held.scope, "*")) break;
        } else return false;
        if (e.cap) |cap| if (!chainHoldsAll(p, cap, right)) return false;
        next = e.parent;
    }
    return false;
}

/// `popup.toggle`: show, hide or flip a global popup on one screen (the
/// ticket's, the one `screen` names, else the caller's own or `oneScreen`)
/// or on every screen viewing `from_pane`. The server keeps no per-screen
/// state: `screen.popup` tells each screen, which applies it.
fn toggle(p: *Product, c: *proto.Call) !void {
    const pid = c.str("pane").?;
    if (!try p.admit(c, .read, .{ .kind = "pane", .id = pid })) return;
    const x = p.pane(pid) orelse return fail(c, "not_found.pane");
    const global = if (x.float) |f| f.global else false;
    if ((x.layer != .popup and x.layer != .drawer) or !global)
        return c.fail(
            "conflict.layer",
            "only global popups are shown and hidden per screen",
            .{ .layer = wireLayer(x) },
        );
    const show: ?bool = if (json.get(c.params, "show")) |v|
        (if (v == .bool) v.bool else null)
    else
        null;
    return showOn(p, c, x, show);
}

/// Tell the screens the call names (`screens_mod.pickScreens`: its
/// ticket's, every one viewing `from_pane`, or the one `screen` names) to
/// show, hide (`show`) or flip global popup or drawer `x`. With none of
/// them: the caller's own screen, else `oneScreen`.
pub fn showOn(p: *Product, c: *proto.Call, x: *Pane, show: ?bool) !void {
    const a = c.arena();
    const picked = (try screens_mod.pickScreens(p, c, .{ .unnamed = .own })) orelse return;
    // A popup or drawer may always hide itself.
    const from = c.str("from_pane");
    const hides_itself = from != null and p.pane(from.?) == x and show != null and !show.?;
    if (picked.ticket == null and !hides_itself and
        !try screens_mod.admitScreens(p, c, picked.screens)) return;
    const screens = picked.screens;

    // A screen handing off gets an explicit state, kept for its new
    // connection (`hello`); an explicit one for a global popup or drawer it did not show
    // is kept too.
    const now = p.leaders.now();

    var batch = try Batch.init(p.events);
    defer batch.deinit();
    const res = try Product.resourceName(a, "pane", x.id);
    const ids = try a.alloc([]const u8, screens.len);
    const shows = try a.alloc(?bool, screens.len);
    for (screens, ids, shows) |screen, *id, *s| {
        id.* = screen.id;
        s.* = if (screen.handing(x.id, now)) |kept| show orelse !kept.show else show;
        if (s.* != null)
            if (screen.handoff) |*h| if (now < h.until and
                screen.handing(x.id, now) == null) try h.globals.ensureUnusedCapacity(p.a, 1);
        try batch.append(res, "screen.popup", .{ .screen = screen.id, .pane = x.id, .show = s.* });
    }

    try batch.reserve();
    for (screens, shows) |screen, s| {
        const v = s orelse continue;
        if (screen.handing(x.id, now)) |kept| {
            kept.show = v;
        } else if (screen.handoff) |*h| if (now < h.until) {
            const owned = p.a.dupe(u8, x.id) catch continue;
            h.globals.appendAssumeCapacity(.{ .pane = owned, .show = v });
        };
    }

    try c.ok(.{ .pane = x.id, .screens = ids });
    batch.commit();
    if (picked.ticket) |t| screens_mod.consume(p, t.token);
}

/// Needs write on `popup:global`: presets shape floats and popups, and a
/// desktop that holds it needs no write on any session.
fn register(p: *Product, c: *proto.Call) !void {
    if (!try p.admit(c, .write, .{ .kind = "popup", .id = "global" })) return;
    const name = c.str("name").?;
    if (!namespaced_id.valid(name)) return geometryInvalid(c, "name");
    if (!namespaces.mayRegister(
        c.conn.identity.principal,
        c.namespace(),
        namespaced_id.of(name),
        namespaces.scope(c),
    )) return c.fail(
        "denied.namespace",
        "the preset name must be in the caller's namespace (the owner may use any but venomx.*)",
        .{ .id = name, .namespace = c.namespace() },
    );

    const spec = switch (specOf(c.params)) {
        .ok => |s| s,
        .failed => |param| return geometryInvalid(c, param),
    };

    const existing = p.floats.registeredPreset(name);
    if (existing == null and p.floats.registered.items.len >= max_registered)
        return c.fail(
            "conflict.preset_limit",
            "too many registered presets",
            .{ .limit = @as(u64, max_registered) },
        );

    const r = try p.a.create(Registered);
    var committed = false;
    defer if (!committed) p.a.destroy(r);
    r.arena = .init(p.a);
    defer if (!committed) r.arena.deinit();
    const x = r.arena.allocator();
    const bind = std.meta.stringToEnum(segments.Bind, c.str("bind").?).?;
    // Field by field: `x` allocates in `r.arena`, which a whole-struct
    // assignment would copy over.
    r.name = try x.dupe(u8, name);

    r.spec = try spec.dupe(x);
    r.conn = if (bind == .connection) c.conn else null;
    r.principal = c.conn.identity.principal;
    if (existing == null) try p.floats.registered.ensureUnusedCapacity(p.a, 1);
    try c.ok(.{ .name = name, .layer = "registered" });
    if (existing) |old| {
        for (p.floats.registered.items) |*slot| if (slot.* == old) {
            slot.* = r;
        };
        old.destroy(p.a);
    } else p.floats.registered.appendAssumeCapacity(r);

    committed = true;
    reresolve(p);
}

/// `pane.place`: re-geometry a float, float a tiled pane, or tile a float.
pub fn panePlace(p: *Product, c: *proto.Call, pane: *Pane) !void {
    const a = c.arena();
    const w = pane.workspace orelse return c.fail(
        "conflict.layer",
        "a drawer or global popup is in no workspace",
        .{ .layer = @tagName(pane.layer) },
    );

    if (!try c.authorize(.write, .{ .kind = "workspace", .id = w.id })) return;
    if (pane.layer == .popup or pane.layer == .drawer)
        return c.fail(
            "conflict.layer",
            "popups and drawers cannot be placed",
            .{ .layer = @tagName(pane.layer) },
        );

    if (pane.sealed > 0 or w.sealed > 0) return fail(c, "conflict.removing");
    if (pane.archive != null)
        return c.fail(
            "conflict.layer",
            "restored archives keep their layer; relaunch first",
            .{ .layer = @tagName(pane.layer) },
        );

    const float_v = json.get(c.params, "float");
    const tile_v = json.get(c.params, "tile");
    if ((float_v == null) == (tile_v == null))
        return c.fail(
            "invalid_params.place",
            "give exactly one of float or tile",
            .{ .param = "float" },
        );

    if (w.revision == proto.events.max_seq) return error.Overflow;
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    const wres = try Product.resourceName(a, "workspace", w.id);
    const pres = try Product.resourceName(a, "pane", pane.id);
    if (float_v) |fv| {
        const f = (try floatOf(p, c, fv)) orelse return;
        var keep = false;
        defer if (!keep) f.destroy(p.a);
        f.z = if (pane.float) |old| old.z else p.floats.next_z + 1;
        var nodes: ?[]layout.Node = null;
        defer if (!keep) if (nodes) |n| p.a.free(n);
        // `pane.placed` first, so a screen never sees the pane in
        // neither layer and moves its focus away.
        try batch.append(
            pres,
            "pane.placed",
            .{ .pane = pane.id, .workspace = w.id, .layer = "float", .float = try f.wire(a) },
        );
        if (pane.layer == .tile) {
            nodes = try layout.edit(p.a, w.nodes, pane.id, null);
            try batch.append(
                wres,
                "workspace.layout_changed",
                .{
                    .workspace = w.id,
                    .session = w.session.id,
                    .revision = w.revision + 1,
                    .nodes = nodes.?,
                },
            );
        }
        try batch.reserve();
        try c.ok(.{ .pane = pane.id, .layer = "float" });
        keep = true;
        if (nodes) |n| {
            p.a.free(w.nodes);
            w.nodes = n;
            w.revision += 1;
            p.floats.next_z += 1;
        }
        if (pane.float) |old| old.destroy(p.a);
        pane.float = f;
        pane.layer = .float;
        dropSlot(p, pane);
        batch.commit();
        return;
    }

    const t = tile_v.?;
    const target = json.str(t, "target");
    const axis_text = json.str(t, "axis");
    const removed_nodes = if (pane.layer == .tile)
        try layout.edit(a, w.nodes, pane.id, null)
    else
        w.nodes;

    var nodes: []layout.Node = undefined;
    if (removed_nodes.len == 0) {
        nodes = try p.a.dupe(layout.Node, &.{.{ .kind = .pane, .pane = pane.id }});
    } else {
        const tid = target orelse return c.fail(
            "invalid_params.place",
            "tile.target is required while the workspace has tiled panes",
            .{ .param = "tile.target" },
        );
        const axis = std.meta.stringToEnum(layout.Axis, axis_text orelse "") orelse return c.fail(
            "invalid_params.place",
            "tile.axis is cols or rows",
            .{ .param = "tile.axis" },
        );
        const present = for (removed_nodes) |n| {
            if (n.kind == .pane and eq(u8, n.pane.?, tid)) break true;
        } else false;
        if (!present or eq(u8, tid, pane.id))
            return c.fail(
                "invalid_params.place",
                "tile.target is not another tiled pane of this workspace",
                .{ .param = "tile.target" },
            );
        nodes = try layout.editSplit(
            p.a,
            removed_nodes,
            tid,
            .{ .kind = .pane, .pane = pane.id, .axis = axis },
            Product.PaneSizes{ .product = p },
        );
    }

    var keep = false;
    defer if (!keep) p.a.free(nodes);
    try batch.append(
        wres,
        "workspace.layout_changed",
        .{ .workspace = w.id, .session = w.session.id, .revision = w.revision + 1, .nodes = nodes },
    );

    try batch.append(pres, "pane.placed", .{ .pane = pane.id, .workspace = w.id, .layer = "tile" });
    try batch.reserve();
    try c.ok(.{ .pane = pane.id, .layer = "tile" });
    keep = true;
    p.a.free(w.nodes);
    w.nodes = nodes;
    w.revision += 1;
    if (pane.float) |old| old.destroy(p.a);
    pane.float = null;
    pane.layer = .tile;
    dropSlot(p, pane);
    batch.commit();
}

/// A placed pane is no longer stashed: its slot is forgotten.
fn dropSlot(p: *Product, pane: *Pane) void {
    if (pane.slot) |x| @import("stash.zig").free(p.a, x);
    pane.slot = null;
}

pub fn paneRaise(p: *Product, c: *proto.Call, pane: *Pane) !void {
    const w = pane.workspace orelse return c.fail(
        "conflict.layer",
        "a drawer or global popup is in no workspace",
        .{ .layer = @tagName(pane.layer) },
    );
    if (!try c.authorize(.write, .{ .kind = "workspace", .id = w.id })) return;
    if (pane.layer == .stash)
        return c.fail("conflict.stashed", "the pane is stashed; show it first", null);
    const f = pane.float orelse return c.fail(
        "conflict.layer",
        "only floating panes and popups have a z-order",
        .{ .layer = "tile" },
    );
    if (p.floats.next_z == std.math.maxInt(u64)) return error.Overflow;
    const z = p.floats.next_z + 1;
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(c.arena(), "pane", pane.id),
        "pane.raised",
        .{ .pane = pane.id, .workspace = w.id, .z = z },
    );
    try batch.reserve();
    try c.ok(.{ .pane = pane.id, .z = z });
    p.floats.next_z = z;
    f.z = z;
    batch.commit();
}

/// Re-resolve every float after a config or preset change; each changed
/// one is announced with `pane.placed`.
pub fn reresolve(p: *Product) void {
    var scratch = std.heap.ArenaAllocator.init(p.a);
    defer scratch.deinit();
    const a = scratch.allocator();
    for (p.panes.items) |pane| if (!pane.removed) if (pane.float) |f| {
        const changed = p.floats.place(f) catch continue;
        // A stashed float's new geometry goes out when it is shown.
        if (!changed or pane.layer == .stash) continue;
        const wire = f.wire(a) catch continue;
        const res = Product.resourceName(a, "pane", pane.id) catch continue;
        p.events.append(
            res,
            "pane.placed",
            .{
                .pane = pane.id,
                .workspace = pane.workspaceId(),
                .layer = @tagName(pane.layer),
                .float = wire,
            },
        ) catch {};
    };
}

/// The cfg store's active `floats` each reactor turn: a reload (a new
/// snapshot) re-resolves every float.
pub fn configure(p: *Product, config: Config) void {
    if (std.meta.eql(p.floats.config, config)) return;
    p.floats.config = config;
    reresolve(p);
}

/// Connection closed: the screen's popups close, its tickets can no
/// longer be used (`not_found.screen`), its connection-bound presets go.
pub fn closed(p: *Product, conn: *proto.Connection) void {
    var dropped = false;
    var i: usize = 0;
    while (i < p.floats.registered.items.len) {
        const r = p.floats.registered.items[i];
        if (r.conn == conn) {
            _ = p.floats.registered.orderedRemove(i);
            r.destroy(p.a);
            dropped = true;
        } else i += 1;
    }
    if (dropped) reresolve(p);
}

pub fn tick(p: *Product) !void {
    // A removed session's drawers go with it.
    for (p.panes.items) |pane| if (!pane.removed) if (pane.float) |f| if (f.drawer) |d|
        if (d.session.removed) {
            f.orphaned = true;
        };

    // An anchored popup goes with its pane: once the pane is removed or
    // its program exits.
    for (p.panes.items) |pane| if (!pane.removed) if (pane.float) |f| if (f.anchor) |id| {
        const gone = if (p.pane(id)) |x| x.pane.status != null else true;
        if (gone) f.orphaned = true;
    };

    // Orphaned popups: SIGHUP their group; replaced or cleared drawers:
    // SIGKILL, so the old pane is gone at once; on_exit
    // removal follows the exit.
    if (!p.shutting_down)
        for (p.panes.items) |pane| if (!pane.removed) if (pane.float) |f| if (f.orphaned and
            !f.hung_up)
        {
            f.hung_up = true;
            if (pane.pane.status == null and pane.leader != null)
                try p.hangUp(pane, f.drawer != null);
        };

    // Revoked principals' presets go.
    var dropped = false;
    var i: usize = 0;
    while (i < p.floats.registered.items.len) {
        const r = p.floats.registered.items[i];
        if (r.principal != g.owner) if (p.registry.get(r.principal)) |entry| if (entry.revoked) {
            _ = p.floats.registered.orderedRemove(i);
            r.destroy(p.a);
            dropped = true;
            continue;
        };
        i += 1;
    }

    if (dropped) reresolve(p);
}

/// `near`: the largest live tiled pane of the session whose tags match
/// and that the caller may split. Null without `near` or a match; false
/// when the call has been answered.
pub const Near = union(enum) { none, pane: *Pane, answered };

pub fn nearSource(p: *Product, c: *proto.Call, s: *Session) !Near {
    return nearSourceAs(p, c, s, c.conn.identity);
}

/// `nearSource` for panes `who` may spawn on (a ticketed `pane.open`: the
/// ticket's screen).
pub fn nearSourceAs(p: *Product, c: *proto.Call, s: *Session, who: g.Identity) !Near {
    const v = json.get(c.params, "near") orelse return .none;
    const pairs = switch (try parsePairs(c.arena(), v, "near", true)) {
        .ok => |x| x,
        .failed => |f| {
            try c.fail("invalid_params.tags", "invalid near tags", f);
            return .answered;
        },
    };
    if (pairs.len == 0) return .none;
    var found: std.ArrayList(*Pane) = .empty;
    var leaves: std.ArrayList(layout.Leaf) = .empty;
    const now = g.nowSeconds();
    for (p.panes.items) |x| {
        if (x.removed or x.layer != .tile or x.archive != null or x.home() != s) continue;
        if (x.sealed > 0 or x.workspace.?.sealed > 0 or x.pane.terminating or x.pane.status != null)
            continue;
        if (!x.tags.matches(pairs)) continue;
        if (!p.registry.allows(who, .spawn, .{ .kind = "pane", .id = x.id }, now)) continue;
        try found.append(c.arena(), x);
        try leaves.append(c.arena(), leafOf(x));
    }
    const pick = layout.autoSplit(leaves.items) orelse return .none;
    return .{ .pane = found.items[pick.index] };
}

pub fn leafOf(pane: *const Pane) layout.Leaf {
    const size = pane.pane.vt.size();
    return .{ .cols = size.cols, .rows = size.rows };
}

/// The axis that keeps the halves closest to square (cells are about twice
/// as tall as wide).
pub fn autoAxis(pane: *const Pane) layout.Axis {
    return layout.longerSide(leafOf(pane));
}

/// Floats whose preset names nothing fall back to floats.default.
pub fn doctor(r: *cli.doctor.Report, p: *Product) !void {
    const fix = try r.command("{s} config get --key floats.presets --json", r.tool);
    var names: std.ArrayList(u8) = .empty;
    var n: usize = 0;
    for (p.panes.items) |pane| if (!pane.removed) if (pane.float) |f| if (f.unknown) {
        n += 1;
        if (n <= 4) try names.print(
            r.arena,
            "{s}{s} ({s})",
            .{ if (n > 1) ", " else "", pane.id, f.preset.? },
        );
    };

    if (n > 0) {
        try r.addWhy(
            "floats.presets",
            .warn,
            try r.print(
                "{d} float(s) use an unknown preset and fall back to floats.default: {s}",
                .{ n, names.items },
            ),
            "the preset is not in floats.presets and nothing registered it; add it to " ++
                "floats.presets, or place the float with a known preset",
            fix,
        );
    } else try r.add(
        "floats.presets",
        .ok,
        try r.print(
            "{d} config presets, {d} registered presets; every float's preset is known",
            .{ p.floats.config.presets.entries.len, p.floats.registered.items.len },
        ),
        fix,
    );

    var floats: usize = 0;
    var popups: usize = 0;
    for (p.panes.items) |pane| if (!pane.removed) switch (pane.layer) {
        .float => floats += 1,
        .popup => popups += 1,
        .tile, .stash, .drawer => {},
    };

    try r.add(
        "floats.layer",
        .ok,
        try r.print(
            "{d} floating panes, {d} popups, {d} popup tickets outstanding, {d} " ++
                "denied.popup_ticket",
            .{ floats, popups, p.screens.tickets.items.len, p.screens.denied_tickets },
        ),
        try r.command("{s} pane list --json", r.tool),
    );
}

/// Workspace-level float list for `workspace.get`, in z order.
pub const FloatItem = struct { pane: []const u8, layer: []const u8, z: u64 };

pub fn workspaceFloats(a: std.mem.Allocator, p: *Product, w: *Workspace) ![]const FloatItem {
    var out: std.ArrayList(FloatItem) = .empty;
    for (p.panes.items) |pane| if (!pane.removed and
        pane.workspace == w and
        pane.layer == .float) try out.append(
        a,
        .{ .pane = pane.id, .layer = "float", .z = pane.float.?.z },
    );
    std.mem.sort(FloatItem, out.items, {}, struct {
        fn lt(_: void, x: FloatItem, y: FloatItem) bool {
            return x.z < y.z;
        }
    }.lt);
    return out.items;
}

test "resolution: default, registered, config preset, explicit; unknown falls back" {
    var state: State = .{};
    defer state.deinit(std.testing.allocator);
    state.config.presets = .{
        .entries = &.{
            .{ .name = "venom.settings", .value = .{ .width = "80%", .title = "venom settings" } },
        },
    };
    var res = state.resolve("venom.settings", .{ .height = "10" });
    try std.testing.expectEqual(Size{ .percent = 80 }, res.geometry.width);
    try std.testing.expectEqual(Size{ .cells = 10 }, res.geometry.height);
    try std.testing.expectEqualStrings("venom settings", res.geometry.title);
    try std.testing.expect(!res.unknown);
    res = state.resolve("venomx.launchpad", .{});
    try std.testing.expect(!res.unknown);
    try std.testing.expectEqual(Size{ .cells = 76 }, res.geometry.width);
    try std.testing.expectEqual(Anchor.top, res.geometry.anchor);
    res = state.resolve("venom.nope", .{});
    try std.testing.expect(res.unknown);
    try std.testing.expectEqual(Size{ .percent = 70 }, res.geometry.width);
    try (Config{}).check();
    try std.testing.expectError(
        error.InvalidConfig,
        (Config{ .presets = .{ .entries = &.{.{ .name = "mine", .value = .{} }} } }).check(),
    );
    try std.testing.expectError(
        error.InvalidConfig,
        (Config{ .default = .{ .width = "0%" } }).check(),
    );
}
