//! `rule.set`, `rule.list` and `rule.clear`: placement rules a desktop sets
//! at runtime, named `<namespace>.<name>` in the caller's namespace. They
//! come after the config's rules (the user's win) and need write on
//! `rules:root`, inside `server:root`.

const std = @import("std");
const proto = @import("proto");
const json = proto.json;
const namespaces = @import("namespaces.zig");
const namespaced_id = @import("../core/root.zig").namespaced_id;
const rules = @import("rules.zig");
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Batch = product_mod.Batch;
const OnExit = @import("../core/root.zig").pane_policy.OnExit;
const eq = std.mem.eql;

/// Runtime placement rules: `rules:root`, inside `server:root`.
pub const root: proto.grants.Resource = .{ .kind = "rules", .id = "root" };

pub fn call(p: *Product, c: *proto.Call) !void {
    const verb = c.verb.name;
    if (eq(u8, verb, "rule.set")) return set(p, c);
    if (eq(u8, verb, "rule.clear")) return clear(p, c);
    if (eq(u8, verb, "rule.list")) return list(p, c);
    unreachable;
}

fn invalid(c: *proto.Call, param: []const u8) !void {
    return c.fail("invalid_params.rule", "invalid placement rule", .{ .param = param });
}

fn namespaceDenied(c: *proto.Call, id: []const u8) !void {
    return c.fail(
        "denied.namespace",
        "the rule id must be in the caller's namespace (the owner may use any but venomx.*)",
        .{ .id = id, .namespace = c.namespace() },
    );
}

/// Admitted, a valid id and the caller's namespace; else answered.
fn idOf(p: *Product, c: *proto.Call) !?[]const u8 {
    if (!try p.admit(c, .write, root)) return null;
    const id = c.str("id").?;
    if (!namespaced_id.valid(id)) {
        try invalid(c, "id");
        return null;
    }
    if (!namespaces.mayRegister(
        c.conn.identity.principal,
        c.namespace(),
        namespaced_id.of(id),
        namespaces.scope(c),
    )) {
        try namespaceDenied(c, id);
        return null;
    }
    return id;
}

fn set(p: *Product, c: *proto.Call) !void {
    const a = c.arena();
    const id = (try idOf(p, c)) orelse return;
    var r: rules.Rule = .{
        .layer = if (c.str("layer")) |x| std.meta.stringToEnum(rules.Layer, x).? else null,
        .float = c.str("float"),
        .workspace = c.str("workspace"),
        .screen = c.str("screen"),
        .stashed = if (json.get(c.params, "stashed")) |v| v.bool else null,
        .on_exit = if (c.str("on_exit")) |x| std.meta.stringToEnum(OnExit, x).? else null,
    };

    if (json.get(c.params, "when")) |w| {
        r.when.app = json.str(w, "app");
        if (w.object.get("tags")) |t| r.when.tags = (try rules.mapOf(
            a,
            t.array.items,
        )) orelse return invalid(c, "when.tags");
    }

    if (json.get(c.params, "tags")) |t| r.tags = (try rules.mapOf(
        a,
        t.array.items,
    )) orelse return invalid(c, "tags");

    if (rules.fieldFailure(r)) |field| return invalid(c, field);
    const rt = &p.runtime_rules;
    const existing = rt.get(id);
    if (existing == null and rt.items.items.len >= rules.Runtime.max)
        return c.fail(
            "conflict.rule_limit",
            "too many placement rules",
            .{ .namespace = namespaced_id.of(id), .limit = @as(u64, rules.Runtime.max) },
        );

    const n = try rules.Named.create(p.a, id, r, rt.revision + 1);
    var committed = false;
    defer if (!committed) n.destroy(p.a);
    if (existing == null) try rt.items.ensureUnusedCapacity(p.a, 1);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        "rules:root",
        "rule.changed",
        .{ .id = id, .revision = n.revision, .placement = try rules.json(a, n.rule) },
    );

    try batch.reserve();
    try c.ok(.{ .id = id, .revision = n.revision });
    rt.revision += 1;
    rt.put(p.a, n) catch unreachable; // capacity reserved above
    committed = true;
    batch.commit();
}

fn clear(p: *Product, c: *proto.Call) !void {
    const id = (try idOf(p, c)) orelse return;
    const n = p.runtime_rules.get(id) orelse return c.fail(
        "not_found.rule",
        "no such placement rule",
        .{ .id = id },
    );
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append("rules:root", "rule.cleared", .{ .id = id, .reason = "clear" });
    try batch.reserve();
    // The reply ends the call and frees its params: remove by the rule's own id.
    try c.ok(struct {}{});
    _ = p.runtime_rules.remove(p.a, n.id);
    batch.commit();
}

/// Config rules first (no id), then runtime rules: the match order.
fn list(p: *Product, c: *proto.Call) !void {
    if (!try p.admit(c, .read, root)) return;
    const a = c.arena();
    const out = try a.alloc(rules.Json, p.rules.len + p.runtime_rules.items.items.len);
    for (p.rules, out[0..p.rules.len]) |r, *o| {
        o.* = try rules.json(a, r);
        o.origin = "config";
    }
    for (p.runtime_rules.items.items, out[p.rules.len..]) |n, *o| {
        o.* = try rules.json(a, n.rule);
        o.id = n.id;
        o.origin = "runtime";
        o.revision = n.revision;
    }
    return c.ok(.{ .rules = out });
}

/// How many placement rules there are, and which namespaces set the
/// runtime ones.
pub fn doctor(r: *@import("cli").doctor.Report, p: *const Product) !void {
    const fix = try r.command("{s} rule list --json", r.tool);
    var owners: std.ArrayList(u8) = .empty;
    for (p.runtime_rules.items.items, 0..) |n, i| {
        const ns = namespaced_id.of(n.id);
        const seen = for (p.runtime_rules.items.items[0..i]) |m| {
            if (eq(u8, namespaced_id.of(m.id), ns)) break true;
        } else false;
        if (seen) continue;
        try owners.appendSlice(r.arena, if (owners.items.len == 0) " (" else ", ");
        try owners.appendSlice(r.arena, ns);
    }
    if (owners.items.len > 0) try owners.append(r.arena, ')');
    try r.add(
        "rules",
        .ok,
        try r.print(
            "placement rules: {d} from config, {d} at runtime{s}",
            .{ p.rules.len, p.runtime_rules.items.items.len, owners.items },
        ),
        fix,
    );
}

test "rule.set and status.rule.set refuse a new rule past a limit, and a config rule's id, as conflicts" {
    const harness = @import("../testing/root.zig").harness;
    const status_rules = @import("../status/root.zig").rules;
    const status_config = @import("../status/root.zig").config;
    const d = try harness.Daemon.create();
    defer d.destroy();
    // A status rule from the config, then runtime ones one short of the
    // total: n0 to n2 full, n3 not.
    const entries = [_]status_config.SegmentEntry{.{
        .id = "user.cfg",
        .format = "x",
        .ttl_ms = 1000,
        .rule = .{ .on = &.{"command.finished"} },
    }};
    try status_config.configure(&d.product, .{ .segments = &entries });
    const grants = [_]proto.grants.Grant{.{ .right = .write, .scope = "*" }};
    var conns: [5]proto.Connection = undefined;
    for (&conns, [_][]const u8{ "n0", "n1", "n2", "n3", "n4" }) |*c, ns| {
        c.* = d.connection(try d.principal(&grants, ns));
    }
    defer for (&conns) |*c| c.deinit();
    var buf: [128]u8 = undefined;
    const per = status_rules.max_rules_per_namespace;
    for (0..status_rules.max_rules - 2) |i| try d.ok(
        &conns[i / per],
        "status.rule.set",
        try std.fmt.bufPrint(
            &buf,
            "{{\"id\":\"n{d}.r{d}\",\"on\":[\"command.finished\"],\"format\":\"x\"," ++
                "\"ttl_ms\":1000}}",
            .{ i / per, i % per },
        ),
    );
    for (0..rules.Runtime.max) |i| try d.ok(
        &conns[0],
        "rule.set",
        try std.fmt.bufPrint(&buf, "{{\"id\":\"n0.p{d}\",\"stashed\":true}}", .{i}),
    );
    const rule = "\"on\":[\"command.finished\"],\"format\":\"y\",\"ttl_ms\":1000}";
    for ([_]struct { []const u8, usize, []const u8, []const u8 }{
        // n0 is full; replacing one of its rules adds none.
        .{ "status.rule.set", 0, "{\"id\":\"n0.extra\"," ++ rule, "conflict.rule_limit" },
        .{ "status.rule.set", 0, "{\"id\":\"n0.r0\"," ++ rule, "ok" },
        // The last free slot goes to n3; then the total is reached anywhere.
        .{ "status.rule.set", 3, "{\"id\":\"n3.last\"," ++ rule, "ok" },
        .{ "status.rule.set", 4, "{\"id\":\"n4.r0\"," ++ rule, "conflict.rule_limit" },
        .{ "rule.set", 0, "{\"id\":\"n0.extra\",\"stashed\":true}", "conflict.rule_limit" },
        .{ "rule.set", 0, "{\"id\":\"n0.p0\",\"stashed\":false}", "ok" },
    }) |v| try d.expectCode(&conns[v[1]], v[0], v[2], v[3]);
    // The config's own rule is not the runtime's to replace.
    const cfg_rule = "{\"id\":\"user.cfg\"," ++ rule;
    try d.expectCode(&d.owner, "status.rule.set", cfg_rule, "conflict.config_rule");
}
