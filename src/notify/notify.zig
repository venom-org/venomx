//! Notifications: the object, its lifecycle and its verbs. A notification
//! is an event with a time, kept in a bounded history. The server sets who
//! sent it (`app`, `source`); the poster says what it is about (`subject`),
//! what it says (`summary`, `body`) and how much it interrupts (`urgency`,
//! with `style` as its colour only). A `tag` is scoped to the poster's
//! namespace, and `repeat` says what a second post with the same tag does.
//! It is read or unread for everyone, and once closed it carries why.

const std = @import("std");
const omitNull = @import("proto").json.omitNull;
const proto = @import("proto");
const monotonicMs = @import("../core/root.zig").clock.monotonicMs;
const json = proto.json;
const g = proto.grants;
const product_mod = @import("../server/root.zig").product;
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Batch = product_mod.Batch;
const validText = @import("../server/root.zig").tags.validText;
const store = @import("store.zig");
const rules_mod = @import("rules.zig");
const on_mod = @import("on.zig");
const screens_mod = @import("../server/root.zig").screens;
const Value = std.json.Value;
const eq = std.mem.eql;
const wallMs = @import("../core/root.zig").clock.wallMs;
const state_file = @import("../core/root.zig").state_file;
const notification = @import("../core/root.zig").notification;
const Style = notification.Style;
const Action = notification.Action;
const max_actions = notification.max_actions;

pub const Urgency = enum { low, normal, critical };
pub const Origin = enum { verb, osc, bell, rule, server };
/// What a post whose tag is already kept does: `replace` takes over that
/// one (same id), `count` does the same and counts the repeat, `keep`
/// posts nothing and names the kept one.
pub const Repeat = enum { replace, count, keep };
pub const Reason = enum { expired, dismissed, withdrawn, action, replaced, evicted };
/// What a BEL from a pane's program does: raise attention (as
/// `attention.from_bell` allows), post a notification, or nothing.
pub const Bell = enum { attention, notify, off };

pub const max_summary = 128;
pub const max_body = 1024;
pub const max_tag = 128;
pub const max_action_id = 32;
pub const max_action_label = 32;
/// The default action: focus the pane the notification is about (its
/// subject, else its source).
pub const open_action = "open";
pub const default_ttl_ms = 8000;
/// The reserved app name: the compositor's own notices.
pub const reserved_app = "venomx";
/// The poster of a notification kept across a restart, unless it was the
/// owner: no live principal, so none withdraws it.
pub const gone_principal: g.Id = std.math.maxInt(g.Id);
/// What reading, dismissing and acting on notifications, and setting
/// do-not-disturb, need write on: `notify:root`, inside `server:root`, so a
/// key bind can grant a notification centre that and nothing more.
pub const manage: g.Resource = .{ .kind = "notify", .id = "root" };

pub fn defaultStyle(u: Urgency) Style {
    return switch (u) {
        .low, .normal => .accent,
        .critical => .@"error",
    };
}

/// The `.notify` config key.
pub const Config = struct {
    /// Off mutes every post, whatever its urgency or the rules say: the
    /// history keeps it, but it is no toast, not counted and not forwarded.
    enabled: bool = true,
    /// Notifications kept, open and closed together.
    history: u16 = 256,
    /// Notifications kept per app: a noisy app evicts only its own.
    history_per_app: u16 = 32,
    /// Forwarding to the host terminal, or to a command with no screen
    /// attached.
    forward: Forward = .{},
    /// How fast each principal may post with `notify.post`, and a pane's
    /// program with escape sequences.
    limits: Limits = .{},
    /// OSC 9 and OSC 777 from a pane's program post notifications.
    inband: bool = true,
    /// What a BEL from a pane's program does.
    bell: Bell = .attention,
    /// Policy applied to each post as it arrives (`rules.zig`).
    rules: []const rules_mod.Rule = &.{},
    /// Events that become notifications (`on.zig`).
    on: []const on_mod.On = &on_mod.defaults,

    pub fn check(self: Config) !void {
        if (self.history == 0 or self.history > 4096) return error.InvalidConfig;
        if (self.history_per_app == 0 or self.history_per_app > self.history)
            return error.InvalidConfig;
        if (self.limits.burst == 0 or self.limits.burst > 1000) return error.InvalidConfig;
        if (self.limits.per_minute == 0 or self.limits.per_minute > 6000)
            return error.InvalidConfig;
        if (self.limits.inband_per_minute == 0 or self.limits.inband_per_minute > 6000)
            return error.InvalidConfig;
        try @import("exec.zig").check(self.forward);
        if (rules_mod.failure(self.rules) != null) return error.InvalidConfig;
        if (on_mod.failure(self.on) != null) return error.InvalidConfig;
    }
};

/// When a post is forwarded: `unseen` when no screen whose host terminal
/// has focus shows its pane (by `exec` when no screen is attached),
/// `detached` only by `exec` when no screen is attached, `always` on a
/// screen and by `exec`, whatever is seen.
pub const When = enum { never, unseen, detached, always };

/// The `.notify.forward` config key: which posts leave venomx, and how.
pub const Forward = struct {
    when: When = .unseen,
    /// The lowest urgency forwarded; a rule's `forward` overrides it.
    min_urgency: Urgency = .normal,
    /// What a screen writes to its host terminal.
    via: notification.Via = .auto,
    /// Run when no screen is attached (or with `when` always). argv[0] is
    /// looked up in PATH. Empty: none.
    exec: []const []const u8 = &.{},
    /// A run still going after this long is killed.
    exec_timeout_ms: u32 = 5000,
    /// The most runs at once; a notification past it runs nothing.
    exec_max: u8 = 4,
};

/// A token bucket per principal: `burst` posts at once, then `per_minute`.
/// The owner's verb posts are not limited. A pane's escape sequences have a
/// bucket of their own that refills at `inband_per_minute`. The server's
/// own posts from events (`notify.on`, denial notices) share one bucket at
/// `per_minute`.
pub const Limits = struct {
    burst: u16 = 5,
    per_minute: u16 = 20,
    inband_per_minute: u16 = 6,
};

/// What a bucket limits: a principal's verb posts, its pane's in-band
/// posts, or the server's posts from events.
const Feed = enum { verb, inband, daemon };
/// One principal's bucket for one feed. A token is `per_token` units and it
/// gains `per_minute` units each ms, so the refill is exact.
const Bucket = struct { principal: g.Id, feed: Feed = .verb, units: u64, at_ms: i64 };
const per_token: u64 = 60_000;

fn refill(b: *Bucket, limits: Limits, now: i64) void {
    const full = @as(u64, limits.burst) * per_token;
    const elapsed: u64 = @intCast(@max(0, now - b.at_ms));
    const rate: u64 = if (b.feed == .inband) limits.inband_per_minute else limits.per_minute;
    b.units = @min(full, b.units +| elapsed *| rate);
    b.at_ms = now;
}

/// Takes a token from `principal`'s bucket; false when it is empty.
fn take(
    st: *State,
    a: std.mem.Allocator,
    limits: Limits,
    principal: g.Id,
    feed: Feed,
    now: i64,
) !bool {
    const b = for (st.buckets.items) |*x| {
        if (x.principal == principal and x.feed == feed) break x;
    } else blk: {
        try st.buckets.append(
            a,
            .{
                .principal = principal,
                .feed = feed,
                .units = @as(u64, limits.burst) * per_token,
                .at_ms = now,
            },
        );
        break :blk &st.buckets.items[st.buckets.items.len - 1];
    };
    refill(b, limits, now);
    if (b.units < per_token) return false;
    b.units -= per_token;
    return true;
}

/// `id=label` as an action; null when either half is invalid or `id` is
/// the reserved `open`.
pub fn parseAction(text: []const u8) ?Action {
    const eq_at = std.mem.indexOfScalar(u8, text, '=') orelse return null;
    const out: Action = .{ .id = text[0..eq_at], .label = text[eq_at + 1 ..] };
    if (out.id.len == 0 or out.id.len > max_action_id or eq(u8, out.id, open_action)) return null;
    for (out.id) |ch| if (!(std.ascii.isAlphanumeric(
        ch,
    ) or ch == '_' or ch == '-' or ch == '.')) return null;
    if (!validText(out.label, 1, max_action_label)) return null;
    return out;
}

pub const Notification = struct {
    id: []const u8,
    app: []const u8,
    /// The sender: its pane (null when it is no pane) and principal.
    source_pane: ?[]const u8,
    principal: g.Id,
    principal_name: []const u8,
    /// The sender's namespace; `tag` is scoped to it.
    namespace: []const u8,
    origin: Origin,
    /// The pane it is about, to jump to.
    subject: ?[]const u8,
    summary: []const u8,
    /// Empty when none.
    body: []const u8,
    urgency: Urgency,
    style: Style,
    /// 0 is sticky.
    ttl_ms: u64,
    /// Empty when none.
    tag: []const u8,
    /// Posts counted into it (`repeat = count`), itself included.
    count: u32 = 1,
    read: bool = false,
    closed: ?Reason = null,
    /// Screens show it as a toast: not low, not muted, and not held back
    /// by do-not-disturb (which only critical passes).
    toast: bool = true,
    /// The one screen that shows the toast (owned; `screens_mod.oneScreen` at
    /// the post); null when no screen was connected, and then the first
    /// screen to attach takes it (`claimToasts`).
    toast_screen: ?[]u8 = null,
    /// A rule, or `notify.enabled` off, muted it: kept in the history, but
    /// no toast, not counted and not forwarded.
    muted: bool = false,
    /// Monotonic ms of the post, for the TTL.
    posted: i64,
    /// Wall-clock Unix ms of the post.
    posted_at_ms: i64,
    /// Declared actions, owned; not kept across a restart (the poster
    /// waiting on them is gone).
    actions: []Action = &.{},
    /// Once closed with reason `action`: the action invoked (`open` or one
    /// of `actions`, borrowed from this notification).
    chosen: ?[]const u8 = null,

    pub fn destroy(self: *Notification, a: std.mem.Allocator) void {
        for (self.actions) |x| {
            a.free(x.id);
            a.free(x.label);
        }
        a.free(self.actions);
        a.free(self.id);
        a.free(self.app);
        if (self.source_pane) |x| a.free(x);
        a.free(self.principal_name);
        a.free(self.namespace);
        if (self.subject) |x| a.free(x);
        a.free(self.summary);
        a.free(self.body);
        a.free(self.tag);
        if (self.toast_screen) |x| a.free(x);
        a.destroy(self);
    }

    pub const Source = struct { pane: ?[]const u8, principal: []const u8 };

    pub const Wire = struct {
        id: []const u8,
        app: []const u8,
        source: Source,
        origin: []const u8,
        subject: ?[]const u8,
        summary: []const u8,
        body: ?[]const u8,
        urgency: []const u8,
        style: []const u8,
        ttl_ms: u64,
        namespace: []const u8,
        tag: ?[]const u8,
        count: ?u32,
        toast: bool,
        muted: ?bool,
        posted_at_ms: i64,
        actions: ?[]const Action,
        toast_screen: ?[]const u8 = null,
        /// Only in `notify.posted`: the screen that forwards it to its host.
        forward: ?ForwardTo = null,
    };

    pub const ForwardTo = struct { screen: []const u8, via: []const u8 };

    /// As `notify.posted` publishes it.
    pub fn json(self: *const Notification) Wire {
        return .{
            .id = self.id,
            .app = self.app,
            .source = .{ .pane = self.source_pane, .principal = self.principal_name },
            .origin = @tagName(self.origin),
            .subject = self.subject,
            .summary = self.summary,
            .body = if (self.body.len > 0) self.body else null,
            .urgency = @tagName(self.urgency),
            .style = @tagName(self.style),
            .ttl_ms = self.ttl_ms,
            .namespace = self.namespace,
            .tag = if (self.tag.len > 0) self.tag else null,
            .count = if (self.count > 1) self.count else null,
            .toast = self.toast,
            .toast_screen = self.toast_screen,
            .muted = if (self.muted) true else null,
            .posted_at_ms = self.posted_at_ms,
            .actions = if (self.actions.len > 0) self.actions else null,
        };
    }

    pub fn resource(self: *const Notification) g.Resource {
        return if (self.subject) |p|
            .{ .kind = "pane", .id = p }
        else
            .{ .kind = "server", .id = "root" };
    }

    /// The pane `open` focuses: the subject, else the source.
    pub fn openPane(self: *const Notification) ?[]const u8 {
        return self.subject orelse self.source_pane;
    }

    fn expired(self: *const Notification, now: i64) bool {
        return self.ttl_ms > 0 and now >= self.posted +| @as(i64, @intCast(self.ttl_ms));
    }
};

/// The history, oldest first.
pub const State = struct {
    list: std.ArrayList(*Notification) = .empty,
    next: u64 = 0,
    /// Where the history persists (`store.zig`); null keeps it in
    /// memory only.
    file: ?[]u8 = null,
    /// Changed since the last write.
    dirty: bool = false,
    /// Monotonic ms of the last write.
    saved_ms: i64 = 0,
    /// The posters' token buckets; a full one is dropped.
    buckets: std.ArrayList(Bucket) = .empty,
    /// Do-not-disturb, the same for every screen and kept across a
    /// restart: only critical notifications show as toasts.
    dnd: bool = false,
    /// Wall-clock Unix ms when do-not-disturb ends by itself; null: when
    /// it is turned off.
    dnd_until_ms: ?i64 = null,
    /// `notify.post --wait` calls, answered when their notification closes.
    waiters: std.ArrayList(Waiter) = .empty,
    /// What `notify.on` has read of the event log.
    on: on_mod.State = .{},

    pub fn deinit(self: *State, a: std.mem.Allocator) void {
        if (self.dirty) self.save(a);
        self.on.deinit(a);
        self.waiters.deinit(a);
        if (self.file) |f| a.free(f);
        for (self.list.items) |n| n.destroy(a);
        self.list.deinit(a);
        self.buckets.deinit(a);
    }

    /// Writes the history to its file, best effort: a failed write is
    /// tried again on the next change.
    fn save(self: *State, a: std.mem.Allocator) void {
        const file = self.file orelse return;
        self.saved_ms = monotonicMs();
        const bytes = store.encode(a, self) catch return;
        defer a.free(bytes);
        state_file.write(file, bytes) catch return;
        self.dirty = false;
    }

    /// Do-not-disturb is on at wall-clock `now`.
    pub fn quiet(self: *const State, now: i64) bool {
        return self.dnd and (self.dnd_until_ms == null or now < self.dnd_until_ms.?);
    }

    pub fn find(self: *const State, id: []const u8) ?*Notification {
        for (self.list.items) |n| if (eq(u8, n.id, id)) return n;
        return null;
    }

    fn tagged(self: *const State, namespace: []const u8, tag: []const u8) ?usize {
        for (self.list.items, 0..) |n, i| if (eq(u8, n.tag, tag) and
            eq(u8, n.namespace, namespace)) return i;
        return null;
    }

    fn indexOf(self: *const State, n: *const Notification) ?usize {
        for (self.list.items, 0..) |x, i| if (x == n) return i;
        return null;
    }
};

/// A held `notify.post` with `wait`.
const Waiter = struct {
    ticket: proto.Ticket,
    dispatcher: *proto.Dispatcher,
    n: *const Notification,
};

/// Answers the waiters of `n`, which closed (or goes with `reason`): with
/// the action chosen, if any.
fn settle(st: *State, n: *const Notification, reason: Reason) void {
    var i: usize = 0;
    while (i < st.waiters.items.len) {
        const w = st.waiters.items[i];
        if (w.n != n) {
            i += 1;
            continue;
        }
        _ = st.waiters.swapRemove(i);
        const held = w.dispatcher.get(w.ticket) orelse continue;
        waitResult(held, n, n.closed orelse reason) catch {
            if (w.dispatcher.get(w.ticket)) |still| still.fail(
                "internal",
                "internal error in the server",
                null,
            ) catch {};
        };
    }
}

fn waitResult(c: *proto.Call, n: *const Notification, reason: Reason) !void {
    return c.ok(.{
        .id = n.id,
        .app = n.app,
        .source = Notification.Source{ .pane = n.source_pane, .principal = n.principal_name },
        .count = if (n.count > 1) @as(?u32, n.count) else null,
        .closed = @tagName(reason),
        .action = n.chosen,
    });
}

// ------------------------------------------------------------------- post

/// A post, borrowed. The sender (`principal`, `namespace`) is the caller's
/// identity, never a param.
pub const Post = struct {
    principal: g.Id,
    namespace: []const u8,
    origin: Origin = .verb,
    subject: ?[]const u8 = null,
    summary: []const u8,
    body: []const u8 = "",
    urgency: Urgency = .normal,
    style: ?Style = null,
    ttl_ms: u64 = default_ttl_ms,
    tag: []const u8 = "",
    repeat: Repeat = .replace,
    /// May be forwarded (`notify.forward`).
    forward: bool = true,
    actions: []const Action = &.{},
    /// The screen that posted it: its toast shows there.
    screen: ?*screens_mod.Screen = null,
};

pub const Posted = struct { n: *Notification, existing: bool = false, folded: bool = false };

/// The live pane of `principal`, or of its nearest ancestor that has one
/// (a token an agent in a pane minted is that pane's).
pub fn senderPane(p: *Product, principal: g.Id) ?*Pane {
    var at: g.Id = principal;
    for (0..8) |_| {
        if (at == g.owner) return null;
        for (p.panes.items) |pane| if (!pane.removed and
            pane.archive == null and
            pane.principal == at) return pane;
        at = (p.registry.get(at) orelse return null).parent orelse return null;
    }
    return null;
}

/// The sender's app: its pane's `app` tag, else the basename of what the
/// pane runs, else its namespace. `venomx` is reserved for the namespace
/// of the server's owner.
pub fn appOf(pane: ?*const Pane, namespace: []const u8) []const u8 {
    if (pane) |x| {
        if (x.tags.get("app")) |tag| if (!eq(u8, tag, reserved_app)) return tag;
        if (x.argv0) |argv0| {
            const base = std.fs.path.basename(argv0);
            if (base.len > 0 and !eq(u8, base, reserved_app) and validText(base, 1, 128))
                return base;
        }
    }
    return namespace;
}

/// A new notification owned by `p.a`, from `spec`, with `id`.
fn build(p: *Product, spec: Post, id: []const u8, count: u32) !*Notification {
    const a = p.a;
    const sender = senderPane(p, spec.principal);
    const n = try a.create(Notification);
    errdefer a.destroy(n);
    const owned_id = try a.dupe(u8, id);
    errdefer a.free(owned_id);
    const app = try a.dupe(u8, appOf(sender, spec.namespace));
    errdefer a.free(app);
    const source_pane: ?[]const u8 = if (sender) |x| try a.dupe(u8, x.id) else null;
    errdefer if (source_pane) |x| a.free(x);
    var name_buf: [24]u8 = undefined;
    const principal_name = try a.dupe(u8, g.name(spec.principal, &name_buf));
    errdefer a.free(principal_name);
    const namespace = try a.dupe(u8, spec.namespace);
    errdefer a.free(namespace);
    const subject: ?[]const u8 = if (spec.subject) |x| try a.dupe(u8, x) else null;
    errdefer if (subject) |x| a.free(x);
    const summary = try a.dupe(u8, spec.summary);
    errdefer a.free(summary);
    const body = try a.dupe(u8, spec.body);
    errdefer a.free(body);
    const tag = try a.dupe(u8, spec.tag);
    errdefer a.free(tag);
    const actions = try a.alloc(Action, spec.actions.len);
    var made: usize = 0;
    errdefer {
        for (actions[0..made]) |x| {
            a.free(x.id);
            a.free(x.label);
        }
        a.free(actions);
    }

    for (spec.actions, actions) |x, *out| {
        const id_copy = try a.dupe(u8, x.id);
        errdefer a.free(id_copy);
        out.* = .{ .id = id_copy, .label = try a.dupe(u8, x.label) };
        made += 1;
    }

    n.* = .{
        .id = owned_id,
        .app = app,
        .source_pane = source_pane,
        .principal = spec.principal,
        .principal_name = principal_name,
        .namespace = namespace,
        .origin = spec.origin,
        .subject = subject,
        .summary = summary,
        .body = body,
        .urgency = spec.urgency,
        .style = spec.style orelse defaultStyle(spec.urgency),
        .ttl_ms = spec.ttl_ms,
        .tag = tag,
        .count = count,
        .posted = monotonicMs(),
        .posted_at_ms = wallMs(),
        .actions = actions,
    };

    return n;
}

/// Kept notifications that make way for `n` (which replaces `replacing`,
/// when set): first the oldest of `n`'s app past its quota, then, past the
/// history bound, the oldest of whichever app keeps the most.
fn evictees(
    a: std.mem.Allocator,
    st: *const State,
    config: Config,
    n: *const Notification,
    replacing: ?*const Notification,
) ![]*Notification {
    var kept: std.ArrayList(*Notification) = .empty;
    defer kept.deinit(a);
    for (st.list.items) |x| if (x != replacing) try kept.append(a, x);
    var out: std.ArrayList(*Notification) = .empty;
    errdefer out.deinit(a);
    var mine: usize = 1;
    for (kept.items) |x| mine += @intFromBool(eq(u8, x.app, n.app));
    var i: usize = 0;
    while (mine > config.history_per_app and i < kept.items.len) {
        if (eq(u8, kept.items[i].app, n.app)) {
            try out.append(a, kept.orderedRemove(i));
            mine -= 1;
        } else i += 1;
    }
    while (kept.items.len + 1 > config.history) {
        // The app keeping the most (counting `n`), the oldest on a tie.
        var best: usize = 0;
        var best_count: usize = 0;
        for (kept.items, 0..) |x, j| {
            var c: usize = @intFromBool(eq(u8, x.app, n.app));
            for (kept.items) |y| c += @intFromBool(eq(u8, x.app, y.app));
            if (c > best_count) {
                best = j;
                best_count = c;
            }
        }
        try out.append(a, kept.orderedRemove(best));
    }
    return out.toOwnedSlice(a);
}

/// What `notify.enabled`, `notify.rules` and do-not-disturb make of a post.
const Policy = struct {
    spec: Post,
    toast: bool,
    muted: bool,
    /// Forwarded: null as its urgency says, true whatever it is.
    forward: ?bool,
};

/// Applies every matching rule to `spec` (matched as it arrived), then
/// do-not-disturb: with it on, only a critical one shows as a toast or
/// is forwarded, unless a rule says `forward`. With `notify.enabled` off it
/// is muted and never forwarded.
fn policy(p: *Product, spec: Post) Policy {
    const sender = senderPane(p, spec.principal);
    const about: ?*Pane = if (spec.subject) |x| p.pane(x) else sender;
    const session = if (about) |x| x.session() else null;
    const e = rules_mod.effects(p.notify.rules, .{
        .app = appOf(sender, spec.namespace),
        .origin = spec.origin,
        .session_id = if (session) |x| x.id else "",
        .session_name = if (session) |x| x.name else "",
        .urgency = spec.urgency,
        .summary = spec.summary,
    });
    var out = spec;
    if (e.urgency) |u| out.urgency = u;
    if (e.ttl_ms) |t| out.ttl_ms = t;
    if (e.style) |x| out.style = x;
    const off = !p.notify.enabled;
    const muted = off or (e.mute orelse false);
    const quiet = p.notices.quiet(wallMs()) and
        out.urgency != .critical;
    return .{
        .spec = out,
        .toast = !muted and !quiet and out.urgency != .low,
        .muted = muted,
        .forward = if (off) false else e.forward orelse if (muted or quiet) false else null,
    };
}

/// Posts `given`, or folds it into the kept notification of its tag. The
/// caller validated it. `notify.rules` and do-not-disturb apply first.
/// Publishes `notify.posted` (and `notify.closed` for what it replaces or
/// evicts) and forwards it (`notify.forward`).
pub fn post(p: *Product, given: Post) !Posted {
    const st = &p.notices;
    const a = p.a;
    const pol = policy(p, given);
    const spec = pol.spec;
    const old_index: ?usize = if (spec.tag.len > 0) st.tagged(spec.namespace, spec.tag) else null;
    const old: ?*Notification = if (old_index) |i| st.list.items[i] else null;
    if (old) |o| if (spec.repeat == .keep) return .{ .n = o, .existing = true };
    var id_buf: [24]u8 = undefined;
    const id = if (old) |o| o.id else blk: {
        if (st.next == std.math.maxInt(u64)) return error.Overflow;
        break :blk try std.fmt.bufPrint(&id_buf, "n{d}", .{st.next});
    };

    const count: u32 = if (old) |o| (if (spec.repeat == .count) o.count +| 1 else 1) else 1;
    const n = try build(p, spec, id, count);
    n.toast = pol.toast;
    n.muted = pol.muted;
    var committed = false;
    defer if (!committed) n.destroy(a);
    try st.list.ensureUnusedCapacity(a, 1);
    const gone = try evictees(a, st, p.notify, n, old);
    defer a.free(gone);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    var name_buf: [64]u8 = undefined;
    for (gone) |x| try batch.append(
        try resourceName(&name_buf, x.id),
        "notify.closed",
        .{ .id = x.id, .reason = @tagName(Reason.evicted) },
    );

    if (old) |o| if (o.closed == null and
        spec.repeat == .replace) try batch.append(
        try resourceName(&name_buf, o.id),
        "notify.closed",
        .{ .id = o.id, .reason = @tagName(Reason.replaced) },
    );

    const one = screens_mod.oneScreen(p, given.screen);
    const fwd = forwarding(p, n, if (!spec.forward) false else pol.forward, one);
    if (n.toast) if (one) |x| {
        n.toast_screen = try a.dupe(u8, x.id);
    };

    var wire = n.json();
    if (fwd.screen) |x| wire.forward = .{ .screen = x, .via = @tagName(p.notify.forward.via) };
    try batch.append(try resourceName(&name_buf, n.id), "notify.posted", wire);
    try batch.reserve();
    for (gone) |x| {
        _ = st.list.orderedRemove(st.indexOf(x).?);
        settle(st, x, .evicted);
        x.destroy(a);
    }

    if (old) |o| {
        _ = st.list.orderedRemove(st.indexOf(o).?);
        settle(st, o, .replaced);
        o.destroy(a);
    } else st.next += 1;

    st.list.appendAssumeCapacity(n);
    batch.commit();
    committed = true;
    st.dirty = true;
    if (!fwd.exec) return .{ .n = n };
    const session = if (n.subject) |x|
        (if (p.pane(x)) |pn| pn.sessionId() orelse "" else "")
    else
        "";

    @import("exec.zig").run(
        p,
        p.notify.forward,
        .{
            .app = n.app,
            .summary = n.summary,
            .body = n.body,
            .urgency = n.urgency,
            .session = session,
            .pane = n.subject orelse "",
        },
    );

    return .{ .n = n };
}

/// A post the server makes of an event (`notify.on`, a denial notice), as
/// the owner: past the server's limit it folds into one "venomx sent <n>
/// more" notification, so a burst of events cannot flood the history.
pub fn postFromEvent(p: *Product, spec: Post) !Posted {
    if (!try take(&p.notices, p.a, p.notify.limits, spec.principal, .daemon, monotonicMs()))
        return fold(p, spec.principal, spec.namespace);
    return post(p, spec);
}

/// A screen attaches: open toasts posted while no screen was connected
/// (no `toast_screen`) become its own, so later screens don't show them too.
pub fn claimToasts(p: *Product, screen: []const u8) void {
    for (p.notices.list.items) |n| {
        if (n.closed != null or !n.toast or n.toast_screen != null) continue;
        n.toast_screen = p.a.dupe(u8, screen) catch return;
    }
}

/// Where a post goes beyond venomx: the screen that writes it to its host
/// (borrowed from the screen), and whether `forward.exec` runs.
const Forwarding = struct { screen: ?[]const u8 = null, exec: bool = false };

/// `notify.forward` for `n`. `rule` is the policy's say (null: as its
/// urgency says). With screens attached it goes to `one` (`screens_mod.oneScreen`),
/// and only when no screen whose host terminal has focus shows its pane
/// (`unseen`). `exec` runs when no screen is attached, or with `always`.
fn forwarding(
    p: *Product,
    n: *const Notification,
    rule: ?bool,
    one: ?*const screens_mod.Screen,
) Forwarding {
    const f = p.notify.forward;
    const wanted = rule orelse (@backingInt(n.urgency) >= @backingInt(f.min_urgency));
    if (!wanted or f.when == .never) return .{};
    const screen = one orelse return .{ .exec = f.when != .never };
    return switch (f.when) {
        .never, .detached => .{},
        .unseen => if (looking(p, n.openPane())) .{} else .{ .screen = screen.id },
        .always => .{ .screen = screen.id, .exec = true },
    };
}

/// Some screen whose host terminal has focus shows `pane` (any screen
/// with focus, for a notification about no pane).
pub fn looking(p: *Product, pane: ?[]const u8) bool {
    const wid: ?[]const u8 = if (pane) |id|
        (if (p.pane(id)) |x| x.workspaceId() else null)
    else
        null;
    for (p.screens.all.items) |x| {
        if (x.conn == null or !x.host_focused) continue;
        if (pane == null) return true;
        if (wid) |w| if (eq(u8, x.workspace, w)) return true;
        if (pane) |id| if (eq(u8, x.focus, id)) return true;
    }
    return false;
}

/// Folds a post over its poster's limit into the poster's one open
/// "<app> sent <n> more" notification: low urgency, kept until closed, about
/// the poster's pane, posted by the server (its poster cannot withdraw it).
fn fold(p: *Product, principal: g.Id, namespace: []const u8) !Posted {
    var name_buf: [24]u8 = undefined;
    var tag_buf: [64]u8 = undefined;
    const tag = try std.fmt.bufPrint(
        &tag_buf,
        "venomx.overflow:{s}",
        .{g.name(principal, &name_buf)},
    );

    const old: ?*Notification = if (p.notices.tagged(namespace, tag)) |i|
        p.notices.list.items[i]
    else
        null;

    const open_old = if (old) |o| o.closed == null else false;
    const count: u32 = if (open_old) old.?.count +| 1 else 1;
    const sender = senderPane(p, principal);
    const app = appOf(sender, namespace);
    var summary_buf: [max_summary]u8 = undefined;
    const summary = if (app.len <= 96)
        try std.fmt.bufPrint(&summary_buf, "{s} sent {d} more", .{ app, count })
    else
        try std.fmt.bufPrint(&summary_buf, "sent {d} more", .{count});

    var posted = try post(p, .{
        .principal = principal,
        .namespace = namespace,
        .origin = .server,
        .subject = if (sender) |x| x.id else null,
        .summary = summary,
        .urgency = .low,
        .ttl_ms = 0,
        .tag = tag,
        .repeat = if (open_old) .count else .replace,
        .forward = false,
    });

    posted.folded = true;
    return posted;
}

fn resourceName(buf: []u8, id: []const u8) ![]const u8 {
    return std.fmt.bufPrint(buf, "notification:{s}", .{id});
}

/// Closes `n` for everyone with `reason` and publishes `notify.closed`.
/// A closed one stays in the history. Closing a closed one does nothing.
pub fn close(p: *Product, n: *Notification, reason: Reason) !void {
    if (n.closed != null) return;
    var name_buf: [64]u8 = undefined;
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try resourceName(&name_buf, n.id),
        "notify.closed",
        .{ .id = n.id, .reason = @tagName(reason) },
    );
    try batch.reserve();
    n.closed = reason;
    p.notices.dirty = true;
    batch.commit();
    settle(&p.notices, n, reason);
}

/// Marks `n` read for everyone and publishes `notify.read`.
pub fn markRead(p: *Product, n: *Notification) !void {
    if (n.read) return;
    var name_buf: [64]u8 = undefined;
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(try resourceName(&name_buf, n.id), "notify.read", .{ .id = n.id });
    try batch.reserve();
    n.read = true;
    p.notices.dirty = true;
    batch.commit();
}

/// One reactor turn: open notifications past their TTL close as expired,
/// and a changed history is written, at most every `min_interval_ms`.
pub fn tick(p: *Product) void {
    const st = &p.notices;
    const now = monotonicMs();
    for (st.list.items) |n| if (n.closed == null and n.expired(now)) close(p, n, .expired) catch {};
    if (st.dnd and
        st.dnd_until_ms != null and
        !st.quiet(wallMs()))
        setDnd(p, false, null) catch {};
    var w: usize = 0;
    while (w < st.waiters.items.len) {
        const x = st.waiters.items[w];
        if (x.dispatcher.get(x.ticket) == null) _ = st.waiters.swapRemove(w) else w += 1;
    }
    var i: usize = 0;
    while (i < st.buckets.items.len) {
        const b = &st.buckets.items[i];
        refill(b, p.notify.limits, now);
        if (b.units >= @as(u64, p.notify.limits.burst) * per_token)
            _ = st.buckets.swapRemove(i)
        else
            i += 1;
    }
    if (st.dirty and now - st.saved_ms >= store.min_interval_ms) st.save(p.a);
}

/// Keeps the history in `<dir>/notify/<key>.json` from now on (`dir` is the
/// state directory), and loads what an earlier server on the same socket
/// kept there. No `dir`: the history stays in memory.
pub fn open(p: *Product, dir: ?[]const u8, key: []const u8) !void {
    const st = &p.notices;
    const file = try store.path(p.a, dir orelse return, key);
    if (st.file) |f| p.a.free(f);
    st.file = file;
    const bytes = try state_file.read(p.a, file, store.max_bytes) orelse return;
    defer p.a.free(bytes);
    try store.decode(
        p.a,
        st,
        bytes,
        p.notify.history,
        monotonicMs(),
        wallMs(),
    );
}

// ---------------------------------------------------------------- in-band

/// Posts the OSC 9 and OSC 777 notifications `pane`'s program wrote since
/// the last turn (`notify.inband`).
pub fn observeInband(p: *Product, pane: *Pane) !void {
    const queued = &pane.pane.inband;
    if (queued.items.len == 0) return;
    defer pane.pane.clearInband();
    if (!p.notify.inband) return;
    for (queued.items) |x| {
        var summary_buf: [max_summary]u8 = undefined;
        var body_buf: [stream_inband_max]u8 = undefined;
        // OSC 9 carries only a body: its first line is the summary, and
        // the whole text the body when it says more.
        const summary = cleanText(&summary_buf, if (x.title.len > 0) x.title else x.body, false);
        if (summary.len == 0) continue;
        var body = cleanText(&body_buf, x.body, true);
        if (x.title.len == 0 and eq(u8, body, summary)) body = "";
        try fromPane(p, pane, .osc, summary, body);
    }
}

/// A BEL from `pane`'s program with `notify.bell = notify`.
pub fn bellRang(p: *Product, pane: *Pane) !void {
    var body_buf: [max_summary]u8 = undefined;
    try fromPane(p, pane, .bell, "bell", cleanText(&body_buf, pane.title, false));
}

/// A notification from `pane`'s program about itself, at normal urgency:
/// none while the pane is seen, and past the pane's in-band limit it folds.
fn fromPane(p: *Product, pane: *Pane, origin: Origin, summary: []const u8, body: []const u8) !void {
    if (screens_mod.paneFocused(p, pane.id)) return;
    const namespace = p.registry.namespaceOf(pane.principal);
    if (!try take(
        &p.notices,
        p.a,
        p.notify.limits,
        pane.principal,
        .inband,
        monotonicMs(),
    )) {
        _ = try fold(p, pane.principal, namespace);
        return;
    }
    _ = try post(
        p,
        .{
            .principal = pane.principal,
            .namespace = namespace,
            .origin = origin,
            .subject = pane.id,
            .summary = summary,
            .body = body,
        },
    );
}

const stream_inband_max = @import("../stream/root.zig").stream.inband_max;

/// `text` as valid UTF-8 that fits `buf`: control characters become spaces
/// (with `lines`, line breaks and tabs stay), invalid bytes are dropped,
/// and without `lines` it ends at the first line break. Trimmed.
pub fn cleanText(buf: []u8, text: []const u8, lines: bool) []const u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const len = std.unicode.utf8ByteSequenceLength(text[i]) catch {
            i += 1;
            continue;
        };
        if (i + len > text.len) break;
        const seq = text[i..][0..len];
        i += len;
        const cp = std.unicode.utf8Decode(seq) catch continue;
        if (cp == '\r') continue;
        if (cp == '\n' and !lines) break;
        const keep = (lines and (cp == '\n' or cp == '\t')) or
            !(cp < 0x20 or (cp >= 0x7f and cp <= 0x9f));
        const out: []const u8 = if (keep) seq else " ";
        if (n + out.len > buf.len) break;
        @memcpy(buf[n..][0..out.len], out);
        n += out.len;
    }
    return std.mem.trim(u8, buf[0..n], " \t\n");
}

// ------------------------------------------------------------------ verbs

pub fn call(p: *Product, c: *proto.Call) !void {
    const verb = c.verb.name;
    if (eq(u8, verb, "notify.post")) return notifyPost(p, c);
    if (eq(u8, verb, "notify.list")) return notifyList(p, c);
    if (eq(u8, verb, "notify.dismiss")) return notifyDismiss(p, c);
    if (eq(u8, verb, "notify.close")) return notifyClose(p, c);
    if (eq(u8, verb, "notify.read")) return notifyRead(p, c);
    if (eq(u8, verb, "notify.dnd")) return notifyDnd(p, c);
    if (eq(u8, verb, "notify.invoke")) return notifyInvoke(p, c);
    unreachable;
}

fn invalid(c: *proto.Call, param: []const u8, message: []const u8) !void {
    return c.fail("invalid_params.notification", message, .{ .param = param });
}

/// One line without control characters.
fn validSummary(text: []const u8) bool {
    return validText(text, 1, max_summary);
}

/// Lines of text: line breaks and tabs are the only control characters.
fn validBody(text: []const u8) bool {
    if (text.len > max_body) return false;
    const view = std.unicode.Utf8View.init(text) catch return false;
    var it = view.iterator();
    while (it.nextCodepoint()) |cp| if ((cp < 0x20 and cp != '\n' and cp != '\t') or
        (cp >= 0x7f and cp <= 0x9f)) return false;
    return true;
}

/// A caller with write on `server:root` posts freely. Without it, the
/// program in a pane (or a token minted under it) posts as an app: about
/// panes it may write (its own by default), at most `normal`, and its tags
/// under its principal's name. Either way, past its limit a post folds.
fn notifyPost(p: *Product, c: *proto.Call) !void {
    const principal = c.conn.identity.principal;
    const server: g.Resource = .{ .kind = "server", .id = "root" };
    const app_pane: ?*Pane = if (p.registry.allows(c.conn.identity, .write, server, g.nowSeconds()))
        null
    else
        senderPane(p, principal);

    if (!try p.admit(c, .write, if (app_pane) |x| .{ .kind = "pane", .id = x.id } else server))
        return;
    const summary = c.str("summary").?;
    if (!validSummary(summary))
        return invalid(c, "summary", "summary is not one line of 1-128 bytes");
    const body = c.str("body") orelse "";
    if (!validBody(body))
        return invalid(c, "body", "body is over 1024 bytes or has control characters");
    const given_tag = c.str("tag") orelse "";
    // An app's tag is its own: stored under its principal's name.
    var name_buf: [24]u8 = undefined;
    var tag_buf: [max_tag]u8 = undefined;
    const tag = if (app_pane != null and given_tag.len > 0)
        std.fmt.bufPrint(
            &tag_buf,
            "{s}.{s}",
            .{ g.name(principal, &name_buf), given_tag },
        ) catch return invalid(c, "tag", "tag is over 128 bytes with the poster's name")
    else
        given_tag;

    if (tag.len > max_tag or (tag.len > 0 and !validText(tag, 1, max_tag)))
        return invalid(c, "tag", "tag is over 128 bytes or has control characters");
    const subject = c.str("subject") orelse if (app_pane) |x| x.id else null;
    if (subject) |id| {
        if (!try c.authorize(
            if (app_pane != null) .write else .read,
            .{ .kind = "pane", .id = id },
        )) return;
        if (p.pane(id) == null) return c.fail("not_found.pane", "no such pane", struct {}{});
    }

    var urgency = std.meta.stringToEnum(Urgency, c.str("urgency").?).?;
    if (app_pane != null and urgency == .critical) urgency = .normal;
    const style: ?Style = if (c.str("style")) |s|
        std.meta.stringToEnum(Style, s).?
    else
        null;

    var actions_buf: [max_actions]Action = undefined;
    var n_actions: usize = 0;
    if (json.get(c.params, "action")) |v| for (v.array.items) |item| {
        if (n_actions == max_actions) return invalid(c, "action", "at most 4 actions");
        const x = parseAction(item.string) orelse return invalid(
            c,
            "action",
            "an action is not id=label: an id of 1-32 bytes of [A-Za-z0-9_.-] other than open, " ++
                "and a label of 1-32 bytes on one line",
        );
        for (actions_buf[0..n_actions]) |y| if (eq(u8, x.id, y.id)) return invalid(
            c,
            "action",
            "two actions have the same id",
        );
        actions_buf[n_actions] = x;
        n_actions += 1;
    };

    const wait = c.flag("wait");
    const posted = if (principal != g.owner and
        !try take(&p.notices, p.a, p.notify.limits, principal, .verb, monotonicMs()))
        try fold(p, principal, c.namespace())
    else
        try post(p, .{
            .principal = principal,
            .namespace = c.namespace(),
            .subject = subject,
            .summary = summary,
            .body = body,
            .urgency = urgency,
            .style = style,
            .ttl_ms = @intCast(c.int("ttl_ms").?),
            .tag = tag,
            .repeat = std.meta.stringToEnum(Repeat, c.str("repeat").?).?,
            .actions = actions_buf[0..n_actions],
            .screen = p.screens.of(c.conn),
        });

    const n = posted.n;
    // A fold carries none of the post's actions: nothing to wait for.
    if (wait and !posted.folded) {
        if (n.closed) |r| return waitResult(c, n, r);
        return p.notices.waiters.append(
            p.a,
            .{ .ticket = c.ticket, .dispatcher = c.dispatcher, .n = n },
        );
    }

    return c.ok(.{
        .id = n.id,
        .app = n.app,
        .source = Notification.Source{ .pane = n.source_pane, .principal = n.principal_name },
        .existing = if (posted.existing) @as(?bool, true) else null,
        .count = if (n.count > 1) @as(?u32, n.count) else null,
        .folded = if (posted.folded) @as(?bool, true) else null,
    });
}

fn notifyList(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    const history = c.flag("history");
    var out: std.ArrayList(Value) = .empty;
    for (p.notices.list.items) |n| {
        if (!history and n.closed != null) continue;
        if (!p.registry.allows(c.conn.identity, .read, n.resource(), g.nowSeconds())) continue;
        const v = n.json();
        try out.append(
            a,
            try Product.jsonValue(
                a,
                .{
                    .id = v.id,
                    .app = v.app,
                    .source = v.source,
                    .origin = v.origin,
                    .subject = v.subject,
                    .summary = v.summary,
                    .body = v.body,
                    .urgency = v.urgency,
                    .style = v.style,
                    .ttl_ms = v.ttl_ms,
                    .namespace = v.namespace,
                    .tag = v.tag,
                    .count = v.count,
                    .toast = v.toast,
                    .muted = v.muted,
                    .posted_at_ms = v.posted_at_ms,
                    .actions = v.actions,
                    .read = n.read,
                    .closed = if (n.closed) |r| @tagName(r) else null,
                },
            ),
        );
    }

    return c.ok(.{ .notifications = out.items });
}

fn lookup(p: *Product, c: *proto.Call) !?*Notification {
    const id = c.str("id").?;
    const n = p.notices.find(id) orelse {
        try c.fail("not_found.notification", "no such notification", .{ .id = id });
        return null;
    };
    if (!try c.authorize(.read, n.resource())) return null;
    return n;
}

/// The human dismisses it, for every screen.
fn notifyDismiss(p: *Product, c: *proto.Call) !void {
    if (!try p.admit(c, .write, manage)) return;
    const n = try lookup(p, c) orelse return;
    try close(p, n, .dismissed);
    return c.ok(.{ .id = n.id, .closed = @tagName(n.closed.?) });
}

/// Its poster withdraws it: only the principal that posted it, which needs
/// no other right.
fn notifyClose(p: *Product, c: *proto.Call) !void {
    const n = try lookup(p, c) orelse return;
    if (n.principal != c.conn.identity.principal or n.origin == .server) {
        var principal_buf: [24]u8 = undefined;
        return c.fail(
            "denied.write",
            "only its poster withdraws a notification",
            .{
                .right = "write",
                .resource = try Product.resourceName(c.arena(), "notification", n.id),
                .principal = g.name(c.conn.identity.principal, &principal_buf),
            },
        );
    }
    try close(p, n, .withdrawn);
    return c.ok(.{ .id = n.id, .closed = @tagName(n.closed.?) });
}

fn notifyRead(p: *Product, c: *proto.Call) !void {
    if (!try p.admit(c, .write, manage)) return;
    const n = try lookup(p, c) orelse return;
    try markRead(p, n);
    return c.ok(.{ .id = n.id, .read = true });
}

/// The human acts on a notification (`notify.invoke`): `open` focuses the
/// pane it is about on the caller's screen (a screen ticket's screen, or
/// every screen viewing `from_pane`, as `screen.focus` does; a pane on a
/// workspace pinned to a screen moves that screen instead); a declared
/// action does nothing but tell the poster. Either way readers of the
/// notification get `notify.action_invoked` and it closes with reason
/// `action`. Needs write on `notify:root`.
fn notifyInvoke(p: *Product, c: *proto.Call) !void {
    if (!try p.admit(c, .write, manage)) return;
    const n = try lookup(p, c) orelse return;
    const given = c.str("action").?;
    if (n.closed) |r| return c.fail(
        "conflict.notification_closed",
        "the notification is closed",
        .{ .id = n.id, .closed = @tagName(r) },
    );

    const action: []const u8 = if (eq(u8, given, open_action))
        open_action
    else for (n.actions) |x| {
        if (eq(u8, x.id, given)) break x.id;
    } else return invalid(c, "action", "the notification declares no such action");

    const from = c.str("from_pane");
    const token = c.str("ticket");
    if (from != null and token != null)
        return invalid(c, "from_pane", "give at most one of ticket or from_pane");
    // The screens `open` moves: the ticket's, those viewing from_pane, else
    // the caller's own.
    var screens: std.ArrayList(*screens_mod.Screen) = .empty;

    var spent: ?[32]u8 = null;
    if (token) |t| {
        const x = (try screens_mod.liveTicket(p, c, t, .screen)) orelse return;
        if (x.screen.conn == null)
            return c.fail(
                "not_found.screen",
                "the ticket's screen has detached",
                .{ .screen = x.screen.id },
            );
        try screens.append(c.arena(), x.screen);
        spent = x.token;
    } else if (from) |src_id| {
        if (!try p.admit(c, .write, .{ .kind = "pane", .id = src_id })) return;
        const src = p.pane(src_id) orelse return c.fail(
            "not_found.pane",
            "no such pane",
            struct {}{},
        );
        try screens_mod.viewersOf(p, c.arena(), src, &screens);
        for (screens.items) |x| if (!try p.admit(
            c,
            .write,
            .{ .kind = "screen", .id = x.id },
        )) return;
    } else if (p.screens.of(c.conn)) |x| try screens.append(c.arena(), x);

    const screen: ?*screens_mod.Screen = if (screens.items.len > 0) screens.items[0] else null;
    // `open` moves those screens to the pane, when they can show it.
    var target: ?*Pane = null;
    if (action.ptr == open_action.ptr) {
        const id = n.openPane() orelse return invalid(
            c,
            "action",
            "open needs a notification about a pane",
        );
        if (!try c.authorize(.read, .{ .kind = "pane", .id = id })) return;
        const x = p.pane(id) orelse return c.fail("not_found.pane", "no such pane", struct {}{});
        if (screen != null and x.layer != .stash and x.layer != .popup and x.layer != .drawer)
            target = x;
    }

    // A pane on a workspace pinned to a screen of its session (`screens.pins`)
    // moves that screen alone, as `screen.focus` does.
    const moved = if (target) |x|
        try screens_mod.pinnedMove(p, c.arena(), screens.items, x)
    else
        screens.items;

    for (moved) |x| if (std.mem.indexOfScalar(*screens_mod.Screen, screens.items, x) == null)
        if (!try p.admit(c, .write, .{ .kind = "screen", .id = x.id })) return;
    var name_buf: [64]u8 = undefined;
    const res = try resourceName(&name_buf, n.id);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    const screen_id: ?[]const u8 = if (screen) |x| x.id else null;
    try batch.append(
        res,
        "notify.action_invoked",
        .{ .id = n.id, .action = action, .screen = screen_id },
    );

    try batch.append(res, "notify.closed", .{ .id = n.id, .reason = @tagName(Reason.action) });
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
    n.closed = .action;
    n.chosen = action;
    p.notices.dirty = true;
    try c.ok(.{ .id = n.id, .action = action, .screen = screen_id });
    batch.commit();
    if (spent) |t| screens_mod.consume(p, t);
    settle(&p.notices, n, .action);
}

/// The longest `for`: 30 days.
const max_dnd_ms: i64 = 30 * 86_400_000;

/// `30m`, `90s`, `2h`, `1d` in ms; null when malformed, zero or over 30
/// days.
pub fn parseDuration(text: []const u8) ?i64 {
    if (text.len < 2) return null;
    const unit: i64 = switch (text[text.len - 1]) {
        's' => 1000,
        'm' => 60_000,
        'h' => 3_600_000,
        'd' => 86_400_000,
        else => return null,
    };
    const n = std.fmt.parseInt(u32, text[0 .. text.len - 1], 10) catch return null;
    const ms = @as(i64, n) * unit;
    return if (ms == 0 or ms > max_dnd_ms) null else ms;
}

/// Sets do-not-disturb and publishes `notify.dnd_changed`.
fn setDnd(p: *Product, on: bool, until: ?i64) !void {
    const st = &p.notices;
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append("server:root", "notify.dnd_changed", .{ .dnd = on, .until_ms = until });
    try batch.reserve();
    st.dnd = on;
    st.dnd_until_ms = until;
    st.dirty = true;
    batch.commit();
}

/// Do-not-disturb for every screen: reports it, or with `set` turns it on,
/// off or over (`for` ends it by itself), which needs write on
/// `notify:root`.
fn notifyDnd(p: *Product, c: *proto.Call) !void {
    const server: g.Resource = .{ .kind = "server", .id = "root" };
    const st = &p.notices;
    const now = wallMs();
    const set = c.str("set");
    const for_text = c.str("for");
    if (set) |x| {
        if (!try p.admit(c, .write, manage)) return;
        const on = if (eq(u8, x, "toggle")) !st.quiet(now) else eq(u8, x, "on");
        const until: ?i64 = if (for_text) |t| blk: {
            if (!on) return invalid(c, "for", "for applies only when do-not-disturb turns on");
            break :blk now +
                (parseDuration(t) orelse return invalid(
                    c,
                    "for",
                    "for is not a duration such as 90s, 30m, 2h or 1d, of at most 30 days",
                ));
        } else null;
        if (st.dnd != on or st.dnd_until_ms != until) try setDnd(p, on, until);
    } else {
        if (!try p.admit(c, .read, server)) return;
        if (for_text != null) return invalid(c, "for", "for needs set");
    }
    const on = st.quiet(now);
    return c.ok(.{ .dnd = on, .until_ms = if (on) st.dnd_until_ms else null });
}

// --------------------------------------------------------------- snapshot

/// Open notifications, each with the TTL it has left.
pub fn appendSnapshot(
    p: *Product,
    a: std.mem.Allocator,
    out: *std.ArrayList(proto.events.Entity),
) !void {
    const now = monotonicMs();
    for (p.notices.list.items) |n| {
        if (n.closed != null) continue;
        var v = n.json();
        if (n.ttl_ms > 0) {
            const left = n.posted + @as(i64, @intCast(n.ttl_ms)) - now;
            if (left <= 0) continue;
            // A late subscriber shows it only for the time that is left.
            v.ttl_ms = @intCast(left);
        }
        try out.append(
            a,
            .{
                .resource = try Product.resourceName(a, "notification", n.id),
                .entity_type = "notification",
                .content = try omitNull(a, v),
                .event_types = &.{ "notify.posted", "notify.read", "notify.closed" },
            },
        );
    }
}

test "a do-not-disturb duration is a number and a unit" {
    try std.testing.expectEqual(@as(?i64, 1_800_000), parseDuration("30m"));
    try std.testing.expectEqual(@as(?i64, 90_000), parseDuration("90s"));
    try std.testing.expectEqual(@as(?i64, 86_400_000), parseDuration("1d"));
    for ([_][]const u8{
        "",
        "m",
        "0m",
        "30",
        "-1h",
        "31d",
        "1.5h",
    }) |bad| try std.testing.expectEqual(@as(?i64, null), parseDuration(bad));
}

test "urgency sets the default style; styles are theme roles" {
    try std.testing.expectEqual(Style.accent, defaultStyle(.normal));
    try std.testing.expectEqual(Style.@"error", defaultStyle(.critical));
    try std.testing.expectEqualStrings("warn", notification.role(.warn));
    try std.testing.expectEqualStrings("danger", notification.role(.@"error"));
}

test "in-band text: one clean line for a summary, lines for a body" {
    var buf: [8]u8 = undefined;
    try std.testing.expectEqualStrings("a b", cleanText(&buf, " a\x1bb\nsecond", false));
    try std.testing.expectEqualStrings("a\nb\tc", cleanText(&buf, "a\r\nb\tc\xff", true));
    // Cut at a character boundary, never inside one.
    try std.testing.expectEqualStrings("abcdefg", cleanText(&buf, "abcdefg\u{00e9}", false));
    try std.testing.expectEqualStrings("", cleanText(&buf, "\x07\x1b", false));
}

test "a body keeps line breaks and nothing else" {
    try std.testing.expect(validBody("one\ntwo\tthree"));
    try std.testing.expect(!validBody("a\x1bb"));
    try std.testing.expect(!validBody(&@as([max_body + 1]u8, @splat('x'))));
    try std.testing.expect(!validSummary("one\ntwo"));
}
