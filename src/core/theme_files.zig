//! User themes: `themes/<name>.json` in the venomx config directory
//! (`$XDG_CONFIG_HOME/venomx/themes/`). A file holds a theme's public
//! names, every key optional, over the theme it `inherits` (a built-in or
//! another user theme; without one, the built-in of its `kind`):
//!
//!     { "inherits": "trve", "kind": "dark",
//!       "roles": { "accent": "#ff8800" }, "hues": { "purple": "#aa00ff" },
//!       "ansi": [ 16 × "#rrggbb" ],
//!       "chrome": { "float_border": "single", "focus_border": "light" } }
//!
//! A built-in's name wins over a file of the same name. Files are read with
//! the config layer's strict JSON codec; venom-term gets the resolved
//! colours as data (`Theme.fromJson`).

const std = @import("std");
const cfg_json = @import("cfg").json;
const sys = @import("sys");
const term = @import("venom-term");
const chrome_theme = @import("theme.zig");
const theme = term.theme;
const Allocator = std.mem.Allocator;

pub const max_bytes = 64 * 1024;
/// How many user files one `inherits` chain may pass through.
pub const max_depth = 8;

/// The error `config check` and `config reload` give for a theme that does
/// not load.
pub const config_errors = [_]@import("cfg").ErrorCode{
    .{
        .code = "invalid_params.theme_file",
        .summary = "theme.dark or theme.light names no built-in theme and no readable theme " ++
            "file, or the theme file (path) is invalid at key",
    },
};

const File = struct {
    inherits: ?[]const u8 = null,
    kind: ?theme.Kind = null,
    roles: cfg_json.StringMap = .{},
    hues: cfg_json.StringMap = .{},
    ansi: ?[]const []const u8 = null,
    chrome: struct {
        float_border: ?chrome_theme.FloatBorder = null,
        focus_border: ?chrome_theme.FocusBorder = null,
    } = .{},
};

/// Why a theme did not load.
pub const Failure = struct {
    /// The theme whose file failed.
    theme: []const u8 = "",
    /// That file, or where it would be.
    path: ?[]const u8 = null,
    /// The key path in the file (`roles.accent`); empty for the whole file.
    key: []const u8 = "",
    /// 1-based position of the key; 0 when not known.
    line: usize = 0,
    column: usize = 0,
    why: []const u8 = "",
};

pub const Loaded = struct {
    theme: theme.Theme,
    float_border: chrome_theme.FloatBorder = .rounded,
    focus_border: chrome_theme.FocusBorder = .heavy,
};

pub const Error = error{ OutOfMemory, BadTheme };

/// The theme called `name`: a built-in, else the file `<dir>/<name>.json`
/// over what it inherits. `dir` null: built-ins only. Everything, the
/// theme's name and the failure included, is in `arena`. A theme that does
/// not load fails `BadTheme` and fills `failure`.
pub fn load(
    arena: Allocator,
    io: std.Io,
    dir: ?[]const u8,
    name: []const u8,
    failure: *Failure,
) Error!Loaded {
    _ = io;
    var files: [max_depth]File = undefined;
    var names: [max_depth][]const u8 = undefined;
    var n: usize = 0;
    var current = name;
    // From the named theme down its `inherits` chain to a built-in.
    while (theme.byName(current) == null) : (n += 1) {
        for (names[0..n]) |seen| if (std.mem.eql(u8, seen, current))
            return fail(
                failure,
                names[n - 1],
                try pathOf(arena, dir, names[n - 1]),
                "inherits",
                "the inherits chain loops",
            );
        if (n == max_depth)
            return fail(
                failure,
                names[n - 1],
                try pathOf(arena, dir, names[n - 1]),
                "inherits",
                "the inherits chain is more than 8 files deep",
            );
        if (!chrome_theme.validName(current)) {
            if (n == 0)
                return fail(
                    failure,
                    current,
                    null,
                    "",
                    "not a theme name (1 to 64 letters, digits, - and _)",
                );
            return fail(
                failure,
                names[n - 1],
                try pathOf(arena, dir, names[n - 1]),
                "inherits",
                "not a theme name",
            );
        }
        const path = try pathOf(arena, dir, current);
        const text = read(arena, path) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            const why = if (err == error.FileNotFound)
                "no built-in theme and no theme file of that name"
            else
                "the theme file cannot be read";
            if (n == 0) return fail(failure, current, if (path.len == 0) null else path, "", why);
            return fail(
                failure,
                names[n - 1],
                try pathOf(arena, dir, names[n - 1]),
                "inherits",
                why,
            );
        };
        files[n] = try parse(arena, text, current, path, failure);
        names[n] = current;
        current = files[n].inherits orelse if (files[n].kind == .light) "bone" else "trve";
    }

    // The built-in, then each file from the innermost out: an outer file's
    // keys replace an inner one's.
    var roles: std.json.ObjectMap = .empty;

    var hues: std.json.ObjectMap = .empty;
    var colours: std.json.ObjectMap = .empty;
    var out: Loaded = .{ .theme = undefined };
    try colours.put(arena, "inherits", .{ .string = current });
    var i = n;
    while (i > 0) {
        i -= 1;
        const f = files[i];
        if (f.kind) |k| try colours.put(arena, "kind", .{ .string = @tagName(k) });
        for (f.roles.entries) |e| try roles.put(arena, e.name, .{ .string = e.value });
        for (f.hues.entries) |e| try hues.put(arena, e.name, .{ .string = e.value });
        if (f.ansi) |ansi| {
            var items: std.json.Array = .init(arena);
            for (ansi) |x| try items.append(.{ .string = x });
            try colours.put(arena, "ansi", .{ .array = items });
        }
        if (f.chrome.float_border) |b| out.float_border = b;
        if (f.chrome.focus_border) |b| out.focus_border = b;
    }

    try colours.put(arena, "roles", .{ .object = roles });
    try colours.put(arena, "hues", .{ .object = hues });
    const text = try std.json.Stringify.valueAlloc(arena, std.json.Value{ .object = colours }, .{});
    // `parse` checked every name and colour.
    out.theme = theme.Theme.fromJson(
        arena,
        text,
        try arena.dupe(u8, name),
    ) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return fail(
            failure,
            name,
            try pathOf(arena, dir, name),
            "",
            "the theme is invalid",
        ),
    };

    return out;
}

/// One theme file, its roles, hues and colours checked.
fn parse(
    arena: Allocator,
    text: []const u8,
    name: []const u8,
    path: []const u8,
    failure: *Failure,
) Error!File {
    var diag: cfg_json.Diagnostic = .{};
    const f = cfg_json.parse(File, arena, text, &diag) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        var why: std.Io.Writer.Allocating = .init(arena);
        diag.reason(&why.writer) catch return error.OutOfMemory;
        failure.* = .{
            .theme = name,
            .path = path,
            .key = try arena.dupe(u8, diag.key),
            .line = diag.line,
            .column = diag.column,
            .why = why.written(),
        };
        return error.BadTheme;
    };

    inline for (.{ .{ "roles", theme.Roles }, .{ "hues", theme.Hues } }) |group| {
        for (@field(f, group[0]).entries) |e| {
            const key = try std.fmt.allocPrint(arena, group[0] ++ ".{s}", .{e.name});
            if (!hasField(group[1], e.name))
                return fail(
                    failure,
                    name,
                    path,
                    key,
                    "unknown " ++ group[0][0 .. group[0].len - 1],
                );
            if (theme.parseColor(e.value) == null)
                return fail(failure, name, path, key, "expected a colour #rrggbb");
        }
    }

    if (f.ansi) |ansi| {
        if (ansi.len != 16) return fail(failure, name, path, "ansi", "expected 16 colours");
        for (ansi, 0..) |x, i| if (theme.parseColor(x) == null)
            return fail(
                failure,
                name,
                path,
                try std.fmt.allocPrint(arena, "ansi.{d}", .{i}),
                "expected a colour #rrggbb",
            );
    }

    return f;
}

fn hasField(comptime T: type, name: []const u8) bool {
    inline for (@typeInfo(T).@"struct".field_names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

fn fail(
    failure: *Failure,
    name: []const u8,
    path: ?[]const u8,
    key: []const u8,
    why: []const u8,
) error{BadTheme} {
    failure.* = .{ .theme = name, .path = path, .key = key, .why = why };
    return error.BadTheme;
}

fn pathOf(arena: Allocator, dir: ?[]const u8, name: []const u8) Error![]const u8 {
    const d = dir orelse return "";
    return std.fmt.allocPrint(arena, "{s}/{s}.json", .{ d, name });
}

fn read(arena: Allocator, path: []const u8) ![]u8 {
    if (path.len == 0) return error.FileNotFound;
    const file = try sys.fs.openFile(sys.c.AT.FDCWD, path, .{ .follow_symlinks = true });
    defer file.close();
    return file.readAlloc(arena, max_bytes);
}

/// The themes `dir` holds beside the built-ins: built-ins first, then the
/// files by name. A file that does not load has no kind and says why.
pub const Listed = struct {
    name: []const u8,
    kind: ?theme.Kind = null,
    source: enum { builtin, user },
    @"error": ?[]const u8 = null,
};

pub fn list(arena: Allocator, io: std.Io, dir: ?[]const u8) Error![]Listed {
    var out: std.ArrayList(Listed) = .empty;
    for (theme.builtins) |t| try out.append(
        arena,
        .{ .name = t.name, .kind = t.kind, .source = .builtin },
    );

    const d = dir orelse return out.items;
    var found: std.ArrayList([]const u8) = .empty;
    var handle = std.Io.Dir.cwd().openDir(io, d, .{ .iterate = true }) catch return out.items;
    defer handle.close(io);
    var it = handle.iterate();
    while (it.next(io) catch null) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
        const stem = entry.name[0 .. entry.name.len - ".json".len];
        if (!chrome_theme.validName(stem) or theme.byName(stem) != null) continue;
        try found.append(arena, try arena.dupe(u8, stem));
    }

    std.mem.sort([]const u8, found.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.less);

    for (found.items) |stem| {
        var failure: Failure = .{};
        if (load(arena, io, d, stem, &failure)) |l| {
            try out.append(arena, .{ .name = stem, .kind = l.theme.kind, .source = .user });
        } else |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            try out.append(arena, .{ .name = stem, .source = .user, .@"error" = failure.why });
        }
    }

    return out.items;
}

const testing = std.testing;

extern "c" fn mkfifoat(dir: sys.c.fd_t, path: [*:0]const u8, mode: sys.c.mode_t) c_int;

fn testDir(tmp: *std.testing.TmpDir) ![:0]u8 {
    return tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
}

test "a short file inherits a built-in, and a file can inherit another file" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try testDir(&tmp);
    defer testing.allocator.free(dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "warm.json", .data =
        \\{ "inherits": "trve", "roles": { "accent": "#ff8800" }, "chrome": { "float_border": "single" } }
    });

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "warmer.json", .data =
        \\{ "inherits": "warm", "roles": { "border": "#333333" }, "chrome": { "focus_border": "light" } }
    });

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "pale.json", .data =
        \\{ "kind": "light" }
    });

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failure: Failure = .{};
    const l = try load(arena.allocator(), testing.io, dir, "warmer", &failure);
    try testing.expectEqualStrings("warmer", l.theme.name);
    try testing.expectEqual(theme.Kind.dark, l.theme.kind);
    try testing.expectEqual([3]u8{ 0xff, 0x88, 0x00 }, l.theme.roles.accent.rgb);
    try testing.expectEqual([3]u8{ 0x33, 0x33, 0x33 }, l.theme.roles.border.rgb);
    try testing.expectEqual(theme.trve.roles.bg, l.theme.roles.bg);
    try testing.expectEqual(chrome_theme.FloatBorder.single, l.float_border);
    try testing.expectEqual(chrome_theme.FocusBorder.light, l.focus_border);
    // No inherits: the built-in of its kind.
    try testing.expectEqual(
        theme.bone.roles.bg,
        (try load(arena.allocator(), testing.io, dir, "pale", &failure)).theme.roles.bg,
    );

    // A built-in needs no directory.
    try testing.expectEqualStrings(
        "bone",
        (try load(arena.allocator(), testing.io, null, "bone", &failure)).theme.name,
    );
}

test "a bad theme names its file, key and reason" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try testDir(&tmp);
    defer testing.allocator.free(dir);
    const Case = struct { file: []const u8, key: []const u8, why: []const u8 };
    const cases = [_]Case{
        .{
            .file = "{ \"roles\": { \"accent\": \"#ff88\" } }",
            .key = "roles.accent",
            .why = "expected a colour #rrggbb",
        },
        .{
            .file = "{ \"hues\": { \"pink\": \"#ff88aa\" } }",
            .key = "hues.pink",
            .why = "unknown hue",
        },
        .{ .file = "{ \"ansi\": [\"#000000\"] }", .key = "ansi", .why = "expected 16 colours" },
        .{
            .file = "{ \"chrome\": { \"float_border\": \"heavy\" } }",
            .key = "chrome.float_border",
            .why = "expected one of rounded, single",
        },
        .{ .file = "{ \"colour\": 1 }", .key = "colour", .why = "unknown key" },
        .{
            .file = "{ \"inherits\": \"nope\" }",
            .key = "inherits",
            .why = "no built-in theme and no theme file of that name",
        },
        .{
            .file = "{ \"inherits\": \"bad\" }",
            .key = "inherits",
            .why = "the inherits chain loops",
        },
    };

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    for (cases) |case| {
        try tmp.dir.writeFile(testing.io, .{ .sub_path = "bad.json", .data = case.file });
        var failure: Failure = .{};
        try testing.expectError(
            error.BadTheme,
            load(arena.allocator(), testing.io, dir, "bad", &failure),
        );
        try testing.expectEqualStrings("bad", failure.theme);
        try testing.expect(std.mem.endsWith(u8, failure.path.?, "/bad.json"));
        try testing.expectEqualStrings(case.key, failure.key);
        try testing.expectEqualStrings(case.why, failure.why);
    }

    var failure: Failure = .{};
    try testing.expectError(
        error.BadTheme,
        load(arena.allocator(), testing.io, dir, "missing", &failure),
    );

    try testing.expectEqualStrings("", failure.key);
}

test "the list has the built-ins, then the files by name" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try testDir(&tmp);
    defer testing.allocator.free(dir);
    try tmp.dir.writeFile(
        testing.io,
        .{ .sub_path = "zed.json", .data = "{ \"kind\": \"light\" }" },
    );
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "broken.json", .data = "{" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "trve.json", .data = "{}" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "notes.txt", .data = "" });
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const got = try list(arena.allocator(), testing.io, dir);
    const n = theme.builtins.len;
    try testing.expectEqual(n + 2, got.len);
    for (theme.builtins, got[0..n]) |t, entry| try testing.expectEqualStrings(t.name, entry.name);
    try testing.expectEqualStrings("broken", got[n].name);
    try testing.expect(got[n].kind == null and got[n].@"error" != null);
    try testing.expectEqualStrings("zed", got[n + 1].name);
    try testing.expectEqual(theme.Kind.light, got[n + 1].kind.?);
    try testing.expectEqual(n, (try list(arena.allocator(), testing.io, null)).len);
}

test "a FIFO theme is not loadable and is listed as an error" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try testDir(&tmp);
    defer testing.allocator.free(dir);
    try testing.expectEqual(@as(c_int, 0), mkfifoat(tmp.dir.handle, "pipe.json", 0o600));

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failure: Failure = .{};
    try testing.expectError(
        error.BadTheme,
        load(arena.allocator(), testing.io, dir, "pipe", &failure),
    );
    try testing.expectEqualStrings("the theme file cannot be read", failure.why);

    const got = try list(arena.allocator(), testing.io, dir);
    var found: ?Listed = null;
    for (got) |entry| {
        if (std.mem.eql(u8, entry.name, "pipe")) found = entry;
    }
    try testing.expect(found != null);
    try testing.expect(found.?.kind == null);
    try testing.expectEqualStrings("the theme file cannot be read", found.?.@"error".?);
}

test "a symlinked theme file loads and lists with its kind; a link to a FIFO does not" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try testDir(&tmp);
    defer testing.allocator.free(dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "real.json", .data = "{\"kind\":\"light\"}" });
    try tmp.dir.symLink(testing.io, "real.json", "linked.json", .{});
    try testing.expectEqual(@as(c_int, 0), mkfifoat(tmp.dir.handle, "pipe", 0o600));
    try tmp.dir.symLink(testing.io, "pipe", "bad.json", .{});

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failure: Failure = .{};
    _ = try load(arena.allocator(), testing.io, dir, "linked", &failure);
    try testing.expectError(
        error.BadTheme,
        load(arena.allocator(), testing.io, dir, "bad", &failure),
    );

    for (try list(arena.allocator(), testing.io, dir)) |entry| {
        if (std.mem.eql(u8, entry.name, "linked")) {
            try testing.expectEqual(theme.Kind.light, entry.kind.?);
            try testing.expect(entry.@"error" == null);
        }
        if (std.mem.eql(u8, entry.name, "bad")) try testing.expect(entry.@"error" != null);
    }
}

test "a theme file's bg_pane sets the ground inside frames and the OSC 11 answer" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try testDir(&tmp);
    defer testing.allocator.free(dir);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "flat.json", .data =
        \\{ "inherits": "trve", "roles": { "bg_pane": "#141414" } }
    });

    try tmp.dir.writeFile(testing.io, .{ .sub_path = "keep.json", .data =
        \\{ "inherits": "trve", "roles": { "bg_raised": "#202020" } }
    });

    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var failure: Failure = .{};
    const flat = try load(arena.allocator(), testing.io, dir, "flat", &failure);
    try testing.expectEqual([3]u8{ 0x14, 0x14, 0x14 }, flat.theme.roles.pane().rgb);
    try testing.expectEqual([3]u8{ 0x14, 0x14, 0x14 }, chrome_theme.paneColors(&flat.theme).bg.?);
    // A file that leaves bg_pane alone keeps its base theme's.
    const keep = try load(arena.allocator(), testing.io, dir, "keep", &failure);
    try testing.expectEqual(theme.trve.roles.pane(), keep.theme.roles.pane());
    try testing.expectEqual([3]u8{ 0, 0, 0 }, chrome_theme.paneColors(&keep.theme).bg.?);
}
