//! The launchpad's desktop source: the terminal applications (`Terminal=true`)
//! of the installed desktop entries, from the `applications/` directories of
//! the XDG data dirs and then of the data directories next to the programs on
//! PATH (`<prefix>/bin` adds `<prefix>/share`: Homebrew, MacPorts, Nix). It
//! reads files and nothing else: the entry's `Exec` becomes an argument
//! vector (field codes dropped) and is never run through a shell.
//!
//! Desktop files are untrusted text. Every string drawn or matched is stripped
//! of control characters first (so no escape sequence reaches the terminal),
//! and an entry whose command holds one is skipped. The scan is not cheap, so
//! callers run it when the launchpad lists, never when a client attaches.

const std = @import("std");
const xdg = @import("xdg");
const launchpad = @import("model.zig");

/// Desktop files read at most.
pub const max_files = 4096;
/// Apps kept at most.
pub const max_apps = 1024;

/// One terminal app of a desktop entry. Everything is allocated by the
/// caller's arena.
pub const App = struct {
    /// Shown, matched and the id `launchpad run` takes: the entry's `Name`,
    /// cleaned.
    name: []const u8,
    /// What runs: `Exec`, without field codes.
    argv: []const []const u8,
    /// The `Exec` value, for `argvIn`.
    exec: []const u8 = "",
    description: ?[]const u8 = null,
    /// `Keywords`, `GenericName` and `Categories`, cleaned.
    keywords: []const []const u8 = &.{},
    /// The entry as the launchpad runs it: its name, `Path` as the cwd.
    entry: launchpad.Entry,
};

/// What `load` reads from the process environment.
pub const Env = struct {
    environ: std.process.Environ,
    path: []const u8,
};

/// The terminal apps installed whose program is on PATH, sorted by desktop file
/// ID. A directory or file that cannot be read is skipped. Allocated in `a` (an arena).
pub fn load(a: std.mem.Allocator, io: std.Io, env: Env) ![]const App {
    const options: xdg.Options = .{ .environ = env.environ, .uid = 0 };
    const known = xdg.dataDirs(a, "applications", options) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return &.{},
    };
    const extra = xdg.prefixes.dirs(a, io, env.path, known, "applications", .{}) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => &.{},
    };
    const dirs = try std.mem.concat(a, []const u8, &.{ known, extra });
    var desktops: std.ArrayList([]const u8) = .empty;
    if (env.environ.getPosix("XDG_CURRENT_DESKTOP")) |x| {
        var it = std.mem.tokenizeScalar(u8, x, ':');
        while (it.next()) |d| try desktops.append(a, d);
    }
    var locales: std.ArrayList([]const u8) = .empty;
    try localesOf(a, env.environ, &locales);

    var listing = try xdg.apps.scan(a, io, dirs, .{
        .limits = .{ .max_files = max_files },
        .filter = .{
            .terminal_only = true,
            .path = env.path,
            .desktops = if (desktops.items.len > 0) desktops.items else null,
        },
        .entry = .{ .locales = locales.items },
    });
    defer listing.deinit();

    var out: std.ArrayList(App) = .empty;
    for (listing.apps) |*app| {
        if (out.items.len >= max_apps) break;
        const x = try appOf(a, app) orelse continue;
        if (!launchpad.onPath(x.argv[0], env.path)) continue;
        try out.append(a, x);
    }
    return out.items;
}

/// The locales to localize names for: `$LANGUAGE`, then `$LC_ALL`,
/// `$LC_MESSAGES` and `$LANG`, without the `C` and `POSIX` locales.
fn localesOf(
    a: std.mem.Allocator,
    environ: std.process.Environ,
    out: *std.ArrayList([]const u8),
) !void {
    if (environ.getPosix("LANGUAGE")) |x| {
        var it = std.mem.tokenizeScalar(u8, x, ':');
        while (it.next()) |l| try out.append(a, l);
    }
    for ([_][:0]const u8{ "LC_ALL", "LC_MESSAGES", "LANG" }) |key| {
        const l = environ.getPosix(key) orelse continue;
        if (l.len == 0 or std.mem.eql(u8, l, "C") or std.mem.eql(u8, l, "POSIX")) continue;
        try out.append(a, l);
    }
}

fn appOf(a: std.mem.Allocator, app: *const xdg.apps.App) !?App {
    const e = &app.entry;
    if (e.type != .application) return null;
    const name = try plain(a, e.name);
    if (!launchpad.validName(name)) return null;
    const exec = e.exec orelse return null;
    const argv = xdg.exec.argv(a, exec, .{ .name = e.name }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    if (!launchpad.validArgv(argv)) return null;
    // The argv is drawn when there is no description, and run, and it travels
    // as JSON: an argument that is not valid UTF-8 or holds a control
    // character leaves the entry out. Any other argument is run as written,
    // even with blanks around it.
    for (argv) |x| if (!usableArg(x)) return null;

    var words: std.ArrayList([]const u8) = .empty;
    inline for (.{ e.keywords, e.categories }) |list| for (list) |k| {
        const w = try plain(a, k);
        if (w.len > 0) try words.append(a, w);
    };
    if (e.generic_name) |g| {
        const w = try plain(a, g);
        if (w.len > 0) try words.append(a, w);
    }
    const description = if (e.comment) |c| blk: {
        const text = try plain(a, c);
        break :blk if (text.len > 0) text else null;
    } else null;
    return .{
        .name = name,
        .argv = argv,
        .exec = try a.dupe(u8, exec),
        .description = description,
        .keywords = words.items,
        .entry = .{
            .name = name,
            .argv = argv,
            .description = description,
            .keywords = words.items,
            .cwd = if (e.path) |p| if (absolute(p)) |d| try a.dupe(u8, d) else null else null,
        },
    };
}

/// What runs when the app opens on the folder `dir` (absolute): its `Exec`
/// with `%f` and `%F` becoming `dir` and `%u` and `%U` its `file://` URL, so
/// an app without such a field code gets the same argument vector as
/// listed. Never through a shell. Allocated in `a`.
pub fn argvIn(
    a: std.mem.Allocator,
    exec: []const u8,
    name: []const u8,
    dir: []const u8,
) ![]const []const u8 {
    var url: std.ArrayList(u8) = .empty;
    try url.appendSlice(a, "file://");
    for (dir) |ch| {
        if (std.ascii.isAlphanumeric(ch) or std.mem.indexOfScalar(u8, "/-._~", ch) != null)
            try url.append(a, ch)
        else
            try url.print(a, "%{X:0>2}", .{ch});
    }
    const argv = try xdg.exec.argv(a, exec, .{
        .files = &.{dir},
        .urls = &.{url.items},
        .name = name,
    });
    if (!launchpad.validArgv(argv)) return error.InvalidArgument;
    return argv;
}

/// A working directory a desktop entry may ask for: absolute, no control
/// character.
fn absolute(p: []const u8) ?[]const u8 {
    if (p.len == 0 or p[0] != '/' or !launchpad.clean(p)) return null;
    if (hasControl(p)) return null;
    return p;
}

fn isControl(cp: u21) bool {
    return cp < 0x20 or cp == 0x7f or (cp >= 0x80 and cp <= 0x9f);
}

/// Whether `s` is an argument to run as written: valid UTF-8 without a
/// control character.
fn usableArg(s: []const u8) bool {
    return std.unicode.utf8ValidateSlice(s) and !hasControl(s);
}

/// Whether `s` holds a terminal control character: C0, DEL or C1, the last
/// as the UTF-8 encoding of U+0080..U+009F. Bytes that are not valid UTF-8
/// are skipped.
fn hasControl(s: []const u8) bool {
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch {
            i += 1;
            continue;
        };
        if (i + len > s.len) {
            i += 1;
            continue;
        }
        const cp = std.unicode.utf8Decode(s[i..][0..len]) catch {
            i += 1;
            continue;
        };
        if (isControl(cp)) return true;
        i += len;
    }
    return false;
}

/// `s` without terminal control characters (C0, DEL and C1) and without the
/// bytes that are not valid UTF-8, trimmed of blanks: text from a desktop file
/// is safe to draw. Allocated in `a`.
pub fn plain(a: std.mem.Allocator, s: []const u8) std.mem.Allocator.Error![]const u8 {
    const buf = try a.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const len = std.unicode.utf8ByteSequenceLength(s[i]) catch {
            i += 1;
            continue;
        };
        if (i + len > s.len) {
            i += 1;
            continue;
        }
        const cp = std.unicode.utf8Decode(s[i..][0..len]) catch {
            i += 1;
            continue;
        };
        if (!isControl(cp)) {
            @memcpy(buf[n..][0..len], s[i..][0..len]);
            n += len;
        }
        i += len;
    }
    return std.mem.trim(u8, buf[0..n], " \t");
}

const testing = std.testing;

const vim_entry =
    "[Desktop Entry]\nType=Application\nName=Vim\nComment=Edit text\nExec=/bin/sh %F\n" ++
    "Terminal=true\nKeywords=editor;\nCategories=Utility;TextEditor;\nPath=/srv\n";

test "control characters are stripped from text drawn from a desktop file" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("[31mred[0m", try plain(a, "\x1b[31mred\x1b[0m"));
    try testing.expectEqualStrings("ab", try plain(a, "a\x07\u{9b}\x7fb"));
    try testing.expectEqualStrings("a\u{e9}b", try plain(a, " a\xff\u{e9}\x00b "));
}

test "an argument is checked for control characters only" {
    try testing.expect(hasControl("a\x1b[2J"));
    try testing.expect(hasControl("a\x7f"));
    try testing.expect(hasControl("a\u{9b}"));
    try testing.expect(!hasControl("--sep= "));
    try testing.expect(!hasControl(" \xe9\xff\x9b caf\u{e9}"));
    try testing.expect(usableArg("--sep= "));
    try testing.expect(usableArg("/tmp/caf\u{e9}"));
    try testing.expect(!usableArg("/tmp/caf\xe9"));
    try testing.expect(!usableArg("a\x1b"));
    try testing.expect(!usableArg("a\u{85}"));
}

test "an entry with a trailing blank in an argument is listed unchanged" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    try tmp.dir.createDirPath(io, "data/applications");
    try tmp.dir.createDirPath(io, "empty");
    try tmp.dir.writeFile(io, .{
        .sub_path = "data/applications/blank.desktop",
        .data = "[Desktop Entry]\nType=Application\nName=Blank\nExec=/bin/sh \"--sep= \" \"caf\u{e9} \"\nTerminal=true\n",
    });
    try tmp.dir.writeFile(io, .{
        .sub_path = "data/applications/esc.desktop",
        .data = "[Desktop Entry]\nType=Application\nName=Esc\nExec=/bin/sh \"a\x1bb\"\nTerminal=true\n",
    });
    const data = try std.fmt.allocPrintSentinel(a, "XDG_DATA_HOME={s}/empty", .{root}, 0);
    const dirs = try std.fmt.allocPrintSentinel(a, "XDG_DATA_DIRS={s}/data", .{root}, 0);
    const env = [_:null]?[*:0]const u8{ data, dirs };
    const environ: std.process.Environ = .{ .block = .{ .slice = &env } };
    const apps = try load(a, io, .{ .environ = environ, .path = "/bin" });
    // The system's own entries on PATH prefixes may be listed too.
    var found = false;
    for (apps) |x| {
        try testing.expect(!std.mem.eql(u8, x.name, "Esc"));
        if (!std.mem.eql(u8, x.name, "Blank")) continue;
        found = true;
        try testing.expectEqual(@as(usize, 3), x.argv.len);
        try testing.expectEqualStrings("--sep= ", x.argv[1]);
        try testing.expectEqualStrings("caf\u{e9} ", x.argv[2]);
    }
    try testing.expect(found);
}

test "terminal apps are listed from the data dirs and from PATH prefixes" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const root = try tmp.dir.realPathFileAlloc(io, ".", a);
    try tmp.dir.createDirPath(io, "data/applications");
    try tmp.dir.createDirPath(io, "prefix/bin");
    try tmp.dir.createDirPath(io, "prefix/share/applications");
    try tmp.dir.createDirPath(io, "empty");
    try tmp.dir.writeFile(io, .{ .sub_path = "data/applications/vim.desktop", .data = vim_entry });
    // Not a terminal app, and a terminal app with an escape sequence in its
    // Name, Comment and Exec.
    try tmp.dir.writeFile(io, .{
        .sub_path = "data/applications/gui.desktop",
        .data = "[Desktop Entry]\nType=Application\nName=Gui\nExec=gui\n",
    });
    try tmp.dir.writeFile(io, .{
        .sub_path = "data/applications/evil.desktop",
        .data = "[Desktop Entry]\nType=Application\nName=Ev\x1b[2Jil\x1b]0;x\x07\n" ++
            "Comment=\x1b[31mred\u{9b}\nExec=/bin/sh\nTerminal=true\n",
    });
    try tmp.dir.writeFile(io, .{
        .sub_path = "data/applications/escexec.desktop",
        .data = "[Desktop Entry]\nType=Application\nName=Esc\nExec=\"a\x1b[2J\"\nTerminal=true\n",
    });
    // Found only through the prefix of a directory on PATH.
    try tmp.dir.writeFile(io, .{
        .sub_path = "prefix/share/applications/btop.desktop",
        .data = "[Desktop Entry]\nType=Application\nName=btop\nExec=/bin/sh\nTerminal=true\n",
    });

    const data = try std.fmt.allocPrintSentinel(a, "XDG_DATA_HOME={s}/empty", .{root}, 0);
    const dirs = try std.fmt.allocPrintSentinel(a, "XDG_DATA_DIRS={s}/data", .{root}, 0);
    const env = [_:null]?[*:0]const u8{ data, dirs };
    const environ: std.process.Environ = .{ .block = .{ .slice = &env } };
    const path = try std.fmt.allocPrint(a, "{s}/prefix/bin", .{root});

    const apps = try load(a, io, .{ .environ = environ, .path = path });
    try testing.expectEqual(@as(usize, 3), apps.len);
    var seen: [3]bool = @splat(false);
    for (apps) |x| {
        for (x.name) |ch| try testing.expect(ch >= 0x20 and ch != 0x7f);
        if (x.description) |d| for (d) |ch| try testing.expect(ch >= 0x20 and ch != 0x7f);
        if (std.mem.eql(u8, x.name, "Vim")) {
            seen[0] = true;
            try testing.expectEqualStrings("Edit text", x.description.?);
            try testing.expectEqualStrings("/bin/sh", x.argv[0]);
            try testing.expectEqual(@as(usize, 1), x.argv.len);
            try testing.expectEqualStrings("/srv", x.entry.cwd.?);
            try testing.expectEqualStrings("editor", x.keywords[0]);
        } else if (std.mem.eql(u8, x.name, "btop")) {
            seen[1] = true;
        } else if (std.mem.eql(u8, x.name, "Ev[2Jil]0;x")) {
            seen[2] = true;
            try testing.expectEqualStrings("[31mred", x.description.?);
        }
    }
    try testing.expectEqualSlices(bool, &.{ true, true, true }, &seen);
}
