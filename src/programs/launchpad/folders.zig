//! The launchpad's folder mode (`/`): the project folders of
//! `launchpad.folders` (a `*` or `?` in the last part matches every
//! directory there) and the sessions' `root` tags, to open a login shell in
//! or to go to a session of their own. A folder's session is the one whose
//! `root` tag is the folder, else one named after the folder that has no
//! `root` tag; `ctrl+t` makes it when there is none (named after the folder,
//! tagged `root`, one workspace with a login shell there). It reads
//! `session.list` and uses `session.create`, `session.tag`,
//! `workspace.create`, `session.remove` and `screen.switch`: public verbs
//! only.

const std = @import("std");
const json = @import("proto").json;
const fuzzy = @import("../../core/root.zig").fuzzy;
const launchpad = @import("model.zig");
const menu_cli = @import("cli.zig");
const standalone = @import("../../cli/root.zig").standalone;
const errorCode = @import("../host.zig").errorCode;
const okValue = @import("../host.zig").okValue;
const Value = std.json.Value;

/// Most folders listed; a wide glob stops there.
pub const max_folders = 1024;

/// One listed folder.
pub const Folder = struct {
    /// Absolute, without a trailing slash.
    path: []const u8,
    /// Its last part: what is matched first, and its session's name.
    name: []const u8,
    /// The session it has (see `sessionFor`); null when none.
    session: ?[]const u8 = null,
};

/// A session as `session.list` gives it: its ID, name and `root` tag.
pub const Session = struct { id: []const u8, name: []const u8, root: ?[]const u8 = null };

/// Whether `name` matches `pattern`: `*` any run of characters, `?` any one
/// byte, anything else itself.
pub fn globMatch(pattern: []const u8, name: []const u8) bool {
    var p: usize = 0;
    var n: usize = 0;
    var star: ?usize = null;
    var back: usize = 0;
    while (n < name.len) {
        if (p < pattern.len and (pattern[p] == '?' or pattern[p] == name[n])) {
            p += 1;
            n += 1;
        } else if (p < pattern.len and pattern[p] == '*') {
            star = p;
            p += 1;
            back = n;
        } else if (star) |s| {
            p = s + 1;
            back += 1;
            n = back;
        } else return false;
    }
    while (p < pattern.len and pattern[p] == '*') p += 1;
    return p == pattern.len;
}

fn isGlob(part: []const u8) bool {
    return std.mem.indexOfAny(u8, part, "*?") != null;
}

/// `path` without its trailing slashes (`/` stays).
pub fn trim(path: []const u8) []const u8 {
    const t = std.mem.trimEnd(u8, path, "/");
    return if (t.len == 0 and path.len > 0) "/" else t;
}

/// The directories `patterns` name, in their order, a glob's matches by
/// name (hidden ones only when the pattern's part starts with `.`). A path
/// that is no directory is left out. Allocated with `a` (an arena).
pub fn expand(
    a: std.mem.Allocator,
    io: std.Io,
    patterns: []const []const u8,
    home: ?[]const u8,
) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (patterns) |raw| {
        if (out.items.len >= max_folders) break;
        const full = trim((try launchpad.expand(a, raw, home)) orelse continue);
        const base = std.fs.path.basename(full);
        if (!isGlob(base)) {
            if (isDir(io, full)) try out.append(a, full);
            continue;
        }
        const parent = std.fs.path.dirname(full) orelse continue;
        if (isGlob(parent)) continue;
        var dir = std.Io.Dir.cwd().openDir(io, parent, .{ .iterate = true }) catch continue;
        defer dir.close(io);
        var found: std.ArrayList([]const u8) = .empty;
        var it = dir.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.name[0] == '.' and base[0] != '.') continue;
            if (!globMatch(base, entry.name)) continue;
            const path = try std.fs.path.join(a, &.{ parent, entry.name });
            if (entry.kind == .directory or
                ((entry.kind == .sym_link or entry.kind == .unknown) and isDir(io, path)))
                try found.append(a, path);
        }
        std.mem.sort([]const u8, found.items, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        for (found.items) |x| {
            if (out.items.len >= max_folders) break;
            try out.append(a, x);
        }
    }

    return out.items;
}

fn isDir(io: std.Io, path: []const u8) bool {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

/// The session folder `path` (named `name`) has: the one whose `root` tag is
/// it, else the first named `name` with no `root` tag.
pub fn sessionFor(sessions: []const Session, path: []const u8, name: []const u8) ?[]const u8 {
    for (sessions) |s| if (s.root) |r| if (std.mem.eql(u8, trim(r), path)) return s.id;
    for (sessions) |s| if (s.root == null and std.mem.eql(u8, s.name, name)) return s.id;
    return null;
}

/// The folders: `dirs` (from `expand`) in order, then the sessions' `root`
/// tags not listed yet, each once, with the session each has.
pub fn build(
    a: std.mem.Allocator,
    dirs: []const []const u8,
    sessions: []const Session,
    home: ?[]const u8,
) ![]Folder {
    var out: std.ArrayList(Folder) = .empty;
    errdefer out.deinit(a);
    var paths: std.ArrayList([]const u8) = .empty;
    defer paths.deinit(a);
    try paths.appendSlice(a, dirs);
    for (sessions) |s| if (s.root) |r| {
        const p = (try launchpad.expand(a, r, home)) orelse continue;
        try paths.append(a, trim(p));
    };
    outer: for (paths.items) |p| {
        for (out.items) |x| if (std.mem.eql(u8, x.path, p)) continue :outer;
        const name = try standalone.defaultName(a, p);
        try out.append(a, .{ .path = p, .name = name, .session = sessionFor(sessions, p, name) });
    }
    return out.toOwnedSlice(a);
}

/// The folders matching `query`, as indexes: all in order for an empty one,
/// else best first (fuzzy match over the name, then the path), then in order.
pub fn rank(a: std.mem.Allocator, folders: []const Folder, query: []const u8) ![]usize {
    const Scored = struct { index: usize, score: i32 };
    var scored: std.ArrayList(Scored) = .empty;
    defer scored.deinit(a);
    for (folders, 0..) |f, i| {
        const s = fuzzy.scoreFields(&.{ f.name, f.path }, query) orelse continue;
        try scored.append(a, .{ .index = i, .score = s });
    }
    std.sort.insertion(Scored, scored.items, {}, struct {
        fn lt(_: void, x: Scored, y: Scored) bool {
            if (x.score != y.score) return x.score > y.score;
            return x.index < y.index;
        }
    }.lt);
    const out = try a.alloc(usize, scored.items.len);
    for (scored.items, out) |x, *o| o.* = x.index;
    return out;
}

/// `session.list`'s sessions.
pub fn sessionsOf(a: std.mem.Allocator, listed: []const Value) ![]Session {
    var out: std.ArrayList(Session) = .empty;
    for (listed) |s| {
        if (s != .object) continue;
        const id = json.str(s, "session") orelse continue;
        const name = json.str(s, "name") orelse "";
        try out.append(a, .{ .id = id, .name = name, .root = tagOf(s.object.get("tags"), "root") });
    }
    return out.toOwnedSlice(a);
}

fn tagOf(tags: ?Value, key: []const u8) ?[]const u8 {
    const t = tags orelse return null;
    if (t != .array) return null;
    for (t.array.items) |x| {
        if (x != .object) continue;
        if (std.mem.eql(u8, json.str(x, "key") orelse continue, key))
            return json.str(x, "value");
    }
    return null;
}

pub const Loaded = union(enum) { ok: []Folder, failure: []const u8 };

/// Reads the folders: `config.folders` and the sessions the menu may read.
/// Allocates in `ctx.a`.
pub fn load(ctx: *menu_cli.Ctx, io: std.Io, config: *const launchpad.Config) !Loaded {
    const a = ctx.a;
    const home = ctx.environ.getPosix("HOME");
    const v = try ctx.request("session.list", .{});
    if (errorCode(v)) |code| return .{
        .failure = try failText(a, "session.list", code, v),
    };
    const listed = okValue(v).?.object.get("sessions");
    const sessions = try sessionsOf(
        a,
        if (listed) |x| (if (x == .array) x.array.items else &.{}) else &.{},
    );
    const dirs = try expand(a, io, config.folders, home);
    return .{ .ok = try build(a, dirs, sessions, home) };
}

/// Moves the screens of the menu's session to `folder`'s session, made
/// first when it has none (looked up again, so a session made since the
/// list was read is reused). Null when done, else why not.
pub fn goSession(ctx: *menu_cli.Ctx, folder: Folder) !?[]const u8 {
    const a = ctx.a;
    const own = ctx.environ.getPosix(
        "VENOMX_PANE",
    ) orelse return "no screen shows this menu: run it from a venomx pane";
    const v = try ctx.request("session.list", .{});
    if (errorCode(v)) |code| return try failText(a, "session.list", code, v);
    const listed = okValue(v).?.object.get("sessions");
    const sessions = try sessionsOf(
        a,
        if (listed) |x| (if (x == .array) x.array.items else &.{}) else &.{},
    );
    const sid = sessionFor(
        sessions,
        folder.path,
        folder.name,
    ) orelse switch (try makeSession(ctx, folder)) {
        .ok => |x| x,
        .failure => |why| return why,
    };
    const moved = try ctx.request(
        "screen.switch",
        .{ .from_pane = own, .session = sid, .all = true },
    );
    const code = errorCode(moved) orelse return null;
    return try failText(a, "screen.switch", code, moved);
}

const Made = union(enum) { ok: []const u8, failure: []const u8 };

/// A session named after `folder`, tagged `root`, with one workspace that
/// runs a login shell there; nothing is left behind when a step fails.
fn makeSession(ctx: *menu_cli.Ctx, folder: Folder) !Made {
    const a = ctx.a;
    const created = try ctx.request("session.create", .{ .name = folder.name });
    if (errorCode(created)) |code| return .{
        .failure = try failText(a, "session.create", code, created),
    };

    const sid = okValue(created).?.object.get("session").?.string;
    const Tag = struct { key: []const u8, value: []const u8 };
    const tagged = try ctx.request(
        "session.tag",
        .{ .session = sid, .set = &[_]Tag{.{ .key = "root", .value = folder.path }} },
    );

    const shell = try standalone.defaultShell(a, ctx.environ);
    const step: ?struct { []const u8, Value } = if (errorCode(tagged) != null)
        .{ "session.tag", tagged }
    else blk: {
        const ws = try ctx.request(
            "workspace.create",
            .{
                .session = sid,
                .program = shell,
                .argv = try standalone.loginArgv(a, shell),
                .cwd = folder.path,
                .on_exit = "remove",
                .restore = "relaunch",
            },
        );
        break :blk if (errorCode(ws) != null) .{ "workspace.create", ws } else null;
    };

    if (step) |s| {
        _ = try ctx.request("session.remove", .{ .session = sid, .recursive = true });
        return .{ .failure = try failText(a, s[0], errorCode(s[1]).?, s[1]) };
    }

    return .{ .ok = sid };
}

fn failText(a: std.mem.Allocator, verb: []const u8, code: []const u8, v: Value) ![]const u8 {
    const e = v.object.get("error").?;
    const message = if (e == .object) json.str(e, "message") orelse code else code;
    return std.fmt.allocPrint(a, "{s}: {s}: {s}", .{ verb, code, message });
}

const testing = std.testing;

test "glob: star, question mark and literal parts" {
    try testing.expect(globMatch("*", "api"));
    try testing.expect(globMatch("a*i", "api"));
    try testing.expect(globMatch("a?i", "api"));
    try testing.expect(globMatch("*-web", "shop-web"));
    try testing.expect(!globMatch("*-web", "shop-api"));
    try testing.expect(!globMatch("a?", "api"));
    try testing.expect(globMatch("a*b*c", "axxbyyc"));
}

test "folders: configured first, then session roots once; a folder's session by root, else by name" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sessions = [_]Session{
        .{ .id = "s0", .name = "api", .root = "/elsewhere/api" },
        .{ .id = "s1", .name = "web" },
        .{ .id = "s2", .name = "notes", .root = "~/notes/" },
        .{ .id = "s3", .name = "api", .root = "/src/api" },
    };
    const folders = try build(a, &.{ "/src/api", "/src/web", "/src/cli" }, &sessions, "/home/u");
    try testing.expectEqual(@as(usize, 5), folders.len);
    try testing.expectEqualStrings("s3", folders[0].session.?);
    try testing.expectEqualStrings("s1", folders[1].session.?);
    try testing.expect(folders[2].session == null);
    try testing.expectEqualStrings("/elsewhere/api", folders[3].path);
    try testing.expectEqualStrings("s0", folders[3].session.?);
    try testing.expectEqualStrings("/home/u/notes", folders[4].path);
    try testing.expectEqualStrings("notes", folders[4].name);
    const r = try rank(a, folders, "cli");
    try testing.expectEqual(@as(usize, 2), r[0]);
}
