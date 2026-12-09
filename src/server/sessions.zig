//! Session tags, rename and the per-session attention roll-up.
//!
//! Session tags follow the pane tag rules (key and value syntax, at most
//! 16, `owner` reserved). The attention roll-up counts the session's
//! live panes by level, whatever their layer.

const std = @import("std");
const proto = @import("proto");
const product_mod = @import("product.zig");
const display_name = @import("../core/root.zig").display_name;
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
