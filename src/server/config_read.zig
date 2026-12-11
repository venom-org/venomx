//! `config.get` of one section. The whole config needs `read` on
//! `config:root`; one top-level section, such as `launchpad`, needs `read`
//! on `config:<section>` only, which `config:root` holds (it is the
//! section's parent). So a program that needs one section, such as the
//! launchpad popup, is granted that one and no more.

const std = @import("std");
const proto = @import("proto");
const g = proto.grants;

/// The top-level section `key` reads, or null for the whole config (an
/// empty key) or a key that does not start with a plain section name.
pub fn sectionOf(key: []const u8) ?[]const u8 {
    const head = key[0 .. std.mem.indexOfScalar(u8, key, '.') orelse key.len];
    if (head.len == 0) return null;
    for (head) |ch| if (!std.ascii.isLower(ch) and
        !std.ascii.isDigit(ch) and
        ch != '_') return null;
    return head;
}

/// Wraps the store's `config.get` binding.
pub fn SectionRead(comptime Store: type) type {
    return struct {
        store: *Store,

        pub fn call(self: *@This(), req: *proto.Call) anyerror!void {
            const key = req.str("key").?;
            const section = sectionOf(key) orelse return self.store.call(req);
            if (!try req.authorize(.read, .{ .kind = "config", .id = section })) return;
            const root = if (req.conn.registry) |r|
                r.allows(
                    req.conn.identity,
                    .read,
                    .{ .kind = "config", .id = "root" },
                    g.nowSeconds(),
                )
            else
                true;
            if (root) return self.store.call(req);
            // The store's answer, without its check on all of the config.
            const a = req.arena();
            const found = self.store.lookup(a, key) catch |err| {
                if (err != error.InvalidConfig) return err;
                return req.fail(
                    self.store.failure.code,
                    "configuration operation failed",
                    .{ .param = "key", .key = self.store.failure.key() },
                );
            };
            const Item = struct { key: []const u8, source: []const u8, path: ?[]const u8 };
            const items = try a.alloc(Item, found.sources.len);
            for (found.sources, items) |e, *item| item.* = .{
                .key = e.key,
                .source = self.store.sourceName(e.source),
                .path = self.store.sourcePath(e.source),
            };
            return req.ok(
                .{
                    .content = found.content,
                    .source = self.store.sourceName(found.source),
                    .path = self.store.sourcePath(found.source),
                    .sources = items,
                },
            );
        }
    };
}

test "a key's section" {
    const expectEqualStrings = std.testing.expectEqualStrings;
    try expectEqualStrings("launchpad", sectionOf("launchpad").?);
    try expectEqualStrings("launchpad", sectionOf("launchpad.cwd").?);
    try expectEqualStrings("pane_stream", sectionOf("pane_stream.raw_clipboard").?);
    try std.testing.expect(sectionOf("") == null);
    try std.testing.expect(sectionOf("\"x\".y") == null);
    try std.testing.expect(sectionOf(".launchpad") == null);
}
