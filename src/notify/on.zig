//! Notifications from events, and the server's own notices.
//!
//! `notify.on` turns events into notifications: each entry selects an
//! event type, holds conditions on its fields (`server/event_rules.zig`) and
//! templates for the summary and body. `unseen` posts only when no screen
//! whose host terminal has focus shows the event's pane; `while_matched`
//! closes the notification when a later event of the same type on the same
//! resource no longer matches (attention that clears). They are posted by
//! the server's owner with origin `rule`, so `notify.rules` applies to
//! them as to any post.
//!
//! The server also posts its own notices, origin `server`: what a restore
//! brought back, and a write a principal was denied on another pane. They
//! are posted whether or not a screen is attached, so the history keeps
//! them. Posts from events (rules and denials) share one rate limit
//! (`notify.postFromEvent`); a restore posts once per session.
//!
//! Each reactor turn reads the event log entries appended since the last
//! turn. Decisions are collected first and applied after the scan, because
//! posting appends to the log being read.

const std = @import("std");
const proto = @import("proto");
const g = proto.grants;
const er = @import("../server/root.zig").event_rules;
const notify = @import("notify.zig");
const pane_name = @import("../core/root.zig").pane_name;
const validText = @import("../server/root.zig").tags.validText;
const product_mod = @import("../server/root.zig").product;
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Session = product_mod.Session;
const template = @import("term_chrome").status.template;
const restore_notice = @import("restore_notice.zig");
const denied_notice = @import("denied_notice.zig");
const Value = std.json.Value;
const eq = std.mem.eql;

pub const max_entries = 64;
pub const max_conditions = 8;
/// Notifications kept open by `while_matched` entries, at most.
const max_tracked = 256;

/// One `notify.on` entry.
pub const On = struct {
    /// The event type, or a selector such as `pane.*`.
    event: []const u8 = "",
    /// Conditions on the event's top-level fields; every one must hold.
    where: []const er.Match = &.{},
    /// Only when no screen with host focus shows the event's pane.
    unseen: bool = false,
    /// Closed when a later event of the same type on the same resource no
    /// longer matches.
    while_matched: bool = false,
    /// Templates with `event.*`, `pane.id`, `pane.title`, `session.name`.
    summary: []const u8 = "",
    body: []const u8 = "",
    urgency: notify.Urgency = .normal,
    style: ?@import("../core/root.zig").notification.Style = null,
    /// Null: the default; 0 keeps it until it is closed.
    ttl_ms: ?u32 = null,
    /// A template: a later post with the same tag replaces this one.
    tag: []const u8 = "",
};

/// The defaults, each only when the pane is unseen: a command that ran
/// 30 s or longer, a shorter one that failed (both with shell integration),
/// a pane's program that exited non-zero, and attention at warn or above,
/// closed when it clears. Exit code 130 (interrupted by ctrl+c) is not a
/// failure.
pub const defaults = [_]On{
    .{
        .event = "command.finished",
        .where = &.{.{ .key = "duration_ms", .op = .ge, .value = "30000" }},
        .unseen = true,
        .summary = "{event.cmdline|a command} finished",
        .body = "{pane.title}[ · exit {event.exit_code}]",
    },
    .{
        .event = "command.finished",
        .where = &.{
            .{ .key = "exit_code", .op = .ge, .value = "1" },
            .{ .key = "exit_code", .op = .ne, .value = "130" },
            .{ .key = "duration_ms", .op = .lt, .value = "30000" },
        },
        .unseen = true,
        .summary = "{event.cmdline|a command} failed",
        .body = "{pane.title} · exit {event.exit_code}",
    },
    .{
        .event = "pane.exited",
        .where = &.{
            .{ .key = "exit_code", .op = .ge, .value = "1" },
            .{ .key = "exit_code", .op = .ne, .value = "130" },
        },
        .unseen = true,
        .summary = "{pane.title} exited with {event.exit_code}",
    },
    .{
        .event = "pane.attention_changed",
        .where = &.{
            .{ .key = "level", .op = .ne, .value = "none" },
            .{ .key = "level", .op = .ne, .value = "info" },
        },
        .unseen = true,
        .while_matched = true,
        .summary = "{pane.title} needs you",
        .body = "{event.reason}",
        .ttl_ms = 0,
        .tag = "attention.{event.pane}",
    },
};

threadlocal var validation_key: [64]u8 = undefined;

/// The key of the first invalid entry field (`notify.on.1.summary`), or null.
pub fn failure(entries: []const On) ?[]const u8 {
    if (entries.len > max_entries) return "notify.on";
    for (entries, 0..) |x, i| if (fieldFailure(x)) |field|
        return std.fmt.bufPrint(
            &validation_key,
            "notify.on.{d}.{s}",
            .{ i, field },
        ) catch "notify.on";
    return null;
}

fn fieldFailure(x: On) ?[]const u8 {
    if (!proto.events.validSelector(x.event)) return "event";
    if (x.where.len > max_conditions) return "where";
    for (x.where) |m| if (!er.validKey(m.key) or !validText(m.value, 0, 256)) return "where";
    if (x.summary.len == 0 or !validTemplate(x.summary)) return "summary";
    if (!validTemplate(x.body)) return "body";
    if (!validTemplate(x.tag)) return "tag";
    if (x.ttl_ms) |t| if (t > @import("rules.zig").max_ttl_ms) return "ttl_ms";
    return null;
}

fn validTemplate(text: []const u8) bool {
    if (text.len > 1024) return false;
    var buf: [32 * 1024]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    return (template.check(fba.allocator(), text, .rule) catch return false) == null;
}

/// What the rules have read of the log, and the notifications that
/// `while_matched` entries keep open.
pub const State = struct {
    seen: u64 = 0,
    generation: u64 = 0,
    started: bool = false,
    /// The entries the tracked notifications came from; a reload starts over.
    entries: ?[*]const On = null,
    tracked: std.ArrayList(Tracked) = .empty,
    const Tracked = struct { entry: usize, resource: []u8, id: []u8 };

    pub fn deinit(self: *State, a: std.mem.Allocator) void {
        self.clear(a);
        self.tracked.deinit(a);
    }

    fn clear(self: *State, a: std.mem.Allocator) void {
        for (self.tracked.items) |t| free(a, t);
        self.tracked.clearRetainingCapacity();
    }

    fn free(a: std.mem.Allocator, t: Tracked) void {
        a.free(t.resource);
        a.free(t.id);
    }

    fn find(self: *const State, entry: usize, resource: []const u8) ?usize {
        for (self.tracked.items, 0..) |t, i| if (t.entry == entry and
            eq(u8, t.resource, resource)) return i;
        return null;
    }

    fn track(
        self: *State,
        a: std.mem.Allocator,
        entry: usize,
        resource: []const u8,
        id: []const u8,
    ) !void {
        if (self.find(entry, resource)) |i| free(a, self.tracked.orderedRemove(i));
        if (self.tracked.items.len >= max_tracked) free(a, self.tracked.orderedRemove(0));
        try self.tracked.ensureUnusedCapacity(a, 1);
        const r = try a.dupe(u8, resource);
        errdefer a.free(r);
        self.tracked.appendAssumeCapacity(
            .{ .entry = entry, .resource = r, .id = try a.dupe(u8, id) },
        );
    }
};

const Decision = union(enum) {
    post: struct { entry: ?usize, resource: []const u8, spec: notify.Post },
    close: struct { entry: usize, resource: []const u8 },
};

/// One reactor turn: read new events, decide, then post and close.
pub fn tick(p: *Product) !void {
    const st = &p.notices.on;
    const log = p.events;
    const entries = p.notify.on;
    if (st.entries != entries.ptr) {
        st.clear(p.a);
        st.entries = entries.ptr;
    }

    // Events from before the server started reading are not replayed.
    if (!st.started) {
        st.started = true;
        st.seen = log.high;
        st.generation = log.generation;
        return;
    }

    var arena = std.heap.ArenaAllocator.init(p.a);
    defer arena.deinit();
    const sa = arena.allocator();
    var todo: std.ArrayList(Decision) = .empty;
    const from = if (st.generation != log.generation) 0 else st.seen;
    for (log.entries.items[log.head..]) |e| {
        if (e.seq <= from) continue;
        // Notifications never feed the rules.
        if (std.mem.startsWith(u8, e.type, "notify.")) continue;
        const denied = eq(u8, e.type, "principal.denied");
        var interested = denied;
        for (entries) |x| interested = interested or proto.events.matchesType(x.event, e.type);
        if (!interested) continue;
        const value = std.json.parseFromSliceLeaky(
            Value,
            sa,
            e.bytes,
            .{ .allocate = .alloc_always },
        ) catch continue;
        if (value != .object) continue;
        const data: ?std.json.ObjectMap = if (value.object.get("data")) |d|
            (if (d == .object) d.object else null)
        else
            null;
        const resource = try sa.dupe(u8, e.resource);
        const kind = try sa.dupe(u8, e.type);
        if (denied) {
            if (try deniedPost(p, sa, resource, data)) |spec| try todo.append(
                sa,
                .{ .post = .{ .entry = null, .resource = resource, .spec = spec } },
            );
            continue;
        }
        for (entries, 0..) |x, i| {
            if (!proto.events.matchesType(x.event, kind)) continue;
            if (!er.matches(x.where, kind, resource, data)) {
                if (x.while_matched)
                    try todo.append(sa, .{ .close = .{ .entry = i, .resource = resource } });
                continue;
            }
            const subject = subjectOf(p, resource, data);
            // A restored archive's events replay its past: no notice.
            if (subject) |sp| if (sp.archive != null) continue;
            if (x.unseen and seen(p, subject)) continue;
            const spec = try rulePost(p, sa, x, kind, resource, data, subject) orelse continue;
            try todo.append(sa, .{ .post = .{ .entry = i, .resource = resource, .spec = spec } });
        }
    }

    st.seen = log.high;
    st.generation = log.generation;
    for (todo.items) |d| switch (d) {
        .close => |c| {
            const i = st.find(c.entry, c.resource) orelse continue;
            const t = st.tracked.orderedRemove(i);
            defer State.free(p.a, t);
            if (p.notices.find(t.id)) |n| try notify.close(p, n, .withdrawn);
        },
        .post => |x| {
            const posted = try notify.postFromEvent(p, x.spec);
            if (posted.folded) continue;
            if (x.entry) |i| if (entries[i].while_matched) try st.track(
                p.a,
                i,
                x.resource,
                posted.n.id,
            );
        },
    };
}

/// The pane an event is about: its `pane` field, else its `pane:` resource.
/// A removed pane's record still names it while its events are kept.
fn subjectOf(p: *Product, resource: []const u8, data: ?std.json.ObjectMap) ?*Pane {
    const id = if (data) |d|
        (if (d.get("pane")) |v| (if (v == .string) v.string else null) else null)
    else
        null;
    return record(p, id orelse denied_notice.targetPane(resource) orelse return null);
}

fn record(p: *Product, id: []const u8) ?*Pane {
    if (p.pane(id)) |x| return x;
    for (p.panes.items) |x| if (x.removed and eq(u8, x.id, id)) return x;
    return null;
}

/// Whether a focused screen shows the pane; for a removed pane, whether
/// one did as it exited.
fn seen(p: *Product, subject: ?*Pane) bool {
    const s = subject orelse return notify.looking(p, null);
    return if (s.removed) s.exit_seen else notify.looking(p, s.id);
}

/// A pane as notices name it: as its border does (`pane_name.name`),
/// else its ID.
pub fn paneName(pane: *const Pane) []const u8 {
    const x = pane_name.name(
        .{
            .tag = pane.tags.get("title"),
            .title = pane.title,
            .title_current = pane.fg.title_current,
            .cmdline = pane.observation.cmdline,
            .process = pane.fg.process(),
            .argv0 = pane.argv0,
        },
    );
    return if (x.len > 0) x else pane.id;
}

/// The post a `notify.on` entry makes of an event; null when its summary
/// renders empty.
fn rulePost(
    p: *Product,
    sa: std.mem.Allocator,
    x: On,
    kind: []const u8,
    resource: []const u8,
    data: ?std.json.ObjectMap,
    subject: ?*Pane,
) !?notify.Post {
    // The pane named by the event, even once it is gone.
    const pane_id: []const u8 = if (subject) |s|
        s.id
    else if (data) |d|
        (if (d.get("pane")) |v| (if (v == .string) v.string else "") else "")
    else
        "";

    const extra = [_]template.Pair{
        .{ "pane.id", pane_id },
        .{ "pane.title", if (subject) |s| paneName(s) else pane_id },
        .{ "session.name", if (subject) |s| (if (s.session()) |in| in.name else "") else "" },
    };

    const list = try er.vars(sa, kind, resource, data, userName(p), &extra);
    const now = g.nowSeconds();
    const summary_raw = (try er.render(sa, x.summary, list, now)) orelse return null;
    const summary = notify.cleanText(try sa.alloc(u8, notify.max_summary), summary_raw, false);
    if (summary.len == 0) return null;
    const body_raw = (try er.render(sa, x.body, list, now)) orelse "";
    const body = notify.cleanText(try sa.alloc(u8, notify.max_body), body_raw, true);
    const tag_raw = (try er.render(sa, x.tag, list, now)) orelse "";
    const tag = notify.cleanText(try sa.alloc(u8, notify.max_tag), tag_raw, false);
    return .{
        .principal = g.owner,
        .namespace = p.registry.ownerNamespace(),
        .origin = .rule,
        .subject = if (subject) |s| (if (s.removed) null else s.id) else null,
        .summary = summary,
        .body = body,
        .urgency = x.urgency,
        .style = x.style,
        .ttl_ms = x.ttl_ms orelse notify.default_ttl_ms,
        .tag = tag,
    };
}

fn userName(p: *Product) []const u8 {
    return p.environ.getPosix("USER") orelse p.environ.getPosix("LOGNAME") orelse "";
}

/// The notice for a write a principal was denied on another pane: null for
/// any other denial, and for a pane denied on itself.
fn deniedPost(
    p: *Product,
    sa: std.mem.Allocator,
    resource: []const u8,
    data: ?std.json.ObjectMap,
) !?notify.Post {
    const d = data orelse return null;
    const right = d.get("right") orelse return null;
    if (right != .string or !eq(u8, right.string, "write")) return null;
    const target_res = d.get("resource") orelse return null;
    const target = denied_notice.targetPane(
        if (target_res == .string) target_res.string else null,
    ) orelse return null;

    const prefix = "principal:";
    if (!std.mem.startsWith(u8, resource, prefix)) return null;
    const who = resource[prefix.len..];
    const who_pane: ?*Pane = if (g.parseId(who)) |id| notify.senderPane(p, id) else null;
    if (who_pane) |x| if (eq(u8, x.id, target)) return null;
    const target_pane = p.pane(target);
    const verb = if (d.get("verb")) |v| (if (v == .string) v.string else "?") else "?";
    const text = try denied_notice.format(sa, .{
        .who = if (who_pane) |x| paneName(x) else who,
        .target = if (target_pane) |x| paneName(x) else target,
        .verb = verb,
    });

    const cut = std.mem.indexOfScalar(u8, text, '\n');
    return .{
        .principal = g.owner,
        .namespace = p.registry.ownerNamespace(),
        .origin = .server,
        .subject = if (target_pane) |x| x.id else null,
        .summary = notify.cleanText(
            try sa.alloc(u8, notify.max_summary),
            text[0 .. cut orelse text.len],
            false,
        ),
        .body = notify.cleanText(
            try sa.alloc(u8, notify.max_body),
            if (cut) |at| text[at + 1 ..] else "",
            true,
        ),
        .style = .@"error",
        .ttl_ms = denied_notice.ttl_ms,
    };
}

/// The restore notice of `s`, which a restore brought back: the panes,
/// panes relaunched and grants dropped, the panes that need you, and the
/// checkpoint's time. Posted once per restore, tagged by the session.
pub fn restored(p: *Product, s: *Session) !void {
    const r = s.restored orelse return;
    if (r.panes == 0) return;
    var arena = std.heap.ArenaAllocator.init(p.a);
    defer arena.deinit();
    const a = arena.allocator();
    var attention: std.ArrayList([]const u8) = .empty;
    var first: ?[]const u8 = null;
    for (p.panes.items) |x| {
        if (x.removed or x.session() != s or x.attention.level == .none) continue;
        try attention.append(a, paneName(x));
        if (first == null) first = x.id;
    }

    var clock_buf: [16]u8 = undefined;
    const checkpoint: []const u8 = if (r.captured_at_ms > 0) blk: {
        const t = @divFloor(r.captured_at_ms, 1000);
        var w = std.Io.Writer.fixed(&clock_buf);
        template.Clock.fromEpoch(t, er.utcOffset(t)).format(&w, "%H:%M") catch break :blk "";
        break :blk w.buffered();
    } else "";

    const text = try restore_notice.format(
        a,
        .{
            .panes = r.panes,
            .relaunched = r.relaunched,
            .grants_dropped = r.grants_dropped,
            .attention = attention.items,
            .checkpoint = checkpoint,
        },
    );

    const cut = std.mem.indexOfScalar(u8, text, '\n');
    _ = try notify.post(p, .{
        .principal = g.owner,
        .namespace = p.registry.ownerNamespace(),
        .origin = .server,
        .subject = first,
        .summary = notify.cleanText(
            try a.alloc(u8, notify.max_summary),
            text[0 .. cut orelse text.len],
            false,
        ),
        .body = notify.cleanText(
            try a.alloc(u8, notify.max_body),
            if (cut) |at| text[at + 1 ..] else "",
            true,
        ),
        .style = if (attention.items.len > 0) .warn else .accent,
        .ttl_ms = restore_notice.ttl_ms,
        .tag = try restore_notice.key(a, s.id),
    });
}

/// Why an entry can never fire: its event names no event venomx publishes,
/// or a `where` key is a field of none of the events it selects.
pub const Problem = struct { entry: usize, what: enum { event, where }, name: []const u8 };

/// The first entry of `entries` that can never fire, by `catalog`.
pub fn problem(entries: []const On, catalog: []const proto.events.catalog.Entry) ?Problem {
    for (entries, 0..) |x, i| {
        var any = false;
        for (catalog) |e| any = any or proto.events.matchesType(x.event, e.name);
        if (!any) return .{ .entry = i, .what = .event, .name = x.event };
        for (x.where) |m| {
            if (eq(u8, m.key, "type") or eq(u8, m.key, "resource")) continue;
            var known = false;
            for (catalog) |e| if (proto.events.matchesType(x.event, e.name)) {
                for (e.fields) |f| known = known or eq(u8, f.name, m.key);
            };
            if (!known) return .{ .entry = i, .what = .where, .name = m.key };
        }
    }
    return null;
}

/// `doctor`: a `notify.on` entry that names an unknown event, or a `where`
/// key that none of its events has, never fires.
pub fn doctor(r: *@import("cli").doctor.Report, p: *const Product) !void {
    const fix = try r.command("{s} config get --key notify.on --json", r.tool);
    const entries = p.notify.on;
    const x = problem(entries, &@import("../manifest.zig").catalog) orelse
        return r.add("notify.on", .ok, try r.print("{d} notify.on entries", .{entries.len}), fix);
    const what = switch (x.what) {
        .event => try r.print("notify.on.{d}: no event is named {s}", .{ x.entry, x.name }),
        .where => try r.print(
            "notify.on.{d}: no {s} event has the field {s}",
            .{ x.entry, entries[x.entry].event, x.name },
        ),
    };
    try r.addWhy(
        "notify.on",
        .warn,
        what,
        "the entry never posts; `venomx protocol get --json` lists the events and their fields",
        fix,
    );
}

test "an entry naming an unknown event or field is a problem; the defaults are not" {
    const catalog = &@import("../manifest.zig").catalog;
    try std.testing.expect(problem(&defaults, catalog) == null);
    try std.testing.expect(
        problem(
            &.{.{ .event = "pane.*", .where = &.{.{ .key = "type" }}, .summary = "x" }},
            catalog,
        ) == null,
    );
    const bad_event = problem(
        &.{ defaults[0], .{ .event = "pane.exitted", .summary = "x" } },
        catalog,
    ).?;
    try std.testing.expect(bad_event.entry == 1 and bad_event.what == .event);
    try std.testing.expectEqualStrings("pane.exitted", bad_event.name);
    const bad_key = problem(
        &.{.{ .event = "pane.exited", .where = &.{.{ .key = "exitcode" }}, .summary = "x" }},
        catalog,
    ).?;
    try std.testing.expect(bad_key.what == .where);
    try std.testing.expectEqualStrings("exitcode", bad_key.name);
}

test "the defaults are valid" {
    try std.testing.expect(failure(&defaults) == null);
    try std.testing.expectEqualStrings(
        "notify.on.0.summary",
        failure(&.{.{ .event = "command.finished" }}).?,
    );
    try std.testing.expectEqualStrings("notify.on.0.event", failure(&.{.{ .summary = "x" }}).?);
    try std.testing.expectEqualStrings(
        "notify.on.0.body",
        failure(&.{.{ .event = "pane.exited", .summary = "x", .body = "{nope}" }}).?,
    );
}
