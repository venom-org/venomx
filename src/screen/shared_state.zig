//! The screen's copy of the server's shared presentation state (status
//! segments, pane tags, attention, notifications). The status-line layout is
//! venom-term's `chrome.status`; content is shared, layout and truncation
//! are each screen's own.

const std = @import("std");
const StatusConfig = @import("../core/root.zig").status_layout.StatusConfig;
const Tags = @import("term_chrome").tags.Tags;
const AttentionConfig = @import("term_chrome").status.AttentionConfig;
const cfg_json = @import("cfg").json;
const Signal = @import("../core/root.zig").theme.Signal;
const Value = std.json.Value;
const json = @import("proto").json;
const eq = std.mem.eql;
const Side = @import("term_chrome").status.Side;
const Level = @import("term_chrome").status.Level;
const notify = @import("../core/root.zig").notification;
const keys = @import("../core/root.zig").keys;
/// Toasts kept at once.
pub const max_notes = 64;

pub const Segment = struct {
    id: []u8,
    text: []u8,
    side: Side,
    priority: u8,
    style: []u8,
    when: Tags,
    scope: []u8,
    /// Drawn inside that group; what a group draws for
    /// it; the binding target a click runs. Owned by `arena`.
    group: ?[]const u8 = null,
    icon: ?[]const u8 = null,
    click: ?Click = null,
    /// The pane that owns this tray item: a click asks the server
    /// (`status.click`).
    pane: ?[]const u8 = null,
    arena: ?*std.heap.ArenaAllocator = null,

    fn deinit(self: *Segment, a: std.mem.Allocator) void {
        a.free(self.id);
        a.free(self.text);
        a.free(self.style);
        a.free(self.scope);
        self.when.deinit(a);
        if (self.arena) |x| {
            x.deinit();
            a.destroy(x);
        }
    }
};

const Click = keys.Click;
const Builder = @import("term_chrome").status.Builder;

/// A toast: an open notification's summary and body.
pub const Note = struct {
    id: []u8,
    /// The summary, then the body on the lines below it.
    text: []u8,
    style: notify.Style,
    /// maxInt for a sticky one.
    expires: i64,
    /// Who sent it.
    app: []u8 = &.{},
    /// The pane `open` goes to (its subject, else its source); null when
    /// none.
    pane: ?[]u8 = null,
    /// Its declared actions, owned.
    actions: []notify.Action = &.{},
    /// Its urgency is critical: an error whatever its style.
    critical: bool = false,
    /// When this screen got it, for its age.
    posted: i64 = 0,

    fn deinit(self: *Note, a: std.mem.Allocator) void {
        a.free(self.id);
        a.free(self.text);
        a.free(self.app);
        if (self.pane) |x| a.free(x);
        freeActions(a, self.actions);
    }

    pub fn summary(self: *const Note) []const u8 {
        return self.text[0 .. std.mem.indexOfScalar(u8, self.text, '\n') orelse self.text.len];
    }

    pub fn body(self: *const Note) []const u8 {
        const at = std.mem.indexOfScalar(u8, self.text, '\n') orelse return "";
        return self.text[at + 1 ..];
    }
};

fn freeActions(a: std.mem.Allocator, actions: []notify.Action) void {
    for (actions) |x| {
        a.free(x.id);
        a.free(x.label);
    }
    a.free(actions);
}

/// The `actions` of a `notify.posted`, owned; entries that are not
/// `{id, label}` strings are skipped.
fn parseActions(a: std.mem.Allocator, v: Value) ![]notify.Action {
    const list = json.get(v, "actions") orelse return &.{};
    if (list != .array) return &.{};
    var out: std.ArrayList(notify.Action) = .empty;
    errdefer {
        for (out.items) |x| {
            a.free(x.id);
            a.free(x.label);
        }
        out.deinit(a);
    }
    for (list.array.items[0..@min(list.array.items.len, notify.max_actions)]) |item| {
        const id = json.str(item, "id") orelse continue;
        const label = json.str(item, "label") orelse continue;
        const id_copy = try a.dupe(u8, id);
        errdefer a.free(id_copy);
        const label_copy = try a.dupe(u8, label);
        errdefer a.free(label_copy);
        try out.append(a, .{ .id = id_copy, .label = label_copy });
    }
    return out.toOwnedSlice(a);
}

/// Ascending by summary priority, so the highest
/// record wins: blocked > error > done > working > idle.
pub const Program = enum { none, idle, working, done, failed, blocked };
pub const Command = enum { none, ok, failed };

pub const PaneInfo = struct {
    /// `order` grows with every stash of the server.
    pub const Stash = struct { workspace: []u8, order: i64 };

    id: []u8,
    session: []u8,
    tags: Tags = .{},
    level: Level = .none,
    reason: []u8 = &.{},
    /// The pane's OSC 7501 report (`blocked` is waiting,
    /// `working` is busy) and the exit of its last OSC 133 command, both
    /// from server events. Observations only; `none` is no report.
    program: Program = .none,
    command: Command = .none,
    /// How its process ended, `none` while it runs: for a pane this screen
    /// has no stream of. Killed by a signal is `failed`.
    ended: Command = .none,
    /// The basename of the pane's spawn `argv[0]`; null
    /// when the server has none (a restored pane). Untrusted display text.
    argv0: ?[]u8 = null,
    /// The server-sampled foreground process name, and
    /// whether the OSC 2 title was set since the foreground last changed.
    process: ?[]u8 = null,
    title_current: bool = false,
    /// The OSC 2 title as the server has it, null when empty: for a pane
    /// this screen has no stream of. Untrusted display text.
    title: ?[]u8 = null,
    /// The active command's shell-reported `cmdline`.
    cmdline: ?[]u8 = null,
    /// Stashed or a popup: no workspace of its session shows it to a
    /// screen switching there, so cross-session `focus-attention` skips it.
    hidden: bool = false,
    /// Set while the pane is stashed (minimized).
    stash: ?Stash = null,
    /// The keys its app named with `keys.hint`, owned by `hints_arena`.
    hints: []const keys.AppHint = &.{},
    hints_arena: ?*std.heap.ArenaAllocator = null,
    /// Its app waits for the next key (`keys.hint` `capture`): set by each
    /// request, cleared once this screen hands a key over or `esc` cancels.
    capture: bool = false,

    fn deinit(self: *PaneInfo, a: std.mem.Allocator) void {
        self.dropHints(a);
        if (self.stash) |x| a.free(x.workspace);
        a.free(self.id);
        if (self.argv0) |x| a.free(x);
        if (self.process) |x| a.free(x);
        if (self.title) |x| a.free(x);
        if (self.cmdline) |x| a.free(x);
        a.free(self.session);
        a.free(self.reason);
        self.tags.deinit(a);
    }

    fn dropHints(self: *PaneInfo, a: std.mem.Allocator) void {
        if (self.hints_arena) |x| {
            x.deinit();
            a.destroy(x);
        }
        self.hints_arena = null;
        self.hints = &.{};
    }
};

/// A session as the sessions segment shows it: its name and attention roll-up,
/// and the signal tag its chrome is drawn in.
pub const SessionInfo = struct {
    id: []u8,
    name: []u8,
    signal: Signal = .{},
    urgent: u32 = 0,
    warn: u32 = 0,
    info: u32 = 0,

    fn deinit(self: *SessionInfo, a: std.mem.Allocator) void {
        a.free(self.id);
        a.free(self.name);
    }

    /// The highest level with a nonzero count.
    pub fn level(self: SessionInfo) Level {
        return if (self.urgent > 0)
            .urgent
        else if (self.warn > 0)
            .warn
        else if (self.info > 0)
            .info
        else
            .none;
    }

    pub fn total(self: SessionInfo) u32 {
        return self.urgent + self.warn + self.info;
    }
};

pub const State = struct {
    a: std.mem.Allocator,
    segments: std.ArrayList(Segment) = .empty,
    /// Every session this screen may read, from `session` snapshot
    /// entities and `session.*` events.
    sessions: std.ArrayList(SessionInfo) = .empty,
    notes: std.ArrayList(Note) = .empty,
    panes: std.ArrayList(PaneInfo) = .empty,
    /// `status` and `attention` config, from `config.get`; defaults until then.
    arena: ?std.heap.ArenaAllocator = null,
    status: StatusConfig = .{},
    attention_arena: ?std.heap.ArenaAllocator = null,
    attention: AttentionConfig = .{},

    pub fn deinit(self: *State) void {
        self.reset();
        self.segments.deinit(self.a);
        self.sessions.deinit(self.a);
        self.notes.deinit(self.a);
        self.panes.deinit(self.a);
        if (self.arena) |*x| x.deinit();
        if (self.attention_arena) |*x| x.deinit();
    }

    /// A new snapshot replaces all shared content.
    pub fn reset(self: *State) void {
        for (self.segments.items) |*s| s.deinit(self.a);
        self.segments.clearRetainingCapacity();
        for (self.sessions.items) |*x| x.deinit(self.a);
        self.sessions.clearRetainingCapacity();
        for (self.notes.items) |*n| n.deinit(self.a);
        self.notes.clearRetainingCapacity();
        for (self.panes.items) |*p| p.deinit(self.a);
        self.panes.clearRetainingCapacity();
    }

    pub fn pane(self: *const State, id: []const u8) ?*PaneInfo {
        for (self.panes.items) |*p| if (eq(u8, p.id, id)) return p;
        return null;
    }

    fn paneOrNew(self: *State, id: []const u8, session: ?[]const u8) !*PaneInfo {
        if (self.pane(id)) |p| {
            if (session) |s| if (!eq(u8, p.session, s)) {
                const owned = try self.a.dupe(u8, s);
                self.a.free(p.session);
                p.session = owned;
            };
            return p;
        }
        try self.panes.ensureUnusedCapacity(self.a, 1);
        const owned_id = try self.a.dupe(u8, id);
        errdefer self.a.free(owned_id);
        self.panes.appendAssumeCapacity(
            .{ .id = owned_id, .session = try self.a.dupe(u8, session orelse "") },
        );
        return &self.panes.items[self.panes.items.len - 1];
    }

    pub fn sessionInfo(self: *State, id: []const u8) ?*SessionInfo {
        for (self.sessions.items) |*x| if (eq(u8, x.id, id)) return x;
        return null;
    }

    fn setCounts(x: *SessionInfo, v: Value) !void {
        const counts = [_]*u32{ &x.urgent, &x.warn, &x.info };
        for ([_][]const u8{ "urgent", "warn", "info" }, counts) |key, slot| {
            const n = json.int(v, key) orelse 0;
            if (n < 0 or n > std.math.maxInt(u32)) return error.BadEvent;
            slot.* = @intCast(n);
        }
    }

    /// A `session` snapshot entity (attention under `attention`) or
    /// `session.created` (none yet).
    pub fn sessionEntity(self: *State, v: Value) !void {
        const id = json.str(v, "session") orelse return error.BadEvent;
        var next: SessionInfo = .{ .id = &.{}, .name = &.{} };
        if (json.get(v, "attention")) |at| try setCounts(&next, at);
        if (json.get(v, "tags")) |tags| next.signal = try signalOf(tags);
        const name = try self.a.dupe(u8, json.str(v, "name") orelse "");
        errdefer self.a.free(name);
        if (self.sessionInfo(id)) |x| {
            self.a.free(x.name);
            next.id = x.id;
            next.name = name;
            x.* = next;
            return;
        }
        try self.sessions.ensureUnusedCapacity(self.a, 1);
        next.id = try self.a.dupe(u8, id);
        next.name = name;
        self.sessions.appendAssumeCapacity(next);
    }

    /// `session.renamed`. Unknown sessions are ignored.
    pub fn sessionRenamed(self: *State, data: Value) !void {
        const session = json.str(data, "session") orelse return error.BadEvent;
        const x = self.sessionInfo(session) orelse return;
        const name = try self.a.dupe(u8, json.str(data, "name") orelse return error.BadEvent);
        self.a.free(x.name);
        x.name = name;
    }

    /// `session.tags_changed`. Unknown sessions are ignored.
    pub fn sessionTags(self: *State, data: Value) !void {
        const session = json.str(data, "session") orelse return error.BadEvent;
        const x = self.sessionInfo(session) orelse return;
        x.signal = try signalOf(json.get(data, "tags") orelse return error.BadEvent);
    }

    /// The session's `signal` tag. Untagged is the default signal.
    pub fn signalOf(tags: Value) !Signal {
        if (tags != .array) return error.BadEvent;
        for (tags.array.items) |item| {
            const k = json.str(item, "key") orelse return error.BadEvent;
            if (!eq(u8, k, "signal")) continue;
            return Signal.parse(json.str(item, "value") orelse return error.BadEvent);
        }
        return .{};
    }

    /// The signal tag of session `id`; the default when it is unknown.
    pub fn sessionSignal(self: *State, id: []const u8) Signal {
        return if (self.sessionInfo(id)) |x| x.signal else .{};
    }

    /// `session.attention_changed`. Unknown sessions are ignored.
    pub fn sessionAttention(self: *State, data: Value) !void {
        const session = json.str(data, "session") orelse return error.BadEvent;
        const x = self.sessionInfo(session) orelse return;
        var next = x.*;
        try setCounts(&next, data);
        x.* = next;
    }

    pub fn removeSession(self: *State, id: []const u8) void {
        for (self.sessions.items, 0..) |*x, i| if (eq(u8, x.id, id)) {
            x.deinit(self.a);
            _ = self.sessions.orderedRemove(i);
            return;
        };
    }

    pub fn removePane(self: *State, id: []const u8) void {
        for (self.panes.items, 0..) |*p, i| if (eq(u8, p.id, id)) {
            p.deinit(self.a);
            _ = self.panes.orderedRemove(i);
            return;
        };
    }

    fn readTags(self: *State, v: Value) !Tags {
        var tags: Tags = .{};
        errdefer tags.deinit(self.a);
        if (v != .array) return error.BadEvent;
        for (v.array.items) |item| {
            const k = json.str(item, "key") orelse return error.BadEvent;
            const val = json.str(item, "value") orelse return error.BadEvent;
            try tags.put(self.a, k, val);
        }
        return tags;
    }

    fn setTags(self: *State, p: *PaneInfo, v: Value) !void {
        var tags = try self.readTags(v);
        std.mem.swap(Tags, &p.tags, &tags);
        tags.deinit(self.a);
    }

    fn setArgv0(self: *State, p: *PaneInfo, v: Value) !void {
        try setOwned(self.a, &p.argv0, json.str(v, "argv0") orelse return);
    }

    /// Replace `slot` with a copy of `v`'s string `key`, or null when absent.
    fn setOptional(self: *State, slot: *?[]u8, v: Value, key: []const u8) !void {
        try setOwned(self.a, slot, json.str(v, key));
    }

    fn setAttention(self: *State, p: *PaneInfo, level: []const u8, reason: []const u8) !void {
        const l = std.meta.stringToEnum(Level, level) orelse return error.BadEvent;
        const owned = try self.a.dupe(u8, reason);
        self.a.free(p.reason);
        p.reason = owned;
        p.level = l;
    }

    /// Whether a pane entity or `pane.created` / `pane.placed` data puts
    /// the pane where switching to its session would not show it.
    fn hiddenIn(v: Value) bool {
        if (json.get(v, "stashed")) |x| if (x == .bool and x.bool) return true;
        const layer = json.str(v, "layer") orelse return false;
        return eq(u8, layer, "popup") or eq(u8, layer, "stash");
    }

    /// `pane.placed`, `pane.stashed` or `pane.shown`. Unknown panes are ignored.
    pub fn layerChanged(self: *State, kind: []const u8, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        const p = self.pane(id) orelse return;
        const stashed = eq(u8, kind, "pane.stashed");
        p.hidden = if (stashed)
            true
        else if (eq(u8, kind, "pane.shown"))
            false
        else
            hiddenIn(data);
        try self.setStash(p, stashed, data);
    }

    /// Keeps where and when `p` was stashed, from `v`; `stashed` false
    /// forgets it.
    fn setStash(self: *State, p: *PaneInfo, stashed: bool, v: Value) !void {
        const next: ?PaneInfo.Stash = if (stashed) .{
            .workspace = try self.a.dupe(u8, json.str(v, "workspace") orelse ""),
            .order = json.int(v, "stash_order") orelse 0,
        } else null;
        if (p.stash) |old| self.a.free(old.workspace);
        p.stash = next;
    }

    /// The stashed panes of `workspace`, the first stashed first.
    pub fn stashedIn(
        self: *const State,
        a: std.mem.Allocator,
        workspace: []const u8,
    ) ![]const *const PaneInfo {
        var out: std.ArrayList(*const PaneInfo) = .empty;
        errdefer out.deinit(a);
        for (self.panes.items) |*p| if (p.stash) |x| if (eq(u8, x.workspace, workspace))
            try out.append(a, p);
        std.mem.sort(*const PaneInfo, out.items, {}, struct {
            fn before(_: void, x: *const PaneInfo, y: *const PaneInfo) bool {
                return x.stash.?.order < y.stash.?.order;
            }
        }.before);
        return out.toOwnedSlice(a);
    }

    /// The pane of `workspace` stashed last.
    pub fn lastStashed(self: *const State, workspace: []const u8) ?[]const u8 {
        var last: ?*const PaneInfo = null;
        for (self.panes.items) |*p| {
            const x = p.stash orelse continue;
            if (!eq(u8, x.workspace, workspace)) continue;
            if (last) |l| if (l.stash.?.order >= x.order) continue;
            last = p;
        }
        return if (last) |p| p.id else null;
    }

    /// A `pane` snapshot entity's content.
    pub fn paneEntity(self: *State, v: Value) !void {
        const id = json.str(v, "pane") orelse return error.BadEvent;
        var tags: ?Tags = if (json.get(v, "tags")) |t| try self.readTags(t) else null;
        defer if (tags) |*t| t.deinit(self.a);
        const level: []const u8 = if (json.get(v, "attention")) |at|
            json.str(at, "level") orelse return error.BadEvent
        else
            "none";
        if (std.meta.stringToEnum(Level, level) == null) return error.BadEvent;
        const reason: []const u8 = if (json.get(v, "attention")) |at|
            json.str(at, "reason") orelse ""
        else
            "";
        const current = if (json.get(v, "title_current")) |b|
            (if (b == .bool) b.bool else return error.BadEvent)
        else
            false;
        const p = try self.paneOrNew(id, json.str(v, "session"));
        try self.setArgv0(p, v);
        try self.setOptional(&p.process, v, "process");
        try self.setOptional(&p.title, v, "title");
        p.title_current = current;
        if (tags) |*t| std.mem.swap(Tags, &p.tags, t);
        p.hidden = hiddenIn(v);
        try self.setStash(p, json.flag(v, "stashed"), v);
        p.ended = .none;
        if (json.flag(v, "exited")) try self.paneExited(v);
        try self.setAttention(p, level, reason);
    }

    /// `program.status_changed`'s `records`, or a `program_status` snapshot
    /// entity: the pane's summary is its highest-priority record state. A
    /// malformed report changes nothing, and a report for an unknown pane
    /// (a late event for a closed one) is ignored: it creates no pane.
    pub fn programChanged(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        const records = json.get(data, "records") orelse return error.BadEvent;
        if (records != .array) return error.BadEvent;
        var next: Program = .none;
        for (records.array.items) |r| {
            const state = json.str(r, "state") orelse return error.BadEvent;
            const one: Program = if (eq(u8, state, "blocked"))
                .blocked
            else if (eq(u8, state, "error"))
                .failed
            else if (eq(u8, state, "done"))
                .done
            else if (eq(u8, state, "working"))
                .working
            else if (eq(u8, state, "idle"))
                .idle
            else
                return error.BadEvent;
            if (@backingInt(one) > @backingInt(next)) next = one;
        }
        (self.pane(id) orelse return).program = next;
    }

    /// `command.started` clears the last exit and makes the title stale; its
    /// `cmdline` is the active command's. Unknown panes are ignored.
    pub fn commandStarted(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        const p = self.pane(id) orelse return;
        try self.setOptional(&p.cmdline, data, "cmdline");
        p.command = .none;
        p.title_current = false;
    }

    /// A `command` snapshot entity: the active command's `cmdline`.
    pub fn commandEntity(self: *State, v: Value) !void {
        const id = json.str(v, "pane") orelse return error.BadEvent;
        try self.setOptional(&(self.pane(id) orelse return).cmdline, v, "cmdline");
    }

    /// `pane.process_changed`: the new name, absent when
    /// unknown; the title is stale. Unknown panes are ignored.
    pub fn processChanged(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        const p = self.pane(id) orelse return;
        try self.setOptional(&p.process, data, "process");
        p.title_current = false;
    }

    /// `pane.title_changed`: a nonempty title is current. Unknown panes are ignored.
    pub fn titleChanged(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        const title = json.str(data, "title") orelse return error.BadEvent;
        const p = self.pane(id) orelse return;
        try setOwned(self.a, &p.title, if (title.len > 0) title else null);
        p.title_current = title.len > 0;
    }

    /// `pane.exited`, and a pane entity that says `exited`.
    pub fn paneExited(self: *State, data: Value) !void {
        const p = self.pane(json.str(data, "pane") orelse return error.BadEvent) orelse return;
        p.ended = if (json.int(data, "exit_code") orelse -1 == 0) .ok else .failed;
    }

    /// `command.finished` sets it from `exit_code`; absent means unknown, and
    /// a present value must be an integer in 0..255. Unknown panes are ignored.
    pub fn commandFinished(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        const next: Command = if (json.get(data, "exit_code")) |v| blk: {
            if (v != .integer or v.integer < 0 or v.integer > 255) return error.BadEvent;
            break :blk if (v.integer == 0) .ok else .failed;
        } else .none;
        const p = self.pane(id) orelse return;
        p.command = next;
        if (p.cmdline) |x| self.a.free(x);
        p.cmdline = null;
        p.title_current = false;
    }

    /// A rejected event creates no pane: each handler below validates its
    /// whole payload before `paneOrNew`.
    pub fn tagsChanged(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        var tags = try self.readTags(json.get(data, "tags") orelse return error.BadEvent);
        defer tags.deinit(self.a);
        const p = try self.paneOrNew(id, null);
        std.mem.swap(Tags, &p.tags, &tags);
    }

    pub fn attentionChanged(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        const level = json.str(data, "level") orelse return error.BadEvent;
        if (std.meta.stringToEnum(Level, level) == null) return error.BadEvent;
        const reason = json.str(data, "reason") orelse "";
        try self.setAttention(try self.paneOrNew(id, null), level, reason);
    }

    pub fn paneCreated(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        var tags: ?Tags = if (json.get(data, "tags")) |t| try self.readTags(t) else null;
        defer if (tags) |*t| t.deinit(self.a);
        const p = try self.paneOrNew(id, json.str(data, "session"));
        try self.setArgv0(p, data);
        if (tags) |*t| std.mem.swap(Tags, &p.tags, t);
        p.hidden = hiddenIn(data);
        try self.setStash(p, json.flag(data, "stashed"), data);
        p.ended = .none;
    }

    /// `keys.hints_changed`, or a `key_hints` snapshot entity: the keys the
    /// pane's app named. Unknown panes are ignored.
    pub fn hintsChanged(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        const p = self.pane(id) orelse return;
        const arena = try self.a.create(std.heap.ArenaAllocator);
        arena.* = .init(self.a);
        errdefer {
            arena.deinit();
            self.a.destroy(arena);
        }
        // Key text comes written as the key line writes it: no variables.
        const hints = (try keys.hintsFromJson(
            arena.allocator(),
            json.get(data, "hints") orelse return error.BadEvent,
            .{},
        )) orelse return error.BadEvent;
        const owned = try arena.allocator().alloc(keys.AppHint, hints.len);
        for (hints, owned) |h, *dst| dst.* = .{
            .key = h.key,
            .label = try arena.allocator().dupe(u8, h.label),
            .short = if (h.short) |x| try arena.allocator().dupe(u8, x) else null,
        };
        p.dropHints(self.a);
        p.hints = owned;
        p.hints_arena = arena;
        p.capture = if (json.get(data, "capture")) |c| c == .bool and c.bool else false;
    }

    /// `pane.moved`: a known pane may now count in another session.
    pub fn paneMoved(self: *State, data: Value) !void {
        const id = json.str(data, "pane") orelse return error.BadEvent;
        if (self.pane(id) == null) return;
        _ = try self.paneOrNew(id, json.str(data, "session") orelse return error.BadEvent);
    }

    /// `status.changed`'s `segment`, or a `status` snapshot entity.
    pub fn upsertSegment(self: *State, v: Value) !void {
        const id = json.str(v, "id") orelse return error.BadEvent;
        var s: Segment = .{
            .id = try self.a.dupe(u8, id),
            .text = &.{},
            .side = std.meta.stringToEnum(
                Side,
                json.str(v, "side") orelse "right",
            ) orelse return error.BadEvent,
            .priority = @intCast(std.math.clamp(json.int(v, "priority") orelse 50, 0, 100)),
            .style = &.{},
            .when = .{},
            .scope = &.{},
        };

        errdefer s.deinit(self.a);
        s.text = try self.a.dupe(u8, json.str(v, "text") orelse return error.BadEvent);
        s.style = try self.a.dupe(u8, json.str(v, "style") orelse "");
        s.scope = try self.a.dupe(u8, json.str(v, "scope") orelse "server");
        if (json.get(v, "when")) |w| s.when = try self.readTags(w);
        if (json.str(v, "group") != null or
            json.str(v, "icon") != null or
            json.get(v, "click") != null or
            json.str(v, "pane") != null)
        {
            const arena = try self.a.create(std.heap.ArenaAllocator);
            arena.* = .init(self.a);
            s.arena = arena;
            const x = arena.allocator();
            if (json.str(v, "group")) |g| s.group = try x.dupe(u8, g);
            if (json.str(v, "icon")) |i| s.icon = try x.dupe(u8, i);
            if (json.str(v, "pane")) |i| s.pane = try x.dupe(u8, i);
            if (json.get(v, "click")) |c| if (c == .object) {
                var click: Click = .{};
                if (json.str(c, "do")) |l| click.do = try x.dupe(u8, l);
                if (json.str(c, "args")) |l| click.args = try x.dupe(u8, l);
                if (json.str(c, "label")) |l| click.label = try x.dupe(u8, l);
                if (json.get(c, "exec")) |e| if (e == .array) {
                    const argv = try x.alloc([]const u8, e.array.items.len);
                    for (e.array.items, argv) |item, *dst| dst.* = try x.dupe(
                        u8,
                        if (item == .string) item.string else "",
                    );
                    click.exec = argv;
                };
                s.click = click;
            };
        }

        for (self.segments.items) |*old| if (eq(u8, old.id, id)) {
            old.deinit(self.a);
            old.* = s;
            return;
        };

        try self.segments.append(self.a, s);
    }

    pub fn dropSegment(self: *State, id: []const u8) void {
        for (self.segments.items, 0..) |*s, i| if (eq(u8, s.id, id)) {
            s.deinit(self.a);
            _ = self.segments.orderedRemove(i);
            return;
        };
    }

    /// `notify.posted`: a toast, when the server says `toast` and names
    /// this screen (`screen`) as the one that shows it, or names none.
    pub fn posted(self: *State, v: Value, now: i64, screen: ?[]const u8) !void {
        const id = json.str(v, "id") orelse return error.BadEvent;
        self.dismiss(id);
        const summary = json.str(v, "summary") orelse return error.BadEvent;
        if (!json.flag(v, "toast")) return;
        if (json.str(v, "toast_screen")) |one| if (screen == null or
            !std.mem.eql(u8, one, screen.?)) return;
        const owned_id = try self.a.dupe(u8, id);
        errdefer self.a.free(owned_id);
        const counted = try @import("../ui/root.zig").notify_history.withCount(
            self.a,
            summary,
            json.int(v, "count") orelse 1,
        );

        defer self.a.free(counted);
        const owned_text = if (json.str(v, "body")) |body|
            try std.fmt.allocPrint(self.a, "{s}\n{s}", .{ counted, body })
        else
            try self.a.dupe(u8, counted);

        errdefer self.a.free(owned_text);
        const style = std.meta.stringToEnum(
            notify.Style,
            json.str(v, "style") orelse "accent",
        ) orelse .accent;

        const ttl = json.int(v, "ttl_ms") orelse 8000;
        const app = try self.a.dupe(u8, json.str(v, "app") orelse "");
        errdefer self.a.free(app);
        const about = json.str(v, "subject") orelse json.str(json.get(v, "source"), "pane");
        const about_pane: ?[]u8 = if (about) |x| try self.a.dupe(u8, x) else null;
        errdefer if (about_pane) |x| self.a.free(x);
        const actions = try parseActions(self.a, v);
        errdefer freeActions(self.a, actions);
        try self.notes.append(
            self.a,
            .{
                .id = owned_id,
                .text = owned_text,
                .style = style,
                .expires = if (ttl == 0) std.math.maxInt(i64) else now + ttl,
                .app = app,
                .pane = about_pane,
                .actions = actions,
                .critical = std.mem.eql(u8, json.str(v, "urgency") orelse "", "critical"),
                .posted = now,
            },
        );

        self.bound();
    }

    fn bound(self: *State) void {
        if (self.notes.items.len > max_notes) {
            var old = self.notes.orderedRemove(0);
            old.deinit(self.a);
        }
    }

    pub fn dismiss(self: *State, id: []const u8) void {
        for (self.notes.items, 0..) |*n, i| if (eq(u8, n.id, id)) {
            n.deinit(self.a);
            _ = self.notes.orderedRemove(i);
            return;
        };
    }

    /// The newest unexpired notification.
    pub fn newest(self: *State, now: i64) ?*const Note {
        var i: usize = 0;
        while (i < self.notes.items.len) {
            if (self.notes.items[i].expires <= now) {
                var n = self.notes.orderedRemove(i);
                n.deinit(self.a);
            } else i += 1;
        }
        return if (self.notes.items.len > 0) &self.notes.items[self.notes.items.len - 1] else null;
    }

    /// Pushes every toast's expiry `ms` later (not the sticky ones): they
    /// wait while something hides them.
    pub fn holdToasts(self: *State, ms: i64) void {
        if (ms <= 0) return;
        for (self.notes.items) |*n| if (n.expires != std.math.maxInt(i64)) {
            n.expires +|= ms;
        };
    }

    /// The unexpired notifications shown as toasts, newest first, at most
    /// `out.len`. Expired ones are dropped (they stay in the server's history).
    pub fn toasts(self: *State, now: i64, out: []*const Note) []*const Note {
        _ = self.newest(now);
        var n: usize = 0;
        var i = self.notes.items.len;
        while (i > 0 and n < out.len) {
            i -= 1;
            out[n] = &self.notes.items[i];
            n += 1;
        }
        return out[0..n];
    }

    /// The result content of `config.get` for `status` or `attention`.
    pub fn applyConfig(self: *State, key: []const u8, content: []const u8) !void {
        var arena = std.heap.ArenaAllocator.init(self.a);
        errdefer arena.deinit();
        if (eq(u8, key, "status")) {
            const parsed = cfg_json.parseValue(
                StatusConfig,
                arena.allocator(),
                content,
                null,
            ) catch |err| return if (err == error.OutOfMemory)
                err
            else
                error.BadConfig;
            if (self.arena) |*old| old.deinit();
            self.arena = arena;
            self.status = parsed;
        } else {
            const parsed = cfg_json.parseValue(
                AttentionConfig,
                arena.allocator(),
                content,
                null,
            ) catch |err| return if (err == error.OutOfMemory)
                err
            else
                error.BadConfig;
            if (self.attention_arena) |*old| old.deinit();
            self.attention_arena = arena;
            self.attention = parsed;
        }
    }

    /// A status item builder with this screen's `status` config and its
    /// `toggle-segment` flips.
    pub fn builder(self: *const State, a: std.mem.Allocator, toggled: []const []const u8) Builder {
        return .{ .a = a, .config = self.status.shared(), .toggled = toggled };
    }

    pub fn segment(self: *const State, id: []const u8) ?*const Segment {
        for (self.segments.items) |*s| if (eq(u8, s.id, id)) return s;
        return null;
    }
};

/// Replaces the string `slot` owns with a copy of `value`; null clears it.
/// On failure `slot` keeps its string.
pub fn setOwned(a: std.mem.Allocator, slot: *?[]u8, value: ?[]const u8) !void {
    const next: ?[]u8 = if (value) |x| try a.dupe(u8, x) else null;
    if (slot.*) |old| a.free(old);
    slot.* = next;
}

fn argv0Run(a: std.mem.Allocator, created_first: bool) !void {
    var st: State = .{ .a = a };
    defer st.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const entity = try std.json.parseFromSliceLeaky(
        Value,
        arena.allocator(),
        "{\"pane\":\"p0\",\"session\":\"s0\",\"argv0\":\"nvim\",\"tags\":[{\"key\":\"group\"," ++
            "\"value\":\"g\"}]}",
        .{},
    );
    if (created_first) try st.paneCreated(entity) else try st.paneEntity(entity);
    // A second report replaces, never leaks, the first argv0.
    try st.paneCreated(entity);
    try std.testing.expectEqualStrings("nvim", st.pane("p0").?.argv0.?);
}

test "argv0 from paneEntity and paneCreated survives allocation failure without leaks" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, argv0Run, .{true});
    try std.testing.checkAllAllocationFailures(std.testing.allocator, argv0Run, .{false});
}

test "stashed and popup panes are hidden until shown or tiled" {
    var st: State = .{ .a = std.testing.allocator };
    defer st.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const parse = struct {
        fn f(a: std.mem.Allocator, s: []const u8) !Value {
            return std.json.parseFromSliceLeaky(Value, a, s, .{});
        }
    }.f;
    const aa = arena.allocator();
    try st.paneEntity(
        try parse(aa, "{\"pane\":\"p0\",\"session\":\"s1\",\"layer\":\"tile\",\"stashed\":true}"),
    );
    try st.paneCreated(try parse(aa, "{\"pane\":\"p1\",\"session\":\"s1\",\"layer\":\"popup\"}"));
    try std.testing.expect(st.pane("p0").?.hidden);
    try std.testing.expect(st.pane("p1").?.hidden);
    try st.layerChanged("pane.shown", try parse(aa, "{\"pane\":\"p0\"}"));
    try st.layerChanged("pane.placed", try parse(aa, "{\"pane\":\"p1\",\"layer\":\"tile\"}"));
    try std.testing.expect(!st.pane("p0").?.hidden);
    try std.testing.expect(!st.pane("p1").?.hidden);
    try st.layerChanged("pane.stashed", try parse(aa, "{\"pane\":\"p0\"}"));
    try std.testing.expect(st.pane("p0").?.hidden);
}

test "a session's signal comes from its signal tag; untagged is the default" {
    var st: State = .{ .a = std.testing.allocator };
    defer st.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const aa = arena.allocator();
    const parse = struct {
        fn f(a: std.mem.Allocator, s: []const u8) !Value {
            return std.json.parseFromSliceLeaky(Value, a, s, .{});
        }
    }.f;

    try st.sessionEntity(try parse(aa, "{\"session\":\"s0\",\"name\":\"a\"}"));
    try st.sessionEntity(
        try parse(
            aa,
            "{\"session\":\"s1\",\"name\":\"b\",\"tags\":[{\"key\":\"signal\",\"value\":\"red\"}]}",
        ),
    );

    try std.testing.expect(st.sessionSignal("s0").is(""));
    try std.testing.expect(st.sessionSignal("s1").is("red"));
    try std.testing.expect(st.sessionSignal("nope").is(""));
    try st.sessionTags(
        try parse(
            aa,
            "{\"session\":\"s0\",\"tags\":[{\"key\":\"other\",\"value\":\"x\"}," ++
                "{\"key\":\"signal\",\"value\":\"#00ff00\"}]}",
        ),
    );

    try std.testing.expect(st.sessionSignal("s0").is("#00ff00"));
    try st.sessionTags(
        try parse(
            aa,
            "{\"session\":\"s1\",\"tags\":[{\"key\":\"signal\"," ++
                "\"value\":\"a-name-far-too-wide-for-a-colour\"}]}",
        ),
    );

    try std.testing.expect(st.sessionSignal("s1").is(""));
    try st.sessionTags(try parse(aa, "{\"session\":\"s0\",\"tags\":[]}"));
    try std.testing.expect(st.sessionSignal("s0").is(""));
}

test "held toasts wait: their expiry moves on, a sticky one stays sticky" {
    var st: State = .{ .a = std.testing.allocator };
    defer st.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const aa = arena.allocator();
    try st.posted(
        try std.json.parseFromSliceLeaky(
            Value,
            aa,
            "{\"id\":\"n0\",\"toast\":true,\"summary\":\"x\",\"urgency\":\"critical\"," ++
                "\"ttl_ms\":1000}",
            .{},
        ),
        0,
        null,
    );

    try st.posted(
        try std.json.parseFromSliceLeaky(
            Value,
            aa,
            "{\"id\":\"s\",\"toast\":true,\"summary\":\"y\",\"ttl_ms\":0}",
            .{},
        ),
        0,
        null,
    );

    st.holdToasts(4000);
    var buf: [3]*const Note = undefined;
    const both = st.toasts(4999, &buf);
    try std.testing.expectEqual(@as(usize, 2), both.len);
    try std.testing.expect(both[1].critical and !both[0].critical);
    try std.testing.expectEqual(@as(usize, 1), st.toasts(5000, &buf).len);
}

test "toasts show for their ttl, newest first, then expire" {
    var st: State = .{ .a = std.testing.allocator };
    defer st.deinit();
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const aa = arena.allocator();
    try st.posted(
        try std.json.parseFromSliceLeaky(
            Value,
            aa,
            "{\"id\":\"n0\",\"toast\":true,\"summary\":\"old\",\"ttl_ms\":1000}",
            .{},
        ),
        0,
        null,
    );

    try st.posted(
        try std.json.parseFromSliceLeaky(
            Value,
            aa,
            "{\"id\":\"n1\",\"toast\":true,\"summary\":\"new\",\"style\":\"warn\",\"ttl_ms\":5000}",
            .{},
        ),
        500,
        null,
    );

    var buf: [3]*const Note = undefined;
    const both = st.toasts(999, &buf);
    try std.testing.expectEqual(@as(usize, 2), both.len);
    try std.testing.expectEqualStrings("new", both[0].text);
    try std.testing.expectEqualStrings("old", both[1].text);
    // `n0` lives 1000 ms from 0; `n1` 5000 ms from 500.
    const one = st.toasts(1000, &buf);
    try std.testing.expectEqual(@as(usize, 1), one.len);
    try std.testing.expectEqual(notify.Style.warn, one[0].style);
    try std.testing.expectEqual(@as(usize, 0), st.toasts(5500, &buf).len);
    // A dismissed toast goes at once; at most `out.len` are shown.
    for (0..5) |i| {
        const v = try std.fmt.allocPrint(
            aa,
            "{{\"id\":\"l{d}\",\"toast\":true,\"summary\":\"x\",\"ttl_ms\":100}}",
            .{i},
        );
        try st.posted(try std.json.parseFromSliceLeaky(Value, aa, v, .{}), 6000, null);
    }

    st.dismiss("l4");
    const shown = st.toasts(6000, &buf);
    try std.testing.expectEqual(@as(usize, 3), shown.len);
    try std.testing.expectEqualStrings("l3", shown[0].id);
    // Without toast (low urgency) none shows; a TTL of 0 stays until it is closed.
    for (0..5) |i| st.dismiss(try std.fmt.allocPrint(aa, "l{d}", .{i}));
    try st.posted(
        try std.json.parseFromSliceLeaky(
            Value,
            aa,
            "{\"id\":\"q\",\"summary\":\"quiet\",\"urgency\":\"low\"}",
            .{},
        ),
        7000,
        null,
    );

    try st.posted(
        try std.json.parseFromSliceLeaky(
            Value,
            aa,
            "{\"id\":\"s\",\"toast\":true,\"summary\":\"sticky\",\"body\":\"more\",\"ttl_ms\":0}",
            .{},
        ),
        7000,
        null,
    );

    // One toasting on another screen shows only there.
    try st.posted(
        try std.json.parseFromSliceLeaky(
            Value,
            aa,
            "{\"id\":\"o\",\"toast\":true,\"toast_screen\":\"c2\",\"summary\":\"there\"," ++
                "\"ttl_ms\":0}",
            .{},
        ),
        7000,
        "c1",
    );

    const left = st.toasts(1_000_000_000, &buf);
    try std.testing.expectEqual(@as(usize, 1), left.len);
    try std.testing.expectEqualStrings("sticky\nmore", left[0].text);
}
