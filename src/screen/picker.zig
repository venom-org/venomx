//! The pickers: the workspace picker with its preview, the session
//! switcher and the every-key list. Each is a list over the pane area
//! with a fuzzy query line; this file holds the list, its keys, its
//! replies and its drawing. What a choice does (switch, rename, close, run
//! the keys) stays in `App`.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const scroll = term.widgets.list;
const app_mod = @import("app.zig");
const attach_keys = @import("app_keys.zig");
const minimized = @import("minimized.zig");
const top_line = @import("top_line.zig");
const geometry = @import("layout.zig");
const edges = @import("pane_border.zig");
const cs = @import("term_chrome").status;
const styles = @import("style.zig");
const surface_frame = @import("surface_frame.zig");
const keys = @import("../core/root.zig").keys;
const surface_keys = @import("../core/root.zig").surface_keys;
const pick_list = @import("../ui/root.zig").pick_list;
const surface_rows = @import("../ui/root.zig").surface_rows;
const Value = std.json.Value;
const json = @import("proto").json;
const Surface = term.Surface;
const Style = term.Style;
const Rect = @import("../core/root.zig").geometry.Rect;
const core_layout = @import("../core/root.zig").layout;
const App = app_mod.App;
const idLess = app_mod.idLess;
const keyChar = App.keyChar;

/// `workspace-picker` / `session-picker`: a list this screen
/// shows over the pane area. `⏎` switches this screen only, `esc` closes.
/// The session picker is a session switcher: a fuzzy query lists the
/// matching sessions first, then the rest dim. The workspace picker filters
/// the same way and shows the selected workspace small beside the list.
/// `all-keys` is one too: every active binding, filtered by a
/// fuzzy query; `⏎` types the binding's keys.
pub const Picker = struct {
    /// For `keys`: `id` is the keys after the leader, `label` the group path
    /// and the binding's label, `seq` what `⏎` types. For `session`: `label`
    /// is the name, `kind` and `root` its tags, `counts` its attention
    /// roll-up (urgent, warn, info).
    const Item = struct {
        id: []u8,
        label: []u8,
        seq: keys.Sequence = .{},
        kind: []u8 = &.{},
        root: []u8 = &.{},
        counts: [3]u32 = .{ 0, 0, 0 },
        /// For `workspace`: `label` is the name, `kind` what runs in its panes (each pane's `app`
        /// tag, else its process),
        /// `counts` its panes by attention level; `number` its place in ID
        /// order (what `1-9` and `leader N` go to), `here` the shown one.
        number: usize = 0,
        panes: usize = 0,
        here: bool = false,
        /// For `keys`: a row that folds `folds` rows with one label
        /// (`alt+1-9 workspace n`), listed after it; `open` lists them.
        folds: usize = 0,
        open: bool = false,
        /// For `keys`: the index of the fold row this row is one of.
        fold: ?usize = null,
        /// For `minimized`: the pane's state mark; `kind` is `needs you`
        /// while it does.
        mark: ?edges.Mark = null,

        fn level(self: Item) cs.Level {
            return if (self.counts[0] > 0)
                .urgent
            else if (self.counts[1] > 0)
                .warn
            else if (self.counts[2] > 0)
                .info
            else
                .none;
        }
    };

    pub const max_query = 64;
    kind: enum { workspace, session, keys, minimized },
    items: std.ArrayList(Item) = .empty,
    /// Indexes into `items`: those that match `query`, best first, then
    /// (for a session list) the rest in list order (`filter`).
    shown: std.ArrayList(usize) = .empty,
    /// How many of `shown` match `query`.
    matched: usize = 0,
    query: std.ArrayList(u8) = .empty,
    /// An index into `shown`.
    selected: usize = 0,
    /// The every-key list scrolls: `top` is its first listed row of
    /// `shown`, `page` how many rows the last frame listed.
    top: usize = 0,
    page: usize = 0,
    /// Workspace picker: whether a first `ctrl+x` asks to close the selected
    /// workspace.
    closing: bool = false,
    /// Drawn as a dropdown from the status line block whose left edge is
    /// this column: the session block's, listing the other sessions (without
    /// it, a box over the pane area lists every session), or the minimized
    /// panes' count.
    anchor: ?u16 = null,
    preview: Preview = .{},

    fn clearItems(self: *Picker, a: std.mem.Allocator) void {
        for (self.items.items) |i| {
            a.free(i.id);
            a.free(i.label);
            a.free(i.kind);
            a.free(i.root);
        }
        self.items.clearRetainingCapacity();
    }

    pub fn deinit(self: *Picker, a: std.mem.Allocator) void {
        self.clearItems(a);
        self.items.deinit(a);
        self.shown.deinit(a);
        self.query.deinit(a);
        self.preview.deinit(a);
    }

    pub fn add(
        self: *Picker,
        a: std.mem.Allocator,
        id: []const u8,
        comptime fmt: []const u8,
        args: anytype,
    ) !void {
        const owned = try a.dupe(u8, id);
        errdefer a.free(owned);
        const label = try std.fmt.allocPrint(a, fmt, args);
        errdefer a.free(label);
        try self.items.append(a, .{ .id = owned, .label = label });
    }

    fn move(self: *Picker, down: bool) void {
        const n = self.shown.items.len;
        if (n == 0) return;
        self.selected = if (down) (self.selected + 1) % n else (self.selected + n - 1) % n;
    }

    /// Move the selection `delta` rows, stopping at either end.
    pub fn moveBy(self: *Picker, delta: i64) void {
        const n = self.shown.items.len;
        if (n == 0) return;
        const to = @as(i64, @intCast(self.selected)) + delta;
        self.selected = @intCast(std.math.clamp(to, 0, @as(i64, @intCast(n - 1))));
    }

    pub fn current(self: *const Picker) ?*const Item {
        if (self.selected >= self.shown.items.len) return null;
        return &self.items.items[self.shown.items[self.selected]];
    }

    /// `shown` for `query`: the matching items by score, then list order;
    /// a session list keeps the rest after them. An empty query keeps every
    /// item in order.
    fn filter(self: *Picker, a: std.mem.Allocator) !void {
        const fields = try a.alloc([4][]const u8, self.items.items.len);
        defer a.free(fields);
        const views = try a.alloc([]const []const u8, self.items.items.len);
        defer a.free(views);
        for (self.items.items, fields, views) |it, *f, *v| {
            f.* = .{ it.id, it.label, it.kind, it.root };
            v.* = f;
        }
        self.matched = try pick_list.rank(
            a,
            &self.shown,
            views,
            self.query.items,
            self.kind == .session,
        );
        if (self.kind == .keys) self.hideFolded();
        if (self.selected >= self.shown.items.len) self.selected = 0;
    }

    /// After the query changed: filter again from the top match.
    pub fn refilter(self: *Picker, a: std.mem.Allocator) !void {
        self.selected = 0;
        try self.filter(a);
    }

    /// The rows of a closed fold leave `shown`, unless a query matches one
    /// of them and not the fold row itself.
    fn hideFolded(self: *Picker) void {
        const shown = self.shown.items[0..self.matched];
        var kept: usize = 0;
        for (shown) |i| {
            const hide = if (self.items.items[i].fold) |f|
                !self.items.items[f].open and
                    (self.query.items.len == 0 or std.mem.indexOfScalar(usize, shown, f) != null)
            else
                false;
            if (hide) continue;
            shown[kept] = i;
            kept += 1;
        }
        self.shown.items.len = kept;
        self.matched = kept;
    }

    /// Open (`→`) or close (`←`) the selected fold, the selection kept on
    /// its fold row.
    fn toggleFold(self: *Picker, a: std.mem.Allocator, open: bool) !void {
        const at = self.shown.items[
            if (self.selected < self.shown.items.len) self.selected else return
        ];
        const row = self.items.items[at].fold orelse at;
        if (self.items.items[row].folds == 0 or self.items.items[row].open == open) return;
        self.items.items[row].open = open;
        try self.filter(a);
        if (std.mem.indexOfScalar(usize, self.shown.items, row)) |i| self.selected = i;
    }
};

/// The every-key list's rows less those inside a fold.
fn keysTotal(items: []const Picker.Item) usize {
    var n: usize = 0;
    for (items) |i| n += @intFromBool(i.fold == null);
    return n;
}

/// The workspace picker's preview: the last rows of each pane of one workspace,
/// from `pane.capture_rows`, asked again every `refresh_ms` while it is
/// selected. Each read covers at least the pane's whole screen: a pane no
/// screen showed keeps its own size, and a shell's prompt at the top of a
/// screen taller than this one's would fall outside a shorter tail.
const Preview = struct {
    const refresh_ms = 500;
    /// The most rows one read asks for.
    const max_tail = 1000;
    /// `screen`: the pane's screen rows at its last read (0: not read yet).
    const Rows = struct { pane: []u8, lines: [][]u8, screen: u64 = 0 };
    /// The workspace the rows belong to (empty: none yet).
    workspace: []u8 = &.{},
    rows: std.ArrayList(Rows) = .empty,
    /// When to ask again.
    next: i64 = 0,

    fn clearRows(self: *Preview, a: std.mem.Allocator) void {
        for (self.rows.items) |r| freeRows(a, r);
        self.rows.clearRetainingCapacity();
    }

    fn freeRows(a: std.mem.Allocator, r: Rows) void {
        for (r.lines) |l| a.free(l);
        a.free(r.lines);
        a.free(r.pane);
    }

    fn deinit(self: *Preview, a: std.mem.Allocator) void {
        self.clearRows(a);
        self.rows.deinit(a);
        a.free(self.workspace);
    }

    fn lines(self: *const Preview, pane_id: []const u8) []const []const u8 {
        for (self.rows.items) |r| if (std.mem.eql(u8, r.pane, pane_id)) return r.lines;
        return &.{};
    }

    /// How many rows to ask `pane_id` for: `area` (this screen's pane rows)
    /// or the pane's own screen when that is taller, at most `max_tail`.
    fn tail(self: *const Preview, pane_id: []const u8, area: u64) u64 {
        var screen: u64 = 0;
        for (self.rows.items) |r| if (std.mem.eql(u8, r.pane, pane_id)) {
            screen = r.screen;
        };
        return @max(1, @min(@max(area, screen), max_tail));
    }

    /// Replace `pane_id`'s rows with `list` (strings), without its trailing
    /// blank rows; `screen` is the pane's screen rows.
    fn set(
        self: *Preview,
        a: std.mem.Allocator,
        pane_id: []const u8,
        list: []const Value,
        screen: u64,
    ) !void {
        var end = list.len;
        while (end > 0) : (end -= 1) {
            const l = list[end - 1];
            if (l != .string or std.mem.trim(u8, l.string, " ").len > 0) break;
        }
        const out = try a.alloc([]u8, end);
        var filled: usize = 0;
        errdefer {
            for (out[0..filled]) |l| a.free(l);
            a.free(out);
        }
        for (list[0..end], out) |l, *o| {
            o.* = try a.dupe(u8, if (l == .string) l.string else "");
            filled += 1;
        }
        for (self.rows.items) |*r| if (std.mem.eql(u8, r.pane, pane_id)) {
            for (r.lines) |l| a.free(l);
            a.free(r.lines);
            r.lines = out;
            r.screen = screen;
            return;
        };
        const owned = try a.dupe(u8, pane_id);
        errdefer a.free(owned);
        try self.rows.append(a, .{ .pane = owned, .lines = out, .screen = screen });
    }
};

pub fn close(self: *App) void {
    if (self.picker) |*p| p.deinit(self.a);
    self.picker = null;
    self.dirty = true;
}

/// Takes `picker` on success; on an error the caller still owns it.
pub fn set(self: *App, picker: Picker) !void {
    var p = picker;
    errdefer p.shown.deinit(self.a);
    try p.filter(self.a);
    if (self.picker) |*old| old.deinit(self.a);
    self.picker = p;
    self.dirty = true;
}

/// Goes to what `item` of the open picker is, closing the picker.
fn choose(self: *App, item: *const Picker.Item) !void {
    const kind = self.picker.?.kind;
    const id = try self.a.dupe(u8, item.id);
    defer self.a.free(id);
    close(self);
    return switch (kind) {
        .workspace => self.selectWorkspaceId(id),
        .session => self.switchSessionAll(id),
        .minimized => minimized.restore(self, id),
        .keys => unreachable,
    };
}

/// A list with a query line: typing filters, `⏎` types the selected
/// keys or switches to the selected session or workspace.
fn filterKey(self: *App, k: term.Input.Key, act: ?surface_keys.Picker) !void {
    const picker = &self.picker.?;
    if (act == .close) return close(self);
    if (act == .choose) {
        const item = picker.current() orelse return;
        if (picker.kind == .keys) {
            if (item.folds > 0) return picker.toggleFold(self.a, !item.open);
            const seq = item.seq;
            var buf: [32]u8 = undefined;
            const map = buf[0..@min(item.kind.len, buf.len)];
            @memcpy(map, item.kind[0..map.len]);
            close(self);
            return self.runPicked(map, seq);
        }
        return choose(self, item);
    }

    if (act == .open_fold or act == .close_fold)
        return picker.toggleFold(self.a, act == .open_fold);
    if (act == .down) return picker.move(true);
    if (act == .up) return picker.move(false);
    // The every-key list scrolls half a box at a time.
    if (act == .half_down or act == .half_up) {
        const half: i64 = @intCast(@max(picker.page / 2, 1));
        return picker.moveBy(if (act == .half_down) half else -half);
    }

    const q = &picker.query;
    if (act == .delete) {
        pick_list.backspace(q);
    } else if (act == .clear) {
        q.clearRetainingCapacity();
    } else if (k.mods.ctrl or k.mods.alt) {
        return;
    } else if (k.text) |t| {
        if (t.len == 0 or q.items.len + t.len > Picker.max_query) return;
        try q.appendSlice(self.a, t);
    } else {
        const c = keyChar(k);
        if (c < 0x20 or c >= 0x7f or q.items.len >= Picker.max_query) return;
        try q.append(self.a, @intCast(c));
    }

    try picker.refilter(self.a);
}

/// `leader w`: the session's workspaces, in ID order; the active one is
/// selected. Typing filters; the selected workspace is previewed.
pub fn openWorkspaces(self: *App) !void {
    if (self.target != .session)
        return self.needSession("workspace-picker");
    if (!self.topology_ready) return;
    var picker: Picker = .{ .kind = .workspace };
    errdefer picker.deinit(self.a);
    try workspaceItems(self, &picker);
    if (picker.items.items.len == 0) return self.say("no workspaces", .{});
    for (picker.items.items, 0..) |i, at| if (i.here) {
        picker.selected = at;
    };
    try set(self, picker);
    try syncPreview(self);
}

/// The workspace picker's items from the session's workspaces, by number.
fn workspaceItems(self: *App, picker: *Picker) !void {
    self.sortWorkspaces();
    picker.clearItems(self.a);
    for (self.workspaces.items) |*w| {
        var nbuf: [128]u8 = undefined;
        try picker.add(self.a, w.id, "{s}", .{top_line.workspaceLabel(&nbuf, w.name)});
        const it = &picker.items.items[picker.items.items.len - 1];
        it.number = w.number;
        it.here = self.active != null and std.mem.eql(u8, self.active.?, w.id);
        var runs: std.ArrayList(u8) = .empty;
        defer runs.deinit(self.a);
        for (w.nodes) |n| if (n.pane) |pid| {
            it.panes += 1;
            const info = self.shared.pane(pid) orelse continue;
            switch (info.level) {
                .urgent => it.counts[0] += 1,
                .warn => it.counts[1] += 1,
                .info => it.counts[2] += 1,
                .none => {},
            }
            const what = info.tags.get(
                "app",
            ) orelse info.process orelse info.argv0 orelse continue;
            if (what.len == 0 or runs.items.len >= 64) continue;
            var seen = false;
            var names = std.mem.splitSequence(u8, runs.items, ", ");
            while (names.next()) |x| {
                if (std.mem.eql(u8, x, what)) seen = true;
            }
            if (seen) continue;
            if (runs.items.len > 0) try runs.appendSlice(self.a, ", ");
            try runs.appendSlice(self.a, what);
        };
        it.kind = try runs.toOwnedSlice(self.a);
    }
}

/// After the session's workspaces change: the open workspace picker lists
/// them again, keeping its query and, when it is still there, the
/// selected workspace.
pub fn refreshWorkspaces(self: *App) !void {
    const picker = if (self.picker) |*p| p else return;
    if (picker.kind != .workspace) return;
    const keep = if (picker.current()) |i| try self.a.dupe(u8, i.id) else null;
    defer if (keep) |k| self.a.free(k);
    try workspaceItems(self, picker);
    if (picker.items.items.len == 0) return close(self);
    try picker.filter(self.a);
    if (keep) |k| for (picker.shown.items, 0..) |at, i| if (std.mem.eql(
        u8,
        picker.items.items[at].id,
        k,
    )) {
        picker.selected = i;
    };
    self.dirty = true;
    try syncPreview(self);
}

/// When the selected workspace changed, drop the old rows and ask for the
/// new workspace's at once.
fn syncPreview(self: *App) !void {
    const picker = if (self.picker) |*p| p else return;
    if (picker.kind != .workspace) return;
    const id = if (picker.current()) |i| i.id else "";
    if (std.mem.eql(u8, id, picker.preview.workspace)) return;
    const owned = try self.a.dupe(u8, id);
    self.a.free(picker.preview.workspace);
    picker.preview.workspace = owned;
    picker.preview.clearRows(self.a);
    try requestPreview(self);
}

/// `pane.capture_rows` for the last rows of each pane of the previewed workspace.
pub fn requestPreview(self: *App) !void {
    const picker = if (self.picker) |*p| p else return;
    picker.preview.next = self.now() + Preview.refresh_ms;
    const w = self.workspace(picker.preview.workspace) orelse return;
    for (w.nodes) |n| if (n.pane) |pid| try previewRead(self, picker, pid);
}

fn previewRead(self: *App, picker: *const Picker, pid: []const u8) !void {
    try self.requestKeyed(
        "pane.capture_rows",
        .preview,
        .{ .pane = pid, .tail = picker.preview.tail(pid, self.paneArea().height) },
    );
}

/// A `pane.capture_rows` reply for the preview; one for a workspace no
/// longer previewed, or a refusal, is dropped. A read that missed the top
/// of the pane's screen is asked again at once with the screen's height.
pub fn previewReply(self: *App, v: Value) !void {
    const picker = if (self.picker) |*p| p else return;
    if (picker.kind != .workspace) return;
    const ok = json.get(v, "ok") orelse return;
    const pid = json.str(ok, "pane") orelse return;
    const list = json.get(ok, "lines") orelse return;
    if (list != .array) return;
    const bounds = json.get(ok, "bounds");
    const active = json.int(bounds, "active") orelse 0;
    const end = json.int(bounds, "end") orelse 0;
    const screen: u64 = @intCast(@max(0, end - active));
    const w = self.workspace(picker.preview.workspace) orelse return;
    for (w.nodes) |n| if (n.pane) |x| if (std.mem.eql(u8, x, pid)) {
        const short = list.array.items.len < @min(screen, Preview.max_tail) and
            json.flag(ok, "done");
        try picker.preview.set(self.a, pid, list.array.items, screen);
        self.dirty = true;
        if (short) try previewRead(self, picker, pid);
        return;
    };
}

/// The workspace picker's own keys before the filter's: `1-9` go to that
/// workspace, `ctrl+r` renames the selected one, `ctrl+x` twice closes it.
fn workspaceKey(self: *App, k: term.Input.Key, act: ?surface_keys.Picker) !void {
    const picker = &self.picker.?;
    const closing = picker.closing;
    picker.closing = false;
    if (act == .remove) {
        const item = picker.current() orelse return;
        if (!closing) {
            picker.closing = true;
            return;
        }
        return self.request("workspace.remove", .{ .workspace = item.id, .recursive = true });
    }
    if (act == .rename) {
        const item = picker.current() orelse return;
        const w = self.workspace(item.id) orelse return;
        return self.openRename(.workspace, item.id, w.name);
    }
    if (act == .go) {
        const n: usize = @intCast(k.codepoint - '0');
        close(self);
        return self.selectWorkspace(n - 1);
    }
    try filterKey(self, k, act);
    if (self.picker != null) try syncPreview(self);
}

/// A `session.list` reply for `leader s`: sessions by ID, this one
/// selected. With `anchor` (a click on the session block), the dropdown
/// at that column: the other sessions by ID, the first selected; with no
/// other session it opens and says so.
pub fn openSessions(self: *App, ok: Value, anchor: ?u16) !void {
    // A late reply must not cover the prompt or another picker, or reopen
    // one (`leader s` twice asks twice), or outlive a pending quit.
    if (self.picker != null or
        self.rename != null or
        self.new_session_box != null or
        self.prompt.line != null or
        self.quit != null)
        return;

    const list = json.get(ok, "sessions") orelse return;
    if (list != .array) return;
    var picker: Picker = .{ .kind = .session, .anchor = anchor };
    errdefer picker.deinit(self.a);
    const here = if (self.target == .session) self.target.session else "";
    for (list.array.items) |item| {
        const id = json.str(item, "session") orelse continue;
        if (anchor != null and std.mem.eql(u8, id, here)) continue;
        const name = json.str(item, "name") orelse "";
        try picker.add(self.a, id, "{s}", .{if (name.len > 0) name else id});
        const it = &picker.items.items[picker.items.items.len - 1];
        if (json.get(item, "tags")) |tags| if (tags == .array) for (tags.array.items) |t| {
            const tag = json.str(t, "key") orelse continue;
            const slot = if (std.mem.eql(u8, tag, "kind"))
                &it.kind
            else if (std.mem.eql(u8, tag, "root"))
                &it.root
            else
                continue;
            if (slot.len > 0) continue;
            const value = json.str(t, "value") orelse "";
            // A root under `$HOME` is shown from `~`.
            const h = self.home;
            const under = slot == &it.root and
                h.len > 1 and
                std.mem.startsWith(u8, value, h) and
                (value.len == h.len or value[h.len] == '/');
            slot.* = if (under)
                try std.mem.concat(self.a, u8, &.{ "~", value[h.len..] })
            else
                try self.a.dupe(u8, value);
        };
        if (json.get(item, "attention")) |at| for ([_][]const u8{
            "urgent",
            "warn",
            "info",
        }, &it.counts) |which, *slot| {
            const n = if (json.get(at, which)) |v| (if (v == .integer) v.integer else 0) else 0;
            slot.* = std.math.cast(u32, n) orelse 0;
        };
    }

    std.mem.sort(Picker.Item, picker.items.items, {}, struct {
        fn lt(_: void, x: Picker.Item, y: Picker.Item) bool {
            return idLess(x.id, y.id);
        }
    }.lt);

    for (picker.items.items, 0..) |i, at| if (std.mem.eql(u8, i.id, here)) {
        picker.selected = at;
    };

    if (picker.items.items.len == 0 and anchor == null) return self.say("no sessions", .{});
    try set(self, picker);
}

/// The session picker's own keys before the filter's: `ctrl+r`
/// renames the selected session, `ctrl+x` closes it (asking first when
/// it has panes), `ctrl+n` makes a new one.
fn sessionKey(self: *App, k: term.Input.Key, act: ?surface_keys.Picker) !void {
    const picker = &self.picker.?;
    if (act == .rename or act == .remove) {
        const item = picker.current() orelse return;
        const id = try self.a.dupe(u8, item.id);
        defer self.a.free(id);
        if (act == .remove) {
            close(self);
            return self.closeSession(id);
        }
        const name = for (self.shared.sessions.items) |x| {
            if (std.mem.eql(u8, x.id, id)) break x.name;
        } else "";
        return self.openRename(.session, id, name);
    }
    if (act == .new) {
        close(self);
        return self.newSession();
    }
    // alt+enter moves this screen only; enter every screen of the session.
    if (act == .here) {
        const item = picker.current() orelse return;
        const id = try self.a.dupe(u8, item.id);
        defer self.a.free(id);
        close(self);
        return self.switchSession(id);
    }
    return filterKey(self, k, act);
}

pub fn key(self: *App, k: term.Input.Key) !void {
    self.dirty = true;
    const act = switch (self.picker.?.kind) {
        .workspace => attach_keys.surfaceAct(
            surface_keys.Picker,
            &surface_keys.workspace_picker,
            k,
        ),
        .session => attach_keys.surfaceAct(
            surface_keys.Picker,
            &surface_keys.session_picker,
            k,
        ),
        .keys => attach_keys.surfaceAct(surface_keys.Picker, &surface_keys.keys_picker, k),
        .minimized => attach_keys.surfaceAct(
            surface_keys.Picker,
            &surface_keys.minimized_picker,
            k,
        ),
    };
    if (self.picker.?.kind == .workspace) return workspaceKey(self, k, act);
    if (self.picker.?.kind == .session) return sessionKey(self, k, act);
    return filterKey(self, k, act);
}

pub fn draw(self: *App, surface: *Surface, picker: *Picker) !void {
    if (picker.kind == .workspace) return drawWorkspaces(self, surface, picker);
    if (picker.anchor != null) return drawDropdown(self, surface, picker);
    const area = self.surfaceArea();
    const keys_list = picker.kind == .keys;
    const sessions = picker.kind == .session;
    // The query row is above the items.
    const head: u16 = 1;
    if (area.width < 5 or area.height < 3 + head) return;
    const cols = text_width.width;
    var key_col: usize = 0;
    if (keys_list) for (picker.items.items) |i| {
        key_col = @max(key_col, cols(i.id));
    };

    key_col = @min(key_col, 16);
    const label_at: usize = if (keys_list) key_col + 2 else 0;
    const n = picker.shown.items.len;
    // An M box: its height does not follow the filter.
    const outer = surface_frame.place(.m, area, 0);
    const width = outer.width;
    const height = outer.height;
    if (width < 6 or height < 3 + head) return;
    const in = surface_frame.inner(outer);
    const sc: SessionColumns = if (sessions)
        SessionColumns.of(picker.items.items).fit(in.width)
    else
        .{};
    const rows: u16 = @min(
        height - 2 - head,
        @as(u16, @intCast(@min(n, std.math.maxInt(u16)))),
    );

    var count_buf: [48]u8 = undefined;
    const count = switch (picker.kind) {
        .workspace, .session, .minimized => surface_frame.count(
            &count_buf,
            picker.matched,
            picker.items.items.len,
        ),
        .keys => surface_frame.count(&count_buf, n, keysTotal(picker.items.items)),
    };

    try self.drawFrame(surface, outer, attach_keys.pickerSurface(picker.kind), count);

    var ground_dim = self.chrome.text(self.chrome.theme.roles.fg_dim);
    ground_dim.bg = styles.floatGround(self.chrome, self.look.transparent).bg;
    {
        const line: Rect = .{ .x = in.x, .y = in.y, .width = in.width, .height = 1 };
        try self.drawInput(surface, line, picker.query.items, "type to filter");
        if (n == 0) {
            try surface.text(
                .{ .x = line.x + 1, .y = line.y + 1, .width = line.width -| 1, .height = 1 },
                "no match",
                ground_dim,
            );
            return;
        }
    }

    // Scroll so the selection is always listed; a list longer than the
    // box has a scroll bar on its right edge.
    const shown_view = pick_list.view(picker.top, picker.selected, height - 2 - head, n);

    picker.top = shown_view.top;
    picker.page = height - 2 - head;
    const first = if (keys_list) shown_view.top else scroll.scrollTop(
        .{ .top = 0, .selected = picker.selected, .count = n, .room = rows },
        {},
        scroll.oneLine,
    );

    if (keys_list) if (shown_view.thumb) |thumb| {
        var bar = self.chrome.text(self.chrome.signalSwatch());
        bar.bg = styles.floatGround(self.chrome, self.look.transparent).bg;
        for (0..thumb.len) |i| try surface.text(
            .{
                .x = outer.x + width - 1,
                .y = outer.y + 1 + head + @as(u16, @intCast(thumb.at + i)),
                .width = 1,
                .height = 1,
            },
            "┃",
            bar,
        );
    };

    for (0..rows) |r| {
        const item = picker.items.items[picker.shown.items[first + r]];
        const selected = first + r == picker.selected;
        const row: Rect = .{
            .x = in.x,
            .y = in.y + head + @as(u16, @intCast(r)),
            .width = in.width,
            .height = 1,
        };
        const style = try surface_rows.row(
            surface,
            row.region(),
            styles.rowLook(self.chrome, self.look.transparent),
            selected,
        );
        if (sessions) {
            try drawSessionRow(
                self,
                surface,
                row,
                item,
                sc,
                selected,
                first + r < picker.matched,
            );
            continue;
        }
        if (keys_list) {
            // Keys in `fg` bold, never the signal.
            var key_style = self.chrome.text(self.chrome.theme.roles.fg);
            key_style.bold = true;
            key_style.bg = style.bg;
            try surface.text(
                .{
                    .x = row.x + 1,
                    .y = row.y,
                    .width = @intCast(@min(key_col, row.width -| 1)),
                    .height = 1,
                },
                item.id,
                key_style,
            );
        }
        const at: u16 = @intCast(@min(label_at + 1, row.width));
        // A fold row says how many keys it folds, in muted at the right.
        var meta_buf: [24]u8 = undefined;
        const meta = if (item.folds > 0)
            std.fmt.bufPrint(
                &meta_buf,
                "{d} keys {s}",
                .{ item.folds, if (item.open) "▾" else "›" },
            ) catch ""
        else
            "";
        const meta_w: u16 = @intCast(@min(text_width.width(meta), row.width -| at));
        try surface.text(
            .{
                .x = row.x + at,
                .y = row.y,
                .width = row.width - at -| meta_w -| @intFromBool(meta_w > 0),
                .height = 1,
            },
            item.label,
            style,
        );
        if (meta_w > 0) {
            var muted = self.chrome.mutedText();
            muted.bg = style.bg;
            try surface.text(
                .{
                    .x = row.x + row.width -| meta_w -| 1,
                    .y = row.y,
                    .width = meta_w,
                    .height = 1,
                },
                meta,
                muted,
            );
        }
    }
}

// ---- The dropdowns: sessions, minimized panes ----

/// The most rows a dropdown lists at once; more scroll.
const dropdown_rows = 12;
/// The dropdown's narrowest box, border included: room for its title,
/// the count and `no other sessions`.
const dropdown_min_cols = 28;

/// The dropdown's box: under the session block on a top status line,
/// above it on a bottom one, from the block's left edge (pulled left to
/// fit), as wide as its rows and as tall as its list, the query line
/// included. Null without a status line or room.
fn dropdownBox(self: *const App, picker: *const Picker) ?Rect {
    const anchor = picker.anchor orelse return null;
    const status = self.statusRow() orelse return null;
    const room: u16 = self.rows -| 1;
    if (room < 4 or self.cols < 8) return null;

    const listed: u16 = @intCast(@max(1, @min(picker.shown.items.len, dropdown_rows)));
    const height = @min(listed + 3, room);
    const want: usize = SessionColumns.of(picker.items.items).total() + 5;
    const width: u16 = @intCast(@min(@max(want, dropdown_min_cols), self.cols));
    return .{
        .x = @min(anchor, self.cols - width),
        .y = if (status == 0) 1 else status - height,
        .width = width,
        .height = height,
    };
}

/// The session dropdown: the session picker's query line and rows in a
/// box that fits them, hung from the session block.
fn drawDropdown(self: *App, surface: *Surface, picker: *Picker) !void {
    const box = dropdownBox(self, picker) orelse return;
    const in = surface_frame.inner(box);
    if (in.height < 2) return;

    var count_buf: [48]u8 = undefined;
    const count = if (picker.items.items.len == 0)
        ""
    else
        surface_frame.count(&count_buf, picker.matched, picker.items.items.len);
    try self.drawFrame(surface, box, attach_keys.pickerSurface(picker.kind), count);

    const line: Rect = .{ .x = in.x, .y = in.y, .width = in.width, .height = 1 };
    try self.drawInput(surface, line, picker.query.items, "type to filter");
    const n = picker.shown.items.len;
    if (n == 0) {
        var dim = self.chrome.text(self.chrome.theme.roles.fg_dim);
        dim.bg = styles.floatGround(self.chrome, self.look.transparent).bg;
        try surface.text(
            .{ .x = in.x + 1, .y = in.y + 1, .width = in.width -| 1, .height = 1 },
            if (picker.items.items.len == 0) "no other sessions" else "no match",
            dim,
        );
        return;
    }

    const rows: u16 = @intCast(@min(n, in.height - 1));
    picker.top = scroll.scrollTop(
        .{ .top = picker.top, .selected = picker.selected, .count = n, .room = rows },
        {},
        scroll.oneLine,
    );
    const sc = SessionColumns.of(picker.items.items).fit(in.width);
    for (0..rows) |r| {
        const at = picker.top + r;
        const row: Rect = .{
            .x = in.x,
            .y = in.y + 1 + @as(u16, @intCast(r)),
            .width = in.width,
            .height = 1,
        };
        _ = try surface_rows.row(
            surface,
            row.region(),
            styles.rowLook(self.chrome, self.look.transparent),
            at == picker.selected,
        );
        try drawSessionRow(
            self,
            surface,
            row,
            picker.items.items[picker.shown.items[at]],
            sc,
            at == picker.selected,
            at < picker.matched,
        );
    }
}

/// The mouse while a dropdown is open: a click on a row does as `⏎` does;
/// a click outside the box closes it (a click on its block too, so the
/// block opens and closes it); the wheel moves the selection.
pub fn dropdownMouse(self: *App, m: term.Input.Mouse) !void {
    const picker = &self.picker.?;
    switch (m.button) {
        .wheel_up, .wheel_down => {
            picker.move(m.button == .wheel_down);
            self.dirty = true;
            return;
        },
        .left => if (m.action != .press) return,
        else => return,
    }

    const box = dropdownBox(self, picker) orelse return close(self);
    if (!box.contains(m.x, m.y)) return close(self);
    const in = surface_frame.inner(box);
    const list: Rect = .{ .x = in.x, .y = in.y + 1, .width = in.width, .height = in.height -| 1 };
    if (!list.contains(m.x, m.y)) return;
    const at = picker.top + @as(usize, @intCast(@as(i32, m.y) - list.y));
    if (at >= picker.shown.items.len) return;

    return choose(self, &picker.items.items[picker.shown.items[at]]);
}

/// The workspace picker, an M box titled with the count: the query
/// line, the list on the left (number, attention glyph, name, pane
/// count and what runs there, `here`), and the selected workspace drawn
/// small on the right with each pane's last rows. A small box keeps the
/// list alone.
fn drawWorkspaces(self: *App, surface: *Surface, picker: *const Picker) !void {
    const area = self.surfaceArea();
    if (area.width < 12 or area.height < 4) return;
    const wc: WorkspaceColumns = .of(picker.items.items);
    const n = picker.shown.items.len;
    const outer = surface_frame.place(.m, area, 0);
    if (outer.width < 8 or outer.height < 4) return;
    const with_preview = outer.width >= 60 and outer.height >= 8;
    var count_buf: [48]u8 = undefined;
    try self.drawFrame(
        surface,
        outer,
        "workspaces",
        surface_frame.count(&count_buf, picker.matched, picker.items.items.len),
    );

    var ground_dim = self.chrome.text(self.chrome.theme.roles.fg_dim);
    ground_dim.bg = styles.floatGround(self.chrome, self.look.transparent).bg;
    const inner = surface_frame.inner(outer);
    const line: Rect = .{ .x = inner.x, .y = inner.y, .width = inner.width, .height = 1 };
    // The query line, or the close question.
    if (picker.closing) {
        var buf: [192]u8 = undefined;
        const item = picker.current();
        const name = if (item) |i| (if (i.label.len > 0) i.label else i.id) else "";
        const text = std.fmt.bufPrint(
            &buf,
            "close {s} and end its panes? ctrl+x again",
            .{name},
        ) catch "ctrl+x again closes it";
        const warn = styles.roleStyle(self.chrome, cs.levelStyle(.warn));
        try surface.text(line.region(), text, warn);
    } else try self.drawInput(surface, line, picker.query.items, "type to filter");

    const body: Rect = .{
        .x = inner.x,
        .y = inner.y + 1,
        .width = inner.width,
        .height = inner.height -| 1,
    };

    if (body.height == 0) return;
    const list_w: u16 = if (with_preview)
        @intCast(@min(wc.total() + 1, body.width * 2 / 5))
    else
        body.width;

    const list: Rect = .{ .x = body.x, .y = body.y, .width = list_w, .height = body.height };
    if (n == 0) {
        try surface.text(
            .{ .x = list.x + 1, .y = list.y, .width = list.width -| 1, .height = 1 },
            "no match",
            ground_dim,
        );
    } else {
        const rows: usize = @min(n, list.height);
        const first = scroll.scrollTop(
            .{ .top = 0, .selected = picker.selected, .count = n, .room = rows },
            {},
            scroll.oneLine,
        );
        for (0..rows) |r| {
            const item = picker.items.items[picker.shown.items[first + r]];
            const selected = first + r == picker.selected;
            const row: Rect = .{
                .x = list.x,
                .y = list.y + @as(u16, @intCast(r)),
                .width = list.width,
                .height = 1,
            };
            _ = try surface_rows.row(
                surface,
                row.region(),
                styles.rowLook(self.chrome, self.look.transparent),
                selected,
            );
            try drawWorkspaceRow(
                self,
                surface,
                row,
                item,
                wc,
                selected,
                first + r < picker.matched,
            );
        }
    }

    if (!with_preview) return;
    const sep_x = list.x + list.width;
    for (0..body.height) |r| try surface.text(
        .{ .x = sep_x, .y = body.y + @as(u16, @intCast(r)), .width = 1, .height = 1 },
        "│",
        styles.floatEdge(self.chrome, self.look.transparent),
    );

    const view: Rect = .{
        .x = sep_x + 2,
        .y = body.y,
        .width = (body.x + body.width) -| (sep_x + 2),
        .height = body.height,
    };

    try drawPreview(self, surface, view, picker);
}

/// The previewed workspace's layout scaled into `view`, each pane showing
/// its last rows; panes not read yet stay blank.
fn drawPreview(self: *App, surface: *Surface, view: Rect, picker: *const Picker) !void {
    if (view.width < 4 or view.height < 2) return;
    const w = self.workspace(picker.preview.workspace) orelse return;
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const ar = arena.allocator();
    const lay = try geometry.compute(ar, w.nodes, view, core_layout.Gaps.none);
    for (lay.separators.items) |sep| {
        const glyph: []const u8 = if (sep.vertical) "│" else "─";
        var y = sep.rect.y;
        while (y < sep.rect.y + sep.rect.height) : (y += 1) {
            var x = sep.rect.x;
            while (x < sep.rect.x + sep.rect.width) : (x += 1) try surface.text(
                .{ .x = x, .y = y, .width = 1, .height = 1 },
                glyph,
                styles.floatEdge(self.chrome, self.look.transparent),
            );
        }
    }

    var text = self.chrome.text(self.chrome.theme.roles.fg);
    text.bg = styles.floatGround(self.chrome, self.look.transparent).bg;
    for (lay.leaves.items) |leaf| {
        const r = leaf.rect;
        if (r.width == 0 or r.height == 0) continue;
        const all = picker.preview.lines(leaf.pane);
        const shown = all[all.len -| r.height..];
        for (shown, 0..) |l, i| {
            var buf: [1024]u8 = undefined;
            const clean = edges.clean(&buf, l);
            try surface.text(
                .{ .x = r.x, .y = r.y + @as(u16, @intCast(i)), .width = r.width, .height = 1 },
                text_width.fitPrefix(clean, r.width),
                text,
            );
        }
    }
}

/// The column widths of the workspace picker, from its items, each capped.
const WorkspaceColumns = struct {
    number: usize = 1,
    name: usize = 0,
    info: usize = 0,

    fn of(items: []const Picker.Item) WorkspaceColumns {
        var c: WorkspaceColumns = .{};
        for (items) |i| {
            c.number = @max(c.number, std.math.log10_int(@max(i.number, 1)) + 1);
            c.name = @max(c.name, text_width.width(i.label));
            var buf: [96]u8 = undefined;
            c.info = @max(c.info, text_width.width(infoText(&buf, i)));
        }
        c.name = @min(c.name, top_line.workspace_name_cells);
        c.info = @min(c.info, 32);
        return c;
    }

    /// Mark, number, glyph, the name and info two cells apart, `here`.
    fn total(c: WorkspaceColumns) usize {
        return 1 + c.number + 1 + 2 + (if (c.name > 0) c.name + 2 else 0) + c.info + 2 + 4;
    }
};

/// `n pane(s)`, then `· what runs` when known.
fn infoText(buf: []u8, item: Picker.Item) []const u8 {
    const plural = if (item.panes == 1) "" else "s";
    if (item.kind.len == 0)
        return std.fmt.bufPrint(buf, "{d} pane{s}", .{ item.panes, plural }) catch "";
    return std.fmt.bufPrint(
        buf,
        "{d} pane{s} · {s}",
        .{ item.panes, plural, item.kind },
    ) catch std.fmt.bufPrint(buf, "{d} pane{s}", .{ item.panes, plural }) catch "";
}

/// One workspace row; a row that does not match the query is drawn dim.
fn drawWorkspaceRow(
    self: *App,
    surface: *Surface,
    row: Rect,
    item: Picker.Item,
    c: WorkspaceColumns,
    selected: bool,
    matched: bool,
) !void {
    const bg = if (selected)
        styles.selectedRow(self.chrome).bg
    else
        styles.floatGround(self.chrome, self.look.transparent).bg;
    const tint = struct {
        fn f(st: Style, b: @FieldType(Style, "bg")) Style {
            var x = st;
            x.bg = b;
            return x;
        }
    }.f;

    const name_style = tint(
        if (matched) self.chrome.text(self.chrome.theme.roles.fg) else self.chrome.mutedText(),
        bg,
    );

    const info_style = tint(
        if (matched)
            self.chrome.text(self.chrome.theme.roles.fg_dim)
        else
            self.chrome.mutedText(),
        bg,
    );

    var num_style = tint(self.chrome.text(self.chrome.signalSwatch()), bg);
    if (!matched) num_style = tint(self.chrome.mutedText(), bg);
    const lv = item.level();
    const level_style = tint(
        if (lv == .none)
            self.chrome.mutedText()
        else
            styles.roleStyle(self.chrome, cs.levelStyle(lv)),
        bg,
    );

    const end = row.x +| row.width;
    var x = row.x + 1;
    const put = struct {
        fn f(
            s: *Surface,
            at: *u16,
            stop: u16,
            y: u16,
            w: usize,
            text: []const u8,
            st: Style,
        ) !void {
            if (at.* >= stop) return;
            const room: u16 = @intCast(@min(w, stop - at.*));
            if (text.len > 0)
                try s.text(.{ .x = at.*, .y = y, .width = room, .height = 1 }, text, st);
            at.* +|= room;
        }
    }.f;

    var nb: [8]u8 = undefined;
    try put(
        surface,
        &x,
        end,
        row.y,
        c.number + 1,
        std.fmt.bufPrint(&nb, "{d}", .{item.number}) catch "",
        num_style,
    );

    try put(
        surface,
        &x,
        end,
        row.y,
        2,
        if (lv == .none) "" else cs.glyph(cs.levelStyle(lv)),
        level_style,
    );

    if (c.name > 0)
        try put(
            surface,
            &x,
            end,
            row.y,
            c.name + 2,
            text_width.fitPrefix(item.label, c.name),
            name_style,
        );

    var ib: [96]u8 = undefined;
    var cb: [96]u8 = undefined;
    var wb: [96]u8 = undefined;
    try put(
        surface,
        &x,
        end,
        row.y,
        c.info + 2,
        surface_rows.fitWord(&wb, edges.clean(&cb, infoText(&ib, item)), c.info),
        info_style,
    );

    if (item.here and end > x) {
        const at = @max(x, end -| 5);
        try surface.text(
            .{ .x = at, .y = row.y, .width = end - at, .height = 1 },
            "here",
            info_style,
        );
    }
}

/// The column widths of the session picker, from its items, each capped.
const SessionColumns = struct {
    name: usize = 0,
    kind: usize = 0,
    root: usize = 0,
    roll: usize = 0,

    /// The widest the name and root columns grow, and the least `fit`
    /// cuts them to.
    const name_most = 32;
    const name_least = 12;
    const root_most = 28;
    const root_least = 12;

    fn of(items: []const Picker.Item) SessionColumns {
        var c: SessionColumns = .{};
        for (items) |i| {
            c.name = @max(c.name, text_width.width(i.label));
            c.kind = @max(c.kind, text_width.width(i.kind));
            c.root = @max(c.root, text_width.width(i.root));
            var buf: [16]u8 = undefined;
            c.roll = @max(c.roll, text_width.width(rollText(&buf, i)));
        }
        c.name = @min(c.name, name_most);
        c.kind = @min(c.kind, 10);
        c.root = @min(c.root, root_most);
        return c;
    }

    /// The columns cut to fit a row of `room` cells: the root first, then
    /// the name, each no further than its least.
    fn fit(c: SessionColumns, room: usize) SessionColumns {
        var out = c;
        var over = c.total() -| room;

        const root_cut = @min(over, out.root -| root_least);
        out.root -= root_cut;
        over -= root_cut;

        out.name -= @min(over, out.name -| name_least);
        return out;
    }

    /// Mark, glyph and gap, then the columns two cells apart.
    fn total(c: SessionColumns) usize {
        return 3 + c.name + 2 + c.kind + 2 + c.root + 2 + c.roll;
    }
};

/// `▲n` over every level, or empty without attention.
fn rollText(buf: []u8, item: Picker.Item) []const u8 {
    const total = item.counts[0] + item.counts[1] + item.counts[2];
    if (total == 0) return "";
    return std.fmt.bufPrint(buf, "{s}{d}", .{ top_line.attention_mark, total }) catch "";
}

/// One session row: attention glyph, name, `kind` and `root` tags (the
/// root cut with an ellipsis), the roll-up at the right. A row that does
/// not match the query is drawn dim.
fn drawSessionRow(
    self: *App,
    surface: *Surface,
    row: Rect,
    item: Picker.Item,
    c: SessionColumns,
    selected: bool,
    matched: bool,
) !void {
    const bg = if (selected)
        styles.selectedRow(self.chrome).bg
    else
        styles.floatGround(self.chrome, self.look.transparent).bg;
    const tint = struct {
        fn f(st: Style, b: @FieldType(Style, "bg")) Style {
            var x = st;
            x.bg = b;
            return x;
        }
    }.f;

    const name_style = tint(
        if (matched) self.chrome.text(self.chrome.theme.roles.fg) else self.chrome.mutedText(),
        bg,
    );

    const tag_style = tint(
        if (matched)
            self.chrome.text(self.chrome.theme.roles.fg_dim)
        else
            self.chrome.mutedText(),
        bg,
    );

    const lv = item.level();
    const level_style = tint(
        if (lv == .none)
            self.chrome.mutedText()
        else
            styles.roleStyle(self.chrome, cs.levelStyle(lv)),
        bg,
    );

    const end = row.x +| row.width;
    var x = row.x + 1;
    const put = struct {
        fn f(
            s: *Surface,
            at: *u16,
            stop: u16,
            y: u16,
            w: usize,
            text: []const u8,
            st: Style,
        ) !void {
            if (at.* >= stop) return;
            const room: u16 = @intCast(@min(w, stop - at.*));
            if (text.len > 0)
                try s.text(.{ .x = at.*, .y = y, .width = room, .height = 1 }, text, st);
            at.* +|= room;
        }
    }.f;

    try put(
        surface,
        &x,
        end,
        row.y,
        2,
        if (item.mark) |m| m.glyph else if (lv == .none) "" else cs.glyph(cs.levelStyle(lv)),
        if (item.mark) |m| tint(m.style, bg) else level_style,
    );

    try put(
        surface,
        &x,
        end,
        row.y,
        c.name + 2,
        text_width.fitPrefix(item.label, c.name),
        name_style,
    );

    const kind = text_width.fitPrefix(item.kind, c.kind);
    try put(surface, &x, end, row.y, c.kind + 2, kind, tag_style);
    var root_buf: [256]u8 = undefined;
    const root = surface_rows.fitWord(&root_buf, item.root, c.root);
    try put(surface, &x, end, row.y, c.root + 2, root, tag_style);
    var buf: [16]u8 = undefined;
    const roll = rollText(&buf, item);
    if (roll.len > 0 and end > x) {
        const w = text_width.width(roll);
        const at = @max(x, end -| @as(u16, @intCast(w)));
        try surface.text(
            .{ .x = at, .y = row.y, .width = end - at, .height = 1 },
            roll,
            level_style,
        );
    }
}

test "preview tail covers the pane's own screen when it is taller" {
    const a = std.testing.allocator;
    var p: Preview = .{};
    defer p.deinit(a);
    try std.testing.expectEqual(@as(u64, 47), p.tail("p1", 47));
    try p.set(a, "p1", &.{ .{ .string = "top" }, .{ .string = "  " } }, 60);
    try std.testing.expectEqual(@as(u64, 60), p.tail("p1", 47));
    try std.testing.expectEqual(@as(u64, 47), p.tail("p2", 47));
    try p.set(a, "p1", &.{}, 24);
    try std.testing.expectEqual(@as(u64, 47), p.tail("p1", 47));
    try p.set(a, "p1", &.{}, 5000);
    try std.testing.expectEqual(@as(u64, Preview.max_tail), p.tail("p1", 47));
    try std.testing.expectEqual(@as(u64, 1), p.tail("p3", 0));
}

test "session columns take long names and give way to a narrow box, root first" {
    var name = "a-long-session-name-for-the-api-work".*;
    var root = "~/src/venom-org/venomx-some-worktree".*;
    var items = [_]Picker.Item{.{ .id = @constCast("s0"), .label = &name, .root = &root }};
    const c = SessionColumns.of(&items);
    try std.testing.expectEqual(@as(usize, 32), c.name);
    try std.testing.expectEqual(@as(usize, 28), c.root);

    // Room for all of it: nothing is cut.
    try std.testing.expectEqual(c, c.fit(c.total()));

    // Ten cells short: the root gives them.
    const r = c.fit(c.total() - 10);
    try std.testing.expectEqual(@as(usize, 32), r.name);
    try std.testing.expectEqual(@as(usize, 18), r.root);

    // Thirty short: the root stops at its least, the name gives the rest.
    const n = c.fit(c.total() - 30);
    try std.testing.expectEqual(@as(usize, 12), n.root);
    try std.testing.expectEqual(@as(usize, 18), n.name);

    // No room at all: both stop at their least.
    const z = c.fit(0);
    try std.testing.expectEqual(@as(usize, 12), z.root);
    try std.testing.expectEqual(@as(usize, 12), z.name);
}
