//! `venomx notify center`: the notification centre as a small full-screen
//! program, meant for a global popup (the built-in mod+n bind, a shade on
//! the right). It lists the kept notifications grouped by where they came
//! from (`model.zig`), marks the ones it shows read, and acts
//! through public verbs only: `notify.list`, `notify.read`,
//! `notify.dismiss`, `notify.invoke`, `notify.dnd`, `screen.focus`,
//! `pane.list`, `pane.tag`, `keys.hint`, `status.list` and `status.click`. So another program can
//! replace it, with the same grants. Its keys are on the screen's key line
//! (`keys.hint`), never in its box; its counts and do-not-disturb state
//! are its frame's title note (its pane's `note` tag). It follows the
//! `notify.*` events: a post, read mark or close reads the list again; a
//! do-not-disturb change is applied as it comes. Below the notifications it
//! lists every tray item with its full text, enter as its click: the
//! tray's keyboard path. A tray change reads the list again too.

const std = @import("std");
const proto = @import("proto");
const json = proto.json;
const cli = @import("cli");
const term = @import("venom-term");
const w = term.widgets;
const model = @import("model.zig");
const host_layer = @import("../host.zig");
const Hint = host_layer.Hint;
const errorCode = host_layer.errorCode;
const okValue = host_layer.okValue;
const surface_rows = @import("../../ui/root.zig").surface_rows;
const Surface = term.Surface;
const Outcome = cli.Local.Outcome;
const Value = std.json.Value;

pub const Ctx = struct {
    environ: std.process.Environ,
    /// Notes the signal's events, and hands the others to `note`.
    call: host_layer.Call,
    /// A `notify.*` event came since the list was last read.
    stale: bool = false,
    /// The do-not-disturb state the last `notify.dnd_changed` gave, not yet
    /// applied.
    dnd: ?bool = null,

    /// Follows the notification events (posts, read marks, closes and
    /// do-not-disturb changes) and the ones that change the signal.
    fn subscribe(self: *Ctx) !void {
        self.call.on_event = note;
        try self.call.subscribe(&.{ "notify.*", "status.changed", "status.cleared" });
    }

    fn note(call: *host_layer.Call, item: Value) void {
        const self: *Ctx = @fieldParentPtr("call", call);
        const kind = json.str(item, "type") orelse return;
        if (std.mem.eql(u8, kind, "notify.dnd_changed")) {
            const data = if (item == .object) item.object.get("data") orelse return else return;
            if (data == .object) if (data.object.get("dnd")) |b| if (b == .bool) {
                self.dnd = b.bool;
            };
        } else if (std.mem.eql(u8, kind, "notify.posted") or
            std.mem.eql(u8, kind, "notify.read") or
            std.mem.eql(u8, kind, "notify.closed") or
            std.mem.eql(u8, kind, "status.changed") or
            std.mem.eql(u8, kind, "status.cleared"))
        {
            self.stale = true;
        }
    }
};

const State = struct {
    ctx: *Ctx,
    gpa: std.mem.Allocator,
    /// The centre's own: rows, calls, filter strings.
    long: std.mem.Allocator,
    centre: model.Centre,
    /// The last load's replies; the notes borrow from it.
    loaded: std.heap.ArenaAllocator,
    /// The filter row; typed into after `/`.
    input: w.TextInput,
    editing: bool = false,
    /// Which keys the key line names: the list's (false) or the filter's.
    declared: ?bool = null,
    /// The title note last set on the centre's pane.
    note: [64]u8 = undefined,
    note_len: ?usize = null,
    /// Ids unread when first shown: still listed as unread (bright, in the
    /// counts and the unread filter) until the centre closes or `x` deals
    /// with them, so the list does not empty under the reader.
    bright: std.StringHashMapUnmanaged(void) = .empty,
    /// The centre's own pane ($VENOMX_PANE): open moves the screens that
    /// view it.
    own: ?[]const u8,
    err: ?[]const u8 = null,
    top: usize = 0,
    /// Whether the centre has focus (focus reports): a hidden global popup
    /// keeps running, and must not mark what nobody sees read.
    seen: bool = true,

    fn deinit(self: *State) void {
        var it = self.bright.keyIterator();
        while (it.next()) |k| self.gpa.free(k.*);
        self.bright.deinit(self.gpa);
        self.loaded.deinit();
        self.input.deinit();
    }

    /// Reads the list again, then marks what it shows read.
    fn load(self: *State) !void {
        self.ctx.stale = false;
        var next = std.heap.ArenaAllocator.init(self.gpa);
        // Freed here only until it is installed as `loaded`.
        var installed = false;
        errdefer if (!installed) next.deinit();
        const a = next.allocator();
        var headers: std.StringHashMapUnmanaged([]const u8) = .empty;
        const panes = try self.ctx.call.request(a, "pane.list", .{ .object = .empty });
        const home = self.ctx.environ.getPosix("HOME");
        if (list(okValue(panes), "panes")) |xs| for (xs) |x| {
            const id = json.str(x, "pane") orelse continue;
            try headers.put(a, id, try paneHeader(a, x, home) orelse continue);
        };

        const listed = try self.ctx.call.request(
            a,
            "notify.list",
            try object(a, &.{.{ "history", .{ .bool = true } }}),
        );

        const ok = okValue(listed) orelse {
            self.err = try std.fmt.allocPrint(
                self.long,
                "notify.list: {s}",
                .{errorCode(listed) orelse "error"},
            );
            next.deinit();
            return;
        };

        const dnd = try self.ctx.call.request(a, "notify.dnd", .{ .object = .empty });
        if (okValue(dnd)) |x| if (x == .object) if (x.object.get(
            "dnd",
        )) |b| if (b == .bool) {
            self.centre.dnd = b.bool;
        };

        const notes = try model.parse(a, ok, &headers);
        // The tray section; without read on the segments it is empty.
        const segments = try self.ctx.call.request(a, "status.list", .{ .object = .empty });
        const tray = if (okValue(segments)) |x| try model.parseTray(a, x) else &.{};
        // Unread when first shown counts as unread until the centre closes:
        // bright, in the counts and the unread filter.
        for (notes) |*n| if (self.bright.contains(n.id)) {
            n.unread = true;
        };

        // The state owns the new replies from here, even if the centre fails
        // to take them; the old ones go at return, once the centre has let
        // go of them. `a` allocates in the moved-from copy: not used again.
        const old = self.loaded;

        defer old.deinit();
        self.loaded = next;
        installed = true;
        // Both lists switch to the new replies before anything can fail, so
        // the centre never keeps a slice of the old ones.
        self.centre.tray = tray;

        try self.centre.load(notes);
        if (!self.seen) return;
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        const s = scratch.allocator();
        for (try self.centre.shownUnread(s)) |id| {
            if (self.bright.contains(id)) continue;
            try self.bright.ensureUnusedCapacity(self.gpa, 1);
            self.bright.putAssumeCapacity(try self.gpa.dupe(u8, id), {});
            const v = try self.ctx.call.request(
                s,
                "notify.read",
                try object(s, &.{.{ "id", .{ .string = id } }}),
            );
            if (errorCode(v)) |code| self.err = try std.fmt.allocPrint(
                self.long,
                "notify.read: {s}",
                .{code},
            );
        }
    }

    /// Puts `n unread · dnd off` on the centre's frame (its pane's `note`
    /// tag) when it changed. Only in a venomx pane; a refusal is ignored.
    fn title(self: *State) !void {
        const pane = self.own orelse return;
        var buf: [64]u8 = undefined;
        const n = self.centre.unreadCount();
        const dnd = if (self.centre.dnd) "dnd on" else "dnd off";
        const text = (if (n == 0) std.fmt.bufPrint(
            &buf,
            "all read · {s}",
            .{dnd},
        ) else std.fmt.bufPrint(
            &buf,
            "{d} unread · {s}",
            .{ n, dnd },
        )) catch return;

        if (self.note_len) |len| if (std.mem.eql(u8, self.note[0..len], text)) return;
        @memcpy(self.note[0..text.len], text);
        self.note_len = text.len;
        try self.ctx.call.tag(pane, "note", text);
    }

    fn forget(self: *State, id: []const u8) void {
        const kv = self.bright.fetchRemove(id) orelse return;
        self.gpa.free(kv.key);
    }

    /// Runs the calls in order; false at the first failure (said on the
    /// bottom line).
    fn run(self: *State, calls: []const model.Call) !bool {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        for (calls) |c| {
            const verb: []const u8, const params: Value = switch (c) {
                .invoke => |x| .{ "notify.invoke", blk: {
                    var o = try object(
                        a,
                        &.{
                            .{ "id", .{ .string = x.id } },
                            .{ "action", .{ .string = x.action } },
                        },
                    );
                    if (self.own) |p| try o.object.put(a, "from_pane", .{ .string = p });
                    break :blk o;
                } },
                .dismiss => |id| .{
                    "notify.dismiss",
                    try object(a, &.{.{ "id", .{ .string = id } }}),
                },
                .read => |id| .{ "notify.read", try object(a, &.{.{ "id", .{ .string = id } }}) },
                .dnd_toggle => .{
                    "notify.dnd",
                    try object(a, &.{.{ "set", .{ .string = "toggle" } }}),
                },
                .focus => |pane| blk: {
                    const p = self.own orelse {
                        self.err = "open needs the centre to run in a venomx pane";
                        return false;
                    };
                    break :blk .{
                        "screen.focus",
                        try object(
                            a,
                            &.{
                                .{ "from_pane", .{ .string = p } },
                                .{ "pane", .{ .string = pane } },
                            },
                        ),
                    };
                },
                .click => |id| blk: {
                    const p = self.own orelse {
                        self.err = "a tray click needs the centre to run in a venomx pane";
                        return false;
                    };
                    break :blk .{
                        "status.click",
                        try object(
                            a,
                            &.{ .{ "id", .{ .string = id } }, .{ "from_pane", .{ .string = p } } },
                        ),
                    };
                },
            };
            const v = try self.ctx.call.request(a, verb, params);
            if (errorCode(v)) |code| {
                const e = v.object.get("error").?;
                const message = if (e == .object) json.str(e, "message") orelse "" else "";
                self.err = try std.fmt.allocPrint(
                    self.long,
                    "{s}: {s} {s}",
                    .{ verb, code, message },
                );
                return false;
            }
            // Dealt with: no longer kept as unread.
            switch (c) {
                .dismiss, .read => |id| self.forget(id),
                .invoke => |x| self.forget(x.id),
                else => {},
            }
            if (c == .dnd_toggle)
                if (okValue(v)) |x| if (x == .object) if (x.object.get(
                    "dnd",
                )) |b| if (b == .bool) {
                    self.centre.dnd = b.bool;
                };
        }

        return true;
    }
};

/// Runs the centre in this terminal until esc, or until enter opens a
/// notification.
pub fn run(
    ctx: *Ctx,
    long: std.mem.Allocator,
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *std.process.Environ.Map,
) !Outcome {
    var state: State = .{
        .ctx = ctx,
        .gpa = gpa,
        .long = long,
        .centre = .{ .a = long },
        .loaded = .init(gpa),
        .input = .init(gpa, .{ .placeholder = "filter" }),
        .own = ctx.environ.getPosix("VENOMX_PANE"),
    };
    defer state.deinit();
    // Following first, so nothing posted before the first read is missed.
    try ctx.subscribe();
    try state.load();
    try useSignal(&state);

    var host = term.Host.init(
        gpa,
        io,
        env,
        .{ .suspend_key = false, .focus_events = true },
    ) catch |err| return .{
        .failure = .{ .code = "unavailable", .message = @errorName(err) },
    };
    defer host.deinit();
    while (true) {
        if (ctx.call.signal) try useSignal(&state);
        if (ctx.stale) try state.load();
        if (ctx.dnd) |on| {
            state.centre.dnd = on;
            ctx.dnd = null;
        }
        try declare(&state);
        try state.title();
        try draw(&state, &host.surface);
        try host.present();
        const event = (try ctx.call.next(&host)) orelse continue;
        switch (event) {
            .quit => return .{ .status = 0 },
            .focus => |on| {
                state.seen = on;
                if (on) try state.load();
            },
            .key => |key| {
                if (try filterKey(&state, key)) continue;
                const effect = try state.centre.key(key);
                if (effect.say) |x| state.err = x;
                if (effect.calls.len > 0) {
                    state.err = null;
                    const done = try state.run(effect.calls);
                    if (done and effect.quit) return .{ .status = 0 };
                    try state.load();
                } else if (effect.quit) return .{ .status = 0 };
            },
            else => {},
        }
    }
}

/// Keys for the filter row: `/` starts typing into it; while typing,
/// enter keeps the filter and esc clears it, both back to the list. True
/// when the key was the filter's.
fn filterKey(state: *State, key: term.Input.Key) !bool {
    if (!w.keys.pressed(key)) return false;
    if (!state.editing) {
        if (!w.keys.char(key, '/')) return false;
        state.editing = true;
        return true;
    }
    if (w.keys.named(key, .escape)) {
        state.input.clear();
        state.editing = false;
        try state.centre.setQuery("");
        return true;
    }
    if (w.keys.named(key, .enter)) {
        state.editing = false;
        return true;
    }
    const done = try state.input.handleKey(key) orelse return false;
    if (done == .edited) try state.centre.setQuery(state.input.value());
    return true;
}

const list_hints = [_]Hint{
    .{ .key = "enter", .label = "go" },
    .{ .key = "1", .label = "act" },
    .{ .key = "2", .label = "act" },
    .{ .key = "3", .label = "act" },
    .{ .key = "4", .label = "act" },
    .{ .key = "x", .label = "dismiss" },
    .{ .key = "X", .label = "clear group" },
    .{ .key = "tab", .label = "unread/all" },
    .{ .key = "/", .label = "filter" },
    .{ .key = "D", .label = "do not disturb" },
    .{ .key = "escape", .label = "close" },
};

const filter_hints = [_]Hint{
    .{ .key = "enter", .label = "keep filter" },
    .{ .key = "tab", .label = "unread/all" },
    .{ .key = "escape", .label = "clear filter" },
};

/// Names the centre's keys on the screen's key line (`keys.hint` on its
/// own pane), when they change. Only in a venomx pane; a refusal is
/// ignored.
fn declare(state: *State) !void {
    const pane = state.own orelse return;
    if (state.declared) |x| if (x == state.editing) return;
    state.declared = state.editing;
    const hints: []const Hint = if (state.editing) &filter_hints else &list_hints;
    try state.ctx.call.hint(pane, hints, false);
}

/// A pane's group header from its `pane.list` entry: its program in
/// capitals, then its `title` tag, else where it runs (`BASH · ~/proj`),
/// else its current terminal title.
/// Null when nothing names it.
fn paneHeader(a: std.mem.Allocator, x: Value, home: ?[]const u8) !?[]const u8 {
    var title_tag: ?[]const u8 = null;
    if (x == .object)
        if (x.object.get("tags")) |tags| if (tags == .array) for (tags.array.items) |t| {
            const k = json.str(t, "key") orelse continue;
            if (std.mem.eql(u8, k, "title")) title_tag = json.str(t, "value");
        };
    const program = json.str(x, "process") orelse if (json.str(x, "argv0")) |p|
        std.fs.path.basename(p)
    else
        null;
    const current = x == .object and
        if (x.object.get("title_current")) |b| b == .bool and
            b.bool else false;
    const detail: ?[]const u8 = if (title_tag != null and title_tag.?.len > 0)
        title_tag
    else if (json.str(x, "cwd")) |c|
        try model.tilde(a, c, home)
    else if (current) json.str(x, "title") else null;
    const name = if (program) |p|
        (if (p.len > 1 and p[0] == '-') p[1..] else p)
    else
        (json.str(x, "title") orelse return null);
    if (name.len == 0) return null;
    return try model.header(a, name, detail);
}

/// The drawing theme with the session's signal (`useSignal`).
var popup_theme: w.Theme = w.Theme.default;
const theme = &popup_theme;

/// Draws with the signal of the session the centre's pane is in, so its
/// selection bar matches the screen's chrome. The default theme when the
/// daemon does not say. Read again after each event that can change it.
fn useSignal(state: *State) !void {
    popup_theme = try state.ctx.call.signalTheme(state.gpa, state.own);
}

/// The rows a listed row takes: a group header one; a note two (its
/// summary, then its body or actions), three when selected and about a
/// pane (`enter goes to the pane`), and a blank one after a group's last.
fn rowHeight(c: *const model.Centre, i: usize) u16 {
    const rows = c.rows.items;
    switch (rows[i]) {
        .group, .item => return 1,
        .note => |n| {
            var h: u16 = 2;
            if (i == c.selected and c.notes[n].pane != null) h += 1;
            if (i + 1 < rows.len and rows[i + 1] == .group) h += 1;
            return h;
        },
    }
}

/// For `w.list.scrollTop`: row `i`'s lines.
fn lineCount(heights: []const u16, i: usize) usize {
    return heights[i];
}

/// The cells between the frame's border and the content, left and right.
const pad: u16 = 1;

fn draw(state: *State, s: *Surface) !void {
    var arena = std.heap.ArenaAllocator.init(state.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = s.width;
    if (cols == 0 or s.height == 0) return;
    try s.clear(.{ .width = cols, .height = s.height }, theme.style(.normal));
    const c = &state.centre;
    const x0: u16 = if (cols > 2 * pad + 20) pad else 0;
    const iw: u16 = cols - 2 * x0;

    // The filter row: `› filter`, the cursor only while typing into it.
    try surface_rows.input(
        s,
        .{ .x = x0, .y = 0, .width = iw, .height = 1 },
        surface_rows.inputLook(theme),
        state.input.value(),
        state.input.cursor,
        if (state.editing) "filter" else "/ filter",
    );
    if (!state.editing) s.setCursor(null);
    if (s.height < 2) return;

    // The views: `unread 4   all 9`, the one shown bold and underlined.
    const t = c.tally();
    const on: term.Style = .{ .bold = true, .underline = .single };
    const views = [_]w.Span{
        .{
            .text = try std.fmt.allocPrint(a, "unread {d}", .{t.new}),
            .role = if (c.filter.new_only) .normal else .muted,
            .style = if (c.filter.new_only) on else null,
        },
        .{ .text = "   " },
        .{
            .text = try std.fmt.allocPrint(a, "all {d}", .{t.all}),
            .role = if (c.filter.new_only) .muted else .normal,
            .style = if (c.filter.new_only) null else on,
        },
    };
    _ = try w.text.drawSpans(s, x0, 1, iw, &views, theme, .{ .ellipsis = true });

    // The list, under a blank row; the last row is the footer.
    const list_y: u16 = 3;
    const last: u16 = s.height - 1;
    const room: usize = if (last > list_y) last - list_y else 0;
    const rows = c.rows.items;
    if (rows.len == 0 and room > 0) {
        const empty = if (c.notes.len == 0)
            "no notifications"
        else if (c.filter.query.len > 0)
            "nothing matches the filter"
        else
            "nothing unread · tab shows all";
        _ = try w.text.drawText(s, x0, list_y, iw, empty, .faint, theme, .{});
    }
    if (rows.len > 0) {
        const heights = try a.alloc(u16, rows.len);
        for (heights, 0..) |*h, i| h.* = rowHeight(c, i);
        const first = if (c.selected > 0 and rows[c.selected - 1] == .group)
            c.selected - 1
        else
            c.selected;
        state.top = w.list.scrollTop(
            .{
                .top = state.top,
                .selected = c.selected,
                .first = first,
                .count = rows.len,
                .room = room,
            },
            heights,
            lineCount,
        );
        const now_ms = proto.grants.nowSeconds() * 1000;
        var y: u16 = list_y;
        for (rows[state.top..], state.top..) |r, i| {
            if (y >= last) break;
            switch (r) {
                .group => |g| try drawGroup(s, x0, y, iw, g.name, !g.tray),
                .item => |ti| try drawItem(s, x0, y, iw, &c.tray[ti], i == c.selected),
                .note => |n| try drawNote(
                    a,
                    s,
                    x0,
                    y,
                    iw,
                    @min(heights[i], last - y),
                    &c.notes[n],
                    i == c.selected,
                    now_ms,
                ),
            }
            y += heights[i];
        }
    }

    // The footer: an error, else how many the unread view leaves out.
    if (last < list_y) return;
    if (state.err) |e| {
        _ = try w.text.drawText(s, x0, last, iw, e, .err, theme, .{ .ellipsis = true });
    } else if (c.filter.new_only and t.all > t.new) {
        _ = try w.text.drawText(
            s,
            x0,
            last,
            iw,
            try std.fmt.allocPrint(a, "+{d} read, older · tab shows all", .{t.all - t.new}),
            .muted,
            theme,
            .{ .ellipsis = true },
        );
    }
}

/// A tray item on one row: its icon, its full text, and its id at the
/// right.
fn drawItem(
    s: *Surface,
    x: u16,
    y: u16,
    width: u16,
    t: *const model.TrayItem,
    selected: bool,
) !void {
    const overlay = if (selected) theme.style(.selection) else null;
    _ = try surface_rows.row(
        s,
        .{ .x = x, .y = y, .width = width, .height = 1 },
        surface_rows.rowLook(theme),
        selected,
    );

    const cx = x + surface_rows.content_x;
    const room = width -| surface_rows.content_x;
    const id_w: u16 = @intCast(w.text.width(t.id));
    const spans = [_]w.Span{
        .{ .text = t.icon orelse "·", .role = .normal },
        .{ .text = "  " },
        .{ .text = t.text, .role = .normal },
    };

    const head_room = if (room > id_w + 2) room - (id_w + 2) else room;
    _ = try w.text.drawSpans(
        s,
        cx,
        y,
        head_room,
        &spans,
        theme,
        .{ .ellipsis = true, .overlay = overlay },
    );

    if (room > id_w + 2)
        _ = try w.text.drawText(
            s,
            x + width - id_w,
            y,
            id_w,
            t.id,
            .faint,
            theme,
            .{ .overlay = overlay },
        );
}

/// A group's header: its name, and `X clear` at the right when it has
/// notes.
fn drawGroup(s: *Surface, x: u16, y: u16, width: u16, name: []const u8, clearable: bool) !void {
    if (!clearable) {
        _ = try w.text.drawText(s, x, y, width, name, .muted, theme, .{ .ellipsis = true });
        return;
    }
    const clear = "X clear";
    const cw: u16 = @intCast(w.text.width(clear));
    const name_room = width -| (cw + 2);
    _ = try w.text.drawText(
        s,
        x,
        y,
        if (name_room > 0) name_room else width,
        name,
        .muted,
        theme,
        .{ .ellipsis = true },
    );
    if (name_room > 0) _ = try w.text.drawText(s, x + width - cw, y, cw, clear, .muted, theme, .{});
}

/// A note in `lines` rows: the level glyph, the summary and its age; then
/// its actions (`1 Allow · 2 Deny`) while open, else its body; then, when
/// selected, where enter goes. Read ones are dim.
fn drawNote(
    a: std.mem.Allocator,
    s: *Surface,
    x: u16,
    y: u16,
    width: u16,
    lines: u16,
    n: *const model.Note,
    selected: bool,
    now_ms: i64,
) !void {
    const overlay = if (selected) theme.style(.selection) else null;
    const shown: u16 = if (selected and n.pane != null) 3 else 2;
    _ = try surface_rows.row(
        s,
        .{ .x = x, .y = y, .width = width, .height = @min(lines, shown) },
        surface_rows.rowLook(theme),
        selected,
    );
    const bright = n.unread;
    const cx = x + surface_rows.content_x;
    const room = width -| surface_rows.content_x;

    // Line one: glyph, summary, age at the right.
    const when = std.mem.trimStart(u8, try age(a, now_ms - n.posted_at_ms), " ");
    const age_w: u16 = @intCast(w.text.width(when));
    var spans: std.ArrayList(w.Span) = .empty;
    const level = levelMark(n);
    try spans.append(a, .{ .text = level.glyph, .role = level.role });
    try spans.append(a, .{ .text = " " });
    try spans.append(
        a,
        .{
            .text = n.summary,
            .role = if (bright) .normal else .muted,
            .style = if (bright) .{ .bold = true } else null,
        },
    );
    if (n.count > 1)
        try spans.append(
            a,
            .{ .text = try std.fmt.allocPrint(a, " ×{d}", .{n.count}), .role = .muted },
        );
    if (n.closed) |why| try spans.append(
        a,
        .{ .text = try std.fmt.allocPrint(a, "  ({s})", .{why}), .role = .faint },
    );
    const head_room = room -| (age_w + 2);
    _ = try w.text.drawSpans(
        s,
        cx,
        y,
        head_room,
        spans.items,
        theme,
        .{ .ellipsis = true, .overlay = overlay },
    );
    if (room > age_w) _ = try w.text.drawText(
        s,
        x + width - age_w,
        y,
        age_w,
        when,
        if (bright) .muted else .faint,
        theme,
        .{ .overlay = overlay },
    );
    if (lines < 2) return;

    // Line two, under the summary: the actions while open, else the body.
    const bx = cx + 2;
    const body_room = room -| 3;
    spans.clearRetainingCapacity();
    if (n.open and n.actions.len > 0) {
        for (n.actions[0..@min(n.actions.len, 4)], 1..) |act, i| {
            if (i > 1) try spans.append(a, .{ .text = " · ", .role = .muted });
            try spans.append(
                a,
                .{
                    .text = try std.fmt.allocPrint(a, "{d}", .{i}),
                    .role = .normal,
                    .style = .{ .bold = true },
                },
            );
            try spans.append(
                a,
                .{
                    .text = try std.fmt.allocPrint(a, " {s}", .{act.label}),
                    .role = if (bright) .secondary else .muted,
                },
            );
        }
    } else if (n.body) |b| {
        const line = b[0 .. std.mem.indexOfScalar(u8, b, '\n') orelse b.len];
        const buf = try a.alloc(u8, line.len + "…".len);
        try spans.append(
            a,
            .{
                .text = surface_rows.fitWord(buf, line, body_room),
                .role = if (bright) .secondary else .faint,
            },
        );
    }
    if (spans.items.len > 0)
        _ = try w.text.drawSpans(
            s,
            bx,
            y + 1,
            body_room,
            spans.items,
            theme,
            .{ .ellipsis = true, .overlay = overlay },
        );
    if (lines < 3 or shown < 3) return;
    _ = try w.text.drawText(
        s,
        bx,
        y + 2,
        body_room,
        "enter goes to the pane",
        .muted,
        theme,
        .{ .ellipsis = true, .overlay = overlay },
    );
}

/// A notification's level as a glyph in its status colour: `✕` error
/// (and every critical one), `▲` warn, `●` ok, `◆` info.
const Level = struct { glyph: []const u8, role: w.Role };

fn levelMark(n: *const model.Note) Level {
    if (n.urgency == .critical) return .{ .glyph = "✕", .role = .err };
    return switch (n.style) {
        .accent => .{ .glyph = "◆", .role = .info },
        .ok => .{ .glyph = "●", .role = .ok },
        .warn => .{ .glyph = "▲", .role = .warn },
        .@"error" => .{ .glyph = "✕", .role = .err },
    };
}

/// `12s`, `5m`, `3h`, `2d`.
fn age(a: std.mem.Allocator, ms: i64) ![]const u8 {
    const sec = @max(@divFloor(ms, 1000), 0);
    if (sec < 60) return std.fmt.allocPrint(a, "{d: >3}s", .{sec});
    if (sec < 3600) return std.fmt.allocPrint(a, "{d: >3}m", .{@divFloor(sec, 60)});
    if (sec < 86400) return std.fmt.allocPrint(a, "{d: >3}h", .{@divFloor(sec, 3600)});
    return std.fmt.allocPrint(a, "{d: >3}d", .{@divFloor(sec, 86400)});
}

fn object(a: std.mem.Allocator, pairs: []const struct { []const u8, Value }) !Value {
    var o: std.json.ObjectMap = .empty;
    for (pairs) |p| try o.put(a, p[0], p[1]);
    return .{ .object = o };
}

fn list(v: ?Value, key: []const u8) ?[]const Value {
    const x = v orelse return null;
    if (x != .object) return null;
    const l = x.object.get(key) orelse return null;
    return if (l == .array) l.array.items else null;
}

test "a notification's level is a glyph; every critical one is the error cross" {
    const t = std.testing;
    const critical = levelMark(
        &.{ .id = "n1", .app = "x", .summary = "s", .urgency = .critical, .style = .accent },
    );
    try t.expectEqualStrings("✕", critical.glyph);
    try t.expectEqual(w.Role.err, critical.role);
    try t.expectEqualStrings("◆", levelMark(&.{ .id = "n2", .app = "x", .summary = "s" }).glyph);
    try t.expectEqualStrings(
        "▲",
        levelMark(&.{ .id = "n3", .app = "x", .summary = "s", .style = .warn }).glyph,
    );
}

test "a load that fails after taking the new list frees each list once" {
    const t = std.testing;
    const c = std.c;
    var fds: [2]c.fd_t = undefined;
    try t.expectEqual(@as(c_int, 0), c.socketpair(c.AF.UNIX, c.SOCK.STREAM, 0, &fds));
    defer _ = c.close(fds[1]);
    // The server's replies, in request order (pane.list, notify.list,
    // notify.dnd, status.list, notify.read): a first load that marks n1
    // read, then a second whose `notify.read` reply is not an object.
    const replies =
        \\{"id":1,"ok":{"panes":[]}}
        \\{"id":2,"ok":{"notifications":[{"id":"n1","app":"a","summary":"s"}]}}
        \\{"id":3,"ok":{"dnd":false}}
        \\{"id":4,"ok":{}}
        \\{"id":5,"ok":{}}
        \\{"id":6,"ok":{"panes":[]}}
        \\{"id":7,"ok":{"notifications":[{"id":"n1","app":"a","summary":"s"},{"id":"n2","app":"a","summary":"t"}]}}
        \\{"id":8,"ok":{"dnd":true}}
        \\{"id":9,"ok":{}}
        \\[]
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
    var ctx: Ctx = .{ .environ = .empty, .call = .{ .client = &client, .stopped = &stopped } };
    var long = std.heap.ArenaAllocator.init(t.allocator);
    defer long.deinit();
    var state: State = .{
        .ctx = &ctx,
        .gpa = t.allocator,
        .long = long.allocator(),
        .centre = .{ .a = long.allocator() },
        .loaded = .init(t.allocator),
        .input = .init(t.allocator, .{ .placeholder = "filter" }),
        .own = null,
    };

    defer state.deinit();
    try state.load();
    try t.expectEqual(@as(usize, 1), state.centre.notes.len);
    try t.expectError(error.InvalidResponse, state.load());
    // The centre keeps the list the failed load took; it is still alive.
    try t.expectEqual(@as(usize, 2), state.centre.notes.len);
    try t.expectEqualStrings("n2", state.centre.notes[0].id);
}
