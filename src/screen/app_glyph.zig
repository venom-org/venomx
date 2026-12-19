//! The glyph of the app in a pane, for the top line's pane blocks. The
//! program a pane runs is looked up in this order, the first hit wins:
//!
//! 1. a launchpad entry of the config that runs it and has an `icon`;
//! 2. the installed desktop entry that starts it, by its categories;
//! 3. the launchpad catalogue's app of that program, by its categories.
//!
//! Everything here is untrusted text (a desktop file, the config, a
//! catalogue file): the one string that is drawn as it is, an entry's icon,
//! is stripped of control characters, so no escape sequence reaches the
//! terminal. Desktop files only ever contribute category names, which are
//! compared and never drawn.

const std = @import("std");
const xdg = @import("xdg");
const cfg = @import("cfg");
const term = @import("venom-term");
const core = @import("../core/root.zig");
const model = @import("../programs/launchpad/model.zig");
const catalogue = model.catalogue;
const edges = @import("pane_border.zig");
const text_width = term.widgets.text;

const Mode = core.app_glyphs.Mode;

/// The widest icon drawn, in cells.
const icon_cells = 2;
/// Desktop files read at most: a screen starts fast on a big system.
const max_desktop_files = 4096;

pub const AppGlyphs = struct {
    gpa: std.mem.Allocator,
    desktop: ?xdg.apps.Listing = null,
    catalogue_arena: ?std.heap.ArenaAllocator = null,
    catalogue: []const catalogue.App = &.{},
    entries_arena: ?std.heap.ArenaAllocator = null,
    entries: []const model.Entry = &.{},
    /// Where `load` reads from, set by `later`; null once loaded.
    pending: ?struct { io: std.Io, environ: std.process.Environ } = null,
    ticks: u8 = 0,

    /// Asks for `load` to run from `tick`, after the screen's first frame, so
    /// the scan never delays an attach.
    pub fn later(self: *AppGlyphs, io: std.Io, environ: std.process.Environ) void {
        self.pending = .{ .io = io, .environ = environ };
    }

    /// Called once per screen turn: loads what `later` asked for on the
    /// second turn. True when something was loaded (the top line may change).
    pub fn tick(self: *AppGlyphs) bool {
        const p = self.pending orelse return false;
        self.ticks +|= 1;
        if (self.ticks < 2) return false;
        self.pending = null;
        self.load(p.io, p.environ) catch |err| std.log.warn("app glyphs: {s}", .{@errorName(err)});
        return true;
    }

    pub fn deinit(self: *AppGlyphs) void {
        if (self.desktop) |*d| d.deinit();
        if (self.catalogue_arena) |*x| x.deinit();
        if (self.entries_arena) |*x| x.deinit();
        self.* = .{ .gpa = self.gpa };
    }

    /// Reads the installed desktop entries (the `applications/` directory of
    /// each XDG data dir) and the launchpad catalogue. What cannot be read
    /// leaves that source empty.
    pub fn load(
        self: *AppGlyphs,
        io: std.Io,
        environ: std.process.Environ,
    ) std.mem.Allocator.Error!void {
        const dirs = xdg.dataDirs(self.gpa, "applications", .{
            .environ = environ,
            .uid = 0,
        }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                std.log.warn("app glyphs: data dirs: {s}", .{@errorName(err)});
                return;
            },
        };
        defer xdg.freePaths(self.gpa, dirs);
        // A desktop scan that fails keeps the catalogue working.
        self.setDesktop(io, dirs) catch |err| {
            if (err == error.OutOfMemory) return err;
            std.log.warn("app glyphs: desktop entries: {s}", .{@errorName(err)});
        };

        var arena = std.heap.ArenaAllocator.init(self.gpa);
        errdefer arena.deinit();
        const loaded = catalogue.load(arena.allocator(), environ) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            std.log.warn("app glyphs: catalogue: {s}", .{@errorName(err)});
            arena.deinit();
            return;
        };
        switch (loaded) {
            .ok => |apps| {
                if (self.catalogue_arena) |*old| old.deinit();
                self.catalogue_arena = arena;
                self.catalogue = apps;
            },
            .failure => |why| {
                std.log.warn("app glyphs: catalogue: {s}", .{why});
                arena.deinit();
            },
        }
    }

    /// Lists the desktop entries under `dirs`, replacing what was listed.
    pub fn setDesktop(
        self: *AppGlyphs,
        io: std.Io,
        dirs: []const []const u8,
    ) std.mem.Allocator.Error!void {
        const listing = try xdg.apps.scan(self.gpa, io, dirs, .{
            .limits = .{ .max_files = max_desktop_files },
        });
        if (self.desktop) |*old| old.deinit();
        self.desktop = listing;
    }

    /// The `launchpad` config section's entries (their icons); a section that
    /// does not parse keeps what was there.
    pub fn setEntries(self: *AppGlyphs, content: []const u8) std.mem.Allocator.Error!void {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        errdefer arena.deinit();
        const parsed = cfg.json.parse(model.Config, arena.allocator(), content, null) catch |err|
            switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {
                    arena.deinit();
                    return;
                },
            };
        if (self.entries_arena) |*old| old.deinit();
        self.entries_arena = arena;
        self.entries = parsed.entries;
    }

    /// The glyph for the pane running `program` (a process name or path), or
    /// null for none. `a` is an arena: the result may be allocated in it.
    pub fn resolve(
        self: *const AppGlyphs,
        a: std.mem.Allocator,
        mode: Mode,
        program: []const u8,
    ) std.mem.Allocator.Error!?[]const u8 {
        if (mode == .off) return null;
        const name = std.fs.path.basename(program);
        if (name.len == 0) return null;

        for (self.entries) |*e| {
            const icon = e.icon orelse continue;
            if (!runs(e.name, e.argv, e.cmd, name)) continue;
            const shown = try shownIcon(a, icon);
            if (shown.len > 0) return shown;
        }
        if (self.desktop) |listing| if (xdg.apps.match(listing, name)) |app|
            return core.app_glyphs.glyph(mode, core.app_glyphs.kindOf(app.entry.categories));
        for (self.catalogue) |*x| {
            if (runs(x.name, x.argv, null, name))
                return core.app_glyphs.glyph(mode, core.app_glyphs.kindOf(x.categories));
        }
        return null;
    }
};

/// Whether an app with this name, argv or shell command runs `program`
/// (a basename): its name, its argv's first word, or its command's first word.
fn runs(name: []const u8, argv: ?[]const []const u8, cmd: ?[]const u8, program: []const u8) bool {
    if (std.mem.eql(u8, name, program)) return true;
    if (argv) |v| if (v.len > 0) return std.mem.eql(u8, std.fs.path.basename(v[0]), program);
    if (cmd) |c| {
        const first = std.mem.sliceTo(std.mem.trimStart(u8, c, " \t"), ' ');
        return std.mem.eql(u8, std.fs.path.basename(first), program);
    }
    return false;
}

/// An icon as drawn: control characters dropped (so no escape sequence
/// survives), blanks trimmed, at most `icon_cells` wide.
fn shownIcon(a: std.mem.Allocator, icon: []const u8) std.mem.Allocator.Error![]const u8 {
    const buf = try a.alloc(u8, icon.len);
    const clean = std.mem.trim(u8, edges.clean(buf, icon), " ");
    return text_width.fitPrefix(clean, icon_cells);
}

const testing = std.testing;

const entry_dir = "[Desktop Entry]\nType=Application\nExec=edit %f\nCategories=Utility;TextEditor;\n";

test "the sources are tried in order: entry icon, desktop entry, catalogue" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{
        .sub_path = "edit.desktop",
        // A Name that holds an escape sequence: it is never drawn.
        .data = "[Desktop Entry]\nName=Edit\x1b[2J\x1b]0;x\x07\n" ++ entry_dir["[Desktop Entry]\n".len..],
    });
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", a);

    var g: AppGlyphs = .{ .gpa = testing.allocator };
    defer g.deinit();
    try g.setDesktop(testing.io, &.{dir});
    g.catalogue = &.{
        .{ .name = "nvtop", .categories = &.{"Monitor"} },
        .{ .name = "edit", .categories = &.{"Game"} },
    };

    // The desktop entry beats the catalogue; both are found by program.
    try testing.expectEqualStrings("✎", (try g.resolve(a, .unicode, "edit")).?);
    try testing.expectEqualStrings("✎", (try g.resolve(a, .unicode, "/usr/bin/edit")).?);
    try testing.expectEqualStrings("\u{f040}", (try g.resolve(a, .nerd, "edit")).?);
    try testing.expectEqualStrings("◔", (try g.resolve(a, .unicode, "nvtop")).?);
    try testing.expect(try g.resolve(a, .off, "edit") == null);
    try testing.expect(try g.resolve(a, .unicode, "unknown") == null);
    try testing.expect(try g.resolve(a, .unicode, "") == null);

    // An entry with an icon beats both, whether it runs the program by
    // name, argv or shell command; one without an icon does not count.
    try g.setEntries(
        \\{ "entries": [
        \\  { "name": "plain", "argv": ["nvtop"] },
        \\  { "name": "mine", "argv": ["/opt/bin/edit", "-r"], "icon": "λ" },
        \\  { "name": "logs", "cmd": " journalctl -f", "icon": "L" }
        \\] }
    );
    try testing.expectEqualStrings("λ", (try g.resolve(a, .unicode, "edit")).?);
    try testing.expectEqualStrings("λ", (try g.resolve(a, .nerd, "edit")).?);
    try testing.expectEqualStrings("L", (try g.resolve(a, .unicode, "journalctl")).?);
    try testing.expectEqualStrings("◔", (try g.resolve(a, .unicode, "nvtop")).?);
    try testing.expect(try g.resolve(a, .off, "edit") == null);
}

test "control characters are stripped from an icon, and a desktop name is not drawn" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g: AppGlyphs = .{ .gpa = testing.allocator };
    defer g.deinit();
    try g.setEntries(
        \\{ "entries": [
        \\  { "name": "esc", "argv": ["esc"], "icon": "\u001b[31mλ" },
        \\  { "name": "c1", "argv": ["c1"], "icon": "\u009bλ\u007f" },
        \\  { "name": "only", "argv": ["only"], "icon": "\u001b\u0007" }
        \\] }
    );
    for ([_][]const u8{ "esc", "c1" }) |program| {
        const shown = (try g.resolve(a, .unicode, program)).?;
        for (shown) |ch| try testing.expect(ch >= 0x20 and ch != 0x7f);
        try testing.expect(std.mem.indexOf(u8, shown, "\xc2") == null);
    }
    try testing.expectEqualStrings("λ", (try g.resolve(a, .unicode, "c1")).?);
    // An icon of nothing but control characters is no icon.
    try testing.expect(try g.resolve(a, .unicode, "only") == null);
}
