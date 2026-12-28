//! The top line of the attach screen: the session block, the workspaces,
//! the pane blocks, the mode chip and every status segment, fitted to the
//! screen's width, drawn, and hit by a click. It reads `App` and writes only
//! its own `TopLine` (and, for a click, runs what the click names); the
//! segments' content lives in `shared_state.zig`, their layout in `status_tray.layout`.

const std = @import("std");
const term = @import("venom-term");
const app_mod = @import("app.zig");
const edges = @import("pane_border.zig");
const cs = @import("term_chrome").status;
const ac = @import("shared_state.zig");
const minimized = @import("minimized.zig");
const pane_name = @import("../core/root.zig").pane_name;
const status_tray = @import("status_tray.zig");
const sessions_seg = @import("sessions_segment.zig");
const styles = @import("style.zig");
const pane_text = @import("pane_text.zig");
const keys = @import("../core/root.zig").keys;
const notify_history = @import("../ui/root.zig").notify_history;
const Slot = @import("../core/root.zig").float_geometry.Slot;
const text_width = term.widgets.text;
const Value = std.json.Value;
const json = @import("proto").json;
const Surface = term.Surface;
const Style = term.Style;
const App = app_mod.App;
const PaneView = app_mod.PaneView;
const Overlay = app_mod.Overlay;
const Workspace = app_mod.Workspace;
const trimBlank = app_mod.trimBlank;
const cellsU16 = app_mod.cellsU16;
const pwdOf = App.pwdOf;

/// What the top line keeps between frames, and what the last
/// `statusItems` laid out for `draw` and `click` to read.
pub const TopLine = struct {
    /// Hash of the listed panes' processes and cwds as the pane blocks
    /// last showed them (`statusKey`).
    status_key: u64 = 0,
    /// The pane blocks, as data for `drawPanes`: the item's text is not
    /// parsed to find them. Arena memory, valid only while `draw` runs (or
    /// until the next `statusItems`).
    pane_blocks: []const PaneBlock = &.{},
    /// The workspace entries, as data for `drawWorkspaces`; valid while
    /// `draw` runs (or until the next `statusItems`).
    workspace_entries: []const WorkspaceEntry = &.{},
    /// The step the last `statusItems` fitted the line at.
    fit: TopFit = .full,
    /// The mode chip the session item ends with (`statusItemsAt`), or
    /// empty; valid while `draw` runs (or until the next `statusItems`).
    session_chip: []const u8 = "",
    /// Ids `toggle-segment` flipped on this screen (owned).
    toggled: std.ArrayList([]u8) = .empty,
    /// The minute the clock last showed, so `App.tick` redraws on the next.
    shown_minute: i64 = -1,

    pub fn deinit(self: *TopLine, a: std.mem.Allocator) void {
        for (self.toggled.items) |t| a.free(t);
        self.toggled.deinit(a);
    }

    /// Forget what the last `statusItems` laid out: its arena is going.
    fn dropItems(self: *TopLine) void {
        self.pane_blocks = &.{};
        self.workspace_entries = &.{};
        self.session_chip = "";
    }
};

/// A workspace holding a pane with attention.
pub const attention_mark = "▲";
/// After a workspace another screen shows.
const elsewhere_mark = "⧉";
/// Between two workspace entries.
const workspace_gap = "  ";

/// One workspace entry of the top line (`workspacesText`, `drawWorkspaces`).
pub const WorkspaceEntry = struct {
    /// The workspace's id (borrowed), for a click on the entry.
    id: []const u8 = "",
    /// `<n> <name>`, or the `venomx.workspaces` template's text.
    label: []const u8,
    active: bool,
    attention: bool,
    /// A pane's `mark` tag, drawn after the label when there is no attention.
    mark: ?edges.Mark = null,
    /// Another screen shows it (`elsewhere_mark` after the label).
    elsewhere: bool = false,
};

/// The session drawers' markers, one segment per slot: the left one first
/// on the left, the right one last on the right, by the default lists.
pub const drawer_left_id = "venomx.drawer-left";
pub const drawer_right_id = "venomx.drawer-right";
/// A drawer's name in its marker is cut to this many cells.
const drawer_name_cells = 16;

/// How a drawer marker shows its drawer on this screen.
pub const DrawerState = enum { closed, open, focused, attention };

/// Focus wins; a drawer that needs you says so whether open or closed.
pub fn drawerState(shown: bool, focused: bool, attention: bool) DrawerState {
    if (focused) return .focused;
    if (attention) return .attention;
    return if (shown) .open else .closed;
}

/// ` ◧ name ` for the left slot, ` name ◨ ` for the right one: the glyph
/// on the drawer's side, `▲` after the name (before it on the right)
/// while it needs you. An empty name leaves the glyph.
pub fn drawerText(
    a: std.mem.Allocator,
    slot: Slot,
    name: []const u8,
    state: DrawerState,
) ![]const u8 {
    const mark = if (state == .attention) attention_mark else "";
    const parts: [3][]const u8 = switch (slot) {
        .left => .{ "◧", name, mark },
        .right => .{ mark, name, "◨" },
    };
    var out: std.ArrayList(u8) = .empty;
    for (parts) |part| if (part.len > 0) {
        try out.print(a, " {s}", .{part});
    };
    try out.append(a, ' ');
    return out.items;
}

test drawerState {
    const cases = [_]struct { shown: bool, focused: bool, attention: bool, want: DrawerState }{
        .{ .shown = false, .focused = false, .attention = false, .want = .closed },
        .{ .shown = true, .focused = false, .attention = false, .want = .open },
        .{ .shown = true, .focused = true, .attention = true, .want = .focused },
        .{ .shown = false, .focused = false, .attention = true, .want = .attention },
        .{ .shown = true, .focused = false, .attention = true, .want = .attention },
    };
    for (cases) |c| try std.testing.expectEqual(
        c.want,
        drawerState(c.shown, c.focused, c.attention),
    );
}

test drawerText {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { slot: Slot, name: []const u8, state: DrawerState, want: []const u8 }{
        .{ .slot = .left, .name = "panes", .state = .open, .want = " ◧ panes " },
        .{ .slot = .right, .name = "log", .state = .closed, .want = " log ◨ " },
        .{ .slot = .left, .name = "panes", .state = .attention, .want = " ◧ panes ▲ " },
        .{ .slot = .right, .name = "log", .state = .attention, .want = " ▲ log ◨ " },
        .{ .slot = .left, .name = "", .state = .focused, .want = " ◧ " },
    };
    for (cases) |c| try std.testing.expectEqualStrings(
        c.want,
        try drawerText(a, c.slot, c.name, c.state),
    );
}

/// A pane block in the status line: its title or process is cut to
/// `process_cells`, its cwd loses its start past `cwd_cells`.
const process_cells = 24;
const cwd_cells = 20;
const block_sep = " › ";
/// The pane blocks keep at least this many cells when other items crowd them.
const blocks_min: usize = 12;
/// A crowded line shortens each block's text to no fewer cells than this,
/// `…` included, before it cuts the blocks' end.
const block_min_cells: usize = 4;
/// The status line lists at most this many panes.
const max_listed = 64;

/// One pane's block in the status line (`panesText`, `drawPanes`).
const PaneBlock = struct {
    cwd: []const u8,
    process: []const u8,
    focus: bool,
    /// The process is a shell prompt title, so narrow cuts keep its tail.
    prompt: bool = false,
    /// The glyph of the app in the pane, drawn before the text with a space
    /// after it; empty for none.
    glyph: []const u8 = "",
    /// The pane a click on the block focuses; empty for none.
    pane: []const u8 = "",
    /// A pane this screen does not draw: dimmed, after its `Away.glyph`.
    away: ?Away = null,
    /// A minimized pane that needs you (the count: one of them does): in
    /// `warn`, not dimmed.
    warn: bool = false,

    /// The block that stands for every minimized pane.
    fn isCount(self: PaneBlock) bool {
        return self.away == .minimized and self.pane.len == 0;
    }
};

/// Why a listed pane is not on this screen.
const Away = enum {
    /// A float of the layer this screen hides (`toggle-floats`).
    hidden,
    /// Stashed, for every screen.
    minimized,

    /// What leads its block, with the space after it.
    fn lead(self: ?Away) []const u8 {
        return switch (self orelse return "") {
            .hidden => "⊘ ",
            .minimized => "▁ ",
        };
    }
};

/// The blocks as status text: ` [⊘ |▁ ]cwd › process `, one space between.
fn blocksText(a: std.mem.Allocator, blocks: []const PaneBlock) ![]const u8 {
    var line: std.ArrayList(u8) = .empty;
    for (blocks, 0..) |blk, i| {
        if (i > 0) try line.append(a, ' ');
        const sep = if (blk.cwd.len > 0 and blk.process.len > 0) block_sep else "";
        try line.print(
            a,
            " {s}{s}{s}{s}{s}{s}",
            .{
                Away.lead(blk.away),
                blk.glyph,
                if (blk.glyph.len > 0) " " else "",
                blk.cwd,
                sep,
                blk.process,
            },
        );
        try line.append(a, ' ');
    }
    return line.items;
}

/// The cells `blocksText` gives `blocks`: ` cwd › process `, one
/// space between blocks.
fn blocksWidth(blocks: []const PaneBlock) usize {
    var w: usize = 0;
    for (blocks, 0..) |blk, i| {
        if (i > 0) w += 1;
        w += blockWidth(blk);
    }
    return w;
}

fn blockWidth(blk: PaneBlock) usize {
    const both = blk.cwd.len > 0 and blk.process.len > 0;
    const sep: usize = if (both) text_width.width(block_sep) else 0;
    var w = 2 + text_width.width(blk.cwd) + sep + text_width.width(blk.process);
    w += text_width.width(Away.lead(blk.away));
    if (blk.glyph.len > 0) w += text_width.width(blk.glyph) + 1;
    return w;
}

/// The block at `col` cells into the blocks' text; null on a gap or past
/// the end.
fn blockAt(blocks: []const PaneBlock, col: usize) ?usize {
    for (blocks, 0..) |blk, i| {
        const x = blockStart(blocks, i);
        if (col >= x and col < x + blockWidth(blk)) return i;
    }
    return null;
}

/// How many cells into the blocks' text block `i` starts.
fn blockStart(blocks: []const PaneBlock, i: usize) usize {
    return blocksWidth(blocks[0..i]) + @intFromBool(i > 0);
}

/// The minimized panes' blocks folded into one count, ` ▁ 2 ` or, while one
/// of them needs you, ` ▁ 2 ▲ `. They come last in `blocks`. `a` is an arena.
fn foldMinimized(a: std.mem.Allocator, blocks: []const PaneBlock) ![]const PaneBlock {
    const first = for (blocks, 0..) |blk, i| {
        if (blk.away == .minimized) break i;
    } else return blocks;
    const warn = for (blocks[first..]) |blk| {
        if (blk.warn) break true;
    } else false;
    const count: PaneBlock = .{
        .cwd = "",
        .process = try std.fmt.allocPrint(a, "{d}{s}", .{
            blocks.len - first,
            if (warn) " " ++ attention_mark else "",
        }),
        .focus = false,
        .away = .minimized,
        .warn = warn,
    };
    return std.mem.concat(a, PaneBlock, &.{ blocks[0..first], &.{count} });
}

/// The blocks folded to the focused one (else the first) and a `+n`
/// block for the others, which focuses nothing on a click. The minimized
/// panes' count stays after them. `a` is an arena.
fn foldBlocks(a: std.mem.Allocator, all: []const PaneBlock) ![]const PaneBlock {
    const counted = all.len > 0 and all[all.len - 1].isCount();
    const blocks = if (counted) all[0 .. all.len - 1] else all;
    if (blocks.len < 2) return all;
    var keep: usize = 0;
    for (blocks, 0..) |blk, i| if (blk.focus) {
        keep = i;
        break;
    };
    const out = try a.alloc(PaneBlock, if (counted) 3 else 2);
    if (counted) out[2] = all[all.len - 1];
    out[0] = blocks[keep];
    out[1] = .{
        .cwd = "",
        .process = try std.fmt.allocPrint(a, "+{d}", .{blocks.len - 1}),
        .focus = false,
    };
    return out;
}

test foldBlocks {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const blocks = [_]PaneBlock{
        .{ .cwd = "", .process = "vim", .focus = false, .pane = "p0" },
        .{ .cwd = "", .process = "zsh", .focus = true, .pane = "p1" },
        .{ .cwd = "", .process = "top", .focus = false, .pane = "p2" },
    };
    const folded = try foldBlocks(arena.allocator(), &blocks);
    try t.expectEqual(@as(usize, 2), folded.len);
    try t.expectEqualStrings("zsh", folded[0].process);
    try t.expectEqualStrings("+2", folded[1].process);
    try t.expectEqualStrings("", folded[1].pane);
    try t.expectEqual(@as(usize, 1), (try foldBlocks(arena.allocator(), blocks[0..1])).len);
}

test foldMinimized {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    var blocks = [_]PaneBlock{
        .{ .cwd = "", .process = "vim", .focus = false, .pane = "p0" },
        .{ .cwd = "", .process = "zsh", .focus = true, .pane = "p1" },
        .{ .cwd = "", .process = "top", .focus = false, .pane = "p2", .away = .minimized },
        .{ .cwd = "", .process = "make", .focus = false, .pane = "p3", .away = .minimized },
    };
    const folded = try foldMinimized(x, &blocks);
    try t.expectEqualStrings(" vim   zsh   ▁ 2 ", try blocksText(x, folded));
    try t.expectEqual(@as(usize, 12), blockStart(folded, 2));
    // The others fold around the count.
    try t.expectEqualStrings(" zsh   +1   ▁ 2 ", try blocksText(x, try foldBlocks(x, folded)));

    blocks[3].warn = true;
    const warned = try foldMinimized(x, &blocks);
    try t.expectEqualStrings(" vim   zsh   ▁ 2 ▲ ", try blocksText(x, warned));
    // Nothing minimized, nothing to fold.
    try t.expectEqual(@as(usize, 2), (try foldMinimized(x, blocks[0..2])).len);
}

/// The workspace entry at `col` cells into `workspacesText`; null on a
/// gap or past the end.
fn workspaceAt(entries: []const WorkspaceEntry, col: usize) ?usize {
    var x: usize = 0;
    for (entries, 0..) |e, i| {
        if (i > 0) x += text_width.width(workspace_gap);
        var w = text_width.width(e.label);
        if (e.elsewhere) w += 1 + text_width.width(elsewhere_mark);
        if (e.attention) w += 1 + text_width.width(attention_mark);
        if (e.mark) |m| w += 1 + text_width.width(m.glyph);
        if (col >= x and col < x + w) return i;
        x += w;
    }
    return null;
}

/// The most cells each of the `widths` may keep so that their sum is at
/// most `room`: the widest give way first, none below `floor` (a text
/// already narrower stays whole). Null when even `floor` does not fit.
fn shareCells(widths: []const usize, room: usize, floor: usize) ?usize {
    var cap: usize = 0;
    for (widths) |w| cap = @max(cap, w);
    while (true) : (cap -= 1) {
        var sum: usize = 0;
        for (widths) |w| sum += @min(w, cap);
        if (sum <= room) return cap;
        if (cap <= floor) return null;
    }
}

test shareCells {
    const t = std.testing;
    try t.expectEqual(@as(?usize, 10), shareCells(&.{ 10, 3 }, 13, 4));
    try t.expectEqual(@as(?usize, 7), shareCells(&.{ 10, 3, 9 }, 17, 4));
    try t.expectEqual(@as(?usize, 4), shareCells(&.{ 10, 10 }, 8, 4));
    try t.expectEqual(@as(?usize, null), shareCells(&.{ 10, 10 }, 7, 4));
    try t.expectEqual(@as(?usize, 0), shareCells(&.{}, 0, 4));
}

test blockAt {
    const t = std.testing;
    // " vim   zsh ": vim at 0..4, a gap at 5, zsh at 6..10.
    const blocks = [_]PaneBlock{
        .{ .cwd = "", .process = "vim", .focus = true },
        .{ .cwd = "", .process = "zsh", .focus = false },
    };
    try t.expectEqual(@as(?usize, 0), blockAt(&blocks, 0));
    try t.expectEqual(@as(?usize, 0), blockAt(&blocks, 4));
    try t.expectEqual(@as(?usize, null), blockAt(&blocks, 5));
    try t.expectEqual(@as(?usize, 1), blockAt(&blocks, 6));
    try t.expectEqual(@as(?usize, null), blockAt(&blocks, 11));
}

test workspaceAt {
    const t = std.testing;
    // "1 shell  2 logs ▲  3": 1 at 0..6, a gap at 7..8, 2 at 9..16, 3 at 19.
    const entries = [_]WorkspaceEntry{
        .{ .label = "1 shell", .active = true, .attention = false },
        .{ .label = "2 logs", .active = false, .attention = true },
        .{ .label = "3", .active = false, .attention = false },
    };
    try t.expectEqual(@as(?usize, 0), workspaceAt(&entries, 0));
    try t.expectEqual(@as(?usize, 0), workspaceAt(&entries, 6));
    try t.expectEqual(@as(?usize, null), workspaceAt(&entries, 7));
    try t.expectEqual(@as(?usize, 1), workspaceAt(&entries, 9));
    try t.expectEqual(@as(?usize, 1), workspaceAt(&entries, 16));
    try t.expectEqual(@as(?usize, null), workspaceAt(&entries, 17));
    try t.expectEqual(@as(?usize, 2), workspaceAt(&entries, 19));
    try t.expectEqual(@as(?usize, null), workspaceAt(&entries, 20));
}

pub const session_name_cells = 24;
pub const workspace_name_cells = 16;
/// A narrow top line cuts workspace names to this many cells, `…` included.
const short_workspace_cells = 8;

/// How far a narrow top line has given way, in drop order: each step
/// keeps the ones before it. The session block and every `▲` stay.
pub const TopFit = enum {
    full,
    /// The minimized panes fold to their count.
    folded_minimized,
    /// The panes fold to the focused one and a `+n`.
    folded_panes,
    /// The clock is gone.
    no_clock,
    /// Sessions without attention fold into a dim `+n`.
    folded_sessions,
    /// The sessions segment is one `sessions ▲n`.
    session_count,
    /// Workspace names are cut with `…` to `short_workspace_cells`.
    short_workspaces,
    /// The mode chip is one letter.
    short_mode,

    pub fn clock(self: TopFit) bool {
        return @backingInt(self) <= @backingInt(TopFit.folded_panes);
    }

    pub fn foldPanes(self: TopFit) bool {
        return @backingInt(self) >= @backingInt(TopFit.folded_panes);
    }

    pub fn foldMinimizedPanes(self: TopFit) bool {
        return self != .full;
    }

    pub fn sessionsForm(self: TopFit) sessions_seg.Form {
        return switch (self) {
            .full, .folded_minimized, .folded_panes, .no_clock => .all,
            .folded_sessions => .folded,
            else => .count,
        };
    }

    pub fn shortWorkspaces(self: TopFit) bool {
        return @backingInt(self) >= @backingInt(TopFit.short_workspaces);
    }

    pub fn shortMode(self: TopFit) bool {
        return self == .short_mode;
    }
};

/// The segments the drop order keeps whole; the rest give way by priority.
const fitted_segments = [_][]const u8{
    "venomx.session",
    "venomx.nested",
    "venomx.mode",
    "venomx.workspaces",
    "venomx.sessions",
    "venomx.clock",
    "venomx.pane",
};

/// The top line. Its left side reads as three zones whose grounds step
/// down: the session block in the signal (with the mode chip a cell
/// after the name in a special mode), closed by the fang cut; the
/// workspaces on `ash`, closed by a quieter `◤` in ash; the panes on the
/// line's own ground. Other neighbours are split by a `│` rule.
pub fn draw(self: *App, surface: *Surface) !void {
    const y = self.statusRow().?;
    const base = self.chrome.statusBar();
    try surface.clear(.{ .y = y, .width = self.cols, .height = 1 }, self.groundStyle());
    const bar = self.barRect(y);
    try surface.clear(bar.region(), base);
    // What the pane blocks show, even while the prompt covers them, so
    // the damage path does not keep falling back to full renders.
    self.top_line.status_key = statusKey(self);

    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const items = try statusItems(self, arena.allocator());
    defer self.top_line.dropItems();

    var started = [3]bool{ false, false, false };
    var rule = self.chrome.inactiveBorder();
    rule.bg = base.bg;
    // The left item before the one being drawn, and where it ends: its
    // zone closes in the separator that follows it.
    var prev: ?[]const u8 = null;

    var prev_end: u16 = 0;
    for (try placeBar(self, arena.allocator(), items)) |placed| {
        const side = @backingInt(placed.side);
        if (side == 0) {
            if (prev) |id| try closeZone(self, surface, y, id, prev_end, placed);
        } else if (started[side] and placed.x >= 2 and drawerSlot(placed.id) == null)
            try surface.text(
                .{ .x = placed.x - 2, .y = y, .width = 1, .height = 1 },
                "│",
                rule,
            );
        started[side] = true;
        const region: term.Region = .{
            .x = placed.x,
            .y = y,
            .width = bar.x +| bar.width -| placed.x,
            .height = 1,
        };
        if (std.mem.eql(u8, placed.id, "venomx.session")) {
            try drawSession(self, surface, region, placed.text);
        } else if (std.mem.eql(u8, placed.id, "venomx.mode") or
            std.mem.eql(u8, placed.id, "venomx.nested"))
        {
            const is_mode = std.mem.eql(u8, placed.id, "venomx.mode");
            try surface.text(
                region,
                placed.text,
                if (is_mode) styles.modeChip(self.chrome) else styles.modeLabel(self.chrome),
            );
        } else if (std.mem.eql(u8, placed.id, "venomx.workspaces")) {
            try drawWorkspaces(self, surface, region, placed.text);
        } else if (std.mem.eql(u8, placed.id, "venomx.panes")) {
            try drawPanes(self, surface, placed.x, y, placed.text);
        } else if (std.mem.eql(u8, placed.id, "venomx.sessions")) {
            try drawSessions(self, arena.allocator(), surface, region, placed.text);
        } else if (drawerSlot(placed.id)) |slot| {
            if (try drawerMarker(self, arena.allocator(), slot)) |m|
                try surface.text(region, placed.text, drawerStyle(self.chrome, m.state));
        } else try surface.text(
            region,
            placed.text,
            styles.barStyle(self.chrome, placed.style),
        );
        if (side == 0) {
            prev = placed.id;
            prev_end = placed.x +| cellsU16(placed.text);
        }
    }

    // The last zone closes even when nothing follows it.
    if (prev) |id| try closeZone(self, surface, y, id, prev_end, null);
}

/// The tray laid out in the bar: its columns start at the bar's left edge.
fn placeBar(self: *const App, a: std.mem.Allocator, items: []const cs.Item) ![]cs.Placed {
    const bar = self.barRect(0);
    const placed = try status_tray.layout(a, items, bar.width);
    for (placed) |*p| {
        p.x +|= bar.x;
        if (p.members.len == 0) continue;
        const members = try a.dupe(cs.Span, p.members);
        for (members) |*m| m.x +|= bar.x;
        p.members = members;
    }
    return placed;
}

/// The separator after left item `id` (which ends at `end`), before
/// `next` (null: none). After the session, the fang cut in the signal,
/// on ash when the workspaces follow; after the workspaces, a cell of
/// ash and the `◤` in ash; else the `│` rule before `next`.
fn closeZone(
    self: *const App,
    surface: *Surface,
    y: u16,
    id: []const u8,
    end: u16,
    next: ?cs.Placed,
) !void {
    const c = self.chrome;
    const base = c.statusBar();
    const ash = c.color(c.theme.roles.selection);
    const bar = self.barRect(y);
    const limit = if (next) |n| n.x else bar.x +| bar.width;
    const cell = struct {
        fn put(s: *Surface, x: u16, row: u16, lim: u16, text: []const u8, st: Style) !void {
            if (x < lim) try s.text(.{ .x = x, .y = row, .width = 1, .height = 1 }, text, st);
        }
    }.put;

    if (std.mem.eql(u8, id, "venomx.session")) {
        const onto_workspaces = if (next) |n|
            std.mem.eql(u8, n.id, "venomx.workspaces")
        else
            false;
        var fang = c.text(c.signalSwatch());
        fang.bg = if (onto_workspaces) ash else base.bg;
        try cell(surface, end, y, limit, self.support.fangCut(), fang);
        if (onto_workspaces) {
            var x = end +| 1;
            while (x < limit) : (x += 1) try cell(surface, x, y, limit, " ", .{ .bg = ash });
        }
    } else if (std.mem.eql(u8, id, "venomx.workspaces")) {
        var cut = c.text(c.theme.roles.selection);
        cut.bg = base.bg;
        try cell(surface, end, y, limit, " ", .{ .bg = ash });
        try cell(surface, end +| 1, y, limit, self.support.fangCut(), cut);
    } else if (drawerSlot(id) != null) {
        // A drawer marker is set off by its gap alone, as on the right.
    } else if (next) |n| if (n.x >= 2) {
        var rule = c.inactiveBorder();
        rule.bg = base.bg;
        try surface.text(.{ .x = n.x - 2, .y = y, .width = 1, .height = 1 }, "│", rule);
    };
}

/// The session block in the signal; when it ends with the mode chip
/// (`session_chip`), a cell of the screen's ground before the chip.
fn drawSession(
    self: *const App,
    surface: *Surface,
    region: term.Region,
    text: []const u8,
) !void {
    const chip = self.top_line.session_chip;
    if (chip.len == 0 or !std.mem.endsWith(u8, text, chip) or text.len < chip.len + 1)
        return surface.text(region, text, self.chrome.sessionBlock());
    const name = text[0 .. text.len - chip.len - 1];
    try surface.text(region, name, self.chrome.sessionBlock());
    const gap_x = region.x +| cellsU16(name);
    if (gap_x >= region.x +| region.width) return;
    try surface.text(
        .{ .x = gap_x, .y = region.y, .width = 1, .height = 1 },
        " ",
        .{},
    );
    const chip_x = gap_x + 1;
    if (chip_x >= region.x +| region.width) return;
    try surface.text(
        .{
            .x = chip_x,
            .y = region.y,
            .width = region.x +| region.width - chip_x,
            .height = 1,
        },
        chip,
        styles.modeChip(self.chrome),
    );
}

fn barred(st: Style, bar: Style) Style {
    var out = st;
    out.bg = bar.bg;
    return out;
}

/// The workspace list `1 shell  2 logs ▲` on `ash`: the current workspace
/// in `fg` bold, the others `fg_dim`; `▲` in `warn` marks a workspace with
/// a pane that has attention, and the current one with attention is a
/// `warn` fill. Drawn from `workspace_entries`, cut where the layout cut
/// `text`.
fn drawWorkspaces(
    self: *const App,
    surface: *Surface,
    region: term.Region,
    text: []const u8,
) !void {
    const c = self.chrome;
    var bar = c.statusBar();
    bar.bg = c.color(c.theme.roles.selection);
    var active = c.text(c.theme.roles.fg);
    active.bold = true;
    active.bg = bar.bg;
    var inactive = c.text(c.theme.roles.fg_dim);
    inactive.bg = bar.bg;
    var mark = c.text(c.theme.roles.warn);
    mark.bg = bar.bg;
    var alarm = c.fill(c.theme.roles.warn, c.theme.roles.bg);
    alarm.bold = true;
    var x = region.x;
    const right = region.x +| @min(region.width, cellsU16(text));
    for (self.top_line.workspace_entries, 0..) |e, i| {
        const label_style = if (e.active and e.attention)
            alarm
        else if (e.active)
            active
        else
            inactive;
        const pieces = [_]struct { []const u8, Style }{
            .{ if (i > 0) workspace_gap else "", bar },
            .{ e.label, label_style },
            .{ if (e.elsewhere) " " ++ elsewhere_mark else "", inactive },
            .{ if (e.attention) " " else "", if (e.active) alarm else bar },
            .{ if (e.attention) attention_mark else "", if (e.active) alarm else mark },
            .{ if (e.mark != null) " " else "", bar },
            .{ if (e.mark) |m| m.glyph else "", if (e.mark) |m| barred(m.style, bar) else bar },
        };
        for (pieces) |piece| {
            if (piece[0].len == 0) continue;
            if (x >= right) return;
            try surface.text(
                .{ .x = x, .y = region.y, .width = right - x, .height = 1 },
                piece[0],
                piece[1],
            );
            x +|= cellsU16(piece[0]);
        }
    }
}

/// The sessions segment: the current session in `fg` and bold, the
/// others `muted`, each attention mark in its level's colour. Cut where
/// the layout cut `text`.
fn drawSessions(
    self: *const App,
    a: std.mem.Allocator,
    surface: *Surface,
    region: term.Region,
    text: []const u8,
) !void {
    const bar = self.chrome.statusBar();
    var current = self.chrome.text(self.chrome.theme.roles.fg);
    current.bold = true;
    current.bg = bar.bg;
    var other = self.chrome.mutedText();
    other.bg = bar.bg;
    const right = region.x +| @min(region.width, cellsU16(text));
    var x = region.x;
    const ps = try sessions_seg.parts(
        a,
        self.shared.sessions.items,
        if (self.target == .session) self.target.session else "",
        self.top_line.fit.sessionsForm(),
    );

    for (ps, 0..) |p, i| {
        const pieces = [_]struct { []const u8, Style }{
            .{ if (i > 0) sessions_seg.separator else "", other },
            .{ p.label, if (p.current) current else other },
            .{ if (p.mark.len > 0) " " else "", other },
            .{ p.mark, styles.barStyle(self.chrome, cs.levelStyle(p.level)) },
        };
        for (pieces) |piece| {
            if (piece[0].len == 0) continue;
            if (x >= right) return;
            try surface.text(
                .{ .x = x, .y = region.y, .width = right - x, .height = 1 },
                piece[0],
                piece[1],
            );
            x +|= cellsU16(piece[0]);
        }
    }
}

/// The pane blocks on the line's ground: each pane `cwd › process`, the
/// focused one in `fg` with its process bold, the others `muted`; a
/// float hidden here `faint` after `⊘`, a minimized pane after `▁` (in
/// `warn` while it needs you). Drawn from `pane_blocks`, cut
/// where the layout cut `text` (its `…` stays).
fn drawPanes(self: *const App, surface: *Surface, at: u16, y: u16, text: []const u8) !void {
    const c = self.chrome;
    const bar = c.statusBar();
    const full = blocksWidth(self.top_line.pane_blocks);
    const shown = text_width.width(text);
    const cut = shown < full;
    const right: u16 = at +| @as(u16, @intCast(if (cut) shown -| 1 else shown));
    var x = at;
    for (self.top_line.pane_blocks, 0..) |blk, i| {
        if (i > 0) x +|= 1;
        var st = if (blk.warn)
            c.text(c.theme.roles.warn)
        else if (blk.away != null)
            c.faintText()
        else if (blk.focus)
            c.text(c.theme.roles.fg)
        else
            c.mutedText();
        st.bg = bar.bg;
        var bold = st;
        bold.bold = blk.focus;
        const sep = if (blk.cwd.len > 0 and blk.process.len > 0) block_sep else "";
        const parts = [_]struct { []const u8, Style }{ .{ " ", st }, .{
            Away.lead(blk.away),
            st,
        }, .{ blk.glyph, st }, .{ if (blk.glyph.len > 0) " " else "", st }, .{ blk.cwd, st }, .{ sep, st }, .{ blk.process, bold }, .{ " ", st } };
        for (parts) |part| if (part[0].len > 0) {
            if (x >= right) break;
            const w = cellsU16(part[0]);
            try surface.text(
                .{ .x = x, .y = y, .width = right - x, .height = 1 },
                part[0],
                part[1],
            );
            x +|= w;
        };
    }

    if (cut and right < self.barRect(y).x +| self.barRect(y).width) {
        try surface.text(.{ .x = right, .y = y, .width = 1, .height = 1 }, "…", bar);
    }
}

/// What the pane blocks are drawn from, so a change redraws them:
/// damage-only renders patch pane cells, not the bar.
pub fn statusKey(self: *const App) u64 {
    if (!self.shared.status.wants("venomx.panes")) return 0;
    var h = std.hash.Wyhash.init(0);
    var buf: [max_listed]*PaneView = undefined;
    for (listedPanes(self, &buf)) |p| {
        h.update(self.borderTitle(p));
        h.update("\x00");
        h.update(pwdOf(p) orelse "");
        h.update("\x01");
    }
    var obuf: [max_listed]*Overlay = undefined;
    for (workspaceFloats(self, &obuf, true)) |o| {
        h.update(o.pane);
        h.update("\x02");
        if (self.shared.pane(o.pane)) |info| h.update(
            info.cmdline orelse info.process orelse info.argv0 orelse "",
        );
        h.update("\x03");
    }
    if (self.active) |w| for (self.shared.panes.items) |*p| if (p.stash) |x| {
        if (!std.mem.eql(u8, x.workspace, w)) continue;
        h.update(p.id);
        h.update(pane_name.name(App.awayParts(p)));
        h.update("\x05");
        h.update(programOf(self, p.id));
        h.update(self.markOf(p.id).glyph);
        h.update("\x04");
    };
    return h.final();
}

/// Whether a pane of workspace `w` (tiled, floating, a popup or minimized)
/// has attention.
fn workspaceAttention(self: *const App, w: *const Workspace) bool {
    for (w.nodes) |n| if (n.pane) |id| if (self.level(id) != .none) return true;
    for (self.overlays.list.items) |o| if (std.mem.eql(u8, o.workspace, w.id) and
        self.level(o.pane) != .none) return true;
    for (self.shared.panes.items) |p| if (p.stash) |x| if (p.level != .none and
        std.mem.eql(u8, x.workspace, w.id)) return true;
    return false;
}

/// The workspace list text, `<n> <name>` per workspace (`[ ▲]` after one with
/// attention), two spaces between, and `workspace_entries` for it. `n` is
/// the workspace's number (leader N selects the workspace drawn with N).
/// `a` must be an arena: the result and the builder's growth are never
/// freed one by one, and an error part-way leaves them to the arena.
/// With `short`, default names longer than `short_workspace_cells` are cut with `…`.
fn workspacesText(self: *App, a: std.mem.Allocator, short: bool) ![]const u8 {
    const entries = try a.alloc(WorkspaceEntry, self.workspaces.items.len);
    var n: usize = 0;
    // A `venomx.workspaces` template renders each workspace.
    const format = self.shared.status.format("venomx.workspaces");
    for (self.workspaces.items) |*w| {
        const is_active = self.active != null and std.mem.eql(u8, self.active.?, w.id);
        const label: []const u8 = if (format) |f| blk: {
            const vars: Vars = .{
                .app = self,
                .a = a,
                .workspace = w,
                .clock = clockNow(self),
            };
            break :blk (try cs.template.renderSource(a, f, .segment, vars.lookup())) orelse "";
        } else blk: {
            var nbuf: [128]u8 = undefined;
            const full = workspaceLabel(&nbuf, w.name);
            const name = if (short and text_width.width(full) > short_workspace_cells)
                try std.fmt.allocPrint(
                    a,
                    "{s}…",
                    .{trimBlank(text_width.fitPrefix(full, short_workspace_cells - 1))},
                )
            else
                full;
            break :blk try std.fmt.allocPrint(
                a,
                "{d}{s}{s}",
                .{ w.number, if (name.len > 0) " " else "", name },
            );
        };
        if (label.len == 0) continue;
        // `⤢` after the shown workspace's name while this screen zooms a pane.
        const marked = if (is_active and self.zoomed() != null)
            try std.fmt.allocPrint(a, "{s} ⤢", .{label})
        else
            label;
        const attention = workspaceAttention(self, w);
        entries[n] = .{
            .id = w.id,
            .label = marked,
            .active = is_active,
            .attention = attention,
            .mark = if (attention) null else self.workspaceMark(w),
            .elsewhere = !is_active and self.shownElsewhere(w.id),
        };
        n += 1;
    }

    self.top_line.workspace_entries = entries[0..n];
    var ws: std.ArrayList(u8) = .empty;
    for (self.top_line.workspace_entries, 0..) |e, i| {
        try ws.print(
            a,
            "{s}{s}{s}{s}{s}{s}",
            .{
                if (i > 0) workspace_gap else "",
                e.label,
                if (e.elsewhere) " " ++ elsewhere_mark else "",
                if (e.attention) " " ++ attention_mark else "",
                if (e.mark != null) " " else "",
                if (e.mark) |m| m.glyph else "",
            },
        );
    }

    return ws.items;
}

/// This screen's drawer in `slot`, its marker state and its name (the
/// title it was set with, else what the server names its pane by,
/// cleaned and cut to `drawer_name_cells`); null for an empty slot.
fn drawerMarker(self: *const App, a: std.mem.Allocator, slot: Slot) !?struct {
    state: DrawerState,
    name: []const u8,
} {
    const o = self.sessionDrawer(slot) orelse return null;
    const focused = if (self.focus) |f| std.mem.eql(u8, f, o.pane) else false;
    const state = drawerState(o.shown, focused, self.level(o.pane) != .none);
    const own = if (o.geometry.title.len > 0) o.geometry.title else self.serverName(o.pane);
    var nbuf: [256]u8 = undefined;
    const name = trimBlank(text_width.fitPrefix(edges.clean(&nbuf, own), drawer_name_cells));
    return .{ .state = state, .name = try a.dupe(u8, name) };
}

fn drawerSlot(id: []const u8) ?Slot {
    if (std.mem.eql(u8, id, drawer_left_id)) return .left;
    if (std.mem.eql(u8, id, drawer_right_id)) return .right;
    return null;
}

/// A drawer marker on the bar: `fg` while open, the signal in bold while
/// focused, `muted` while closed, `warn` while it needs you.
fn drawerStyle(c: term.theme.Chrome, state: DrawerState) Style {
    var st = c.text(switch (state) {
        .focused => c.signalSwatch(),
        .open => c.theme.roles.fg,
        .closed => c.theme.roles.muted,
        .attention => c.theme.roles.warn,
    });
    st.bold = state == .focused;
    st.bg = c.statusBar().bg;
    return st;
}

/// The pane the top line takes as focused: a popup or a drawer stands
/// for the pane it took the focus from, so opening one changes nothing
/// there.
fn barFocus(self: *const App) ?[]const u8 {
    var id = self.focus orelse return null;
    for (0..8) |_| {
        const o = self.overlay(id) orelse return id;
        if (o.layer != .popup and o.layer != .drawer) return id;
        id = o.back orelse return null;
    }
    return null;
}

fn barFocused(self: *const App) ?*PaneView {
    return self.pane(barFocus(self) orelse return null);
}

/// The panes the status line lists: the active workspace's tiled panes in
/// layout order, its shown floats bottom to top, then the focused pane
/// when none of those is (the one pane of a pane-target screen). Never
/// a popup. At most `max_listed`.
fn listedPanes(self: *const App, buf: *[max_listed]*PaneView) []*PaneView {
    var n: usize = 0;
    var listed_focus = false;
    const bar_focus = barFocus(self);
    switch (self.target) {
        .session => if (self.activeWorkspace()) |w| {
            for (w.nodes) |node| if (node.kind == .pane) if (self.pane(node.pane.?)) |p| {
                if (n == buf.len) break;
                buf[n] = p;
                n += 1;
                if (bar_focus) |f| listed_focus = listed_focus or
                    std.mem.eql(u8, f, p.stream.pane);
            };
            var obuf: [max_listed]*Overlay = undefined;
            for (workspaceFloats(self, &obuf, false)) |o| if (self.pane(o.pane)) |p| {
                if (n == buf.len) break;
                buf[n] = p;
                n += 1;
                if (bar_focus) |f| listed_focus = listed_focus or
                    std.mem.eql(u8, f, p.stream.pane);
            };
        },
        .pane => {},
    }
    if (!listed_focus and n < buf.len) if (barFocused(self)) |p| {
        buf[n] = p;
        n += 1;
    };
    return buf[0..n];
}

/// The active workspace's floats this screen shows (`hidden` false) or
/// hides with `leader f` (true), by z from the bottom. At most `max_listed`.
fn workspaceFloats(self: *const App, buf: *[max_listed]*Overlay, hidden: bool) []*Overlay {
    if (self.target != .session or self.overlays.floats_hidden != hidden) return buf[0..0];
    const active = self.active orelse return buf[0..0];
    var n: usize = 0;
    for (self.overlays.list.items) |*o| {
        if (o.layer != .float or !std.mem.eql(u8, o.workspace, active)) continue;
        if (n == buf.len) break;
        // Insertion by z keeps the order the floats are drawn in.
        var i = n;
        while (i > 0 and buf[i - 1].z > o.z) : (i -= 1) buf[i] = buf[i - 1];
        buf[i] = o;
        n += 1;
    }
    return buf[0..n];
}

/// A hidden float's block: it has no stream here, so no cwd or
/// OSC 2 title; its process is what the daemon reports runs in it, else its float title, else
/// its pane ID.
fn hiddenBlock(self: *const App, a: std.mem.Allocator, o: *const Overlay) !PaneBlock {
    const reported: ?[]const u8 = if (self.shared.pane(o.pane)) |x|
        x.cmdline orelse x.process orelse x.argv0
    else
        null;
    var proc = try processText(a, reported orelse o.geometry.title);
    if (proc.len == 0) proc = o.pane;
    return .{ .cwd = "", .process = proc, .focus = false, .away = .hidden };
}

/// A process name for a block: cleaned like a title line, without a login
/// shell's leading `-`, cut to `process_cells`.
fn processText(a: std.mem.Allocator, raw: []const u8) ![]const u8 {
    var proc = trimBlank(edges.clean(try a.alloc(u8, raw.len), raw));
    if (proc.len > 1 and proc[0] == '-') proc = proc[1..];
    return trimBlank(text_width.fitPrefix(proc, process_cells));
}

/// A minimized pane's block: its state mark, as it has no frame to show it
/// on, then the block it had while shown: app glyph, and title or `format`.
fn minimizedBlock(
    self: *const App,
    a: std.mem.Allocator,
    info: *const ac.PaneInfo,
    format: ?[]const u8,
) !PaneBlock {
    const title: BlockTitle = if (format) |f| blk: {
        const vars: Vars = .{ .app = self, .a = a, .away = info, .clock = clockNow(self) };
        const text = try cs.template.renderSource(a, f, .segment, vars.lookup());
        break :blk .{ .text = text orelse info.id };
    } else try minimized.nameOf(a, info);
    const mark = self.markOf(info.id).glyph;
    const app_glyph = try glyphOf(self, a, info.id);
    return .{
        .cwd = "",
        .process = title.text,
        .prompt = title.prompt,
        .focus = false,
        .glyph = if (app_glyph.len > 0)
            try std.fmt.allocPrint(a, "{s} {s}", .{ mark, app_glyph })
        else
            mark,
        .pane = info.id,
        .away = .minimized,
        .warn = self.paneNeedsYou(info.id),
    };
}

/// A title as a block shows it (`blockTitle`).
pub const BlockTitle = struct {
    text: []const u8,
    /// It looks like a shell prompt (`PaneBlock.prompt`).
    prompt: bool = false,
};

/// `title` cleaned like a title line and cut with `…` past `process_cells`;
/// one that looks like a shell prompt loses its start instead of its end,
/// so the directory stays visible. `id` when the title is empty.
pub fn blockTitle(a: std.mem.Allocator, title: []const u8, id: []const u8) !BlockTitle {
    var text = trimBlank(edges.clean(try a.alloc(u8, title.len), title));
    const prompt = isShellPrompt(text);
    if (text_width.width(text) > process_cells) {
        if (prompt) {
            text = try tailCells(a, text, process_cells);
        } else text = try std.fmt.allocPrint(
            a,
            "{s}…",
            .{trimBlank(text_width.fitPrefix(text, process_cells - 1))},
        );
    }
    return .{ .text = if (text.len > 0) text else id, .prompt = prompt };
}

/// One pane's taskbar block: its border title (`borderTitle`, as
/// `attach.host_title` writes it), or the pane ID when that is empty.
fn titleBlock(self: *const App, a: std.mem.Allocator, p: *const PaneView) !PaneBlock {
    const title = try blockTitle(a, self.borderTitle(p), p.stream.pane);
    const is_focus = if (barFocus(self)) |f| std.mem.eql(u8, f, p.stream.pane) else false;
    return .{
        .cwd = "",
        .process = title.text,
        .focus = is_focus,
        .pane = p.stream.pane,
        .prompt = title.prompt,
    };
}

/// One pane's block: its cwd (OSC 7, `~`-shortened) and
/// process (`processOf`, without a login shell's leading `-`), both
/// cleaned like a title line; the pane ID when it has neither.
fn paneBlock(self: *const App, a: std.mem.Allocator, p: *const PaneView) !PaneBlock {
    const raw_cwd = try pane_text.rightPart(a, pwdOf(p), self.home, self.local_host);
    var cwd = trimBlank(edges.clean(try a.alloc(u8, raw_cwd.len), raw_cwd));
    cwd = try tailCells(a, cwd, cwd_cells);
    var proc = try processText(a, self.processOf(p));
    if (cwd.len == 0 and proc.len == 0) proc = p.stream.pane;
    const is_focus = if (barFocus(self)) |f| std.mem.eql(u8, f, p.stream.pane) else false;
    return .{ .cwd = cwd, .process = proc, .focus = is_focus };
}

/// The program a pane runs, for its app glyph: the server's sampled
/// foreground process, else the pane's spawn `argv[0]`, else the first
/// word of the active command line.
fn programOf(self: *const App, id: []const u8) []const u8 {
    const info = self.shared.pane(id) orelse return "";
    if (info.process) |x| if (x.len > 0) return x;
    if (info.argv0) |x| if (x.len > 0) return x;
    const line = info.cmdline orelse return "";
    return std.mem.sliceTo(std.mem.trimStart(u8, line, " \t"), ' ');
}

/// The glyph before a pane's block (`app_glyph.zig`); empty for none. A
/// host that cannot draw the plain symbols (a non-UTF-8 locale or the Linux
/// console) gets none in `unicode` mode.
fn glyphOf(self: *const App, a: std.mem.Allocator, id: []const u8) ![]const u8 {
    const mode = self.shared.status.app_glyphs;
    if (mode == .unicode and !self.support.heavy) return "";
    return try self.app_glyphs.resolve(a, mode, programOf(self, id)) orelse "";
}

/// The pane blocks' text, as wide as `drawPanes` draws them, and
/// `pane_blocks` for it, folded as `fit` says (`foldMinimized`,
/// `foldBlocks`).
/// `a` must be an arena (see `workspacesText`).
fn panesText(self: *App, a: std.mem.Allocator, fit: TopFit) ![]const u8 {
    var buf: [max_listed]*PaneView = undefined;
    var listed = listedPanes(self, &buf);
    // `.panes = .focused` lists the focused pane alone.
    const entry = self.shared.status.segment("venomx.panes");
    if (entry != null and entry.?.panes == .focused) {
        if (barFocused(self)) |p| {
            buf[0] = p;
            listed = buf[0..1];
        } else listed = buf[0..0];
    }

    // Floats this screen hides keep a dimmed block at the end.
    var obuf: [max_listed]*Overlay = undefined;
    const hidden = if (entry != null and entry.?.panes == .focused)
        obuf[0..0]
    else
        workspaceFloats(self, &obuf, true);

    // The minimized ones come last, in the order they were minimized.
    const only_focused = entry != null and entry.?.panes == .focused;
    const put_away: []const *const ac.PaneInfo = if (only_focused or self.target != .session)
        &.{}
    else if (self.active) |w| try self.shared.stashedIn(a, w) else &.{};

    const here = @min(listed.len + hidden.len, max_listed);
    const all = try a.alloc(PaneBlock, here + put_away.len);
    const format = if (entry) |e| e.format else null;
    for (all[here..], put_away) |*blk, info|
        blk.* = try minimizedBlock(self, a, info, format);
    const blocks = all[0..listed.len];
    for (all[listed.len..here], hidden[0 .. here - listed.len]) |*blk, o|
        blk.* = try hiddenBlock(
            self,
            a,
            o,
        );

    for (listed, blocks) |p, *blk| blk.* = if (format) |f| .{
        // A custom item template is one part, cut from its end.
        .cwd = "",
        .process = blk: {
            const vars: Vars = .{ .app = self, .a = a, .pane = p, .clock = clockNow(self) };
            break :blk (try cs.template.renderSource(
                a,
                f,
                .segment,
                vars.lookup(),
            )) orelse p.stream.pane;
        },
        .focus = if (barFocus(self)) |id| std.mem.eql(u8, id, p.stream.pane) else false,
        .pane = p.stream.pane,
    } else try titleBlock(self, a, p);

    for (listed, blocks) |p, *blk| blk.glyph = try glyphOf(self, a, p.stream.pane);

    var folded: []const PaneBlock = all;
    if (fit.foldMinimizedPanes()) folded = try foldMinimized(a, folded);
    if (fit.foldPanes()) folded = try foldBlocks(a, folded);
    self.top_line.pane_blocks = folded;
    if (self.focus) |focus| if (self.overlay(focus)) |o| if (o.layer == .drawer) {
        const unfocused = try a.dupe(PaneBlock, self.top_line.pane_blocks);
        for (unfocused) |*blk| blk.focus = false;
        self.top_line.pane_blocks = unfocused;
    };
    return blocksText(a, self.top_line.pane_blocks);
}

/// The blocks give way to the other items: with less room than they
/// need, the cwds go first, then the widest texts are shortened with
/// `…` (to `block_min_cells` at least), then the blocks' end is cut
/// with `…`. With fewer than `block_min_cells` and their padding left,
/// they are dropped.
fn fitPanes(self: *App, a: std.mem.Allocator, items: []cs.Item) !void {
    const at = for (items, 0..) |it, i| {
        if (std.mem.eql(u8, it.id, "venomx.panes")) break i;
    } else return;

    var others: std.ArrayList(cs.Item) = .empty;
    for (items, 0..) |it, i| if (i != at) try others.append(a, it);
    var used = [3]usize{ 0, 0, 0 };
    var count = [3]usize{ 0, 0, 0 };
    for (try status_tray.layout(a, others.items, self.barRect(0).width)) |placed| {
        const side = @backingInt(placed.side);
        used[side] += text_width.width(placed.text) +
            (if (count[side] > 0) @as(usize, cs.separator_width) else 0);
        count[side] += 1;
    }

    // `side_gap` blank columns between non-empty sides, a separator before the
    // blocks when their side has other items.
    const own = @backingInt(items[at].side);

    var sides: usize = 1;
    for (count, 0..) |n, i| if (i != own and n > 0) {
        sides += 1;
    };

    const lead: usize = if (count[own] > 0) @as(usize, cs.separator_width) else 0;
    const room = @as(
        usize,
        self.barRect(0).width,
    ) -| (used[0] + used[1] + used[2] + lead + (sides - 1) * cs.side_gap);

    if (text_width.width(items[at].text) <= room) return;
    if (room < block_min_cells + 2) return keepCount(self, a, &items[at], room);

    const blocks = try a.dupe(PaneBlock, self.top_line.pane_blocks);
    for (blocks) |*blk| if (blk.process.len > 0) {
        blk.cwd = "";
    };

    // Each block's frame (padding, gap, hidden glyph) stays; its text shares the rest.
    const widths = try a.alloc(usize, blocks.len);
    var frames: usize = 0;
    for (blocks, widths, 0..) |blk, *w, i| {
        w.* = text_width.width(blk.process);
        frames += blockWidth(blk) - w.* + @intFromBool(i > 0);
    }

    if (blocksWidth(blocks) > room)
        if (shareCells(widths, room -| frames, block_min_cells)) |cap| {
            for (blocks, widths) |*blk, w| if (w > cap) {
                try fitPaneProcess(a, blk, cap);
            };
        };

    // The minimized panes' count outlives the blocks before it.
    if (blocksWidth(blocks) > room and blocks[blocks.len - 1].isCount())
        return keepCount(self, a, &items[at], room);

    self.top_line.pane_blocks = blocks;
    const text = try blocksText(a, blocks);
    items[at].text = if (text_width.width(text) <= room)
        text
    else
        try std.fmt.allocPrint(a, "{s}…", .{text_width.fitPrefix(text, room - 1)});
}

/// Drops the pane blocks but the minimized panes' count, and that too when
/// `room` cells do not hold it.
fn keepCount(self: *App, a: std.mem.Allocator, item: *cs.Item, room: usize) !void {
    const blocks = self.top_line.pane_blocks;
    const last = blocks[blocks.len -| 1..];
    const keep = last.len > 0 and last[0].isCount() and blocksWidth(last) <= room;
    self.top_line.pane_blocks = if (keep) last else &.{};
    item.text = try blocksText(a, self.top_line.pane_blocks);
}

/// Cuts a block's process to `cap` cells: from the left for a prompt title,
/// from the right otherwise.
fn fitPaneProcess(a: std.mem.Allocator, blk: *PaneBlock, cap: usize) !void {
    if (blk.prompt) {
        blk.process = try tailCells(a, blk.process, cap);
    } else {
        blk.process = try std.fmt.allocPrint(
            a,
            "{s}…",
            .{text_width.fitPrefix(blk.process, cap - 1)},
        );
    }
}

/// The focused pane's notes (its archive state, `(watching)`, `loading`,
/// and the attention reason), space-separated; empty when it has none.
/// `a` must be an arena (see `workspacesText`).
fn paneNotes(self: *const App, a: std.mem.Allocator) ![]const u8 {
    const p = barFocused(self) orelse return "";
    var line: std.ArrayList(u8) = .empty;
    if (self.archive(p.stream.pane)) |x| {
        try line.print(
            a,
            " archive: {s}, text {s}",
            .{ @tagName(x.process_state), @tagName(x.text_state) },
        );
        if (x.cut_rows > 0) try line.print(a, " ({d} cut rows)", .{x.cut_rows});
    }
    if (!p.stream.writer and p.stream.phase == .live) try line.appendSlice(a, " (watching)");
    if (p.stream.backfill == .pending) try line.appendSlice(a, " loading");
    if (self.shared.pane(p.stream.pane)) |info| if (info.level != .none and
        info.reason.len > 0) try line.print(a, " {s}", .{info.reason});
    return if (line.items.len > 0) line.items[1..] else "";
}

/// Template variables as this screen sees them: its
/// session, the shown workspace (or `workspace`, inside `venomx.workspaces`) and
/// the focused pane (or `pane`, inside `venomx.panes`). Values live in `a`.
const Vars = struct {
    app: *const App,
    a: std.mem.Allocator,
    workspace: ?*const Workspace = null,
    pane: ?*const PaneView = null,
    /// A minimized pane, which has no view here: `pane.*` is about it.
    away: ?*const ac.PaneInfo = null,
    clock: ?cs.template.Clock = null,

    fn lookup(self: *const Vars) cs.template.Lookup {
        return .{ .ctx = self, .get = get, .clock_now = self.clock };
    }

    fn get(ctx: ?*const anyopaque, name: []const u8) ?[]const u8 {
        const self: *const Vars = @ptrCast(@alignCast(ctx.?));
        if (self.away) |info| if (std.mem.startsWith(u8, name, "pane."))
            return awayVariable(self.a, name["pane.".len..], info) catch null;
        return variable(self.app, self.a, name, self.workspace, self.pane) catch null;
    }
};

/// `pane.<part>` of a minimized pane, from what the server says of it. Its
/// cwd is not known here, so `cwd` is empty and `label` is the process.
fn awayVariable(
    a: std.mem.Allocator,
    part: []const u8,
    info: *const ac.PaneInfo,
) !?[]const u8 {
    const eqs = std.mem.eql;
    if (eqs(u8, part, "id")) return info.id;
    if (std.mem.startsWith(u8, part, "tag.")) return info.tags.get(part["tag.".len..]);
    if (eqs(u8, part, "command")) return info.cmdline;
    if (eqs(u8, part, "program")) return programState(info);
    const parts = App.awayParts(info);
    if (eqs(u8, part, "title")) return info.title orelse info.argv0;
    if (eqs(u8, part, "border_title")) {
        const t = pane_name.name(parts);
        return if (t.len > 0) t else null;
    }
    const process = try processText(a, pane_name.running(parts));
    if (eqs(u8, part, "process")) return if (process.len > 0) process else null;
    if (eqs(u8, part, "label")) return try blocksText(a, &.{.{
        .cwd = "",
        .process = if (process.len > 0) process else info.id,
        .focus = false,
    }});
    return null;
}

/// The state a pane's program reported, as `{pane.program}` says it.
fn programState(info: *const ac.PaneInfo) ?[]const u8 {
    return switch (info.program) {
        .none => null,
        .failed => "error",
        else => @tagName(info.program),
    };
}

/// One template variable, or null when it is empty or unknown.
fn variable(
    self: *const App,
    a: std.mem.Allocator,
    name: []const u8,
    win: ?*const Workspace,
    pane_view: ?*const PaneView,
) !?[]const u8 {
    const eqs = std.mem.eql;
    if (eqs(u8, name, "session.id")) return self.sessionId();
    if (eqs(u8, name, "session.name")) {
        const id = self.sessionId();
        const n = self.session_name orelse return id;
        return if (n.len > 0) try a.dupe(u8, n) else id;
    }

    if (std.mem.startsWith(u8, name, "workspace.")) {
        const w: *const Workspace = win orelse self.activeWorkspace() orelse return null;
        var nbuf: [128]u8 = undefined;
        const label = workspaceLabel(&nbuf, w.name);
        const part = name["workspace.".len..];
        if (eqs(u8, part, "number")) return try std.fmt.allocPrint(a, "{d}", .{w.number});
        if (eqs(u8, part, "name")) return try a.dupe(u8, label);
        if (eqs(u8, part, "id")) return w.id;
        if (eqs(u8, part, "label"))
            return if (label.len > 0)
                try std.fmt.allocPrint(a, "{d}:{s}", .{ w.number, label })
            else
                try std.fmt.allocPrint(a, "{d}", .{w.number});
        return null;
    }

    if (std.mem.startsWith(u8, name, "pane.")) {
        const p: *const PaneView = pane_view orelse barFocused(self) orelse return null;
        const part = name["pane.".len..];
        const info = self.shared.pane(p.stream.pane);
        if (eqs(u8, part, "id")) return p.stream.pane;
        if (std.mem.startsWith(u8, part, "tag."))
            return if (info) |i|
                i.tags.get(part["tag.".len..])
            else
                null;
        if (eqs(u8, part, "command")) return if (info) |i| i.cmdline else null;
        if (eqs(u8, part, "title")) return self.titleOf(p);
        if (eqs(u8, part, "border_title")) {
            const t = self.borderTitle(p);
            return if (t.len > 0) t else null;
        }
        if (eqs(u8, part, "program")) return if (info) |i| programState(i) else null;
        const blk = try paneBlock(self, a, p);
        if (eqs(u8, part, "cwd")) return blk.cwd;
        if (eqs(u8, part, "process")) {
            // Unlike a block, an empty process is empty (no pane-ID fallback).
            return if (eqs(u8, blk.process, p.stream.pane) and blk.cwd.len == 0)
                null
            else
                blk.process;
        }
        if (eqs(u8, part, "label")) return try blocksText(a, &.{blk});
        return null;
    }

    if (eqs(u8, name, "attention.count")) {
        const n = self.attentionCount();
        return if (n > 0) try std.fmt.allocPrint(a, "{d}", .{n}) else null;
    }

    if (eqs(u8, name, "host")) return if (self.local_host.len > 0) self.local_host else null;
    if (eqs(u8, name, "user")) return if (std.c.getenv("USER")) |u| std.mem.span(u) else null;
    return null;
}

fn clockNow(self: *const App) cs.template.Clock {
    const seconds = if (self.fixed_now) |ms| @divFloor(ms, 1000) else wallSeconds();
    return cs.template.Clock.fromEpoch(seconds, utcOffset(seconds));
}

/// A configured template for a built-in, rendered; null
/// without one, or when it does not parse (config check reports it).
fn builtinFormat(
    self: *const App,
    a: std.mem.Allocator,
    id: []const u8,
    vars: *const Vars,
) !?[]const u8 {
    const f = self.shared.status.format(id) orelse return null;
    return cs.template.renderSource(a, f, .segment, vars.lookup());
}

/// Built-in `venomx.*` segments, the visible shared ones and the
/// config's own `user.*` sources, through the screen's `status` config,
/// at the first `TopFit` step whose `fitted_segments` fit whole in the
/// line (the last step otherwise). The minimized panes fold first, then
/// the others (kept whole
/// while the clock shows), then keep `blocks_min` cells while the clock
/// and the sessions give way, then give way themselves before the
/// workspace names are cut.
/// `a` must be an arena (see `workspacesText`).
pub fn statusItems(self: *App, a: std.mem.Allocator) ![]cs.Item {
    const tries = [_]struct { TopFit, PanesFit }{ .{ .full, .whole }, .{
        .folded_minimized,
        .whole,
    }, .{
        .folded_panes,
        .whole,
    }, .{ .no_clock, .min }, .{
        .folded_sessions,
        .min,
    }, .{ .session_count, .min }, .{ .session_count, .none }, .{
        .short_workspaces,
        .none,
    }, .{ .short_mode, .none } };
    for (tries, 0..) |t, i| {
        const items = try statusItemsAt(self, a, t[0]);
        self.top_line.fit = t[0];
        if (i + 1 == tries.len or try fitsWhole(a, items, self.barRect(0).width, t[1])) {
            try fitPanes(self, a, items);
            return items;
        }
    }
    unreachable;
}

/// How much of the pane blocks a `TopFit` step must fit: all of them,
/// `blocks_min` cells, or none.
const PanesFit = enum { whole, min, none };

/// Whether every `fitted_segments` item of `items` lays out whole in
/// `cols`, next to the pane blocks as `panes` says.
fn fitsWhole(a: std.mem.Allocator, items: []const cs.Item, cols: u16, panes: PanesFit) !bool {
    var mine: std.ArrayList(cs.Item) = .empty;
    for (items) |it| for (fitted_segments) |id| if (std.mem.eql(u8, it.id, id) and
        it.text.len > 0) try mine.append(a, it);
    if (panes != .none)
        for (items) |it| if (std.mem.eql(u8, it.id, "venomx.panes") and it.text.len > 0) {
            var kept = it;
            if (panes == .min) {
                const stand_in = try a.alloc(u8, @min(text_width.width(it.text), blocks_min));
                @memset(stand_in, 'x');
                kept.text = stand_in;
            }
            kept.priority = 0;
            try mine.append(a, kept);
        };
    const placed = try status_tray.layout(a, mine.items, cols);
    if (placed.len != mine.items.len) return false;
    for (placed) |pl| for (mine.items) |it| if (std.mem.eql(u8, it.id, pl.id) and
        !std.mem.eql(u8, it.text, pl.text)) return false;
    return true;
}

fn statusItemsAt(self: *App, a: std.mem.Allocator, fit: TopFit) ![]cs.Item {
    var b = self.shared.builder(a, self.top_line.toggled.items);
    const focused_info = if (barFocus(self)) |f| self.shared.pane(f) else null;
    // A config `.when` is checked against the focused pane.
    if (focused_info) |info| b.focused_tags = info.tags.slice();
    var vars: Vars = .{ .app = self, .a = a, .clock = clockNow(self) };
    const session_id = self.sessionId();
    const session_text: []const u8 = if (try builtinFormat(self, a, "venomx.session", &vars)) |t|
        t
    else switch (self.target) {
        .session => |s| blk: {
            const name = if (self.session_name) |n| (if (n.len > 0) n else s) else s;
            var nbuf: [128]u8 = undefined;
            const shown = trimBlank(
                text_width.fitPrefix(edges.clean(&nbuf, name), session_name_cells),
            );
            const label = if (shown.len > 0) shown else s;
            break :blk if (self.server_name) |server|
                try std.fmt.allocPrint(
                    a,
                    "{s}/{s}",
                    .{ text_width.fitPrefix(server, session_name_cells), label },
                )
            else
                try a.dupe(u8, label);
        },
        .pane => |p| p,
    };

    // Another session's attention marks the block, unless the sessions
    // segment is drawn and marks it there.
    const elsewhere = if (self.target == .session and
        !self.shared.status.wants("venomx.sessions"))
        try sessions_seg.elsewhere(a, self.shared.sessions.items, self.target.session)
    else
        "";

    if (session_text.len > 0)
        try b.add(
            "venomx.session",
            if (elsewhere.len > 0)
                try std.fmt.allocPrint(a, " {s} {s} ", .{ session_text, elsewhere })
            else
                try std.fmt.allocPrint(a, " {s} ", .{session_text}),
            .left,
            100,
            "",
        );

    // The session's drawers, a marker per filled slot.
    if (self.target == .session) for ([_]Slot{ .left, .right }) |slot| {
        const m = try drawerMarker(self, a, slot) orelse continue;
        try b.add(
            if (slot == .left) drawer_left_id else drawer_right_id,
            try drawerText(a, slot, m.name, m.state),
            if (slot == .left) .left else .right,
            88,
            "",
        );
    };

    if (self.target == .session)
        try b.add(
            "venomx.workspaces",
            try workspacesText(self, a, fit.shortWorkspaces()),
            .left,
            90,
            "",
        );

    // Every session, once there is more than one, when listed: by default
    // the session block lists them instead.
    if (self.target == .session and
        self.shared.sessions.items.len > 1 and
        self.shared.status.wants("venomx.sessions"))
        try b.add(
            "venomx.sessions",
            try sessions_seg.text(
                a,
                try sessions_seg.parts(
                    a,
                    self.shared.sessions.items,
                    self.target.session,
                    fit.sessionsForm(),
                ),
            ),
            .right,
            70,
            "",
        );

    const state = try self.modeText(a);
    // `NESTED` is a label on `selection`; the mode chip is on the signal.
    if (self.nested) try b.add("venomx.nested", " NESTED ", .left, 96, "");
    // The root map draws no chip. Copy mode is a mode of the focused
    // pane, shown while no key state is.
    const mode = if (state.len == 0 and self.copying()) "COPY" else state;

    const chip = if (fit.shortMode() and mode.len > 0) mode[0..1] else mode;
    if (chip.len > 0)
        try b.add("venomx.mode", try std.fmt.allocPrint(a, " {s} ", .{chip}), .left, 95, "");
    const config = self.shared.status;
    // The workspace's panes, as a taskbar: on in the default list.
    if (config.wants("venomx.panes"))
        try b.add("venomx.panes", try panesText(self, a, fit), .left, 85, "");

    // An empty `venomx.pane` template means the fixed notes.
    if (config.wants("venomx.pane")) {
        const notes = try builtinFormat(self, a, "venomx.pane", &vars);
        try b.add("venomx.pane", if (notes != null and
            config.format(
                "venomx.pane",
            ).?.len > 0) notes.? else try paneNotes(self, a), .left, 84, "");
    }

    try b.add("venomx.message", self.message.items, .right, 99, "");
    // Unread notifications: the worst glyph and the count, `◌ dnd`
    // while do-not-disturb is on; hidden at zero with it off, and never
    // dropped for room.
    var nbuf: [64]u8 = undefined;

    const unread = notify_history.countText(&nbuf, self.notify_counts, self.notify_dnd);
    if (unread.len > 0)
        try b.add(
            "venomx.notify",
            try a.dupe(u8, unread),
            .right,
            98,
            notify_history.countStyle(self.notify_counts, self.notify_dnd),
        );

    // The tray draws the `tray` group's members.
    try b.addSegment(
        .{ .id = "venomx.tray", .side = .right, .priority = 60, .group_of = "tray" },
    );

    const count = self.attentionCount();
    if (count > 0 and config.wants("venomx.attention"))
        try b.add(
            "venomx.attention",
            try std.fmt.allocPrint(a, "{d} attention", .{count}),
            .right,
            80,
            "warn",
        );

    var clock_buf: [8]u8 = undefined;
    const seconds = wallSeconds();
    self.top_line.shown_minute = @divFloor(seconds, 60);
    const clock = if (try builtinFormat(self, a, "venomx.clock", &vars)) |t|
        t
    else
        self.fixed_clock orelse try a.dupe(u8, localClock(&clock_buf, seconds));

    var fbuf: [32]u8 = undefined;
    const float_count = edges.floatCount(&fbuf, self.floatCount());
    if (float_count.len > 0)
        try b.add("venomx.floats", try a.dupe(u8, float_count), .right, 20, "");
    if (fit.clock()) try b.add("venomx.clock", clock, .right, 10, "");
    for (self.shared.segments.items) |seg| {
        if (std.mem.startsWith(u8, seg.id, "venomx.")) continue;
        if (!std.mem.eql(u8, seg.scope, "server") and !std.mem.eql(u8, seg.scope, session_id))
            continue;
        // A config `.when` replaces the segment's own; the
        // builder checks that one.
        const overridden = if (self.shared.status.segment(seg.id)) |s|
            s.when.len > 0
        else
            false;
        if (!overridden and seg.when.items.items.len > 0) {
            const info = focused_info orelse continue;
            if (!info.tags.matches(seg.when.items.items)) continue;
        }
        try b.addSegment(
            .{
                .id = seg.id,
                .text = seg.text,
                .side = seg.side,
                .priority = seg.priority,
                .style = seg.style,
                .group = seg.group,
                .icon = seg.icon,
            },
        );
    }

    try b.addConfigured(vars.lookup());
    return chipInSession(self, a, try b.items(), chip);
}

/// The mode chip sits in the session zone, a cell after the name, when
/// both show on one side: the session item takes the chip and the
/// `venomx.mode` item goes (`draw` draws the two parts).
fn chipInSession(
    self: *App,
    a: std.mem.Allocator,
    items: []cs.Item,
    chip: []const u8,
) ![]cs.Item {
    self.top_line.session_chip = "";
    const at = struct {
        fn f(list: []const cs.Item, id: []const u8) ?usize {
            for (list, 0..) |it, i| if (std.mem.eql(u8, it.id, id)) return i;
            return null;
        }
    }.f;
    const s = at(items, "venomx.session") orelse return items;
    const m = at(items, "venomx.mode") orelse return items;
    if (items[s].side != items[m].side) return items;
    items[s].text = try std.fmt.allocPrint(a, "{s} {s}", .{ items[s].text, chip });
    self.top_line.session_chip = chip;
    std.mem.copyForwards(cs.Item, items[m..], items[m + 1 ..]);
    return items[0 .. items.len - 1];
}

/// A left click on the status line runs the clicked
/// segment's (or group member's) target as this screen, as a key press
/// would. A segment without one does nothing; the click never reaches a
/// pane. A config slot override's `click` wins over the product's.
pub fn click(self: *App, m: term.Input.Mouse) !void {
    if (m.action != .press or m.button != .left or m.x < 0) return;
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const x = arena.allocator();
    const items = try statusItems(self, x);
    defer self.top_line.dropItems();

    const placed = try placeBar(self, x, items);
    const id = cs.hit(placed, @intCast(m.x)) orelse return;
    // A pane block focuses its pane, or restores a minimized one, unless a
    // config `click` replaces it.
    const own_click = if (self.shared.status.segment(id)) |s| s.click != null else false;
    if (std.mem.eql(u8, id, "venomx.panes") and !own_click) {
        for (placed) |pl| if (std.mem.eql(u8, pl.id, id)) {
            const i = blockAt(
                self.top_line.pane_blocks,
                @as(usize, @intCast(m.x)) -| pl.x,
            ) orelse return;
            const blk = self.top_line.pane_blocks[i];
            if (blk.isCount()) return minimized.openList(self, pl.x +| @as(
                u16,
                @intCast(blockStart(self.top_line.pane_blocks, i)),
            ));
            if (blk.pane.len == 0) return;
            if (blk.away == .minimized) return minimized.restore(self, try x.dupe(u8, blk.pane));
            return self.setFocus(blk.pane);
        };
        return;
    }

    // A workspace entry shows that workspace here, as its `mod+<n>` would.
    if (std.mem.eql(u8, id, "venomx.workspaces") and !own_click) {
        for (placed) |pl| if (std.mem.eql(u8, pl.id, id)) {
            const i = workspaceAt(
                self.top_line.workspace_entries,
                @as(usize, @intCast(m.x)) -| pl.x,
            ) orelse return;
            return self.selectWorkspaceId(try x.dupe(u8, self.top_line.workspace_entries[i].id));
        };
        return;
    }

    // The session block lists the other sessions in a dropdown under it.
    if (std.mem.eql(u8, id, "venomx.session") and self.target == .session and !own_click) {
        for (placed) |pl| if (std.mem.eql(u8, pl.id, id))
            return self.requestKeyed("session.list", .{ .dropdown = pl.x }, struct {}{});
        return;
    }

    // A drawer marker opens or closes that drawer here, as its key does.
    if (drawerSlot(id)) |slot| if (!own_click) return self.toggleDrawer(slot);

    // The notification count, and the tray's `+n`, open the centre.
    if (std.mem.eql(u8, id, "venomx.notify") and !own_click) return self.openCentre();
    if (std.mem.eql(u8, id, @import("../core/root.zig").status_layout.tray_more_id))
        return self.openCentre();
    // A pane's tray item: the server focuses its pane or tells its owner.
    if (!own_click)
        if (self.shared.segment(id)) |seg| if (seg.pane != null) return self.request(
            "status.click",
            .{ .id = id },
        );

    if (std.mem.eql(u8, id, "venomx.sessions") and self.target == .session and !own_click) {
        const ps = try sessions_seg.parts(
            x,
            self.shared.sessions.items,
            self.target.session,
            self.top_line.fit.sessionsForm(),
        );
        for (placed) |pl| if (std.mem.eql(u8, pl.id, id)) {
            const i = sessions_seg.at(ps, @as(usize, @intCast(m.x)) -| pl.x) orelse return;
            if (ps[i].session.len == 0) return;
            return self.switchSessionAll(ps[i].session);
        };
        return;
    }

    try runClick(self, x, id);
}

/// Runs segment `id`'s click target: a config slot override's wins (its
/// `false`: none), else the product's, whose ticket is bound to the
/// segment's setter as a registered bind's is. Nothing for a segment
/// without one.
fn runClick(self: *App, a: std.mem.Allocator, id: []const u8) !void {
    const own = if (self.shared.status.segment(id)) |s| s.click else null;
    const target = if (own) |c|
        try keys.configClick(a, c) orelse return
    else if (self.shared.segment(id)) |seg|
        seg.click orelse return
    else
        return;
    const t = try keys.clickTarget(a, target) orelse
        return self.say("{s}: invalid click target", .{id});
    self.click_segment = if (own == null) id else null;
    defer self.click_segment = null;
    try self.runTarget(t);
}

/// `status.clicked` for this screen, from `status.click` (the keyboard
/// path, such as the centre's tray list): the segment's own click
/// target runs here, as a mouse click would. A pane's tray item has
/// none; the server already acted on it.
pub fn clicked(self: *App, data: Value) !void {
    const mine = self.screen_id orelse return;
    if (!std.mem.eql(u8, json.str(data, "screen") orelse return error.BadEvent, mine)) return;
    const id = json.str(data, "id") orelse return error.BadEvent;
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    try runClick(self, arena.allocator(), id);
}

/// `toggle-segment <id>`: hide or show a segment on this
/// screen only, until it detaches.
pub fn toggleSegment(self: *App, id: []const u8) !void {
    self.dirty = true;
    for (self.top_line.toggled.items, 0..) |t, i| if (std.mem.eql(u8, t, id)) {
        self.a.free(self.top_line.toggled.orderedRemove(i));
        return;
    };
    try self.top_line.toggled.ensureUnusedCapacity(self.a, 1);
    self.top_line.toggled.appendAssumeCapacity(try self.a.dupe(u8, id));
}

/// The text of a workspace's label after its index: control characters and
/// invalid UTF-8 dropped, outer blanks (any Unicode space, not only U+0020)
/// trimmed, at most `workspace_name_cells`. A name with no visible cell is empty.
pub fn workspaceLabel(buf: *[128]u8, name: []const u8) []const u8 {
    const cleaned = trimBlank(edges.clean(buf, name));
    return trimBlank(text_width.fitPrefix(cleaned, workspace_name_cells));
}

test "a workspace name is cleaned, trimmed and cut at 16 cells" {
    const t = std.testing;
    var buf: [128]u8 = undefined;
    try t.expectEqualStrings("shell", workspaceLabel(&buf, "shell"));
    try t.expectEqualStrings("abcdefghijklmnop", workspaceLabel(&buf, "abcdefghijklmnopqrst"));
    // A width-2 character straddling cell 16 is dropped whole.
    try t.expectEqualStrings("aaaaaaaaaaaaaaa", workspaceLabel(&buf, "aaaaaaaaaaaaaaa世b"));
    // Past the 128-byte buffer.
    const long: [200]u8 = @splat('x');
    try t.expectEqualStrings("xxxxxxxxxxxxxxxx", workspaceLabel(&buf, &long));
    // Control characters are dropped; invalid UTF-8 bytes are dropped alone.
    try t.expectEqualStrings("ab", workspaceLabel(&buf, "a\nb"));
    try t.expectEqualStrings("ab", workspaceLabel(&buf, "ab\xff\xfe"));
    // Whitespace-only is the bare index.
    try t.expectEqualStrings("", workspaceLabel(&buf, "   "));
    try t.expectEqualStrings("a b", workspaceLabel(&buf, "  a b  "));
    // No visible cell is empty, whatever the space or zero-width character.
    try t.expectEqualStrings("", workspaceLabel(&buf, "\u{a0}"));
    try t.expectEqualStrings("", workspaceLabel(&buf, "\u{3000}"));
    try t.expectEqualStrings("", workspaceLabel(&buf, " \u{2003}\u{3000}\u{200b}"));
    try t.expectEqualStrings("a", workspaceLabel(&buf, "\u{3000}a\u{2009} "));
}

/// The last cells of `s` within `limit`, after a `…` when cut, allocated
/// from `a` when cut (an arena).
fn tailCells(a: std.mem.Allocator, s: []const u8, limit: usize) ![]const u8 {
    if (text_width.width(s) <= limit) return s;
    if (limit == 0) return "";
    var n: usize = 0;
    var start = s.len;
    while (start > 0) {
        const prev = text_width.prevGrapheme(s, 0, start);
        const w = text_width.graphemeWidth(s[prev..start]);
        if (n + w + 1 > limit) break;
        n += w;
        start = prev;
    }
    return std.fmt.allocPrint(a, "…{s}", .{trimBlank(s[start..])});
}

test "prompt blocks keep distinct tails when sharing cells" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var blocks = [_]PaneBlock{
        .{
            .cwd = "",
            .process = "user@host:/very/long/directory/venomx",
            .focus = false,
            .prompt = true,
        },
        .{
            .cwd = "",
            .process = "user@host:/very/long/directory/venom-term",
            .focus = false,
            .prompt = true,
        },
    };
    const widths = [_]usize{
        text_width.width(blocks[0].process),
        text_width.width(blocks[1].process),
    };
    const cap = shareCells(&widths, 24, block_min_cells).?;
    for (&blocks, widths) |*blk, width| if (width > cap) {
        try fitPaneProcess(a, blk, cap);
    };
    try t.expectEqualStrings("…tory/venomx", blocks[0].process);
    try t.expectEqualStrings("…/venom-term", blocks[1].process);
}

test "tailCells trims the blank after its ellipsis" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(
        "…long folder",
        try tailCells(arena.allocator(), "very long folder", 13),
    );
}

/// Whether `title` looks like a shell prompt: `user@host:path` (a space
/// after the colon is allowed) or a bare path starting with `/` or `~`.
fn isShellPrompt(title: []const u8) bool {
    if (title.len > 0 and (title[0] == '/' or title[0] == '~')) return true;
    const at = std.mem.indexOfScalar(u8, title, '@') orelse return false;
    if (at == 0) return false;
    const colon = std.mem.indexOfScalarPos(u8, title, at + 1, ':') orelse return false;
    if (colon == at + 1) return false;
    if (std.mem.indexOfAny(u8, title[0..colon], " \t") != null) return false;
    var rest = title[colon + 1 ..];
    if (rest.len > 0 and rest[0] == ' ') rest = rest[1..];
    return rest.len > 0 and (rest[0] == '/' or rest[0] == '~');
}

test isShellPrompt {
    const t = std.testing;
    try t.expect(isShellPrompt("user@host:/home/user/project"));
    try t.expect(isShellPrompt("user@host:~"));
    try t.expect(isShellPrompt("user@host: ~/dir"));
    try t.expect(isShellPrompt("~/project"));
    try t.expect(isShellPrompt("/var/log"));
    try t.expect(!isShellPrompt("ordinary title"));
    try t.expect(!isShellPrompt("make @ 12:30"));
    try t.expect(!isShellPrompt("alice@example.com: INBOX (3)"));
    try t.expect(!isShellPrompt("user@host:project"));
    try t.expect(!isShellPrompt("user@:~/project"));
}

const Tm = extern struct {
    sec: c_int,
    min: c_int,
    hour: c_int,
    mday: c_int,
    mon: c_int,
    year: c_int,
    wday: c_int,
    yday: c_int,
    isdst: c_int,
    gmtoff: c_long,
    zone: ?[*:0]const u8,
};

extern "c" fn time(t: ?*c_long) c_long;
extern "c" fn localtime_r(t: *const c_long, out: *Tm) ?*Tm;

pub fn wallSeconds() i64 {
    return time(null);
}

/// The C library's local UTC offset at `seconds`, for `{clock}` templates.
fn utcOffset(seconds: i64) i32 {
    var t: c_long = @intCast(seconds);
    var tm: Tm = undefined;
    _ = localtime_r(&t, &tm) orelse return 0;
    return @intCast(std.math.clamp(tm.gmtoff, -86400, 86400));
}

/// `HH:MM` in local time, for `venomx.clock`.
fn localClock(buf: []u8, seconds: i64) []const u8 {
    var t: c_long = @intCast(seconds);
    var tm: Tm = undefined;
    _ = localtime_r(&t, &tm) orelse return "";
    return std.fmt.bufPrint(
        buf,
        "{d:0>2}:{d:0>2}",
        .{ @as(u32, @intCast(tm.hour)), @as(u32, @intCast(tm.min)) },
    ) catch "";
}
