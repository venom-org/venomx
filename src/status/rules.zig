//! Status rules: the server turns events into a segment. A rule
//! is data (event types, string comparisons and a template), never code.
//! Rules come from config (`user.*`, owned by the owner) and from the
//! `status.rule.*` verbs, in the caller's namespace.
//!
//! Each reactor turn reads the event log entries appended since the last
//! turn. A rule only sees an event its principal could read through the
//! `events` verb with its current grants. Decisions are
//! collected first and applied after the scan, because setting a segment
//! appends to the log being read; firings are coalesced to at most one per
//! `coalesce_ms` per rule.

const std = @import("std");
const omitNull = @import("proto").json.omitNull;
const proto = @import("proto");
const monotonicMs = @import("../core/root.zig").clock.monotonicMs;
const json = proto.json;
const g = proto.grants;
const namespaces = @import("../server/root.zig").namespaces;
const namespaced_id = @import("../core/root.zig").namespaced_id;
const keys = @import("../core/root.zig").keys;
const segments = @import("segments.zig");
const status_config = @import("config.zig");
const Tag = @import("../server/root.zig").tags.Tag;
const cloneTags = @import("../server/root.zig").tags.cloneTags;
const max_tags = @import("../server/root.zig").tags.max_tags;
const parsePairs = @import("../server/root.zig").tags.parsePairs;
const validTagKey = @import("../server/root.zig").tags.validKey;
const validText = @import("../server/root.zig").tags.validText;
const validValue = @import("../server/root.zig").tags.validValue;
const ct = @import("term_chrome");
const template = ct.status.template;
const er = @import("../server/root.zig").event_rules;
const product_mod = @import("../server/root.zig").product;
const Product = product_mod.Product;
const Batch = product_mod.Batch;
const Value = std.json.Value;
const eq = std.mem.eql;

pub const max_rules_per_namespace = 32;
pub const max_rules = 128;
pub const max_selectors = 8;
/// At most 10 firings per second per rule.
pub const coalesce_ms = 100;

/// `.rule` of a config segment entry (venom-term's `chrome.status.Rule`).
pub const RuleConfig = ct.status.Rule;
pub const Op = RuleConfig.Op;
pub const Match = RuleConfig.Match;
pub const Origin = enum { config, runtime };

/// A rule's definition, borrowed. Both config and `status.rule.set` build one.
pub const Def = struct {
    id: []const u8,
    on: []const []const u8,
    match: []const Match = &.{},
    clear_on: []const []const u8 = &.{},
    format: []const u8,
    ttl_ms: ?u64 = null,
    side: segments.Side = .right,
    priority: u8 = 50,
    style: segments.Style = "",
    when: []const Tag = &.{},
    /// `server`, `event` or a session ID.
    scope: []const u8 = "server",
    bind: segments.Bind = .daemon,
    group: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    click: ?segments.Click = null,
};

pub const Failure = struct {
    code: []const u8,
    param: []const u8,
    offset: usize = 0,
    reason: []const u8 = "",
};

/// The rule checks shared by config and the verbs. Null when valid.
pub fn check(a: std.mem.Allocator, d: Def) !?Failure {
    if (d.on.len == 0 or d.on.len > max_selectors)
        return .{ .code = "invalid_params.rule", .param = "on" };
    for (d.on) |x| if (!proto.events.validSelector(x)) return .{
        .code = "invalid_params.rule",
        .param = "on",
    };

    if (d.match.len > max_selectors) return .{ .code = "invalid_params.rule", .param = "match" };
    for (d.match) |m| if (!validKey(m.key) or
        !validText(m.value, 0, 256)) return .{
        .code = "invalid_params.rule",
        .param = "match",
    };

    if (d.clear_on.len > max_selectors)
        return .{ .code = "invalid_params.rule", .param = "clear_on" };
    for (d.clear_on) |x| if (!proto.events.validSelector(x)) return .{
        .code = "invalid_params.rule",
        .param = "clear_on",
    };

    // Lifetime: a rule can't leave a segment up for ever by accident.
    if (d.ttl_ms == null and d.clear_on.len == 0)
        return .{ .code = "invalid_params.rule", .param = "ttl_ms" };

    if (d.ttl_ms) |t| if (t < 1000 or
        t > 86400000) return .{ .code = "invalid_params.rule", .param = "ttl_ms" };
    if (try template.check(a, d.format, .rule)) |f| return .{
        .code = "invalid_params.template",
        .param = "format",
        .offset = f.offset,
        .reason = f.reason.text(),
    };

    if (d.when.len > max_tags) return .{ .code = "invalid_params.segment", .param = "when" };
    for (d.when) |t| if (!validTagKey(t.key) or
        !validValue(t.value)) return .{ .code = "invalid_params.segment", .param = "when" };
    if (!segments.validStyle(d.style))
        return .{ .code = "invalid_params.segment", .param = "style" };
    if (d.group) |x| if (!segments.validGroup(x)) return .{
        .code = "invalid_params.segment",
        .param = "group",
    };

    if (d.icon) |x| if (!segments.validIcon(x)) return .{
        .code = "invalid_params.segment",
        .param = "icon",
    };

    if (d.click) |x| if (!segments.validClick(x)) return .{
        .code = "invalid_params.segment",
        .param = "click",
    };

    return null;
}

const validKey = er.validKey;

test "check names the code and param of each bad rule field" {
    const on: []const []const u8 = &.{"command.finished"};
    const bad_on: []const []const u8 = &.{"Not A Selector"};
    const nine_on: [max_selectors + 1][]const u8 = @splat("command.finished");
    const nine_match: [max_selectors + 1]Match = @splat(.{ .key = "exit_code", .value = "1" });
    const many_when: [max_tags + 1]Tag = @splat(.{ .key = "app", .value = "x" });
    const long: [257]u8 = @splat('a');
    const bad_key: []const Match = &.{.{ .key = "Bad", .value = "1" }};
    const long_value: []const Match = &.{.{ .key = "exit_code", .value = &long }};
    const bad_when: []const Tag = &.{.{ .key = "Bad", .value = "x" }};
    const Case = struct { def: Def, code: []const u8, param: []const u8 };
    const valid: Def = .{ .id = "user.x", .on = on, .format = "x", .ttl_ms = 5000 };
    // `valid` with one field changed.
    const with = struct {
        fn f(comptime field: []const u8, value: @FieldType(Def, field)) Def {
            var d = valid;
            @field(d, field) = value;
            return d;
        }
    }.f;
    const cases = [_]Case{
        .{ .def = with("on", &.{}), .code = "rule", .param = "on" },
        .{ .def = with("on", &nine_on), .code = "rule", .param = "on" },
        .{ .def = with("on", bad_on), .code = "rule", .param = "on" },
        .{ .def = with("match", &nine_match), .code = "rule", .param = "match" },
        .{ .def = with("match", bad_key), .code = "rule", .param = "match" },
        .{ .def = with("match", long_value), .code = "rule", .param = "match" },
        .{ .def = with("clear_on", &nine_on), .code = "rule", .param = "clear_on" },
        .{ .def = with("clear_on", bad_on), .code = "rule", .param = "clear_on" },
        // A rule needs a way to clear: ttl_ms, clear_on or both.
        .{ .def = with("ttl_ms", null), .code = "rule", .param = "ttl_ms" },
        .{ .def = with("ttl_ms", 999), .code = "rule", .param = "ttl_ms" },
        .{ .def = with("ttl_ms", 86400001), .code = "rule", .param = "ttl_ms" },
        .{ .def = with("format", "{"), .code = "template", .param = "format" },
        .{ .def = with("when", &many_when), .code = "segment", .param = "when" },
        .{ .def = with("when", bad_when), .code = "segment", .param = "when" },
        .{ .def = with("style", &long), .code = "segment", .param = "style" },
        .{ .def = with("group", "Bad"), .code = "segment", .param = "group" },
        .{ .def = with("icon", "abc"), .code = "segment", .param = "icon" },
        .{ .def = with("click", .{}), .code = "segment", .param = "click" },
    };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expect(try check(a, valid) == null);
    var cleared = with("ttl_ms", null);
    cleared.clear_on = on;
    try std.testing.expect(try check(a, cleared) == null);
    for (cases, 0..) |c, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        const f = (try check(a, c.def)) orelse return error.TestExpectedFailure;
        try std.testing.expectEqualStrings(c.code, f.code["invalid_params.".len..]);
        try std.testing.expectEqualStrings(c.param, f.param);
    }
}

pub const Rule = struct {
    /// Owns the definition's strings.
    arena: std.heap.ArenaAllocator,
    def: Def,
    revision: u64,
    origin: Origin,
    /// The registering connection for `bind = connection`.
    conn: ?*proto.Connection,
    /// Whose `read` grants filter the events this rule sees.
    identity: g.Identity,
    /// The resource of the event that last fired the rule (pending or set).
    fired_resource: ?[]u8 = null,
    last_fire: i64 = std.math.minInt(i64),
    /// A firing waiting for its coalescing workspace, owned.
    pending: ?Pending = null,
    /// A `clear_on` event arrived since the last apply.
    pending_clear: bool = false,
    /// Doctor: firings applied, and matching events withheld by grants.
    fired: u64 = 0,
    withheld: u64 = 0,
    const Pending = struct { text: []u8, scope: []u8 };

    fn create(
        gpa: std.mem.Allocator,
        d: Def,
        revision: u64,
        origin: Origin,
        conn: ?*proto.Connection,
        identity: g.Identity,
    ) !*Rule {
        const r = try gpa.create(Rule);
        errdefer gpa.destroy(r);
        r.* = .{
            .arena = .init(gpa),
            .def = undefined,
            .revision = revision,
            .origin = origin,
            .conn = if (d.bind == .connection) conn else null,
            .identity = identity,
        };

        errdefer r.arena.deinit();
        const a = r.arena.allocator();
        var def = d;
        def.id = try a.dupe(u8, d.id);
        def.on = try dupeList(a, d.on);
        const match = try a.alloc(Match, d.match.len);
        for (d.match, match) |m, *dst| dst.* = .{
            .key = try a.dupe(u8, m.key),
            .op = m.op,
            .value = try a.dupe(u8, m.value),
        };

        def.match = match;
        def.clear_on = try dupeList(a, d.clear_on);
        def.format = try a.dupe(u8, d.format);
        def.when = try cloneTags(a, d.when);
        def.scope = try a.dupe(u8, d.scope);
        def.style = try a.dupe(u8, d.style);
        if (d.group) |x| def.group = try a.dupe(u8, x);
        if (d.icon) |x| def.icon = try a.dupe(u8, x);
        if (d.click) |x| def.click = try segments.cloneClick(x, a);
        r.def = def;
        return r;
    }

    fn destroy(self: *Rule, gpa: std.mem.Allocator) void {
        self.clearPending(gpa);
        if (self.fired_resource) |x| gpa.free(x);
        self.arena.deinit();
        gpa.destroy(self);
    }

    fn clearPending(self: *Rule, gpa: std.mem.Allocator) void {
        if (self.pending) |pd| {
            gpa.free(pd.text);
            gpa.free(pd.scope);
        }
        self.pending = null;
    }

    pub const Json = struct {
        id: []const u8,
        on: []const []const u8,
        match: []const Match,
        clear_on: []const []const u8,
        format: []const u8,
        ttl_ms: ?u64,
        side: []const u8,
        priority: u8,
        style: []const u8,
        when: []const Tag,
        scope: []const u8,
        bind: []const u8,
        group: ?[]const u8,
        icon: ?[]const u8,
        click: ?segments.Click,
        revision: u64,
        origin: []const u8,
    };

    pub fn json(self: *const Rule) Json {
        const d = self.def;
        return .{
            .id = d.id,
            .on = d.on,
            .match = d.match,
            .clear_on = d.clear_on,
            .format = d.format,
            .ttl_ms = d.ttl_ms,
            .side = @tagName(d.side),
            .priority = d.priority,
            .style = d.style,
            .when = d.when,
            .scope = d.scope,
            .bind = @tagName(d.bind),
            .group = d.group,
            .icon = d.icon,
            .click = d.click,
            .revision = self.revision,
            .origin = @tagName(self.origin),
        };
    }

    /// The resource whose grants cover the rule: its scope's.
    fn resource(self: *const Rule) g.Resource {
        return segments.scopeResource(
            if (eq(u8, self.def.scope, "event")) "server" else self.def.scope,
        );
    }
};

fn dupeList(a: std.mem.Allocator, items: []const []const u8) ![]const []const u8 {
    const out = try a.alloc([]const u8, items.len);
    for (items, out) |x, *dst| dst.* = try a.dupe(u8, x);
    return out;
}

pub const Rules = struct {
    items: std.ArrayList(*Rule) = .empty,
    revision: u64 = 0,
    /// The last log entry the rules have seen, and the log generation.
    seen: u64 = 0,
    generation: u64 = 0,
    started: bool = false,

    pub fn deinit(self: *Rules, a: std.mem.Allocator) void {
        for (self.items.items) |r| r.destroy(a);
        self.items.deinit(a);
    }

    pub fn get(self: *const Rules, id: []const u8) ?*Rule {
        for (self.items.items) |r| if (eq(u8, r.def.id, id)) return r;
        return null;
    }

    fn remove(self: *Rules, r: *Rule) void {
        for (self.items.items, 0..) |x, i| if (x == r) {
            _ = self.items.orderedRemove(i);
            return;
        };
    }

    fn count(self: *const Rules, namespace: []const u8) usize {
        var n: usize = 0;
        for (self.items.items) |r| n += @intFromBool(
            eq(u8, namespaced_id.of(r.def.id), namespace),
        );
        return n;
    }
};

// ------------------------------------------------------------------ verbs

pub fn call(p: *Product, c: *proto.Call) !void {
    const verb = c.verb.name;
    if (eq(u8, verb, "status.rule.set")) return ruleSet(p, c);
    if (eq(u8, verb, "status.rule.clear")) return ruleClear(p, c);
    if (eq(u8, verb, "status.rule.list")) return ruleList(p, c);
    unreachable;
}

fn strings(a: std.mem.Allocator, v: ?Value) ![]const []const u8 {
    const items = (v orelse return &.{}).array.items;
    const out = try a.alloc([]const u8, items.len);
    for (items, out) |x, *dst| dst.* = x.string;
    return out;
}

fn ruleInvalid(c: *proto.Call, f: Failure) !void {
    if (eq(u8, f.code, "invalid_params.template"))
        return c.fail(
            f.code,
            "invalid status template",
            .{ .param = f.param, .offset = f.offset, .reason = f.reason },
        );
    if (eq(u8, f.code, "invalid_params.segment")) return segments.segmentInvalid(c, f.param);
    return c.fail(f.code, "invalid status rule", .{ .param = f.param });
}

fn configRule(c: *proto.Call, id: []const u8) !void {
    return c.fail("conflict.config_rule", "the rule comes from the config files", .{ .id = id });
}

fn ruleSet(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    const scope = c.str("scope").?;
    const is_event = eq(u8, scope, "event");
    if (!try p.admit(c, .write, segments.scopeResource(if (is_event) "server" else scope))) return;
    const id = c.str("id").?;
    if (!namespaced_id.valid(id)) return segments.segmentInvalid(c, "id");
    if (!namespaces.mayUse(c.namespace(), id, namespaces.scope(c)))
        return namespaces.denied(c, id);
    const when: []Tag = if (json.get(c.params, "when")) |v| switch (try parsePairs(
        a,
        v,
        "when",
        true,
    )) {
        .ok => |pairs| pairs,
        .failed => return segments.segmentInvalid(c, "when"),
    } else &.{};

    const slot = (try segments.slotParams(c)) orelse return;
    const match_items = c.list("match");
    const match = try a.alloc(Match, match_items.len);
    for (match_items, match) |m, *dst| dst.* = .{
        .key = m.object.get("key").?.string,
        .op = std.meta.stringToEnum(Op, m.object.get("op").?.string).?,
        .value = m.object.get("value").?.string,
    };

    const def: Def = .{
        .id = id,
        .on = try strings(a, json.get(c.params, "on")),
        .match = match,
        .clear_on = try strings(a, json.get(c.params, "clear_on")),
        .format = c.str("format").?,
        .ttl_ms = if (c.int("ttl_ms")) |n| @intCast(n) else null,
        .side = std.meta.stringToEnum(segments.Side, c.str("side").?).?,
        .priority = @intCast(c.int("priority").?),
        .style = c.str("style").?,
        .when = when,
        .scope = scope,
        .bind = std.meta.stringToEnum(segments.Bind, c.str("bind").?).?,
        .group = slot.group,
        .icon = slot.icon,
        .click = slot.click,
    };

    if (try check(a, def)) |f| return ruleInvalid(c, f);
    if (!is_event and !eq(u8, scope, "server") and p.session(scope) == null)
        return c.fail("not_found.session", "no such session", struct {}{});
    const rules = &p.status.rules;
    const existing = rules.get(id);
    if (existing) |r| if (r.origin == .config) return configRule(c, id);
    if (existing == null) {
        const same = rules.count(namespaced_id.of(id));
        if (same >= max_rules_per_namespace or
            rules.items.items.len >= max_rules) return c.fail(
            "conflict.rule_limit",
            "too many status rules",
            .{
                .namespace = namespaced_id.of(id),
                .limit = @as(
                    u64,
                    if (same >= max_rules_per_namespace) max_rules_per_namespace else max_rules,
                ),
            },
        );
    }

    const r = try Rule.create(p.a, def, rules.revision + 1, .runtime, c.conn, c.conn.identity);
    var committed = false;
    defer if (!committed) r.destroy(p.a);
    if (existing == null) try rules.items.ensureUnusedCapacity(p.a, 1);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(a, "status", id),
        "status.rule_changed",
        .{ .id = id, .revision = r.revision, .rule = r.json() },
    );

    try batch.reserve();
    try c.ok(.{ .id = id, .revision = r.revision });
    start(p);
    rules.revision += 1;
    if (existing) |old| {
        for (rules.items.items) |*slot_ptr| if (slot_ptr.* == old) {
            slot_ptr.* = r;
        };
        old.destroy(p.a);
    } else rules.items.appendAssumeCapacity(r);

    batch.commit();
    committed = true;
}

fn ruleClear(p: *Product, c: *proto.Call) !void {
    const id = c.str("id").?;
    if (!namespaced_id.valid(id)) return segments.segmentInvalid(c, "id");
    if (!namespaces.mayUse(c.namespace(), id, namespaces.scope(c)))
        return namespaces.denied(c, id);
    const r = p.status.rules.get(id) orelse {
        if (!try p.admit(c, .write, segments.status_root)) return;
        return c.fail("not_found.rule", "no such status rule", .{ .id = id });
    };
    if (!try p.admit(c, .write, r.resource())) return;
    if (r.origin == .config) return configRule(c, id);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(c.arena(), "status", id),
        "status.rule_cleared",
        .{ .id = id, .reason = "clear" },
    );
    try batch.reserve();
    try c.ok(struct {}{});
    batch.commit();
    discard(p, r, "rule");
}

fn ruleList(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    var out: std.ArrayList(Value) = .empty;
    for (p.status.rules.items.items) |r| {
        if (!p.registry.allows(c.conn.identity, .read, r.resource(), g.nowSeconds())) continue;
        try out.append(a, try Product.jsonValue(a, r.json()));
    }
    return c.ok(.{ .rules = out.items });
}

/// Removes a rule whose `status.rule_cleared` was emitted, with its segment.
fn discard(p: *Product, r: *Rule, segment_reason: []const u8) void {
    p.status.rules.remove(r);
    if (p.status.segment(r.def.id)) |s| if (s.origin == .rule) segments.unpublish(
        p,
        r.def.id,
        segment_reason,
    );
    r.destroy(p.a);
}

/// Emits `status.rule_cleared` and removes the rule, outside a call.
fn drop(p: *Product, r: *Rule, reason: []const u8, segment_reason: []const u8) void {
    var buf: [128]u8 = undefined;
    if (std.fmt.bufPrint(&buf, "status:{s}", .{r.def.id})) |resource| {
        p.events.append(
            resource,
            "status.rule_cleared",
            .{ .id = r.def.id, .reason = reason },
        ) catch {};
    } else |_| {}
    discard(p, r, segment_reason);
}

/// Rules read the log from the first one on: no history is replayed.
fn start(p: *Product) void {
    const rules = &p.status.rules;
    if (rules.started) return;
    rules.started = true;
    rules.seen = p.events.high;
    rules.generation = p.events.generation;
}

// ----------------------------------------------------------------- config

/// Reconciles the config rules with `.status.segments`:
/// new and changed entries are set (`status.rule_changed`), removed ones
/// cleared (`status.rule_cleared`, reason `clear`). Config rules belong to
/// the owner and are `bind = daemon`.
pub fn configure(p: *Product, entries: []const status_config.SegmentEntry) !void {
    const rules = &p.status.rules;
    var scratch = std.heap.ArenaAllocator.init(p.a);
    defer scratch.deinit();
    const sa = scratch.allocator();
    var i: usize = 0;
    while (i < rules.items.items.len) {
        const r = rules.items.items[i];
        if (r.origin == .config and findEntry(entries, r.def.id) == null) {
            drop(p, r, "clear", "rule");
            continue;
        }
        i += 1;
    }

    for (entries) |e| {
        const def = try configDef(sa, e) orelse continue;
        if (try check(sa, def) != null) continue;
        const existing = rules.get(e.id);
        if (existing) |r| {
            if (r.origin != .config) {
                // A runtime rule took the id first; the config entry wins.
                drop(p, r, "clear", "rule");
            } else {
                var tmp = r.json();
                tmp.revision = 0;
                const before = try std.json.Stringify.valueAlloc(sa, tmp, .{});
                const candidate = try Rule.create(p.a, def, 0, .config, null, owner_identity);
                defer candidate.destroy(p.a);
                const after = try std.json.Stringify.valueAlloc(sa, candidate.json(), .{});
                if (eq(u8, before, after)) continue;
            }
        } else {
            if (rules.items.items.len >= max_rules) continue;
        }
        const r = try Rule.create(p.a, def, rules.revision + 1, .config, null, owner_identity);
        var committed = false;
        defer if (!committed) r.destroy(p.a);
        const old = rules.get(e.id);
        if (old == null) try rules.items.ensureUnusedCapacity(p.a, 1);
        try p.events.append(
            try Product.resourceName(sa, "status", e.id),
            "status.rule_changed",
            .{ .id = e.id, .revision = r.revision, .rule = r.json() },
        );
        start(p);
        rules.revision += 1;
        if (old) |x| {
            for (rules.items.items) |*slot| if (slot.* == x) {
                slot.* = r;
            };
            x.destroy(p.a);
        } else rules.items.appendAssumeCapacity(r);
        committed = true;
    }
}

const owner_identity: g.Identity = .{ .principal = g.owner };

fn findEntry(
    entries: []const status_config.SegmentEntry,
    id: []const u8,
) ?*const status_config.SegmentEntry {
    for (entries) |*e| if (e.rule != null and eq(u8, e.id, id)) return e;
    return null;
}

/// The rule an entry defines, or null when it defines none. Its click's
/// `args` text is written in `a`; the rest borrows `e`.
pub fn configDef(a: std.mem.Allocator, e: status_config.SegmentEntry) !?Def {
    const rule = e.rule orelse return null;
    return .{
        .id = e.id,
        .on = rule.on,
        .match = rule.match,
        .clear_on = rule.clear_on,
        .format = e.format orelse "",
        .ttl_ms = if (e.ttl_ms) |t| t else null,
        .side = e.side orelse .right,
        .priority = e.priority orelse 50,
        .style = e.style orelse "",
        .when = e.when,
        .scope = e.scope orelse "server",
        .bind = .daemon,
        .group = e.group,
        .icon = e.icon,
        .click = if (e.click) |x| try keys.configClick(a, x) else null,
    };
}

// ------------------------------------------------------------------- turn

/// One reactor turn: read new events, decide, then apply.
pub fn tick(p: *Product) !void {
    const rules = &p.status.rules;
    const log = p.events;
    // Revoked principals take their rules with them.
    var i: usize = 0;
    while (i < rules.items.items.len) {
        const r = rules.items.items[i];
        if (r.identity.principal != g.owner)
            if (p.registry.get(r.identity.principal)) |entry| if (entry.revoked) {
                drop(p, r, "revoked", "revoked");
                continue;
            };
        i += 1;
    }
    if (!rules.started) return;
    if (rules.items.items.len > 0) try scan(p);
    rules.seen = log.high;
    rules.generation = log.generation;
    try apply(p);
}

fn scan(p: *Product) !void {
    const rules = &p.status.rules;
    const log = p.events;
    var scratch = std.heap.ArenaAllocator.init(p.a);
    defer scratch.deinit();
    const sa = scratch.allocator();
    const entries = log.entries.items[log.head..];
    // A new generation restarted the sequence: everything retained is new.
    const from = if (rules.generation != log.generation) 0 else rules.seen;
    const now = g.nowSeconds();
    for (entries) |e| {
        if (e.seq <= from) continue;
        var interested = false;
        for (rules.items.items) |r| {
            if (selected(r.def.on, e.type) or selected(r.def.clear_on, e.type)) interested = true;
        }
        if (!interested) continue;
        _ = scratch.reset(.retain_capacity);
        const value = std.json.parseFromSliceLeaky(Value, sa, e.bytes, .{}) catch continue;
        const data: ?std.json.ObjectMap = if (value.object.get("data")) |d|
            (if (d == .object) d.object else null)
        else
            null;
        for (rules.items.items) |r| {
            const fires = selected(r.def.on, e.type) and
                matches(r.def.match, e.type, e.resource, data);
            const clears = selected(r.def.clear_on, e.type);
            if (!fires and !clears) continue;
            // A rule's own segment changes never feed it.
            if (std.mem.startsWith(u8, e.resource, "status:") and
                eq(u8, e.resource["status:".len..], r.def.id)) continue;
            if (!visible(p.registry, r.identity, e.resource, now)) {
                if (fires) r.withheld += 1;
                continue;
            }
            if (clears) if (r.fired_resource) |last| if (eq(u8, last, e.resource)) {
                r.clearPending(p.a);
                p.a.free(last);
                r.fired_resource = null;
                r.pending_clear = true;
            };
            if (fires) try decide(p, r, e.type, e.resource, data, sa);
        }
    }
}

/// Renders a firing and keeps it as the rule's pending one.
fn decide(
    p: *Product,
    r: *Rule,
    kind: []const u8,
    resource: []const u8,
    data: ?std.json.ObjectMap,
    sa: std.mem.Allocator,
) !void {
    // The event envelope, its top-level string and integer fields, and
    // the server's host and user. Screen variables (pane.*, …) are empty.
    const list = try er.vars(sa, kind, resource, data, userName(p), &.{});
    const text = (try er.render(sa, r.def.format, list, g.nowSeconds())) orelse "";
    const scope: []const u8 = if (eq(u8, r.def.scope, "event"))
        sessionOf(p, resource) orelse "server"
    else
        r.def.scope;
    const owned_text = try p.a.dupe(u8, text);
    errdefer p.a.free(owned_text);
    const owned_scope = try p.a.dupe(u8, scope);
    errdefer p.a.free(owned_scope);
    const owned_resource = try p.a.dupe(u8, resource);
    r.clearPending(p.a);
    r.pending = .{ .text = owned_text, .scope = owned_scope };
    if (r.fired_resource) |x| p.a.free(x);
    r.fired_resource = owned_resource;
    r.pending_clear = false;
}

/// Applies clears at once and firings whose coalescing workspace has passed.
fn apply(p: *Product) !void {
    const rules = &p.status.rules;
    const now = monotonicMs();
    for (rules.items.items) |r| {
        if (r.pending_clear) {
            r.pending_clear = false;
            if (p.status.segment(r.def.id)) |s| if (s.origin == .rule) segments.unpublish(
                p,
                r.def.id,
                "rule",
            );
        }
        const pd = r.pending orelse continue;
        if (now -| r.last_fire < coalesce_ms) continue;
        r.last_fire = now;
        defer r.clearPending(p.a);
        // Setting the segment needs `write` on its scope.
        if (!p.registry.allows(
            r.identity,
            .write,
            segments.scopeResource(pd.scope),
            g.nowSeconds(),
        )) {
            r.withheld += 1;
            continue;
        }
        if (pd.text.len == 0) {
            // A template that renders empty draws nothing.
            if (p.status.segment(r.def.id)) |s| if (s.origin == .rule) segments.unpublish(
                p,
                r.def.id,
                "rule",
            );
            continue;
        }
        if (p.status.segment(r.def.id)) |s| if (s.origin != .rule) continue;
        const d = r.def;
        try segments.publish(
            p,
            .{
                .id = d.id,
                .text = pd.text,
                .side = d.side,
                .priority = d.priority,
                .style = d.style,
                .when = d.when,
                .scope = pd.scope,
                .ttl_ms = d.ttl_ms,
                .bind = d.bind,
                .conn = r.conn,
                .principal = r.identity.principal,
                .group = d.group,
                .icon = d.icon,
                .click = d.click,
                .origin = .rule,
            },
        );
        r.fired += 1;
    }
}

/// The time until a pending firing is due, for the reactor's poll timeout.
pub fn nextDue(p: *const Product) ?i64 {
    var best: ?i64 = null;
    for (p.status.rules.items.items) |r| if (r.pending != null) {
        const due = r.last_fire +| coalesce_ms;
        best = if (best) |b| @min(b, due) else due;
    };
    return best;
}

/// The stream server's connection-closed hook: `bind = connection` rules
/// and their segments go with their connection.
pub fn closed(p: *Product, conn: *proto.Connection) void {
    var i: usize = 0;
    while (i < p.status.rules.items.items.len) {
        const r = p.status.rules.items.items[i];
        if (r.conn == conn) {
            drop(p, r, "disconnect", "disconnect");
            continue;
        }
        i += 1;
    }
}

pub fn appendSnapshot(
    p: *Product,
    a: std.mem.Allocator,
    out: *std.ArrayList(proto.events.Entity),
) !void {
    for (p.status.rules.items.items) |r| try out.append(
        a,
        .{
            .resource = try Product.resourceName(a, "status", r.def.id),
            .entity_type = "status_rule",
            .content = try omitNull(a, r.json()),
            .event_types = &.{ "status.rule_changed", "status.rule_cleared" },
        },
    );
}

// ---------------------------------------------------------------- helpers

const selected = er.selected;
const matches = er.matches;

/// The `events` verb's visibility rule for one entry: `read` on
/// the resource, and principal events only for the
/// principal, its ancestors and admin.
pub fn visible(reg: *const g.Registry, identity: g.Identity, resource: []const u8, now: i64) bool {
    const colon = std.mem.indexOfScalar(u8, resource, ':') orelse return false;
    const kind = resource[0..colon];
    const id = resource[colon + 1 ..];
    if (!reg.allows(identity, .read, null, now)) return false;
    if (!reg.allows(identity, .read, .{ .kind = kind, .id = id }, now)) return false;
    if (!eq(u8, kind, "principal")) return true;
    if (g.parseId(id)) |target| return reg.principalVisible(identity, target, now);
    return reg.connectionLive(identity, now) and reg.allows(identity, .admin, null, now);
}

/// The session that contains `resource`, if any (`scope = event`).
fn sessionOf(p: *Product, resource: []const u8) ?[]const u8 {
    const colon = std.mem.indexOfScalar(u8, resource, ':') orelse return null;
    var current: ?g.Resource = .{ .kind = resource[0..colon], .id = resource[colon + 1 ..] };
    for (0..16) |_| {
        const r = current orelse return null;
        if (eq(u8, r.kind, "session")) return if (p.session(r.id)) |s| s.id else null;
        current = p.parentOf(r);
    }
    return null;
}

fn userName(p: *Product) []const u8 {
    return p.environ.getPosix("USER") orelse p.environ.getPosix("LOGNAME") orelse "";
}

/// `doctor` (agent-contract impact): rules whose matching events
/// were all withheld by grants never fired.
pub fn doctor(r: *@import("cli").doctor.Report, p: *const Product) !void {
    const fix = try r.command("{s} status rule list --json", r.tool);
    var hidden: std.ArrayList(u8) = .empty;
    var config: usize = 0;
    for (p.status.rules.items.items) |rule| {
        config += @intFromBool(rule.origin == .config);
        if (rule.fired == 0 and rule.withheld > 0) {
            if (hidden.items.len > 0) try hidden.appendSlice(r.arena, ", ");
            try hidden.appendSlice(r.arena, rule.def.id);
        }
    }

    const total = p.status.rules.items.items.len;
    if (hidden.items.len > 0)
        return r.addWhy(
            "status.rules",
            .warn,
            try r.print(
                "status rules: {d}, {d} from config; never fired: {s}",
                .{ total, config, hidden.items },
            ),
            "every matching event was withheld because the rule's principal cannot read the " ++
                "events or write the scope; grant it read on the events and write on the scope, " ++
                "or set the rule from a principal that has them",
            try r.command("{s} grant list --json", r.tool),
        );

    try r.add(
        "status.rules",
        .ok,
        try r.print("status rules: {d}, {d} from config", .{ total, config }),
        fix,
    );
}
