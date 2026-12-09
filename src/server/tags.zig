//! Pane tags: the `tags` of creation verbs, `pane.tag` and the pairs of a
//! `when` filter. Syntax, the owned map and `when` matching are venom-term's,
//! shared with every screen.

const std = @import("std");
const proto = @import("proto");
const json = proto.json;
const product_mod = @import("product.zig");
const Product = product_mod.Product;
const Pane = product_mod.Pane;
const Batch = product_mod.Batch;
const Value = std.json.Value;
const eq = std.mem.eql;
const ct = @import("term_chrome");

pub const max_tags = ct.tags.max_tags;
pub const Tag = ct.tags.Tag;
pub const validKey = ct.tags.validKey;
pub const validText = ct.tags.validText;
pub const validValue = ct.tags.validValue;
pub const Tags = ct.tags.Tags;

pub const TagFailure = struct { param: []const u8, reason: []const u8 };

/// Reads a schema-validated `[{key,value}]` array. `owner` is rejected
/// unless `allow_owner` (a `when` filter may match on it).
pub fn parsePairs(
    a: std.mem.Allocator,
    v: Value,
    param: []const u8,
    allow_owner: bool,
) !union(enum) { ok: []Tag, failed: TagFailure } {
    const items = v.array.items;
    if (items.len > max_tags) return .{ .failed = .{ .param = param, .reason = "count" } };
    const out = try a.alloc(Tag, items.len);
    for (items, out, 0..) |item, *t, i| {
        const key = item.object.get("key").?.string;
        const value = item.object.get("value").?.string;
        const path = try std.fmt.allocPrint(a, "{s}.{d}", .{ param, i });
        if (!validKey(key)) return .{ .failed = .{ .param = path, .reason = "key" } };
        if (!validValue(value)) return .{ .failed = .{ .param = path, .reason = "value" } };
        if (!allow_owner and eq(u8, key, "owner"))
            return .{ .failed = .{ .param = path, .reason = "owner" } };
        for (out[0..i]) |prev| if (eq(u8, prev.key, key)) return .{
            .failed = .{ .param = path, .reason = "duplicate" },
        };
        t.* = .{ .key = key, .value = value };
    }
    return .{ .ok = out };
}

fn tagsInvalid(c: *proto.Call, f: TagFailure) !void {
    return c.fail("invalid_params.tags", "invalid pane tags", f);
}

/// Creation-verb `tags` plus the server-set `owner`, owned by `a`. They
/// leave room for the `app` tag the spawn adds when the caller gives none.
/// Null once the call has been answered.
pub fn creationTags(a: std.mem.Allocator, c: *proto.Call) !?Tags {
    var tags: Tags = .{};
    errdefer tags.deinit(a);
    if (json.get(c.params, "tags")) |v| switch (try parsePairs(c.arena(), v, "tags", false)) {
        .failed => |f| {
            try tagsInvalid(c, f);
            tags.deinit(a);
            return null;
        },
        .ok => |pairs| {
            var has_app = false;
            for (pairs) |t| has_app = has_app or eq(u8, t.key, "app");
            if (pairs.len + @as(usize, if (has_app) 1 else 2) > max_tags) {
                try tagsInvalid(c, .{ .param = "tags", .reason = "count" });
                tags.deinit(a);
                return null;
            }
            for (pairs) |t| try tags.put(a, t.key, t.value);
        },
    };
    try tags.put(a, "owner", c.namespace());
    return tags;
}

pub fn freeTags(a: std.mem.Allocator, tags: []const Tag) void {
    for (tags) |t| {
        a.free(t.key);
        a.free(t.value);
    }
    a.free(tags);
}

pub fn cloneTags(a: std.mem.Allocator, tags: []const Tag) ![]Tag {
    const out = try a.alloc(Tag, tags.len);
    var filled: usize = 0;
    errdefer {
        for (out[0..filled]) |t| {
            a.free(t.key);
            a.free(t.value);
        }
        a.free(out);
    }
    for (tags, out) |t, *dst| {
        const k = try a.dupe(u8, t.key);
        errdefer a.free(k);
        dst.* = .{ .key = k, .value = try a.dupe(u8, t.value) };
        filled += 1;
    }
    return out;
}

/// `current` after the call's `unset` then `set`, owned by `p.a`; null
/// once the call has been answered with invalid_params.tags.
pub fn nextTags(p: *Product, c: *proto.Call, current: *const Tags) !?Tags {
    const a = c.arena();
    var next = try current.clone(p.a);
    errdefer next.deinit(p.a);
    const failure: ?TagFailure = blk: {
        for (c.list("unset"), 0..) |item, i| {
            const path = try std.fmt.allocPrint(a, "unset.{d}", .{i});
            if (!validKey(item.string)) break :blk .{ .param = path, .reason = "key" };
            if (eq(u8, item.string, "owner")) break :blk .{ .param = path, .reason = "owner" };
            next.remove(p.a, item.string);
        }
        if (json.get(c.params, "set")) |v| switch (try parsePairs(a, v, "set", false)) {
            .failed => |f| break :blk f,
            .ok => |pairs| for (pairs) |t| try next.put(p.a, t.key, t.value),
        };
        if (next.items.items.len > max_tags) break :blk .{ .param = "set", .reason = "count" };
        break :blk null;
    };
    if (failure) |f| {
        next.deinit(p.a);
        try tagsInvalid(c, f);
        return null;
    }
    return next;
}

pub fn paneTag(p: *Product, c: *proto.Call, pane: *Pane) !void {
    const a = c.arena();
    var next = (try nextTags(p, c, &pane.tags)) orelse return;
    defer next.deinit(p.a);
    if (next.same(&pane.tags))
        return c.ok(.{ .pane = pane.id, .tags = pane.tags.items.items });
    var batch = try Batch.init(p.events);
    defer batch.deinit();
    try batch.append(
        try Product.resourceName(a, "pane", pane.id),
        "pane.tags_changed",
        .{ .pane = pane.id, .tags = next.items.items, .revision = pane.tags_revision + 1 },
    );
    try batch.reserve();
    try c.ok(.{ .pane = pane.id, .tags = next.items.items });
    std.mem.swap(Tags, &pane.tags, &next);
    pane.tags_revision += 1;
    batch.commit();
}
