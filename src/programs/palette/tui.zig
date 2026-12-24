//! `venomx palette`: the command palette as a small full-screen program,
//! meant for a popup (the `venomx.palette` float preset). One box to go to
//! anything and run anything: an input line, the list of actions and places
//! on the left, and on the right what the picked row is and what can be done
//! with it. A narrow box shows one side at a time. Its keys are on the
//! screen's key line (`keys.hint`).
//!
//! It uses public verbs only: it moves the screen as the launchpad's switch
//! mode does, and runs actions with `screen.run` from its own pane, on the
//! pane it was opened from.

const std = @import("std");
const cli = @import("cli");
const term = @import("venom-term");
const w = term.widgets;
const actions = @import("actions.zig");
const model = @import("model.zig");
const launchpad = @import("../launchpad/root.zig");
const switcher = launchpad.switch_mode;
const host_layer = @import("../host.zig");
const Hint = host_layer.Hint;
const okValue = host_layer.okValue;
const keys = @import("../../core/root.zig").keys;
const surface_rows = @import("../../ui/root.zig").surface_rows;
const Allocator = std.mem.Allocator;
const Ctx = launchpad.cli.Ctx;
const Key = term.Input.Key;
const Surface = term.Surface;
const Outcome = cli.Local.Outcome;

/// From this width the two sides stand beside each other.
const wide_cols = 96;

/// How often it looks, 20 ms apart, for the screen that shows it.
const max_waits = 25;

const Side = enum { results, about };

/// What a key does. `edit` is the input line's.
const Press = enum { none, back, up, down, page_up, page_down, enter, side, side_right, side_left, edit };

fn press(key: Key) Press {
    if (!w.keys.pressed(key)) return .none;
    const named = w.keys.named;
    const ctrl = w.keys.ctrl;
    if (named(key, .escape) or ctrl(key, 'c')) return .back;
    if (named(key, .enter)) return .enter;
    if (named(key, .up) or ctrl(key, 'p') or ctrl(key, 'k')) return .up;
    if (named(key, .down) or ctrl(key, 'n') or ctrl(key, 'j')) return .down;
    if (named(key, .page_up)) return .page_up;
    if (named(key, .page_down)) return .page_down;
    if (named(key, .tab)) return .side;
    if (ctrl(key, 'l')) return .side_right;
    if (ctrl(key, 'h')) return .side_left;
    return .edit;
}

/// A place to close, by the action that does it when that was picked.
const Closing = struct { row: switcher.Row, action: ?[]const u8 = null };

const State = struct {
    ctx: *Ctx,
    from: model.Source,
    /// What the pane the actions are for is called.
    beside: []const u8 = "",
    input: w.TextInput,
    /// The action that asks for a workspace, by its index, and what was
    /// typed before it did.
    asking: ?usize = null,
    typed_before: []const u8 = "",
    items: []model.Item = &.{},
    lines: []model.Line = &.{},
    selected: usize = 0,
    top: usize = 0,
    side: Side = .results,
    /// The picked row of the right side.
    deed: usize = 0,
    /// What a `y` closes.
    confirm: ?Closing = null,
    /// Why the last thing was not done, and what was.
    err: ?[]const u8 = null,
    info: ?[]const u8 = null,
    /// What `items` and `lines` are in; and what `from.rows` is in.
    arena: std.heap.ArenaAllocator,
    world_arena: std.heap.ArenaAllocator,
    declared: ?Keys = null,

    fn deinit(self: *State) void {
        self.input.deinit();
        self.arena.deinit();
        self.world_arena.deinit();
    }

    fn rerank(self: *State) !void {
        _ = self.arena.reset(.retain_capacity);
        const a = self.arena.allocator();
        const query = self.input.value();
        self.items = if (self.asking == null)
            try model.list(a, self.from, query)
        else
            try model.numbers(a, self.from, query);
        self.lines = try model.lines(a, self.items);
        self.selected = @min(self.selected, self.items.len -| 1);
    }

    /// Reads the sessions, workspaces and panes again.
    fn reload(self: *State) !void {
        self.from.rows = &.{};
        _ = self.world_arena.reset(.retain_capacity);
        const long = self.ctx.a;
        self.ctx.a = self.world_arena.allocator();
        defer self.ctx.a = long;
        switch (try switcher.load(self.ctx)) {
            .ok => |world| {
                self.from.rows = world.rows;
                self.from.here = world.here;
            },
            .failure => |why| self.err = try long.dupe(u8, why.text),
        }
    }

    fn picked(self: *const State) ?model.Item {
        return if (self.items.len == 0) null else self.items[self.selected];
    }

    fn place(self: *const State) ?switcher.Row {
        const item = self.picked() orelse return null;
        return if (item.what == .place) self.from.rows[item.what.place] else null;
    }

    fn deeds(self: *const State, buf: *[3]model.Deed) []const model.Deed {
        return model.deeds(self.from, self.place() orelse return &.{}, buf);
    }

    fn select(self: *State, at: usize) void {
        self.selected = @min(at, self.items.len -| 1);
        self.deed = 0;
        self.err = null;
        self.info = null;
    }
};

/// Runs the palette in this terminal until something is done or it is
/// closed. `near` is the pane the actions are for.
pub fn run(
    ctx: *Ctx,
    gpa: Allocator,
    io: std.Io,
    env: *std.process.Environ.Map,
    near: ?[]const u8,
) !Outcome {
    const listed = try ctx.request("keys.list", .{});
    // Without the right to read them, the built-in keys.
    const loaded = (if (okValue(listed)) |v| try keys.fromList(ctx.a, v) else null) orelse
        try keys.builtinLoaded(ctx.a);
    var state: State = .{
        .ctx = ctx,
        .from = .{ .actions = try actions.load(ctx.a, &loaded), .near = near },
        .input = .init(gpa, .{}),
        .arena = .init(gpa),
        .world_arena = .init(gpa),
    };
    defer state.deinit();
    if (near) |id| switch (try launchpad.cli.paneInfo(ctx, id)) {
        .ok => |x| state.beside = if (x.title.len > 0) x.title else x.pane,
        // It is gone, so there is nothing to act on.
        .failure => state.from.near = null,
    };
    // The program can be up before the screen shows its popup.
    const in_pane = ctx.environ.getPosix("VENOMX_PANE") != null;
    for (0..max_waits) |_| {
        try state.reload();
        if (!in_pane or state.from.here.screen != null) break;
        try io.sleep(.fromMilliseconds(20), .awake);
    }
    for (state.from.rows) |r| if (r.id) |id| if (near) |n| if (std.mem.eql(u8, id, n)) {
        state.beside = try ctx.a.dupe(u8, r.name);
    };
    try state.rerank();
    try ctx.call.subscribe(&.{});
    try followSignal(ctx, gpa);

    var host = term.Host.init(gpa, io, env, .{ .suspend_key = false }) catch |err| return .{
        .failure = .{ .code = "unavailable", .message = @errorName(err) },
    };
    defer host.deinit();
    var stale = true;
    while (true) {
        if (ctx.call.signal) {
            try followSignal(ctx, gpa);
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
            .key => |key| if (try handle(&state, key, host.surface.height)) return .{ .status = 0 },
            else => {},
        }
    }
}

/// One key; true when the palette is done.
fn handle(state: *State, key: Key, height: u16) !bool {
    if (state.confirm) |closing| {
        // Only y closes, not a second enter; any other key keeps it.
        if (!w.keys.pressed(key)) return false;
        state.confirm = null;
        if (key.codepoint != 'y') return false;
        if (closing.action) |name| return runAction(state, name);
        try closePlace(state, closing.row);
        return false;
    }

    var buf: [3]model.Deed = undefined;
    const deeds = state.deeds(&buf);
    const page = height -| 3;
    const in_about = state.side == .about;
    switch (press(key)) {
        .none => {},
        .back => {
            if (in_about) {
                state.side = .results;
            } else if (state.asking != null) {
                try state.input.setText(state.typed_before);
                const at = state.asking.?;
                state.asking = null;
                try state.rerank();
                for (state.items, 0..) |x, i| if (x.what == .action and x.what.action == at)
                    state.select(i);
            } else return true;
        },
        .up => if (in_about) {
            state.deed -|= 1;
        } else state.select(state.selected -| 1),
        .down => if (in_about) {
            state.deed = @min(state.deed + 1, deeds.len -| 1);
        } else state.select(state.selected + 1),
        .page_up => if (!in_about) state.select(state.selected -| page),
        .page_down => if (!in_about) state.select(state.selected + page),
        .side => state.side = if (in_about or deeds.len == 0) .results else .about,
        .side_right => if (deeds.len > 0) {
            state.side = .about;
        },
        .side_left => if (in_about) {
            state.side = .results;
        } else {
            // Without the Kitty protocol `ctrl+h` is backspace.
            state.input.backspace();
            state.select(0);
            try state.rerank();
        },
        .enter => return enter(state, if (in_about) deeds[state.deed] else .go),
        .edit => {
            if (in_about) {
                if (w.keys.named(key, .backspace)) state.side = .results;
                return false;
            }
            const result = try state.input.handleKey(key) orelse return false;
            if (result == .edited) {
                state.select(0);
                try state.rerank();
            }
        },
    }
    return false;
}

/// Does what is picked; true when the palette is done.
fn enter(state: *State, deed: model.Deed) !bool {
    const item = state.picked() orelse {
        state.err = "nothing matches";
        return false;
    };
    switch (item.what) {
        .action => |i| {
            const action = state.from.actions[i];
            if (closes(state, action.name)) |row| {
                state.confirm = .{ .row = row, .action = action.name };
                state.err = null;
                return false;
            }
            if (!action.asks) return runAction(state, action.name);
            state.typed_before = try state.ctx.a.dupe(u8, state.input.value());
            state.asking = i;
            state.input.clear();
            state.select(0);
            try state.rerank();
            return false;
        },
        .number => |n| {
            const name = state.from.actions[state.asking.?].name;
            return runAction(state, try std.fmt.allocPrint(state.ctx.a, "{s} {d}", .{ name, n }));
        },
        .place => |i| {
            const row = state.from.rows[i];
            switch (deed) {
                .go => return done(state, try switcher.go(state.ctx, state.from.here, row)),
                .move_pane => return runAction(state, try std.fmt.allocPrint(
                    state.ctx.a,
                    "pane-to-workspace {d}",
                    .{row.number},
                )),
                .close => {
                    state.confirm = .{ .row = row };
                    state.err = null;
                    return false;
                },
            }
        },
    }
}

/// What the action `name` closes, for the palette to ask first: its key was
/// not pressed, and a wrong row is one `enter` away. Null for any other.
fn closes(state: *const State, name: []const u8) ?switcher.Row {
    const kind: switcher.Kind = if (std.mem.eql(u8, name, "close-pane"))
        .pane
    else if (std.mem.eql(u8, name, "close-workspace")) .workspace else return null;
    const id = (if (kind == .pane) state.from.near else state.from.here.workspace) orelse
        return null;
    for (state.from.rows) |r| {
        if (r.kind != kind) continue;
        if (std.mem.eql(u8, id, (if (kind == .pane) r.id else r.workspace) orelse "")) return r;
    }
    return null;
}

/// Runs an action line (`zoom`, `pane-to-workspace 3`) in the screen that
/// shows the palette, as if its key were pressed there.
fn runAction(state: *State, line: []const u8) !bool {
    const end = std.mem.indexOfScalar(u8, line, ' ') orelse line.len;
    const candidate: launchpad.commands.Candidate = .{
        .name = line[0..end],
        .summary = "",
        .grant = "local",
    };
    return done(state, try launchpad.commands.run(state.ctx, line, candidate, state.from.near));
}

/// A refusal stays on screen; else the palette is done.
fn done(state: *State, refused: ?[]const u8) bool {
    state.err = refused orelse return true;
    state.info = null;
    return false;
}

fn closePlace(state: *State, row: switcher.Row) !void {
    const label = try switcher.label(state.ctx.a, row);
    if (try switcher.close(state.ctx, row)) |why| {
        state.err = why;
        return;
    }
    state.side = .results;
    state.select(state.selected);
    state.info = try std.fmt.allocPrint(state.ctx.a, "closed {s}", .{label});
    // The pane the actions are for may have gone with it.
    if (state.from.near) |id| if (try launchpad.cli.paneInfo(state.ctx, id) == .failure) {
        state.from.near = null;
    };
    try state.reload();
    try state.rerank();
}

// The key line.

const Keys = enum { run, place, about, ask, confirm };

const run_hints = [_]Hint{
    .{ .key = "enter", .label = "run" },
    .{ .key = "escape", .label = "close" },
};
const place_hints = [_]Hint{
    .{ .key = "enter", .label = "go there" },
    .{ .key = "tab", .label = "what you can do with it" },
    .{ .key = "escape", .label = "close" },
};
const about_hints = [_]Hint{
    .{ .key = "enter", .label = "do it" },
    .{ .key = "escape", .label = "back" },
};
const ask_hints = [_]Hint{
    .{ .key = "enter", .label = "this one" },
    .{ .key = "escape", .label = "back" },
};
const confirm_hints = [_]Hint{
    .{ .key = "y", .label = "close" },
    .{ .key = "escape", .label = "keep" },
};

/// Names the keys that work now on the screen's key line, when they change.
fn declare(state: *State) !void {
    const pane = state.ctx.environ.getPosix("VENOMX_PANE") orelse return;
    const now: Keys = if (state.confirm != null)
        .confirm
    else if (state.side == .about)
        .about
    else if (state.asking != null)
        .ask
    else if (state.place() != null) .place else .run;
    if (state.declared == now) return;
    state.declared = now;
    try state.ctx.call.hint(pane, switch (now) {
        .run => &run_hints,
        .place => &place_hints,
        .about => &about_hints,
        .ask => &ask_hints,
        .confirm => &confirm_hints,
    }, false);
}

// Drawing.

/// The drawing theme with the session's signal.
var popup_theme: w.Theme = w.Theme.default;
const theme = &popup_theme;

fn followSignal(ctx: *Ctx, gpa: Allocator) !void {
    popup_theme = try ctx.call.signalTheme(gpa, ctx.environ.getPosix("VENOMX_PANE"));
}

/// A part of the surface: `width` cells from `x`.
const Column = struct { x: u16, width: u16 };

fn draw(state: *State, s: *Surface) !void {
    if (s.width == 0 or s.height == 0) return;
    // What one frame needs goes with it.
    var scratch = std.heap.ArenaAllocator.init(state.arena.child_allocator);
    defer scratch.deinit();
    const a = scratch.allocator();
    try s.clear(.{ .width = s.width, .height = s.height }, theme.style(.normal));
    try surface_rows.input(
        s,
        .{ .width = s.width, .height = 1 },
        surface_rows.inputLook(theme),
        state.input.value(),
        state.input.cursor,
        if (state.asking) |i|
            try std.fmt.allocPrint(a, "{s} a number or a name", .{state.from.actions[i].title})
        else
            "go to anything, run anything",
    );
    if (state.side == .about) s.setCursor(null);
    if (s.height < 4) return;

    const is_wide = s.width >= wide_cols;
    const left: u16 = if (is_wide) s.width * 3 / 5 else s.width;
    if (is_wide or state.side == .results) try drawResults(state, a, s, left);
    if (is_wide) {
        for (2..s.height - 1) |y| _ = try text(s, left, @intCast(y), 1, "│", .faint);
        try drawAbout(state, a, s, .{ .x = left + 2, .width = s.width - left - 2 });
    } else if (state.side == .about) {
        try drawAbout(state, a, s, .{ .x = surface_rows.content_x, .width = s.width - 2 });
    }
    try drawBottom(state, a, s);
}

fn text(s: *Surface, x: u16, y: u16, width: u16, what: []const u8, role: w.Role) !u16 {
    return w.text.drawText(s, x, y, width, what, role, theme, .{ .ellipsis = true });
}

/// The list starts under a free line, and ends above the bottom line.
const first_row = 2;

fn drawResults(state: *State, a: Allocator, s: *Surface, width: u16) !void {
    const room = s.height - first_row - 1;
    if (state.items.len == 0) {
        _ = try text(s, 1, first_row, width -| 1, "nothing matches", .faint);
        return;
    }
    const at = for (state.lines, 0..) |line, i| {
        if (line == .item and line.item == state.selected) break i;
    } else 0;
    state.top = w.list.scrollTop(.{
        .top = state.top,
        .selected = at,
        // The heading over the first row comes into view with it.
        .first = if (at > 0 and state.lines[at - 1] == .heading) at - 1 else at,
        .count = state.lines.len,
        .room = room,
    }, {}, w.list.oneLine);
    for (state.lines[state.top..], 0..) |line, i| {
        if (i >= room) break;
        const y: u16 = @intCast(first_row + i);
        switch (line) {
            .blank => {},
            .heading => |section| _ = try text(s, 1, y, width -| 1, switch (section) {
                .pane => try std.fmt.allocPrint(a, "On {s}", .{state.beside}),
                .places => "Go to",
                .venomx => "venomx",
                .numbers => "Workspaces",
            }, .muted),
            .item => |n| try drawItem(state, a, s, y, width, n),
        }
    }
}

fn drawItem(state: *State, a: Allocator, s: *Surface, y: u16, width: u16, n: usize) !void {
    const is_picked = n == state.selected;
    // Without the focus the picked row keeps its place, not its bar.
    const has_bar = is_picked and state.side == .results;
    _ = try surface_rows.row(
        s,
        .{ .y = y, .width = width, .height = 1 },
        surface_rows.rowLook(theme),
        has_bar,
    );
    const over: ?term.Style = if (has_bar) theme.style(.selection) else null;

    var name: []const u8 = undefined;
    var detail: []const u8 = "";
    var right: []const w.Span = &.{};
    switch (state.items[n].what) {
        .action => |i| {
            const action = state.from.actions[i];
            name = action.title;
            if (action.key.len > 0)
                right = try a.dupe(w.Span, &.{.{ .text = action.key, .role = .muted }});
        },
        .number => |number| {
            const row = model.workspaceAt(state.from, number);
            name = try std.fmt.allocPrint(a, "{d} {s}", .{ number, if (row) |r| r.name else "" });
            detail = if (row) |r| try count(a, r.count, "pane") else "new";
        },
        .place => |i| {
            const row = state.from.rows[i];
            name = try placeName(a, row);
            detail = switch (row.kind) {
                .session => try count(a, row.count, "workspace"),
                .workspace => try count(a, row.count, "pane"),
                .pane => try std.fmt.allocPrint(
                    a,
                    "{s}:{d}  {s}",
                    .{ row.session_name, row.number, row.title },
                ),
            };
            right = try stateOf(a, row);
        },
    }

    const right_width: u16 = @intCast(@min(w.text.spansWidth(right), width));
    const room = width -| right_width -| 3;
    var spans: std.ArrayList(w.Span) = .empty;
    try boldMatches(a, &spans, name, state.input.value());
    if (detail.len > 0) try spans.appendSlice(a, &.{
        .{ .text = "  " },
        .{ .text = detail, .role = .faint },
    });
    _ = try w.text.drawSpans(s, surface_rows.content_x, y, room, spans.items, theme, .{
        .ellipsis = true,
        .overlay = over,
    });
    _ = try w.text.drawSpans(s, width -| right_width -| 1, y, right_width, right, theme, .{
        .overlay = over,
    });
}

/// `name` with the letters that `query` matches in bold.
fn boldMatches(
    a: Allocator,
    spans: *std.ArrayList(w.Span),
    name: []const u8,
    query: []const u8,
) !void {
    const hit = try a.alloc(bool, name.len);
    launchpad.tui.marks(name, query, hit);
    var start: usize = 0;
    while (start < name.len) {
        var end = start + 1;
        while (end < name.len and hit[end] == hit[start]) end += 1;
        try spans.append(a, .{
            .text = name[start..end],
            .style = if (hit[start]) .{ .bold = true } else null,
        });
        start = end;
    }
}

fn count(a: Allocator, n: usize, what: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{d} {s}{s}", .{ n, what, if (n == 1) "" else "s" });
}

fn placeName(a: Allocator, row: switcher.Row) ![]const u8 {
    return switch (row.kind) {
        .session => std.fmt.allocPrint(a, "Session {s}", .{row.name}),
        .workspace => std.fmt.allocPrint(a, "Workspace {d} {s}", .{ row.number, row.name }),
        .pane => row.name,
    };
}

/// The state of a place: what needs attention, or that it is hidden or over.
fn stateOf(a: Allocator, row: switcher.Row) ![]const w.Span {
    if (row.kind != .pane) return launchpad.tui.attentionSpans(a, row.attention);
    if (row.exited) return a.dupe(w.Span, &.{.{ .text = "exited", .role = .muted }});
    const needs_you = row.attention.urgent + row.attention.warn > 0;
    if (row.stashed and !needs_you)
        return a.dupe(w.Span, &.{.{ .text = "minimized", .role = .muted }});
    return launchpad.tui.paneAttention(a, row.attention);
}

/// What the picked row is, and what can be done with it.
fn drawAbout(state: *State, a: Allocator, s: *Surface, col: Column) !void {
    const item = state.picked() orelse return;
    var y: u16 = first_row;
    switch (item.what) {
        .action => |i| {
            const action = state.from.actions[i];
            _ = try text(s, col.x, y, col.width, action.title, .normal);
            y = try paragraph(a, s, y + 1, col, action.what, .secondary);
            if (action.key.len > 0) y = try pair(s, y + 1, col, "key", action.key);
            _ = try pair(s, if (action.key.len > 0) y else y + 1, col, "name", action.name);
        },
        .number => |n| {
            const row = model.workspaceAt(state.from, n);
            const title = try std.fmt.allocPrint(a, "Workspace {d}", .{n});
            _ = try text(s, col.x, y, col.width, title, .normal);
            if (row) |r| {
                _ = try drawPanes(state, s, y + 2, col, r);
            } else _ = try text(s, col.x, y + 1, col.width, "Nothing is on it yet.", .secondary);
        },
        .place => |i| {
            const row = state.from.rows[i];
            _ = try text(s, col.x, y, col.width, try placeName(a, row), .normal);
            y += 2;
            var buf: [3]model.Deed = undefined;
            const deeds = state.deeds(&buf);
            if (row.kind == .pane) {
                const home = state.ctx.environ.getPosix("HOME");
                y = try pair(s, y, col, "title", row.title);
                if (row.cwd) |cwd|
                    y = try pair(s, y, col, "in", try launchpad.tui.shortPath(a, cwd, home));
                const at = try std.fmt.allocPrint(a, "{s}, workspace {d}", .{
                    row.session_name, row.number,
                });
                y = try pair(s, y, col, "on", at);
            } else y = try drawPanes(state, s, y, col, row);
            y += 1;
            for (deeds, 0..) |deed, n| {
                if (y >= s.height - 1) break;
                const is_picked = state.side == .about and n == state.deed;
                try drawDeed(state, a, s, y, col, deed, row.stashed, is_picked);
                y += 1;
            }
        },
    }
}

fn drawDeed(
    state: *State,
    a: Allocator,
    s: *Surface,
    y: u16,
    col: Column,
    deed: model.Deed,
    stashed: bool,
    is_picked: bool,
) !void {
    _ = try surface_rows.row(
        s,
        .{ .x = col.x -| 1, .y = y, .width = col.width + 1, .height = 1 },
        surface_rows.rowLook(theme),
        is_picked,
    );
    const what = switch (deed) {
        .go => if (stashed) "Restore" else "Go there",
        .move_pane => try std.fmt.allocPrint(a, "Move {s} here", .{state.beside}),
        .close => "Close it…",
    };
    _ = try w.text.drawText(s, col.x, y, col.width, what, .normal, theme, .{
        .ellipsis = true,
        .overlay = if (is_picked) theme.style(.selection) else null,
    });
}

/// The panes of a workspace, or of a whole session. Gives the row after
/// them, and leaves room for the deeds.
fn drawPanes(state: *State, s: *Surface, from: u16, col: Column, of: switcher.Row) !u16 {
    var y = from;
    const last = s.height -| 6;
    for (state.from.rows) |r| {
        if (r.kind != .pane or !std.mem.eql(u8, r.session, of.session)) continue;
        if (of.workspace) |id| if (!std.mem.eql(u8, id, r.workspace orelse "")) continue;
        if (y >= last) {
            _ = try text(s, col.x, y, col.width, "…", .muted);
            return y + 1;
        }
        _ = try w.text.drawSpans(s, col.x, y, col.width, &.{
            .{ .text = r.name, .role = .secondary },
            .{ .text = "  " },
            .{ .text = r.title, .role = .faint },
        }, theme, .{ .ellipsis = true });
        y += 1;
    }
    if (y > from) return y;
    _ = try text(s, col.x, y, col.width, "no panes", .faint);
    return y + 1;
}

/// A label and its value on one row. Gives the next.
fn pair(s: *Surface, y: u16, col: Column, label: []const u8, value: []const u8) !u16 {
    if (value.len == 0 or y >= s.height - 1) return y;
    _ = try text(s, col.x, y, col.width, label, .muted);
    _ = try text(s, col.x + 7, y, col.width -| 7, value, .secondary);
    return y + 1;
}

/// `what`, wrapped at words. Gives the row after it.
fn paragraph(
    a: Allocator,
    s: *Surface,
    from: u16,
    col: Column,
    what: []const u8,
    role: w.Role,
) !u16 {
    var wrapped: w.text.Wrapped = .empty;
    const spans = [_]w.Span{.{ .text = what, .role = role }};
    try w.text.wrap(a, &wrapped, &spans, col.width);
    var y = from;
    for (wrapped.lines.items) |line| {
        if (y >= s.height - 1) break;
        _ = try w.text.drawLine(s, col.x, y, col.width, &spans, &wrapped, line, theme, .{});
        y += 1;
    }
    return y;
}

/// The bottom line: a question, why something was refused, or what was done.
fn drawBottom(state: *State, a: Allocator, s: *Surface) !void {
    const mark: w.Span, const words: []const u8, const role: w.Role = if (state.confirm) |closing| .{
        .{ .text = "▲ ", .role = .warn },
        try std.fmt.allocPrint(a, "close {s}{s}? y closes", .{
            try switcher.label(a, closing.row),
            if (closing.row.kind == .pane) "" else " and every pane in it",
        }),
        .normal,
    } else if (state.err) |why|
        .{ .{ .text = "✕ ", .role = .err }, why, .err }
    else if (state.info) |what|
        .{ .{ .text = "● ", .role = .ok }, what, .muted }
    else
        return;
    _ = try w.text.drawSpans(
        s,
        0,
        s.height - 1,
        s.width,
        &.{ mark, .{ .text = words, .role = role } },
        theme,
        .{ .ellipsis = true },
    );
}

test "the keys that move, change sides and close" {
    const k = w.keys.testKey;
    const named = w.keys.testNamed;
    const Case = struct { key: Key, want: Press };
    for ([_]Case{
        .{ .key = named(.escape), .want = .back },
        .{ .key = named(.enter), .want = .enter },
        .{ .key = named(.tab), .want = .side },
        .{ .key = k('l', .{ .ctrl = true }), .want = .side_right },
        .{ .key = k('h', .{ .ctrl = true }), .want = .side_left },
        .{ .key = k('j', .{ .ctrl = true }), .want = .down },
        .{ .key = k('p', .{ .ctrl = true }), .want = .up },
        .{ .key = k('p', .{}), .want = .edit },
    }) |c| try std.testing.expectEqual(c.want, press(c.key));
}
