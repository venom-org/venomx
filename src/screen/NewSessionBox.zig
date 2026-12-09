//! The new-session box (`new-session-options`): the name of a session and
//! the working directory of its first shell, typed before the session is
//! made. It holds the two lines, which one takes the keys, and how a typed
//! directory becomes the absolute path the server wants. The screen (`App`)
//! opens it, routes keys to it, draws it and sends the verbs.

const std = @import("std");

const NewSessionBox = @This();

pub const Field = enum { name, cwd };

/// The daemon's limit on a session name, in bytes.
pub const name_max = 128;
/// The longest working directory a spawn accepts, in bytes.
pub const cwd_max = 4095;

name: std.ArrayList(u8) = .empty,
cwd: std.ArrayList(u8) = .empty,
/// The line that takes the keys.
at: Field = .name,
/// Set when `enter` found a working directory that is not absolute; it is
/// shown in place of the cwd label until the next key.
bad_cwd: bool = false,

/// A box with the cwd line prefilled (the focused pane's directory, else
/// empty) and the name line taking the keys.
pub fn init(a: std.mem.Allocator, cwd: []const u8) !NewSessionBox {
    var box: NewSessionBox = .{};
    errdefer box.deinit(a);
    try box.cwd.appendSlice(a, cwd[0..@min(cwd.len, cwd_max)]);
    return box;
}

pub fn deinit(self: *NewSessionBox, a: std.mem.Allocator) void {
    self.name.deinit(a);
    self.cwd.deinit(a);
}

/// The line that takes the keys, and its limit in bytes.
pub fn line(self: *NewSessionBox) struct { *std.ArrayList(u8), usize } {
    return switch (self.at) {
        .name => .{ &self.name, name_max },
        .cwd => .{ &self.cwd, cwd_max },
    };
}

/// Moves the keys to the other line.
pub fn switchField(self: *NewSessionBox) void {
    self.at = switch (self.at) {
        .name => .cwd,
        .cwd => .name,
    };
}

/// The name to create the session with: the typed one without surrounding
/// spaces. Borrowed from the box.
pub fn sessionName(self: *const NewSessionBox) []const u8 {
    return std.mem.trim(u8, self.name.items, " ");
}

/// The directory `typed` names, owned by the caller: `~` and `~/…` start at
/// `home`, surrounding spaces are dropped. Null when nothing is typed: the
/// server's default. `error.NotAbsolute` for anything else that does not
/// start with `/` (a relative path, `~user`, `~` with no home).
pub fn resolveCwd(
    a: std.mem.Allocator,
    typed: []const u8,
    home: []const u8,
) error{ OutOfMemory, NotAbsolute }!?[]u8 {
    const t = std.mem.trim(u8, typed, " ");
    if (t.len == 0) return null;
    if (t[0] == '/') return try a.dupe(u8, t);
    if (t[0] != '~' or home.len == 0 or home[0] != '/') return error.NotAbsolute;
    const tail = t[1..];
    if (tail.len == 0) return try a.dupe(u8, home);
    if (tail[0] != '/') return error.NotAbsolute;
    // Trailing slashes of $HOME are not part of the join: `/` and `~/x` make `/x`.
    return try std.mem.concat(a, u8, &.{ std.mem.trimEnd(u8, home, "/"), tail });
}

const testing = std.testing;

test "resolveCwd: absolute paths stay, ~ starts at home, the rest is refused" {
    const Case = struct { typed: []const u8, home: []const u8, want: ?[]const u8 };
    const cases = [_]Case{
        .{ .typed = "", .home = "/home/u", .want = "" },
        .{ .typed = "  ", .home = "", .want = "" },
        .{ .typed = "/srv/app", .home = "/home/u", .want = "/srv/app" },
        .{ .typed = " /srv/app ", .home = "", .want = "/srv/app" },
        .{ .typed = "~", .home = "/home/u", .want = "/home/u" },
        .{ .typed = "~/src", .home = "/home/u", .want = "/home/u/src" },
        .{ .typed = "~/src", .home = "/home/u/", .want = "/home/u/src" },
        .{ .typed = "~/", .home = "/", .want = "/" },
        .{ .typed = "~", .home = "/", .want = "/" },
        .{ .typed = "~/tmp", .home = "/", .want = "/tmp" },
        .{ .typed = "src", .home = "/home/u", .want = null },
        .{ .typed = "./src", .home = "/home/u", .want = null },
        .{ .typed = "~bob/src", .home = "/home/u", .want = null },
        .{ .typed = "~/src", .home = "", .want = null },
        .{ .typed = "~/src", .home = "relative", .want = null },
    };
    for (cases) |c| {
        const got = resolveCwd(testing.allocator, c.typed, c.home) catch |err| {
            try testing.expectEqual(error.NotAbsolute, err);
            try testing.expect(c.want == null);
            continue;
        };
        // Nothing typed is null, the server's default.
        const path = got orelse {
            try testing.expectEqualStrings("", c.want.?);
            continue;
        };
        defer testing.allocator.free(path);
        try testing.expectEqualStrings(c.want.?, path);
    }
}

test "the box: cwd prefilled, name first, tab moves the keys, the name is trimmed" {
    var box = try NewSessionBox.init(testing.allocator, "~/src");
    defer box.deinit(testing.allocator);
    try testing.expectEqual(Field.name, box.at);
    try testing.expectEqualStrings("~/src", box.cwd.items);

    const name, const max = box.line();
    try testing.expectEqual(name_max, max);
    try name.appendSlice(testing.allocator, " api ");
    try testing.expectEqualStrings("api", box.sessionName());

    box.switchField();
    const cwd, const cwd_limit = box.line();
    try testing.expectEqual(cwd_max, cwd_limit);
    try testing.expectEqual(&box.cwd, cwd);
    box.switchField();
    try testing.expectEqual(Field.name, box.at);
}
