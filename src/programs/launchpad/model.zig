//! The launchpad (`venomx launchpad`): what it lists and in which order.
//! Its items are the config's `launchpad.entries`, the terminal apps of the
//! installed desktop entries (`desktop.zig`) and a small catalogue of known
//! terminal apps (a data file, `catalogue.zig`), listed only when their
//! program is on PATH, in that order of precedence; the run mode lists PATH's programs. A query
//! ranks them with the fuzzy matcher over name, keywords and program, plus
//! a boost for apps launched often and lately (the launch history); an
//! empty query lists by that history, then in config order. Pure but for
//! the PATH lookup: the local commands and the popup share it.

const std = @import("std");
const cfg = @import("cfg");
const fuzzy = @import("../../core/root.zig").fuzzy;
const History = @import("history.zig").History;
pub const catalogue = @import("catalogue.zig");
pub const desktop = @import("desktop.zig");

pub const max_entries = 256;
pub const max_name = 128;
pub const max_arg = 4096;
pub const max_icon = 16;

pub const Source = enum { entries, recent, desktop, catalogue };
pub const Layer = enum { tile, float };
const OnExit = @import("../../core/root.zig").pane_policy.OnExit;
const Restore = @import("../../core/root.zig").pane_policy.Restore;

/// One app to launch: exactly one of `argv` (run directly) or `cmd` (run
/// as `/bin/sh -c`).
pub const Entry = struct {
    /// Shown, matched, and the id `launchpad run` takes; unique.
    name: []const u8 = "",
    argv: ?[]const []const u8 = null,
    cmd: ?[]const u8 = null,
    description: ?[]const u8 = null,
    /// More words a query matches.
    keywords: []const []const u8 = &.{},
    /// The glyph the top line shows for a pane running this app: a few
    /// characters, no control characters.
    icon: ?[]const u8 = null,
    /// `focused`, `session`, `home` or a path (absolute, `~` or `~/...`);
    /// default: `launchpad.cwd`.
    cwd: ?[]const u8 = null,
    env: cfg.StringMap = .{},
    tags: cfg.StringMap = .{},
    layer: ?Layer = null,
    /// Float preset `<namespace>.<name>`.
    float: ?[]const u8 = null,
    /// Workspace number or name in the session.
    workspace: ?[]const u8 = null,
    /// Default: `launchpad.on_exit`.
    on_exit: ?OnExit = null,
    restore: ?Restore = null,
};

const all_sources = [_]Source{ .entries, .recent, .desktop, .catalogue };

/// The `launchpad` config key.
pub const Config = struct {
    /// What is listed: config entries, the history's ranking, the terminal
    /// apps of the desktop entries, the catalogue.
    sources: []const Source = &all_sources,
    /// Where an entry without its own cwd starts.
    cwd: []const u8 = "focused",
    on_exit: OnExit = .keep_failed,
    /// Launch records kept, most recent first; 0 keeps none.
    history: u32 = 500,
    /// Project folders for the folder mode (globs allowed in the last part).
    folders: []const []const u8 = &.{},
    entries: []const Entry = &.{},

    pub fn has(self: Config, s: Source) bool {
        return std.mem.indexOfScalar(Source, self.sources, s) != null;
    }

    /// The key of the first invalid value, or null.
    pub fn failure(self: Config) ?[]const u8 {
        if (!validCwd(self.cwd)) return "launchpad.cwd";
        if (self.history > 100_000) return "launchpad.history";
        for (self.folders) |f| if (!validPath(f)) return "launchpad.folders";
        if (self.entries.len > max_entries) return "launchpad.entries";
        for (self.entries, 0..) |e, i| {
            if (!entryValid(e)) return "launchpad.entries";
            for (self.entries[0..i]) |other| if (std.mem.eql(
                u8,
                other.name,
                e.name,
            )) return "launchpad.entries";
        }
        return null;
    }
};

fn entryValid(e: Entry) bool {
    if (!validName(e.name)) return false;
    if ((e.argv == null) == (e.cmd == null)) return false;
    if (e.argv) |argv| if (!validArgv(argv)) return false;
    if (e.cmd) |cmd| if (cmd.len == 0 or !clean(cmd)) return false;
    if (e.cwd) |x| if (!validCwd(x)) return false;
    if (e.float) |x| if (std.mem.indexOfScalar(u8, x, '.') == null or !clean(x)) return false;
    if (e.workspace) |x| if (x.len == 0 or !clean(x)) return false;
    for (e.keywords) |x| if (!clean(x)) return false;
    if (e.icon) |x| if (!validIcon(x)) return false;
    for (e.env.entries) |x| if (x.name.len == 0 or
        std.mem.indexOfScalar(u8, x.name, '=') != null or
        !clean(x.name) or
        !clean(x.value)) return false;
    return true;
}

pub fn validArgv(argv: []const []const u8) bool {
    if (argv.len == 0 or argv.len > 256) return false;
    for (argv) |x| if (x.len == 0 or !clean(x)) return false;
    return true;
}

pub fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > max_name) return false;
    if (!std.unicode.utf8ValidateSlice(name)) return false;
    for (name) |ch| if (ch < 0x20 or ch == 0x7f) return false;
    return true;
}

/// An icon is at most `max_icon` bytes of valid UTF-8 with no control
/// character (C0, DEL or C1), so it cannot carry an escape sequence.
pub fn validIcon(icon: []const u8) bool {
    if (icon.len == 0 or icon.len > max_icon) return false;
    var it = (std.unicode.Utf8View.init(icon) catch return false).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp < 0x20 or (cp >= 0x7f and cp <= 0x9f)) return false;
    }
    return true;
}

pub fn clean(s: []const u8) bool {
    return s.len <= max_arg and std.mem.indexOfScalar(u8, s, 0) == null;
}

fn validPath(p: []const u8) bool {
    if (p.len == 0 or !clean(p)) return false;
    return p[0] == '/' or std.mem.eql(u8, p, "~") or std.mem.startsWith(u8, p, "~/");
}

fn validCwd(x: []const u8) bool {
    return std.mem.eql(u8, x, "focused") or
        std.mem.eql(u8, x, "session") or
        std.mem.eql(u8, x, "home") or
        validPath(x);
}

pub const Kind = enum { entry, desktop, catalogue };

/// A listed app.
pub const Item = struct {
    /// The id `launchpad run` takes: the name.
    id: []const u8,
    kind: Kind,
    /// What runs: the entry's argv, or `/bin/sh -c cmd`.
    argv: []const []const u8,
    description: ?[]const u8 = null,
    keywords: []const []const u8 = &.{},
    /// Its program was found (a `cmd` entry always counts).
    installed: bool = true,
    /// The config entry, or the one a desktop item runs as; null for a
    /// catalogue item.
    entry: ?*const Entry = null,
    /// A desktop item's `Exec`, which `desktop.argvIn` expands for a folder.
    exec: ?[]const u8 = null,
};

/// The items `config` lists, entries first, in config order, then the
/// terminal apps of the desktop entries (`apps`) that no earlier item names,
/// then the apps of `known` (the catalogue) whose program is on `path` (the
/// caller's PATH) and that no item names or runs. Caller owns the slice
/// (allocated with `a`); items borrow `config`, `apps` and `known`.
pub fn items(
    a: std.mem.Allocator,
    config: *const Config,
    apps: []const desktop.App,
    known: []const catalogue.App,
    path: []const u8,
) ![]Item {
    var out: std.ArrayList(Item) = .empty;
    errdefer out.deinit(a);
    if (config.has(.entries)) for (config.entries) |*e| {
        const argv: []const []const u8 = if (e.argv) |x|
            x
        else
            try a.dupe([]const u8, &.{ "/bin/sh", "-c", e.cmd.? });
        try out.append(
            a,
            .{
                .id = e.name,
                .kind = .entry,
                .argv = argv,
                .description = e.description,
                .keywords = e.keywords,
                .installed = e.cmd != null or onPath(argv[0], path),
                .entry = e,
            },
        );
    };

    if (config.has(.desktop)) for (apps) |*x| {
        if (find(out.items, x.name) != null) continue;
        try out.append(
            a,
            .{
                .id = x.name,
                .kind = .desktop,
                .argv = x.argv,
                .description = x.description,
                .keywords = x.keywords,
                .entry = &x.entry,
                .exec = x.exec,
            },
        );
    };

    if (config.has(.catalogue)) for (known) |*k| {
        if (find(out.items, k.name) != null) continue;
        const argv = k.command();
        if (config.has(.desktop) and runsProgram(apps, argv[0])) continue;
        if (!onPath(argv[0], path)) continue;
        try out.append(
            a,
            .{
                .id = k.name,
                .kind = .catalogue,
                .argv = argv,
                .description = k.description,
                .keywords = k.keywords,
            },
        );
    };

    return out.toOwnedSlice(a);
}

/// Whether a desktop app (listed or hidden behind an entry of the same name)
/// runs `program`, compared by basename, so the catalogue does not list the
/// same app twice under another name.
fn runsProgram(apps: []const desktop.App, program: []const u8) bool {
    const base = std.fs.path.basename(program);
    for (apps) |x| {
        const app_program = unwrappedProgram(x.argv) orelse continue;
        if (std.mem.eql(u8, app_program, base)) return true;
    }
    return false;
}

/// The basename of the program an app runs, looking through a leading `env`
/// with its options and VAR=value words. Null when no program is named (only
/// options or assignments follow `env`, or `env -S`), and for a generic shell,
/// which says nothing about the app it starts.
fn unwrappedProgram(argv: []const []const u8) ?[]const u8 {
    if (argv.len == 0) return null;
    var name = std.fs.path.basename(argv[0]);
    if (std.mem.eql(u8, name, "env")) {
        var i: usize = 1;
        name = while (i < argv.len) : (i += 1) {
            const arg = argv[i];
            if (std.mem.eql(u8, arg, "--")) {
                i += 1;
                break if (i < argv.len) std.fs.path.basename(argv[i]) else return null;
            }
            if (std.mem.startsWith(u8, arg, "--")) {
                if (std.mem.eql(u8, arg, "--split-string") or std.mem.startsWith(u8, arg, "--split-string=")) return null;
                if (std.mem.eql(u8, arg, "--unset") or std.mem.eql(u8, arg, "--chdir")) i += 1;
                continue;
            }
            if (arg.len > 1 and arg[0] == '-') {
                // Short options may be bundled; one that takes a value
                // either ends the word or takes the next word.
                for (arg[1..], 0..) |c, k| switch (c) {
                    'S' => return null,
                    'u', 'C', 'P' => {
                        if (k + 2 == arg.len) i += 1;
                        break;
                    },
                    else => {},
                };
                continue;
            }
            if (std.mem.indexOfScalar(u8, arg, '=') != null) continue;
            break std.fs.path.basename(arg);
        } else return null;
    }
    for ([_][]const u8{ "sh", "bash", "dash", "zsh", "fish", "ksh" }) |shell|
        if (std.mem.eql(u8, name, shell)) return null;
    return name;
}

pub fn find(list: []const Item, id: []const u8) ?*const Item {
    for (list) |*x| if (std.mem.eql(u8, x.id, id)) return x;
    return null;
}

/// Whether `program` names an executable: a path with a slash as it is,
/// else in a directory of `path`.
pub fn onPath(program: []const u8, path: []const u8) bool {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (std.mem.indexOfScalar(u8, program, '/') != null) return executable(&buf, program);
    var dirs = std.mem.tokenizeScalar(u8, path, ':');
    while (dirs.next()) |dir| {
        const full = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, program }) catch continue;
        if (executable(&buf, full)) return true;
    }
    return false;
}

fn executable(buf: *[std.fs.max_path_bytes]u8, file: []const u8) bool {
    if (file.len >= buf.len) return false;
    if (file.ptr != buf) @memcpy(buf[0..file.len], file);
    buf[file.len] = 0;
    return std.c.access(buf[0..file.len :0], std.c.X_OK) == 0;
}

/// The executables in the directories of `path` (the run mode's list),
/// by name, each once (the first directory wins, as the shell picks).
/// Allocated with `a` (an arena).
pub fn programs(a: std.mem.Allocator, io: std.Io, path: []const u8) ![]const []const u8 {
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var out: std.ArrayList([]const u8) = .empty;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    var dirs = std.mem.tokenizeScalar(u8, path, ':');
    while (dirs.next()) |dir| {
        if (dir[0] != '/') continue;
        var handle = std.Io.Dir.cwd().openDir(io, dir, .{ .iterate = true }) catch continue;
        defer handle.close(io);
        var it = handle.iterate();
        while (it.next(io) catch null) |entry| {
            if (entry.kind != .file and entry.kind != .sym_link and entry.kind != .unknown)
                continue;
            if (seen.contains(entry.name)) continue;
            const full = std.fmt.bufPrint(&buf, "{s}/{s}", .{ dir, entry.name }) catch continue;
            if (!executable(&buf, full)) continue;
            const name = try a.dupe(u8, entry.name);
            try seen.put(a, name, {});
            try out.append(a, name);
        }
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);
    return out.items;
}

/// The program names matching `word`, best first: the exact name, then by
/// fuzzy score, then shorter, then by name; all of them, in order, for an
/// empty word. Indexes into `names`; caller owns the slice.
pub fn rankPrograms(a: std.mem.Allocator, names: []const []const u8, word: []const u8) ![]usize {
    if (word.len == 0) {
        const all = try a.alloc(usize, names.len);
        for (all, 0..) |*x, i| x.* = i;
        return all;
    }
    var out: std.ArrayList(Ranked) = .empty;
    defer out.deinit(a);
    for (names, 0..) |name, i| {
        const s = fuzzy.score(name, word) orelse continue;
        try out.append(
            a,
            .{ .index = i, .score = if (std.mem.eql(u8, name, word)) std.math.maxInt(i32) else s },
        );
    }
    const Ctx = struct { names: []const []const u8 };
    std.sort.pdq(Ranked, out.items, Ctx{ .names = names }, struct {
        fn lt(ctx: Ctx, x: Ranked, y: Ranked) bool {
            if (x.score != y.score) return x.score > y.score;
            const xn = ctx.names[x.index];
            const yn = ctx.names[y.index];
            if (xn.len != yn.len) return xn.len < yn.len;
            return x.index < y.index;
        }
    }.lt);
    const idx = try a.alloc(usize, out.items.len);
    for (out.items, idx) |r, *x| x.* = r.index;
    return idx;
}

/// A run-mode command line: the text after `$`, trimmed, and its first
/// word (the program it names).
pub const Command = struct {
    text: []const u8,
    word: []const u8,
    /// What follows the first word, with its leading space.
    rest: []const u8,

    pub fn of(raw: []const u8) Command {
        const text = std.mem.trim(u8, raw, " \t");
        const end = std.mem.indexOfAny(u8, text, " \t") orelse text.len;
        return .{ .text = text, .word = text[0..end], .rest = text[end..] };
    }
};

pub const Ranked = struct { index: usize, score: i32 };

/// The frecency boost added to a query's score.
pub fn boost(frecency: u32) i32 {
    return @intCast(@min(frecency, 400) / 2);
}

/// The items matching `query`, best first: installed before not, then by
/// score (fuzzy match plus the history's boost when `history` is given),
/// then list order. Caller owns the slice.
pub fn rank(
    a: std.mem.Allocator,
    list: []const Item,
    history: ?*const History,
    now: i64,
    query: []const u8,
) ![]Ranked {
    var out: std.ArrayList(Ranked) = .empty;
    errdefer out.deinit(a);
    var fields: std.ArrayList([]const u8) = .empty;
    defer fields.deinit(a);
    for (list, 0..) |x, i| {
        fields.clearRetainingCapacity();
        try fields.append(a, x.id);
        try fields.appendSlice(a, x.keywords);
        if (x.entry == null or x.entry.?.argv != null)
            try fields.append(a, std.fs.path.basename(x.argv[0]));
        var s = fuzzy.scoreFields(fields.items, query) orelse continue;
        if (history) |h| if (x.installed) {
            s += boost(h.frecency(x.id, now));
        };
        try out.append(a, .{ .index = i, .score = s });
    }
    const Ctx = struct { list: []const Item };
    std.sort.insertion(Ranked, out.items, Ctx{ .list = list }, struct {
        fn lt(ctx: Ctx, x: Ranked, y: Ranked) bool {
            const xi = ctx.list[x.index].installed;
            const yi = ctx.list[y.index].installed;
            if (xi != yi) return xi;
            if (x.score != y.score) return x.score > y.score;
            return x.index < y.index;
        }
    }.lt);
    return out.toOwnedSlice(a);
}

/// What the cwd modes can resolve to: the focused pane's reported cwd, the
/// session's `root` tag, `$HOME`.
pub const Places = struct {
    focused: ?[]const u8 = null,
    root: ?[]const u8 = null,
    home: ?[]const u8 = null,
};

/// The directory an app starts in for cwd `mode` (`focused`, `session`,
/// `home` or a path), never the server's: `focused` falls back to the
/// session's root, then home; `session` to home. `~` expands to home.
/// Null when nothing resolves to an absolute path.
pub fn resolveCwd(a: std.mem.Allocator, mode: []const u8, at: Places) !?[]const u8 {
    const chain: []const ?[]const u8 = if (std.mem.eql(u8, mode, "focused"))
        &.{ at.focused, at.root, at.home }
    else if (std.mem.eql(u8, mode, "session"))
        &.{ at.root, at.home }
    else if (std.mem.eql(u8, mode, "home"))
        &.{at.home}
    else
        &.{mode};
    for (chain) |x| if (try expand(a, x orelse continue, at.home)) |dir| return dir;
    return null;
}

/// `~` and `~/...` under `home`; an absolute path as it is; else null.
pub fn expand(a: std.mem.Allocator, p: []const u8, home: ?[]const u8) !?[]const u8 {
    if (p.len > 0 and p[0] == '/') return p;
    const h = home orelse return null;
    if (h.len == 0 or h[0] != '/') return null;
    if (std.mem.eql(u8, p, "~")) return h;
    if (std.mem.startsWith(u8, p, "~/")) return try std.fs.path.join(a, &.{ h, p[2..] });
    return null;
}

const testing = std.testing;

fn testItems() [3]Item {
    return .{
        .{ .id = "lazygit", .kind = .entry, .argv = &.{"lazygit"}, .keywords = &.{"git"} },
        .{ .id = "api logs", .kind = .entry, .argv = &.{ "journalctl", "-fu", "api" } },
        .{ .id = "gone", .kind = .entry, .argv = &.{"gone"}, .installed = false },
    };
}

test "an empty query keeps config order, and the history moves a launch first" {
    const a = testing.allocator;
    const list = testItems();
    const plain = try rank(a, &list, null, 0, "");
    defer a.free(plain);
    try testing.expectEqual(@as(usize, 3), plain.len);
    try testing.expectEqual(@as(usize, 0), plain[0].index);
    try testing.expectEqual(@as(usize, 1), plain[1].index);
    var h: History = .{};
    defer h.deinit(a);
    try h.record(a, "api logs", 1000);
    try h.record(a, "gone", 1000);
    const ranked = try rank(a, &list, &h, 1000, "");
    defer a.free(ranked);
    try testing.expectEqual(@as(usize, 1), ranked[0].index);
    // Not installed stays last, history or not.
    try testing.expectEqual(@as(usize, 2), ranked[2].index);
}

test "a query matches name, keywords and program" {
    const a = testing.allocator;
    const list = testItems();
    const git = try rank(a, &list, null, 0, "git");
    defer a.free(git);
    try testing.expectEqual(@as(usize, 1), git.len);
    try testing.expectEqual(@as(usize, 0), git[0].index);
    const journal = try rank(a, &list, null, 0, "journal");
    defer a.free(journal);
    try testing.expectEqual(@as(usize, 1), journal[0].index);
}

test "cwd modes fall back and never leave a relative path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const at: Places = .{ .root = "/src/app", .home = "/home/u" };
    try testing.expectEqualStrings("/src/app", (try resolveCwd(a, "focused", at)).?);
    try testing.expectEqualStrings("/home/u", (try resolveCwd(a, "home", at)).?);
    try testing.expectEqualStrings("/home/u/notes", (try resolveCwd(a, "~/notes", at)).?);
    try testing.expectEqualStrings(
        "/x",
        (try resolveCwd(a, "focused", .{ .focused = "/x", .root = "/y" })).?,
    );
    try testing.expect((try resolveCwd(a, "session", .{})) == null);
}

test "the run mode ranks the exact program first, then shorter names" {
    const a = testing.allocator;
    const names = [_][]const u8{ "lsblk", "false", "ls", "lsof" };
    const r = try rankPrograms(a, &names, "ls");
    defer a.free(r);
    try testing.expectEqualSlices(usize, &.{ 2, 3, 0, 1 }, r);
    const cmd = Command.of("  ls -la ");
    try testing.expectEqualStrings("ls -la", cmd.text);
    try testing.expectEqualStrings("ls", cmd.word);
    try testing.expectEqualStrings(" -la", cmd.rest);
}

test "the catalogue lists its installed apps after the entries, and sources can drop it" {
    const a = testing.allocator;
    const known = [_]catalogue.App{
        .{ .name = "sh-app", .argv = &.{"/bin/sh"} },
        .{ .name = "missing-app" },
        .{ .name = "mine", .argv = &.{"/bin/sh"} },
    };
    const mine = [_]Entry{.{ .name = "mine", .cmd = "true" }};
    const on: Config = .{ .entries = &mine };
    const listed = try items(a, &on, &.{}, &known, "");
    defer a.free(listed);
    defer a.free(listed[0].argv);
    try testing.expectEqual(@as(usize, 2), listed.len);
    try testing.expectEqual(Kind.entry, listed[0].kind);
    try testing.expectEqualStrings("sh-app", listed[1].id);
    const off: Config = .{ .sources = &.{.entries} };
    const none = try items(a, &off, &.{}, &known, "");
    defer a.free(none);
    try testing.expectEqual(@as(usize, 0), none.len);
}

test "desktop apps rank between entries and the catalogue, which skips their programs" {
    const a = testing.allocator;
    const apps = [_]desktop.App{
        .{
            .name = "Btop++",
            .argv = &.{ "/usr/bin/env", "FOO=1", "/bin/ls" },
            .description = "monitor",
            .entry = .{ .name = "Btop++", .argv = &.{ "/usr/bin/env", "FOO=1", "/bin/ls" } },
        },
        .{ .name = "mine", .argv = &.{"/bin/ls"}, .entry = .{ .name = "mine" } },
    };
    const known = [_]catalogue.App{
        .{ .name = "btop", .argv = &.{"ls"} },
        .{ .name = "other", .argv = &.{"/bin/ls"} },
        .{ .name = "Btop++" },
    };
    const mine = [_]Entry{.{ .name = "mine", .cmd = "true" }};
    const on: Config = .{ .entries = &mine };
    const listed = try items(a, &on, &apps, &known, "");
    defer a.free(listed);
    defer a.free(listed[0].argv);
    try testing.expectEqual(@as(usize, 2), listed.len);
    try testing.expectEqual(Kind.entry, listed[0].kind);
    try testing.expectEqualStrings("Btop++", listed[1].id);
    try testing.expectEqual(Kind.desktop, listed[1].kind);
    try testing.expectEqualStrings("monitor", listed[1].description.?);

    // Without `desktop` in the sources they are hidden, and the catalogue
    // lists the apps it knew.
    const hidden: Config = .{ .sources = &.{ .entries, .catalogue } };
    const without = try items(a, &hidden, &apps, &known, "/bin");
    defer a.free(without);
    try testing.expectEqual(@as(usize, 2), without.len);
    try testing.expectEqualStrings("btop", without[0].id);
    try testing.expectEqual(Kind.catalogue, without[0].kind);
}

test "a desktop app's program is found through env and its options" {
    const T = testing;
    const cases = [_]struct { argv: []const []const u8, want: ?[]const u8 }{
        .{ .argv = &.{ "env", "FOO=1", "htop" }, .want = "htop" },
        .{ .argv = &.{ "/usr/bin/env", "-i", "htop" }, .want = "htop" },
        .{ .argv = &.{ "env", "--", "htop" }, .want = "htop" },
        .{ .argv = &.{ "env", "-u", "NAME", "htop" }, .want = "htop" },
        .{ .argv = &.{ "env", "--unset", "NAME", "htop" }, .want = "htop" },
        .{ .argv = &.{ "env", "--unset=NAME", "htop" }, .want = "htop" },
        .{ .argv = &.{ "env", "-C", "/dir", "/usr/bin/htop" }, .want = "htop" },
        .{ .argv = &.{ "env", "-S", "x" }, .want = null },
        .{ .argv = &.{ "env", "--split-string=x" }, .want = null },
        .{ .argv = &.{ "env", "FOO=1" }, .want = null },
        .{ .argv = &.{"env"}, .want = null },
        .{ .argv = &.{"/bin/sh"}, .want = null },
        .{ .argv = &.{ "env", "sh" }, .want = null },
        .{ .argv = &.{"/usr/bin/htop"}, .want = "htop" },
        .{ .argv = &.{}, .want = null },
    };
    for (cases) |c| {
        const got = unwrappedProgram(c.argv);
        if (c.want) |w| {
            try T.expect(got != null);
            try T.expectEqualStrings(w, got.?);
        } else try T.expect(got == null);
    }
}

test "a wrapped or generic desktop app hides only the program it runs" {
    const wrapped = [_]desktop.App{
        .{ .name = "Top", .argv = &.{ "env", "FOO=1", "htop" }, .entry = .{ .name = "Top" } },
    };
    try testing.expect(runsProgram(&wrapped, "htop"));
    try testing.expect(!runsProgram(&wrapped, "env"));
    const bare = [_]desktop.App{
        .{ .name = "Environment", .argv = &.{"/usr/bin/env"}, .entry = .{ .name = "Environment" } },
        .{ .name = "Shell", .argv = &.{"/bin/sh"}, .entry = .{ .name = "Shell" } },
    };
    try testing.expect(!runsProgram(&bare, "env"));
    try testing.expect(!runsProgram(&bare, "sh"));
}

test "an entry needs exactly one of argv and cmd, and a unique name" {
    const one = [_]Entry{.{ .name = "a", .argv = &.{"a"} }};
    try testing.expect((Config{ .entries = &one }).failure() == null);
    const neither = [_]Entry{.{ .name = "a" }};
    const failed = (Config{ .entries = &neither }).failure().?;
    try testing.expectEqualStrings("launchpad.entries", failed);
    const both = [_]Entry{.{ .name = "a", .argv = &.{"a"}, .cmd = "a" }};
    try testing.expect((Config{ .entries = &both }).failure() != null);
    const twice = [_]Entry{ .{ .name = "a", .argv = &.{"a"} }, .{ .name = "a", .cmd = "b" } };
    try testing.expect((Config{ .entries = &twice }).failure() != null);
    try testing.expect((Config{ .cwd = "relative" }).failure() != null);
}

test "an icon is a short run of printable characters" {
    try testing.expect(validIcon("λ"));
    try testing.expect(validIcon("\u{f121}"));
    try testing.expect(!validIcon(""));
    try testing.expect(!validIcon("\x1b[31mx"));
    try testing.expect(!validIcon("a\x7f"));
    try testing.expect(!validIcon("a\u{9b}"));
    try testing.expect(!validIcon("\xff"));
    try testing.expect(!validIcon("0123456789abcdefg"));
    const bad = [_]Entry{.{ .name = "a", .argv = &.{"a"}, .icon = "\x1b" }};
    try testing.expect((Config{ .entries = &bad }).failure() != null);
    const good = [_]Entry{.{ .name = "a", .argv = &.{"a"}, .icon = "λ" }};
    try testing.expect((Config{ .entries = &good }).failure() == null);
}
