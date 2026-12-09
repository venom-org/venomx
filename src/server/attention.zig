//! Pane attention: the level a product sets with `pane.attention`, and the
//! `info` a BEL or a blocked program status raises on its own.

const std = @import("std");
const proto = @import("proto");
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Batch = product_mod.Batch;
const eq = std.mem.eql;
const ct = @import("term_chrome");
const validText = @import("tags.zig").validText;

pub const Level = ct.status.Level;

pub const Attention = struct {
    level: Level = .none,
    reason: []const u8 = "",
    revision: u64 = 0,

    pub fn deinit(self: *Attention, a: std.mem.Allocator) void {
        if (self.reason.len > 0) a.free(self.reason);
        self.reason = "";
    }
};

/// Attention configuration. `sticky` keeps attention when a screen
/// focuses the pane. `from_bell` lets a BEL, or an OSC 7501 report that
/// moves a record to `blocked`, set `info` attention on a pane without any.
pub const AttentionConfig = ct.status.AttentionConfig;

/// A BEL from the pane's program (with `notify.bell = attention`), or an
/// OSC 7501 report that moves a record to `blocked`, sets `info` attention
/// on a pane that has none (`attention.from_bell`). With `notify.bell =
/// notify` a BEL posts a notification instead, and OSC 9 and OSC 777 post
/// one (`notify.inband`). These are observations: they never carry approval
/// or identity, and never raise or replace a level a product set.
pub fn observe(p: *Product, pane: *Pane) !void {
    const notify = @import("../notify/root.zig").notify;
    try notify.observeInband(p, pane);
    const bell = pane.pane.bell_pending;
    const blocked = pane.observation.blocked_pending;
    if (!bell and !blocked) return;
    pane.pane.bell_pending = false;
    pane.observation.blocked_pending = false;
    if (bell and p.notify.bell == .notify) try notify.bellRang(p, pane);
    if (!blocked and p.notify.bell != .attention) return;
    if (!p.attention.from_bell or pane.attention.level != .none) return;
    const reason: []const u8 = if (blocked) "program status: blocked" else "bell";
    const owned = try p.a.dupe(u8, reason);
    errdefer p.a.free(owned);
    var scratch = std.heap.ArenaAllocator.init(p.a);
    defer scratch.deinit();
    const resource = try Product.resourceName(scratch.allocator(), "pane", pane.id);
    const revision = pane.attention.revision + 1;
    try p.events.append(
        resource,
        "pane.attention_changed",
        .{ .pane = pane.id, .level = @tagName(Level.info), .reason = reason, .revision = revision },
    );
    pane.attention.deinit(p.a);
    pane.attention = .{ .level = .info, .reason = owned, .revision = revision };
}

pub fn paneAttention(p: *Product, c: *proto.Call, pane: *Pane) !void {
    const clear = c.flag("clear");
    const given = c.str("level");
    if (clear == (given != null)) return c.fail(
        "invalid_params.attention",
        "give exactly one of level or clear=true",
        .{ .param = if (clear) "clear" else "level" },
    );

    const level: Level = if (clear) .none else std.meta.stringToEnum(Level, given.?).?;
    const reason = if (level == .none) "" else c.str("reason").?;
    if (!validText(reason, 0, 256))
        return c.fail(
            "invalid_params.attention",
            "reason is not 0-256 bytes of text",
            .{ .param = "reason" },
        );

    const at = &pane.attention;
    if (at.level == level and eq(u8, at.reason, reason))
        return c.ok(.{ .pane = pane.id, .level = @tagName(level) });
    const owned: []const u8 = if (reason.len > 0) try p.a.dupe(u8, reason) else "";
    var committed = false;
    defer if (!committed and owned.len > 0) p.a.free(owned);
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(c.arena(), "pane", pane.id),
        "pane.attention_changed",
        .{
            .pane = pane.id,
            .level = @tagName(level),
            .reason = reason,
            .revision = at.revision + 1,
        },
    );

    try batch.reserve();
    try c.ok(.{ .pane = pane.id, .level = @tagName(level) });
    at.deinit(p.a);
    at.* = .{ .level = level, .reason = owned, .revision = at.revision + 1 };
    batch.commit();
    committed = true;
}
