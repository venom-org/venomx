//! The notification the server posts for each session a restore brought
//! back, one toast line per part:
//!
//!     ● restored 11 panes · 3 relaunched · 4 session grants dropped
//!     ▲ 1 needs you: a2 in B4 deck roll-up
//!     from the checkpoint of 14:02 · ctrl+b m details · ctrl+b ! jump
//!
//! Panes are named by their title, the ID when they have none. No splash;
//! attach is immediate.

const std = @import("std");

pub const ttl_ms: i64 = 10_000;

/// The tag of a session's restore notice is this prefix and the session's ID.
pub const key_prefix = "venomx.restored.";

/// The tag of a session's restore notice. Caller frees.
pub fn key(a: std.mem.Allocator, session: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, key_prefix ++ "{s}", .{session});
}

pub const Summary = struct {
    /// Panes the restore brought back into the session.
    panes: usize,
    /// Panes the restore relaunched, and grants scoped to the session the
    /// restore dropped, as the server reports them; shown only when set.
    relaunched: ?usize = null,
    grants_dropped: ?usize = null,
    /// Names of the panes whose attention is not `none`, in pane order.
    attention: []const []const u8 = &.{},
    /// The checkpoint's local time (`HH:MM`); empty when unknown.
    checkpoint: []const u8 = "",
    /// The leader chord as text (`ctrl+b`); empty leaves the keys out.
    leader: []const u8 = "",
};

fn plural(n: usize, one: []const u8, many: []const u8) []const u8 {
    return if (n == 1) one else many;
}

/// The notice text, lines separated by `\n`. Caller frees.
pub fn format(a: std.mem.Allocator, s: Summary) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    try out.print(a, "● restored {d} {s}", .{ s.panes, plural(s.panes, "pane", "panes") });
    if (s.relaunched) |n| try out.print(a, " · {d} relaunched", .{n});
    if (s.grants_dropped) |n| if (n > 0) try out.print(
        a,
        " · {d} session {s} dropped",
        .{ n, plural(n, "grant", "grants") },
    );
    if (s.attention.len > 0) {
        try out.print(a, "\n▲ {d} needs you: ", .{s.attention.len});
        for (s.attention, 0..) |p, i| {
            if (i > 0) try out.appendSlice(a, ", ");
            try out.appendSlice(a, p);
        }
    }
    var parts: usize = 0;
    if (s.checkpoint.len > 0) {
        try out.print(a, "\nfrom the checkpoint of {s}", .{s.checkpoint});
        parts += 1;
    }
    if (s.leader.len > 0) {
        try out.appendSlice(a, if (parts > 0) " · " else "\n");
        try out.print(a, "{s} m details", .{s.leader});
        if (s.attention.len > 0) try out.print(a, " · {s} ! jump", .{s.leader});
    }
    return out.toOwnedSlice(a);
}

test "the documented example, in full" {
    const t = try format(
        std.testing.allocator,
        .{
            .panes = 11,
            .relaunched = 3,
            .grants_dropped = 4,
            .attention = &.{"a2 in B4 deck roll-up"},
            .checkpoint = "14:02",
            .leader = "ctrl+b",
        },
    );
    defer std.testing.allocator.free(t);
    try std.testing.expectEqualStrings(
        "● restored 11 panes · 3 relaunched · 4 session grants dropped\n" ++
            "▲ 1 needs you: a2 in B4 deck roll-up\n" ++
            "from the checkpoint of 14:02 · ctrl+b m details · ctrl+b ! jump",
        t,
    );
}

test "nothing needs you: no attention line and no jump key" {
    const a = std.testing.allocator;
    const t = try format(a, .{ .panes = 2, .checkpoint = "09:15", .leader = "ctrl+b" });
    defer a.free(t);
    try std.testing.expectEqualStrings(
        "● restored 2 panes\nfrom the checkpoint of 09:15 · ctrl+b m details",
        t,
    );
}

test "a restore that dropped nothing has no dropped part; unknown counts are left out" {
    const a = std.testing.allocator;
    const zero = try format(a, .{ .panes = 11, .relaunched = 3, .grants_dropped = 0 });
    defer a.free(zero);
    try std.testing.expectEqualStrings("● restored 11 panes · 3 relaunched", zero);
    const unknown = try format(a, .{ .panes = 1, .leader = "ctrl+b" });
    defer a.free(unknown);
    try std.testing.expectEqualStrings("● restored 1 pane\nctrl+b m details", unknown);
}
