//! `venomx launchpad`: the launchpad as a small full-screen program, meant
//! for a popup (the `venomx.launchpad` float preset). An input line, a
//! fixed-height list of the apps `launchpad list` ranks, and a line that
//! says where the app opens and the modified enters that open it elsewhere,
//! or why a launch failed. Its other keys are on the screen's key line
//! (`keys.hint`). It launches
//! through the same `launch` as `launchpad run`, so it uses public verbs only
//! and another program can replace it. A query that starts with `@` (or
//! `tab`, or `--mode switch`) is the switch mode: sessions, workspaces and
//! panes to go to or close (`switch_mode.zig`). One that starts with `$`
//! is the run mode: the typed command line runs through the user's shell in
//! a pane that stays when it exits, and the list offers PATH's programs for
//! its first word. One that starts with `/` is the folder mode: project
//! folders to open a login shell in, or to go to their own session
//! (`folders.zig`). One that starts with `>` is the command mode: the
//! screen's actions and venomx's verbs, as the `:` prompt lists them
//! (`commands.zig`).

const std = @import("std");
const proto = @import("proto");
const cli = @import("cli");
const term = @import("venom-term");
const w = term.widgets;
const launchpad = @import("model.zig");
const history_mod = @import("history.zig");
const menu_cli = @import("cli.zig");
const switcher = @import("switch_mode.zig");
const folders_mod = @import("folders.zig");
const commands_mod = @import("commands.zig");
const surface_rows = @import("../../ui/root.zig").surface_rows;
const Hint = @import("../host.zig").Hint;
const Key = term.Input.Key;
const Surface = term.Surface;
const Outcome = cli.Local.Outcome;

/// Below this width a row drops its description.
pub const narrow_cols = 60;

/// What a key does in the menu.
pub const Action = union(enum) {
    none,
    quit,
    up,
    down,
    page_up,
    page_down,
    forget,
    /// Folder mode: pick an app to open on the picked folder.
    app,
    launch: How,
    /// Switch mode: close the picked row, after a confirm.
    close,
    /// The next mode: apps, switch, run, folders, commands.
    tab,
    /// The key is the input line's.
    edit,
};

/// How enter and its modified forms open the picked app.
pub const How = struct {
    split: menu_cli.Split = .beside,
    float: bool = false,
    new_workspace: bool = false,
    stashed: bool = false,
    /// Keep the menu open afterwards.
    stay: bool = false,
};

/// The menu's own keys; everything else edits the query. ctrl+letter, not
/// shift+enter, because shift+enter needs the kitty keyboard protocol.
pub fn action(key: Key) Action {
    if (!w.keys.pressed(key)) return .none;
    const m = key.mods;
    const NK = term.Input.NamedKey;
    if (w.keys.named(key, .escape) or w.keys.ctrl(key, 'c')) return .quit;
    if (w.keys.named(key, .enter)) return .{ .launch = .{} };
    if (w.keys.named(key, .up) or w.keys.ctrl(key, 'p')) return .up;
    if (w.keys.named(key, .down) or w.keys.ctrl(key, 'n')) return .down;
    if (w.keys.named(key, .page_up)) return .page_up;
    if (w.keys.named(key, .page_down)) return .page_down;
    if (key.codepoint == @backingInt(NK.delete) and m.shift and !m.ctrl and !m.alt) return .forget;
    if (key.codepoint == @backingInt(NK.tab))
        return if (m.ctrl or m.alt or m.shift)
            .none
        else
            .tab;
    if (m.ctrl and !m.alt) switch (key.codepoint) {
        'x' => return .close,
        'r' => return .app,
        'v' => return .{ .launch = .{ .split = .right } },
        's' => return .{ .launch = .{ .split = .down } },
        'f' => return .{ .launch = .{ .float = true } },
        't' => return .{ .launch = .{ .new_workspace = true } },
        'g' => return .{ .launch = .{ .stashed = true } },
        'o' => return .{ .launch = .{ .stay = true } },
        else => {},
    };
    return .edit;
}

/// Marks the bytes of `name` that the query's terms match (each term a
/// case-insensitive subsequence, leftmost), ASCII only.
pub fn marks(name: []const u8, query: []const u8, out: []bool) void {
    @memset(out, false);
    var terms = std.mem.tokenizeScalar(u8, query, ' ');
    while (terms.next()) |t| {
        var i: usize = 0;
        var hit: [256]usize = undefined;
        var n: usize = 0;
        for (name, 0..) |ch, at| {
            if (i == t.len or n == hit.len) break;
            if (ch < 0x80 and std.ascii.toLower(ch) == std.ascii.toLower(t[i])) {
                hit[n] = at;
                n += 1;
                i += 1;
            }
        }
        if (i == t.len) for (hit[0..n]) |at| {
            if (at < out.len) out[at] = true;
        };
    }
}

/// The hint at a row's right end: `not installed`, `float`, `to <ws>`.
pub fn hint(a: std.mem.Allocator, item: launchpad.Item) ![]const u8 {
    if (!item.installed) return "not installed";
    const e = item.entry orelse return "";
    if (e.workspace) |ws| return std.fmt.allocPrint(a, "to {s}", .{ws});
    if (e.layer) |l| if (l == .float) return "float";
    return "";
}

/// The mode a query is in: `@` first is the switch mode, `$` the run mode,
/// `/` the folder mode, `>` the command mode.
pub const Mode = enum { apps, switch_, run, folders, commands };

pub fn modeOf(text: []const u8) Mode {
    if (text.len == 0) return .apps;
    return switch (text[0]) {
        '@' => .switch_,
        '$' => .run,
        '/' => .folders,
        '>' => .commands,
        else => .apps,
    };
}

/// The mode `--mode` names: `switch`, `run`, `folders` or `commands`, else
/// the apps.
pub fn modeNamed(name: []const u8) Mode {
    if (std.mem.eql(u8, name, "switch")) return .switch_;
    if (std.mem.eql(u8, name, "run")) return .run;
    if (std.mem.eql(u8, name, "folders")) return .folders;
    if (std.mem.eql(u8, name, "commands")) return .commands;
    return .apps;
}

/// The mode's name, as `--mode` takes it and as the pane's `mode` tag
/// gives it.
pub fn modeName(m: Mode) []const u8 {
    return switch (m) {
        .apps => "apps",
        .switch_ => "switch",
        .run => "run",
        .folders => "folders",
        .commands => "commands",
    };
}

/// The query without its mode prefix.
pub fn queryOf(text: []const u8) []const u8 {
    return if (modeOf(text) == .apps) text else text[1..];
}

/// The text `tab` turns `text` into: the same query in the next mode.
pub fn nextMode(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    const q = queryOf(text);
    return switch (modeOf(text)) {
        .apps => std.fmt.allocPrint(a, "@{s}", .{q}),
        .switch_ => std.fmt.allocPrint(a, "${s}", .{q}),
        .run => std.fmt.allocPrint(a, "/{s}", .{q}),
        .folders => std.fmt.allocPrint(a, ">{s}", .{q}),
        .commands => a.dupe(u8, q),
    };
}

const State = struct {
    ctx: *menu_cli.Ctx,
    io: std.Io,
    config: launchpad.Config,
    list: []const launchpad.Item,
    history: history_mod.History,
    near: ?[]const u8,
    /// Where apps open, for the bottom line.
    beside: []const u8 = "",
    input: w.TextInput,
    ranked: []launchpad.Ranked = &.{},
    selected: usize = 0,
    top: usize = 0,
    /// The last launch's failure, else what it did (`ctrl+o`).
    err: ?[]const u8 = null,
    info: ?[]const u8 = null,
    rank_arena: std.heap.ArenaAllocator,
    /// Switch mode: what it lists, read on entering it and after a close.
    world: ?switcher.World = null,
    world_arena: std.heap.ArenaAllocator,
    shown: []usize = &.{},
    /// The row ctrl+x asks to close.
    confirm: ?usize = null,
    /// The keys last named on the key line; null before the first.
    declared: ?Keys = null,
    /// The pane's `mode` tag as last set.
    mode_tag: ?[]const u8 = null,
    /// Run mode: PATH's programs, read on entering it, and those matching
    /// the command's first word, best first.
    programs: ?[]const []const u8 = null,
    run_rows: []usize = &.{},
    /// Folder mode: what it lists, read on entering it, and those matching.
    folders: ?[]folders_mod.Folder = null,
    folder_arena: std.heap.ArenaAllocator,
    folder_rows: []usize = &.{},
    /// The folder the apps list opens its app on (`ctrl+r` in folder mode);
    /// dropped on leaving the apps list.
    target: ?folders_mod.Folder = null,
    /// Command mode: every action and verb, read on entering it, and those
    /// matching.
    commands: ?[]commands_mod.Candidate = null,
    command_rows: []commands_mod.Candidate = &.{},

    fn mode(self: *const State) Mode {
        return modeOf(self.input.value());
    }

    fn query(self: *const State) []const u8 {
        return queryOf(self.input.value());
    }

    fn rerank(self: *State) !void {
        _ = self.rank_arena.reset(.retain_capacity);
        if (self.mode() != .apps) self.target = null;
        if (self.mode() == .switch_) {
            if (self.world == null) try self.reload();
            const rows = if (self.world) |x| x.rows else &.{};
            self.shown = try switcher.rank(self.rank_arena.allocator(), rows, self.query());
            if (self.selected >= self.shown.len) self.selected = self.shown.len -| 1;
            return;
        }

        if (self.mode() == .folders) {
            if (self.folders == null) try self.loadFolders();
            self.folder_rows = try folders_mod.rank(
                self.rank_arena.allocator(),
                self.folders orelse &.{},
                self.query(),
            );
            if (self.selected >= self.folder_rows.len) self.selected = self.folder_rows.len -| 1;
            return;
        }

        if (self.mode() == .commands) {
            if (self.commands == null) self.commands = try commands_mod.load(self.ctx.a);
            self.command_rows = try commands_mod.rank(
                self.rank_arena.allocator(),
                self.commands.?,
                self.query(),
            );
            if (self.selected >= self.command_rows.len) self.selected = self.command_rows.len -| 1;
            return;
        }

        if (self.mode() == .run) {
            if (self.programs == null) {
                const path = self.ctx.environ.getPosix("PATH") orelse "";
                self.programs = try launchpad.programs(self.ctx.a, self.io, path);
            }
            self.run_rows = try launchpad.rankPrograms(
                self.rank_arena.allocator(),
                self.programs.?,
                self.command().word,
            );
            if (self.selected >= self.count()) self.selected = self.count() -| 1;
            return;
        }

        const history: ?*const history_mod.History = if (self.config.has(.recent))
            &self.history
        else
            null;

        self.ranked = try launchpad.rank(
            self.rank_arena.allocator(),
            self.list,
            history,
            proto.grants.nowSeconds(),
            self.input.value(),
        );

        if (self.selected >= self.ranked.len) self.selected = self.ranked.len -| 1;
    }

    /// Reads the sessions, workspaces and panes again.
    fn reload(self: *State) !void {
        self.world = null;
        self.confirm = null;
        _ = self.world_arena.reset(.retain_capacity);
        // The requests run on the ctx itself, so the ids and the events flag
        // they change stay; only the allocator is swapped for the load.
        const long = self.ctx.a;
        self.ctx.a = self.world_arena.allocator();
        defer self.ctx.a = long;
        switch (try switcher.load(self.ctx)) {
            .ok => |x| self.world = x,
            .failure => |why| self.err = try long.dupe(u8, why.text),
        }
    }

    /// Reads the folders and their sessions again.
    fn loadFolders(self: *State) !void {
        self.folders = null;
        _ = self.folder_arena.reset(.retain_capacity);
        const long = self.ctx.a;
        self.ctx.a = self.folder_arena.allocator();
        defer self.ctx.a = long;
        switch (try folders_mod.load(self.ctx, self.io, &self.config)) {
            .ok => |x| self.folders = x,
            .failure => |why| self.err = try long.dupe(u8, why),
        }
    }

    fn pickedFolder(self: *const State) ?folders_mod.Folder {
        if (self.folder_rows.len == 0) return null;
        return self.folders.?[self.folder_rows[self.selected]];
    }

    fn picked(self: *const State) ?launchpad.Item {
        if (self.ranked.len == 0) return null;
        return self.list[self.ranked[self.selected].index];
    }

    fn pickedRow(self: *const State) ?usize {
        if (self.shown.len == 0) return null;
        return self.shown[self.selected];
    }

    fn count(self: *const State) usize {
        return switch (self.mode()) {
            .switch_ => self.shown.len,
            .run => self.runRow() + self.run_rows.len,
            .folders => self.folder_rows.len,
            .commands => self.command_rows.len,
            .apps => self.ranked.len,
        };
    }

    fn command(self: *const State) launchpad.Command {
        return .of(self.query());
    }

    /// Run mode: 1 when the first row runs the typed command line.
    fn runRow(self: *const State) usize {
        return @intFromBool(self.command().text.len > 0);
    }

    /// Run mode: what the picked row runs: the typed command line, or it
    /// with the picked program for its first word.
    fn pickedCommand(self: *const State) !?[]const u8 {
        const cmd = self.command();
        if (self.selected < self.runRow()) return cmd.text;
        const i = self.selected - self.runRow();
        if (i >= self.run_rows.len) return null;
        const name = self.programs.?[self.run_rows[i]];
        return try std.fmt.allocPrint(self.ctx.a, "{s}{s}", .{ name, cmd.rest });
    }

    /// Whether ctrl+x may close the picked row: the built-in bind lets the
    /// menu close only in its own session.
    fn closable(self: *const State) bool {
        const world = self.world orelse return false;
        const here = world.here.session orelse return false;
        const i = self.pickedRow() orelse return false;
        return std.mem.eql(u8, here, world.rows[i].session);
    }
};

/// Draws with the signal of the session the menu's pane is in, so its
/// input mark and selection bar match the screen's chrome. The default
/// theme when the daemon does not say. Read again after each event that
/// can change it (`programs/host.zig`).
fn useSignal(ctx: *menu_cli.Ctx, gpa: std.mem.Allocator) !void {
    popup_theme = try ctx.call.signalTheme(gpa, ctx.environ.getPosix("VENOMX_PANE"));
}

/// Runs the menu in this terminal until esc, or a launch that does not keep
/// it open. `near` is the reference pane (the bind's `{pane}`); `mode`
/// switch starts in the switch mode.
pub fn run(
    ctx: *menu_cli.Ctx,
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *std.process.Environ.Map,
    near: ?[]const u8,
    mode: Mode,
) !Outcome {
    // The popup's frame is titled by the mode tag: set it before the reads
    // below, so the frame does not show the pane's name meanwhile.
    const first_tag = modeName(mode);
    tagMode(ctx, first_tag) catch {};

    const config = switch (try menu_cli.loadConfig(ctx)) {
        .ok => |x| x,
        .failure => |f| return .{ .failure = f },
    };
    const path = ctx.environ.getPosix("PATH") orelse "";
    const known = switch (try menu_cli.loadCatalogue(ctx, &config)) {
        .ok => |x| x,
        .failure => |f| return .{ .failure = f },
    };
    var state: State = .{
        .ctx = ctx,
        .io = io,
        .config = config,
        .list = try launchpad.items(
            ctx.a,
            &config,
            try menu_cli.loadDesktop(ctx, &config),
            known,
            path,
        ),
        .history = try history_mod.load(ctx.a, ctx.environ),
        .near = near,
        .mode_tag = first_tag,
        .input = .init(gpa, .{ .placeholder = "type to filter apps" }),
        .rank_arena = .init(gpa),
        .world_arena = .init(gpa),
        .folder_arena = .init(gpa),
    };
    defer state.input.deinit();
    defer state.rank_arena.deinit();
    defer state.world_arena.deinit();
    defer state.folder_arena.deinit();
    switch (mode) {
        .apps => {},
        .switch_ => try state.input.setText("@"),
        .run => try state.input.setText("$"),
        .folders => try state.input.setText("/"),
        .commands => try state.input.setText(">"),
    }
    if (near) |id| switch (try menu_cli.paneInfo(ctx, id)) {
        .ok => |x| state.beside = if (x.title.len > 0) x.title else x.pane,
        .failure => {},
    };
    try state.rerank();
    // Following first, so a change between the read and the subscription
    // is not missed.
    try ctx.call.subscribe(&.{});
    try useSignal(ctx, gpa);

    var host = term.Host.init(gpa, io, env, .{ .suspend_key = false }) catch |err| return .{
        .failure = .{ .code = "unavailable", .message = @errorName(err) },
    };
    defer host.deinit();
    // Drawn after a key, an event or a new signal; an idle wake draws
    // nothing.
    var stale = true;
    while (true) {
        if (ctx.call.signal) {
            try useSignal(ctx, gpa);
            stale = true;
        }
        if (stale) {
            try declare(&state);
            try draw(&state, &host.surface);
            try host.present();
            stale = false;
        }
        const event = (try ctx.call.next(&host)) orelse continue;
        stale = true;
        switch (event) {
            .quit => return .{ .status = 0 },
            .key => |key| if (state.confirm) |row| {
                // Only y or enter closes; any other key keeps it.
                if (!w.keys.pressed(key)) continue;
                state.confirm = null;
                if (key.codepoint == 'y' or w.keys.named(key, .enter))
                    try closeRow(&state, row)
                else
                    state.info = null;
            } else switch (action(key)) {
                .none => {},
                .quit => return .{ .status = 0 },
                .up => state.selected -|= 1,
                .down => if (state.selected + 1 < state.count()) {
                    state.selected += 1;
                },
                .page_up => state.selected -|= listRows(&host.surface),
                .page_down => state.selected = @min(
                    state.selected + listRows(&host.surface),
                    state.count() -| 1,
                ),
                .tab => {
                    const next = try nextMode(ctx.a, state.input.value());
                    try state.input.setText(next);
                    if (modeOf(next) == .switch_) state.world = null;
                    if (modeOf(next) == .folders) state.folders = null;
                    state.selected = 0;
                    state.err = null;
                    state.info = null;
                    try state.rerank();
                },
                .close => if (state.mode() == .switch_) if (state.pickedRow()) |row| {
                    state.confirm = row;
                    state.err = null;
                },
                .forget => if (state.mode() == .apps) if (state.picked()) |item| {
                    if (state.history.forget(ctx.a, item.id))
                        history_mod.save(ctx.a, ctx.environ, state.history) catch {};
                    state.info = try std.fmt.allocPrint(
                        ctx.a,
                        "forgot the launches of {s}",
                        .{item.id},
                    );
                    state.err = null;
                    try state.rerank();
                },
                .app => if (state.mode() == .folders) {
                    if (state.pickedFolder()) |folder| {
                        try state.input.setText("");
                        state.selected = 0;
                        state.err = null;
                        state.info = null;
                        try state.rerank();
                        state.target = folder;
                    } else state.err = "nothing matches";
                },
                .launch => |how| switch (state.mode()) {
                    // Only plain enter goes; the launch forms mean nothing here.
                    .switch_ => if (std.meta.eql(how, How{})) if (try goRow(&state)) return .{
                        .status = 0,
                    },
                    .run => if (try state.pickedCommand()) |text| if (try runText(
                        &state,
                        text,
                        how,
                    )) return .{ .status = 0 },
                    .folders => if (try openFolder(&state, how)) return .{ .status = 0 },
                    .commands => if (std.meta.eql(how, How{})) if (try runCommand(&state)) return .{
                        .status = 0,
                    },
                    .apps => if (try launch(&state, how)) return .{ .status = 0 },
                },
                .edit => {
                    const was = state.mode();
                    if (try state.input.handleKey(key)) |done| if (done == .edited) {
                        if (state.mode() == .switch_ and was != .switch_) state.world = null;
                        if (state.mode() == .folders and was != .folders) state.folders = null;
                        state.selected = 0;
                        state.err = null;
                        try state.rerank();
                    };
                },
            },
            else => {},
        }
    }
}

/// Launches the picked app, or runs the query in a shell when no app
/// matches it; true when the menu should close.
fn launch(state: *State, how: How) !bool {
    const item = state.picked() orelse {
        if (state.target != null) {
            state.err = "no app matches";
            return false;
        }
        if (launchpad.Command.of(state.query()).text.len > 0)
            return runText(state, state.query(), how);
        state.err = "no app matches";
        return false;
    };
    const outcome = try menu_cli.launch(
        state.ctx,
        &state.config,
        state.list,
        &state.history,
        proto.grants.nowSeconds(),
        request(state, item.id, how),
    );
    return launched(state, outcome, item.id, how);
}

/// Runs the command line `text` in a shell, in a pane that stays.
fn runText(state: *State, text: []const u8, how: How) !bool {
    const outcome = try menu_cli.runCommand(
        state.ctx,
        &state.config,
        text,
        request(state, text, how),
    );
    return launched(state, outcome, launchpad.Command.of(text).text, how);
}

fn request(state: *const State, id: []const u8, how: How) menu_cli.Request {
    return .{
        .id = id,
        .layer = if (how.float) "float" else null,
        .new_workspace = how.new_workspace,
        .stashed = how.stashed,
        .near = state.near,
        .split = how.split,
        .folder = if (state.target) |f| f.path else null,
    };
}

/// After a launch of `what`: the failure stays on screen; true when the
/// menu should close.
fn launched(state: *State, outcome: Outcome, what: []const u8, how: How) !bool {
    const ctx = state.ctx;
    switch (outcome) {
        .failure => |f| {
            state.err = try std.fmt.allocPrint(ctx.a, "{s}: {s}", .{ f.code, f.message });
            state.info = null;
            return false;
        },
        else => {},
    }
    if (!how.stay and !how.stashed) return true;
    state.err = null;
    state.info = try std.fmt.allocPrint(
        ctx.a,
        "started {s}{s}",
        .{ what, if (how.stashed) " stashed" else "" },
    );
    if (how.stay) {
        state.input.clear();
        state.selected = 0;
        try state.rerank();
        return false;
    }
    return true;
}

/// Folder mode: a login shell in the picked folder, placed as `how` says,
/// or with ctrl+t the folder's own session; true when the menu should close.
fn openFolder(state: *State, how: How) !bool {
    const folder = state.pickedFolder() orelse {
        state.err = if (state.folders) |x|
            (if (x.len == 0)
                "no folders: add launchpad.folders to the config"
            else
                "nothing matches")
        else
            "the folders cannot be read";
        return false;
    };

    if (how.new_workspace) {
        if (try folders_mod.goSession(state.ctx, folder)) |why| {
            // The session may have been made: read the folders again.
            try state.loadFolders();
            try state.rerank();
            state.err = why;
            state.info = null;
            return false;
        }
        return true;
    }

    const outcome = try menu_cli.openShell(
        state.ctx,
        &state.config,
        folder.path,
        request(state, folder.path, how),
    );

    return launched(
        state,
        outcome,
        try std.fmt.allocPrint(state.ctx.a, "a shell in {s}", .{folder.name}),
        how,
    );
}

/// Command mode: runs the picked action or verb; true when the menu should
/// close.
fn runCommand(state: *State) !bool {
    if (state.command_rows.len == 0) {
        state.err = "nothing matches";
        return false;
    }
    const picked = state.command_rows[state.selected];
    const line = try commands_mod.lineOf(state.ctx.a, state.query(), picked);
    const why = (try commands_mod.run(state.ctx, line, picked, state.near)) orelse return true;
    state.err = why;
    state.info = null;
    return false;
}

/// Moves the screen to the picked row; true when the menu should close.
fn goRow(state: *State) !bool {
    const world = state.world orelse return false;
    const i = state.pickedRow() orelse {
        state.err = "nothing matches";
        return false;
    };
    if (try switcher.go(state.ctx, world.here, world.rows[i])) |why| {
        state.err = why;
        state.info = null;
        return false;
    }
    return true;
}

/// Closes row `i` (confirmed) and reads the lists again.
fn closeRow(state: *State, i: usize) !void {
    const world = state.world orelse return;
    const row = world.rows[i];
    if (try switcher.close(state.ctx, row)) |why| {
        state.err = why;
        state.info = null;
        return;
    }
    state.err = null;
    state.info = try std.fmt.allocPrint(
        state.ctx.a,
        "closed {s}",
        .{try rowLabel(state.ctx.a, row)},
    );
    try state.reload();
    try state.rerank();
}

/// How a row is named in a confirm or a notice.
fn rowLabel(a: std.mem.Allocator, row: switcher.Row) ![]const u8 {
    return switch (row.kind) {
        .session => std.fmt.allocPrint(a, "session {s}", .{row.name}),
        .workspace => if (row.name.len > 0)
            std.fmt.allocPrint(
                a,
                "workspace {d} {s} of {s}",
                .{ row.number, row.name, row.session_name },
            )
        else
            std.fmt.allocPrint(a, "workspace {d} of {s}", .{ row.number, row.session_name }),
        .pane => std.fmt.allocPrint(a, "pane {s} ({s})", .{ row.id orelse "", row.name }),
    };
}

/// Which keys the menu takes now, for the key line: switch mode names
/// ctrl+x only while the picked row can be closed.
const Keys = enum { apps, switch_, switch_closable, confirm, run, folders, commands };

// The launch keys (ctrl+v, ctrl+s, ...) are in the box's bottom line
// (`*_launch`), not on the key line.
const apps_hints = [_]Hint{
    .{ .key = "enter", .label = "open" },
    .{ .key = "tab", .label = "switch" },
    .{ .key = "escape", .label = "close" },
};

const switch_hints = [_]Hint{
    .{ .key = "enter", .label = "go there" },
    .{ .key = "tab", .label = "run" },
    .{ .key = "escape", .label = "close" },
};

const switch_closable_hints = [_]Hint{
    .{ .key = "enter", .label = "go there" },
    .{ .key = "ctrl+x", .label = "close it" },
    .{ .key = "tab", .label = "run" },
    .{ .key = "escape", .label = "close" },
};

const run_hints = [_]Hint{
    .{ .key = "enter", .label = "run" },
    .{ .key = "tab", .label = "folders" },
    .{ .key = "escape", .label = "close" },
};

const folder_hints = [_]Hint{
    .{ .key = "enter", .label = "shell" },
    .{ .key = "ctrl+r", .label = "app" },
    .{ .key = "tab", .label = "commands" },
    .{ .key = "escape", .label = "close" },
};

const command_hints = [_]Hint{
    .{ .key = "enter", .label = "run" },
    .{ .key = "tab", .label = "apps" },
    .{ .key = "escape", .label = "close" },
};

/// The modified enters each launching mode names in the box's bottom line,
/// after where the app opens.
const apps_launch = [_]Hint{
    .{ .key = "^v", .label = "right" },
    .{ .key = "^s", .label = "down" },
    .{ .key = "^f", .label = "float" },
    .{ .key = "^t", .label = "workspace" },
    .{ .key = "^g", .label = "stash" },
    .{ .key = "^o", .label = "stay" },
};

const run_launch = [_]Hint{
    .{ .key = "^v", .label = "right" },
    .{ .key = "^s", .label = "down" },
    .{ .key = "^f", .label = "float" },
    .{ .key = "^t", .label = "workspace" },
    .{ .key = "^o", .label = "stay" },
};

const folder_launch = [_]Hint{
    .{ .key = "^v", .label = "right" },
    .{ .key = "^s", .label = "down" },
    .{ .key = "^f", .label = "float" },
    .{ .key = "^t", .label = "session" },
    .{ .key = "^r", .label = "app" },
};

/// The box's bottom line: `where`, then as many of the launch `keys` as fit
/// in `cols`. Labels go first, from the right, then keys, from the right;
/// `where` always stays (the draw cuts it when it alone is too wide).
fn whereLine(
    a: std.mem.Allocator,
    where: []const u8,
    keys: []const Hint,
    cols: usize,
) ![]const u8 {
    var shown = keys.len;
    var labelled = keys.len;
    while (shown > 0 and whereWidth(where, keys[0..shown], labelled) > cols) {
        if (labelled > 0) labelled -= 1 else shown -= 1;
    }

    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, where);
    for (keys[0..shown], 0..) |k, i| {
        try out.appendSlice(a, if (i == 0) " · " else " ");
        try out.appendSlice(a, k.key);
        if (i < labelled) {
            try out.append(a, ' ');
            try out.appendSlice(a, k.label);
        }
    }
    return out.toOwnedSlice(a);
}

/// The width of `whereLine` with `keys`, the first `labelled` labelled.
fn whereWidth(where: []const u8, keys: []const Hint, labelled: usize) usize {
    var n = w.text.width(where);
    for (keys, 0..) |k, i| {
        n += (if (i == 0) @as(usize, 3) else 1) + w.text.width(k.key);
        if (i < labelled) n += 1 + w.text.width(k.label);
    }
    return n;
}

const confirm_hints = [_]Hint{
    .{ .key = "y", .label = "close" },
    .{ .key = "escape", .label = "keep" },
};

/// Names the menu's keys on the screen's key line (`keys.hint`) and the
/// mode (its pane's `mode` tag, which also titles the popup's frame), when
/// they change. Only in a venomx pane; a failure is ignored (the menu works
/// without them).
fn declare(state: *State) !void {
    const pane = state.ctx.environ.getPosix("VENOMX_PANE") orelse return;
    const now: Keys = if (state.confirm != null) .confirm else switch (state.mode()) {
        .apps => .apps,
        .run => .run,
        .folders => .folders,
        .commands => .commands,
        .switch_ => if (state.closable()) .switch_closable else .switch_,
    };

    if (state.declared == now) return;
    state.declared = now;
    const hints: []const Hint = switch (now) {
        .apps => &apps_hints,
        .switch_ => &switch_hints,
        .switch_closable => &switch_closable_hints,
        .confirm => &confirm_hints,
        .run => &run_hints,
        .folders => &folder_hints,
        .commands => &command_hints,
    };

    try state.ctx.call.hint(pane, hints, false);
    const tag = modeName(state.mode());
    if (state.mode_tag) |was| if (std.mem.eql(u8, was, tag)) return;
    state.mode_tag = tag;
    try state.ctx.call.tag(pane, "mode", tag);
}

/// Sets the pane's `mode` tag to `tag`; only in a venomx pane.
fn tagMode(ctx: *menu_cli.Ctx, tag: []const u8) !void {
    const pane = ctx.environ.getPosix("VENOMX_PANE") orelse return;
    try ctx.call.tag(pane, "mode", tag);
}

fn listRows(s: *const Surface) usize {
    return @as(usize, s.height) -| 2;
}

/// The drawing theme with the session's signal (`useSignal`).
var popup_theme: w.Theme = w.Theme.default;
const theme = &popup_theme;

fn draw(state: *State, s: *Surface) !void {
    const a = state.rank_arena.allocator();
    const cols = s.width;
    if (cols == 0 or s.height == 0) return;
    try s.clear(.{ .width = cols, .height = s.height }, theme.style(.normal));
    // The input row: `› query`; a query that starts with `@` switches.
    const switching = state.mode() == .switch_;
    try surface_rows.input(
        s,
        .{ .width = cols, .height = 1 },
        surface_rows.inputLook(theme),
        state.input.value(),
        state.input.cursor,
        state.input.opts.placeholder,
    );

    // The list, a fixed number of rows.
    const rows = listRows(s);
    state.top = w.list.scrollTop(
        .{ .top = state.top, .selected = state.selected, .count = state.count(), .room = rows },
        {},
        w.list.oneLine,
    );
    if (switching) {
        const world_rows = if (state.world) |x| x.rows else &.{};
        if (state.shown.len == 0 and rows > 0) {
            _ = try w.text.drawText(
                s,
                2,
                1,
                cols -| 2,
                if (world_rows.len == 0) "no sessions" else "nothing matches",
                .faint,
                theme,
                .{},
            );
        }
        const here = if (state.world) |x| x.here else switcher.Here{};
        var y: u16 = 1;
        for (state.shown[@min(state.top, state.shown.len)..]) |i| {
            if (y > rows) break;
            try drawSwitchRow(
                a,
                s,
                y,
                world_rows[i],
                here,
                state.query(),
                state.ctx.environ.getPosix("HOME"),
                state.top + (y - 1) == state.selected,
            );
            y += 1;
        }
    } else if (state.mode() == .folders) {
        const all = state.folders orelse &.{};
        if (state.folder_rows.len == 0 and rows > 0) {
            const none = if (state.folders == null)
                ""
            else if (all.len == 0)
                "no folders: add launchpad.folders to the config"
            else
                "nothing matches";
            _ = try w.text.drawText(s, 2, 1, cols -| 2, none, .faint, theme, .{});
        }
        const home = state.ctx.environ.getPosix("HOME");
        var y: u16 = 1;
        for (state.folder_rows[@min(state.top, state.folder_rows.len)..]) |i| {
            if (y > rows) break;
            const f = all[i];
            try drawLine(
                a,
                s,
                y,
                f.name,
                .normal,
                state.query(),
                try shortPath(a, f.path, home),
                if (f.session != null) &.{.{ .text = "session", .role = .muted }} else &.{},
                state.top + (y - 1) == state.selected,
            );
            y += 1;
        }
    } else if (state.mode() == .commands) {
        if (state.command_rows.len == 0 and rows > 0)
            _ = try w.text.drawText(s, 2, 1, cols -| 2, "nothing matches", .faint, theme, .{});
        var y: u16 = 1;
        for (state.command_rows[@min(state.top, state.command_rows.len)..]) |c| {
            if (y > rows) break;
            try drawLine(
                a,
                s,
                y,
                c.name,
                .normal,
                commandWord(state.query()),
                c.summary,
                if (c.verb != null) &.{.{ .text = "verb", .role = .muted }} else &.{},
                state.top + (y - 1) == state.selected,
            );
            y += 1;
        }
    } else if (state.mode() == .run) {
        const cmd = state.command();
        if (state.count() == 0 and rows > 0) {
            _ = try w.text.drawText(
                s,
                2,
                1,
                cols -| 2,
                "type a command line to run in a shell",
                .faint,
                theme,
                .{},
            );
        }
        var y: u16 = 1;
        var at = state.top;
        while (at < state.count() and y <= rows) : ({
            at += 1;
            y += 1;
        }) {
            const selected = at == state.selected;
            if (at < state.runRow()) {
                try drawLine(
                    a,
                    s,
                    y,
                    cmd.text,
                    .normal,
                    "",
                    "in a shell, kept open",
                    &.{.{ .text = "run", .role = .muted }},
                    selected,
                );
            } else {
                const name = state.programs.?[state.run_rows[at - state.runRow()]];
                try drawLine(
                    a,
                    s,
                    y,
                    name,
                    .normal,
                    cmd.word,
                    if (cmd.rest.len > 0) std.mem.trimStart(u8, cmd.rest, " \t") else null,
                    &.{},
                    selected,
                );
            }
        }
    } else {
        if (state.ranked.len == 0 and rows > 0) {
            const none = if (state.input.value().len == 0)
                "no apps: add launchpad.entries to the config"
            else
                "no app matches: enter runs it in a shell";
            _ = try w.text.drawText(s, 2, 1, cols -| 2, none, .faint, theme, .{});
        }
        var y: u16 = 1;
        for (state.ranked[@min(state.top, state.ranked.len)..]) |r| {
            if (y > rows) break;
            try drawRow(
                a,
                s,
                y,
                state.list[r.index],
                state.input.value(),
                state.top + (y - 1) == state.selected,
            );
            y += 1;
        }
    }

    // The bottom line: an error, a notice, or where apps open.
    const last: u16 = s.height - 1;
    if (last == 0) return;
    if (state.confirm) |i| {
        const row = state.world.?.rows[i];
        const what = try rowLabel(a, row);
        const tail: []const u8 = switch (row.kind) {
            .pane => "",
            else => " and every pane in it",
        };
        const ask = try std.fmt.allocPrint(a, "close {s}{s}?", .{ what, tail });
        _ = try w.text.drawSpans(
            s,
            0,
            last,
            cols,
            &.{ warn_mark, .{ .text = " " }, .{ .text = ask, .role = .normal } },
            theme,
            .{ .ellipsis = true },
        );
    } else if (state.err) |e| {
        _ = try w.text.drawSpans(
            s,
            0,
            last,
            cols,
            &.{ urgent_mark, .{ .text = " " }, .{ .text = e, .role = .err } },
            theme,
            .{ .ellipsis = true },
        );
    } else if (state.info) |i| {
        _ = try w.text.drawSpans(
            s,
            0,
            last,
            cols,
            &.{ .{ .text = "●", .role = .ok }, .{ .text = " " }, .{ .text = i, .role = .muted } },
            theme,
            .{ .ellipsis = true },
        );
    } else if (state.mode() == .commands) {
        const where = if (state.beside.len > 0)
            try std.fmt.allocPrint(a, "acts on {s}", .{state.beside})
        else
            "acts on this screen";
        _ = try w.text.drawText(s, 0, last, cols, where, .muted, theme, .{ .ellipsis = true });
    } else if (!switching) {
        const where = if (state.target) |f|
            try std.fmt.allocPrint(a, "opens on {s}", .{f.name})
        else if (state.beside.len > 0)
            try std.fmt.allocPrint(a, "opens beside {s}", .{state.beside})
        else
            "opens in this workspace";
        const keys: []const Hint = switch (state.mode()) {
            .run => &run_launch,
            .folders => &folder_launch,
            .apps => &apps_launch,
            .commands, .switch_ => &.{},
        };
        const line = try whereLine(a, where, keys, cols);
        _ = try w.text.drawText(s, 0, last, cols, line, .muted, theme, .{ .ellipsis = true });
    }
}

/// Command mode: the first word of the query, which the names match.
fn commandWord(query: []const u8) []const u8 {
    const t = std.mem.trimStart(u8, query, " ");
    return t[0 .. std.mem.indexOfScalar(u8, t, ' ') orelse t.len];
}

fn drawRow(
    a: std.mem.Allocator,
    s: *Surface,
    y: u16,
    item: launchpad.Item,
    query: []const u8,
    selected: bool,
) !void {
    const detail = item.description orelse try std.mem.join(a, " ", item.argv);
    // A missing app: the warn glyph, the hint in muted.
    const text = try hint(a, item);
    const right: []const w.Span = if (!item.installed)
        try a.dupe(
            w.Span,
            &.{ .{ .text = "▲ ", .role = .warn }, .{ .text = text, .role = .muted } },
        )
    else if (text.len > 0)
        try a.dupe(w.Span, &.{.{ .text = text, .role = .muted }})
    else
        &.{};
    try drawLine(
        a,
        s,
        y,
        item.id,
        if (item.installed) .normal else .faint,
        query,
        detail,
        right,
        selected,
    );
}

/// A list row: `name` with the letters `query` matches in bold, a faint
/// `detail` while the menu is wide enough, `right` at its right end.
fn drawLine(
    a: std.mem.Allocator,
    s: *Surface,
    y: u16,
    name: []const u8,
    name_role: w.Role,
    query: []const u8,
    detail: ?[]const u8,
    right: []const w.Span,
    selected: bool,
) !void {
    const cols = s.width;
    const opts: w.text.DrawOptions = if (selected)
        .{ .overlay = theme.style(.selection), .fill = theme.style(.selection) }
    else
        .{};
    _ = try surface_rows.row(
        s,
        .{ .y = y, .width = cols, .height = 1 },
        surface_rows.rowLook(theme),
        selected,
    );

    const right_w: u16 = @intCast(@min(spansWidth(right), cols));
    const room: u16 = cols -| right_w -| 3;
    var spans: std.ArrayList(w.Span) = .empty;
    const hit = try a.alloc(bool, name.len);
    marks(name, query, hit);
    var start: usize = 0;
    while (start < name.len) {
        var end = start + 1;
        while (end < name.len and hit[end] == hit[start]) end += 1;
        try spans.append(
            a,
            .{
                .text = name[start..end],
                .role = name_role,
                .style = if (hit[start]) .{ .bold = true } else null,
            },
        );
        start = end;
    }

    if (cols >= narrow_cols)
        if (detail) |d| try appendDetail(a, &spans, d, room -| surface_rows.content_x);
    _ = try w.text.drawSpans(
        s,
        surface_rows.content_x,
        y,
        room -| surface_rows.content_x,
        spans.items,
        theme,
        .{ .ellipsis = true, .overlay = opts.overlay },
    );

    if (right_w > 0 and right_w + 1 < cols) {
        _ = try w.text.drawSpans(
            s,
            cols - right_w - 1,
            y,
            right_w,
            right,
            theme,
            .{ .overlay = opts.overlay },
        );
    }
}

/// A switch row: indented by kind while nothing filters (the tree), with
/// its context once a query ranks them.
fn drawSwitchRow(
    a: std.mem.Allocator,
    s: *Surface,
    y: u16,
    row: switcher.Row,
    here: switcher.Here,
    query: []const u8,
    home: ?[]const u8,
    selected: bool,
) !void {
    const cols = s.width;
    const opts: w.text.DrawOptions = if (selected)
        .{ .overlay = theme.style(.selection), .fill = theme.style(.selection) }
    else
        .{};
    _ = try surface_rows.row(
        s,
        .{ .y = y, .width = cols, .height = 1 },
        surface_rows.rowLook(theme),
        selected,
    );

    const tree = query.len == 0;
    const in_here = if (here.session) |x| std.mem.eql(u8, x, row.session) else false;
    var right: []const w.Span = &.{};
    var detail: []const u8 = "";
    var lead: []const u8 = "";
    switch (row.kind) {
        .session => {
            detail = try std.fmt.allocPrint(
                a,
                "{d} workspace{s}",
                .{ row.count, if (row.count == 1) "" else "s" },
            );
            right = try attentionSpans(a, row.attention);
            if (right.len == 0 and in_here) right = &.{.{ .text = "here", .role = .muted }};
        },
        .workspace => {
            lead = try std.fmt.allocPrint(a, "{d} ", .{row.number});
            detail = try std.fmt.allocPrint(
                a,
                "{d} pane{s}",
                .{ row.count, if (row.count == 1) "" else "s" },
            );
            if (!tree)
                detail = try std.fmt.allocPrint(a, "{s} · {s}", .{ row.session_name, detail });
            const is_here = in_here and
                here.workspace != null and
                std.mem.eql(u8, here.workspace.?, row.workspace.?);
            if (is_here)
                right = &.{.{ .text = "here", .role = .muted }}
            else if (row.shown_on.len > 0)
                right = try a.dupe(
                    w.Span,
                    &.{
                        .{
                            .text = try std.fmt.allocPrint(
                                a,
                                "on {s}",
                                .{try std.mem.join(a, ", ", row.shown_on)},
                            ),
                            .role = .muted,
                        },
                    },
                );
        },
        .pane => {
            const cwd = if (row.cwd) |c| try shortPath(a, c, home) else "";
            detail = if (cwd.len > 0)
                try std.fmt.allocPrint(a, "{s}  {s}", .{ row.title, cwd })
            else
                row.title;
            if (!tree)
                detail = try std.fmt.allocPrint(
                    a,
                    "{s}:{d}  {s}",
                    .{ row.session_name, row.number, detail },
                );
            if (row.exited) {
                right = &.{.{ .text = "exited", .role = .muted }};
            } else if (row.stashed) {
                right = &.{.{ .text = "stashed", .role = .muted }};
            } else right = try paneAttention(a, row.attention);
        },
    }

    const indent: []const u8 = if (!tree) "" else switch (row.kind) {
        .session => "",
        .workspace => "  ",
        .pane => "    ",
    };

    const right_w: u16 = @intCast(@min(spansWidth(right), cols));
    const room: u16 = cols -| right_w -| 3;
    var spans: std.ArrayList(w.Span) = .empty;
    try spans.append(a, .{ .text = indent });
    if (lead.len > 0) try spans.append(a, .{ .text = lead, .role = .muted });
    const name_role: w.Role = if (row.exited) .faint else .normal;
    const hit = try a.alloc(bool, row.name.len);
    marks(row.name, query, hit);
    var start: usize = 0;
    while (start < row.name.len) {
        var end = start + 1;
        while (end < row.name.len and hit[end] == hit[start]) end += 1;
        try spans.append(
            a,
            .{
                .text = row.name[start..end],
                .role = name_role,
                .style = if (hit[start]) .{ .bold = true } else null,
            },
        );
        start = end;
    }

    if (cols >= narrow_cols and detail.len > 0)
        try appendDetail(a, &spans, detail, room -| surface_rows.content_x);
    _ = try w.text.drawSpans(
        s,
        surface_rows.content_x,
        y,
        room -| surface_rows.content_x,
        spans.items,
        theme,
        .{ .ellipsis = true, .overlay = opts.overlay },
    );

    if (right_w > 0 and right_w + 1 < cols) {
        _ = try w.text.drawSpans(
            s,
            cols - right_w - 1,
            y,
            right_w,
            right,
            theme,
            .{ .overlay = opts.overlay },
        );
    }
}

/// Two spaces and `detail` in faint after `spans`, the detail cut at a word
/// to what is left of `room` cells; nothing when no word fits.
fn appendDetail(
    a: std.mem.Allocator,
    spans: *std.ArrayList(w.Span),
    detail: []const u8,
    room: usize,
) !void {
    var used: usize = 0;
    for (spans.items) |x| used += w.text.width(x.text);
    const left = room -| used -| 2;
    if (left < 2) return;
    const buf = try a.alloc(u8, detail.len + "…".len);
    try spans.append(a, .{ .text = "  " });
    try spans.append(a, .{ .text = surface_rows.fitWord(buf, detail, left), .role = .faint });
}

/// The status glyphs: only the glyph takes the status colour.
const urgent_mark: w.Span = .{ .text = "✕", .role = .err };
const warn_mark: w.Span = .{ .text = "▲", .role = .warn };
const info_mark: w.Span = .{ .text = "◆", .role = .info };

/// A session's attention: `✕ 2  ▲ 1`, each glyph in its status colour and
/// the counts in muted; empty when nothing needs attention.
fn attentionSpans(a: std.mem.Allocator, x: switcher.Attention) ![]const w.Span {
    var out: std.ArrayList(w.Span) = .empty;
    for ([_]struct { w.Span, u32 }{ .{ urgent_mark, x.urgent }, .{ warn_mark, x.warn } }) |p| {
        if (p[1] == 0) continue;
        if (out.items.len > 0) try out.append(a, .{ .text = "  " });
        try out.append(a, p[0]);
        try out.append(a, .{ .text = try std.fmt.allocPrint(a, " {d}", .{p[1]}), .role = .muted });
    }
    return out.items;
}

/// A pane's worst attention: `✕ urgent`, `▲ warn` or `◆ info`, the glyph
/// in its status colour and the word in muted; empty for none.
fn paneAttention(a: std.mem.Allocator, x: switcher.Attention) ![]const w.Span {
    const mark: w.Span, const word: []const u8 = if (x.urgent > 0)
        .{ urgent_mark, " urgent" }
    else if (x.warn > 0)
        .{ warn_mark, " warn" }
    else if (x.info > 0)
        .{ info_mark, " info" }
    else
        return &.{};
    return a.dupe(w.Span, &.{ mark, .{ .text = word, .role = .muted } });
}

fn spansWidth(spans: []const w.Span) usize {
    var n: usize = 0;
    for (spans) |x| n += w.text.width(x.text);
    return n;
}

/// `path` with the home directory as `~`.
fn shortPath(a: std.mem.Allocator, path: []const u8, home: ?[]const u8) ![]const u8 {
    const h = home orelse return path;
    if (h.len < 2 or !std.mem.startsWith(u8, path, h)) return path;
    if (path.len == h.len) return "~";
    if (path[h.len] != '/') return path;
    return std.fmt.allocPrint(a, "~{s}", .{path[h.len..]});
}

const testing = std.testing;

test "marks the letters each term matches in the name" {
    var hit: [7]bool = undefined;
    marks("lazygit", "lg", &hit);
    try testing.expectEqualSlices(bool, &.{ true, false, false, false, true, false, false }, &hit);
    marks("lazygit", "xyz", &hit);
    try testing.expect(std.mem.indexOfScalar(bool, &hit, true) == null);
}

test "enter and its modified forms" {
    const k = w.keys.testKey;
    try testing.expectEqual(menu_cli.Split.right, action(k('v', .{ .ctrl = true })).launch.split);
    try testing.expect(action(k('f', .{ .ctrl = true })).launch.float);
    try testing.expect(action(k('o', .{ .ctrl = true })).launch.stay);
    try testing.expect(action(w.keys.testNamed(.enter)) == .launch);
    try testing.expect(action(k('a', .{})) == .edit);
    try testing.expect(action(w.keys.testNamed(.escape)) == .quit);
    try testing.expect(action(k('x', .{ .ctrl = true })) == .close);
}

test "the box's bottom line drops labels, then keys, from the right to fit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const where = "opens beside p0";
    try testing.expectEqualStrings(
        "opens beside p0 · ^v right ^s down ^f float ^t workspace ^g stash ^o stay",
        try whereLine(a, where, &apps_launch, 100),
    );
    try testing.expectEqualStrings(
        "opens beside p0 · ^v right ^s down ^f float ^t ^g ^o",
        try whereLine(a, where, &apps_launch, 60),
    );
    try testing.expectEqualStrings("opens beside p0 · ^v ^s ^f", try whereLine(a, where, &apps_launch, 27));
    try testing.expectEqualStrings(where, try whereLine(a, where, &apps_launch, 10));
}

test "an @ first is the switch mode, a $ the run mode, a / the folder mode, and tab cycles them" {
    try testing.expectEqual(Mode.switch_, modeOf("@ma"));
    try testing.expectEqualStrings("ma", queryOf("@ma"));
    try testing.expectEqual(Mode.run, modeOf("$ ls -la"));
    try testing.expectEqualStrings(" ls -la", queryOf("$ ls -la"));
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("@git", try nextMode(a, "git"));
    try testing.expectEqualStrings("$git", try nextMode(a, "@git"));
    try testing.expectEqualStrings("/git", try nextMode(a, "$git"));
    try testing.expectEqualStrings(">git", try nextMode(a, "/git"));
    try testing.expectEqualStrings("git", try nextMode(a, ">git"));
    try testing.expectEqual(Mode.commands, modeOf(">zoom"));
    try testing.expectEqual(Mode.folders, modeOf("/api"));
    try testing.expectEqual(Mode.apps, modeOf("git"));
    try testing.expectEqual(Mode.run, modeNamed("run"));
    try testing.expectEqual(Mode.folders, modeNamed("folders"));
    try testing.expectEqual(Mode.apps, modeNamed("apps"));
    try testing.expectEqualStrings("git", queryOf("git"));
    // Every mode has a name, which `--mode` takes back.
    for (std.enums.values(Mode)) |m| try testing.expectEqual(m, modeNamed(modeName(m)));
}

test "attention is a glyph in its status colour, the rest muted" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const session = try attentionSpans(a, .{ .urgent = 2, .warn = 1 });
    try testing.expectEqual(@as(usize, 5), session.len);
    try testing.expectEqualStrings("✕", session[0].text);
    try testing.expectEqual(w.Role.err, session[0].role);
    try testing.expectEqualStrings(" 2", session[1].text);
    try testing.expectEqual(w.Role.muted, session[1].role);
    try testing.expectEqualStrings("▲", session[3].text);
    try testing.expectEqual(@as(usize, 0), (try attentionSpans(a, .{ .info = 3 })).len);
    const pane = try paneAttention(a, .{ .urgent = 1, .info = 1 });
    try testing.expectEqualStrings("✕", pane[0].text);
    try testing.expectEqual(w.Role.muted, pane[1].role);
    try testing.expectEqualStrings("◆", (try paneAttention(a, .{ .info = 1 }))[0].text);
    try testing.expectEqual(@as(usize, 0), (try paneAttention(a, .{})).len);
}

test "a reload keeps the signal flag and the ids its requests changed" {
    const t = std.testing;
    const c = std.c;
    var fds: [2]c.fd_t = undefined;
    try t.expectEqual(@as(c_int, 0), c.socketpair(c.AF.UNIX, c.SOCK.STREAM, 0, &fds));
    defer _ = c.close(fds[1]);
    // An event comes before the first reply.
    const replies =
        \\{"id":9,"item":{"type":"theme.changed"}}
        \\{"id":1,"ok":{"sessions":[]}}
        \\{"id":2,"ok":{"panes":[]}}
        \\
    ;

    try t.expectEqual(@as(isize, replies.len), c.write(fds[1], replies, replies.len));
    var conn = proto.Connection.init(t.allocator, fds[0]);
    conn.protocol = .ndjson;
    var client: proto.Client = .{
        .connection = conn,
        .options = .{
            .tool = "venomx",
            .hello = .{ .identity = .{ .name = "test", .version = "0" } },
        },
    };

    defer client.deinit();
    const stopped: std.atomic.Value(bool) = .init(false);
    var long = std.heap.ArenaAllocator.init(t.allocator);
    defer long.deinit();
    var ctx: menu_cli.Ctx = .{
        .a = long.allocator(),
        .io = undefined,
        .environ = .empty,
        .call = .{ .client = &client, .stopped = &stopped },
    };

    var state: State = .{
        .ctx = &ctx,
        .io = undefined,
        .config = .{},
        .list = &.{},
        .history = .{},
        .near = null,
        .input = .init(t.allocator, .{ .placeholder = "filter" }),
        .rank_arena = .init(t.allocator),
        .world_arena = .init(t.allocator),
        .folder_arena = .init(t.allocator),
    };

    defer state.input.deinit();
    defer state.rank_arena.deinit();
    defer state.world_arena.deinit();
    defer state.folder_arena.deinit();
    try state.reload();
    try t.expect(state.world != null);
    try t.expect(ctx.call.signal);
    try t.expectEqual(@as(i64, 3), ctx.call.next_id);
    try t.expectEqual(long.allocator().ptr, ctx.a.ptr);
}

test "ctrl+r asks for an app on the picked folder" {
    try testing.expect(action(w.keys.testKey('r', .{ .ctrl = true })) == .app);
}
