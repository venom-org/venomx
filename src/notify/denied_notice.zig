//! The notification for a denied write to another pane, one toast line per
//! part: `✕ a1 was denied write on zsh ~/src/app (pane.send)`, then the
//! same in plain words, then that the pane was not touched and where to look.
//! Panes are named by their title, the ID when they have none. The server
//! posts it for each `principal.denied` write on a pane, whether or not a
//! screen is attached. The target pane is never touched.

const std = @import("std");

pub const ttl_ms: i64 = 10_000;

/// The pane id in a `pane:<id>` resource, or null for any other resource.
pub fn targetPane(resource: ?[]const u8) ?[]const u8 {
    const r = resource orelse return null;
    const prefix = "pane:";
    if (!std.mem.startsWith(u8, r, prefix) or r.len == prefix.len) return null;
    return r[prefix.len..];
}

pub const Notice = struct {
    /// The denied principal: its pane's title, else the pane, else the principal ID.
    who: []const u8,
    /// The target pane's title, else its ID.
    target: []const u8,
    verb: []const u8,
    /// The leader chord as text (`ctrl+b`); empty leaves the key out.
    leader: []const u8 = "",
};

/// What a write verb does to a pane, in plain words.
fn action(verb: []const u8) []const u8 {
    return if (std.mem.eql(u8, verb, "pane.send")) "type into" else "change";
}

/// The notice text, lines separated by `\n`. Caller frees.
pub fn format(a: std.mem.Allocator, n: Notice) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.print(
        a,
        "✕ {s} was denied write on {s} ({s})\n{s} tried to {s} {s}\n{s} was not touched",
        .{ n.who, n.target, n.verb, n.who, action(n.verb), n.target, n.target },
    );
    if (n.leader.len > 0) try out.print(a, " · {s} m details", .{n.leader});
    try out.appendSlice(a, " · grant.list shows what it holds");
    return out.toOwnedSlice(a);
}

test "the documented example" {
    const t = try format(
        std.testing.allocator,
        .{ .who = "a1", .target = "zsh ~/src/app", .verb = "pane.send", .leader = "ctrl+b" },
    );
    defer std.testing.allocator.free(t);
    try std.testing.expectEqualStrings("✕ a1 was denied write on zsh ~/src/app (pane.send)\n" ++
        "a1 tried to type into zsh ~/src/app\n" ++
        "zsh ~/src/app was not touched · ctrl+b m details · grant.list shows what it holds", t);
}

test "other write verbs change the pane; no leader leaves the key out" {
    const t = try format(
        std.testing.allocator,
        .{ .who = "g7", .target = "p5", .verb = "pane.resize" },
    );
    defer std.testing.allocator.free(t);
    try std.testing.expectEqualStrings(
        "✕ g7 was denied write on p5 (pane.resize)\ng7 tried to change p5\np5 was not touched · " ++
            "grant.list shows what it holds",
        t,
    );
}

test "targetPane takes only pane resources" {
    try std.testing.expectEqualStrings("p5", targetPane("pane:p5").?);
    try std.testing.expect(targetPane("pane:") == null);
    try std.testing.expect(targetPane("workspace:w1") == null);
    try std.testing.expect(targetPane(null) == null);
}
