//! Registered key binds: server state, so every presentation screen sees
//! them. `keys.register|unregister|list|emit`, `keys.changed`, and the
//! resolved report (overrides, overlaps) that `doctor` shares. Also the
//! key hints an app sets on its own pane (`keys.hint`).

const std = @import("std");
const omitNull = @import("proto").json.omitNull;
const proto = @import("proto");
const g = proto.grants;
const json = proto.json;
const keys = @import("../core/root.zig").keys;
const ct = @import("term_chrome").tags;
const namespaces = @import("namespaces.zig");
const segments = @import("../status/root.zig").segments;
const screens = @import("screens.zig");
const product_mod = @import("product.zig");
const pane_open = @import("pane_open.zig");
const Product = product_mod.Product;
const Batch = product_mod.Batch;
const cli = @import("cli");
const cfg = @import("cfg");
const Value = std.json.Value;
const eq = std.mem.eql;

pub const max_registrations = 32;

pub const Registered = struct {
    arena: std.heap.ArenaAllocator,
    reg: keys.Registration,
    bind: segments.Bind,
    /// The registering connection for `bind = connection`.
    conn: ?*proto.Connection,
    principal: g.Id,

    fn destroy(self: *Registered, a: std.mem.Allocator) void {
        self.arena.deinit();
        a.destroy(self);
    }
};

/// The key hints one pane's app set (`keys.hint`).
pub const PaneHints = struct {
    arena: std.heap.ArenaAllocator,
    pane: []const u8,
    hints: []const keys.AppHint,
    /// The app waits for the next key (`capture`).
    capture: bool = false,

    fn destroy(self: *PaneHints, a: std.mem.Allocator) void {
        self.arena.deinit();
        a.destroy(self);
    }
};

pub const Registry = struct {
    items: std.ArrayList(*Registered) = .empty,
    revision: u64 = 0,
    /// The user and defaults layers (the cfg store in `serve`).
    source: ?keys.ConfigSource = null,
    /// Panes with hints. An entry whose pane is gone is dropped at the next
    /// `keys.hint` and never listed.
    hints: std.ArrayList(*PaneHints) = .empty,

    pub fn deinit(self: *Registry, a: std.mem.Allocator) void {
        for (self.items.items) |r| r.destroy(a);
        self.items.deinit(a);
        for (self.hints.items) |h| h.destroy(a);
        self.hints.deinit(a);
    }

    pub fn find(self: *const Registry, name: []const u8) ?*Registered {
        for (self.items.items) |r| if (eq(u8, r.reg.name, name)) return r;
        return null;
    }

    fn remove(self: *Registry, r: *Registered) void {
        for (self.items.items, 0..) |x, i| if (x == r) {
            _ = self.items.orderedRemove(i);
            return;
        };
    }

    /// The registrations, in registration order. Allocates in `a`.
    pub fn list(
        self: *const Registry,
        a: std.mem.Allocator,
        without: ?*const Registered,
    ) ![]keys.Registration {
        var out: std.ArrayList(keys.Registration) = .empty;
        for (self.items.items) |r| if (r != without) try out.append(a, r.reg);
        return out.items;
    }
};

/// Every bind (built-in, registered, config) resolved, with the problems
/// (overlaps and overrides) that `keys.list` and `doctor` report.
/// Allocates into `a`.
pub fn report(p: *Product, a: std.mem.Allocator) !keys.All {
    const layers: keys.ConfigLayers = if (p.keytables.source) |src| try src.layers(a) else .{};
    return keys.collect(a, layers, try p.keytables.list(a, null));
}

fn invalid(c: *proto.Call, f: keys.Failure) !void {
    return c.fail(
        "invalid_params.bindings",
        "invalid key binds",
        .{ .param = f.param, .reason = f.reason },
    );
}

/// Registered key binds: `keys:root`, inside `server:root`.
const root: g.Resource = .{ .kind = "keys", .id = "root" };

fn nameDenied(c: *proto.Call, name: []const u8) !void {
    return c.fail(
        "denied.namespace",
        "the name must be the caller's namespace (the owner may use any but venomx)",
        .{ .id = name, .namespace = c.namespace() },
    );
}

pub fn call(p: *Product, c: *proto.Call) !void {
    const verb = c.verb.name;
    if (eq(u8, verb, "keys.register")) return register(p, c);
    if (eq(u8, verb, "keys.unregister")) return unregister(p, c);
    if (eq(u8, verb, "keys.list")) return list(p, c);
    if (eq(u8, verb, "keys.emit")) return emit(p, c);
    if (eq(u8, verb, "keys.hint")) return hint(p, c);
    unreachable;
}

/// The hints set on pane `id`; empty when none.
pub fn paneHints(p: *Product, id: []const u8) []const keys.AppHint {
    if (p.pane(id) == null) return &.{};
    for (p.keytables.hints.items) |h| if (eq(u8, h.pane, id)) return h.hints;
    return &.{};
}

/// `keys.hint`: set the hints of the caller's own pane (or of `pane`, with
/// write on it), replacing what was set; none clears them. Display only:
/// the key line and the menu name them while the pane has focus, and the
/// app reads the keys itself. With `capture`, the app asks for the next
/// key whatever the screen binds (`mayCapture`).
fn hint(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    const pane_id = c.str("pane") orelse if (pane_open.ownPane(p, c)) |own|
        own.id
    else
        return c.fail(
            "invalid_params.pane",
            "the caller runs in no pane; give pane",
            .{ .param = "pane" },
        );

    if (!try p.admit(c, .write, .{ .kind = "pane", .id = pane_id })) return;
    const pane = p.pane(pane_id) orelse return c.fail(
        "not_found.pane",
        "no such pane",
        struct {}{},
    );

    const capture = c.flag("capture");
    if (capture and !mayCapture(p, c, pane))
        return c.fail(
            "denied.capture",
            "only the program of a popup a key opened can ask for the next key, for its own pane",
            .{ .pane = pane.id },
        );

    const layers: keys.ConfigLayers = if (p.keytables.source) |src| try src.layers(a) else .{};
    const vars = layers.config.settings().vars();
    const given = json.get(c.params, "hints") orelse Value{ .array = .init(a) };
    const parsed = (try keys.hintsFromJson(a, given, vars)) orelse return c.fail(
        "invalid_params.hints",
        "a hint needs a key and a 1-40 byte label (short, too), at most 32 hints",
        .{ .param = "hints" },
    );

    const pa = p.a;
    // Hints of panes that are gone go first.
    var i: usize = 0;
    while (i < p.keytables.hints.items.len) {
        const h = p.keytables.hints.items[i];
        if (p.pane(h.pane) == null) {
            _ = p.keytables.hints.swapRemove(i);
            h.destroy(pa);
        } else i += 1;
    }

    const existing: ?usize = for (p.keytables.hints.items, 0..) |h, j| {
        if (eq(u8, h.pane, pane.id)) break j;
    } else null;

    var next: ?*PaneHints = null;
    errdefer if (next) |x| x.destroy(pa);
    if (parsed.len > 0 or capture) {
        const x = try pa.create(PaneHints);
        x.arena = .init(pa);
        next = x;
        const xa = x.arena.allocator();
        x.pane = try xa.dupe(u8, pane.id);
        x.hints = try copyHints(xa, parsed);
        x.capture = capture;
        if (existing == null) try p.keytables.hints.ensureUnusedCapacity(pa, 1);
    }

    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(a, "pane", pane.id),
        "keys.hints_changed",
        .{ .pane = pane.id, .hints = parsed, .capture = capture },
    );

    try batch.reserve();
    try c.ok(.{ .pane = pane.id, .hints = parsed, .capture = capture });
    if (existing) |j| {
        const old = p.keytables.hints.items[j];
        if (next) |x| p.keytables.hints.items[j] = x else _ = p.keytables.hints.swapRemove(j);
        old.destroy(pa);
    } else if (next) |x| p.keytables.hints.appendAssumeCapacity(x);

    next = null;
    batch.commit();
}

/// Whether the caller may ask for the next key on `pane`: the pane is its
/// own and a popup a key opened (a screen's ticket, or a global popup),
/// not one a program opened by itself. Screens apply it only while the
/// popup has their focus, for one key, and never to the lock, unlock and
/// quit keys.
fn mayCapture(p: *Product, c: *proto.Call, pane: *product_mod.Pane) bool {
    const own = pane_open.ownPane(p, c) orelse return false;
    if (own != pane or pane.layer != .popup) return false;
    const f = pane.float orelse return false;
    return f.anchor == null;
}

fn copyHints(a: std.mem.Allocator, hints: []const keys.AppHint) ![]const keys.AppHint {
    const out = try a.alloc(keys.AppHint, hints.len);
    for (hints, out) |h, *dst| dst.* = .{
        .key = try a.dupe(u8, h.key),
        .label = try a.dupe(u8, h.label),
        .short = if (h.short) |x| try a.dupe(u8, x) else null,
    };
    return out;
}

/// One `key_hints` entity per live pane with hints, for `state.snapshot`.
pub fn appendSnapshot(
    p: *Product,
    a: std.mem.Allocator,
    out: *std.ArrayList(proto.events.Entity),
) !void {
    for (p.keytables.hints.items) |h| if (p.pane(h.pane) != null) try out.append(a, .{
        .resource = try Product.resourceName(a, "pane", h.pane),
        .entity_type = "key_hints",
        .content = try omitNull(a, .{ .pane = h.pane, .hints = h.hints, .capture = h.capture }),
        .event_types = &.{"keys.hints_changed"},
    });
}

fn register(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    if (!try p.admit(c, .write, root)) return;
    const name = c.str("name").?;
    if (!keys.validName(name)) return invalid(c, .{ .param = "name", .reason = "name" });
    if (!namespaces.mayRegister(
        c.conn.identity.principal,
        c.namespace(),
        name,
        namespaces.scope(c),
    ))
        return nameDenied(c, name);
    const layers: keys.ConfigLayers = if (p.keytables.source) |s| try s.layers(a) else .{};
    const vars = layers.config.settings().vars();
    var reg: keys.Registration = .{ .name = name };
    if (json.get(c.params, "binds")) |v| {
        reg.binds = (try bindRecords(a, v)) orelse
            return invalid(c, .{ .param = "binds", .reason = "bind" });
    }

    if (json.get(c.params, "labels")) |v| {
        reg.labels = (try labelRecords(a, v)) orelse
            return invalid(c, .{ .param = "labels", .reason = "label" });
    }

    // Validate into scratch first; the stored copy lives in its own arena.
    var mine: std.ArrayList(keys.Bind) = .empty;
    var levels: std.ArrayList(keys.Level) = .empty;
    switch (try keys.registrationBinds(a, reg, vars, &mine, &levels)) {
        .failed => |f| return invalid(c, f),
        .ok => {},
    }

    // One registration binds no key twice, nor one key that begins another.
    for (mine.items, 0..) |x, i| for (mine.items[0..i]) |y| if (eq(u8, x.map, y.map) and
        x.seq.overlaps(&y.seq) and
        ct.compatible(x.when, y.when))
        return invalid(
            c,
            .{ .param = try std.fmt.allocPrint(a, "binds.{d}.keys", .{i}), .reason = "overlap" },
        );

    // A key another registrant holds is refused: the holder keeps it.
    const existing = p.keytables.find(name);
    var held: std.ArrayList(keys.Bind) = .empty;
    var held_levels: std.ArrayList(keys.Level) = .empty;
    for (p.keytables.items.items) |r| if (r != existing) {
        _ = try keys.registrationBinds(a, r.reg, vars, &held, &held_levels);
    };

    for (mine.items) |x| for (held.items) |y| if (eq(u8, x.map, y.map) and
        x.seq.overlaps(&y.seq) and
        ct.compatible(x.when, y.when))
        return c.fail(
            "conflict.key",
            "another registrant holds the key",
            .{ .map = x.map, .keys = try x.seq.text(a), .holder = y.owner orelse "" },
        );

    if (existing == null and p.keytables.items.items.len >= max_registrations)
        return c.fail(
            "conflict.key",
            "too many key registrations",
            .{ .map = "", .keys = "", .holder = "" },
        );

    const pa = p.a;
    const r = try pa.create(Registered);
    var committed = false;
    defer if (!committed) pa.destroy(r);
    r.arena = .init(pa);
    defer if (!committed) r.arena.deinit();
    r.reg = try copy(keys.Registration, r.arena.allocator(), reg);
    const bind_mode = std.meta.stringToEnum(segments.Bind, c.str("bind").?).?;
    r.bind = bind_mode;
    r.conn = if (bind_mode == .connection) c.conn else null;
    r.principal = c.conn.identity.principal;
    // `shadowed`: this registration's binds that a config bind overrides.
    var others = try p.keytables.list(a, existing);
    others = try std.mem.concat(a, keys.Registration, &.{ others, &.{r.reg} });
    const all = try keys.collect(a, layers, others);
    var shadowed: std.ArrayList(Value) = .empty;
    for (all.keymap.problems) |x| if (x.bind.source == .registered and
        eq(u8, x.bind.owner orelse "", name) and
        x.kind == .override) try shadowed.append(a, try keys.problemJson(a, x));

    if (existing == null) try p.keytables.items.ensureUnusedCapacity(pa, 1);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        "keys:root",
        "keys.changed",
        .{ .layer = "registered", .name = name, .revision = p.keytables.revision + 1 },
    );

    try batch.reserve();
    try c.ok(.{ .name = name, .layer = "registered", .shadowed = shadowed.items });
    p.keytables.revision += 1;
    if (existing) |old| {
        for (p.keytables.items.items) |*slot| if (slot.* == old) {
            slot.* = r;
        };
        old.destroy(pa);
    } else p.keytables.items.appendAssumeCapacity(r);

    batch.commit();
    committed = true;
}

/// A deep copy of `v` (a registration or one of its parts) in `a`.
fn copy(comptime T: type, a: std.mem.Allocator, v: T) error{OutOfMemory}!T {
    switch (@typeInfo(T)) {
        .pointer => |p| {
            if (p.size != .slice) @compileError("copy: not a slice: " ++ @typeName(T));
            if (p.child == u8) return a.dupe(u8, v);
            const out = try a.alloc(p.child, v.len);
            for (v, out) |x, *y| y.* = try copy(p.child, a, x);
            return out;
        },
        .optional => |o| return if (v) |x| try copy(o.child, a, x) else null,
        .@"struct" => |s| {
            var out: T = v;
            inline for (s.field_names, s.field_types) |name, F|
                @field(out, name) = try copy(F, a, @field(v, name));
            return out;
        },
        else => return v,
    }
}

/// `[{map, keys, do, args, exec, emit, label, short, section, when}]`
/// (borrowed from `v`); null when malformed.
fn bindRecords(a: std.mem.Allocator, v: Value) !?[]keys.RegisteredBind {
    if (v != .array) return null;
    const out = try a.alloc(keys.RegisteredBind, v.array.items.len);
    for (v.array.items, out) |item, *dst| {
        if (item != .object) return null;
        const o = item.object;
        dst.* = .{ .keys = json.str(item, "keys") orelse return null };
        inline for (.{ "map", "do", "args", "label", "short", "section" }) |name| {
            if (o.get(name)) |x| @field(dst, name) = if (x == .string) x.string else return null;
        }
        if (o.get("exec")) |e| {
            if (e != .array) return null;
            const argv = try a.alloc([]const u8, e.array.items.len);
            for (e.array.items, argv) |x, *arg_| arg_.* = if (x == .string)
                x.string
            else
                return null;
            dst.exec = argv;
        }
        if (o.get("emit")) |e| dst.emit = if (e == .bool) e.bool else return null;
        if (o.get("when")) |w| dst.when = (try keys.tagsFromJson(a, w)) orelse return null;
    }
    return out;
}

/// `[{map, keys, label, section}]` (borrowed from `v`); null when malformed.
fn labelRecords(a: std.mem.Allocator, v: Value) !?[]keys.RegisteredLabel {
    if (v != .array) return null;
    const out = try a.alloc(keys.RegisteredLabel, v.array.items.len);
    for (v.array.items, out) |item, *dst| {
        if (item != .object) return null;
        const o = item.object;
        dst.* = .{
            .keys = json.str(item, "keys") orelse return null,
            .label = json.str(item, "label") orelse return null,
            .section = json.str(item, "section"),
        };
        if (o.get("map")) |x| dst.map = if (x == .string) x.string else return null;
    }
    return out;
}

/// True when `r` binds `key` to an emit for itself.
fn emits(r: *const keys.Registration, key: []const u8) bool {
    for (r.binds) |b| if (b.emit and eq(u8, b.keys, key)) return true;
    return false;
}

/// `keys.emit`: a screen ran an emit bind; `keys.invoked` tells the
/// registrant, on the session's event stream. The screen names its focused
/// pane, else (on an empty workspace) its workspace, else its session. Its
/// ticket reaches the registrant alone and is then its to spend (and the
/// screen's), no one else's.
fn emit(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    var pane_id: ?[]const u8 = null;
    var workspace_id: ?[]const u8 = null;
    var session_id: []const u8 = undefined;
    if (c.str("pane")) |id| {
        if (!try p.admit(c, .write, .{ .kind = "pane", .id = id })) return;
        const pane = p.pane(id) orelse return c.fail("not_found.pane", "no such pane", struct {}{});
        pane_id = pane.id;
        workspace_id = pane.workspaceId();
        // A global popup is in no session: the screen's own.
        session_id = pane.sessionId() orelse if (p.screens.of(c.conn)) |y|
            (if (y.session.len > 0) y.session else null) orelse return c.fail(
                "not_found.session",
                "no such session",
                struct {}{},
            )
        else
            return c.fail("not_found.session", "no such session", struct {}{});
    } else if (c.str("workspace")) |id| {
        if (!try p.admit(c, .write, .{ .kind = "workspace", .id = id })) return;
        const w = p.workspace(id) orelse return c.fail(
            "not_found.workspace",
            "no such workspace",
            struct {}{},
        );
        workspace_id = w.id;
        session_id = w.session.id;
    } else if (c.str("session")) |id| {
        if (!try p.admit(c, .write, .{ .kind = "session", .id = id })) return;
        const sn = p.session(id) orelse return c.fail(
            "not_found.session",
            "no such session",
            struct {}{},
        );
        session_id = sn.id;
    } else return c.fail(
        "invalid_params.pane",
        "give pane, workspace or session",
        .{ .param = "pane" },
    );

    const name = c.str("name").?;
    const key = c.str("keys").?;
    const r = p.keytables.find(name) orelse return c.fail(
        "not_found.keys",
        "no such key registration",
        .{ .name = name },
    );

    if (!emits(&r.reg, key))
        return c.fail(
            "not_found.keys",
            "the registration has no emit bind for these keys",
            .{ .name = name },
        );

    // A ticket vouches for a real keypress, so only the screen that
    // minted it may pass it on, once, to this registrant; it stays
    // unspent for screen.focus.
    const ticket = c.str("ticket");

    if (ticket) |t| if (screens.ownTicketProblem(p, c.conn, t, r.principal)) |reason| {
        p.screens.denied_tickets += 1;
        return c.fail(
            "denied.screen_ticket",
            "a valid screen ticket from the screen's own binding is required",
            .{ .reason = reason },
        );
    };

    const value = .{
        .name = name,
        .keys = key,
        .pane = pane_id,
        .workspace = workspace_id,
        .session = session_id,
        .ticket = ticket,
    };

    var batch = try Batch.init(p.events);
    defer batch.deinit();
    const resource = try Product.resourceName(a, "session", session_id);
    // The ticket goes to the registrant alone; every other reader of the
    // session gets the event without it, with isolation on or off.
    if (ticket == null) try batch.append(resource, "keys.invoked", value) else {
        var open = value;
        open.ticket = null;
        try batch.appendHeld(resource, "keys.invoked", value, r.principal, open);
    }

    try batch.reserve();
    // Only the registrant (or the screen) spends it, too. (Before the
    // reply, which ends the call's params.)
    if (ticket) |t| screens.passTicket(p, t, r.principal);

    try c.ok(value);
    batch.commit();
}

fn unregister(p: *Product, c: *proto.Call) !void {
    if (!try p.admit(c, .write, root)) return;
    const name = c.str("name").?;
    if (!namespaces.mayRegister(
        c.conn.identity.principal,
        c.namespace(),
        name,
        namespaces.scope(c),
    ))
        return nameDenied(c, name);
    const r = p.keytables.find(name) orelse return c.fail(
        "not_found.keys",
        "no such key registration",
        .{ .name = name },
    );
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        "keys:root",
        "keys.changed",
        .{ .layer = "registered", .name = name, .revision = p.keytables.revision + 1 },
    );
    try batch.reserve();
    try c.ok(struct {}{});
    p.keytables.revision += 1;
    p.keytables.remove(r);
    r.destroy(p.a);
    batch.commit();
}

/// `keys.list`: every bind, flat and resolved; with `pane`, the binds that
/// pane's tags rule out are `dimmed`.
fn list(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    if (!try c.authorize(.read, root)) return;
    var active: ?keys.Active = null;
    if (c.str("pane")) |id| {
        if (!try c.authorize(.read, .{ .kind = "pane", .id = id })) return;
        const pane = p.pane(id) orelse return c.fail("not_found.pane", "no such pane", struct {}{});
        active = keys.Active.matching(&pane.tags);
    }
    const all = try report(p, a);
    var v = try keys.listJson(a, all, p.keytables.revision, active);
    if (c.str("pane")) |id| try v.object.put(a, "hints", try keys.hintsJson(a, paneHints(p, id)));
    try c.ok(v);
}

fn drop(p: *Product, r: *Registered) void {
    p.keytables.revision += 1;
    p.events.append(
        "keys:root",
        "keys.changed",
        .{ .layer = "registered", .name = r.reg.name, .revision = p.keytables.revision },
    ) catch {};
    p.keytables.remove(r);
    r.destroy(p.a);
}

/// `bind = connection` registrations go with their connection (as segments do).
pub fn closed(p: *Product, conn: *proto.Connection) void {
    var i: usize = 0;
    while (i < p.keytables.items.items.len) {
        const r = p.keytables.items.items[i];
        if (r.conn == conn) drop(p, r) else i += 1;
    }
}

/// Registrations of a revoked principal are dropped.
pub fn tick(p: *Product) void {
    var i: usize = 0;
    while (i < p.keytables.items.items.len) {
        const r = p.keytables.items.items[i];
        if (r.principal != g.owner) if (p.registry.get(r.principal)) |entry| if (entry.revoked) {
            drop(p, r);
            continue;
        };
        i += 1;
    }
}

/// Overlapping binds of one source fail, a bind overridden by a higher
/// source warns, and a leader the terminal may not deliver warns.
pub fn doctor(r: *cli.doctor.Report, p: *Product) !void {
    const fix = try r.command("{s} keys list --json", r.tool);
    const all = try report(p, r.arena);
    var overlaps: std.ArrayList(keys.Problem) = .empty;
    var overrides: std.ArrayList(keys.Problem) = .empty;
    for (all.keymap.problems) |x| try (if (x.kind == .overlap) &overlaps else &overrides).append(
        r.arena,
        x,
    );

    if (overlaps.items.len > 0) {
        const x = overlaps.items[0];
        try r.add(
            "keys.conflicts",
            .fail,
            try r.print(
                "{d} key conflict(s) in one source; first: {s} \"{s}\" in map {s} and \"{s}\"",
                .{
                    overlaps.items.len,
                    @tagName(x.bind.source),
                    try x.bind.seq.text(r.arena),
                    x.bind.map,
                    try x.by.seq.text(r.arena),
                },
            ),
            try r.command("{s} config check --json", r.tool),
        );
    } else try r.add("keys.conflicts", .ok, "no key conflicts within one source", fix);

    if (overrides.items.len > 0) {
        var text: std.ArrayList(u8) = .empty;
        for (overrides.items[0..@min(overrides.items.len, 4)], 0..) |x, i| try text.print(
            r.arena,
            "{s}{s} \"{s}\" in {s} ({s}) by {s}",
            .{
                if (i > 0) "; " else "",
                x.bind.owner orelse @tagName(x.bind.source),
                try x.bind.seq.text(r.arena),
                x.bind.map,
                @tagName(x.bind.source),
                x.by.owner orelse @tagName(x.by.source),
            },
        );
        try r.addWhy(
            "keys.shadowed",
            .warn,
            try r.print(
                "{d} bind(s) overridden by a higher source: {s}",
                .{ overrides.items.len, text.items },
            ),
            "an overridden bind never runs: the higher source takes the key first. Rebind one " ++
                "of them, or drop the one you don't want",
            fix,
        );
    } else try r.add("keys.shadowed", .ok, "no bind is overridden", fix);

    // Root binds work in every pane: say which ones a terminal without the
    // Kitty keyboard protocol cannot send, unless another root bind of the
    // same action can (`alt+shift+1` beside `alt+!`).
    var kitty: std.ArrayList(u8) = .empty;

    var n_kitty: usize = 0;
    for (all.keymap.binds) |b| if (eq(u8, b.map, keys.root) and
        !legacyRoot(b) and
        !legacyTwin(all.keymap.binds, b))
    {
        if (n_kitty < 6) try kitty.print(
            r.arena,
            "{s}{s}",
            .{ if (n_kitty > 0) ", " else "", try b.seq.text(r.arena) },
        );
        n_kitty += 1;
    };

    if (n_kitty > 0) {
        try r.addWhy(
            "keys.kitty",
            .warn,
            try r.print(
                "{d} root bind(s) need the Kitty keyboard protocol: {s}",
                .{ n_kitty, kitty.items },
            ),
            "a terminal without the Kitty keyboard protocol cannot send them, so they do " ++
                "nothing there; bind them to other keys, or change keys.mod",
            fix,
        );
    } else try r.add(
        "keys.kitty",
        .ok,
        "every root bind works without the Kitty keyboard protocol",
        fix,
    );

    const leader_text = all.config.leader orelse return r.add("keys.leader", .ok, "no leader", fix);
    const config_fix = try r.command(
        "{s} config set --key keys.leader --value '\"ctrl+b\"'",
        r.tool,
    );

    const leader = all.config.settings().leader orelse return r.addWhy(
        "keys.leader",
        .warn,
        try r.print("leader {s} is not a key", .{leader_text}),
        "a leader that is not a key opens nothing",
        config_fix,
    );

    if (leader.plain()) {
        try r.addWhy(
            "keys.leader",
            .warn,
            try r.print("leader {s} is an ordinary key", .{leader_text}),
            "typing it in a pane opens the key map instead of reaching the program",
            config_fix,
        );
    } else if (!keys.legacyDeliverable(leader)) {
        try r.addWhy(
            "keys.leader",
            .warn,
            try r.print("leader {s} needs the Kitty keyboard protocol", .{leader_text}),
            "a terminal without the Kitty keyboard protocol cannot send it, so the key does " ++
                "nothing there",
            config_fix,
        );
    } else try r.add("keys.leader", .ok, try r.print("leader {s}", .{leader_text}), config_fix);
}

fn legacyRoot(b: *const keys.Bind) bool {
    for (b.seq.slice()) |ch| if (!keys.legacyDeliverable(ch)) return false;
    return true;
}

fn legacyTwin(binds: []const *const keys.Bind, b: *const keys.Bind) bool {
    for (binds) |x| if (eq(u8, x.map, keys.root) and
        x.target.eql(b.target) and
        legacyRoot(x)) return true;
    return false;
}

/// The effective `keys` and which binds the defaults file gave, so a user
/// bind wins over the defaults file's bind it overlaps, for keys.list,
/// doctor and check.
pub fn KeyLayers(comptime Store: type) type {
    return struct {
        store: *Store,

        fn layers(ptr: *anyopaque, a: std.mem.Allocator) anyerror!keys.ConfigLayers {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            // `config set` writes the file and leaves the store's active value
            // alone, and every `keys` setting applies at once: read what is on disk.
            // When the files do not load, the active value stands, as the user's.
            const fallback: keys.ConfigLayers = .{ .config = self.store.current().keys };
            const found = self.store.lookup(
                a,
                "keys",
            ) catch |err| return if (err == error.OutOfMemory)
                err
            else
                fallback;
            const config = keys.parseConfig(
                a,
                found.content,
            ) catch |err| return if (err == error.OutOfMemory)
                err
            else
                fallback;
            var defaults: std.ArrayList([]const u8) = .empty;
            for (found.sources) |e| if (e.source == .defaults and
                std.mem.startsWith(u8, e.key, "keys.")) try defaults.append(
                a,
                e.key["keys.".len..],
            );
            return .{ .config = config, .defaults = defaults.items };
        }

        pub fn source(self: *@This()) keys.ConfigSource {
            return .{ .ptr = self, .f = layers };
        }
    };
}

/// The key conflict code, declared on the shared config verbs with
/// `cfg.mergeWith`.
pub const config_errors = [_]cfg.ErrorCode{
    .{
        .code = "invalid_params.key_conflict",
        .summary = "Two binds of one map in one config file clash: the same key, or one key " ++
            "beginning another (g and g g); data.key names both, data.source the file",
    },
};

/// `cfg.Store`'s `validate_layer` for `keys`: each config file's own binds
/// must parse and not clash within one map. The store runs it per file
/// wherever layers merge (init, get, set, check, reload, watch) and reports
/// the file as `source`. A user bind over a defaults bind is no clash.
pub fn layerConflict(config: keys.Config, source: cfg.Source) ?cfg.Validation {
    _ = source;
    return keys.validation(config, .file);
}
