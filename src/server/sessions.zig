//! Session tags, rename, variables and the per-session attention roll-up.
//!
//! Session tags follow the pane tag rules (key and value syntax, at most
//! 16, `owner` reserved). Session variables are environment variables every
//! pane started in the session gets; only their names are ever shown. The
//! attention roll-up counts the session's live panes by level, whatever
//! their layer.

const std = @import("std");
const proto = @import("proto");
const product_mod = @import("product.zig");
const display_name = @import("../core/root.zig").display_name;
const spawn_env = @import("spawn_env.zig");
const recovery_spec = @import("../recovery/root.zig").spec;
const Env = recovery_spec.Env;
const Tag = @import("tags.zig").Tag;
const Tags = @import("tags.zig").Tags;
const nextTags = @import("tags.zig").nextTags;
const Product = product_mod.Product;
const Session = product_mod.Session;
const Batch = product_mod.Batch;
const eq = std.mem.eql;

pub const Counts = struct {
    urgent: u32 = 0,
    warn: u32 = 0,
    info: u32 = 0,

    pub fn same(self: Counts, other: Counts) bool {
        return self.urgent == other.urgent and self.warn == other.warn and self.info == other.info;
    }
};

/// The attention counts over `s`'s live panes, its drawers included.
pub fn counts(p: *const Product, s: *const Session) Counts {
    var out: Counts = .{};
    for (p.panes.items) |x| if (!x.removed and x.session() == s) switch (x.attention.level) {
        .none => {},
        .info => out.info += 1,
        .warn => out.warn += 1,
        .urgent => out.urgent += 1,
    };
    return out;
}

/// A session's list and get fields.
pub fn value(p: *const Product, s: *const Session) struct {
    session: []const u8,
    name: []const u8,
    tags: []const Tag,
    attention: Counts,
} {
    return .{
        .session = s.id,
        .name = s.name,
        .tags = s.tags.items.items,
        .attention = counts(p, s),
    };
}

/// `session.tag` and `session.rename`; `s` is admitted for write.
pub fn call(p: *Product, c: *proto.Call, s: *Session) !void {
    const a = c.arena();
    if (eq(u8, c.verb.name, "session.tag")) {
        var next = (try nextTags(p, c, &s.tags)) orelse return;
        defer next.deinit(p.a);
        if (next.same(&s.tags))
            return c.ok(.{ .session = s.id, .tags = s.tags.items.items });
        var batch = try Batch.init(p.events);
        defer batch.deinit();
        try batch.append(
            try Product.resourceName(a, "session", s.id),
            "session.tags_changed",
            .{ .session = s.id, .tags = next.items.items, .revision = s.tags_revision + 1 },
        );
        try batch.reserve();
        try c.ok(.{ .session = s.id, .tags = next.items.items });
        std.mem.swap(Tags, &s.tags, &next);
        s.tags_revision += 1;
        batch.commit();
        return;
    }

    // session.rename
    const name = c.str("name").?;
    if (!display_name.valid(name))
        return c.fail("invalid_params.name", "invalid display name", .{ .param = "name" });
    if (eq(u8, name, s.name)) return c.ok(.{ .session = s.id, .name = s.name });
    const owned = try p.a.dupe(u8, name);
    var committed = false;
    defer if (!committed) p.a.free(owned);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(a, "session", s.id),
        "session.renamed",
        .{ .session = s.id, .name = name },
    );

    try batch.reserve();
    try c.ok(.{ .session = s.id, .name = owned });
    p.a.free(s.name);
    s.name = owned;
    batch.commit();
    committed = true;
}

/// `session.env`: unset, then set, the session's variables; `s` is admitted
/// for write. Panes already running keep their environment. The reply and
/// the event name the variables; no value leaves the server.
pub fn setEnv(p: *Product, c: *proto.Call, s: *Session) !void {
    const a = c.arena();
    const request = spawn_env.Request.from(c.params);
    if (try spawn_env.checkSession(a, request, s.env)) |f| return p.envInvalid(c, f);
    const next = try spawn_env.applied(a, s.env, request);
    const names = try envNames(a, next);
    if (sameEnv(s.env, next)) return c.ok(.{ .session = s.id, .env_names = names });

    const owned = try recovery_spec.dupeEnv(p.a, next);
    var committed = false;
    defer if (!committed) recovery_spec.freeEnv(p.a, owned);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(a, "session", s.id),
        "session.env_changed",
        .{ .session = s.id, .env_names = names, .revision = s.env_revision + 1 },
    );

    try batch.reserve();
    try c.ok(.{ .session = s.id, .env_names = names });
    recovery_spec.freeEnv(p.a, s.env);
    s.env = owned;
    s.env_revision += 1;
    batch.commit();
    committed = true;
}

/// The names of `env`, copied into `a`.
pub fn envNames(a: std.mem.Allocator, env: []const Env) ![]const []const u8 {
    const out = try a.alloc([]const u8, env.len);
    for (env, out) |v, *o| o.* = try a.dupe(u8, v.name);
    return out;
}

fn sameEnv(x: []const Env, y: []const Env) bool {
    if (x.len != y.len) return false;
    for (x, y) |v, w| if (!eq(u8, v.name, w.name) or !eq(u8, v.value, w.value)) return false;
    return true;
}

/// Once per reactor turn: publish `session.attention_changed` for every
/// session whose roll-up moved since it was last published.
pub fn tick(p: *Product) !void {
    for (p.sessions.items) |s| if (!s.removed) {
        const now = counts(p, s);
        if (now.same(s.attention)) continue;
        var scratch = std.heap.ArenaAllocator.init(p.a);
        defer scratch.deinit();
        const revision = s.attention_revision + 1;
        try p.events.append(
            try Product.resourceName(scratch.allocator(), "session", s.id),
            "session.attention_changed",
            .{
                .session = s.id,
                .urgent = now.urgent,
                .warn = now.warn,
                .info = now.info,
                .revision = revision,
            },
        );
        s.attention = now;
        s.attention_revision = revision;
    };
}
