//! A pane's clipboard writes (OSC 52 and kin) reach the host terminal.
//! While some screen shows the pane, the server picks one screen and names
//! it in a `pane.clipboard` event whose text only that screen's principal
//! reads; that screen writes OSC 52 to its host. A pane on no screen
//! copies nothing. Reads are never answered: a pane reading the clipboard would
//! learn what the human copied elsewhere.

const std = @import("std");
const stream = @import("../stream/root.zig").stream;
const Product = @import("product.zig").Product;
const Pane = @import("product.zig").Pane;
const screens = @import("screens.zig");
const Screen = screens.Screen;

/// The `.clipboard` config key.
pub const Config = struct {
    /// A pane's clipboard write reaches the host terminal.
    write: bool = true,
    /// A write with more bytes (decoded) is dropped, not cut.
    max_bytes: u32 = 100000,

    pub fn check(self: Config) !void {
        if (self.max_bytes == 0 or self.max_bytes > stream.clipboard_max)
            return error.InvalidConfig;
    }
};

/// Sends `pane`'s latest clipboard write, if any, to the screen that
/// copies it (`clipboard.write`).
pub fn observe(p: *Product, pane: *Pane) !void {
    const w = pane.pane.clipboard orelse return;
    defer pane.pane.clearClipboard();
    if (!p.clipboard.write or w.data.len > p.clipboard.max_bytes) return;
    const screen = target(p, pane) orelse return;
    const enc = std.base64.standard.Encoder;
    const text = try p.a.alloc(u8, enc.calcSize(w.data.len));
    defer p.a.free(text);
    _ = enc.encode(text, w.data);
    const selection: []const u8 = &.{@backingInt(w.selection)};
    var scratch = std.heap.ArenaAllocator.init(p.a);
    defer scratch.deinit();
    const resource = try Product.resourceName(scratch.allocator(), "pane", pane.id);
    try p.events.appendHeld(
        resource,
        "pane.clipboard",
        .{ .pane = pane.id, .screen = screen.id, .selection = selection, .data = text },
        screen.principal,
        .{ .pane = pane.id, .screen = screen.id, .selection = selection },
    );
}

/// The screen that copies `pane`'s write, as for every server-side pick of
/// one screen (`screens.oneScreen`): none while no screen streams `pane`, so
/// a pane nobody sees cannot replace what the human copied.
fn target(p: *Product, pane: *const Pane) ?*Screen {
    const shown = for (p.streams.attachments.items) |att| {
        if (att.stream.pane != pane.pane or att.stream.closed) continue;
        if (p.screens.of(att.conn) != null) break true;
    } else false;
    return if (shown) screens.oneScreen(p, null) else null;
}

test "clipboard config bounds" {
    try (Config{}).check();
    try std.testing.expectError(error.InvalidConfig, (Config{ .max_bytes = 0 }).check());
    try std.testing.expectError(
        error.InvalidConfig,
        (Config{ .max_bytes = stream.clipboard_max + 1 }).check(),
    );
}

test "a pane keeps its latest clipboard write and drops an oversized one" {
    const a = std.testing.allocator;
    const pane = try stream.Pane.create(a, "p0", .{ .cols = 20, .rows = 3 }, .{});
    defer pane.destroy();
    try pane.feed("\x1b]52;c;Zmlyc3Q=\x07\x1b]52;p;c2Vjb25k\x1b\\");
    try std.testing.expectEqual(.primary, pane.clipboard.?.selection);
    try std.testing.expectEqualStrings("second", pane.clipboard.?.data);
    // A read is not a write, and gets no answer.
    try pane.feed("\x1b]52;c;?\x07");
    try std.testing.expectEqualStrings("second", pane.clipboard.?.data);
    try std.testing.expectEqual(@as(usize, 0), pane.input.items.len);
    const big = try a.alloc(u8, std.base64.standard.Encoder.calcSize(stream.clipboard_max + 1));
    defer a.free(big);
    @memset(big, 'A');
    try pane.feed("\x1b]52;c;");
    try pane.feed(big);
    try pane.feed("\x07");
    try std.testing.expect(pane.clipboard == null);
}
