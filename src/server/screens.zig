//! Screens: the connections that said `screen.hello`. Their records
//! (name, session, the workspace they show, size, focus, zoom, key map and
//! the handoff after a move), the `screens` config with its order and pins,
//! the tickets a screen's binding mints and a popup, `screen.show` or a
//! screen move spends, and the screen verbs: `screen.hello`, `screen.size`,
//! `screen.list`, `screen.show`, `screen.ticket`, `screen.focus`,
//! `screen.switch` and `screen.run`. Floats and popups are `floats.zig`'s.

const std = @import("std");
const omitNull = @import("proto").json.omitNull;
const proto = @import("proto");
const cfg = @import("cfg");
const g = proto.grants;
const json = proto.json;
const fail = @import("../core/root.zig").error_text.fail;
const layout = @import("../core/root.zig").layout;
const Scheme = @import("../core/root.zig").theme.Scheme;
const Theme = @import("venom-term").theme.Theme;
const display_name = @import("../core/root.zig").display_name;
const keys = @import("../core/root.zig").keys;
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Workspace = product_mod.Workspace;
const Session = product_mod.Session;
const Batch = product_mod.Batch;
const floats = @import("floats.zig");
const screen_store = @import("screen_store.zig");
const numberOf = @import("pane_open.zig").numberOf;
const eq = std.mem.eql;
extern "c" fn getentropy(buf: [*]u8, len: usize) c_int;

/// The `screens` config.
pub const Config = struct {
    /// A screen asking for a workspace another screen of its session shows:
    /// `swap` (the other screen takes the workspace this one leaves) or
    /// `mirror` (both show it).
    same_workspace: SameWorkspace = .swap,
    /// The screen order, by name: the named screens first, in this order,
    /// then the rest in attach order. The order `screen.list` gives and
    /// the next and previous screen of the screen-move actions follow.
    order: []const []const u8 = &.{},
    /// A screen that moves a pane to another workspace of its session
    /// (`pane-to-workspace`) shows that workspace, the pane focused. A
    /// bind's `args.follow` overrides it; moves by other clients never do.
    follow_move: bool = false,
    /// Workspaces pinned to a screen, by screen name. A pinned workspace
    /// is shown only on its screen while that screen is attached to its
    /// session; `default` is the one the screen starts on.
    pins: cfg.Map(Pin) = .{},

    /// The name of the screen workspace `number` is pinned to.
    pub fn pinnedTo(self: Config, number: u32) ?[]const u8 {
        for (self.pins.entries) |e| for (e.value.workspaces) |w| if (numberOf(
            w,
        ) == number) return e.name;
        return null;
    }

    /// The number screen `name` starts on, if its pin has a default.
    pub fn defaultOf(self: Config, name: []const u8) ?u32 {
        const pin = self.pins.get(name) orelse return null;
        return numberOf(pin.default orelse return null);
    }

    /// The key of the first invalid pin field (`screens.pins.left.default`),
    /// or null. Each workspace is a number pinned to one screen at most;
    /// a default is one of its screen's workspaces.
    pub fn failure(self: Config) ?[]const u8 {
        for (self.pins.entries, 0..) |e, i| {
            if (!display_name.valid(e.name)) return pinKey(e.name, "");
            if (e.value.workspaces.len > max_pinned) return pinKey(e.name, ".workspaces");
            for (e.value.workspaces, 0..) |w, j| {
                const n = numberOf(w) orelse return pinKey(e.name, ".workspaces");
                for (e.value.workspaces[0..j]) |x| if (numberOf(x) == n) return pinKey(
                    e.name,
                    ".workspaces",
                );
                for (self.pins.entries[0..i]) |other| for (other.value.workspaces) |x| if (numberOf(
                    x,
                ) == n) return pinKey(
                    e.name,
                    ".workspaces",
                );
            }
            if (e.value.default) |d| for (e.value.workspaces) |w| {
                if (eq(u8, w, d)) break;
            } else return pinKey(e.name, ".default");
        }
        return null;
    }
};

/// One screen's pinned workspaces (numbers, as text) and the one it
/// starts on.
pub const Pin = struct {
    workspaces: []const []const u8 = &.{},
    default: ?[]const u8 = null,
};

pub const max_pinned = 64;

threadlocal var pin_key: [192]u8 = undefined;

fn pinKey(name: []const u8, field: []const u8) []const u8 {
    return std.fmt.bufPrint(&pin_key, "screens.pins.{s}{s}", .{ name, field }) catch "screens.pins";
}

pub const SameWorkspace = enum { swap, mirror };

/// A screen's colour depth, named as `screen.hello` and `theme.get` write it.
pub const Depth = enum { none, @"16", @"256", truecolor };

/// A connection that said `screen.hello`: its popups show only there.
pub const Screen = struct {
    id: []const u8,
    conn: ?*proto.Connection,
    /// The principal of the connection that made it: only that principal
    /// takes it over after a move (`screen.hello` `previous`).
    principal: g.Id = g.owner,
    /// Set by `screen.switch`: the screen reconnects for the new session.
    handoff: ?Handoff = null,
    /// The last `screen.size`: the workspace it shows (owned; empty before
    /// any), its terminal size and the workspace area it lays panes out in.
    workspace: []u8 = &.{},
    size: Size2 = .{},
    area: Size2 = .{},
    /// When the screen said hello or last reported a focus change while its
    /// host terminal had focus (ms): `pane.open` without a caller pane uses
    /// the workspace of the screen with host focus, the latest active first.
    active: i64 = 0,
    /// The pane focused on it (owned; empty when none) and whether its host
    /// terminal has focus, from the last `screen.size`.
    focus: []u8 = &.{},
    host_focused: bool = true,
    /// The pane it zooms (owned; empty when none), from the last `screen.size`.
    zoom: []u8 = &.{},
    /// The key map it is in (owned; empty when none), from the last `screen.size`.
    map: []u8 = &.{},
    /// The name its `screen.hello` gave (owned; empty when none).
    name: []u8 = &.{},
    /// The session it shows (owned; empty for a screen of one pane): set
    /// by `screen.hello`, then by the workspace each `screen.size` names.
    session: []u8 = &.{},
    /// Announced by `screen.attached` and not yet by `screen.detached`.
    announced: bool = true,
    /// The colour depth it said at `screen.hello` or since in `screen.size`,
    /// for `theme.get`.
    depth: Depth = .@"16",

    pub fn destroy(self: *Screen, a: std.mem.Allocator) void {
        if (self.handoff) |*h| h.deinit(a);
        a.free(self.id);
        a.free(self.workspace);
        a.free(self.focus);
        a.free(self.zoom);
        a.free(self.map);
        a.free(self.name);
        a.free(self.session);
        a.destroy(self);
    }

    /// While a handoff lasts: global popup or drawer `pane`'s state on this screen.
    pub fn handing(self: *Screen, pane: []const u8, now: i64) ?*Handoff.Shown {
        const h = if (self.handoff) |*x| x else return null;
        if (now >= h.until) return null;
        for (h.globals.items) |*x| if (eq(u8, x.pane, pane)) return x;
        return null;
    }
};

/// How long a screen moved to another session stays a viewer of the
/// global popups and drawers it showed, while it reconnects.
pub const handoff_ms = 5_000;

/// A screen moved to another session (`screen.switch`, `screen.focus`) reconnects on a
/// new connection, which takes the screen (and its id) over with
/// `screen.hello` `previous`. Until it streams them again it still views
/// the global popups and drawers it showed, so `from_pane` toggles reach it: their
/// effect is kept here, sent as `screen.popup` and given back by `hello`.
pub const Handoff = struct {
    until: i64,
    /// A new connection took the screen over.
    adopted: bool = false,
    globals: std.ArrayList(Shown) = .empty,
    /// The workspace `screen.switch` `workspace` or the `screen.focus`
    /// pane lands it on (owned): the new connection starts there, and no
    /// other screen starts there meanwhile.
    land: ?[]u8 = null,
    pub const Shown = struct { pane: []u8, show: bool };

    pub fn deinit(self: *Handoff, a: std.mem.Allocator) void {
        if (self.land) |x| a.free(x);
        for (self.globals.items) |x| a.free(x.pane);
        self.globals.deinit(a);
    }

    fn forget(self: *Handoff, a: std.mem.Allocator, pane: []const u8) void {
        for (self.globals.items, 0..) |x, i| if (eq(u8, x.pane, pane)) {
            a.free(x.pane);
            _ = self.globals.orderedRemove(i);
            return;
        };
    }
};

pub const Size2 = struct { cols: u16 = 0, rows: u16 = 0 };

pub const ticket_ms = 10_000;

pub const max_tickets = 16;

pub const Ticket = struct {
    token: [32]u8,
    screen: *Screen,
    session: *Session,
    workspace: *Workspace,
    expires: i64,
    /// The bind's registrant: set at minting for a registered
    /// bind (`screen.ticket`'s `table`), or once `keys.emit`
    /// passes the ticket on in `keys.invoked`. Then the only principal
    /// besides the ticket's own screen that may spend it.
    holder: ?g.Id = null,
    /// `keys.emit` passed it on: the screen cannot pass it again.
    passed: bool = false,
};

pub const State = struct {
    /// The active `screens` config (the cfg store's, set every reactor turn).
    config: Config = .{},
    all: std.ArrayList(*Screen) = .empty,
    tickets: std.ArrayList(Ticket) = .empty,
    next_id: u64 = 0,
    /// Doctor counters.
    denied_tickets: u64 = 0,
    /// What each named screen last showed (`screen.hello` starts there).
    memory: screen_store.Store = .{},
    /// The host terminal's colour scheme the latest `screen.size` that had
    /// one reported; `theme.mode` `auto` follows it.
    host_scheme: ?Scheme = null,
    /// The active theme (the server's `Themes` sets it): the `theme.changed`
    /// a screen's new colour depth fires names it.
    theme: *const Theme = &@import("venom-term").theme.trve,

    pub fn deinit(self: *State, a: std.mem.Allocator) void {
        for (self.all.items) |c| c.destroy(a);
        self.all.deinit(a);
        self.tickets.deinit(a);
        self.memory.deinit(a);
    }

    /// A ticket still names it: removed records stay until it expires.
    pub fn refsWorkspace(self: *const State, w: *const Workspace) bool {
        for (self.tickets.items) |t| if (t.workspace == w) return true;
        return false;
    }

    pub fn refsSession(self: *const State, x: *const Session) bool {
        for (self.tickets.items) |t| if (t.session == x) return true;
        return false;
    }

    /// The screen of connection `conn`.
    pub fn of(self: *const State, conn: *const proto.Connection) ?*Screen {
        for (self.all.items) |c| if (c.conn == conn) return c;
        return null;
    }
};

pub fn call(p: *Product, c: *proto.Call) !void {
    const verb = c.verb.name;
    if (eq(u8, verb, "screen.ticket")) return mintTicket(p, c);
    if (eq(u8, verb, "screen.hello")) return hello(p, c);
    if (eq(u8, verb, "screen.size")) return screenSize(p, c);
    if (eq(u8, verb, "screen.list")) return list(p, c);
    if (eq(u8, verb, "screen.show")) return showWorkspace(p, c);
    if (eq(u8, verb, "screen.focus") or eq(u8, verb, "screen.switch")) return moveScreen(p, c);
    if (eq(u8, verb, "screen.run")) return runAction(p, c);
    unreachable;
}

/// Connection closed: the screen stops being one (`letGo`).
pub fn closed(p: *Product, conn: *proto.Connection) void {
    if (p.screens.of(conn)) |screen| letGo(p, screen, false);
}

pub fn tick(p: *Product) void {
    const now = p.leaders.now();
    // Screen memory changes are written in batches, off the change path.
    _ = p.screens.memory.flush(p.a, now);
    var i: usize = 0;
    while (i < p.screens.tickets.items.len) {
        if (now >= p.screens.tickets.items[i].expires + ticket_ms)
            _ = p.screens.tickets.orderedRemove(i)
        else
            i += 1;
    }

    // Detached screens nothing refers to any more.
    i = 0;
    while (i < p.screens.all.items.len) {
        const screen = p.screens.all.items[i];
        if (screen.handoff) |*h| if (now >= h.until) {
            h.deinit(p.a);
            screen.handoff = null;
            // Moved, and no new connection took it over.
            if (screen.conn == null) detached(p, screen);
        };
        const used = screen.conn != null or
            screen.handoff != null or
            for (p.screens.tickets.items) |t| {
                if (t.screen == screen) break true;
            } else for (p.panes.items) |pane| {
                if (!pane.removed) if (pane.float) |f| if (f.screen == screen) break true;
            } else false;
        if (used) {
            i += 1;
            continue;
        }
        for (p.panes.items) |pane| if (pane.float) |f| if (f.screen == screen) {
            f.screen = null;
        };
        _ = p.screens.all.orderedRemove(i);
        screen.destroy(p.a);
    }
}

pub fn findTicket(p: *Product, token: []const u8) ?usize {
    if (token.len != 32) return null;
    for (p.screens.tickets.items, 0..) |t, i| if (std.crypto.timing_safe.eql(
        [32]u8,
        t.token,
        token[0..32].*,
    )) return i;
    return null;
}

/// Why `token` is not a live screen ticket that `conn` minted and may
/// pass on to `holder`: not yet passed on, nor held by anyone else; null
/// when it is.
pub fn ownTicketProblem(
    p: *Product,
    conn: *const proto.Connection,
    token: []const u8,
    holder: g.Id,
) ?[]const u8 {
    const index = findTicket(p, token) orelse return "unknown";
    const t = p.screens.tickets.items[index];
    if (p.leaders.now() >= t.expires) return "expired";
    if (t.screen.conn != conn) return "screen";
    if (t.passed) return "passed";
    if (t.holder) |h| if (h != holder) return "holder";
    return null;
}

/// `keys.emit` passes ticket `token` on to `holder`, the bind's
/// registrant: from then on only it and the ticket's screen spend it.
pub fn passTicket(p: *Product, token: []const u8, holder: g.Id) void {
    const index = findTicket(p, token) orelse return;
    p.screens.tickets.items[index].holder = holder;
    p.screens.tickets.items[index].passed = true;
}

/// Why `conn` may not spend `t`; null when it may. Another screen never
/// may; a ticket of a registered table's bind (minted for it, or passed
/// on in `keys.invoked`) is spent only by its screen or the table's
/// registrant, whoever else learned it.
pub fn spendProblem(p: *Product, conn: *const proto.Connection, t: Ticket) ?[]const u8 {
    if (p.screens.of(conn)) |caller| return if (caller != t.screen) "screen" else null;
    if (t.holder) |h| if (conn.identity.principal != h) return "holder";
    return null;
}

pub fn ticketDenied(p: *Product, c: *proto.Call, reason: []const u8) !void {
    p.screens.denied_tickets += 1;
    return c.fail(
        "denied.popup_ticket",
        "a valid popup ticket from the screen's own binding is required",
        .{ .reason = reason },
    );
}

/// What a ticket is spent on: its denial says `denied.popup_ticket` or
/// `denied.screen_ticket`.
pub const TicketKind = enum { popup, screen };

/// A ticket `token` that is live and that the caller may spend
/// (`spendProblem`). Null when the call has been answered
/// with `deny`'s error.
pub fn liveTicket(p: *Product, c: *proto.Call, token: []const u8, kind: TicketKind) !?Ticket {
    const deny = struct {
        fn f(x: *Product, cl: *proto.Call, k: TicketKind, reason: []const u8) !void {
            return switch (k) {
                .popup => ticketDenied(x, cl, reason),
                .screen => screenTicketDenied(
                    x,
                    cl,
                    if (eq(u8, reason, "missing")) "unknown" else reason,
                ),
            };
        }
    }.f;
    const index = findTicket(p, token) orelse {
        try deny(p, c, kind, if (token.len == 0) "missing" else "unknown");
        return null;
    };
    const t = p.screens.tickets.items[index];
    if (p.leaders.now() >= t.expires) {
        _ = p.screens.tickets.orderedRemove(index);
        try deny(p, c, kind, "expired");
        return null;
    }
    if (spendProblem(p, c.conn, t)) |reason| {
        try deny(p, c, kind, reason);
        return null;
    }
    return t;
}

/// At a popup's commit: its ticket is spent.
pub fn consume(p: *Product, token: [32]u8) void {
    for (p.screens.tickets.items, 0..) |t, i| if (eql32(t.token, token)) {
        _ = p.screens.tickets.orderedRemove(i);
        return;
    };
}

fn eql32(x: [32]u8, y: [32]u8) bool {
    return std.crypto.timing_safe.eql([32]u8, x, y);
}

/// `screen.hello`: a screen learns its id at attach, even
/// when the session has no workspace yet (a ticket needs one). Only the
/// owner or a desktop (write on the server) may make a screen record.
/// The first hello of a connection makes the record and announces it
/// with `screen.attached`; a screen that takes over its id after a move
/// is not new and fires no `screen.attached`.
/// Every screen has a name: the one given, else the lowest number no
/// connected screen uses. A given name a connected screen holds is
/// refused unless `take`, which detaches that screen. The reply names
/// the workspace the name last showed in this session; with `recall`,
/// a name that last showed another session gets that session instead,
/// and the screen reconnects there as after `screen.switch`. With `start`,
/// the server picks the workspace the screen starts on (`startFor`), puts
/// it there (`screen.workspace_changed`, and `workspace.created` for a new
/// one) and names it as `start`: two screens joining at once never pick
/// the same one, in a session with no workspace either.
pub fn hello(p: *Product, c: *proto.Call) !void {
    if (!try c.authorize(.write, .{ .kind = "server", .id = "root" })) return;
    const depth = if (c.str("depth")) |d|
        std.meta.stringToEnum(Depth, d) orelse .@"16"
    else
        .@"16";

    const sid = c.str("session");
    const given = c.str("name");
    if (given) |n| if (n.len == 0 or
        !display_name.valid(n)) return c.fail(
        "invalid_params.name",
        "invalid screen name",
        .{ .param = "name" },
    );

    const in: ?*Session = if (sid) |x| blk: {
        if (!try p.admit(c, .read, .{ .kind = "session", .id = x })) return;
        break :blk p.session(x) orelse return fail(c, "not_found.session");
    } else null;

    if (c.str("previous")) |prev| if (adopt(p, c.conn, prev)) |screen| {
        try setSession(p, screen, sid orelse "");
        screen.depth = depth;
        @import("../notify/root.zig").notify.claimToasts(p, screen.id);
        const h = &screen.handoff.?;
        const popups = try c.arena().alloc(HelloPopup, h.globals.items.len);
        for (h.globals.items, popups) |x, *out| out.* = .{ .pane = x.pane, .show = x.show };
        // The pinned default applies in a session the name has not shown.
        const last = recalled(p, c, screen.name, in);
        var batch = try Batch.init(p.events);
        defer batch.deinit();
        var start: ?Spare = null;
        errdefer if (start) |*x| x.deinit(p);
        // A move that named a workspace or a pane lands it there, `start` or not.
        if (in) |s| start = if (landing(p, c, h, s)) |w|
            .{ .w = w }
        else if (c.flag("start"))
            try startFor(p, c, &batch, s, screen, null, last, last == null)
        else
            null;
        const owned: ?[]u8 = if (start) |x| try p.a.dupe(u8, x.w.id) else null;
        errdefer if (owned) |x| p.a.free(x);
        if (start) |x| try appendChanged(&batch, c.arena(), screen, x.w);
        try batch.reserve();
        try c.ok(
            .{
                .screen = screen.id,
                .name = screen.name,
                .workspace = if (last) |w| w.id else null,
                .start = if (start) |x| x.w.id else null,
                .popups = popups,
            },
        );
        if (start) |*x| {
            x.commit(p);
            putOn(p, screen, owned.?);
            remember(p, screen, x.w);
        }
        batch.commit();
        return;
    };

    if (p.screens.of(c.conn)) |x| {
        x.active = p.leaders.now();
        x.depth = depth;
        return c.ok(.{ .screen = x.id, .name = x.name, .popups = &[_]HelloPopup{} });
    }

    const holder: ?*Screen = if (given) |n| named(p, n) else null;
    if (holder) |x| if (!c.flag("take"))
        return c.fail(
            "conflict.screen_name",
            "a connected screen has that name; take it over with take",
            .{ .name = x.name, .screen = x.id },
        );

    try p.screens.all.ensureUnusedCapacity(p.a, 1);
    if (p.screens.next_id == std.math.maxInt(u64)) return error.Overflow;
    const x = try p.a.create(Screen);
    x.* = .{
        .id = &.{},
        .conn = c.conn,
        .principal = c.conn.identity.principal,
        .active = p.leaders.now(),
        .depth = depth,
    };

    errdefer x.destroy(p.a);
    x.id = try std.fmt.allocPrint(p.a, "scr{d}", .{p.screens.next_id});
    x.name = if (given) |n| try p.a.dupe(u8, n) else try freeNumber(p);
    x.session = try p.a.dupe(u8, sid orelse "");
    // `recall`: the session the name showed last, when it is another one.
    const back: ?*Session = if (c.flag("recall")) lastSession(p, c, x.name) else null;
    const moving = if (back) |b| b != in else false;
    const last = if (moving) null else recalled(p, c, x.name, in);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(c.arena(), "screen", x.id),
        "screen.attached",
        .{ .screen = x.id, .name = x.name, .session = optional(x.session) },
    );

    var start: ?Spare = null;
    errdefer if (start) |*y| y.deinit(p);
    if (!moving and c.flag("start")) if (in) |s| {
        start = try startFor(p, c, &batch, s, x, holder, last, true);
    };

    if (start) |y| {
        x.workspace = try p.a.dupe(u8, y.w.id);
        try appendChanged(&batch, c.arena(), x, y.w);
    }

    try batch.reserve();
    if (moving) try startHandoff(p, x);
    try c.ok(
        .{
            .screen = x.id,
            .name = x.name,
            .session = if (moving) back.?.id else null,
            .workspace = if (last) |w| w.id else null,
            .start = if (start) |y| y.w.id else null,
            .popups = &[_]HelloPopup{},
        },
    );

    if (start) |*y| {
        y.commit(p);
        remember(p, x, y.w);
    }

    p.screens.next_id += 1;
    if (holder) |old| letGo(p, old, true);
    p.screens.all.appendAssumeCapacity(x);
    batch.commit();
    @import("../notify/root.zig").notify.claimToasts(p, x.id);
}

/// The workspace numbers pinned to screens other than `name`: a screen
/// does not start on them.
fn pinnedElsewhere(a: std.mem.Allocator, sc: Config, name: []const u8) ![]const u32 {
    var out: std.ArrayList(u32) = .empty;
    for (sc.pins.entries) |e| if (!eq(
        u8,
        e.name,
        name,
    )) for (e.value.workspaces) |w| if (numberOf(w)) |n| try out.append(a, n);
    return out.items;
}

/// The connected screen named `name`.
fn named(p: *const Product, name: []const u8) ?*Screen {
    for (p.screens.all.items) |x| if (x.conn != null and eq(u8, x.name, name)) return x;
    return null;
}

/// A screen by ID, else by the name of a connected screen.
pub fn screenByRef(p: *const Product, ref: []const u8) ?*Screen {
    for (p.screens.all.items) |x| if (x.conn != null and eq(u8, x.id, ref)) return x;
    return named(p, ref);
}

/// The lowest number (1, 2, ...) no connected screen has as its name (owned).
fn freeNumber(p: *const Product) ![]u8 {
    var n: u64 = 1;
    var buf: [20]u8 = undefined;
    while (named(p, std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable) != null) n += 1;
    return p.a.dupe(u8, std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable);
}

/// The live session `name` showed last that the caller may read: the
/// same ID with the same name, else the first with that name.
fn lastSession(p: *Product, c: *proto.Call, name: []const u8) ?*Session {
    const e = p.screens.memory.get(name) orelse return null;
    const s = p.session(e.session_id);
    const found = if (s != null and eq(u8, s.?.name, e.session))
        s.?
    else for (p.sessions.items) |x| {
        if (!x.removed and eq(u8, x.name, e.session)) break x;
    } else return null;
    if (!p.registry.allows(
        c.conn.identity,
        .read,
        .{ .kind = "session", .id = found.id },
        g.nowSeconds(),
    )) return null;
    return found;
}

/// The live workspace `name` showed last in session `in`.
fn recalled(p: *Product, c: *proto.Call, name: []const u8, in: ?*Session) ?*Workspace {
    const s = in orelse return null;
    const e = p.screens.memory.get(name) orelse return null;
    const w = p.byNumber(s, e.numberIn(s.name) orelse return null) orelse return null;
    if (!p.registry.allows(
        c.conn.identity,
        .read,
        .{ .kind = "workspace", .id = w.id },
        g.nowSeconds(),
    )) return null;
    return w;
}

/// The live workspace of `s` that `screen.switch` or `screen.focus`
/// landed the screen handing off by `h` on, when the caller may read it.
fn landing(p: *Product, c: *proto.Call, h: *const Handoff, s: *const Session) ?*Workspace {
    const w = p.workspace(h.land orelse return null) orelse return null;
    if (w.session != s) return null;
    if (!p.registry.allows(
        c.conn.identity,
        .read,
        .{ .kind = "workspace", .id = w.id },
        g.nowSeconds(),
    )) return null;
    return w;
}

/// Where a screen starts in session `s` (`screen.hello` `start`), chosen
/// here so two screens joining at once never start on the same one: the
/// workspace of the screen whose name it takes over (`holder`), else its
/// pinned default (`screens.pins`; made when missing) when `pinned_first`,
/// else the one its name showed there last (`last`), else a `Spare`. Never
/// one another screen shows or one pinned to another screen. A session
/// with no workspace gets a new empty one. A new one is made only when the
/// caller may write the session. Null when none is free.
fn startFor(
    p: *Product,
    c: *proto.Call,
    batch: *Batch,
    s: *Session,
    y: *const Screen,
    holder: ?*const Screen,
    last: ?*Workspace,
    pinned_first: bool,
) !?Spare {
    if (holder) |h| if (p.workspace(h.workspace)) |w| if (w.session == s) return .{ .w = w };
    const may_make = s.sealed == 0 and
        p.registry.allows(
            c.conn.identity,
            .write,
            .{ .kind = "session", .id = s.id },
            g.nowSeconds(),
        );
    if (pinned_first) if (p.screens.config.defaultOf(y.name)) |n| {
        if (p.byNumber(s, n)) |w| {
            if (Spare.free(p, w, y.name, &.{})) return .{ .w = w };
        } else if (may_make) return try Spare.make(p, c.arena(), batch, s, y, n, 0);
    };
    if (last) |w| if (Spare.free(p, w, y.name, &.{})) return .{ .w = w };
    return Spare.find(p, c.arena(), batch, s, y, &.{}, may_make);
}

/// A pane has focus when a connected screen focuses it and that screen's
/// host terminal has focus. With several screens on one session it is
/// enough that one of them does.
pub fn paneFocused(p: *const Product, pane: []const u8) bool {
    for (p.screens.all.items) |x| if (x.conn != null and
        x.host_focused and
        eq(u8, x.focus, pane)) return true;
    return false;
}

/// The screen stops being one: its connection closed, or (`taken`)
/// another took its name over and it is told so by `screen.detached`.
/// Its popups close.
pub fn letGo(p: *Product, screen: *Screen, taken: bool) void {
    screen.conn = null;
    const handing = if (screen.handoff) |h| p.leaders.now() < h.until else false;
    if (taken or !handing) detached(p, screen);
    if (p.workspace(screen.workspace)) |w| w.left = true;
    for (p.panes.items) |pane| if (!pane.removed) if (pane.float) |f| if (f.screen == screen) {
        f.orphaned = true;
    };
}

fn optional(v: []const u8) ?[]const u8 {
    return if (v.len == 0) null else v;
}

fn setSession(p: *Product, screen: *Screen, sid: []const u8) !void {
    if (eq(u8, screen.session, sid)) return;
    const owned = try p.a.dupe(u8, sid);
    p.a.free(screen.session);
    screen.session = owned;
}

/// `screen.detached` for a screen whose connection is gone, unless a
/// move hands it to a new connection (then it fires if none takes it).
pub fn detached(p: *Product, screen: *Screen) void {
    if (!screen.announced) return;
    screen.announced = false;
    const res = Product.resourceName(p.a, "screen", screen.id) catch return;
    defer p.a.free(res);
    p.events.append(res, "screen.detached", .{ .screen = screen.id }) catch {};
}

/// `screen.list`: the attached screens the caller may read.
pub fn list(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    var out: std.ArrayList(ListItem) = .empty;
    var names: std.ArrayList([]const u8) = .empty;
    for (p.screens.all.items) |x| {
        if (x.conn == null or
            !p.registry.allows(
                c.conn.identity,
                .read,
                .{ .kind = "screen", .id = x.id },
                g.nowSeconds(),
            )) continue;
        try out.append(a, listItem(x));
        try names.append(a, x.name);
    }
    const ordered = try a.alloc(ListItem, out.items.len);
    for (try screenOrder(
        a,
        p.screens.config.order,
        names.items,
    ), ordered) |i, *x| x.* = out.items[i];
    try c.ok(.{ .screens = ordered });
}

/// Screen order: the indices of `names` (screens in attach order) with the
/// ones `order` names first, in its order, then the rest as they come.
pub fn screenOrder(
    a: std.mem.Allocator,
    order: []const []const u8,
    names: []const []const u8,
) ![]usize {
    const out = try a.alloc(usize, names.len);
    const taken = try a.alloc(bool, names.len);
    defer a.free(taken);
    @memset(taken, false);
    var n: usize = 0;
    for (order) |want| for (names, 0..) |name, i| if (!taken[i] and
        name.len > 0 and
        eq(u8, name, want))
    {
        taken[i] = true;
        out[n] = i;
        n += 1;
        break;
    };
    for (taken, 0..) |t, i| if (!t) {
        out[n] = i;
        n += 1;
    };
    return out;
}

const ListItem = struct {
    screen: []const u8,
    name: ?[]const u8,
    session: ?[]const u8,
    workspace: ?[]const u8,
    cols: u16,
    rows: u16,
    pane: ?[]const u8,
    host_focused: bool,
    zoom: ?[]const u8,
    map: ?[]const u8,
};

fn listItem(x: *const Screen) ListItem {
    return .{
        .screen = x.id,
        .name = optional(x.name),
        .session = optional(x.session),
        .workspace = optional(x.workspace),
        .cols = x.size.cols,
        .rows = x.size.rows,
        .pane = optional(x.focus),
        .host_focused = x.host_focused,
        .zoom = optional(x.zoom),
        .map = optional(x.map),
    };
}

/// The connected screens whose focused pane is `pane`; null when none.
pub fn focusedBy(a: std.mem.Allocator, p: *const Product, pane: []const u8) !?[]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (p.screens.all.items) |x| if (x.conn != null and
        eq(u8, x.focus, pane)) try out.append(a, x.id);
    return if (out.items.len == 0) null else out.items;
}

/// The resource a screen sits in, for grants: its session, else the server.
pub fn screenParent(p: *const Product, id: []const u8) ?g.Resource {
    for (p.screens.all.items) |x| if (eq(u8, x.id, id)) {
        return if (x.session.len > 0)
            .{ .kind = "session", .id = x.session }
        else
            .{ .kind = "server", .id = "root" };
    };
    return null;
}

/// The attached screens as `screen` entities of the events snapshot.
pub fn appendSnapshot(
    p: *const Product,
    a: std.mem.Allocator,
    out: *std.ArrayList(proto.events.Entity),
) !void {
    for (p.screens.all.items) |x| if (x.conn != null) try out.append(a, .{
        .resource = try Product.resourceName(a, "screen", x.id),
        .entity_type = "screen",
        .content = try omitNull(a, listItem(x)),
        .event_types = &.{
            "screen.attached",
            "screen.detached",
            "screen.workspace_changed",
            "screen.focus_changed",
            "screen.zoom_changed",
            "screen.map_changed",
        },
    });
}

const HelloPopup = struct { pane: []const u8, show: bool };

/// The screen `id`, moved and handing off, taken over by `conn` (the
/// same principal's, with no screen of its own yet). Its own popups
/// close as on a detach.
fn adopt(p: *Product, conn: *proto.Connection, id: []const u8) ?*Screen {
    if (p.screens.of(conn) != null) return null;
    const now = p.leaders.now();
    for (p.screens.all.items) |screen| if (eq(u8, screen.id, id)) {
        const h = if (screen.handoff) |*x| x else return null;
        if (h.adopted or now >= h.until or screen.principal != conn.identity.principal) return null;
        for (p.panes.items) |pane| if (!pane.removed) if (pane.float) |f| if (f.screen == screen) {
            f.orphaned = true;
        };
        screen.conn = conn;
        h.adopted = true;
        return screen;
    };
    return null;
}

/// `screen.size`: a screen reports the workspace it shows, its
/// terminal size, the workspace area (for `workspace.get`), its focused
/// pane, whether its host terminal has focus, the pane it zooms and the key
/// map it is in. A screen that went to
/// another workspace by itself (focusing a pane there) reports it here,
/// as if it had called `screen.show`, and swaps as that does. A workspace
/// pinned to another screen (`screens.pins`) goes to that screen instead,
/// which `screen.moved` also tells to focus the reported pane. A report
/// whose `was` is not what the server has for the screen was sent before
/// the screen learnt of a change the server made: its workspace is ignored.
/// A changed focus fires `screen.focus_changed`, a changed zoom
/// `screen.zoom_changed`, a changed map `screen.map_changed`.
pub fn screenSize(p: *Product, c: *proto.Call) !void {
    const screen = p.screens.of(c.conn) orelse return notScreen(c);
    const reported = c.str("workspace").?;
    if (!try p.admit(c, .read, .{ .kind = "workspace", .id = reported })) return;
    const stale = if (c.str("was")) |was|
        screen.workspace.len > 0 and
            !eq(u8, was, screen.workspace) and
            p.workspace(screen.workspace) != null
    else
        false;

    const wid = if (stale) screen.workspace else reported;
    const went = p.workspace(wid) orelse return fail(c, "not_found.workspace");
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    // A workspace pinned to another screen of its session goes there
    // instead: this screen is told to stay where it was, or, showing none,
    // goes to one nobody shows. Its focus and zoom there are dropped.
    var shows = went;

    var away: ?*Screen = null;
    var spare: ?Spare = null;
    errdefer if (spare) |*x| x.deinit(p);
    if (!stale and !eq(u8, screen.workspace, went.id))
        if (pinnedScreen(p, went)) |x| if (x != screen) {
            if (p.workspace(screen.workspace)) |back| {
                shows = back;
                away = x;
            } else if (try Spare.find(
                p,
                c.arena(),
                &batch,
                went.session,
                screen,
                &.{went},
                true,
            )) |y| {
                spare = y;
                shows = y.w;
                away = x;
            }
        };

    const dim = struct {
        fn f(x: *proto.Call, key: []const u8) u16 {
            return @intCast(std.math.clamp(x.int(key).?, 0, std.math.maxInt(u16)));
        }
    }.f;

    const size: Size2 = .{ .cols = dim(c, "cols"), .rows = dim(c, "rows") };
    const area: Size2 = .{ .cols = dim(c, "area_cols"), .rows = dim(c, "area_rows") };
    const reported_focus = c.str("pane") orelse "";
    const focus = if (away != null) screen.focus else reported_focus;
    const host = if (json.get(c.params, "host_focused")) |v| v == .bool and v.bool else true;
    const scheme: ?Scheme = if (c.str("scheme")) |x|
        std.meta.stringToEnum(Scheme, x)
    else
        null;
    // The host's answers may raise the depth after `screen.hello`: apps
    // reading this screen's theme hear of it.
    const depth = if (c.str("depth")) |x|
        std.meta.stringToEnum(Depth, x) orelse screen.depth
    else
        screen.depth;

    const owned: ?[]u8 = if (eq(u8, screen.workspace, shows.id))
        null
    else
        try p.a.dupe(u8, shows.id);

    errdefer if (owned) |x| p.a.free(x);
    const focus_owned: ?[]u8 = if (eq(u8, screen.focus, focus)) null else try p.a.dupe(u8, focus);
    errdefer if (focus_owned) |x| p.a.free(x);
    const refocus = focus_owned != null or host != screen.host_focused;
    const zoom = if (away != null) screen.zoom else c.str("zoom") orelse "";
    const zoom_owned: ?[]u8 = if (eq(u8, screen.zoom, zoom)) null else try p.a.dupe(u8, zoom);
    errdefer if (zoom_owned) |x| p.a.free(x);
    const map = c.str("map") orelse "";
    const map_owned: ?[]u8 = if (eq(u8, screen.map, map)) null else try p.a.dupe(u8, map);
    errdefer if (map_owned) |x| p.a.free(x);
    try setSession(p, screen, shows.session.id);
    const res = try Product.resourceName(c.arena(), "screen", screen.id);
    var swap: Swap = .{};
    errdefer swap.deinit(p);
    if (owned != null or away != null) try appendChanged(&batch, c.arena(), screen, shows);
    if (owned != null) swap = try Swap.init(p, c.arena(), &batch, screen, shows, &.{});
    // The pinned screen goes there, focusing the pane this one reported.
    var away_swap: Swap = .{};
    errdefer away_swap.deinit(p);
    const away_owned: ?[]u8 = if (away != null) try p.a.dupe(u8, went.id) else null;
    errdefer if (away_owned) |x| p.a.free(x);
    if (away) |x| {
        try appendChanged(&batch, c.arena(), x, went);
        // A spare this screen takes is not handed to the screens there.
        const taken: []const *const Workspace = if (spare) |*y|
            try c.arena().dupe(*const Workspace, &.{y.w})
        else
            &.{};
        away_swap = try Swap.init(p, c.arena(), &batch, x, went, taken);
        if (p.pane(reported_focus)) |pane| if (pane.workspace == went and
            (pane.layer == .tile or pane.layer == .float))
            try batch.append(
                try Product.resourceName(c.arena(), "session", went.session.id),
                "screen.moved",
                .{
                    .screen = x.id,
                    .session = went.session.id,
                    .workspace = went.id,
                    .pane = pane.id,
                },
            );
    }

    if (refocus)
        try batch.append(
            res,
            "screen.focus_changed",
            .{
                .screen = screen.id,
                .session = shows.session.id,
                .workspace = shows.id,
                .pane = optional(focus),
                .host_focused = host,
            },
        );

    if (zoom_owned != null)
        try batch.append(
            res,
            "screen.zoom_changed",
            .{
                .screen = screen.id,
                .session = shows.session.id,
                .workspace = shows.id,
                .pane = optional(zoom),
            },
        );

    if (map_owned != null)
        try batch.append(
            res,
            "screen.map_changed",
            .{
                .screen = screen.id,
                .session = shows.session.id,
                .workspace = shows.id,
                .map = optional(map),
            },
        );

    if (depth != screen.depth) {
        const t = p.screens.theme;
        try batch.append(
            "theme:root",
            "theme.changed",
            .{ .name = t.name, .kind = @tagName(t.kind), .screen = screen.id },
        );
    }

    try batch.reserve();
    // Answering frees the call's params and arena.
    try c.ok(.{ .screen = screen.id });
    if (spare) |*x| x.commit(p);
    swap.apply(p);
    if (owned) |x| putOn(p, screen, x);
    if (away) |x| {
        away_swap.apply(p);
        putOn(p, x, away_owned.?);
        remember(p, x, went);
    }

    if (focus_owned) |x| {
        p.a.free(screen.focus);
        screen.focus = x;
    }

    if (zoom_owned) |x| {
        p.a.free(screen.zoom);
        screen.zoom = x;
    }

    if (map_owned) |x| {
        p.a.free(screen.map);
        screen.map = x;
    }

    screen.host_focused = host;
    if (refocus and host) screen.active = p.leaders.now();
    remember(p, screen, shows);
    screen.size = size;
    screen.area = area;
    if (scheme) |x| p.screens.host_scheme = x;
    screen.depth = depth;
    batch.commit();
}

/// `screen.workspace_changed` for `screen` now showing `w`.
fn appendChanged(
    batch: *Batch,
    a: std.mem.Allocator,
    screen: *const Screen,
    w: *const Workspace,
) !void {
    try batch.append(
        try Product.resourceName(a, "screen", screen.id),
        "screen.workspace_changed",
        .{ .screen = screen.id, .session = w.session.id, .workspace = w.id },
    );
}

/// `screen` shows workspace `owned` (allocated with `p.a`) from now on;
/// the one it leaves goes if it is empty and no screen shows it.
fn putOn(p: *Product, screen: *Screen, owned: []u8) void {
    if (p.workspace(screen.workspace)) |w| w.left = true;
    p.a.free(screen.workspace);
    screen.workspace = owned;
}

/// Remembered per name, for the next attach with that name.
fn remember(p: *Product, screen: *const Screen, w: *const Workspace) void {
    if (screen.name.len == 0) return;
    if (p.screens.memory.note(p.a, screen.name, w.session.id, w.session.name, w.number) catch false)
        p.screens.memory.dirty = true;
}

/// With `screens.same_workspace` swap, a screen going to a workspace that
/// other screens of its session show sends them to the one it leaves.
/// Nobody moves when it leaves none (it showed nothing yet, or its
/// workspace is gone): both show it then. One it leaves that is pinned to
/// another screen (`screens.pins`) is not handed over: those screens go to
/// a workspace nobody shows instead (`Spare`).
const Swap = struct {
    to: ?*Workspace = null,
    others: []*Screen = &.{},
    /// Each other screen's copy of the ID of the workspace it goes to.
    copies: [][]u8 = &.{},
    /// Where the other screens go when `to` is pinned elsewhere.
    spare: ?Spare = null,

    /// Prepared before the answer: `screen.workspace_changed` for each
    /// screen that moves goes into `batch`. `taken`: workspaces the call
    /// already hands to other screens, which a `Spare` skips.
    fn init(
        p: *Product,
        a: std.mem.Allocator,
        batch: *Batch,
        screen: *const Screen,
        w: *const Workspace,
        taken: []const *const Workspace,
    ) !Swap {
        if (p.screens.config.same_workspace != .swap) return .{};
        const old = p.workspace(screen.workspace) orelse return .{};
        if (old == w or old.session != w.session) return .{};
        var others: std.ArrayList(*Screen) = .empty;
        for (p.screens.all.items) |y| if (y != screen and
            y.conn != null and
            eq(u8, y.workspace, w.id)) try others.append(a, y);

        if (others.items.len == 0) return .{};
        var self: Swap = .{ .to = old };
        errdefer self.deinit(p);
        // A workspace pinned to another screen is not handed to these.
        if (p.screens.config.pinnedTo(old.number)) |name| if (!eq(
            u8,
            name,
            others.items[0].name,
        )) {
            const skip = try a.alloc(*const Workspace, taken.len + 1);
            skip[0] = w;
            @memcpy(skip[1..], taken);
            self.spare = (try Spare.find(
                p,
                a,
                batch,
                w.session,
                others.items[0],
                skip,
                true,
            )) orelse return .{};
            self.to = self.spare.?.w;
        };

        const to = self.to.?;
        for (others.items) |y| try appendChanged(batch, a, y, to);
        self.others = try p.a.dupe(*Screen, others.items);
        self.copies = try p.a.alloc([]u8, others.items.len);
        for (self.copies) |*x| x.* = &.{};
        for (self.copies) |*x| x.* = try p.a.dupe(u8, to.id);
        return self;
    }

    fn apply(self: *Swap, p: *Product) void {
        if (self.spare) |*x| x.commit(p);
        for (self.others, self.copies) |y, *x| {
            putOn(p, y, x.*);
            x.* = &.{};
            remember(p, y, self.to.?);
        }
        self.deinit(p);
    }

    fn deinit(self: *Swap, p: *Product) void {
        if (self.spare) |*x| x.deinit(p);
        for (self.copies) |x| p.a.free(x);
        p.a.free(self.copies);
        p.a.free(self.others);
        self.* = .{};
    }
};

/// When workspaces go and their session stays, each connected screen
/// showing one of them moves to a `Spare`, the gone ones and those
/// already handed out skipped: two such screens never land on one
/// workspace. Prepared before the answer (`screen.workspace_changed` into
/// `batch`, ahead of the `workspace.removed`), applied after it.
pub const Rehome = struct {
    /// The screens that move, the `Spare` each goes to and its copy of
    /// that one's ID: the first `len` of each.
    screens: []*Screen = &.{},
    spares: []Spare = &.{},
    copies: [][]u8 = &.{},
    len: usize = 0,

    pub fn init(
        p: *Product,
        a: std.mem.Allocator,
        batch: *Batch,
        gone: []const *Workspace,
    ) !Rehome {
        var on: std.ArrayList(*Screen) = .empty;
        for (p.screens.all.items) |y| if (y.conn != null) if (p.workspace(y.workspace)) |w| {
            if (std.mem.indexOfScalar(*Workspace, gone, w) != null) try on.append(a, y);
        };
        if (on.items.len == 0) return .{};
        var self: Rehome = .{};
        errdefer self.deinit(p);
        self.screens = try p.a.alloc(*Screen, on.items.len);
        self.spares = try p.a.alloc(Spare, on.items.len);
        self.copies = try p.a.alloc([]u8, on.items.len);
        var taken: std.ArrayList(*const Workspace) = .empty;
        try taken.appendSlice(a, gone);
        for (on.items) |y| {
            const s = p.workspace(y.workspace).?.session;
            var x = (try Spare.find(p, a, batch, s, y, taken.items, true)) orelse continue;
            const copy = p.a.dupe(u8, x.w.id) catch |err| {
                x.deinit(p);
                return err;
            };
            self.screens[self.len] = y;
            self.spares[self.len] = x;
            self.copies[self.len] = copy;
            self.len += 1;
            try taken.append(a, x.w);
            try appendChanged(batch, a, y, x.w);
        }
        return self;
    }

    /// Call once the answer is queued: nothing fails from here.
    pub fn apply(self: *Rehome, p: *Product) void {
        const n = self.len;
        for (self.screens[0..n], self.spares[0..n], self.copies[0..n]) |y, *x, *copy| {
            x.commit(p);
            putOn(p, y, copy.*);
            copy.* = &.{};
            remember(p, y, x.w);
        }
        self.deinit(p);
    }

    pub fn deinit(self: *Rehome, p: *Product) void {
        for (self.spares[0..self.len]) |*x| x.deinit(p);
        for (self.copies[0..self.len]) |x| p.a.free(x);
        p.a.free(self.spares);
        p.a.free(self.copies);
        p.a.free(self.screens);
        self.* = .{};
    }
};

/// A workspace of session `s` for screen `y` that no connected screen
/// shows, is not in `taken` and is not pinned to another screen: `y`'s
/// pinned default, else the lowest-numbered one, else (with `may_make`) a
/// new empty one with the lowest number free, not pinned elsewhere and not
/// one of `taken`'s. `taken` holds what this call already hands out, new
/// ones not yet listed included, so two finds in one call never pick the
/// same number. A new one goes into the batch as `workspace.created` and is
/// listed by `commit`, after the answer.
const Spare = struct {
    w: *Workspace,
    created: bool = false,

    /// Null when the session is being removed or no number is free.
    fn find(
        p: *Product,
        a: std.mem.Allocator,
        batch: *Batch,
        s: *Session,
        y: *const Screen,
        taken: []const *const Workspace,
        may_make: bool,
    ) !?Spare {
        const sc = p.screens.config;
        var open: std.ArrayList(u32) = .empty;
        var used: std.ArrayList(u32) = .empty;
        for (p.workspaces.items) |x| if (x.session == s and !x.removed) {
            try used.append(a, x.number);
            if (free(p, x, y.name, taken)) try open.append(a, x.number);
        };
        for (taken) |x| if (x.session == s) try used.append(a, x.number);
        const got = pick(
            open.items,
            used.items,
            try pinnedElsewhere(a, sc, y.name),
            sc.defaultOf(y.name),
            may_make and s.sealed == 0,
        ) orelse return null;
        return switch (got) {
            .existing => |n| .{ .w = p.byNumber(s, n).? },
            .new => |n| try make(p, a, batch, s, y, n, taken.len),
        };
    }

    const Pick = union(enum) { existing: u32, new: u32 };

    /// `find` on numbers: `default` when it is `open`, else the lowest
    /// `open` one, else (with `may_make`) a new one numbered `default`
    /// when unused, else the lowest number neither `used` nor `pinned` (to
    /// other screens). `open`: the workspaces the screen may take; `used`:
    /// every number in use or already handed out in the call, so two picks
    /// in one call never get the same one.
    fn pick(
        open: []const u32,
        used: []const u32,
        pinned: []const u32,
        default: ?u32,
        may_make: bool,
    ) ?Pick {
        const has = std.mem.indexOfScalar;
        if (default) |n| if (has(u32, open, n) != null) return .{ .existing = n };
        var best: ?u32 = null;
        for (open) |n| if (best == null or n < best.?) {
            best = n;
        };
        if (best) |n| return .{ .existing = n };
        if (!may_make) return null;
        var n: u32 = default orelse 1;
        if (has(u32, used, n) != null) n = 1;
        while (n <= product_mod.max_number) : (n += 1) {
            if (has(u32, used, n) == null and has(u32, pinned, n) == null) return .{ .new = n };
        }
        return null;
    }

    test pick {
        const cases = [_]struct {
            open: []const u32,
            used: []const u32,
            pinned: []const u32 = &.{},
            default: ?u32 = null,
            make: bool = true,
            want: ?Pick,
        }{
            .{ .open = &.{ 3, 2 }, .used = &.{ 1, 2, 3 }, .want = .{ .existing = 2 } },
            .{ .open = &.{ 2, 4 }, .used = &.{ 2, 4 }, .default = 4, .want = .{ .existing = 4 } },
            // Two screens moved in one call: the first one's pick is used.
            .{ .open = &.{}, .used = &.{ 1, 2 }, .want = .{ .new = 3 } },
            .{ .open = &.{}, .used = &.{ 1, 2, 3 }, .want = .{ .new = 4 } },
            .{ .open = &.{}, .used = &.{1}, .pinned = &.{ 2, 3 }, .want = .{ .new = 4 } },
            .{ .open = &.{}, .used = &.{1}, .default = 7, .want = .{ .new = 7 } },
            .{ .open = &.{}, .used = &.{1}, .make = false, .want = null },
        };
        for (cases) |x| try std.testing.expectEqual(
            x.want,
            pick(x.open, x.used, x.pinned, x.default, x.make),
        );
    }

    /// No connected screen shows `x`, no other screen's move lands on it
    /// (`Handoff.land`), it is not in `skip` and not pinned to a screen
    /// other than `mine`.
    fn free(
        p: *const Product,
        x: *const Workspace,
        mine: []const u8,
        skip: []const *const Workspace,
    ) bool {
        if (std.mem.indexOfScalar(*const Workspace, skip, x) != null or x.removed or shown(p, x))
            return false;
        if (landingOn(p, x, mine)) return false;
        const pin = p.screens.config.pinnedTo(x.number) orelse return true;
        return eq(u8, pin, mine);
    }

    /// A new empty workspace numbered `n`, owned by `y`'s principal, with
    /// room for `more` new ones listed in the same call.
    fn make(
        p: *Product,
        a: std.mem.Allocator,
        batch: *Batch,
        s: *Session,
        y: *const Screen,
        n: u32,
        more: usize,
    ) !Spare {
        try p.workspaces.ensureUnusedCapacity(p.a, 1 + more);
        const w = try p.a.create(Workspace);
        w.* = .{
            .id = &.{},
            .name = "",
            .session = s,
            .owner = y.principal,
            .nodes = &.{},
            .number = n,
        };
        var self: Spare = .{ .w = w, .created = true };
        errdefer self.deinit(p);
        w.nodes = try p.a.alloc(layout.Node, 0);
        w.id = try p.allocateId('w', &p.next_workspace);
        try batch.append(
            try Product.resourceName(a, "workspace", w.id),
            "workspace.created",
            .{
                .workspace = w.id,
                .session = s.id,
                .name = "",
                .number = n,
                .revision = @as(u64, 1),
                .nodes = w.nodes,
            },
        );
        return self;
    }

    /// Lists a new workspace: call once the answer is queued.
    fn commit(self: *Spare, p: *Product) void {
        if (!self.created) return;
        p.workspaces.appendAssumeCapacity(self.w);
        self.created = false;
    }

    fn deinit(self: *Spare, p: *Product) void {
        if (!self.created) return;
        self.w.destroy(p.a);
        self.created = false;
    }
};

/// With swap, the one of several screens (`from_pane`'s viewers) that a
/// workspace goes to: one already showing it, else the one whose host
/// terminal has focus, else the most recently active.
fn pickScreen(screens: []const *Screen, wid: []const u8) *Screen {
    for (screens) |x| if (eq(u8, x.workspace, wid)) return x;
    var best = screens[0];
    for (screens[1..]) |x| if (rather(x, best)) {
        best = x;
    };
    return best;
}

/// `x` is a better pick than `best`: its host terminal has focus and
/// `best`'s has not, or both alike and `x` was active later.
fn rather(x: *const Screen, best: *const Screen) bool {
    return (x.host_focused and !best.host_focused) or
        (x.host_focused == best.host_focused and x.active > best.active);
}

/// The one screen where something meant for the person (a toast, a
/// forwarded notification, the clipboard) goes: `pressing` (the screen
/// whose key or call caused it) while connected, else the connected
/// screen whose host terminal has focus, else the most recently active.
/// Null when no screen is connected.
pub fn oneScreen(p: *const Product, pressing: ?*Screen) ?*Screen {
    return pickOne(p.screens.all.items, pressing, {}, anyScreen);
}

/// `oneScreen` among the screens `keep(ctx, screen)` accepts (`pressing`
/// too).
pub fn oneScreenWhere(
    p: *const Product,
    pressing: ?*Screen,
    ctx: anytype,
    comptime keep: fn (@TypeOf(ctx), *Screen) bool,
) ?*Screen {
    return pickOne(p.screens.all.items, pressing, ctx, keep);
}

fn pickOne(
    screens: []const *Screen,
    pressing: ?*Screen,
    ctx: anytype,
    comptime keep: fn (@TypeOf(ctx), *Screen) bool,
) ?*Screen {
    if (pressing) |x| if (x.conn != null and keep(ctx, x)) return x;
    var best: ?*Screen = null;
    for (screens) |x| if (x.conn != null and keep(ctx, x)) {
        if (best == null or rather(x, best.?)) best = x;
    };
    return best;
}

fn anyScreen(_: void, _: *Screen) bool {
    return true;
}

/// `screen.show`: put a workspace of its session on a screen (named by
/// `screen`, a ticket's, or every one viewing `from_pane`) in place, with
/// no reconnect. `screen.workspace_changed` tells each screen that changes,
/// which then shows it. The workspace is an ID or a number: a number
/// nobody uses makes an empty workspace. With `screens.same_workspace`
/// swap a workspace is on one screen of its session: a screen that shows
/// it already takes the one the target leaves, and of several viewers of
/// `from_pane` one gets it (`pickScreen`).
pub fn showWorkspace(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    const picked = (try pickScreens(p, c, .{ .unnamed = .fail })) orelse return;
    // A viewer handing off between connections takes no workspace.
    var screens: std.ArrayList(*Screen) = .empty;
    for (picked.screens) |x| if (x.conn != null) try screens.append(a, x);
    if (screens.items.len == 0)
        return c.fail(
            "not_found.viewer",
            "no screen is viewing the pane",
            .{ .pane = c.str("from_pane") },
        );
    if (picked.ticket == null and !try admitScreens(p, c, screens.items)) return;
    const token: ?[32]u8 = if (picked.ticket) |t| t.token else null;

    const wanted = c.str("workspace").?;
    // A number counts in the screens' session.
    const number: ?u32 = if (p.workspace(wanted) == null)
        @import("pane_open.zig").numberOf(wanted) orelse return fail(c, "not_found.workspace")
    else
        null;

    const s: ?*Session = if (number != null) p.session(screens.items[0].session) else null;
    if (number != null and s == null)
        return c.fail(
            "conflict.session",
            "the screen shows no session to number the workspace in",
            .{ .screen = screens.items[0].id, .session = optional(screens.items[0].session) },
        );

    const found: ?*Workspace = if (number) |n| p.byNumber(s.?, n) else p.workspace(wanted);
    // A new empty workspace: built now, listed once the answer is queued.
    var created: ?*Workspace = null;
    errdefer if (created) |w| w.destroy(p.a);

    if (found) |w| {
        if (!try p.admit(c, .read, .{ .kind = "workspace", .id = w.id })) return;
    } else {
        if (!try p.admit(c, .write, .{ .kind = "session", .id = s.?.id })) return;
        if (s.?.sealed > 0) return fail(c, "conflict.removing");
        try p.workspaces.ensureUnusedCapacity(p.a, 1);
        const w = try p.a.create(Workspace);
        w.* = .{
            .id = &.{},
            .name = "",
            .session = s.?,
            .owner = c.conn.identity.principal,
            .nodes = &.{},
            .number = number.?,
        };
        created = w;
        w.nodes = try p.a.alloc(layout.Node, 0);
        w.id = try p.allocateId('w', &p.next_workspace);
    }

    const w = found orelse created.?;
    for (screens.items) |x| if (!eq(u8, x.session, w.session.id))
        return c.fail(
            "conflict.session",
            "the workspace is in another session than the screen shows; screen.switch changes " ++
                "session",
            .{ .screen = x.id, .session = optional(x.session) },
        );

    if (p.screens.config.same_workspace == .swap and screens.items.len > 1) {
        const one = pickScreen(screens.items, w.id);
        screens.clearRetainingCapacity();
        screens.appendAssumeCapacity(one);
    }

    // A workspace pinned to a screen of the session goes there alone,
    // mirror or not.
    if (pinnedScreen(p, w)) |x| if (screens.items.len > 1 or x != screens.items[0]) {
        if (std.mem.indexOfScalar(*Screen, screens.items, x) == null)
            if (!try p.admit(c, .write, .{ .kind = "screen", .id = x.id })) return;
        screens.clearRetainingCapacity();
        screens.appendAssumeCapacity(x);
    };

    // Answering frees the call's arena: the screens and, for each that
    // changes, its copy of the workspace ID live on the heap until then.
    const targets = try p.a.dupe(*Screen, screens.items);

    defer p.a.free(targets);
    const owned = try p.a.alloc(?[]u8, targets.len);
    defer p.a.free(owned);
    @memset(owned, null);
    errdefer for (owned) |x| if (x) |y| p.a.free(y);
    const ids = try a.alloc([]const u8, targets.len);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    if (created != null)
        try batch.append(
            try Product.resourceName(a, "workspace", w.id),
            "workspace.created",
            .{
                .workspace = w.id,
                .session = w.session.id,
                .name = "",
                .number = w.number,
                .revision = @as(u64, 1),
                .nodes = w.nodes,
            },
        );

    // With swap there is one target: the screens it swaps with move too.
    var swap: Swap = .{};
    errdefer swap.deinit(p);
    for (targets, ids, owned) |x, *id, *copy| {
        id.* = x.id;
        if (eq(u8, x.workspace, w.id)) continue;
        copy.* = try p.a.dupe(u8, w.id);
        try appendChanged(&batch, a, x, w);
        swap = try Swap.init(p, a, &batch, x, w, &.{});
    }

    try batch.reserve();
    try c.ok(
        .{
            .screens = ids,
            .session = w.session.id,
            .workspace = w.id,
            .number = w.number,
            .created = created != null,
        },
    );

    if (created) |x| {
        p.workspaces.appendAssumeCapacity(x);
        created = null;
    }

    swap.apply(p);
    for (targets, owned) |x, copy| {
        if (copy) |y| putOn(p, x, y);
        remember(p, x, w);
    }

    batch.commit();
    if (token) |t| consume(p, t);
}

/// The connected screen `w` is pinned to (`screens.pins`), when it is
/// attached to `w`'s session.
fn pinnedScreen(p: *const Product, w: *const Workspace) ?*Screen {
    const name = p.screens.config.pinnedTo(w.number) orelse return null;
    const x = named(p, name) orelse return null;
    return if (eq(u8, x.session, w.session.id)) x else null;
}

/// The live workspace a connected screen (by ID or name) shows; null
/// when it shows none or is not attached.
pub fn screenWorkspace(p: *Product, ref: []const u8) ?*Workspace {
    const x = screenByRef(p, ref) orelse return null;
    return p.workspace(x.workspace);
}

/// Whether a connected screen shows `w`.
/// A screen other than `mine` moved to `w`'s session lands on `w` once
/// its new connection takes it over, which it has not yet.
fn landingOn(p: *const Product, w: *const Workspace, mine: []const u8) bool {
    const now = p.leaders.now();
    for (p.screens.all.items) |x| if (x.handoff) |h| if (h.land) |id| {
        if (!h.adopted and now < h.until and eq(u8, id, w.id) and !eq(u8, x.name, mine))
            return true;
    };
    return false;
}

pub fn shown(p: *const Product, w: *const Workspace) bool {
    for (p.screens.all.items) |x| if (x.conn != null and eq(u8, x.workspace, w.id)) return true;
    return false;
}

/// The screens showing `w` for `workspace.get`, and the workspace area that fits
/// them all (the smallest of theirs), null when none reported one.
pub const ScreenItem = struct { screen: []const u8, cols: u16, rows: u16, area: Size2 };

pub fn workspaceScreens(
    a: std.mem.Allocator,
    p: *Product,
    w: *const Workspace,
) !struct { area: ?Size2, screens: []const ScreenItem } {
    var out: std.ArrayList(ScreenItem) = .empty;
    var area: ?Size2 = null;
    for (p.screens.all.items) |x| {
        if (x.conn == null or !eq(u8, x.workspace, w.id)) continue;
        try out.append(
            a,
            .{ .screen = x.id, .cols = x.size.cols, .rows = x.size.rows, .area = x.area },
        );
        area = if (area) |m|
            .{ .cols = @min(m.cols, x.area.cols), .rows = @min(m.rows, x.area.rows) }
        else
            x.area;
    }
    return .{ .area = area, .screens = out.items };
}

/// `screen.size` and `screen.ticket` are for screens only: a connection
/// that has not said `screen.hello` is refused.
fn notScreen(c: *proto.Call) !void {
    return c.fail(
        "denied.screen",
        "only a screen (a connection that said screen.hello) may call this",
        struct {}{},
    );
}

pub fn mintTicket(p: *Product, c: *proto.Call) !void {
    const screen = p.screens.of(c.conn) orelse return notScreen(c);
    const sid = c.str("session").?;
    if (!try p.admit(c, .read, .{ .kind = "session", .id = sid })) return;
    const s = p.session(sid) orelse return fail(c, "not_found.session");
    const w = if (c.str("workspace")) |wid| blk: {
        const x = p.workspace(wid) orelse return fail(c, "not_found.workspace");
        if (x.session != s) return fail(c, "not_found.workspace");
        break :blk x;
    } else for (p.workspaces.items) |x| {
        if (!x.removed and x.session == s) break x;
    } else return fail(c, "not_found.workspace");

    // A registered table's bind, or the click target a program set on its
    // status segment: only that registrant (and this screen) may spend the
    // ticket, whoever else learns it. Config and built-in ones stay unbound.
    if (c.str("table") != null and c.str("segment") != null)
        return c.fail(
            "invalid_params.segment",
            "give at most one of table or segment",
            .{ .param = "segment" },
        );
    const holder: ?g.Id = if (c.str("table")) |name|
        (p.keytables.find(name) orelse return c.fail(
            "not_found.keys",
            "no such key registration",
            .{ .name = name },
        )).principal
    else if (c.str("segment")) |id| blk: {
        const seg = p.status.segment(id) orelse return c.fail(
            "not_found.segment",
            "no such status segment",
            .{ .id = id },
        );
        break :blk if (seg.origin == .pushed) seg.principal else null;
    } else null;

    var raw: [16]u8 = undefined;
    if (getentropy(&raw, raw.len) != 0) return fail(c, "unavailable.entropy");
    const token = std.fmt.bytesToHex(raw, .lower);
    // At most 16 outstanding tickets per screen; the oldest goes first.
    var count: usize = 0;
    for (p.screens.tickets.items) |t| count += @intFromBool(t.screen == screen);
    if (count >= max_tickets) for (p.screens.tickets.items, 0..) |t, i| if (t.screen == screen) {
        _ = p.screens.tickets.orderedRemove(i);
        break;
    };

    try p.screens.tickets.ensureUnusedCapacity(p.a, 1);
    try c.ok(
        .{
            .ticket = &token,
            .screen = screen.id,
            .session = s.id,
            .workspace = w.id,
            .ttl_ms = @as(u64, ticket_ms),
        },
    );

    p.screens.tickets.appendAssumeCapacity(
        .{
            .token = token,
            .screen = screen,
            .session = s,
            .workspace = w,
            .expires = p.leaders.now() + ticket_ms,
            .holder = holder,
        },
    );
}

/// `screen.focus` and `screen.switch`: move a screen to a pane or a
/// session. Exactly one of a screen ticket (minted for a binding's
/// `{ticket}`), `from_pane` (every screen viewing that pane) or `screen`
/// (an id or name; a desktop moving a screen with no keypress, which needs
/// write on it) picks the screens. With `all`, every screen of the session
/// moves too, to the workspace it showed there last; the picked ones land
/// on the pane, or on `screen.switch`'s `workspace`. `screen.moved` tells
/// each screen.
pub fn moveScreen(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    const picked = (try pickScreens(p, c, .{ .unnamed = .fail })) orelse return;
    const target = (try moveTarget(p, c)) orelse return;
    if (target.workspace) |w| for (picked.screens) |x| if (eq(u8, x.session, w.session.id))
        return c.fail(
            "conflict.session",
            "the screen shows the workspace's session already; screen.show changes workspace",
            .{ .screen = x.id, .session = w.session.id },
        );
    const moved = try pinnedMove(
        p,
        a,
        if (c.flag("all")) try sessionMates(p, a, picked.screens) else picked.screens,
        target.pane,
    );

    // A ticket stands for its own screen only: the others need write.
    const own = if (picked.ticket) |t| moved[0] == t.screen else false;
    if (!try admitScreens(p, c, if (own) moved[1..] else moved)) return;
    try emitMoved(p, c, moved, @min(picked.screens.len, moved.len), target);
    if (picked.ticket) |t| consume(p, t.token);
}

/// `screen.focus` (and a notification's `open`) on a pane whose workspace
/// is pinned to a screen of its session (`screens.pins`): that screen
/// moves, and no other.
pub fn pinnedMove(
    p: *Product,
    a: std.mem.Allocator,
    moved: []const *Screen,
    to: ?*const Pane,
) ![]const *Screen {
    const pane = to orelse return moved;
    const x = pinnedScreen(p, pane.workspace orelse return moved) orelse return moved;
    if (moved.len == 1 and moved[0] == x) return moved;
    const one = try a.alloc(*Screen, 1);
    one[0] = x;
    return one;
}

/// `all`: `moved` first, then every other connected screen showing a
/// session one of them shows.
fn sessionMates(p: *Product, a: std.mem.Allocator, moved: []const *Screen) ![]const *Screen {
    var out: std.ArrayList(*Screen) = .empty;
    try out.appendSlice(a, moved);
    for (p.screens.all.items) |x| {
        if (x.conn == null or x.session.len == 0) continue;
        if (std.mem.indexOfScalar(*Screen, out.items, x) != null) continue;
        for (moved) |m| if (eq(u8, m.session, x.session)) {
            try out.append(a, x);
            break;
        };
    }
    return out.items;
}

const MoveTarget = struct { session: *Session, pane: ?*Pane, workspace: ?*Workspace = null };

/// The `pane` (screen.focus) or the `session` or `workspace`
/// (screen.switch) to move to; null when the call already failed.
fn moveTarget(p: *Product, c: *proto.Call) !?MoveTarget {
    if (c.str("pane")) |pid| {
        if (!try p.admit(c, .read, .{ .kind = "pane", .id = pid })) return null;
        const x = p.pane(pid) orelse return failNull(c, "not_found.pane");
        if (x.layer == .stash) return failNull(c, "conflict.stashed");
        if (x.layer == .popup or x.layer == .drawer) {
            try c.fail(
                "conflict.layer",
                "a popup or drawer cannot be focused by another screen",
                .{ .layer = floats.wireLayer(x) },
            );
            return null;
        }
        return .{ .session = x.home(), .pane = x };
    }
    if (c.str("workspace")) |wid| {
        if (!try p.admit(c, .read, .{ .kind = "workspace", .id = wid })) return null;
        const w = p.workspace(wid) orelse return failNull(c, "not_found.workspace");
        if (c.str("session")) |sid| if (!eq(u8, sid, w.session.id)) {
            try c.fail(
                "conflict.session",
                "the workspace is in another session",
                .{ .workspace = w.id, .session = w.session.id },
            );
            return null;
        };
        if (!try p.admit(c, .read, .{ .kind = "session", .id = w.session.id })) return null;
        return .{ .session = w.session, .pane = null, .workspace = w };
    }
    const sid = c.str("session") orelse {
        try c.fail(
            "invalid_params.session",
            "give session or workspace",
            .{ .param = "session" },
        );
        return null;
    };
    if (!try p.admit(c, .read, .{ .kind = "session", .id = sid })) return null;
    return .{
        .session = p.session(sid) orelse return failNull(c, "not_found.session"),
        .pane = null,
    };
}

fn failNull(c: *proto.Call, code: []const u8) !?MoveTarget {
    try fail(c, code);
    return null;
}

/// `screen.run`: a screen runs one of its key actions, named as the keys
/// config names it, as if its key were pressed. Exactly one of a screen
/// ticket (spent), `from_pane` (every screen viewing it) or `screen` picks
/// the screens, with the rights `screen.focus` asks for; `screen.run` tells
/// each.
fn runAction(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    const name = c.str("command").?;
    if (std.mem.indexOfScalar(u8, name, '.') != null or !keys.knownAction(name))
        return c.fail(
            "invalid_params.command",
            "not an action of the screen",
            .{ .command = name },
        );

    const args = c.str("args");
    if (args) |text| {
        const v = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch null;
        if (v == null or v.? != .object)
            return c.fail("invalid_params.args", "args is not JSON object text", .{});
    }

    const picked = (try pickScreens(p, c, .{ .unnamed = .fail })) orelse return;
    if (picked.ticket == null and !try admitScreens(p, c, picked.screens)) return;

    const ids = try a.alloc([]const u8, picked.screens.len);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    for (picked.screens, ids) |screen, *id| {
        id.* = screen.id;
        try batch.append(
            try Product.resourceName(a, "screen", screen.id),
            "screen.run",
            .{ .screen = screen.id, .command = name, .args = args },
        );
    }
    try batch.reserve();
    try c.ok(.{ .screens = ids });
    batch.commit();
    if (picked.ticket) |t| consume(p, t.token);
}

/// The screens a call picks, and the ticket that picked them.
pub const Picked = struct { screens: []const *Screen, ticket: ?Ticket = null };

/// How `pickScreens` picks.
pub const How = struct {
    /// With no screen named: fail, pick the caller's own screen (else
    /// `oneScreen`), pick the caller's own screen only, or pick none.
    unnamed: Unnamed,
    /// `act` on the screens, or only `read` them.
    use: Use = .act,
};

pub const Unnamed = enum { fail, own, own_only, none };

/// `act`: `from_pane` needs write on its pane, and finding no screen
/// fails. `read`: `from_pane` needs read on its pane, finding no screen
/// (none viewing `from_pane`, none connected) is an empty pick, and a
/// ticket's screen may have detached.
pub const Use = enum { act, read };

/// The screens named by one of `screen` (an id or a name), `ticket` (a
/// live screen ticket the caller may spend, whose screen is still
/// connected) or `from_pane` (every screen viewing that pane; write on the
/// pane), as `how.use` relaxes them. With none of them, `how.unnamed` says. Null when the call has
/// been answered. The caller checks write on the screens (`admitScreens`),
/// but on a ticket's own screen.
pub fn pickScreens(p: *Product, c: *proto.Call, how: How) !?Picked {
    const a = c.arena();
    const by = c.str("screen");
    const from = c.str("from_pane");
    const given = @as(u8, @intFromBool(by != null)) +
        @intFromBool(from != null) +
        @intFromBool(json.get(c.params, "ticket") != null);
    if (given > 1 or (given == 0 and how.unnamed == .fail)) {
        try c.fail("invalid_params.screen", switch (how.unnamed) {
            .fail => "give exactly one of screen, ticket or from_pane",
            .own, .own_only, .none => "give at most one of ticket, from_pane or screen",
        }, .{ .param = "screen" });
        return null;
    }

    if (given == 0 and how.unnamed == .none) return .{ .screens = &.{} };

    const one = try a.alloc(*Screen, 1);
    if (given == 0) {
        const own = p.screens.of(c.conn);
        one[0] = (if (how.unnamed == .own_only) own else oneScreen(p, own)) orelse {
            if (how.use == .read) return .{ .screens = &.{} };
            try c.fail("not_found.screen", if (how.unnamed == .own_only)
                "the caller is no screen: give a ticket or from_pane"
            else
                "no screen is connected", .{ .screen = "" });
            return null;
        };
        return .{ .screens = one };
    }

    if (from) |src_id| {
        const grant: proto.schema.Grant = if (how.use == .read) .read else .write;
        if (!try p.admit(c, grant, .{ .kind = "pane", .id = src_id })) return null;
        const src = p.pane(src_id) orelse {
            try fail(c, "not_found.pane");
            return null;
        };
        var viewers: std.ArrayList(*Screen) = .empty;
        try viewersOf(p, a, src, &viewers);
        if (viewers.items.len == 0 and how.use == .act) {
            try c.fail("not_found.viewer", "no screen is viewing the pane", .{ .pane = src.id });
            return null;
        }
        return .{ .screens = viewers.items };
    }

    if (by) |ref| {
        one[0] = screenByRef(p, ref) orelse {
            try c.fail(
                "not_found.screen",
                "no connected screen has that id or name",
                .{ .screen = ref },
            );
            return null;
        };
        return .{ .screens = one };
    }

    const t = (try liveTicket(p, c, c.str("ticket") orelse "", .screen)) orelse return null;
    if (t.screen.conn == null and how.use == .act) {
        try c.fail(
            "not_found.screen",
            "the ticket's screen has detached",
            .{ .screen = t.screen.id },
        );
        return null;
    }
    one[0] = t.screen;
    return .{ .screens = one, .ticket = t };
}

/// `from_pane` acts on the screens viewing a pane, which belong to the
/// human: it needs write on each of them (on its session or the server),
/// as `screen` does. Write on the pane alone, which every app holds on its
/// own, is not enough; a ticket from the human's keypress is the other way.
pub fn admitScreens(p: *Product, c: *proto.Call, screens: []const *Screen) !bool {
    for (screens) |x| if (!try p.admit(c, .write, .{ .kind = "screen", .id = x.id })) return false;
    return true;
}

/// The screens streaming `src`.
/// A screen handing off views the global popups and drawers it showed until its
/// new connection streams them again.
pub fn viewersOf(
    p: *Product,
    a: std.mem.Allocator,
    src: *const Pane,
    out: *std.ArrayList(*Screen),
) !void {
    const now = p.leaders.now();
    for (p.screens.all.items) |screen| {
        const streaming = if (screen.conn) |conn| for (p.streams.attachments.items) |att| {
            if (att.conn == conn and att.stream.pane == src.pane and !att.stream.closed) break true;
        } else false else false;
        if (screen.handing(src.id, now) != null) {
            if (!(streaming and screen.handoff.?.adopted)) {
                try out.append(a, screen);
                continue;
            }
            screen.handoff.?.forget(p.a, src.id);
        }
        if (streaming) try out.append(a, screen);
    }
}

/// A move to another session: each screen keeps viewing the global popups
/// and drawers it streams, while it reconnects.
fn startHandoff(p: *Product, screen: *Screen) !void {
    const conn = screen.conn orelse return;
    var h: Handoff = .{ .until = p.leaders.now() + handoff_ms };
    errdefer h.deinit(p.a);
    for (p.panes.items) |pane| if (!pane.removed) if (pane.float) |f| if (f.global) {
        for (p.streams.attachments.items) |att| if (att.conn == conn and
            att.stream.pane == pane.pane and
            !att.stream.closed)
        {
            try h.globals.ensureUnusedCapacity(p.a, 1);
            h.globals.appendAssumeCapacity(.{ .pane = try p.a.dupe(u8, pane.id), .show = true });
            break;
        };
    };
    if (screen.handoff) |*old| old.deinit(p.a);
    screen.handoff = h;
}

/// `screen.moved` for each screen; the first `lands` land on the target's
/// pane or workspace, the rest show the workspace they showed there last.
fn emitMoved(
    p: *Product,
    c: *proto.Call,
    screens: []const *Screen,
    lands: usize,
    target: MoveTarget,
) !void {
    const a = c.arena();
    const s = target.session;
    const win: ?[]const u8 = if (target.pane) |x|
        x.workspaceId()
    else if (target.workspace) |w| w.id else null;
    const pid: ?[]const u8 = if (target.pane) |x| x.id else null;
    const ids = try a.alloc([]const u8, screens.len);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    const res = try Product.resourceName(a, "session", s.id);
    for (screens, ids, 0..) |screen, *id, i| {
        id.* = screen.id;
        const landing_here = i < lands;
        // Only a screen going to a pane of its own session stays connected.
        const stays = landing_here and pid != null and eq(u8, screen.session, s.id);
        if (!stays) try startHandoff(p, screen);
        if (!stays and landing_here) if (win) |w| if (screen.handoff) |*h| {
            const owned = try p.a.dupe(u8, w);
            if (h.land) |old| p.a.free(old);
            h.land = owned;
        };
        try batch.append(
            res,
            "screen.moved",
            .{
                .screen = screen.id,
                .session = s.id,
                .workspace = if (landing_here) win else null,
                .pane = if (landing_here) pid else null,
            },
        );
    }
    try batch.reserve();
    if (screens.len == 1 and json.get(c.params, "ticket") != null)
        try c.ok(.{ .screen = ids[0], .session = s.id, .workspace = win, .pane = pid })
    else
        try c.ok(.{ .screens = ids, .session = s.id, .workspace = win, .pane = pid });
    batch.commit();
}

fn screenTicketDenied(p: *Product, c: *proto.Call, reason: []const u8) !void {
    p.screens.denied_tickets += 1;
    return c.fail(
        "denied.screen_ticket",
        "a valid screen ticket from the screen's own binding is required",
        .{ .reason = reason },
    );
}

test "screen order: the configured names first, in their order, then attach order" {
    const a = std.testing.allocator;
    const names = [_][]const u8{ "1", "right", "", "left" };
    const none = try screenOrder(a, &.{}, &names);
    defer a.free(none);
    try std.testing.expectEqualSlices(usize, &.{ 0, 1, 2, 3 }, none);
    // An unknown name is skipped; an empty name never matches.
    const got = try screenOrder(a, &.{ "left", "gone", "right", "" }, &names);
    defer a.free(got);
    try std.testing.expectEqualSlices(usize, &.{ 3, 1, 0, 2 }, got);
}

test "screen pins: a workspace pinned twice, a non-number or a default outside its list is refused" {
    const E = cfg.Map(Pin).Entry;
    const ok = [_]E{
        .{ .name = "left", .value = .{ .workspaces = &.{ "1", "2", "3" }, .default = "1" } },
        .{ .name = "right", .value = .{ .workspaces = &.{ "4", "5" } } },
    };

    const sc: Config = .{ .pins = .{ .entries = &ok } };
    try std.testing.expectEqual(@as(?[]const u8, null), sc.failure());
    try std.testing.expectEqualStrings("right", sc.pinnedTo(5).?);
    try std.testing.expectEqual(@as(?[]const u8, null), sc.pinnedTo(6));
    try std.testing.expectEqual(@as(?u32, 1), sc.defaultOf("left"));
    try std.testing.expectEqual(@as(?u32, null), sc.defaultOf("right"));
    const twice = [_]E{
        .{ .name = "left", .value = .{ .workspaces = &.{"4"} } },
        .{ .name = "right", .value = .{ .workspaces = &.{ "5", "4" } } },
    };

    try std.testing.expectEqualStrings(
        "screens.pins.right.workspaces",
        (Config{ .pins = .{ .entries = &twice } }).failure().?,
    );

    const again = [_]E{.{ .name = "left", .value = .{ .workspaces = &.{ "4", "4" } } }};
    try std.testing.expectEqualStrings(
        "screens.pins.left.workspaces",
        (Config{ .pins = .{ .entries = &again } }).failure().?,
    );

    const word = [_]E{.{ .name = "left", .value = .{ .workspaces = &.{"w4"} } }};
    try std.testing.expectEqualStrings(
        "screens.pins.left.workspaces",
        (Config{ .pins = .{ .entries = &word } }).failure().?,
    );

    const outside = [_]E{.{ .name = "left", .value = .{ .workspaces = &.{"1"}, .default = "2" } }};
    try std.testing.expectEqualStrings(
        "screens.pins.left.default",
        (Config{ .pins = .{ .entries = &outside } }).failure().?,
    );
}

test "one screen: the pressing one, else host focus, else the latest active" {
    var conn: proto.Connection = undefined;
    var left: Screen = .{ .id = "left", .conn = &conn, .active = 5, .host_focused = false };
    var right: Screen = .{ .id = "right", .conn = &conn, .active = 3, .host_focused = false };
    var gone: Screen = .{ .id = "gone", .conn = null, .active = 9 };
    const all = [_]*Screen{ &left, &right, &gone };
    try std.testing.expectEqual(@as(?*Screen, null), pickOne(&.{}, null, {}, anyScreen));
    // Neither host has focus: the latest active connected screen.
    try std.testing.expectEqual(@as(?*Screen, &left), pickOne(&all, null, {}, anyScreen));
    // Host focus beats a later activity.
    right.host_focused = true;
    try std.testing.expectEqual(@as(?*Screen, &right), pickOne(&all, null, {}, anyScreen));
    // The pressing screen wins while connected.
    try std.testing.expectEqual(@as(?*Screen, &left), pickOne(&all, &left, {}, anyScreen));
    try std.testing.expectEqual(@as(?*Screen, &right), pickOne(&all, &gone, {}, anyScreen));
}
