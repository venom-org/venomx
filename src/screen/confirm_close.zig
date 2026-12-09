//! Confirm before a key closes a pane, driven by pane tags so venomx needs
//! no knowledge of what runs in the pane:
//!
//! - `confirm_close=<text>`: a close from a key (`leader X`, normal-mode
//!   `x`, the `close-pane` command) opens a confirm float over the pane
//!   showing `<text>`. Without the tag the pane closes at once. The
//!   `pane.kill` verb never asks.
//! - `close_stop=<argv>`: `s` runs it and keeps the pane.
//! - `close_archive=<argv>`: `A` runs it; closing the pane is up to it.
//!
//! An argv is words split on spaces (no quoting), run like an `exec`
//! binding: no shell, and a whole word `{pane}`, `{workspace}` or `{session}`
//! becomes the pane's. `x` closes the pane now and `esc` keeps it; the keys
//! are `surface_keys.close_pane`. Pure: the screen draws and runs the result.

const std = @import("std");

pub const tag_text = "confirm_close";
pub const tag_stop = "close_stop";
pub const tag_archive = "close_archive";
/// Most words an action argv may have.
pub const max_words = 32;

/// What a key does while the confirm float is open (`surface_keys.close_pane`).
pub const Act = @import("../core/root.zig").surface_keys.ClosePane;

pub const Confirm = struct {
    text: []const u8,
    stop: ?[]const u8 = null,
    archive: ?[]const u8 = null,

    /// The confirm a pane's tags ask for, from the values of `tag_text`,
    /// `tag_stop` and `tag_archive`; null closes at once.
    pub fn fromTags(text: ?[]const u8, stop: ?[]const u8, archive: ?[]const u8) ?Confirm {
        const t = text orelse return null;
        if (std.mem.trim(u8, t, " ").len == 0) return null;
        return .{ .text = t, .stop = action(stop), .archive = action(archive) };
    }

    fn action(v: ?[]const u8) ?[]const u8 {
        const s = v orelse return null;
        return if (std.mem.trim(u8, s, " ").len == 0) null else s;
    }

    /// Whether the confirm offers `act`: `s` and `A` only when their tag
    /// names an action.
    pub fn offers(self: Confirm, act: Act) bool {
        return switch (act) {
            .stop => self.stop != null,
            .archive => self.archive != null,
            .close, .keep => true,
        };
    }
};

/// The words of an action argv, borrowed from `value`.
pub fn words(value: []const u8, buf: *[max_words][]const u8) []const []const u8 {
    var n: usize = 0;
    var it = std.mem.tokenizeScalar(u8, value, ' ');
    while (it.next()) |w| {
        if (n == max_words) break;
        buf[n] = w;
        n += 1;
    }
    return buf[0..n];
}

test "a pane without confirm_close closes at once" {
    try std.testing.expect(Confirm.fromTags(null, "venom agent stop", null) == null);
    try std.testing.expect(Confirm.fromTags("  ", null, null) == null);
}

test "s and A are offered per the tags the pane has" {
    const full = Confirm.fromTags(
        "agent a1 is running",
        "venom agent stop --agent=a1",
        "venom agent archive --agent=a1",
    ).?;
    try std.testing.expectEqualStrings("agent a1 is running", full.text);
    for ([_]Act{ .stop, .close, .archive, .keep }) |act| try std.testing.expect(full.offers(act));
    const bare = Confirm.fromTags("busy", "", null).?;
    try std.testing.expect(!bare.offers(.stop));
    try std.testing.expect(!bare.offers(.archive));
    try std.testing.expect(bare.offers(.close) and bare.offers(.keep));
}

test "an action argv is its words" {
    var buf: [max_words][]const u8 = undefined;
    const w = words("  venom agent stop  --agent={pane} ", &buf);
    try std.testing.expectEqual(@as(usize, 4), w.len);
    try std.testing.expectEqualStrings("venom", w[0]);
    try std.testing.expectEqualStrings("--agent={pane}", w[3]);
}
