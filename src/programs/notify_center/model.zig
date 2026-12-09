//! The notification centre's model (`venomx notify center`): the kept
//! notifications of a `notify.list` reply grouped by where they came from
//! (the subject pane's name, else the app), newest group and newest
//! notification first, through the filters (unread: unread or still open,
//! or all; and a text query), and what each key asks the server to do.
//! Pure: the program (`tui.zig`) loads, draws and runs the
//! calls; a scripted test drives the keys here.

const std = @import("std");
const json = @import("proto").json;
const term = @import("venom-term");
const w = term.widgets;
const Style = @import("../../core/root.zig").notification.Style;
const Action = @import("../../core/root.zig").notification.Action;
const unread_mod = @import("../../ui/root.zig").notify_history;
const filled = unread_mod.filled;
const Key = term.Input.Key;
const Value = std.json.Value;

pub const Urgency = enum { low, normal, critical };

/// One kept notification.
pub const Note = struct {
    id: []const u8,
    app: []const u8,
    summary: []const u8,
    body: ?[]const u8 = null,
    urgency: Urgency = .normal,
    style: Style = .accent,
    /// What `open` goes to: the subject, else the source pane.
    pane: ?[]const u8 = null,
    /// The group it is listed under: its pane's header, else the app's
    /// (`header`). Empty: the app as it is.
    group: []const u8 = "",
    /// Not read, not muted, open or closed only by its time running out.
    unread: bool = false,
    /// Not closed: it can still be dismissed or acted on.
    open: bool = true,
    /// Why it closed (dismissed, expired, action, ...), when it did.
    closed: ?[]const u8 = null,
    posted_at_ms: i64 = 0,
    count: u32 = 1,
    actions: []const Action = &.{},

    pub fn groupName(self: Note) []const u8 {
        return if (self.group.len > 0) self.group else self.app;
    }
};

/// A tray item, from a `status.list` reply: what the bar draws as its
/// icon, listed with its full text.
pub const TrayItem = struct {
    id: []const u8,
    text: []const u8,
    icon: ?[]const u8 = null,
    /// The pane that owns it, when one does.
    pane: ?[]const u8 = null,
};

/// The `tray` group's segments of `ok` (a `status.list` result), in the
/// bar's order: priority, then id. They borrow from `ok`; the slice is
/// `a`'s.
pub fn parseTray(a: std.mem.Allocator, ok: Value) ![]TrayItem {
    var out: std.ArrayList(TrayItem) = .empty;
    var prio: std.ArrayList(i64) = .empty;
    const list = if (ok == .object)
        ok.object.get("segments") orelse return out.items
    else
        return out.items;

    if (list != .array) return out.items;
    for (list.array.items) |item| {
        if (item != .object) continue;
        const o = item;
        const group = filled(o, "group") orelse continue;
        if (!std.mem.eql(u8, group, "tray")) continue;
        const id = filled(o, "id") orelse continue;
        const text = if (json.get(o, "text")) |t| (if (t == .string) t.string else "") else "";
        const p = if (json.get(o, "priority")) |x| (if (x == .integer) x.integer else 50) else 50;
        var at: usize = 0;
        while (at < out.items.len and
            (prio.items[at] > p or (prio.items[at] == p and std.mem.lessThan(
                u8,
                out.items[at].id,
                id,
            )))) at += 1;
        try out.insert(
            a,
            at,
            .{ .id = id, .text = text, .icon = filled(o, "icon"), .pane = filled(o, "pane") },
        );
        try prio.insert(a, at, p);
    }

    return out.items;
}

/// A group's header: `name` in capitals, then ` · detail` when there is
/// one (`BASH · ~/proj`, `VIM · notes`, `VENOMX`). In `a`.
pub fn header(a: std.mem.Allocator, name: []const u8, detail: ?[]const u8) ![]const u8 {
    const up = try std.ascii.allocUpperString(a, name);
    const d = detail orelse return up;
    if (d.len == 0 or std.ascii.eqlIgnoreCase(d, name)) return up;
    return std.fmt.allocPrint(a, "{s} · {s}", .{ up, d });
}

/// `path` with `home` at its start written `~`.
pub fn tilde(a: std.mem.Allocator, path: []const u8, home: ?[]const u8) ![]const u8 {
    const h = home orelse return path;
    if (h.len < 2 or !std.mem.startsWith(u8, path, h)) return path;
    if (path.len == h.len) return "~";
    if (path[h.len] != '/') return path;
    return std.fmt.allocPrint(a, "~{s}", .{path[h.len..]});
}

/// The notes of `ok` (a `notify.list` result with `history=true`), newest
/// first. `headers` maps a pane id to its group header; a note about no
/// known pane goes under its app's. Entries without an id or summary are
/// skipped. They borrow from `ok`; the slice is `a`'s.
pub fn parse(
    a: std.mem.Allocator,
    ok: Value,
    headers: *const std.StringHashMapUnmanaged([]const u8),
) ![]Note {
    var out: std.ArrayList(Note) = .empty;
    const list = if (ok == .object)
        ok.object.get("notifications") orelse return out.items
    else
        return out.items;

    if (list != .array) return out.items;
    for (list.array.items) |item| {
        if (item != .object) continue;
        const o = item;
        const id = filled(o, "id") orelse continue;
        const summary = filled(o, "summary") orelse continue;
        const source_pane = if (json.get(o, "source")) |s|
            (if (s == .object) filled(s, "pane") else null)
        else
            null;
        const pane = filled(o, "subject") orelse source_pane;
        var actions: std.ArrayList(Action) = .empty;
        if (json.get(o, "actions")) |xs| if (xs == .array) for (xs.array.items) |x| {
            if (x != .object) continue;
            try actions.append(
                a,
                .{
                    .id = filled(x, "id") orelse continue,
                    .label = filled(x, "label") orelse continue,
                },
            );
        };
        const app = filled(o, "app") orelse "?";
        try out.append(a, .{
            .id = id,
            .app = app,
            .summary = summary,
            .body = filled(o, "body"),
            .urgency = std.meta.stringToEnum(
                Urgency,
                filled(o, "urgency") orelse "normal",
            ) orelse .normal,
            .style = std.meta.stringToEnum(
                Style,
                filled(o, "style") orelse "accent",
            ) orelse .accent,
            .pane = pane,
            .group = (if (pane) |p| headers.get(p) else null) orelse try header(a, app, null),
            .unread = unread_mod.unread(o),
            .open = filled(o, "closed") == null,
            .closed = filled(o, "closed"),
            .posted_at_ms = if (json.get(o, "posted_at_ms")) |x|
                (if (x == .integer) x.integer else 0)
            else
                0,
            .count = if (json.get(o, "count")) |x|
                (if (x == .integer) std.math.cast(u32, x.integer) orelse 1 else 1)
            else
                1,
            .actions = actions.items,
        });
    }

    // Newest first; the server lists in post order, so reverse, then sort
    // stably by time.
    std.mem.reverse(Note, out.items);

    std.sort.insertion(Note, out.items, {}, struct {
        fn newer(_: void, x: Note, y: Note) bool {
            return x.posted_at_ms > y.posted_at_ms;
        }
    }.newer);

    return out.items;
}

pub const Filter = struct {
    /// Unread or still open: what has not been dealt with yet.
    new_only: bool = false,
    /// Kept when its summary, body, app or group holds this, case
    /// ignored. Empty: every one.
    query: []const u8 = "",

    pub fn matches(self: Filter, n: Note) bool {
        if (self.query.len == 0) return true;
        for ([_][]const u8{ n.summary, n.body orelse "", n.app, n.group }) |x| {
            if (std.ascii.findIgnoreCase(x, self.query) != null) return true;
        }
        return false;
    }

    pub fn keeps(self: Filter, n: Note) bool {
        if (self.new_only and !n.unread and !n.open) return false;
        return self.matches(n);
    }
};

/// A listed row: a group's header, a note (an index into `notes`), or a
/// tray item (an index into `tray`), listed last under their own header.
pub const Row = union(enum) {
    group: struct { name: []const u8, total: usize, unread: usize, tray: bool = false },
    note: usize,
    item: usize,
};

/// What a key asks the server to do.
pub const Call = union(enum) {
    /// `notify.invoke`: `open` (moving the centre's screen) or an action id.
    invoke: struct { id: []const u8, action: []const u8 },
    dismiss: []const u8,
    read: []const u8,
    /// `notify.dnd --set toggle`.
    dnd_toggle,
    /// `screen.focus` of the centre's screen: open on a closed notification.
    focus: []const u8,
    /// `status.click` of a tray item as the centre's screen.
    click: []const u8,
};

pub const Effect = struct {
    calls: []const Call = &.{},
    /// The program ends once the calls succeed.
    quit: bool = false,
    /// Nothing to do but say this.
    say: ?[]const u8 = null,
};

/// How many notes the two views list: unread (new) and all, through the
/// query.
pub const Tally = struct { new: usize = 0, all: usize = 0 };

pub const Centre = struct {
    /// Owns `rows`, the calls and the query.
    a: std.mem.Allocator,
    notes: []const Note = &.{},
    /// The tray, listed after the notifications whatever the view.
    tray: []const TrayItem = &.{},
    /// Unread until `tab`.
    filter: Filter = .{ .new_only = true },
    rows: std.ArrayList(Row) = .empty,
    /// An index into `rows`; always a note row when there is one.
    selected: usize = 0,
    dnd: bool = false,

    /// Lists `notes` (newest first) through the filter, keeping the selected
    /// notification selected when it is still listed.
    /// The previous notes must outlive the call.
    pub fn load(self: *Centre, notes: []const Note) !void {
        const keep = if (self.current()) |n| n.id else null;
        self.notes = notes;
        try self.relist(keep, true);
    }

    /// Lists `items` as the tray section. They must outlive the next load.
    pub fn loadTray(self: *Centre, items: []const TrayItem) !void {
        const keep = if (self.current()) |n| n.id else null;
        self.tray = items;
        try self.relist(keep, true);
    }

    fn rebuild(self: *Centre) !void {
        return self.relist(if (self.current()) |n| n.id else null, false);
    }

    /// Filters by `text` (copied).
    pub fn setQuery(self: *Centre, text: []const u8) !void {
        if (std.mem.eql(u8, text, self.filter.query)) return;
        self.filter.query = try self.a.dupe(u8, text);
        try self.rebuild();
    }

    /// When `keep` is gone: the note now in its place (`in_place`, after a
    /// reload), else the first listed one (after a filter change).
    fn relist(self: *Centre, keep: ?[]const u8, in_place: bool) !void {
        self.rows.clearRetainingCapacity();
        // Groups in the order of their newest listed note.
        var groups: std.ArrayList([]const u8) = .empty;
        defer groups.deinit(self.a);
        for (self.notes) |n| if (self.filter.keeps(n)) {
            for (groups.items) |x| {
                if (std.mem.eql(u8, x, n.groupName())) break;
            } else try groups.append(self.a, n.groupName());
        };

        for (groups.items) |name| {
            const at = self.rows.items.len;
            try self.rows.append(self.a, .{ .group = .{ .name = name, .total = 0, .unread = 0 } });
            for (self.notes, 0..) |n, i| if (self.filter.keeps(n) and
                std.mem.eql(u8, n.groupName(), name))
            {
                try self.rows.append(self.a, .{ .note = i });
                self.rows.items[at].group.total += 1;
                self.rows.items[at].group.unread += @intFromBool(n.unread);
            };
        }

        // The tray: state, not events, so the unread view lists it too.
        const at = self.rows.items.len;
        for (self.tray, 0..) |t, i| if (self.filter.query.len == 0 or
            std.ascii.findIgnoreCase(t.text, self.filter.query) != null or
            std.ascii.findIgnoreCase(t.id, self.filter.query) != null)
        {
            if (self.rows.items.len == at)
                try self.rows.append(
                    self.a,
                    .{ .group = .{ .name = "TRAY", .total = 0, .unread = 0, .tray = true } },
                );
            try self.rows.append(self.a, .{ .item = i });
            self.rows.items[at].group.total += 1;
        };

        if (keep) |id| for (self.rows.items, 0..) |r, i| if (r == .note and
            std.mem.eql(u8, self.notes[r.note].id, id))
        {
            self.selected = i;
            return;
        };

        self.selected = if (in_place) @min(self.selected, self.rows.items.len -| 1) else 0;
        self.settle();
    }

    /// Moves the selection off a group header to its first note.
    fn settle(self: *Centre) void {
        if (self.selected + 1 < self.rows.items.len and self.rows.items[self.selected] == .group)
            self.selected += 1;
    }

    pub fn current(self: *const Centre) ?*const Note {
        if (self.selected >= self.rows.items.len) return null;
        return switch (self.rows.items[self.selected]) {
            .note => |i| &self.notes[i],
            .group, .item => null,
        };
    }

    pub fn currentItem(self: *const Centre) ?*const TrayItem {
        if (self.selected >= self.rows.items.len) return null;
        return switch (self.rows.items[self.selected]) {
            .item => |i| &self.tray[i],
            .group, .note => null,
        };
    }

    fn move(self: *Centre, down: bool) void {
        var i = self.selected;
        while (true) {
            if (down) {
                if (i + 1 >= self.rows.items.len) return;
                i += 1;
            } else {
                if (i == 0) return;
                i -= 1;
            }
            if (self.rows.items[i] != .group) break;
        }
        self.selected = i;
    }

    /// The counts of the two views, through the query.
    pub fn tally(self: *const Centre) Tally {
        var t: Tally = .{};
        for (self.notes) |n| if (self.filter.matches(n)) {
            t.all += 1;
            t.new += @intFromBool(n.unread or n.open);
        };
        return t;
    }

    /// The unread notes, whatever the filter.
    pub fn unreadCount(self: *const Centre) usize {
        var n: usize = 0;
        for (self.notes) |x| n += @intFromBool(x.unread);
        return n;
    }

    /// The ids of listed unread notes: shown, so the program marks them
    /// read (they stay bright until it closes).
    pub fn shownUnread(self: *const Centre, a: std.mem.Allocator) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (self.rows.items) |r| if (r == .note and
            self.notes[r.note].unread) try out.append(a, self.notes[r.note].id);
        return out.items;
    }

    /// The listed notes of the selected one's group.
    fn group(self: *const Centre) []const Row {
        var start = self.selected;
        while (start > 0 and self.rows.items[start] == .note) start -= 1;
        var end = start + 1;
        while (end < self.rows.items.len and self.rows.items[end] == .note) end += 1;
        return self.rows.items[start + 1 .. end];
    }

    /// `x` on one note: dismiss an open one, mark a closed unread one read.
    fn handled(n: *const Note) ?Call {
        if (n.open) return .{ .dismiss = n.id };
        if (n.unread) return .{ .read = n.id };
        return null;
    }

    fn one(self: *Centre, c: Call) !Effect {
        const calls = try self.a.alloc(Call, 1);
        calls[0] = c;
        return .{ .calls = calls };
    }

    /// The centre's keys. The filter's text input is the program's.
    pub fn key(self: *Centre, k: Key) !Effect {
        if (!w.keys.pressed(k)) return .{};
        if (w.keys.named(k, .escape) or w.keys.ctrl(k, 'c') or w.keys.char(k, 'q'))
            return .{ .quit = true };
        if (w.keys.named(k, .down) or w.keys.char(k, 'j') or w.keys.ctrl(k, 'n')) {
            self.move(true);
            return .{};
        }

        if (w.keys.named(k, .up) or w.keys.char(k, 'k') or w.keys.ctrl(k, 'p')) {
            self.move(false);
            return .{};
        }

        if (w.keys.named(k, .tab) and !k.mods.ctrl and !k.mods.alt) {
            self.filter.new_only = !self.filter.new_only;
            try self.rebuild();
            return .{};
        }

        // Shifted keys first: kitty reports `X` as `x` with shift.
        if (w.keys.char(k, 'D')) return self.one(.dnd_toggle);
        if (w.keys.char(k, 'X')) {
            if (self.current() == null) return .{};
            var calls: std.ArrayList(Call) = .empty;
            for (self.group()) |r| if (handled(
                &self.notes[r.note],
            )) |c| try calls.append(self.a, c);
            if (calls.items.len == 0) return .{ .say = "nothing left to clear in this group" };
            return .{ .calls = calls.items };
        }

        if (self.currentItem()) |t| if (w.keys.named(k, .enter)) {
            const calls = try self.a.alloc(Call, 1);
            calls[0] = .{ .click = t.id };
            return .{ .calls = calls, .quit = true };
        };

        const n = self.current() orelse return .{};
        if (w.keys.named(k, .enter)) {
            const pane = n.pane orelse return .{ .say = "this notification is about no pane" };
            if (n.open) {
                const calls = try self.a.alloc(Call, 1);
                calls[0] = .{ .invoke = .{ .id = n.id, .action = "open" } };
                return .{ .calls = calls, .quit = true };
            }
            const calls = try self.a.alloc(Call, if (n.unread) 2 else 1);
            calls[0] = .{ .focus = pane };
            if (n.unread) calls[1] = .{ .read = n.id };
            return .{ .calls = calls, .quit = true };
        }

        if (w.keys.char(k, 'x'))
            return if (handled(n)) |c|
                self.one(c)
            else
                .{ .say = "already dismissed and read" };

        if (k.codepoint >= '1' and
            k.codepoint <= '4' and
            !k.mods.ctrl and
            !k.mods.alt and
            !k.mods.shift)
        {
            const i = k.codepoint - '1';
            if (i >= n.actions.len) return .{ .say = "no such action" };
            if (!n.open) return .{ .say = "the notification is closed" };
            return self.one(.{ .invoke = .{ .id = n.id, .action = n.actions[i].id } });
        }

        return .{};
    }
};

const testing = std.testing;

test "a scripted run: groups, views, query, enter, actions, dismiss, clear and do-not-disturb" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const reply =
        \\{"notifications":[
        \\{"id":"n1","app":"cargo","summary":"build done","urgency":"low","source":{"pane":"p1","principal":"x"},"read":false,"posted_at_ms":100},
        \\{"id":"n2","app":"claude","summary":"needs you","urgency":"critical","subject":"p2","read":false,"posted_at_ms":200,"actions":[{"id":"yes","label":"Allow"},{"id":"no","label":"Deny"}]},
        \\{"id":"n3","app":"cargo","summary":"tests failed","urgency":"normal","subject":"p1","read":false,"closed":"expired","posted_at_ms":300},
        \\{"id":"n4","app":"claude","summary":"old","urgency":"normal","subject":"p2","read":true,"closed":"dismissed","posted_at_ms":50},
        \\{"id":"n5","app":"venomx","summary":"restored","urgency":"normal","read":false,"posted_at_ms":10}]}
    ;
    const parsed = try std.json.parseFromSliceLeaky(Value, a, reply, .{});
    var headers: std.StringHashMapUnmanaged([]const u8) = .empty;
    try headers.put(a, "p1", "BASH · ~/proj");
    try headers.put(a, "p2", "CLAUDE · fix it");
    const notes = try parse(a, parsed, &headers);
    try testing.expectEqual(@as(usize, 5), notes.len);
    try testing.expectEqualStrings("n3", notes[0].id);
    try testing.expectEqualStrings("VENOMX", notes[4].group);

    var c: Centre = .{ .a = a };
    try c.load(notes);
    // It opens on the new ones: n4 was read and dismissed.
    try testing.expectEqual(@as(usize, 7), c.rows.items.len);
    try testing.expectEqual(Tally{ .new = 4, .all = 5 }, c.tally());
    try testing.expectEqual(@as(usize, 4), c.unreadCount());
    const k = w.keys.testKey;
    _ = try c.key(w.keys.testNamed(.tab));
    // The pane groups: bash (newest n3), then claude (n2), then venomx.
    const want = [_][]const u8{
        "BASH · ~/proj",
        "n3",
        "n1",
        "CLAUDE · fix it",
        "n2",
        "n4",
        "VENOMX",
        "n5",
    };
    try testing.expectEqual(want.len, c.rows.items.len);
    for (c.rows.items, want) |r, x| switch (r) {
        .group => |grp| try testing.expectEqualStrings(x, grp.name),
        .note => |i| try testing.expectEqualStrings(x, c.notes[i].id),
        .item => |i| try testing.expectEqualStrings(x, c.tray[i].id),
    };
    try testing.expectEqual(@as(usize, 2), c.rows.items[0].group.unread);
    try testing.expectEqualStrings("n3", c.current().?.id);
    // Shown unread ones get marked read: n3, n1, n2, n5.
    try testing.expectEqual(@as(usize, 4), (try c.shownUnread(a)).len);

    // Down skips the claude header.
    _ = try c.key(k('j', .{}));
    _ = try c.key(k('j', .{}));
    try testing.expectEqualStrings("n2", c.current().?.id);
    // 2 runs the second action; 3 is none.
    var e = try c.key(k('2', .{}));
    try testing.expectEqualStrings("no", e.calls[0].invoke.action);
    try testing.expectEqualStrings("n2", e.calls[0].invoke.id);
    try testing.expect((try c.key(k('3', .{}))).say != null);
    // x dismisses the open one; X clears the group (n4 is already done).
    e = try c.key(k('x', .{}));
    try testing.expectEqualStrings("n2", e.calls[0].dismiss);
    e = try c.key(k('X', .{}));
    try testing.expectEqual(@as(usize, 1), e.calls.len);
    try testing.expectEqualStrings("n2", e.calls[0].dismiss);
    // enter on an open one invokes open and closes the centre.
    e = try c.key(w.keys.testNamed(.enter));
    try testing.expect(e.quit);
    try testing.expectEqualStrings("open", e.calls[0].invoke.action);
    // D toggles do-not-disturb.
    e = try c.key(k('D', .{}));
    try testing.expect(e.calls[0] == .dnd_toggle);

    // Back to unread: n4 goes, n2 stays selected.
    _ = try c.key(w.keys.testNamed(.tab));
    for (c.rows.items) |r| if (r == .note) try testing.expect(
        !std.mem.eql(u8, c.notes[r.note].id, "n4"),
    );
    try testing.expectEqualStrings("n2", c.current().?.id);
    // The query matches a group's header too: `bash` keeps n3 and n1.
    try c.setQuery("bash");
    try testing.expectEqual(@as(usize, 3), c.rows.items.len);
    try testing.expectEqual(Tally{ .new = 2, .all = 2 }, c.tally());
    try testing.expectEqualStrings("n3", c.current().?.id);
    // enter on a closed unread one focuses its pane and marks it read.
    e = try c.key(w.keys.testNamed(.enter));
    try testing.expectEqualStrings("p1", e.calls[0].focus);
    try testing.expectEqualStrings("n3", e.calls[1].read);
    // x on a closed unread one marks it read.
    e = try c.key(k('x', .{}));
    try testing.expectEqualStrings("n3", e.calls[0].read);
    // And the summary, case ignored.
    try c.setQuery("RESTORED");
    try testing.expectEqual(@as(usize, 2), c.rows.items.len);
    // enter on one about no pane says so.
    try testing.expect((try c.key(w.keys.testNamed(.enter))).say != null);
    try c.setQuery("");
    try testing.expectEqual(@as(usize, 7), c.rows.items.len);
    try testing.expect((try c.key(w.keys.testNamed(.escape))).quit);
}

test "a group header: the name in capitals, then the detail" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("BASH · ~/proj", try header(a, "bash", "~/proj"));
    try testing.expectEqualStrings("VENOMX", try header(a, "venomx", null));
    try testing.expectEqualStrings("VIM", try header(a, "vim", "vim"));
    try testing.expectEqualStrings("~/proj", try tilde(a, "/home/u/proj", "/home/u"));
    try testing.expectEqualStrings("~", try tilde(a, "/home/u", "/home/u"));
    try testing.expectEqualStrings("/home/uv", try tilde(a, "/home/uv", "/home/u"));
    try testing.expectEqualStrings("/srv", try tilde(a, "/srv", null));
}

test "a reload keeps the selected notification" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Centre = .{ .a = a, .filter = .{} };
    const first = [_]Note{
        .{ .id = "n2", .app = "b", .summary = "x", .posted_at_ms = 2 },
        .{ .id = "n1", .app = "a", .summary = "y", .posted_at_ms = 1 },
    };
    try c.load(&first);
    c.move(true);
    try testing.expectEqualStrings("n1", c.current().?.id);
    const second = [_]Note{
        .{ .id = "n3", .app = "c", .summary = "z", .posted_at_ms = 3 },
        first[0],
        first[1],
    };
    try c.load(&second);
    try testing.expectEqualStrings("n1", c.current().?.id);
    try c.load(&.{});
    try testing.expect(c.current() == null);
    try testing.expectEqual(@as(usize, 0), (try c.key(w.keys.testNamed(.enter))).calls.len);
    try testing.expectEqual(@as(usize, 0), (try c.key(w.keys.testKey('X', .{}))).calls.len);
}

test "the centre opens on the new notes: unread or still open" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Centre = .{ .a = a };
    try testing.expect(c.filter.new_only);
    const notes = [_]Note{
        .{ .id = "open-read", .app = "x", .summary = "a", .posted_at_ms = 4 },
        .{
            .id = "closed-unread",
            .app = "x",
            .summary = "b",
            .unread = true,
            .open = false,
            .posted_at_ms = 3,
        },
        .{ .id = "closed-read", .app = "x", .summary = "c", .open = false, .posted_at_ms = 2 },
        .{ .id = "open-unread", .app = "x", .summary = "d", .unread = true, .posted_at_ms = 1 },
    };
    try c.load(&notes);
    const want = [_][]const u8{ "open-read", "closed-unread", "open-unread" };
    try testing.expectEqual(want.len + 1, c.rows.items.len);
    for (c.rows.items[1..], want) |r, x| try testing.expectEqualStrings(x, c.notes[r.note].id);
    // tab shows all of them.
    _ = try c.key(w.keys.testNamed(.tab));
    try testing.expectEqual(@as(usize, 5), c.rows.items.len);
}

test "the tray section lists every tray item last, in the bar's order; enter clicks it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const reply =
        \\{"segments":[{"id":"app.b","text":"build ok","group":"tray","priority":40,"pane":"p3"},
        \\ {"id":"user.clock","text":"12:00"},
        \\ {"id":"app.a","text":"81%","icon":"B","group":"tray","priority":70}]}
    ;
    const parsed = try std.json.parseFromSliceLeaky(Value, a, reply, .{});
    const tray = try parseTray(a, parsed);
    try testing.expectEqual(@as(usize, 2), tray.len);
    try testing.expectEqualStrings("app.a", tray[0].id);
    try testing.expectEqualStrings("p3", tray[1].pane.?);
    var c: Centre = .{ .a = a };
    try c.load(&.{});
    try c.loadTray(tray);
    // No notes: the tray header, then its items, the first selected.
    try testing.expectEqual(@as(usize, 3), c.rows.items.len);
    try testing.expect(c.rows.items[0].group.tray);
    try testing.expectEqualStrings("app.a", c.currentItem().?.id);
    _ = try c.key(w.keys.testKey('j', .{}));
    const e = try c.key(w.keys.testNamed(.enter));
    try testing.expectEqualStrings("app.b", e.calls[0].click);
    try testing.expect(e.quit);
    // The filter applies to the tray too.
    try c.setQuery("build");
    try testing.expectEqual(@as(usize, 2), c.rows.items.len);
}
