//! The new-session box (`new-session-options`): the name of a session and
//! the working directory of its first shell, typed before the session is
//! made. It holds the two lines, which one takes the keys, the cwd line's
//! list of directories, and how a typed directory becomes the absolute path
//! the server wants. The screen (`App`) opens it, routes keys to it, draws
//! it and sends the verbs.
//!
//! Typing on the cwd line lists the directories that complete what is
//! typed (venom-term's completion dropdown over its path source, which
//! lists directories by default), once it starts with `/` or `~`: only
//! such a path is accepted. Nothing is read before the line's second key
//! (`list_from_key`). While the list is open it takes its keys first
//! (`listKey`): `tab` accepts the selection, `up` / `down` move it, `esc`
//! closes the list. Every other key, and every key while it is closed, is
//! the box's.

const std = @import("std");
const term = @import("venom-term");
const path_source = term.widgets.path_source;
const completion = term.widgets.completion;
const Dropdown = term.widgets.CompletionDropdown;

const NewSessionBox = @This();

pub const Field = enum { name, cwd };

/// The daemon's limit on a session name, in bytes.
pub const name_max = 128;
/// The longest working directory a spawn accepts, in bytes.
pub const cwd_max = 4095;

name: std.ArrayList(u8) = .empty,
/// The cwd line. The box edits it only at its end, so its cursor stays
/// there (`edited`); the dropdown needs a `TextInput` to complete into.
cwd: term.widgets.TextInput,
/// The cwd line's directory list; null when there is no filesystem to list.
/// On the heap: the dropdown keeps a pointer to its source.
list: ?*List = null,
/// Keys that changed the cwd line since the box opened, counted up to
/// `list_from_key`.
cwd_keys: u8 = 0,
/// The line that takes the keys.
at: Field = .name,
/// Set when `enter` found a working directory that is not absolute; it is
/// shown in place of the cwd label until the next key.
bad_cwd: bool = false,

/// The cwd line's directories are read from its second key on: one key
/// alone (`/`, `~`, a first backspace on the prefilled line) lists nothing.
pub const list_from_key = 2;

/// The cwd line's dropdown and the directories it lists.
const List = struct {
    dirs: path_source.PathSource,
    dropdown: Dropdown,

    fn source(self: *const List) completion.Source {
        return .{ .ctx = self, .completeFn = complete };
    }

    /// The directory source's candidates, for a path the box accepts: one
    /// that starts with `/` or `~`. A relative path lists nothing.
    fn complete(
        ctx: *const anyopaque,
        arena: std.mem.Allocator,
        str: []const u8,
        cursor: usize,
    ) std.mem.Allocator.Error!completion.Completion {
        const self: *const List = @ptrCast(@alignCast(ctx));
        if (str.len == 0 or (str[0] != '/' and str[0] != '~')) return .none;
        return self.dirs.source().complete(arena, str, cursor);
    }
};

/// A box with the cwd line prefilled (the focused pane's directory, else
/// empty) and the name line taking the keys. With `fs`, the cwd line lists
/// directories as it is typed, `~` starting at `home` (borrowed).
pub fn init(
    a: std.mem.Allocator,
    cwd: []const u8,
    fs: ?path_source.Fs,
    home: []const u8,
) !NewSessionBox {
    var box: NewSessionBox = .{ .cwd = .init(a, .{}) };
    errdefer box.deinit(a);
    try box.cwd.buf.appendSlice(a, cwd[0..@min(cwd.len, cwd_max)]);
    box.cwd.cursor = box.cwd.buf.items.len;
    if (fs) |f| {
        const list = try a.create(List);
        list.* = .{
            .dirs = .{ .fs = f, .opts = .{ .home = home } },
            .dropdown = undefined,
        };
        list.dropdown = .init(a, list.source(), .{});
        box.list = list;
    }
    return box;
}

pub fn deinit(self: *NewSessionBox, a: std.mem.Allocator) void {
    self.name.deinit(a);
    self.cwd.deinit();
    if (self.list) |l| {
        l.dropdown.deinit();
        a.destroy(l);
    }
}

/// The line that takes the keys, and its limit in bytes. After changing
/// it, call `edited`.
pub fn line(self: *NewSessionBox) struct { *std.ArrayList(u8), usize } {
    return switch (self.at) {
        .name => .{ &self.name, name_max },
        .cwd => .{ &self.cwd.buf, cwd_max },
    };
}

/// After a key (or a paste) changed the line that takes the keys: on the
/// cwd line the cursor goes back to its end and, from the line's second
/// key, the directory list follows the text, opening when there is
/// something to list.
pub fn edited(self: *NewSessionBox) !void {
    if (self.at != .cwd) return;
    self.cwd.cursor = self.cwd.buf.items.len;
    if (self.cwd_keys < list_from_key) self.cwd_keys += 1;
    if (self.cwd_keys < list_from_key) return;
    if (self.list) |l| try l.dropdown.refresh(&self.cwd);
}

/// Gives `k` to the cwd line's directory list while it is open: true when
/// the list took it (`tab`, `up` / `down`, `ctrl+n` / `ctrl+p`, `esc`).
/// Every other key, and every key while the list is closed, is the box's.
pub fn listKey(self: *NewSessionBox, k: term.Input.Key) !bool {
    if (!self.listOpen()) return false;
    return try self.list.?.dropdown.handleKey(&self.cwd, k) != null;
}

/// Whether the cwd line has the keys and its directory list is open.
pub fn listOpen(self: *const NewSessionBox) bool {
    const l = self.list orelse return false;
    return self.at == .cwd and l.dropdown.isOpen();
}

/// Draws the open directory list under the cwd line drawn in `anchor`
/// (over it when there is no room under), over whatever is there.
pub fn drawList(
    self: *const NewSessionBox,
    surface: *term.Surface,
    anchor: term.Region,
    theme: *const term.widgets.Theme,
) !void {
    if (!self.listOpen()) return;
    try self.list.?.dropdown.draw(surface, anchor, theme);
}

/// Moves the keys to the other line; the directory list closes.
pub fn switchField(self: *NewSessionBox) void {
    if (self.list) |l| l.dropdown.close();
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
    var box = try NewSessionBox.init(testing.allocator, "~/src", null, "");
    defer box.deinit(testing.allocator);
    try testing.expectEqual(Field.name, box.at);
    try testing.expectEqualStrings("~/src", box.cwd.value());

    const name, const max = box.line();
    try testing.expectEqual(name_max, max);
    try name.appendSlice(testing.allocator, " api ");
    try testing.expectEqualStrings("api", box.sessionName());

    box.switchField();
    const cwd, const cwd_limit = box.line();
    try testing.expectEqual(cwd_max, cwd_limit);
    try testing.expectEqual(&box.cwd.buf, cwd);
    box.switchField();
    try testing.expectEqual(Field.name, box.at);
}

const keys = term.widgets.keys;

const tree: term.widgets.testing.FakeTree = .{ .dirs = &.{
    .{ .path = "/home/u", .children = &.{ "src", "notes", ".config" } },
    .{ .path = "/home/u/src", .children = &.{ "demo-api", "demo" } },
    .{ .path = "/home/u/src/demo-api" },
    .{ .path = "/work", .children = &.{"a"} },
    .{ .path = "/", .children = &.{ "home", "work" } },
} };

/// Types `str` at the end of the line one key per byte, as the screen does.
fn typeText(box: *NewSessionBox, str: []const u8) !void {
    for (str) |c| {
        const text, _ = box.line();
        try text.append(testing.allocator, c);
        try box.edited();
    }
}

/// The open list's candidates joined by spaces; empty while it is closed.
fn shown(box: *const NewSessionBox) ![]u8 {
    if (!box.listOpen()) return testing.allocator.dupe(u8, "");
    return std.mem.join(testing.allocator, " ", box.list.?.dropdown.candidates());
}

test "the cwd line's list: which keys it takes, and what they do to the line" {
    const tab = keys.testNamed(.tab);
    const esc = keys.testNamed(.escape);
    const enter = keys.testNamed(.enter);
    const down = keys.testNamed(.down);
    const up = keys.testNamed(.up);
    const shift_tab = keys.testKey(@backingInt(term.Input.NamedKey.tab), .{ .shift = true });
    // From the cwd line holding `typed`, after `keys`: whether the list took
    // the last key, the line, and the candidates shown.
    const Case = struct {
        typed: []const u8,
        keys: []const term.Input.Key = &.{},
        took: bool = false,
        line: []const u8,
        list: []const u8,
    };
    const cases = [_]Case{
        // `~/` lists the home's directories, dot directories left out.
        .{ .typed = "~/", .line = "~/", .list = "notes/ src/" },
        // A pick fills the line with a trailing `/` and lists its children.
        .{
            .typed = "~/",
            .keys = &.{ down, tab },
            .took = true,
            .line = "~/src/",
            .list = "demo/ demo-api/",
        },
        // Tab first completes what the candidates share; with one, takes it.
        .{
            .typed = "~/src/d",
            .keys = &.{tab},
            .took = true,
            .line = "~/src/demo",
            .list = "demo/ demo-api/",
        },
        .{
            .typed = "~/s",
            .keys = &.{tab},
            .took = true,
            .line = "~/src/",
            .list = "demo/ demo-api/",
        },
        // Up and down move the selection and leave the line.
        .{
            .typed = "~/",
            .keys = &.{ down, up },
            .took = true,
            .line = "~/",
            .list = "notes/ src/",
        },
        // Esc closes the list and not the box: the second esc is the box's,
        // and so are tab (the other line) and up / down then.
        .{ .typed = "~/", .keys = &.{esc}, .took = true, .line = "~/", .list = "" },
        .{ .typed = "~/", .keys = &.{ esc, esc }, .line = "~/", .list = "" },
        .{ .typed = "~/", .keys = &.{ esc, tab }, .line = "~/", .list = "" },
        .{ .typed = "~/", .keys = &.{ esc, down }, .line = "~/", .list = "" },
        // Enter and shift+tab stay the box's while the list is open.
        .{ .typed = "~/", .keys = &.{enter}, .line = "~/", .list = "notes/ src/" },
        .{ .typed = "~/", .keys = &.{shift_tab}, .line = "~/", .list = "notes/ src/" },
        // Nothing to list: the list is closed and tab is the box's.
        .{ .typed = "~/zz", .keys = &.{tab}, .line = "~/zz", .list = "" },
        .{ .typed = "~/src/demo-api/", .keys = &.{tab}, .line = "~/src/demo-api/", .list = "" },
        // Only paths the box accepts list: absolute or from `~`.
        .{ .typed = "/work/", .line = "/work/", .list = "a/" },
        // One key reads nothing; the second lists.
        .{ .typed = "/", .line = "/", .list = "" },
        .{ .typed = "~", .keys = &.{tab}, .line = "~", .list = "" },
        .{ .typed = "/w", .line = "/w", .list = "work/" },
        .{ .typed = "src/", .line = "src/", .list = "" },
        .{ .typed = "", .line = "", .list = "" },
    };
    for (cases) |c| {
        errdefer std.debug.print("case \"{s}\" after {d} keys\n", .{ c.typed, c.keys.len });
        var box = try NewSessionBox.init(testing.allocator, "", tree.fs(), "/home/u");
        defer box.deinit(testing.allocator);
        box.switchField();
        try typeText(&box, c.typed);
        var took = false;
        for (c.keys) |k| took = try box.listKey(k);
        try testing.expectEqual(c.took, took);
        try testing.expectEqualStrings(c.line, box.cwd.value());
        const got = try shown(&box);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(c.list, got);
    }
}

test "the cwd line's list: closed until typed, on the name line, after a switch, with no fs" {
    var box = try NewSessionBox.init(testing.allocator, "~/", tree.fs(), "/home/u");
    defer box.deinit(testing.allocator);
    // Prefilled: nothing listed until the line's second key.
    box.switchField();
    try testing.expect(!box.listOpen());
    try testing.expect(!try box.listKey(keys.testNamed(.tab)));
    try typeText(&box, "s");
    try testing.expect(!box.listOpen());
    const text, _ = box.line();
    text.items.len -= 1;
    try box.edited();
    try testing.expect(box.listOpen());
    // Moving to the name line closes it; the name line lists nothing.
    box.switchField();
    try testing.expect(!box.listOpen());
    try typeText(&box, "~/");
    try testing.expect(!box.listOpen());
    try testing.expect(!try box.listKey(keys.testNamed(.down)));

    var bare = try NewSessionBox.init(testing.allocator, "", null, "/home/u");
    defer bare.deinit(testing.allocator);
    bare.switchField();
    try typeText(&bare, "~/");
    try testing.expect(!bare.listOpen());
}
