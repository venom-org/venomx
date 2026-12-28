//! The `images` config: whether panes keep the images their programs send
//! with the kitty graphics protocol, and how many. The stream server applies
//! it to every pane (`stream/server.zig`), each screen to its own copies.

const std = @import("std");

/// The `.images` config key.
pub const Config = struct {
    /// Panes store images and screens draw them.
    show: bool = true,
    /// Bytes of pixels, uncompressed, each of a pane's two terminal screens
    /// stores; the oldest images go first.
    max_bytes: u32 = 64 << 20,

    pub fn check(self: Config) !void {
        if (self.max_bytes < 1 << 20 or self.max_bytes > 512 << 20) return error.InvalidConfig;
    }

    /// The limit for a `Vt`: zero stores none.
    pub fn limit(self: Config) u64 {
        return if (self.show) self.max_bytes else 0;
    }
};

test "images config bounds, and off stores none" {
    for ([_]struct { bytes: u32, ok: bool }{
        .{ .bytes = (1 << 20) - 1, .ok = false },
        .{ .bytes = 1 << 20, .ok = true },
        .{ .bytes = 512 << 20, .ok = true },
        .{ .bytes = (512 << 20) + 1, .ok = false },
    }) |case| {
        const config: Config = .{ .max_bytes = case.bytes };
        try std.testing.expectEqual(case.ok, if (config.check()) true else |_| false);
        try std.testing.expectEqual(@as(u64, case.bytes), config.limit());
    }
    try std.testing.expectEqual(@as(u64, 0), (Config{ .show = false }).limit());
}
