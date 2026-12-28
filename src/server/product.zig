//! Reactor-owned resources (sessions, workspaces, panes). Removed metadata remains as tombstones so
//! containment and ownership stay resolvable during retained event replay.

const std = @import("std");
const sys = @import("sys");
const omitNull = @import("proto").json.omitNull;
const server_name = @import("../core/root.zig").server_name;
const proto = @import("proto");
const monotonicMs = @import("../core/root.zig").clock.monotonicMs;
const g = proto.grants;
const json = proto.json;
const fail = @import("../core/root.zig").error_text.fail;
const streams = @import("../stream/root.zig").server;
const stream = @import("../stream/root.zig").stream;
const layout = @import("../core/root.zig").layout;
const Pty = @import("../stream/root.zig").pty.Pty;
const Node = layout.Node;
const Observation = @import("observation.zig").Observation;
const supervisor = @import("supervisor");
const principal_events = @import("principal_events.zig");
const seam = @import("seam.zig");
const spawn_env = @import("spawn_env.zig");
const selfExe = @import("lifecycle.zig").selfExe;
const spawn_check = @import("../core/root.zig").spawn_check;
const foreground = @import("foreground.zig");
const cwd_report = @import("../core/root.zig").cwd_report;
const runs_mod = @import("run.zig");
const attention = @import("attention.zig");
const notify = @import("../notify/root.zig").notify;
const segments = @import("../status/root.zig").segments;
const status_rules = @import("../status/root.zig").rules;
const status_exec = @import("../status/root.zig").exec;
const notify_on = @import("../notify/root.zig").on;
const notify_exec = @import("../notify/root.zig").exec;
const Tag = @import("tags.zig").Tag;
const Tags = @import("tags.zig").Tags;
const creationTags = @import("tags.zig").creationTags;
const max_tags = @import("tags.zig").max_tags;
const paneTag = @import("tags.zig").paneTag;
const validValue = @import("tags.zig").validValue;
const sessions_mod = @import("sessions.zig");
const stash = @import("stash.zig");
const keys_registry = @import("keys_registry.zig");
const floats = @import("floats.zig");
const screens_mod = @import("screens.zig");
const float_geometry = @import("../core/root.zig").float_geometry;
const workspace_apply = @import("workspace_apply.zig");
const pane_open = @import("pane_open.zig");
const rules_mod = @import("rules.zig");
const drawers = @import("drawers.zig");
extern "c" fn realpath(noalias [*:0]const u8, noalias [*]u8) ?[*:0]u8;
const capture_rows = @import("../stream/root.zig").capture_rows;
const Leader = supervisor.Leader;
const recovery = @import("../recovery/root.zig").recovery;
const recovery_spec = @import("../recovery/root.zig").spec;
const display_name = @import("../core/root.zig").display_name;
const RequestId = supervisor.leaders.RequestId;
const Value = std.json.Value;
const eq = std.mem.eql;

/// A session's `on_empty`, fixed at creation (keep or remove).
const OnEmpty = @import("../core/root.zig").pane_policy.OnEmpty;

fn onEmptyParam(c: *proto.Call) OnEmpty {
    const v = json.get(c.params, "on_empty") orelse return .keep;
    return if (v == .string and eq(u8, v.string, "remove")) .remove else .keep;
}

/// A pane's `on_exit`, fixed at creation (keep, remove or keep_failed).
const OnExit = @import("../core/root.zig").pane_policy.OnExit;

/// The `on_exit` param, else `default` (keep; remove for a popup).
fn onExitParam(c: *proto.Call, default: OnExit) OnExit {
    const v = json.get(c.params, "on_exit") orelse return default;
    return if (v == .string) std.meta.stringToEnum(OnExit, v.string) orelse default else default;
}

/// Whether `on_exit` removes a pane whose process ended with `status`:
/// keep_failed removes it only after a clean exit (code 0).
pub fn exitRemoves(on_exit: OnExit, status: stream.Exit) bool {
    return switch (on_exit) {
        .keep => false,
        .remove => true,
        .keep_failed => status == .code and status.code == 0,
    };
}

pub const Session = struct {
    id: []const u8,
    name: []const u8,
    owner: g.Id,
    removed: bool = false,
    /// In-flight recursive removals covering the session.
    sealed: u32 = 0,
    on_empty: OnEmpty = .keep,
    tags: Tags = .{},
    tags_revision: u64 = 0,
    /// Variables every pane started in the session gets (`session.env`),
    /// owned; these live values are zeroed when freed (a checkpoint's
    /// encode and decode buffers are not).
    env: []const recovery_spec.Env = &.{},
    env_revision: u64 = 0,
    /// The attention roll-up last published in session.attention_changed.
    attention: sessions_mod.Counts = .{},
    attention_revision: u64 = 0,
    /// Set on a session that `recovery.restore` brought back.
    restored: ?Restored = null,

    /// Free the record and what it owns.
    pub fn destroy(self: *Session, a: std.mem.Allocator) void {
        self.tags.deinit(a);
        recovery_spec.freeEnv(a, self.env);
        a.free(self.id);
        a.free(self.name);
        a.destroy(self);
    }
};

/// What restoring a session did, for the restore notice: the panes it
/// brought back, those of them relaunched, and the grants scoped to it that
/// the restore dropped.
pub const Restored = struct {
    panes: u32 = 0,
    relaunched: u32 = 0,
    grants_dropped: u32 = 0,
    captured_at_ms: i64 = 0,
};

/// `number` is the workspace's stable place in its session (1, 2, ...): binds,
/// the bar and `pane.open` go to a workspace by it. `left` is set when a
/// screen stops showing the workspace: an empty one is then removed.
pub const Workspace = struct {
    id: []const u8,
    name: []const u8,
    session: *Session,
    owner: g.Id,
    nodes: []Node,
    number: u32,
    revision: u64 = 1,
    removed: bool = false,
    sealed: u32 = 0,
    left: bool = false,

    /// Free the record and what it owns.
    pub fn destroy(self: *Workspace, a: std.mem.Allocator) void {
        a.free(self.nodes);
        a.free(self.id);
        a.free(self.name);
        a.destroy(self);
    }
};

/// The highest workspace number.
pub const max_number = 999;

/// The sampled foreground `process` and `title_current`.
pub const Foreground = struct {
    buf: [foreground.max_process]u8 = undefined,
    len: u16 = 0,
    pgid: std.c.pid_t = 0,
    sampled_ms: ?i64 = null,
    command_epoch: u64 = 0,
    title_current: bool = false,

    pub fn process(self: *const Foreground) ?[]const u8 {
        return if (self.len == 0) null else self.buf[0..self.len];
    }

    fn set(self: *Foreground, name: ?[]const u8) void {
        const n = name orelse "";
        @memcpy(self.buf[0..n.len], n);
        self.len = @intCast(n.len);
    }
};

/// `workspace` is null for a pane outside every workspace: a session
/// drawer (its session is the drawer's) or a global popup (no session).
pub const Pane = struct {
    id: []const u8,
    workspace: ?*Workspace,
    owner: g.Id,
    principal: g.Id,
    pane: *stream.Pane,
    /// Marks a restored archive: no PTY, leader or principal.
    archive: ?*recovery.Archive = null,
    removed: bool = false,
    observation: Observation,
    title: []const u8 = "",
    argv0: ?[]const u8 = null,
    fg: Foreground = .{},
    last_output: u64 = 0,
    exit_published: bool = false,
    exit_seen: bool = false,
    leader: ?*Leader = null,
    sealed: u32 = 0,
    stuck: bool = false,
    escalated: bool = false,
    run: ?*runs_mod.Run = null,
    on_exit: OnExit = .keep,
    tags: Tags = .{},
    tags_revision: u64 = 0,
    attention: attention.Attention = .{},
    layer: float_geometry.Layer = .tile,
    float: ?*floats.Float = null,
    slot: ?*layout.Slot = null,
    /// When it was stashed, among all stashes (`Product.last_stash`); only
    /// while `layer == .stash`.
    stash_order: u64 = 0,
    spec: ?*recovery_spec.Spec = null,

    /// Free the record and what it owns. Its stream pane is the stream
    /// server's and stays.
    pub fn destroy(self: *Pane, a: std.mem.Allocator) void {
        if (self.archive) |x| x.destroy(a);
        self.observation.deinit();
        if (self.title.len != 0) a.free(self.title);
        if (self.argv0) |x| a.free(x);
        if (self.spec) |x| x.destroy(a);
        self.tags.deinit(a);
        self.attention.deinit(a);
        if (self.float) |f| f.destroy(a);
        if (self.slot) |x| stash.free(a, x);
        a.free(self.id);
        a.destroy(self);
    }

    /// The session the pane belongs to: its workspace's, a drawer's
    /// own session, or null for a global popup.
    pub fn session(self: *const Pane) ?*Session {
        if (self.workspace) |w| return w.session;
        if (self.float) |f| if (f.drawer) |d| return d.session;
        return null;
    }

    /// The session of a pane in a workspace.
    pub fn home(self: *const Pane) *Session {
        return self.workspace.?.session;
    }

    /// The wire ids of its workspace and session (null outside them).
    pub fn workspaceId(self: *const Pane) ?[]const u8 {
        return if (self.workspace) |w| w.id else null;
    }

    pub fn sessionId(self: *const Pane) ?[]const u8 {
        return if (self.session()) |s| s.id else null;
    }

    /// The pane, its workspace or that workspace's session is being removed.
    pub fn sealedUp(self: *const Pane) bool {
        if (self.sealed > 0) return true;
        const w = self.workspace orelse return false;
        return w.sealed > 0 or w.session.sealed > 0;
    }
};

/// A termination request answered on a later reactor turn, by ticket.
const Op = struct {
    ticket: proto.Ticket,
    dispatcher: *proto.Dispatcher,
    kind: enum { kill, cancel, workspace, session },
    remove: bool = false,
    /// pane.kill only: the leader had already exited; nothing was signalled.
    already: bool = false,
    session: ?*Session = null,
    /// The removal subtree in ascending ID order; sealed while in flight.
    workspaces: []*Workspace,
    panes: []*Pane,
    /// Pending Leaders requests, parallel to `panes`.
    requests: []?RequestId,
    timed_out: bool = false,
};

/// Stage a sequence of events with final wire sequence numbers, reserve the
/// destination, then transfer their allocations at the resource commit point.
pub const Batch = struct {
    staged: proto.events.Log,
    destination: *proto.events.Log,

    pub fn init(log: *proto.events.Log) !Batch {
        return .{
            .destination = log,
            .staged = .{
                .gpa = log.gpa,
                .source = try log.gpa.dupe(u8, log.source),
                .limits = log.limits,
                .snapshot = null,
                .catalog = log.catalog,
                .high = log.high,
            },
        };
    }

    pub fn deinit(self: *Batch) void {
        self.staged.deinit();
    }

    pub fn append(self: *Batch, resource: []const u8, kind: []const u8, data: anytype) !void {
        if (self.staged.high == proto.events.max_seq) return error.Overflow;
        try self.staged.append(resource, kind, data);
    }

    /// `append` with `data` for `holder` alone; every other reader gets `open`.
    pub fn appendHeld(
        self: *Batch,
        resource: []const u8,
        kind: []const u8,
        data: anytype,
        holder: g.Id,
        open: anytype,
    ) !void {
        if (self.staged.high == proto.events.max_seq) return error.Overflow;
        try self.staged.appendHeld(resource, kind, data, holder, open);
    }

    pub fn reserve(self: *Batch) !void {
        try self.destination.entries.ensureUnusedCapacity(
            self.destination.gpa,
            self.staged.entries.items.len - self.staged.head,
        );
    }

    pub fn commit(self: *Batch) void {
        const dest = self.destination;
        dest.entries.appendSliceAssumeCapacity(self.staged.entries.items[self.staged.head..]);
        dest.used += self.staged.used;
        dest.high = self.staged.high;
        self.staged.entries.items.len = 0;
        self.staged.used = 0;
        dest.trim(monotonicMs());
    }
};

/// `pane.capture_rows` doctor counters. Never text, ranges or pane contents.
pub const RowsStats = struct {
    calls: u64 = 0,
    partial: u64 = 0,
    denied: u64 = 0,
    missing: u64 = 0,
    params: u64 = 0,
    evicted: u64 = 0,
    future: u64 = 0,
    epoch: u64 = 0,
    size: u64 = 0,
    max_hold_us: i64 = 0,
    /// The pane of the longest hold, for doctor's fix line; empty when
    /// its id doesn't fit.
    slow_pane: [32]u8 = undefined,
    slow_pane_len: usize = 0,

    fn hold(self: *RowsStats, us: i64, pane: []const u8) void {
        if (us <= self.max_hold_us) return;
        self.max_hold_us = us;
        self.slow_pane_len = if (pane.len <= self.slow_pane.len) pane.len else 0;
        @memcpy(self.slow_pane[0..self.slow_pane_len], pane[0..self.slow_pane_len]);
    }

    pub fn slowPane(self: *const RowsStats) []const u8 {
        return self.slow_pane[0..self.slow_pane_len];
    }

    fn failed(self: *RowsStats, f: capture_rows.Failure) void {
        switch (f) {
            .params => self.params += 1,
            .rows => |d| if (d.reason[0] == 'e') {
                self.evicted += 1;
            } else {
                self.future += 1;
            },
            .epoch => self.epoch += 1,
            .size => self.size += 1,
        }
    }
};

pub const Product = struct {
    a: std.mem.Allocator,
    streams: *streams.Server,
    registry: *g.Registry,
    events: *proto.events.Log,
    /// Principal lifecycle event emitter, when the server runs one.
    principals: ?*principal_events.Emitter = null,
    environ: std.process.Environ,
    socket: []const u8 = "",
    /// Absolute path of the user's config file, which may not exist yet.
    config_path: []const u8 = "",
    sessions: std.ArrayList(*Session) = .empty,
    workspaces: std.ArrayList(*Workspace) = .empty,
    panes: std.ArrayList(*Pane) = .empty,
    next_session: u64 = 0,
    next_workspace: u64 = 0,
    /// The `stash_order` of the pane stashed last.
    last_stash: u64 = 0,
    shutting_down: bool = false,
    /// Latched server lifetime and on-demand state machine.
    lifecycle: @import("lifecycle.zig").State = .{},
    /// `attention.*` config; the server reads `from_bell`.
    attention: attention.AttentionConfig = .{},
    /// `layout.gaps` (none while it is off), which `pane.resize` and the
    /// clamping of splits measure the separators with.
    gaps: layout.Gaps = .{},
    /// `.notify` config: the exec hook on `notify.post`.
    notify: notify.Config = .{},
    /// `.clipboard` config: a pane's clipboard writes reach the host.
    clipboard: @import("clipboard.zig").Config = .{},
    /// `recovery.env_keep`: env entries every relaunch pane's checkpoint keeps.
    env_keep: []const []const u8 = &.{},
    /// `rules`: placement rules; their tags and on_exit apply to every spawn.
    rules: []const rules_mod.Rule = &.{},
    /// Placement rules from `rule.set`, matched after `rules`.
    runtime_rules: rules_mod.Runtime = .{},
    /// The sole waiter for pane leaders.
    leaders: *supervisor.Leaders,
    ops: std.ArrayList(*Op) = .empty,
    /// Leaders of failed spawns, released once reaped.
    discarded: std.ArrayList(*Leader) = .empty,
    /// Doctor counters.
    kills: u64 = 0,
    escalations: u64 = 0,
    timeouts: u64 = 0,
    discarded_input: u64 = 0,
    /// The supervisor's count of escaped descendants; null outside `serve`.
    orphans_reaped: ?*const std.atomic.Value(u64) = null,
    records_low: u64 = 0,
    /// Base spawn environment, captured on first use.
    base: ?spawn_env.Base = null,
    /// Spawn environment doctor counters, indexed like spawn_env's reason lists.
    env_failures: [spawn_check.env_reasons.len]u64 = @splat(0),
    cwd_not_found: u64 = 0,
    cwd_failures: [spawn_check.cwd_reasons.len]u64 = @splat(0),
    spawn_failures: [spawn_check.spawn_reasons.len]u64 = @splat(0),
    rows_stats: RowsStats = .{},
    /// Trusted run records, keys and waiters.
    runs: runs_mod.Runs = .{},
    /// Status segments, status rules and exec sources.
    status: segments.State = .{},
    /// Notifications.
    notices: notify.State = .{},
    /// `notify.forward.exec` runs.
    notify_runs: notify_exec.Runs = .{},
    /// Registered key binds.
    keytables: keys_registry.Registry = .{},
    /// Float presets and z-order.
    floats: floats.State = .{},
    /// Screens and their tickets.
    screens: screens_mod.State = .{},
    /// `autostart.exec` programs started this run.
    autostart: @import("autostart.zig").Runs = .{},
    /// What became of each `autostart.sessions` entry this run.
    autostart_sessions: @import("autostart_sessions.zig").Outcomes = .{},

    pub fn deinit(self: *Product) void {
        self.autostart_sessions.deinit(self.a);
        self.autostart.deinit(self.a);
        self.floats.deinit(self.a);
        self.screens.deinit(self.a);
        self.keytables.deinit(self.a);
        self.notify_runs.deinit(self.a);
        self.status.deinit(self.a);
        self.notices.deinit(self.a);
        self.runtime_rules.deinit(self.a);
        self.runs.deinit(self.a);
        if (self.base) |*b| b.deinit(self.a);
        for (self.ops.items) |op| self.freeOp(op);
        self.ops.deinit(self.a);
        self.discarded.deinit(self.a);
        for (self.panes.items) |p| p.destroy(self.a);
        for (self.workspaces.items) |w| w.destroy(self.a);
        for (self.sessions.items) |s| s.destroy(self.a);

        self.panes.deinit(self.a);
        self.workspaces.deinit(self.a);
        self.sessions.deinit(self.a);
    }

    const verb_count = @import("../manifest.zig").product.len;

    pub fn bindings(self: *Product) [verb_count]proto.Binding {
        var out: [verb_count]proto.Binding = undefined;
        for (@import("../manifest.zig").product, &out) |v, *b| b.* = .{
            .verb = v.name,
            .handler = proto.VerbHandler.init(self),
        };
        return out;
    }

    pub fn parentOf(self: *Product, resource: g.Resource) ?g.Resource {
        if (eq(u8, resource.kind, "session")) return .{ .kind = "server", .id = "root" };
        if (eq(u8, resource.kind, "workspace")) for (self.workspaces.items) |w| {
            if (eq(u8, w.id, resource.id)) return .{ .kind = "session", .id = w.session.id };
        };
        if (eq(u8, resource.kind, "pane")) for (self.panes.items) |p| {
            if (!eq(u8, p.id, resource.id)) continue;
            // A drawer lies in its session, a global popup in `popup:global`.
            if (p.workspace) |w| return .{ .kind = "workspace", .id = w.id };
            if (p.session()) |s| return .{ .kind = "session", .id = s.id };
            return .{ .kind = "popup", .id = "global" };
        };
        // parentOf(run:<id>) = pane:<pane>, frozen after removal.
        if (eq(u8, resource.kind, "run"))
            if (self.runs.resolve(resource.id)) |r| return .{ .kind = "pane", .id = r.pane };
        if (eq(u8, resource.kind, "screen")) return screens_mod.screenParent(self, resource.id);
        // One section of the config, `config:<section>`, is in `config:root`.
        if (eq(u8, resource.kind, "config") and !eq(u8, resource.id, "root"))
            return .{ .kind = "config", .id = "root" };
        // A desktop's own resources, so it needs no write on every pane:
        // registered keys (`keys:root`), runtime placement rules
        // (`rules:root`) and global popups and float presets (`popup:global`).
        if (eq(u8, resource.kind, "keys") and eq(u8, resource.id, "root"))
            return .{ .kind = "server", .id = "root" };
        if (eq(u8, resource.kind, "rules") and eq(u8, resource.id, "root"))
            return .{ .kind = "server", .id = "root" };
        if (eq(u8, resource.kind, "popup") and eq(u8, resource.id, "global"))
            return .{ .kind = "server", .id = "root" };
        if (self.status.parentOf(resource)) |x| return x;
        // Resource containment for `notification:<id>` and `notify:*`.
        const root: g.Resource = .{ .kind = "server", .id = "root" };
        if (eq(u8, resource.kind, "notification"))
            return if (self.notices.find(resource.id)) |n| n.resource() else root;
        if (eq(u8, resource.kind, "notify")) return root;
        return null;
    }

    pub fn ownerOf(self: *Product, resource: g.Resource) ?g.Id {
        if (eq(u8, resource.kind, "server")) return g.owner;
        if (eq(u8, resource.kind, "session")) for (self.sessions.items) |s| {
            if (eq(u8, s.id, resource.id)) return s.owner;
        };
        if (eq(u8, resource.kind, "workspace")) for (self.workspaces.items) |w| {
            if (eq(u8, w.id, resource.id)) return w.owner;
        };
        if (eq(u8, resource.kind, "pane")) for (self.panes.items) |p| {
            if (eq(u8, p.id, resource.id)) return p.owner;
        };
        if (eq(u8, resource.kind, "run")) if (self.runs.resolve(resource.id)) |r| return r.owner;
        return null;
    }

    pub fn streamGrants(
        ctx: ?*anyopaque,
        conn: *const proto.Connection,
        id: []const u8,
    ) stream.Grants {
        const self: *Product = @ptrCast(@alignCast(ctx.?));
        const r: g.Resource = .{ .kind = "pane", .id = id };
        return .{
            .read = self.registry.allows(conn.identity, .read, r, g.nowSeconds()),
            .write = !self.shutting_down and self.registry.allows(
                conn.identity,
                .write,
                r,
                g.nowSeconds(),
            ),
        };
    }

    pub fn session(self: *Product, id: []const u8) ?*Session {
        for (self.sessions.items) |s| if (!s.removed and eq(u8, s.id, id)) return s;
        return null;
    }

    pub fn workspace(self: *Product, id: []const u8) ?*Workspace {
        for (self.workspaces.items) |w| if (!w.removed and eq(u8, w.id, id)) return w;
        return null;
    }

    /// The live workspace of `s` with number `n`.
    pub fn byNumber(self: *const Product, s: *const Session, n: u32) ?*Workspace {
        for (self.workspaces.items) |w| if (!w.removed and
            w.session == s and
            w.number == n) return w;
        return null;
    }

    /// The lowest number no live workspace of `s` uses, nor one in `extra`
    /// (workspaces not yet listed); null when all are taken.
    pub fn lowestNumber(self: *const Product, s: *const Session, extra: []const *Workspace) ?u32 {
        var n: u32 = 1;
        while (n <= max_number) : (n += 1) {
            if (self.byNumber(s, n) != null) continue;
            if (for (extra) |x| {
                if (x.session == s and x.number == n) break true;
            } else false) continue;
            return n;
        }
        return null;
    }

    pub fn pane(self: *Product, id: []const u8) ?*Pane {
        for (self.panes.items) |p| if (!p.removed and eq(u8, p.id, id)) return p;
        return null;
    }

    /// Placement rules in match order: config, then `rule.set`.
    pub fn ruleView(self: *const Product) rules_mod.View {
        return .{ .config = self.rules, .runtime = self.runtime_rules.items.items };
    }

    fn allowed(self: *Product, c: *proto.Call, kind: []const u8, id: []const u8) bool {
        return self.registry.allows(
            c.conn.identity,
            .read,
            .{ .kind = kind, .id = id },
            g.nowSeconds(),
        );
    }

    pub fn allocateId(self: *Product, prefix: u8, counter: *u64) ![]const u8 {
        if (counter.* == std.math.maxInt(u64)) return error.Overflow;
        const n = counter.*;
        counter.* += 1;
        return std.fmt.allocPrint(self.a, "{c}{d}", .{ prefix, n });
    }

    pub fn resourceName(
        a: std.mem.Allocator,
        kind: []const u8,
        identifier: []const u8,
    ) ![]const u8 {
        return std.fmt.allocPrint(a, "{s}:{s}", .{ kind, identifier });
    }

    /// This machine's hostname: a pane's cwd report naming another host is
    /// not a local directory.
    fn hostName(buf: *[std.posix.HOST_NAME_MAX]u8) []const u8 {
        return std.posix.gethostname(buf) catch "";
    }

    /// Whether pane `p` runs an interactive shell, judged by its saved argv,
    /// else by its argv0 alone.
    pub fn isShellPane(self: *const Product, p: *const Pane) bool {
        const login = self.environ.getPosix("SHELL");
        if (p.spec) |x| return cwd_report.isShell(x.argv, login);
        const argv0 = p.argv0 orelse return false;
        return cwd_report.isShell(&.{argv0}, login);
    }

    /// Where pane `p` is, allocated from `a`: the directory its program last
    /// reported (on this host), else, for a live shell that reports none, its
    /// process's working directory.
    pub fn paneDir(
        self: *const Product,
        a: std.mem.Allocator,
        p: *const Pane,
        host: []const u8,
    ) !?[]const u8 {
        if (try p.pane.cwd(a, host)) |dir| return dir;
        if (!self.isShellPane(p) or p.pane.status != null or p.pane.reaped != null) return null;
        const pty = p.pane.pty orelse return null;
        return cwd_report.processCwd(a, pty.pid);
    }

    /// `cwd_from`: start where that pane is (`paneDir`), else where it
    /// started, else at the session's `root` tag, else at the server's
    /// directory. A candidate that is not an existing absolute directory is
    /// skipped. The choice becomes the call's `cwd`, so restore saves it.
    /// The caller needs read on the pane. False once the call is answered.
    fn cwdFrom(self: *Product, c: *proto.Call, session_: ?*Session, id: []const u8) !bool {
        const o = &c.params.object;
        if (o.contains("cwd")) {
            try c.fail(
                "invalid_params.cwd",
                "give cwd or cwd_from, not both",
                .{ .param = "cwd_from", .reason = "exclusive" },
            );
            return false;
        }
        if (!try c.authorize(.read, .{ .kind = "pane", .id = id })) return false;
        const from = self.pane(id) orelse {
            try fail(c, "not_found.pane");
            return false;
        };
        const a = c.arena();
        var host_buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
        const candidates = [_]?[]const u8{
            try self.paneDir(a, from, hostName(&host_buf)),
            if (from.spec) |x| x.cwd else null,
            if (session_) |x| x.tags.get("root") else null,
        };
        for (candidates) |candidate| if (candidate) |dir| if (try usableDir(a, dir)) {
            try o.put(a, "cwd", .{ .string = dir });
            break;
        };
        _ = o.orderedRemove("cwd_from");
        return true;
    }

    /// A spawn in a session that names no directory starts at the session's
    /// `root` tag when that is an existing absolute directory, else at the
    /// server's directory. The choice becomes the call's `cwd`, so restore
    /// saves it. A pane outside every session (a global popup) has no default.
    fn rootCwd(c: *proto.Call, session_: ?*Session) !void {
        const s = session_ orelse return;
        const o = &c.params.object;
        if (o.contains("cwd")) return;
        const dir = s.tags.get("root") orelse return;
        const a = c.arena();
        if (try usableDir(a, dir)) try o.put(a, "cwd", .{ .string = try a.dupe(u8, dir) });
    }

    /// Whether `dir` passes the `cwd` syntax rules and names an existing directory.
    fn usableDir(a: std.mem.Allocator, dir: []const u8) !bool {
        return spawn_check.checkCwd(dir) == null and isDir(try a.dupeSentinel(u8, dir, 0));
    }

    fn isDir(path: [:0]const u8) bool {
        const info = proto.os.statAt(std.c.AT.FDCWD, path, 0) catch return false;
        return info.mode & std.c.S.IFMT == std.c.S.IFDIR;
    }

    /// `workspace.create` without argv: an empty workspace numbered `number`
    /// (else the session's lowest free number). It stays until a screen that
    /// showed it leaves it.
    fn createEmpty(self: *Product, c: *proto.Call, s: *Session, number: ?u32) !void {
        const name = c.str("name").?;
        if (!display_name.valid(name))
            return c.fail("invalid_params.name", "invalid display name", .{ .param = "name" });
        const n = number orelse self.lowestNumber(s, &.{}) orelse return error.Overflow;
        try self.workspaces.ensureUnusedCapacity(self.a, 1);
        const w = try self.a.create(Workspace);
        errdefer self.a.destroy(w);
        const wid = try self.allocateId('w', &self.next_workspace);
        errdefer self.a.free(wid);
        const owned_name = try self.a.dupe(u8, name);
        errdefer self.a.free(owned_name);
        const nodes = try self.a.alloc(Node, 0);
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        try batch.append(
            try resourceName(c.arena(), "workspace", wid),
            "workspace.created",
            .{
                .workspace = wid,
                .session = s.id,
                .name = name,
                .number = n,
                .revision = @as(u64, 1),
                .nodes = nodes,
            },
        );

        try batch.reserve();
        // Answering frees the call: read the creator first.
        const creator = c.conn.identity.principal;
        try c.ok(
            .{ .workspace = wid, .session = s.id, .number = n, .name = name, .created = true },
        );

        w.* = .{
            .id = wid,
            .name = owned_name,
            .session = s,
            .owner = creator,
            .nodes = nodes,
            .number = n,
        };

        self.workspaces.appendAssumeCapacity(w);
        batch.commit();
    }

    /// `workspace.rename`: a new display name, published as `workspace.renamed`.
    fn renameWorkspace(self: *Product, c: *proto.Call, w: *Workspace) !void {
        const name = c.str("name").?;
        if (!display_name.valid(name))
            return c.fail("invalid_params.name", "invalid display name", .{ .param = "name" });
        if (eq(u8, name, w.name))
            return c.ok(.{ .workspace = w.id, .name = w.name, .number = w.number });
        const owned = try self.a.dupe(u8, name);
        var committed = false;
        defer if (!committed) self.a.free(owned);
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        try batch.append(
            try resourceName(c.arena(), "workspace", w.id),
            "workspace.renamed",
            .{ .workspace = w.id, .session = w.session.id, .name = name },
        );
        try batch.reserve();
        try c.ok(.{ .workspace = w.id, .name = owned, .number = w.number });
        self.a.free(w.name);
        w.name = owned;
        batch.commit();
        committed = true;
    }

    /// `workspace.even`: every split back to equal shares, one layout change.
    fn evenWorkspace(self: *Product, c: *proto.Call, w: *Workspace) !void {
        if (w.sealed > 0 or w.session.sealed > 0) return fail(c, "conflict.removing");
        const uneven = for (w.nodes) |n| {
            if (n.ratio != null) break true;
        } else false;
        if (!uneven) return c.ok(.{ .workspace = w.id, .revision = w.revision });
        const nodes = try self.a.dupe(Node, w.nodes);
        var keep = false;
        defer if (!keep) self.a.free(nodes);
        for (nodes) |*n| n.ratio = null;
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        try batch.append(
            try resourceName(c.arena(), "workspace", w.id),
            "workspace.layout_changed",
            .{
                .workspace = w.id,
                .session = w.session.id,
                .revision = w.revision + 1,
                .nodes = nodes,
            },
        );
        try batch.reserve();
        try c.ok(.{ .workspace = w.id, .revision = w.revision + 1 });
        keep = true;
        self.a.free(w.nodes);
        w.nodes = nodes;
        w.revision += 1;
        batch.commit();
    }

    fn workspaceValue(w: *Workspace) @TypeOf(
        .{
            .workspace = w.id,
            .session = w.session.id,
            .name = w.name,
            .number = w.number,
            .revision = w.revision,
            .nodes = w.nodes,
        },
    ) {
        std.debug.assert(layout.valid(w.nodes));
        return .{
            .workspace = w.id,
            .session = w.session.id,
            .name = w.name,
            .number = w.number,
            .revision = w.revision,
            .nodes = w.nodes,
        };
    }

    pub fn call(self: *Product, c: *proto.Call) anyerror!void {
        const dispatcher = c.dispatcher;
        const ticket = c.ticket;
        self.dispatch(c) catch |err| switch (err) {
            error.OutOfMemory, error.Overflow => if (dispatcher.get(ticket)) |open| try fail(
                open,
                "internal",
            ),
            else => return err,
        };
    }

    fn dispatch(self: *Product, c: *proto.Call) !void {
        const verb = c.verb.name;
        // The new destructive forms authorize before reporting shutdown.
        const deferred = eq(u8, verb, "pane.kill") or
            ((eq(u8, verb, "workspace.remove") or eq(u8, verb, "session.remove")) and
                c.flag("recursive"));

        if (self.shutting_down and c.verb.grant != .read and !deferred)
            return fail(c, "unavailable.shutdown");

        // Verb families with a module of their own.
        if (eq(u8, verb, "run") or std.mem.startsWith(u8, verb, "run."))
            return runs_mod.call(self, c);
        if (std.mem.startsWith(u8, verb, "status.")) return segments.call(self, c);
        if (std.mem.startsWith(u8, verb, "notify.")) return notify.call(self, c);
        if (std.mem.startsWith(u8, verb, "keys.")) return keys_registry.call(self, c);
        if (std.mem.startsWith(u8, verb, "rule.")) return @import("rule_verbs.zig").call(self, c);
        if (eq(u8, verb, "pane.float") or
            eq(u8, verb, "pane.popup") or
            eq(u8, verb, "popup.toggle") or
            eq(u8, verb, "floats.register")) return floats.call(self, c);
        if (eq(u8, verb, "screen.ticket") or
            eq(u8, verb, "screen.focus") or
            eq(u8, verb, "screen.switch") or
            eq(u8, verb, "screen.run") or
            eq(u8, verb, "screen.hello") or
            eq(u8, verb, "screen.size") or
            eq(u8, verb, "screen.list") or
            eq(u8, verb, "screen.show")) return screens_mod.call(self, c);
        if (std.mem.startsWith(u8, verb, "drawer.")) return drawers.call(self, c);
        if (eq(u8, verb, "workspace.apply")) return workspace_apply.call(self, c);
        if (eq(u8, verb, "pane.open")) return pane_open.call(self, c);

        // Verbs with no one target.
        if (eq(u8, verb, "server.get")) return self.serverGet(c);
        if (eq(u8, verb, "server.stop")) return self.serverStop(c);
        if (eq(u8, verb, "session.create")) return self.createSession(c);
        if (eq(u8, verb, "session.list")) return self.sessionList(c);
        if (eq(u8, verb, "workspace.list")) return self.workspaceList(c);
        if (eq(u8, verb, "pane.list")) return self.paneList(c);
        if (eq(u8, verb, "pane.get")) return self.paneGet(c);

        // By target.
        if (std.meta.stringToEnum(SessionVerb, verb)) |v| return self.sessionVerb(c, v);
        if (std.meta.stringToEnum(WorkspaceVerb, verb)) |v| return self.workspaceVerb(c, v);
        if (std.meta.stringToEnum(PaneVerb, verb)) |v| return self.paneVerb(c, v);
        // A schema verb that no route above names: fail it, don't crash the server.
        return fail(c, "not_found.verb");
    }

    /// `session.create`.
    fn createSession(self: *Product, c: *proto.Call) !void {
        const conn = c.conn;
        if (!try self.admit(c, .write, .{ .kind = "server", .id = "root" })) return;
        const name = c.str("name").?;
        if (!display_name.valid(name))
            return c.fail("invalid_params.name", "invalid display name", .{ .param = "name" });

        var committed = false;
        const s = try self.a.create(Session);
        defer if (!committed) self.a.destroy(s);
        const sid = try self.allocateId('s', &self.next_session);
        defer if (!committed) self.a.free(sid);
        const owned_name = try self.a.dupe(u8, name);
        defer if (!committed) self.a.free(owned_name);
        s.* = .{
            .id = sid,
            .name = owned_name,
            .owner = c.conn.identity.principal,
            .on_empty = onEmptyParam(c),
        };

        try self.sessions.ensureUnusedCapacity(self.a, 1);
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        try batch.append(
            try resourceName(c.arena(), "session", sid),
            "session.created",
            .{ .session = sid, .name = name },
        );

        try batch.reserve();
        try c.ok(.{ .session = sid, .name = owned_name });
        self.sessions.appendAssumeCapacity(s);
        batch.commit();
        committed = true;
        self.lifecycle.created();
        seam.createCommitted(conn);
    }

    /// `session.list`: the sessions the caller may read.
    fn sessionList(self: *Product, c: *proto.Call) !void {
        const a = c.arena();
        var out: std.ArrayList(Value) = .empty;
        for (self.sessions.items) |s| if (!s.removed and
            self.allowed(c, "session", s.id)) try out.append(
            a,
            try jsonValue(a, sessions_mod.value(self, s)),
        );
        return c.ok(.{ .sessions = out.items });
    }

    /// The verbs whose target is one session.
    const SessionVerb = enum {
        @"session.get",
        @"session.remove",
        @"session.tag",
        @"session.rename",
        @"session.env",
        @"workspace.create",
    };

    fn sessionVerb(self: *Product, c: *proto.Call, verb: SessionVerb) !void {
        const sid = c.str("session").?;
        if (!try self.admit(c, c.verb.grant, .{ .kind = "session", .id = sid })) return;
        // Session variables reach every pane started in the session later,
        // so setting them needs spawn there too, before lookup.
        if (verb == .@"session.env" and
            !try c.authorize(.spawn, .{ .kind = "session", .id = sid })) return;
        const s = self.session(sid) orelse return fail(c, "not_found.session");
        return switch (verb) {
            .@"session.get" => self.sessionGet(c, s),
            .@"session.remove" => if (c.flag("recursive"))
                self.removeTree(c, s, null)
            else
                self.removeSession(c, s),
            .@"session.tag", .@"session.rename" => sessions_mod.call(self, c, s),
            .@"session.env" => sessions_mod.setEnv(self, c, s),
            .@"workspace.create" => self.createWorkspace(c, s),
        };
    }

    /// The live workspaces of `s`, as `session.get` lists them.
    fn sessionWorkspaces(self: *Product, a: std.mem.Allocator, s: *Session) ![]Value {
        var out: std.ArrayList(Value) = .empty;
        for (self.workspaces.items) |w| if (!w.removed and
            w.session == s) try out.append(
            a,
            try jsonValue(a, .{ .workspace = w.id, .name = w.name, .number = w.number }),
        );
        return out.items;
    }

    /// `session.get`.
    fn sessionGet(self: *Product, c: *proto.Call, s: *Session) !void {
        const workspaces = try self.sessionWorkspaces(c.arena(), s);
        const v = sessions_mod.value(self, s);
        return c.ok(
            .{
                .session = v.session,
                .name = v.name,
                .tags = v.tags,
                .env_names = try sessions_mod.envNames(c.arena(), s.env),
                .attention = v.attention,
                .workspaces = workspaces,
            },
        );
    }

    /// `session.remove` without `recursive`: only a session with no workspace.
    fn removeSession(self: *Product, c: *proto.Call, s: *Session) !void {
        const workspaces = try self.sessionWorkspaces(c.arena(), s);
        if (s.sealed > 0) return fail(c, "conflict.removing");
        if (workspaces.len != 0) return fail(c, "conflict.not_empty");
        return self.commitRemoval(c, null, &.{}, s, struct {}{});
    }

    /// `workspace.create`: an empty workspace, or one running `argv`.
    fn createWorkspace(self: *Product, c: *proto.Call, s: *Session) !void {
        if (s.sealed > 0) return fail(c, "conflict.removing");
        const number: ?u32 = if (c.int("number")) |n| @intCast(n) else null;

        const has_argv = json.get(c.params, "argv") != null;
        // Going to a number: without argv an existing workspace is the
        // answer; with argv the program fills it while it has no tiles.
        const taken = if (number) |n| self.byNumber(s, n) else null;
        if (taken) |w| {
            if (!has_argv)
                return c.ok(
                    .{
                        .workspace = w.id,
                        .session = s.id,
                        .number = w.number,
                        .name = w.name,
                        .created = false,
                    },
                );
            if (w.nodes.len != 0) return fail(c, "conflict.not_empty");
            if (w.sealed > 0) return fail(c, "conflict.removing");
        }

        if (!has_argv) return self.createEmpty(c, s, number);
        // With a matching `near`, split that pane instead.
        if (number == null) switch (try floats.nearSource(self, c, s)) {
            .answered => return,
            .pane => |near| {
                var place: floats.Place = .{ .axis = floats.autoAxis(near) };
                return self.spawn(
                    c,
                    .{ .session = s, .target = .{ .split = near }, .place = &place },
                );
            },
            .none => {},
        };

        var place: floats.Place = .{ .number = number };
        const target: Target = if (taken) |w| .{ .first_tile = w } else .new_workspace;
        return self.spawn(c, .{ .session = s, .target = target, .place = &place });
    }

    /// The verbs whose target is one workspace.
    const WorkspaceVerb = enum {
        @"workspace.get",
        @"workspace.remove",
        @"workspace.rename",
        @"workspace.even",
    };

    fn workspaceVerb(self: *Product, c: *proto.Call, verb: WorkspaceVerb) !void {
        const wid = c.str("workspace").?;
        if (!try self.admit(c, c.verb.grant, .{ .kind = "workspace", .id = wid })) return;
        const w = self.workspace(wid) orelse return fail(c, "not_found.workspace");
        return switch (verb) {
            .@"workspace.get" => self.workspaceGet(c, w),
            .@"workspace.remove" => if (c.flag("recursive"))
                self.removeTree(c, null, w)
            else
                self.removeWorkspace(c, w),
            .@"workspace.rename" => self.renameWorkspace(c, w),
            .@"workspace.even" => self.evenWorkspace(c, w),
        };
    }

    /// `workspace.get`: the tree, floats, stashed panes and the screens showing it.
    fn workspaceGet(self: *Product, c: *proto.Call, w: *Workspace) !void {
        const a = c.arena();
        const v = workspaceValue(w);
        const seen = try screens_mod.workspaceScreens(a, self, w);
        return c.ok(
            .{
                .workspace = v.workspace,
                .session = v.session,
                .name = v.name,
                .number = v.number,
                .revision = v.revision,
                .nodes = v.nodes,
                .floats = try floats.workspaceFloats(a, self, w),
                .stashed = try stash.workspaceStashed(a, self, w),
                .area = seen.area,
                .screens = seen.screens,
            },
        );
    }

    /// `workspace.remove` without `recursive`: only a workspace with no pane.
    fn removeWorkspace(self: *Product, c: *proto.Call, w: *Workspace) !void {
        if (w.sealed > 0) return fail(c, "conflict.removing");
        if (w.nodes.len != 0 or self.workspaceHasPanes(w)) return fail(c, "conflict.not_empty");
        var one = [_]*Workspace{w};
        return self.commitRemoval(c, null, &one, null, struct {}{});
    }

    /// `pane.list`: live panes the caller may read, of one session or all.
    fn paneList(self: *Product, c: *proto.Call) !void {
        const a = c.arena();
        const sid = c.str("session");
        if (sid) |s| {
            if (!try c.authorize(.read, .{ .kind = "session", .id = s })) return;
            if (self.session(s) == null) return fail(c, "not_found.session");
        }

        var out: std.ArrayList(Value) = .empty;
        var host_buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
        const host = hostName(&host_buf);
        for (self.panes.items) |p| if (!p.removed and
            (sid == null or eq(u8, sid.?, p.sessionId() orelse "")) and
            self.allowed(c, "pane", p.id)) try out.append(a, try self.paneItem(a, p, host));
        return c.ok(.{ .panes = out.items });
    }

    /// The verbs whose target is one pane.
    const PaneVerb = enum {
        @"pane.capture_rows",
        @"pane.tag",
        @"pane.set_restore",
        @"pane.attention",
        @"pane.place",
        @"pane.raise",
        @"pane.resize",
        @"pane.swap",
        @"pane.flip",
        @"pane.move",
        @"pane.stash",
        @"pane.show",
        @"pane.relaunch",
        @"pane.kill",
        @"pane.split",
        @"pane.send",
        @"pane.capture",
        @"pane.remove",
    };

    fn paneVerb(self: *Product, c: *proto.Call, verb: PaneVerb) !void {
        const pid = c.str("pane").?;
        const rows_verb = verb == .@"pane.capture_rows";
        if (rows_verb) self.rows_stats.calls += 1;
        if (!try self.admit(c, c.verb.grant, .{ .kind = "pane", .id = pid })) {
            if (rows_verb) self.rows_stats.denied += 1;
            return;
        }

        if (verb == .@"pane.relaunch") {
            // The scoped write check precedes archive lookup.
            if (!try c.authorize(.write, .{ .kind = "pane", .id = pid })) return;
            if (json.get(c.params, "ack_orphans") != null and !c.flag("ack_orphans"))
                return c.fail(
                    "invalid_params.ack_orphans",
                    "ack_orphans must be true",
                    .{ .param = "ack_orphans" },
                );
        }

        const p = self.pane(pid) orelse {
            if (rows_verb) self.rows_stats.missing += 1;
            return fail(c, "not_found.pane");
        };

        return switch (verb) {
            .@"pane.capture_rows" => self.captureRows(c, p),
            .@"pane.tag" => paneTag(self, c, p),
            .@"pane.set_restore" => recovery_spec.setRestore(self, c, p),
            .@"pane.attention" => attention.paneAttention(self, c, p),
            .@"pane.place" => floats.panePlace(self, c, p),
            .@"pane.raise" => floats.paneRaise(self, c, p),
            .@"pane.resize" => self.paneResize(c, p),
            .@"pane.swap" => workspace_apply.paneSwap(self, c, p),
            .@"pane.flip" => workspace_apply.paneFlip(self, c, p),
            .@"pane.move" => @import("pane_move.zig").call(self, c, p),
            .@"pane.stash", .@"pane.show" => stash.call(self, c, p),
            .@"pane.relaunch" => self.relaunchPane(c, p),
            .@"pane.kill" => self.kill(c, p, .kill),
            .@"pane.split" => self.paneSplit(c, p),
            .@"pane.send" => paneSend(c, p),
            .@"pane.capture" => paneCapture(c, p),
            .@"pane.remove" => self.removePane(c, p),
        };
    }

    /// `pane.split`: a new tiled pane next to `p` (or a `near` match), or
    /// with `stash` a hidden one whose slot is next to it.
    fn paneSplit(self: *Product, c: *proto.Call, p: *Pane) !void {
        if (p.sealed > 0) return fail(c, "conflict.removing");
        if (p.pane.terminating) return fail(c, "conflict.pane_terminating");
        if (p.pane.status != null) return fail(c, "conflict.pane_exited");
        if (p.layer == .stash)
            return c.fail("conflict.stashed", "stashed panes don't split; show it first", null);
        if (p.layer != .tile)
            return c.fail(
                "conflict.layer",
                "only tiled panes split; place the float first",
                .{ .layer = @tagName(p.layer) },
            );

        // `near` picks the largest matching pane instead.
        const source = switch (try floats.nearSource(self, c, p.home())) {
            .answered => return,
            .pane => |near| near,
            .none => p,
        };

        const target: Target = if (c.flag("stash"))
            .{ .stashed = .{ .workspace = source.workspace, .beside = source } }
        else
            .{ .split = source };
        return self.spawn(c, .{ .session = p.home(), .target = target });
    }

    /// `pane.send`: queue input to the pane's program.
    fn paneSend(c: *proto.Call, p: *Pane) !void {
        if (p.pane.terminating) return fail(c, "conflict.pane_terminating");
        if (p.pane.status != null) return fail(c, "conflict.pane_exited");
        const bytes = c.str("text").?;
        p.pane.queueInput(bytes) catch |err| {
            if (err == error.OutOfMemory) return err;
            return fail(c, "unavailable.input");
        };

        return c.ok(.{ .bytes = bytes.len });
    }

    /// `pane.capture`: the screen's rows as text, with the exit status.
    fn paneCapture(c: *proto.Call, p: *Pane) !void {
        const vt = p.pane.vt;
        const rows = vt.rows();
        const size = vt.size();
        if (@as(usize, size.cols) * size.rows > c.conn.max_frame)
            return fail(c, "unsupported.result_size");

        const bytes = try vt.exportRows(c.arena(), rows.epoch, rows.active, rows.end);
        const status = p.pane.status;
        return c.ok(
            .{
                .text = bytes[0 .. bytes.len - 1],
                .cols = size.cols,
                .rows = size.rows,
                .exited = status != null,
                .exit_code = if (status != null and
                    status.? == .code) @as(?u8, status.?.code) else null,
                .signal = if (status != null and
                    status.? == .signal)
                    status.?.signal
                else
                    null,
                .recovery = recovery.metadata(p),
            },
        );
    }

    /// `pane.remove`: only a pane whose process has exited.
    fn removePane(self: *Product, c: *proto.Call, p: *Pane) !void {
        if (p.sealed > 0) return fail(c, "conflict.removing");
        if (p.pane.status == null) return fail(c, "conflict.pane_running");
        return self.commitRemoval(c, p, &.{}, null, struct {}{});
    }

    /// `workspace.list`: a session's workspaces (by default the caller's
    /// session) in number order, with pane counts and the screens showing
    /// each, in screen order.
    fn workspaceList(self: *Product, c: *proto.Call) !void {
        const a = c.arena();
        const sid = c.str("session") orelse if (pane_open.callerSession(self, c)) |x|
            x.id
        else
            return c.fail(
                "invalid_params.session",
                "no session: pass session, or call from a pane or a screen, or with a screen " ++
                    "connected",
                .{ .param = "session", .reason = "missing" },
            );

        if (!try self.admit(c, .read, .{ .kind = "session", .id = sid })) return;
        const s = self.session(sid) orelse return fail(c, "not_found.session");
        var list: std.ArrayList(*Workspace) = .empty;
        for (self.workspaces.items) |w| if (!w.removed and w.session == s) try list.append(a, w);
        std.mem.sort(*Workspace, list.items, {}, struct {
            fn lt(_: void, x: *Workspace, y: *Workspace) bool {
                return x.number < y.number;
            }
        }.lt);

        const Shown = struct { screen: []const u8, name: ?[]const u8 };
        const Item = struct {
            workspace: []const u8,
            name: []const u8,
            number: u32,
            panes: usize,
            screens: []const Shown,
        };

        const out = try a.alloc(Item, list.items.len);
        for (list.items, out) |w, *item| {
            var panes: usize = 0;
            for (self.panes.items) |x| panes += @intFromBool(!x.removed and x.workspace == w);
            const seen = (try screens_mod.workspaceScreens(a, self, w)).screens;
            const names = try a.alloc([]const u8, seen.len);
            for (seen, names) |x, *n| n.* = for (self.screens.all.items) |y| {
                if (y.conn != null and eq(u8, y.id, x.screen)) break y.name;
            } else "";
            const shown = try a.alloc(Shown, seen.len);
            for (try screens_mod.screenOrder(
                a,
                self.screens.config.order,
                names,
            ), shown) |i, *x| x.* = .{
                .screen = seen[i].screen,
                .name = if (names[i].len > 0) names[i] else null,
            };
            item.* = .{
                .workspace = w.id,
                .name = w.name,
                .number = w.number,
                .panes = panes,
                .screens = shown,
            };
        }

        return c.ok(.{ .session = s.id, .workspaces = out });
    }

    /// A `pane.list` entry.
    fn paneItem(self: *Product, a: std.mem.Allocator, p: *Pane, host: []const u8) !Value {
        return jsonValue(
            a,
            .{
                .pane = p.id,
                .workspace = p.workspaceId(),
                .session = p.sessionId(),
                .title = p.title,
                .argv0 = p.argv0,
                .process = p.fg.process(),
                .cwd = try p.pane.cwd(a, host),
                .title_current = if (p.pane.status == null)
                    @as(?bool, p.fg.title_current)
                else
                    null,
                .exited = p.pane.status != null,
                .recovery = recovery.metadata(p),
                .tags = p.tags.items.items,
                .attention = @tagName(p.attention.level),
                .layer = floats.wireLayer(p),
                .float = if (p.float) |f| f.preset else null,
                .slot = if (p.float) |f| if (f.drawer) |dr| @as(?[]const u8, @tagName(dr.slot)) else null else null,
                .stashed = if (p.layer == .stash) @as(?bool, true) else null,
                .on_exit = @tagName(p.on_exit),
                .pid = if (self.liveRoot(p)) |r| r.pid else null,
                .start = if (self.liveRoot(p)) |r| r.start else null,
                .focused_by = try screens_mod.focusedBy(a, self, p.id),
            },
        );
    }

    /// `pane.get`: one pane (by default the caller's own) as `pane.list`
    /// gives it, plus its size in cells and the screens viewing it.
    fn paneGet(self: *Product, c: *proto.Call) !void {
        const a = c.arena();
        const pid = c.str("pane") orelse if (pane_open.ownPane(self, c)) |own|
            own.id
        else
            return c.fail(
                "invalid_params.pane",
                "the caller runs in no pane; give pane",
                .{ .param = "pane" },
            );
        if (!try self.admit(c, .read, .{ .kind = "pane", .id = pid })) return;
        const p = self.pane(pid) orelse return fail(c, "not_found.pane");
        var host_buf: [std.posix.HOST_NAME_MAX]u8 = undefined;
        var v = try self.paneItem(a, p, hostName(&host_buf));
        const size = p.pane.ptySize();
        var viewers: std.ArrayList(*screens_mod.Screen) = .empty;
        try screens_mod.viewersOf(self, a, p, &viewers);
        var screens: std.json.Array = .init(a);
        for (viewers.items) |x| try screens.append(.{ .string = x.id });
        try v.object.put(a, "cols", .{ .integer = size.cols });
        try v.object.put(a, "rows", .{ .integer = size.rows });
        try v.object.put(a, "screens", .{ .array = screens });
        return c.ok(v);
    }

    /// `pane.relaunch`: a restored archive (ack_orphans=true), or an
    /// exited kept pane of this server, which keeps its tags and, unless
    /// `restore` says otherwise, its restore mode and `restore_env`.
    fn relaunchPane(self: *Product, c: *proto.Call, p: *Pane) !void {
        if (p.archive != null) {
            if (!c.flag("ack_orphans"))
                return c.fail(
                    "invalid_params.ack_orphans",
                    "ack_orphans must be true",
                    .{ .param = "ack_orphans" },
                );
        } else {
            if (p.pane.terminating) return fail(c, "conflict.pane_terminating");
            if (p.pane.status == null) return fail(c, "conflict.pane_running");
            if (p.run != null or (p.layer == .popup and !p.float.?.global))
                return fail(c, "conflict.not_archive");
        }
        if (p.sealedUp() or self.inOp(p)) return fail(c, "conflict.removing");
        if (p.archive == null) {
            if (!p.exit_published) try self.publishExit(p);
            if (json.get(c.params, "restore") == null) if (p.spec) |x| if (x.mode == .relaunch) {
                var o = try c.params.object.clone(c.arena());
                try o.put(c.arena(), "restore", .{ .string = "relaunch" });
                if (!o.contains("restore_env") and x.keep.len > 0) {
                    var keep: std.json.Array = .init(c.arena());
                    for (x.keep) |k| try keep.append(.{ .string = k });
                    try o.put(c.arena(), "restore_env", .{ .array = keep });
                }
                c.params = .{ .object = o };
            };
        }
        return self.relaunch(c, p, null, null);
    }

    /// A leaf's cells for `layout`: the size its PTY has now.
    pub const PaneSizes = struct {
        product: *Product,

        /// The cells between two panes' PTYs along `on`, with the configured
        /// gaps never folded: folding is a screen's own.
        pub fn separator(ctx: @This(), on: layout.Axis) u32 {
            return ctx.product.gaps.separator(on);
        }

        pub fn extent(ctx: @This(), id: []const u8, on: layout.Axis) u32 {
            const leaf = ctx.product.pane(id) orelse return 1;
            const size = leaf.pane.ptySize();
            return if (on == .cols) size.cols else size.rows;
        }
    };

    /// `pane.resize`. Split ratios are shared state of the workspace, so this
    /// needs write on the workspace, like `pane.raise`.
    fn paneResize(self: *Product, c: *proto.Call, p: *Pane) !void {
        const w = p.workspace orelse return c.fail(
            "conflict.layer",
            "a drawer or global popup is in no workspace",
            .{ .layer = @tagName(p.layer) },
        );

        if (!try c.authorize(.write, .{ .kind = "workspace", .id = w.id })) return;
        if (p.sealed > 0 or w.sealed > 0 or w.session.sealed > 0)
            return fail(c, "conflict.removing");
        if (p.layer == .stash)
            return c.fail(
                "conflict.stashed",
                "a stashed pane has no split to resize; show it first",
                null,
            );

        if (p.layer != .tile)
            return c.fail(
                "conflict.layer",
                "only tiled panes have a split to resize",
                .{ .layer = @tagName(p.layer) },
            );

        const direction = c.str("direction").?;
        const axis: layout.Axis = if (eq(u8, direction, "left") or eq(u8, direction, "right"))
            .cols
        else
            .rows;

        const cells = c.int("cells").?;
        const delta = if (eq(u8, direction, "left") or eq(u8, direction, "up")) -cells else cells;
        const move = layout.moveDivider(
            w.nodes,
            p.id,
            axis,
            delta,
            PaneSizes{ .product = self },
        ) orelse return c.ok(
            .{ .workspace = w.id, .revision = w.revision, .moved = @as(u32, 0) },
        );

        const nodes = try self.a.dupe(Node, w.nodes);
        var keep = false;
        defer if (!keep) self.a.free(nodes);
        nodes[move.split].ratio = move.ratio;
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        try batch.append(
            try resourceName(c.arena(), "workspace", w.id),
            "workspace.layout_changed",
            .{
                .workspace = w.id,
                .session = w.session.id,
                .revision = w.revision + 1,
                .nodes = nodes,
            },
        );

        try batch.reserve();
        try c.ok(.{ .workspace = w.id, .revision = w.revision + 1, .moved = move.moved });
        keep = true;
        self.a.free(w.nodes);
        w.nodes = nodes;
        w.revision += 1;
        batch.commit();
    }

    /// Authorization precedes the stopping rejection, so an
    /// unknown caller still receives denied.*; authorized mutations after the
    /// final removal fail unavailable.shutdown without effects.
    pub fn admit(
        self: *Product,
        c: *proto.Call,
        grant: proto.schema.Grant,
        resource: g.Resource,
    ) !bool {
        if (!try c.authorize(grant, resource)) return false;
        if (grant != .read and self.lifecycle.stopping()) {
            try fail(c, "unavailable.shutdown");
            return false;
        }
        return true;
    }

    /// `server.get`.
    fn serverGet(self: *Product, c: *proto.Call) !void {
        const a = c.arena();
        var sessions: usize = 0;
        for (self.sessions.items) |s| if (!s.removed and self.allowed(c, "session", s.id)) {
            sessions += 1;
        };
        const missing = if (sys.fs.statAt(
            sys.c.AT.FDCWD,
            try a.dupeSentinel(u8, self.config_path, 0),
            0,
        )) |_| false else |err| err == error.FileNotFound;
        return c.ok(try jsonValue(a, .{
            .name = try server_name.of(a, self.socket, self.environ),
            .socket = self.socket,
            .config = self.config_path,
            .config_exists = !missing,
            .sessions = sessions,
        }));
    }

    /// Answers, tells the screens, and latches `stopping`: the reactor then
    /// returns into the server's shutdown, which ends the panes and writes
    /// the final checkpoint.
    fn serverStop(self: *Product, c: *proto.Call) !void {
        if (!try self.admit(c, .admin, .{ .kind = "server", .id = "root" })) return;
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        try batch.append("server:root", "server.stopping", struct {}{});
        try batch.reserve();
        try c.ok(struct {}{});
        batch.commit();
        self.lifecycle.stop();
    }

    pub fn liveSessions(self: *const Product) usize {
        var n: usize = 0;
        for (self.sessions.items) |s| if (!s.removed) {
            n += 1;
        };
        return n;
    }

    /// One bounded page, read between two `Vt.feed` calls.
    fn captureRows(self: *Product, c: *proto.Call, p: *Pane) !void {
        const opt = struct {
            fn get(x: *proto.Call, key: []const u8) ?u64 {
                return if (x.int(key)) |n| @intCast(n) else null;
            }
        }.get;

        const req: capture_rows.Request = .{
            .tail = opt(c, "tail"),
            .epoch = opt(c, "epoch"),
            .start = opt(c, "start"),
            .end = opt(c, "end"),
            .max_rows = opt(c, "max_rows") orelse capture_rows.default_max_rows,
            .max_bytes = opt(c, "max_bytes") orelse capture_rows.default_max_bytes,
        };

        // The response line is `{"id":<id>,"ok":<result>}` plus LF.
        const envelope = c.id_json.len + 14;
        const budget: u64 = if (c.conn.max_frame > envelope) c.conn.max_frame - envelope else 0;
        const began = stream.nowUs();
        const outcome = try capture_rows.read(
            c.arena(),
            p.pane.vt,
            p.id,
            p.pane.ring.head,
            req,
            budget,
        );

        self.rows_stats.hold(stream.nowUs() - began, p.id);
        switch (outcome) {
            .page => |page| {
                if (!page.done) self.rows_stats.partial += 1;
                return c.ok(page);
            },
            .failure => |f| {
                self.rows_stats.failed(f);
                return switch (f) {
                    .params => |d| c.fail(f.code(), switch (d.reason[0]) {
                        'e' => if (d.reason[1] == 'x')
                            "tail cannot be combined with epoch, start or end"
                        else
                            "start and end require epoch",
                        else => "end is before start",
                    }, d),
                    .rows => |d| c.fail(f.code(), if (d.reason[0] == 'e')
                        try std.fmt.allocPrint(
                            c.arena(),
                            "rows {d} to {d} are no longer retained",
                            .{ d.first, d.last },
                        )
                    else
                        try std.fmt.allocPrint(
                            c.arena(),
                            "rows {d} to {d} do not exist yet",
                            .{ d.first, d.last },
                        ), .{
                        .reason = d.reason,
                        .buffer = d.buffer,
                        .epoch = d.epoch,
                        .oldest = d.oldest,
                        .end = d.end,
                    }),
                    .epoch => |d| c.fail(
                        f.code(),
                        try std.fmt.allocPrint(
                            c.arena(),
                            "row epoch {d} is no longer current",
                            .{d.given},
                        ),
                        d.state,
                    ),
                    .size => |d| c.fail(
                        f.code(),
                        "the first selected row does not fit max_bytes or max_frame",
                        d,
                    ),
                };
            },
        }
    }

    /// `pane.split`'s `ratio`: the source pane's share in 1/10000.
    fn ratioParam(c: *proto.Call) ?u16 {
        const v = json.get(c.params, "ratio") orelse return null;
        return if (v == .integer and v.integer >= 1 and v.integer < layout.ratio_scale)
            @intCast(v.integer)
        else
            null;
    }

    fn signalParam(c: *proto.Call) []const u8 {
        return c.str("signal") orelse "SIGHUP";
    }

    fn deadlineParam(self: *Product, c: *proto.Call) i64 {
        const grace = c.int("grace_ms") orelse 2000;
        return self.leaders.now() + grace;
    }

    fn posixSignal(name: []const u8) std.posix.SIG {
        if (eq(u8, name, "SIGTERM")) return .TERM;
        if (eq(u8, name, "SIGINT")) return .INT;
        return .HUP;
    }

    /// Whether `s` has a live workspace besides those in `gone`.
    pub fn workspacesLeft(self: *const Product, s: *const Session, gone: []const *Workspace) bool {
        for (self.workspaces.items) |x| if (!x.removed and
            x.session == s and
            std.mem.indexOfScalar(*Workspace, gone, x) == null) return true;
        return false;
    }

    /// Whether removing the workspaces `gone` and the pane `pane_gone` ends
    /// on_empty=remove session `s`: it ends with its last pane (empty
    /// workspaces, even shown ones, do not hold it), or, holding no pane,
    /// with its last workspace.
    pub fn sessionEnds(
        self: *const Product,
        s: *const Session,
        gone: []const *Workspace,
        pane_gone: ?*const Pane,
    ) bool {
        if (s.on_empty != .remove or s.sealed > 0 or s.removed) return false;
        var lost = false;
        // Only panes in its workspaces hold it: its drawers go with it.
        for (self.panes.items) |x| if (!x.removed) if (x.workspace) |xw| if (xw.session == s) {
            if ((pane_gone != null and x == pane_gone.?) or
                std.mem.indexOfScalar(*Workspace, gone, xw) != null)
            {
                lost = true;
            } else return false;
        };
        return lost or !self.workspacesLeft(s, gone);
    }

    /// `workspace.removed` (reason empty) for every live workspace of an
    /// ending session `s` not in `skip`.
    pub fn endWorkspaces(
        self: *const Product,
        batch: *Batch,
        a: std.mem.Allocator,
        s: *const Session,
        skip: []const *Workspace,
    ) !void {
        for (self.workspaces.items) |x| if (!x.removed and
            x.session == s and
            std.mem.indexOfScalar(*Workspace, skip, x) == null)
        {
            try batch.append(
                try resourceName(a, "workspace", x.id),
                "workspace.removed",
                .{ .workspace = x.id, .session = s.id, .reason = "empty" },
            );
        };
    }

    /// Marks ended session `s` and its workspaces removed.
    pub fn endSession(self: *Product, s: *Session) void {
        for (self.workspaces.items) |x| if (x.session == s) {
            x.removed = true;
        };
        s.removed = true;
    }

    /// Empty workspaces a screen left that no screen shows now are removed
    /// (`workspace.removed` reason empty), with an on_empty=remove session
    /// left without workspaces or panes. A kept session keeps its last one.
    fn removeUnseen(self: *Product) !void {
        if (self.shutting_down or self.lifecycle.stopping()) return;
        for (self.workspaces.items) |w| if (w.left) {
            w.left = false;
            const s = w.session;
            if (w.removed or
                w.sealed > 0 or
                s.sealed > 0 or
                s.removed or
                self.inOpWorkspace(w) or
                self.workspaceHasPanes(w) or
                screens_mod.shown(self, w)) continue;
            var scratch = std.heap.ArenaAllocator.init(self.a);
            defer scratch.deinit();
            const a = scratch.allocator();
            const gone = [_]*Workspace{w};
            const ends = self.sessionEnds(s, &gone, null);
            // A kept session keeps its last workspace.
            if (!ends and !self.workspacesLeft(s, &gone)) continue;
            var batch = try Batch.init(self.events);
            defer batch.deinit();
            try batch.append(
                try resourceName(a, "workspace", w.id),
                "workspace.removed",
                .{ .workspace = w.id, .session = s.id, .reason = "empty" },
            );
            if (ends) {
                try self.endWorkspaces(&batch, a, s, &gone);
                try batch.append(
                    try resourceName(a, "session", s.id),
                    "session.removed",
                    .{ .session = s.id, .reason = "empty" },
                );
            }
            try batch.reserve();
            w.removed = true;
            if (ends) self.endSession(s);
            batch.commit();
            if (ends) self.lifecycle.removed(self.liveSessions());
        };
    }

    /// The removal commit in one turn: either a
    /// single exited pane, or whole workspaces (and a session). Removing a
    /// session's last workspaces removes the session too (reason empty),
    /// unless it was made on_empty=keep: then the last one stays, emptied
    /// (its panes removed). Every fallible step precedes the
    /// response and every effect.
    fn commitRemoval(
        self: *Product,
        c: *proto.Call,
        single: ?*Pane,
        workspaces: []const *Workspace,
        explicit: ?*Session,
        value: anytype,
    ) !void {
        const a = c.arena();
        var committed = false;
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        var nodes: ?[]Node = null;
        defer if (!committed) if (nodes) |n| self.a.free(n);
        var session_ = explicit;
        // Floats, popups and stashed panes keep a workspace like tiled
        // panes: removing the last tiled pane leaves them in it. An empty
        // workspace a screen shows stays, and so does a kept session's last
        // workspace; the session's last pane ends an on_empty=remove session.
        var workspace_gone = false;

        var kept: ?*Workspace = null;
        var rehome: screens_mod.Rehome = .{};
        defer rehome.deinit(self);
        // A drawer or global popup leaves no workspace behind.
        if (single) |p| {
            try self.paneRemovalEvents(&batch, a, p);
            if (p.workspace) |w| try self.singleRemoval(
                &batch,
                a,
                p,
                w,
                &nodes,
                &session_,
                &workspace_gone,
            );
        } else {
            // A kept session keeps its last workspace: it stays, emptied.
            if (explicit == null and workspaces.len > 0) {
                const s = workspaces[0].session;
                const w = workspaces[workspaces.len - 1];
                if (!s.removed and
                    !w.removed and
                    !self.sessionEnds(s, workspaces, null) and
                    !self.workspacesLeft(s, workspaces))
                {
                    kept = w;
                    if (w.nodes.len != 0) {
                        if (w.revision == proto.events.max_seq) return error.Overflow;
                        nodes = try self.a.alloc(Node, 0);
                    }
                }
            }
            // In a session that stays, the screens showing a workspace that
            // goes move first, each to its own.
            if (explicit == null and workspaces.len > 0 and
                !self.sessionEnds(workspaces[0].session, workspaces, null))
            {
                var gone: std.ArrayList(*Workspace) = .empty;
                for (workspaces) |w| if (!w.removed and w != kept) try gone.append(a, w);
                rehome = try screens_mod.Rehome.init(self, a, &batch, gone.items);
            }
            for (workspaces) |w| if (!w.removed) {
                for (self.panes.items) |p| if (!p.removed and
                    p.workspace == w) try self.paneRemovalEvents(&batch, a, p);
                if (w != kept) {
                    try batch.append(
                        try resourceName(a, "workspace", w.id),
                        "workspace.removed",
                        .{ .workspace = w.id, .session = w.session.id },
                    );
                } else if (nodes) |n| try batch.append(
                    try resourceName(a, "workspace", w.id),
                    "workspace.layout_changed",
                    .{
                        .workspace = w.id,
                        .session = w.session.id,
                        .revision = w.revision + 1,
                        .nodes = n,
                    },
                );
            };
            if (explicit == null and workspaces.len > 0) {
                const s = workspaces[0].session;
                if (self.sessionEnds(s, workspaces, null)) {
                    session_ = s;
                    try self.endWorkspaces(&batch, a, s, workspaces);
                }
            }
            if (session_) |s| {
                if (explicit != null)
                    try batch.append(
                        try resourceName(a, "session", s.id),
                        "session.removed",
                        .{ .session = s.id },
                    )
                else
                    try batch.append(
                        try resourceName(a, "session", s.id),
                        "session.removed",
                        .{ .session = s.id, .reason = "empty" },
                    );
            }
        }

        // Not the call arena: answering the call frees it.
        var retired: std.ArrayList(*Pane) = .empty;
        defer retired.deinit(self.a);
        if (single) |p| try retired.append(self.a, p) else for (workspaces) |w| if (!w.removed) {
            for (self.panes.items) |p| if (!p.removed and
                p.workspace == w) try retired.append(self.a, p);
        };

        try batch.reserve();
        try c.ok(value);
        // The response is queued; from here nothing fails.
        if (nodes) |n| {
            const w = if (single) |p| p.workspace.? else kept.?;
            self.a.free(w.nodes);
            w.nodes = n;
            w.revision += 1;
        }

        for (retired.items) |p| self.retirePane(p);
        if (single) |p| {
            if (workspace_gone) p.workspace.?.removed = true;
        } else for (workspaces) |w| {
            if (w != kept) w.removed = true;
        }

        rehome.apply(self);
        if (session_) |s| self.endSession(s);
        batch.commit();
        committed = true;
        // The final removal latches stopping in this same reactor turn.
        if (session_ != null) self.lifecycle.removed(self.liveSessions());
        // Archives have no principal of their own.
        for (retired.items) |p| if (p.archive == null) self.registry.revoke(
            .{ .principal = g.owner },
            p.principal,
            g.nowSeconds(),
        ) catch {};
    }

    /// The workspace and session effects of removing pane `p` of `w` alone.
    fn singleRemoval(
        self: *Product,
        batch: *Batch,
        a: std.mem.Allocator,
        p: *Pane,
        w: *Workspace,
        nodes: *?[]Node,
        session_: *?*Session,
        workspace_gone: *bool,
    ) !void {
        // Floats and popups are not in the split tree.
        if (p.layer == .tile) {
            if (w.revision == proto.events.max_seq) return error.Overflow;
            nodes.* = try layout.edit(self.a, w.nodes, p.id, null);
        }

        const workspace_empty = (if (nodes.*) |n| n.len else w.nodes.len) == 0 and
            for (self.panes.items) |x| {
                if (x != p and !x.removed and x.workspace == w) break false;
            } else true;

        const s = w.session;
        const ends = workspace_empty and self.sessionEnds(s, &.{}, p);
        workspace_gone.* = ends or
            (workspace_empty and !screens_mod.shown(self, w) and self.workspacesLeft(s, &.{w}));
        if (ends) {
            session_.* = s;
            try self.endWorkspaces(batch, a, s, &.{});
            try batch.append(
                try resourceName(a, "session", s.id),
                "session.removed",
                .{ .session = s.id, .reason = "empty" },
            );
        } else if (workspace_gone.*) {
            try batch.append(
                try resourceName(a, "workspace", w.id),
                "workspace.removed",
                .{ .workspace = w.id, .session = s.id, .reason = "empty" },
            );
        } else if (nodes.*) |n| try batch.append(
            try resourceName(a, "workspace", w.id),
            "workspace.layout_changed",
            .{ .workspace = w.id, .session = s.id, .revision = w.revision + 1, .nodes = n },
        );
    }

    fn paneRemovalEvents(_: *Product, batch: *Batch, a: std.mem.Allocator, p: *Pane) !void {
        if (p.observation.records.len > 0)
            try batch.append(
                try resourceName(a, "pane", p.id),
                "program.status_changed",
                .{ .pane = p.id, .reason = "pane_removed", .records = p.observation.records[0..0] },
            );
        try batch.append(try resourceName(a, "pane", p.id), "pane.removed", .{ .pane = p.id });
    }

    /// Closes the PTY master, queues CLOSE on streams and forgets the leader.
    fn retirePane(self: *Product, p: *Pane) void {
        p.removed = true;
        self.discarded_input += p.pane.discarded_input;
        self.streams.removePane(p.pane);
        if (p.leader) |l| self.leaders.release(l) catch {};
        p.leader = null;
    }

    /// `pane.kill`, or `run.cancel` of the run's pane.
    pub fn kill(self: *Product, c: *proto.Call, p: *Pane, kind: enum { kill, cancel }) !void {
        if (self.shutting_down) return fail(c, "unavailable.shutdown");
        const remove = c.flag("remove");
        const cancel = kind == .cancel;
        if (remove and p.sealed > 0) return fail(c, "conflict.removing");
        if (p.pane.status != null and !p.exit_published) try self.publishExit(p);
        if (p.pane.status != null) return self.finishKill(c, p, false, remove, cancel);
        try self.ops.ensureUnusedCapacity(self.a, 1);
        var one = [_]*Pane{p};
        const op = try self.newOp(c, if (cancel) .cancel else .kill, &.{}, &one, null);
        errdefer self.freeOp(op);
        op.remove = remove;
        const name = signalParam(c);
        const starts = !p.pane.terminating;
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        const cause: runs_mod.Cause = if (cancel) .cancel else .pane_kill;
        if (starts) {
            try self.terminatingEvents(&batch, c.arena(), p, name, cause);
            try batch.reserve();
        }

        switch (try self.leaders.terminate(
            p.leader.?,
            .{ .signal = posixSignal(name), .deadline = self.deadlineParam(c) },
        )) {
            .already_exited => op.already = true,
            .started => |id| {
                op.requests[0] = id;
                self.startedTerminating(p, cause);
                batch.commit();
            },
            .joined => |id| op.requests[0] = id,
        }

        self.ops.appendAssumeCapacity(op);
    }

    fn startedTerminating(self: *Product, p: *Pane, cause: runs_mod.Cause) void {
        p.pane.freezeInput();
        self.kills += 1;
        if (p.run) |r| self.runs.terminating(r, cause);
    }

    /// `pane.terminating`, then `run.terminating` when the
    /// pane's run is still running (its first cause wins).
    fn terminatingEvents(
        _: *Product,
        batch: *Batch,
        a: std.mem.Allocator,
        p: *Pane,
        name: []const u8,
        cause: runs_mod.Cause,
    ) !void {
        try batch.append(
            try resourceName(a, "pane", p.id),
            "pane.terminating",
            .{ .pane = p.id, .requested_signal = name },
        );
        if (p.run) |r| if (r.state == .running) try batch.append(
            try resourceName(a, "run", r.id),
            "run.terminating",
            .{ .run = r.id, .cause = @tagName(cause) },
        );
    }

    fn finishKill(
        self: *Product,
        c: *proto.Call,
        p: *Pane,
        terminated: bool,
        remove: bool,
        cancel: bool,
    ) !void {
        if (cancel) return runs_mod.respondRecord(self, c, p.run.?);
        const status = p.pane.status.?;
        const value = .{
            .pane = p.id,
            .outcome = if (terminated) "terminated" else "already_exited",
            .removed = remove,
            .escalated = terminated and p.escalated,
            .exit_code = if (status == .code) @as(?u8, status.code) else null,
            .signal = if (status == .signal) @as(?[]const u8, status.signal) else null,
        };
        if (!remove or p.removed) return c.ok(value);
        return self.commitRemoval(c, p, &.{}, null, value);
    }

    /// Recursive workspace/session removal, first turn.
    fn removeTree(self: *Product, c: *proto.Call, s_: ?*Session, w_: ?*Workspace) !void {
        if (self.shutting_down) return fail(c, "unavailable.shutdown");
        const a = c.arena();
        const now_s = g.nowSeconds();
        var workspaces: std.ArrayList(*Workspace) = .empty;
        var panes: std.ArrayList(*Pane) = .empty;
        if (w_) |w|
            try workspaces.append(a, w)
        else for (self.workspaces.items) |w| if (!w.removed and w.session == s_.?)
            try workspaces.append(a, w);

        // Every descendant, before any effect; no partial cascade.
        for (workspaces.items) |w| {
            if (s_ != null and
                !self.registry.allows(
                    c.conn.identity,
                    .write,
                    .{ .kind = "workspace", .id = w.id },
                    now_s,
                )) return deniedDescendant(c);
            for (self.panes.items) |p| if (!p.removed and p.workspace == w) {
                if (!self.registry.allows(
                    c.conn.identity,
                    .write,
                    .{ .kind = "pane", .id = p.id },
                    now_s,
                )) return deniedDescendant(c);
                try panes.append(a, p);
            };
        }

        const sealed = if (w_) |w| w.sealed > 0 or w.session.sealed > 0 else s_.?.sealed > 0;
        if (sealed) return fail(c, "conflict.removing");
        for (panes.items) |p| if (p.pane.status != null and
            !p.exit_published) try self.publishExit(p);
        try self.ops.ensureUnusedCapacity(self.a, 1);
        const op = try self.newOp(
            c,
            if (w_ != null) .workspace else .session,
            workspaces.items,
            panes.items,
            s_,
        );

        var listed = false;
        defer if (!listed) self.freeOp(op);
        const name = signalParam(c);
        const sig = posixSignal(name);
        const deadline = self.deadlineParam(c);
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        for (panes.items) |p| if (p.pane.status == null and
            !p.pane.terminating) try self.terminatingEvents(&batch, a, p, name, .removal);
        try batch.reserve();
        // Effects start here: seal, then signal with one shared deadline.
        self.seal(op, true);
        const started = try a.alloc(bool, panes.items.len);
        @memset(started, false);
        var all_started = true;
        for (panes.items, 0..) |p, i| if (p.pane.status == null) {
            const r = self.leaders.terminate(
                p.leader.?,
                .{ .signal = sig, .deadline = deadline },
            ) catch |err| {
                // Out of memory mid-way: what was signalled stays supervised.
                for (panes.items[0..i], started[0..i]) |q, st| if (st) self.startedTerminating(
                    q,
                    .removal,
                );
                self.abandon(op);
                return err;
            };
            switch (r) {
                .already_exited => all_started = all_started and p.pane.terminating,
                .started => |id| {
                    op.requests[i] = id;
                    started[i] = true;
                },
                .joined => |id| op.requests[i] = id,
            }
        };

        for (panes.items, started) |p, st| if (st) self.startedTerminating(p, .removal);
        if (all_started) batch.commit() else {
            // A leader exited unobserved between staging and signalling:
            // announce only the terminations that really started.
            var exact = try Batch.init(self.events);
            defer exact.deinit();
            for (panes.items, started) |p, st| if (st) try self.terminatingEvents(
                &exact,
                a,
                p,
                name,
                .removal,
            );
            try exact.reserve();
            exact.commit();
        }

        self.ops.appendAssumeCapacity(op);
        listed = true;
        // A subtree with no live panes commits in this same turn.
        if (opReady(op)) self.advance();
    }

    fn deniedDescendant(c: *proto.Call) !void {
        var principal_buf: [24]u8 = undefined;
        return c.fail(
            "denied.write",
            "caller lacks the required grant",
            .{ .right = "write", .principal = g.name(c.conn.identity.principal, &principal_buf) },
        );
    }

    fn newOp(
        self: *Product,
        c: *proto.Call,
        kind: @FieldType(Op, "kind"),
        workspaces: []const *Workspace,
        panes: []const *Pane,
        s_: ?*Session,
    ) !*Op {
        const op = try self.a.create(Op);
        errdefer self.a.destroy(op);
        const ws = try self.a.dupe(*Workspace, workspaces);
        errdefer self.a.free(ws);
        const ps = try self.a.dupe(*Pane, panes);
        errdefer self.a.free(ps);
        const rs = try self.a.alloc(?RequestId, panes.len);
        @memset(rs, null);
        op.* = .{
            .ticket = c.ticket,
            .dispatcher = c.dispatcher,
            .kind = kind,
            .session = s_,
            .workspaces = ws,
            .panes = ps,
            .requests = rs,
        };
        return op;
    }

    fn freeOp(self: *Product, op: *Op) void {
        self.a.free(op.workspaces);
        self.a.free(op.panes);
        self.a.free(op.requests);
        self.a.destroy(op);
    }

    fn seal(_: *Product, op: *Op, on: bool) void {
        if (op.kind == .kill or op.kind == .cancel) return;
        if (op.session) |s| s.sealed = if (on) s.sealed + 1 else s.sealed - 1;
        for (op.workspaces) |w| w.sealed = if (on) w.sealed + 1 else w.sealed - 1;
        for (op.panes) |p| p.sealed = if (on) p.sealed + 1 else p.sealed - 1;
    }

    /// Ends an op without removal: requests dropped (termination continues
    /// to its deadline and exits are reaped), seal lifted.
    fn abandon(self: *Product, op: *Op) void {
        for (op.requests) |r| if (r) |id| {
            _ = self.leaders.cancel(id);
        };
        self.seal(op, false);
        for (self.ops.items, 0..) |item, i| if (item == op) {
            _ = self.ops.orderedRemove(i);
            break;
        };
        self.freeOp(op);
    }

    fn opReady(op: *const Op) bool {
        for (op.panes) |p| if (!p.removed and
            (p.pane.status == null or !p.exit_published)) return false;
        return true;
    }

    /// Answers every op whose completion condition holds, or that timed out;
    /// drops ops whose call has ended (cancel, closed connection, shutdown).
    fn advance(self: *Product) void {
        var i: usize = 0;
        while (i < self.ops.items.len) {
            const op = self.ops.items[i];
            const open = op.dispatcher.get(op.ticket) orelse {
                self.abandon(op);
                continue;
            };
            if (!op.timed_out and !opReady(op)) {
                i += 1;
                continue;
            }
            self.complete(op, open) catch {
                if (op.dispatcher.get(op.ticket)) |still| fail(still, "internal") catch {};
            };
            self.abandon(op);
        }
    }

    fn complete(self: *Product, op: *Op, open: *proto.Call) !void {
        if (op.timed_out) {
            self.timeouts += 1;
            var names: std.ArrayList([]const u8) = .empty;
            for (op.panes) |p| if (!p.removed and
                p.pane.status == null) try names.append(open.arena(), p.id);
            return open.fail(
                "timeout.terminate",
                "pane did not exit after SIGKILL",
                .{ .panes = names.items },
            );
        }
        switch (op.kind) {
            .kill, .cancel => try self.finishKill(
                open,
                op.panes[0],
                !op.already,
                op.remove,
                op.kind == .cancel,
            ),
            .workspace, .session => {
                for (op.requests) |*r| r.* = null; // all exited; nothing to cancel
                try self.commitRemoval(open, null, op.workspaces, op.session, struct {}{});
            },
        }
    }

    fn requestDone(self: *Product, id: RequestId, outcome: supervisor.leaders.Outcome) void {
        for (self.ops.items) |op| for (op.requests, 0..) |*r, i| if (r.* != null and r.*.? == id) {
            r.* = null;
            if (outcome == .timeout) {
                op.timed_out = true;
                op.panes[i].stuck = true;
            }
            return;
        };
    }

    fn discardLeader(self: *Product, l: *Leader) void {
        self.signalAndForget(l, .KILL, self.leaders.now());
        self.discarded.appendAssumeCapacity(l);
    }

    /// Signals `l`'s process group with `signal`, escalating at `deadline`,
    /// and drops the request: nobody waits for its outcome. When the
    /// supervisor cannot take the request, the group is killed at once (the
    /// leader is still pinned, unreaped, so its pid is still its own).
    pub fn signalAndForget(self: *Product, l: *Leader, signal: std.posix.SIG, deadline: i64) void {
        if (self.leaders.terminate(l, .{ .signal = signal, .deadline = deadline })) |r| switch (r) {
            .started, .joined => |id| _ = self.leaders.cancel(id),
            .already_exited => {},
        } else |_| _ = std.c.kill(-l.pid, .KILL);
    }

    fn toExit(status: ?supervisor.leaders.Status) stream.Exit {
        const s = status orelse return .{ .signal = "SIGUNKNOWN" };
        return switch (s) {
            .code => |code| .{ .code = code },
            .signal => |sig| .{
                .signal = @import("../core/root.zig").os.signalName(sig.number),
            },
        };
    }

    /// One supervision turn, before streams are pumped: reap exited
    /// leaders (after their group sweep) and route request outcomes.
    pub fn supervise(self: *Product) !void {
        try self.leaders.tick();
        while (self.leaders.nextEvent()) |event| switch (event) {
            .exited => |l| found: {
                // Status exec sources.
                if (status_exec.exited(self, l)) break :found;
                if (notify_exec.exited(self, l)) break :found;
                if (@import("autostart.zig").exited(self, l)) break :found;
                for (self.discarded.items, 0..) |d, i| if (d == l) {
                    _ = self.discarded.swapRemove(i);
                    self.leaders.release(l) catch {};
                    break :found;
                };
                for (self.panes.items) |p| if (p.leader == l) {
                    p.pane.reaped = toExit(l.status);
                    // The run's only source of completion.
                    if (p.run) |r| r.wait = l.status;
                    // Kept on the pane: the leader is released at removal,
                    // possibly before a joined request is answered.
                    p.escalated = l.escalated;
                    p.stuck = false;
                    if (l.escalated) self.escalations += 1;
                    break :found;
                };
            },
            .done => |d| self.requestDone(d.request, d.outcome),
        };
    }

    /// Shutdown takes over every live leader with SIGHUP and the shutdown
    /// deadline; in-flight requests have already been cancelled.
    pub fn shutdownLeaders(self: *Product, deadline: i64) void {
        while (self.ops.items.len > 0) self.abandon(self.ops.items[0]);
        status_exec.shutdown(self, deadline);
        notify_exec.shutdown(self, deadline);
        @import("autostart.zig").shutdown(self, deadline);
        for (self.panes.items) |p| if (p.leader) |l| if (l.phase != .exited) {
            if (p.run) |r| self.runs.terminating(r, .shutdown);
            self.signalAndForget(l, .HUP, deadline);
        };
    }

    pub fn terminatingCount(self: *const Product) usize {
        var n: usize = 0;
        for (self.panes.items) |p| if (!p.removed and p.pane.terminating) {
            n += 1;
        };
        return n;
    }

    pub fn orphansReaped(self: *const Product) u64 {
        return if (self.orphans_reaped) |n| n.load(.monotonic) else 0;
    }

    pub fn discardedInput(self: *const Product) u64 {
        var n = self.discarded_input;
        for (self.panes.items) |p| if (!p.removed) {
            n += p.pane.discarded_input;
        };
        return n;
    }

    pub fn removedRecords(self: *const Product) usize {
        var n: usize = 0;
        for (self.sessions.items) |x| n += @intFromBool(x.removed);
        for (self.workspaces.items) |x| n += @intFromBool(x.removed);
        for (self.panes.items) |x| n += @intFromBool(x.removed);
        return n;
    }

    /// The process a live pane runs: what its principal is bound to, so another server can tell it
    /// from a reused PID. Null once
    /// it has exited, and for a pane restored without one.
    pub fn liveRoot(self: *const Product, p: *const Pane) ?proto.process.Ref {
        if (p.pane.status != null) return null;
        const pty = p.pane.pty orelse return null;
        const root = (self.registry.get(p.principal) orelse return null).root orelse return null;
        return if (root.pid == pty.pid) root else null;
    }

    pub fn jsonValue(a: std.mem.Allocator, v: anytype) !Value {
        return std.json.parseFromSliceLeaky(
            Value,
            a,
            try omitNull(a, v),
            .{},
        );
    }

    /// The base spawn environment, captured once from the server's own.
    pub fn baseEnv(self: *Product) !*const spawn_env.Base {
        if (self.base == null) self.base = try spawn_env.Base.init(self.a, self.environ);
        return &self.base.?;
    }

    /// The message for each reason an environment is refused (else "invalid
    /// environment variable").
    const env_messages = std.StaticStringMap([]const u8).initComptime(.{
        .{ "reserved", "reserved environment variable" },
        .{ "credential", "credential not allowed in environment" },
        .{ "owner_credential", "credential not allowed in environment" },
        .{ "count", "environment too large" },
        .{ "size", "environment too large" },
        .{ "duplicate", "duplicate environment variable" },
    });

    /// The message for each reason a program does not start (else "spawn failed").
    const spawn_messages = std.StaticStringMap([]const u8).initComptime(.{
        .{ "not_found", "executable not found" },
        .{ "permission", "permission denied" },
        .{ "exec_format", "exec format error" },
        .{ "too_large", "argument list too long" },
        .{ "resource", "resources unavailable" },
    });

    pub fn envInvalid(self: *Product, c: *proto.Call, f: spawn_env.Failure) !void {
        self.env_failures[spawn_check.reasonIndex(&spawn_check.env_reasons, f.reason)] += 1;
        const message = env_messages.get(f.reason) orelse "invalid environment variable";
        return c.fail("invalid_params.env", message, .{ .param = f.param, .reason = f.reason });
    }

    fn cwdMissing(self: *Product, c: *proto.Call) !void {
        self.cwd_not_found += 1;
        return c.fail("not_found.cwd", "working directory not found", struct {}{});
    }

    fn cwdUnavailable(self: *Product, c: *proto.Call, reason: []const u8) !void {
        self.cwd_failures[spawn_check.reasonIndex(&spawn_check.cwd_reasons, reason)] += 1;
        return c.fail("unavailable.cwd", "working directory unavailable", .{ .reason = reason });
    }

    fn spawnUnavailable(self: *Product, c: *proto.Call, reason: []const u8) !void {
        self.spawn_failures[spawn_check.reasonIndex(&spawn_check.spawn_reasons, reason)] += 1;
        const message = spawn_messages.get(reason) orelse "spawn failed";
        return c.fail("unavailable.spawn", message, .{ .reason = reason });
    }

    /// Cwd and environment resolution, after authorization and every syntactic check.
    /// Returns null once the call has been answered.
    fn resolveCwd(
        self: *Product,
        c: *proto.Call,
        scratch: *spawn_env.Scratch,
        cwd: []const u8,
    ) !?[:0]const u8 {
        seam.resolving();
        const path = try scratch.printZ("{s}", .{cwd});
        var buf: [std.posix.PATH_MAX]u8 = undefined;
        defer std.crypto.secureZero(u8, &buf);
        if (realpath(path.ptr, &buf) == null) {
            const errno = std.c.errno(@as(c_int, -1));
            if (errno == .NOENT or errno == .NOTDIR) {
                try self.cwdMissing(c);
                return null;
            }
            try self.cwdUnavailable(c, if (errno == .ACCES) "permission" else "other");
            return null;
        }
        const resolved = try scratch.printZ("{s}", .{std.mem.sliceTo(&buf, 0)});
        const info = proto.os.statAt(std.c.AT.FDCWD, resolved, 0) catch {
            try self.cwdMissing(c);
            return null;
        };
        if (info.mode & std.c.S.IFMT != std.c.S.IFDIR) {
            try self.cwdMissing(c);
            return null;
        }
        seam.resolved(resolved);
        return resolved;
    }

    /// Where a new pane goes. The caller picks it after authorization,
    /// lookup and conflicts; `spawn` follows it.
    pub const Target = union(enum) {
        /// A tiled pane that starts a new workspace of the session.
        new_workspace,
        /// A tiled pane that starts the tree of a workspace with no tiles.
        first_tile: *Workspace,
        /// A tiled pane next to this one, on `place.axis` (else the `axis` param).
        split: *Pane,
        /// A tiled pane in the leaf of the archive it relaunches.
        replace_archive: *Pane,
        /// One leaf of `workspace.apply`.
        apply: Apply,
        /// A float, popup or drawer.
        placed: Placed,
        /// A hidden pane, which `pane.show` brings back.
        stashed: Stashed,

        /// The layer the pane starts in.
        fn layer(self: Target) float_geometry.Layer {
            return switch (self) {
                .placed => |x| x.layer,
                .stashed => .stash,
                else => .tile,
            };
        }

        /// The workspace the pane joins: null for a new one, and for a pane
        /// outside every workspace.
        fn workspace(self: Target) ?*Workspace {
            return switch (self) {
                .new_workspace => null,
                .first_tile => |w| w,
                .split, .replace_archive => |x| x.workspace,
                inline .apply, .placed, .stashed => |x| x.workspace,
            };
        }

        /// Whether the pane joins a workspace's split tree.
        fn tiled(self: Target) bool {
            return self != .placed and self != .stashed;
        }
    };

    /// One leaf of `workspace.apply`: the pane joins `workspace` next to the
    /// subtree at `at`, or starts a new workspace when `workspace` is null.
    pub const Apply = struct {
        workspace: ?*Workspace = null,
        at: usize = 0,
        axis: layout.Axis = .cols,
        ratio: ?u16 = null,
    };

    /// A float or popup in `workspace`, or, with none, a pane outside every
    /// workspace: a drawer or a global popup, or with `new_workspace` a float
    /// that starts a new workspace. `place.float` is its geometry.
    pub const Placed = struct {
        layer: float_geometry.Layer,
        workspace: ?*Workspace,
        new_workspace: bool = false,
    };

    /// A stashed pane in `workspace` (null: a new one). Its slot is the
    /// relaunched archive's, else one next to `beside`, else none.
    pub const Stashed = struct {
        workspace: ?*Workspace,
        beside: ?*Pane = null,
    };

    /// One pane start.
    pub const Spawn = struct {
        session: ?*Session,
        target: Target,
        /// The float, ticket, parent and new-workspace options (default: none).
        place: ?*floats.Place = null,
        /// A `run`'s start: the run, its pane and its key commit together.
        run: ?*runs_mod.Start = null,
        /// A relaunch: the new pane replaces this archive in the same commit,
        /// at its saved size; nothing else is taken from it.
        archive: ?*Pane = null,
        /// Tags to give the pane instead of the call's (`owner` included).
        tags: ?*const Tags = null,
        /// Set, the call is not answered on success: this gets the new pane's ID.
        created: ?*?[]const u8 = null,
    };

    /// Relaunch `old` in its own place: a tiled archive in its leaf, a float
    /// or popup in the float layer with the same spec and z-order, a stashed
    /// one stashed in its slot.
    fn relaunch(
        self: *Product,
        c: *proto.Call,
        old: *Pane,
        tags: ?*const Tags,
        created: ?*?[]const u8,
    ) !void {
        var place: floats.Place = .{};
        defer if (place.float) |f| f.destroy(self.a);
        if (old.float) |f| {
            place.float = try floats.Float.create(self.a, f.preset, f.explicit);
            _ = try self.floats.place(place.float.?);
            place.float.?.z = f.z;
            place.float.?.global = f.global;
            place.float.?.drawer = f.drawer;
        }

        const target: Target = switch (old.layer) {
            .tile => .{ .replace_archive = old },
            .stash => .{ .stashed = .{ .workspace = old.workspace } },
            .float, .popup, .drawer => .{
                .placed = .{ .layer = old.layer, .workspace = old.workspace },
            },
        };

        return self.spawn(
            c,
            .{
                .session = old.session(),
                .target = target,
                .place = &place,
                .archive = old,
                .tags = tags,
                .created = created,
            },
        );
    }

    /// Restore's relaunch of an archive's saved spawn spec: like
    /// `pane.relaunch` with the spec's argv, cwd and environment and the
    /// archive's tags, but the call is not answered on success. Returns the
    /// new pane's ID, or null when the start failed and answered the call.
    pub fn relaunchSaved(self: *Product, c: *proto.Call, archive: *Pane) !?[]const u8 {
        const saved = c.params;
        c.params = try archive.spec.?.params(c.arena());
        var created: ?[]const u8 = null;
        try self.relaunch(c, archive, &archive.tags, &created);
        if (created != null) c.params = saved;
        return created;
    }

    /// A spawn's `program` that stands for this server's own executable,
    /// so the built-in popups run the same venomx as the server whatever
    /// `PATH` holds (a dev build, or an upgrade not yet restarted).
    pub const own_program = "{venomx}";

    /// Stands for the pane's own session in a `grants.interactive` scope.
    pub const session_placeholder = "{session}";

    /// `gs` with `{session}` in a scope replaced by `in`, or, without a
    /// session, the grants that name it left out. Null when none names it.
    pub fn withSession(a: std.mem.Allocator, gs: []const g.Grant, in: ?[]const u8) !?[]g.Grant {
        const mark = session_placeholder;
        for (gs) |x| {
            if (std.mem.indexOf(u8, x.scope, mark) != null) break;
        } else return null;
        var out: std.ArrayList(g.Grant) = .empty;
        for (gs) |x| {
            if (std.mem.indexOf(u8, x.scope, mark) == null) {
                try out.append(a, x);
            } else if (in) |id| try out.append(
                a,
                .{ .right = x.right, .scope = try std.mem.replaceOwned(u8, a, x.scope, mark, id) },
            );
        }
        return try out.toOwnedSlice(a);
    }

    /// A popup's given grants with `{popup_session}` and
    /// `{popup_screen}` in a scope replaced by the popup's session and
    /// screen, so a key bind can grant them (a bind's own placeholders fill
    /// whole values only, and a scope is never one). A global popup has
    /// no session: a grant naming `{popup_session}` is left out.
    fn popupScopes(
        a: std.mem.Allocator,
        gs: []g.Grant,
        in: ?[]const u8,
        screen: []const u8,
    ) ![]g.Grant {
        var n: usize = 0;
        for (gs) |x| {
            const has = std.mem.indexOf(u8, x.scope, "{popup_session}") != null;
            if (has and in == null) continue;
            const filled = if (has)
                try std.mem.replaceOwned(u8, a, x.scope, "{popup_session}", in.?)
            else
                x.scope;
            gs[n] = .{
                .right = x.right,
                .scope = try std.mem.replaceOwned(u8, a, filled, "{popup_screen}", screen),
            };
            n += 1;
        }
        return gs[0..n];
    }

    /// Pane creation with its cwd and environment, in this
    /// order: authorization, lookup and conflicts precede this call;
    /// then delegation, syntax, cwd resolution, preparation and exec.
    pub fn spawn(self: *Product, c: *proto.Call, how: Spawn) !void {
        const a = c.arena();
        const conn = c.conn;
        var no_place: floats.Place = .{};
        const place = how.place orelse &no_place;
        const target = how.target;
        const session_ = how.session;
        const archive = how.archive;
        const run = how.run;
        // The pane's principal is issued under the caller, or under the
        // ticket's screen when a key the human pressed asked for it
        // (`place.parent`): then it outlives the caller's pane and process.
        // So does a pane a launchpad popup's program opens: the popup was
        // opened with that screen's ticket (`floats.launchParent`).
        const launchpad: ?*Pane = if (place.parent == null and
            archive == null and
            how.created == null)
            floats.launchParent(self, c)
        else
            null;

        const who = place.parent orelse if (launchpad) |x|
            x.float.?.screen.?.conn.?.identity
        else
            c.conn.identity;

        const creator = who.principal;
        if (json.get(c.params, "cwd_from")) |v| {
            if (!try self.cwdFrom(c, session_, v.string)) return;
        } else try rootCwd(c, session_);

        const existing = target.workspace();
        // A drawer or global popup is in no workspace; any other pane
        // without one starts a new workspace.
        const outside = target == .placed and existing == null and !target.placed.new_workspace;
        const made = existing == null and !outside;
        const sid: ?[]const u8 = if (session_) |x| x.id else null;
        const name = if (made) place.name orelse c.str("name").? else "";
        if (!display_name.valid(name))
            return c.fail("invalid_params.name", "invalid display name", .{ .param = "name" });
        const saved = if (archive) |x| x.pane.vt.size() else null;
        const cols: i64 = if (saved) |z| z.cols else c.int("cols").?;
        const rows: i64 = if (saved) |z| z.rows else c.int("rows").?;
        if (cols < 1 or
            cols > 65535 or
            rows < 1 or
            rows > 65535)
            return c.fail("invalid_params.size", "invalid size", .{ .param = if (cols < 1 or
                cols > 65535) "cols" else "rows" });

        try self.panes.ensureUnusedCapacity(self.a, 1);
        try self.streams.panes.ensureUnusedCapacity(self.a, 1);
        if (made) try self.workspaces.ensureUnusedCapacity(self.a, 1);
        try self.discarded.ensureUnusedCapacity(self.a, 1);
        const base = try self.baseEnv();
        // Delegation. The pane ID is consumed from here on.
        const id_ = try self.allocateId('p', &self.streams.next_pane);
        defer self.a.free(id_);
        const issued = (try self.issuePrincipal(c, who, launchpad, target, place, sid, id_)) orelse
            return;

        defer {
            std.crypto.secureZero(u8, @constCast(issued.token));
            self.a.free(issued.token);
        }

        var committed = false;
        defer if (!committed) {
            if (self.principals) |e| e.silence(issued.principal);
            self.registry.revoke(
                .{ .principal = g.owner },
                issued.principal,
                g.nowSeconds(),
            ) catch {};
        };

        const syntax = (try self.checkSyntax(c)) orelse return;
        const argv = syntax.argv;
        const program = syntax.program;
        // Caller tags plus the server-set `owner`.
        // A relaunched kept pane keeps its tags under the caller's `owner`.
        const kept = if (archive) |old| old.archive == null else false;

        var tags = if (how.tags) |given|
            try copyTags(self.a, given)
        else if (kept)
            try copyTags(self.a, &archive.?.tags)
        else
            (try creationTags(self.a, c)) orelse return;

        defer if (!committed) tags.deinit(self.a);
        if (kept) try tags.put(self.a, "owner", c.namespace());
        // A pane its creator gave no `app` tag is tagged with the program it runs.
        if (tags.get("app") == null and tags.len() < max_tags)
            if (spawn_env.appLabel(argv[0].string)) |app| {
                if (validValue(app)) try tags.put(self.a, "app", app);
            };

        // Matching rules add their tags and, when the caller gave none (or
        // gave it as a default with rules_first), their on_exit; a relaunch
        // keeps what its archive had.
        var by_rule: ?OnExit = null;

        if (archive == null and self.ruleView().len() > 0) {
            const subject: rules_mod.Subject = .{
                .app = tags.get("app"),
                .tags = try a.dupe(Tag, tags.slice()),
            };
            try rules_mod.addTags(self.a, self.ruleView(), subject, &tags);
            if (json.get(c.params, "on_exit") == null or c.flag("rules_first"))
                by_rule = rules_mod.effects(self.ruleView(), subject).on_exit;
        }

        // `run` panes keep their own retention rules; a relaunch
        // keeps the archive's recorded policy.
        const on_exit: OnExit = if (run != null)
            .keep
        else if (archive) |old|
            old.on_exit
        else
            by_rule orelse onExitParam(c, if (target.layer() == .popup) .remove else .keep);

        // What restore does with the pane; popups are never saved.
        const spec = try recovery_spec.fromCall(self.a, c);
        defer if (!committed) if (spec) |x| x.destroy(self.a);
        // Every string that may hold a value, the token or the cwd is zeroed.
        var scratch: spawn_env.Scratch = .{ .a = self.a };
        defer scratch.deinit();
        // The first filesystem access.
        const cwd: ?[:0]const u8 = if (syntax.cwd) |dir|
            (try self.resolveCwd(c, &scratch, dir)) orelse return
        else
            null;

        // Preparation; every allocation and event precedes fork/exec.
        const maybe_w: ?*Workspace = if (outside)
            null
        else
            existing orelse try self.a.create(Workspace);

        defer if (!committed and made) self.a.destroy(maybe_w.?);
        const wid: ?[]const u8 = if (outside)
            null
        else if (existing) |x|
            x.id
        else
            try self.allocateId('w', &self.next_workspace);

        defer if (!committed and made) self.a.free(wid.?);
        const number: u32 = if (outside)
            0
        else if (existing) |x|
            x.number
        else
            place.number orelse self.lowestNumber(session_.?, &.{}) orelse return error.Overflow;

        const owned_name = if (outside)
            ""
        else if (existing) |x|
            x.name
        else
            try self.a.dupe(u8, name);

        defer if (!committed and made) self.a.free(owned_name);
        if (existing != null and target != .placed and existing.?.revision == proto.events.max_seq)
            return error.Overflow;
        const pane_ = try stream.Pane.create(
            self.a,
            id_,
            .{ .cols = @intCast(cols), .rows = @intCast(rows) },
            self.streams.config,
        );

        defer if (!committed) pane_.destroy();
        const p = try self.a.create(Pane);
        defer if (!committed) self.a.destroy(p);
        const record_id = try self.a.dupe(u8, id_);
        defer if (!committed) self.a.free(record_id);
        // Derived once from the argv[0] that is executed.
        const argv0_label = spawn_env.argv0Label(argv[0].string);
        const owned_argv0: ?[]const u8 = if (argv0_label) |l| try self.a.dupe(u8, l) else null;
        defer if (!committed) if (owned_argv0) |x| self.a.free(x);
        // A stashed pane leaves the tree as it is and owns its slot.
        var slot: ?*layout.Slot = null;
        defer if (!committed) if (slot) |x| stash.free(self.a, x);
        if (target == .stashed) {
            if (archive) |old| {
                if (old.slot) |x| slot = try stash.own(self.a, x.*);
            } else if (target.stashed.beside) |x| {
                slot = try stash.own(
                    self.a,
                    .{
                        .first = x.id,
                        .last = x.id,
                        .axis = place.axis orelse std.meta.stringToEnum(
                            layout.Axis,
                            c.str("axis").?,
                        ).?,
                        .before = false,
                        .ratio = ratioParam(c),
                    },
                );
            }
        }

        const nodes: []Node = switch (target) {
            .placed, .stashed => if (existing) |w| w.nodes else try self.a.alloc(Node, 0),
            .replace_archive => |old| try layout.replace(
                self.a,
                maybe_w.?.nodes,
                old.id,
                record_id,
            ),
            .split => |old| try layout.editSplit(
                self.a,
                maybe_w.?.nodes,
                old.id,
                .{
                    .kind = .pane,
                    .pane = record_id,
                    .axis = place.axis orelse std.meta.stringToEnum(layout.Axis, c.str("axis").?).?,
                    .ratio = ratioParam(c),
                },
                PaneSizes{ .product = self },
            ),
            .apply => |x| if (existing != null)
                try layout.wrap(self.a, maybe_w.?.nodes, x.at, record_id, x.axis, false, x.ratio)
            else
                try self.a.dupe(Node, &.{.{ .kind = .pane, .pane = record_id }}),
            .new_workspace, .first_tile => try self.a.dupe(
                Node,
                &.{.{ .kind = .pane, .pane = record_id }},
            ),
        };

        defer if (!committed and target.tiled()) self.a.free(nodes);
        var principal_buf: [24]u8 = undefined;
        const principal = g.name(issued.principal, &principal_buf);
        const built = try spawn_env.build(
            &scratch,
            base.*,
            self.streams.image_bytes > 0,
            if (session_) |x| x.env else &.{},
            syntax.request,
            .{
                .token = issued.token,
                .principal = principal,
                .pane = id_,
                .socket = self.socket,
                .run = if (run) |r| r.id else "",
            },
            cwd,
        );

        const exe = if (eq(u8, program, own_program)) std.mem.span(try selfExe(a)) else program;
        const candidates = try spawn_env.candidates(&scratch, exe, built.path);
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        try self.stageSpawn(&batch, a, how, place, .{
            .pane = id_,
            .session = sid,
            .workspace = wid,
            .made = made,
            .name = name,
            .number = number,
            .revision = if (existing) |w| w.revision else 0,
            .nodes = nodes,
            .tags = tags.items.items,
            .argv0 = argv0_label,
        });

        // The run, its pane and its key binding commit together.
        // A run's record and key are the caller's, even when its pane is
        // a launch parent's screen's.
        const record: ?*runs_mod.Run = if (run) |r|
            try self.runs.prepare(
                self.a,
                r,
                c.conn.identity.principal,
                id_,
                wid.?,
                sid.?,
                principal,
            )
        else
            null;

        defer if (!committed) if (record) |r| self.runs.discard(self.a, r);
        if (record) |r| try batch.append(
            try resourceName(a, "run", r.id),
            "run.started",
            .{ .run = r.id, .pane = id_ },
        );

        // The pane's principal is announced with the pane. It
        // takes its creator's expiry (also set again once the process is known).
        self.registry.entries.items[
            @intCast(
                issued.principal,
            )
        ].expires = self.registry.get(who.principal).?.expires;

        try principal_events.appendCreated(&batch, a, self.registry, issued.principal);
        try batch.reserve();
        if (seam.fails("prepare")) return self.spawnUnavailable(c, "resource");
        try pane_.setTerminfo(built.term);
        var prepared = Pty.prepare(
            .{
                .candidates = candidates,
                .argv = syntax.args.ptr,
                .env = built.envp,
                .cwd = if (cwd) |d| d.ptr else null,
            },
            pane_.vt.size(),
        ) catch return self.spawnUnavailable(c, "resource");

        var started = false;
        defer if (!started) prepared.abort();
        // The reader thread reads the master from here on; abort joins it.
        const wake = self.streams.readerWake() catch return self.spawnUnavailable(c, "resource");
        prepared.pty.startReader(self.a, wake) catch |err| {
            if (err == error.OutOfMemory) return err;
            return self.spawnUnavailable(c, "resource");
        };

        // Adopt while the child waits at its start barrier: from here only
        // Leaders waits on it, and a failed spawn hands it to discardLeader.
        if (seam.fails("adopt")) return self.spawnUnavailable(c, "resource");

        const leader = self.leaders.adopt(prepared.pty.pid) catch |err| {
            if (err == error.OutOfMemory) return err;
            return self.spawnUnavailable(c, "resource");
        };

        prepared.pty.supervised = true;
        defer if (!committed) self.discardLeader(leader);
        seam.spawned(program, prepared.pty.pid);
        if (seam.fails("stat")) return self.spawnUnavailable(c, "other");
        const root = proto.process.stat(
            prepared.pty.pid,
        ) catch return self.spawnUnavailable(c, "other");

        self.registry.entries.items[@intCast(issued.principal)].root = root.ref;
        self.registry.entries.items[
            @intCast(
                issued.principal,
            )
        ].expires = self.registry.get(who.principal).?.expires;

        if (seam.fails("start")) return self.spawnUnavailable(c, "other");
        // Before the barrier is released a closed connection
        // rolls the start back; after it the start completes normally.
        if (run != null) {
            seam.runBarrier(c.conn);
            if (c.conn.closing)
                return c.fail("cancelled", "request cancelled before the program started", null);
        }

        pane_.pty = prepared.start() catch |err| {
            const failure = prepared.failure orelse return self.spawnUnavailable(
                c,
                if (err == error.ExecFailed) "other" else "resource",
            );
            return switch (failure.phase) {
                .cwd => self.cwdUnavailable(c, spawn_env.chdirReason(failure.errno)),
                .exec => self.spawnUnavailable(c, spawn_env.execReason(failure.errno)),
            };
        };

        started = true;
        try self.answerSpawn(c, how, place, .{
            .pane = id_,
            .workspace = wid,
            .session = sid,
            .number = number,
            .principal = principal,
            .pid = pane_.pty.?.pid,
        });

        if (made) {
            maybe_w.?.* = .{
                .id = wid.?,
                .name = owned_name,
                .session = session_.?,
                .owner = creator,
                .nodes = nodes,
                .number = number,
            };
            self.workspaces.appendAssumeCapacity(maybe_w.?);
        } else if (target.tiled()) {
            self.a.free(maybe_w.?.nodes);
            maybe_w.?.nodes = nodes;
            maybe_w.?.revision += 1;
        }

        p.* = .{
            .id = record_id,
            .workspace = maybe_w,
            .owner = creator,
            .principal = issued.principal,
            .pane = pane_,
            .argv0 = owned_argv0,
            .observation = Observation.init(self.a, self.events, record_id),
            .leader = leader,
            .run = record,
            .on_exit = on_exit,
            .tags = tags,
            .layer = target.layer(),
            .stash_order = self.spawnStashOrder(how),
            .float = place.float,
            .slot = slot,
            .spec = spec,
        };

        slot = null;
        self.last_stash = @max(self.last_stash, p.stash_order);
        // A stashed float's relaunch owns its geometry too.
        place.float = null;
        if (target == .placed) self.floats.next_z = @max(self.floats.next_z, p.float.?.z);
        if (place.ticket) |t| screens_mod.consume(self, t);
        pane_.observers = p.observation.callbacks();
        pane_.reset_observer = Observation.reset;
        self.panes.appendAssumeCapacity(p);
        self.streams.panes.appendAssumeCapacity(pane_);
        // The archive's streams close with pane_removed; its ID is never reused.
        if (archive) |old| self.retirePane(old);
        batch.commit();
        committed = true;
        // A kept pane had a principal of its own; an archive has none.
        if (kept)
            self.registry.revoke(
                .{ .principal = g.owner },
                archive.?.principal,
                g.nowSeconds(),
            ) catch {};

        if (record) |r| {
            self.runs.commit(r, run.?, pane_.pty.?.pid, pane_.vt.rows().epoch, self.leaders.now());
            seam.runCommitted(conn);
        }
    }

    /// Issue the new pane's principal under `who`, with the grants the call
    /// gives, else `grants.interactive` for the owner's pane. A launchpad's
    /// pane gets its screen's grants, and only those the popup holds
    /// itself. Null once the call has been answered.
    fn issuePrincipal(
        self: *Product,
        c: *proto.Call,
        who: g.Identity,
        launchpad: ?*Pane,
        target: Target,
        place: *const floats.Place,
        sid: ?[]const u8,
        id_: []const u8,
    ) !?g.Issued {
        const a = c.arena();
        var gs: ?[]g.Grant = null;
        if (json.get(c.params, "grants")) |v| {
            gs = try a.alloc(g.Grant, v.array.items.len);
            for (v.array.items, gs.?) |item, *entry| entry.* = .{
                .right = std.meta.stringToEnum(g.Right, json.str(item, "right").?).?,
                .scope = json.str(item, "scope").?,
            };
            // A popup's grants may name its own session and screen (a
            // global popup's: the screen it opens on).
            if (target.layer() == .popup)
                if (if (place.float.?.screen) |x| x.id else place.shown_on) |screen| {
                    gs = try popupScopes(a, gs.?, sid, screen);
                };
        } else if (who.principal == g.owner) {
            // The owner's pane gets `grants.interactive`, its `{session}`
            // the pane's own (a drawer's: the drawer's session).
            gs = try withSession(a, self.registry.interactiveGrants(), sid);
        }

        // Launching never widens what the popup can do.
        if (launchpad) |x| {
            if (json.get(c.params, "grants") != null) {
                try c.fail(
                    "denied.delegation",
                    "a pane a launchpad popup opens gets its screen's grants; grants cannot be " ++
                        "given",
                    .{ .param = "grants" },
                );
                return null;
            }
            const given = gs orelse if (who.principal == g.owner)
                self.registry.interactiveGrants()
            else
                self.registry.get(who.principal).?.grants;
            if (self.registry.isolated())
                for (given) |grant| if (!floats.launchpadHolds(self, c.conn.identity, x, grant)) {
                    try c.fail(
                        "denied.delegation",
                        "the launchpad popup does not hold a grant its pane would get",
                        .{ .right = @tagName(grant.right), .scope = grant.scope },
                    );
                    return null;
                };
        }

        return self.registry.issueChild(
            who,
            .{ .kind = .pane, .pane = id_, .grants = gs },
            g.nowSeconds(),
        ) catch |err| {
            if (err == error.OutOfMemory) return err;
            try fail(c, "denied.delegation");
            return null;
        };
    }

    /// A spawn call's checked argv, program, cwd and environment request.
    const Syntax = struct {
        argv: []const Value,
        args: [:null]?[*:0]const u8,
        /// The search name; argv is passed to the program as given.
        program: []const u8,
        cwd: ?[]const u8,
        request: spawn_env.Request,
    };

    /// The cwd syntax messages by reason (else "NUL in cwd").
    const cwd_messages = std.StaticStringMap([]const u8).initComptime(.{
        .{ "relative", "cwd must be an absolute path" },
        .{ "size", "cwd too long" },
    });

    /// Syntax of argv, cwd, env / env_unset and the restore spec, in that
    /// order. Null once the call has been answered.
    fn checkSyntax(self: *Product, c: *proto.Call) !?Syntax {
        const a = c.arena();
        const argv = c.list("argv");
        if (argv.len == 0 or argv[0].string.len == 0) {
            try c.fail("invalid_params.argv", "empty argv", .{ .param = "argv" });
            return null;
        }

        const args = try a.allocSentinel(?[*:0]const u8, argv.len, null);
        for (argv, args) |v, *arg| {
            if (std.mem.indexOfScalar(u8, v.string, 0) != null) {
                try c.fail("invalid_params.argv", "NUL in argv", .{ .param = "argv" });
                return null;
            }
            arg.* = (try a.dupeSentinel(u8, v.string, 0)).ptr;
        }

        const program: []const u8 = c.str("program") orelse argv[0].string;

        if (program.len == 0) {
            try c.fail("invalid_params.argv", "empty program", .{ .param = "program" });
            return null;
        }
        if (std.mem.indexOfScalar(u8, program, 0) != null) {
            try c.fail("invalid_params.argv", "NUL in program", .{ .param = "program" });
            return null;
        }

        // Read before the call is answered.
        const cwd: ?[]const u8 = c.str("cwd");
        if (cwd) |dir| if (spawn_check.checkCwd(dir)) |reason| {
            const message = cwd_messages.get(reason) orelse "NUL in cwd";
            try c.fail("invalid_params.cwd", message, .{ .param = "cwd", .reason = reason });
            return null;
        };

        const request = spawn_env.Request.from(c.params);
        if (try spawn_env.check(a, request)) |f| {
            try self.envInvalid(c, f);
            return null;
        }
        if (try recovery_spec.check(a, c.params)) |f| {
            try self.envInvalid(c, f);
            return null;
        }

        return .{ .argv = argv, .args = args, .program = program, .cwd = cwd, .request = request };
    }

    /// What a spawn's events say about the new pane and its workspace.
    const Staged = struct {
        pane: []const u8,
        session: ?[]const u8,
        workspace: ?[]const u8,
        /// The workspace is new.
        made: bool,
        name: []const u8,
        number: u32,
        /// The workspace's revision before this spawn.
        revision: u64,
        nodes: []Node,
        tags: []const Tag,
        argv0: ?[]const u8,
    };

    /// The `stash_order` of the pane `how` starts, 0 when it is not stashed.
    /// A relaunched archive keeps its own.
    fn spawnStashOrder(self: *const Product, how: Spawn) u64 {
        if (how.target != .stashed) return 0;
        return if (how.archive) |old| old.stash_order else self.last_stash + 1;
    }

    /// Stage a spawn's events in order: a new workspace, a relaunched
    /// archive's removal, the pane, then the layout it changed.
    fn stageSpawn(
        self: *Product,
        batch: *Batch,
        a: std.mem.Allocator,
        how: Spawn,
        place: *const floats.Place,
        x: Staged,
    ) !void {
        if (x.made)
            try batch.append(
                try resourceName(a, "workspace", x.workspace.?),
                "workspace.created",
                .{
                    .workspace = x.workspace.?,
                    .session = x.session.?,
                    .name = x.name,
                    .number = x.number,
                    .revision = @as(u64, 1),
                    .nodes = x.nodes,
                },
            );

        if (how.archive) |old| try self.paneRemovalEvents(batch, a, old);
        const resource = try resourceName(a, "pane", x.pane);
        switch (how.target) {
            .placed => |to| {
                const f = place.float.?;
                try batch.append(
                    resource,
                    "pane.created",
                    .{
                        .pane = x.pane,
                        .session = x.session,
                        .layer = @tagName(to.layer),
                        .workspace = x.workspace,
                        .float = try f.wire(a),
                        .screen = if (f.screen) |s| s.id else place.shown_on,
                        .anchor = f.anchor,
                        .scope = if (f.global) @as(?[]const u8, "global") else null,
                        .drawer = f.drawerWire(),
                        .tags = x.tags,
                        .argv0 = x.argv0,
                    },
                );
            },
            .stashed => try batch.append(
                resource,
                "pane.created",
                .{
                    .pane = x.pane,
                    .session = x.session,
                    .workspace = x.workspace,
                    .stashed = true,
                    .stash_order = self.spawnStashOrder(how),
                    .layer = if (place.float != null) @as(?[]const u8, "float") else null,
                    .float = if (place.float) |f| try f.wire(a) else null,
                    .tags = x.tags,
                    .argv0 = x.argv0,
                },
            ),
            else => try batch.append(
                resource,
                "pane.created",
                .{ .pane = x.pane, .session = x.session, .tags = x.tags, .argv0 = x.argv0 },
            ),
        }

        if (!x.made and how.target.tiled())
            try batch.append(
                try resourceName(a, "workspace", x.workspace.?),
                "workspace.layout_changed",
                .{
                    .workspace = x.workspace.?,
                    .session = x.session.?,
                    .revision = x.revision + 1,
                    .nodes = x.nodes,
                },
            );
    }

    /// What a started pane's reply carries.
    const Started = struct {
        pane: []const u8,
        workspace: ?[]const u8,
        session: ?[]const u8,
        number: u32,
        principal: []const u8,
        pid: std.c.pid_t,
    };

    /// Answer a started spawn: a run's sized reply, the new ID for a call
    /// answered elsewhere, else the pane, with its layer for `pane.open`
    /// and its number for `workspace.create`.
    fn answerSpawn(
        self: *Product,
        c: *proto.Call,
        how: Spawn,
        place: *const floats.Place,
        x: Started,
    ) !void {
        if (how.run) |r| return runs_mod.sized(
            c,
            .{
                .run = r.id,
                .source = self.events.source,
                .key = r.key,
                .pane = x.pane,
                .workspace = x.workspace,
                .session = x.session,
                .principal = x.principal,
                .pid = @as(i64, x.pid),
                .reused = false,
            },
        );

        if (how.created) |out| {
            out.* = try c.arena().dupe(u8, x.pane);
            return;
        }

        if (place.report_layer) {
            const layer: []const u8 = if (place.float != null) "float" else "tile";
            return c.ok(
                .{
                    .pane = x.pane,
                    .workspace = x.workspace,
                    .session = x.session,
                    .principal = x.principal,
                    .pid = x.pid,
                    .layer = layer,
                    .stashed = if (how.target == .stashed) @as(?bool, true) else null,
                },
            );
        }

        if (eq(u8, c.verb.name, "workspace.create"))
            return c.ok(
                .{
                    .pane = x.pane,
                    .workspace = x.workspace,
                    .session = x.session,
                    .number = x.number,
                    .principal = x.principal,
                    .pid = x.pid,
                },
            );

        return c.ok(
            .{
                .pane = x.pane,
                .workspace = x.workspace,
                .session = x.session,
                .principal = x.principal,
                .pid = x.pid,
            },
        );
    }

    fn copyTags(a: std.mem.Allocator, from: *const Tags) !Tags {
        var out: Tags = .{};
        errdefer out.deinit(a);
        for (from.items.items) |t| try out.put(a, t.key, t.value);
        return out;
    }

    pub fn tick(self: *Product) !void {
        const clock = self.leaders.now();
        for (self.panes.items) |p| if (!p.removed) {
            if (p.observation.failed) return error.ObservationFailed;
            // A command start or finish makes the title stale.
            const commanded = p.observation.command_epoch != p.fg.command_epoch;
            if (commanded) {
                p.fg.command_epoch = p.observation.command_epoch;
                p.fg.title_current = false;
            }
            const output = p.last_output != p.pane.ring.head;
            // The title waits for a sample, so a process change its program
            // caused is published first; both are rate-bounded together.
            var title_ready = true;
            if (p.pane.status == null) if (p.pane.pty) |pty| {
                const last = p.fg.sampled_ms orelse std.math.minInt(i32);
                if (foreground.due(output or commanded, last, clock)) {
                    try self.sampleForeground(p, pty.fd);
                    p.fg.sampled_ms = clock;
                } else title_ready = false;
            };
            if (output and title_ready) {
                const title = try p.pane.vt.title();
                if (!eq(u8, p.title, title)) {
                    const owned = try self.a.dupe(u8, title);
                    errdefer self.a.free(owned);
                    var scratch = std.heap.ArenaAllocator.init(self.a);
                    defer scratch.deinit();
                    try self.events.append(
                        try resourceName(scratch.allocator(), "pane", p.id),
                        "pane.title_changed",
                        .{ .pane = p.id, .title = title },
                    );
                    if (p.title.len > 0) self.a.free(p.title);
                    if (owned.len == 0) self.a.free(owned);
                    p.title = if (owned.len > 0) owned else "";
                    p.fg.title_current = p.title.len > 0;
                }
                p.last_output = p.pane.ring.head;
            }
            p.pane.setFocused(screens_mod.paneFocused(self, p.id));
            try attention.observe(self, p);
            try @import("clipboard.zig").observe(self, p);
            if (!p.exit_published and p.pane.status != null) try self.publishExit(p);
        };

        // on_exit removal follows pane.exited in a later commit.
        try self.removeExited();
        try self.removeUnseen();
        // Exits are committed before any termination response depends on them.
        self.advance();
        try self.runDeadlines();
        const now = self.leaders.now();
        self.runs.serve(self.events.source, now);
        try self.runs.evict(self.a, self.events, now);
        self.sweepRecords();
        try self.tickPresentation();
        try sessions_mod.tick(self);
        keys_registry.tick(self);
        screens_mod.tick(self);
        try floats.tick(self);
    }

    /// Status rules, notification rules and both kinds of exec runs, then
    /// expiry: notifications and segments past their TTL. Once per reactor
    /// turn.
    pub fn tickPresentation(self: *Product) !void {
        try status_rules.tick(self);
        try notify_on.tick(self);
        try status_exec.tick(self);
        notify_exec.tick(self);
        notify.tick(self);
        segments.tick(self);
    }

    /// Any live pane (tiled, float or popup) in `w`.
    fn workspaceHasPanes(self: *Product, w: *Workspace) bool {
        for (self.panes.items) |p| if (!p.removed and p.workspace == w) return true;
        return false;
    }

    /// SIGHUP with 2000 ms grace and no waiting request (a popup whose
    /// screen detached); `now` sends SIGKILL instead (a replaced or
    /// cleared drawer goes at once).
    pub fn hangUp(self: *Product, p: *Pane, now_: bool) !void {
        var scratch = std.heap.ArenaAllocator.init(self.a);
        defer scratch.deinit();
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        const starts = !p.pane.terminating;
        if (starts) try self.terminatingEvents(
            &batch,
            scratch.allocator(),
            p,
            if (now_) "SIGKILL" else "SIGHUP",
            .removal,
        );
        try batch.reserve();
        switch (try self.leaders.terminate(
            p.leader.?,
            if (now_)
                .{ .signal = .KILL, .deadline = self.leaders.now() }
            else
                .{ .signal = .HUP, .deadline = self.leaders.now() + 2000 },
        )) {
            .already_exited => {},
            .started => |id| {
                _ = self.leaders.cancel(id);
                self.startedTerminating(p, .removal);
                batch.commit();
            },
            .joined => |id| _ = self.leaders.cancel(id),
        }
    }

    /// The stream server's hook for every closed connection
    /// (`bind = connection`).
    pub fn connectionClosed(ctx: *anyopaque, conn: *proto.Connection) void {
        const self: *Product = @ptrCast(@alignCast(ctx));
        segments.closed(self, conn);
        keys_registry.closed(self, conn);
        screens_mod.closed(self, conn);
        floats.closed(self, conn);
    }

    fn attentionValue(p: *const Pane) ?struct {
        level: []const u8,
        reason: []const u8,
        revision: u64,
    } {
        if (p.attention.level == .none) return null;
        return .{
            .level = @tagName(p.attention.level),
            .reason = p.attention.reason,
            .revision = p.attention.revision,
        };
    }

    /// A run's `deadline`: SIGHUP with 2000 ms grace, measured on the
    /// monotonic clock from commit; no request waits on it.
    fn runDeadlines(self: *Product) !void {
        const now = self.leaders.now();
        for (self.panes.items) |p| if (p.run) |r| if (r.state == .running) if (r.deadline) |d|
            if (now >= d and !p.removed and p.pane.status == null) {
                var scratch = std.heap.ArenaAllocator.init(self.a);
                defer scratch.deinit();
                var batch = try Batch.init(self.events);
                defer batch.deinit();
                const starts = !p.pane.terminating;
                if (starts)
                    try self.terminatingEvents(&batch, scratch.allocator(), p, "SIGHUP", .deadline);
                try batch.reserve();
                switch (try self.leaders.terminate(
                    p.leader.?,
                    .{ .signal = .HUP, .deadline = now + 2000 },
                )) {
                    .already_exited => {},
                    .started => |id| {
                        _ = self.leaders.cancel(id);
                        self.startedTerminating(p, .deadline);
                        batch.commit();
                    },
                    .joined => |id| _ = self.leaders.cancel(id),
                }
            };
    }

    /// Whether an exited pane is due for on_exit removal: published
    /// exit, live record, not a run or an archive, and not covered by an
    /// termination request (that request removes or keeps it itself).
    fn exitRemovable(self: *Product, p: *Pane) bool {
        // A removed record's stream pane may already be freed.
        if (p.removed or !p.exit_published) return false;
        const orphan = if (p.float) |f| f.orphaned else false;
        const due = if (p.pane.status) |st| exitRemoves(p.on_exit, st) else false;
        return (due or orphan) and p.run == null and p.archive == null and
            !p.sealedUp() and !self.inOp(p);
    }

    fn removeExited(self: *Product) !void {
        if (self.shutting_down or self.lifecycle.stopping()) return;
        var i: usize = 0;
        while (i < self.panes.items.len) : (i += 1) {
            const p = self.panes.items[i];
            if (self.exitRemovable(p)) try self.cascade(p);
        }
    }

    /// `cascade` of a drawer or global popup: only the pane goes.
    fn cascadeOutside(self: *Product, p: *Pane) !void {
        var scratch = std.heap.ArenaAllocator.init(self.a);
        defer scratch.deinit();
        const a = scratch.allocator();
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        if (p.observation.records.len > 0)
            try batch.append(
                try resourceName(a, "pane", p.id),
                "program.status_changed",
                .{ .pane = p.id, .reason = "pane_removed", .records = p.observation.records[0..0] },
            );
        try batch.append(
            try resourceName(a, "pane", p.id),
            "pane.removed",
            .{ .pane = p.id, .reason = "on_exit" },
        );
        try batch.reserve();
        self.retirePane(p);
        batch.commit();
        self.registry.revoke(.{ .principal = g.owner }, p.principal, g.nowSeconds()) catch {};
    }

    /// One commit: the pane (`pane.removed` reason on_exit), its workspace if
    /// that leaves it empty, no screen shows it and the session has another
    /// (`workspace.removed` reason empty, else `workspace.layout_changed`),
    /// then an on_empty=remove session left without panes, with its empty
    /// workspaces (`session.removed` reason empty). The last session's
    /// removal is an explicit removal for the server lifecycle.
    fn cascade(self: *Product, p: *Pane) !void {
        var scratch = std.heap.ArenaAllocator.init(self.a);
        defer scratch.deinit();
        const a = scratch.allocator();
        const w = p.workspace orelse return self.cascadeOutside(p);
        const s = w.session;
        const tiled = p.layer == .tile;
        if (tiled and w.revision == proto.events.max_seq) return error.Overflow;
        const nodes = if (tiled) try layout.edit(self.a, w.nodes, p.id, null) else w.nodes;
        var committed = false;
        defer if (!committed and tiled) self.a.free(nodes);
        // Floats and popups keep a workspace like tiled panes.
        const workspace_empty = nodes.len == 0 and for (self.panes.items) |x| {
            if (x != p and !x.removed and x.workspace == w) break false;
        } else true;

        // The session's last pane ends an on_empty=remove session; else an
        // empty workspace stays while a screen shows it or it is the
        // session's last.
        const session_empty = workspace_empty and self.sessionEnds(s, &.{}, p);

        const workspace_gone = session_empty or
            (workspace_empty and !screens_mod.shown(self, w) and self.workspacesLeft(s, &.{w}));
        var batch = try Batch.init(self.events);
        defer batch.deinit();
        if (p.observation.records.len > 0)
            try batch.append(
                try resourceName(a, "pane", p.id),
                "program.status_changed",
                .{ .pane = p.id, .reason = "pane_removed", .records = p.observation.records[0..0] },
            );

        try batch.append(
            try resourceName(a, "pane", p.id),
            "pane.removed",
            .{ .pane = p.id, .reason = "on_exit" },
        );

        if (session_empty) {
            try self.endWorkspaces(&batch, a, s, &.{});
        } else if (workspace_gone) {
            try batch.append(
                try resourceName(a, "workspace", w.id),
                "workspace.removed",
                .{ .workspace = w.id, .session = s.id, .reason = "empty" },
            );
        } else if (tiled)
            try batch.append(
                try resourceName(a, "workspace", w.id),
                "workspace.layout_changed",
                .{ .workspace = w.id, .session = s.id, .revision = w.revision + 1, .nodes = nodes },
            );

        if (session_empty)
            try batch.append(
                try resourceName(a, "session", s.id),
                "session.removed",
                .{ .session = s.id, .reason = "empty" },
            );

        try batch.reserve();
        // From here nothing fails.
        if (tiled) {
            self.a.free(w.nodes);
            w.nodes = nodes;
            w.revision += 1;
        }

        committed = true;
        self.retirePane(p);
        if (workspace_gone) w.removed = true;
        if (session_empty) self.endSession(s);
        batch.commit();
        if (session_empty) self.lifecycle.removed(self.liveSessions());
        self.registry.revoke(.{ .principal = g.owner }, p.principal, g.nowSeconds()) catch {};
    }

    /// Read the foreground group; read its name only when the
    /// group changed; publish `pane.process_changed` when the name changed.
    fn sampleForeground(self: *Product, p: *Pane, fd: std.c.fd_t) !void {
        // No foreground group: the session leader is gone and its exit is not
        // reaped yet. `pane.exited` follows and implies no `process`.
        const pgid = foreground.group(fd) orelse return;
        if (pgid == p.fg.pgid) return;
        var buf: [256]u8 = undefined;
        const next = foreground.name(pgid, &buf);
        const old = p.fg.process();
        // A new group whose leader still has the old name may be a shell's
        // child between fork and exec. Its group is not remembered, so the
        // next sample reads the name again instead of keeping the shell's.
        if ((old == null and next == null) or
            (old != null and next != null and eq(u8, old.?, next.?))) return;
        p.fg.pgid = pgid;
        var scratch = std.heap.ArenaAllocator.init(self.a);
        defer scratch.deinit();
        try self.events.append(
            try resourceName(scratch.allocator(), "pane", p.id),
            "pane.process_changed",
            .{ .pane = p.id, .process = next },
        );
        p.fg.set(next);
        p.fg.title_current = false;
    }

    fn publishExit(self: *Product, p: *Pane) !void {
        const status = p.pane.status.?;
        var scratch = std.heap.ArenaAllocator.init(self.a);
        defer scratch.deinit();
        try p.observation.finish("pane_exit", null);
        try p.observation.cleanup("process_exit", false);
        try self.events.append(
            try resourceName(scratch.allocator(), "pane", p.id),
            "pane.exited",
            .{ .pane = p.id, .exit_code = if (status == .code) @as(?u8, status.code) else null },
        );
        p.exit_published = true;
        // Whether a screen showed it as it exited: `unseen` rules read this
        // once the pane is removed.
        p.exit_seen = notify.looking(self, p.id);
        // `pane.exited` implies no `process`; no event follows.
        p.fg.set(null);
        p.fg.pgid = 0;
        // `run.completed` follows `pane.exited` in this turn.
        if (p.run) |r| try self.runs.complete(
            self.a,
            r,
            p.pane.vt,
            p.pane.ring.head,
            self.leaders.now(),
            self.events,
        );
    }

    fn retained(self: *Product, kind: []const u8, id: []const u8) bool {
        var buf: [64]u8 = undefined;
        const name = std.fmt.bufPrint(&buf, "{s}:{s}", .{ kind, id }) catch return true;
        for (self.events.entries.items[self.events.head..]) |e| if (eq(
            u8,
            e.resource,
            name,
        )) return true;
        return false;
    }

    /// Removed resources stay as frozen authorization records
    /// while a retained event refers to them; free them once none does.
    fn sweepRecords(self: *Product) void {
        const low = self.events.low();
        if (low == self.records_low) return;
        self.records_low = low;
        self.runs.sweep(self.a, self.events);
        var i: usize = 0;
        while (i < self.panes.items.len) {
            const p = self.panes.items[i];
            // A run record (or its tombstone) keeps its pane's frozen
            // authorization data.
            if (p.removed and
                !self.retained("pane", p.id) and
                !self.inOp(p) and
                !self.runs.references(p.id))
            {
                _ = self.panes.orderedRemove(i);
                p.destroy(self.a);
            } else i += 1;
        }

        i = 0;
        while (i < self.workspaces.items.len) {
            const w = self.workspaces.items[i];
            const used = for (self.panes.items) |p| {
                if (p.workspace == w) break true;
            } else false;
            if (w.removed and
                !used and
                !self.retained("workspace", w.id) and
                !self.inOpWorkspace(w) and
                !self.screens.refsWorkspace(w))
            {
                _ = self.workspaces.orderedRemove(i);
                w.destroy(self.a);
            } else i += 1;
        }

        i = 0;
        while (i < self.sessions.items.len) {
            const x = self.sessions.items[i];
            const used = for (self.workspaces.items) |w| {
                if (w.session == x) break true;
            } else false;
            const op_ref = for (self.ops.items) |op| {
                if (op.session == x) break true;
            } else false;
            if (x.removed and
                !used and
                !op_ref and
                !self.retained("session", x.id) and
                !self.screens.refsSession(x))
            {
                _ = self.sessions.orderedRemove(i);
                x.destroy(self.a);
            } else i += 1;
        }
    }

    pub fn inOp(self: *Product, p: *Pane) bool {
        for (self.ops.items) |op| for (op.panes) |q| if (q == p) return true;
        return false;
    }

    pub fn inOpWorkspace(self: *Product, w: *Workspace) bool {
        for (self.ops.items) |op| for (op.workspaces) |x| if (x == w) return true;
        return false;
    }

    pub fn capture(self: *Product, a: std.mem.Allocator) anyerror![]const proto.events.Entity {
        var out: std.ArrayList(proto.events.Entity) = .empty;
        for (self.sessions.items) |s| if (!s.removed) try out.append(
            a,
            .{
                .resource = try resourceName(a, "session", s.id),
                .entity_type = "session",
                .content = try omitNull(a, .{
                    .session = s.id,
                    .name = s.name,
                    .on_empty = if (s.on_empty == .remove) @as(?[]const u8, "remove") else null,
                    .tags = s.tags.items.items,
                    .env_names = try sessions_mod.envNames(a, s.env),
                    .attention = s.attention,
                }),
                .event_types = &.{
                    "session.created",
                    "session.removed",
                    "session.tags_changed",
                    "session.env_changed",
                    "session.renamed",
                    "session.attention_changed",
                },
            },
        );

        for (self.workspaces.items) |w| if (!w.removed) try out.append(
            a,
            .{
                .resource = try resourceName(a, "workspace", w.id),
                .entity_type = "workspace",
                .content = try omitNull(a, workspaceValue(w)),
                .event_types = &.{
                    "workspace.created",
                    "workspace.layout_changed",
                    "workspace.renamed",
                    "workspace.removed",
                },
            },
        );

        for (self.panes.items) |p| if (!p.removed) try out.append(
            a,
            .{
                .resource = try resourceName(a, "pane", p.id),
                .entity_type = "pane",
                .content = try omitNull(a, .{
                    .pane = p.id,
                    .session = p.sessionId(),
                    .title = p.title,
                    .argv0 = p.argv0,
                    .process = p.fg.process(),
                    .title_current = if (p.pane.status == null)
                        @as(?bool, p.fg.title_current)
                    else
                        null,
                    .exited = p.pane.status != null,
                    .exit_code = if (p.pane.status != null and
                        p.pane.status.? == .code) @as(
                        ?u8,
                        p.pane.status.?.code,
                    ) else null,
                    .terminating = if (p.pane.terminating)
                        @as(?bool, true)
                    else
                        null,
                    .on_exit = @tagName(
                        p.on_exit,
                    ),
                    .recovery = recovery.metadata(
                        p,
                    ),
                    .tags = p.tags.items.items,
                    .attention = attentionValue(
                        p,
                    ),
                    .layer = floats.wireLayer(p),
                    .stashed = if (p.layer == .stash)
                        @as(?bool, true)
                    else
                        null,
                    .stash_order = if (p.layer == .stash) @as(?u64, p.stash_order) else null,
                    .workspace = p.workspaceId(),
                    .float = if (p.float) |f|
                        try f.wire(a)
                    else
                        null,
                    .screen = if (p.float) |f|
                        (if (f.screen) |x| x.id else null)
                    else
                        null,
                    .anchor = if (p.float) |f|
                        f.anchor
                    else
                        null,
                    .scope = if (p.float) |f|
                        (if (f.global) @as(?[]const u8, "global") else null)
                    else
                        null,
                    .drawer = if (p.float) |f|
                        f.drawerWire()
                    else
                        null,
                }),
                .event_types = &.{
                    "pane.created",
                    "pane.terminating",
                    "pane.exited",
                    "pane.removed",
                    "pane.title_changed",
                    "pane.process_changed",
                    "pane.tags_changed",
                    "pane.attention_changed",
                    "pane.placed",
                    "pane.raised",
                    "pane.stashed",
                    "pane.shown",
                    "pane.moved",
                },
            },
        );

        for (self.panes.items) |p| if (!p.removed) try p.observation.appendSnapshot(a, &out);
        try self.runs.appendSnapshot(a, &out);
        try segments.appendSnapshot(self, a, &out);
        try notify.appendSnapshot(self, a, &out);
        try screens_mod.appendSnapshot(self, a, &out);
        try keys_registry.appendSnapshot(self, a, &out);
        return out.toOwnedSlice(a);
    }
};

test "resource creation allocation failures publish no ghosts, children or principals" {
    for ([_]bool{ false, true }) |with_process| {
        var completed = false;
        for (0..4096) |index| {
            if (try allocationTrial(index, with_process)) {
                completed = true;
                break;
            }
        }
        try std.testing.expect(completed);
    }
}

fn allocationTrial(index: usize, with_process: bool) !bool {
    const testing = std.testing;
    var fault = testing.FailingAllocator.init(testing.allocator, .{});
    const a = fault.allocator();
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.createWith(.{ .allocator = a });
    defer d.destroy();
    const conn = &d.owner;
    const registry = &d.registry;
    const events = &d.events;
    const product = &d.product;
    const server = &d.server;
    const dispatcher = &d.dispatcher;
    if (with_process)
        try dispatcher.message(conn, .{ .ndjson = "{\"id\":0,\"verb\":\"session.create\"}" });
    const high = events.high;
    conn.output.clearRetainingCapacity();
    fault.fail_index = fault.alloc_index + index;
    // The server's own launch environment is explicit, never a caller map.
    try dispatcher.message(
        conn,
        .{
            .ndjson = if (with_process)
                "{\"id\":1,\"verb\":\"workspace.create\",\"params\":{\"session\":\"s0\"," ++
                    "\"argv\":[\"true\"],\"cwd\":\"/\",\"env\":[{\"name\":\"A\"," ++
                    "\"value\":\"1\"}],\"env_unset\":[\"PATH\"]}}"
            else
                "{\"id\":1,\"verb\":\"session.create\"}",
        },
    );

    fault.fail_index = std.math.maxInt(usize);
    // A discarded child is killed and reaped without blocking the reactor.
    const deadline = monotonicMs() + 5000;
    while (product.discarded.items.len > 0 and monotonicMs() < deadline) try product.supervise();
    try testing.expectEqual(@as(usize, 0), product.discarded.items.len);
    const parsed = try std.json.parseFromSlice(Value, testing.allocator, conn.output.items, .{});
    defer parsed.deinit();
    const success = parsed.value.object.contains("ok");
    if (!success) {
        try testing.expectEqual(high, events.high);
        try testing.expectEqual(@as(usize, 0), product.workspaces.items.len);
        try testing.expectEqual(@as(usize, 0), product.panes.items.len);
        try testing.expectEqual(@as(usize, 0), server.panes.items.len);
        if (!with_process) try testing.expectEqual(@as(usize, 0), product.sessions.items.len);
        for (registry.entries.items[2..]) |entry| try testing.expect(entry.revoked);
    }

    return success;
}

test "a rolled-back spawn after the pane principal is issued publishes no principal event" {
    const testing = std.testing;
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.createWith(.{ .principal_events = true });
    defer d.destroy();
    const conn = &d.owner;
    const registry = &d.registry;
    const events = &d.events;
    const product = &d.product;
    const dispatcher = &d.dispatcher;
    try dispatcher.message(conn, .{ .ndjson = "{\"id\":0,\"verb\":\"session.create\"}" });
    const high = events.high;
    const principals = registry.entries.items.len;
    conn.output.clearRetainingCapacity();
    // The principal is issued before the program is looked up; the missing
    // program rolls the whole spawn back.
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":1,\"verb\":\"workspace.create\",\"params\":{\"session\":\"s0\"," ++
                "\"argv\":[\"/nonexistent/prog\"]}}",
        },
    );

    try testing.expect(std.mem.indexOf(u8, conn.output.items, "unavailable.spawn") != null);
    try testing.expectEqual(high, events.high);
    try testing.expect(registry.entries.items.len > principals);
    for (registry.entries.items[principals..]) |entry| try testing.expect(entry.revoked);
    // A spawn that succeeds announces the principal with the pane.
    conn.output.clearRetainingCapacity();
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":2,\"verb\":\"workspace.create\",\"params\":{\"session\":\"s0\"," ++
                "\"argv\":[\"true\"]}}",
        },
    );

    try testing.expect(std.mem.indexOf(u8, conn.output.items, "\"ok\"") != null);
    const last = events.entries.items[events.entries.items.len - 1];
    try testing.expectEqualStrings("principal.created", last.type);
    const deadline = monotonicMs() + 5000;
    while (product.discarded.items.len > 0 and monotonicMs() < deadline) try product.supervise();
}

test "frozen authorization records are freed once no retained event refers to them" {
    const testing = std.testing;
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.createWith(.{ .limits = .{ .count = 2 } });
    defer d.destroy();
    const conn = &d.owner;
    const product = &d.product;
    const dispatcher = &d.dispatcher;
    try dispatcher.message(conn, .{ .ndjson = "{\"id\":0,\"verb\":\"session.create\"}" });
    try dispatcher.message(
        conn,
        .{ .ndjson = "{\"id\":1,\"verb\":\"session.remove\",\"params\":{\"session\":\"s0\"}}" },
    );

    try product.tick();
    // Both of s0's events are retained: its record still resolves ownership.
    try testing.expectEqual(@as(usize, 1), product.removedRecords());
    try testing.expectEqual(g.owner, product.ownerOf(.{ .kind = "session", .id = "s0" }).?);
    // Two newer events push them out of retention; the record goes with them.
    try dispatcher.message(conn, .{ .ndjson = "{\"id\":2,\"verb\":\"session.create\"}" });
    try dispatcher.message(conn, .{ .ndjson = "{\"id\":3,\"verb\":\"session.create\"}" });
    try product.tick();
    try testing.expectEqual(@as(usize, 0), product.removedRecords());
    try testing.expect(product.ownerOf(.{ .kind = "session", .id = "s0" }) == null);
    try testing.expectEqual(@as(usize, 2), product.sessions.items.len);
}

test "pane.relaunch under allocation failure leaves the archive intact and leaks no child or principal" {
    var completed = false;
    for (0..4096) |index| {
        if (try relaunchTrial(index)) {
            completed = true;
            break;
        }
    }
    try std.testing.expect(completed);
}

fn relaunchTrial(index: usize) !bool {
    const testing = std.testing;
    var fault = testing.FailingAllocator.init(testing.allocator, .{});
    const a = fault.allocator();
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.createWith(.{ .allocator = a });
    defer d.destroy();
    const conn = &d.owner;
    const registry = &d.registry;
    const events = &d.events;
    const product = &d.product;
    const server = &d.server;
    const dispatcher = &d.dispatcher;
    try dispatcher.message(conn, .{ .ndjson = "{\"id\":0,\"verb\":\"session.create\"}" });
    // An archive as recovery.restore builds it: no PTY, leader or principal.
    const s = product.sessions.items[0];
    const w = try a.create(Workspace);
    w.* = .{
        .id = try product.allocateId('w', &product.next_workspace),
        .name = try a.dupe(u8, ""),
        .session = s,
        .owner = g.owner,
        .nodes = undefined,
        .number = 1,
    };

    const id = try product.allocateId('p', &server.next_pane);
    w.nodes = try a.dupe(Node, &.{.{ .kind = .pane, .pane = id }});
    try product.workspaces.append(a, w);
    const sp = try stream.Pane.create(a, id, .{ .cols = 30, .rows = 5 }, server.config);
    sp.status = .unknown;
    const ar = try a.create(recovery.Archive);
    ar.* = .{
        .checkpoint = @splat('c'),
        .previous_pane = try a.dupe(u8, "p9"),
        .process_state = .interrupted,
        .text = .omitted,
    };

    const x = try a.create(Pane);
    x.* = .{
        .id = id,
        .workspace = w,
        .owner = g.owner,
        .principal = g.unknown,
        .pane = sp,
        .archive = ar,
        .observation = Observation.init(a, events, id),
        .exit_published = true,
    };

    try product.panes.append(a, x);
    try server.panes.append(a, sp);
    const high = events.high;
    const principals = registry.entries.items.len;
    conn.output.clearRetainingCapacity();
    fault.fail_index = fault.alloc_index + index;
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":1,\"verb\":\"pane.relaunch\",\"params\":{\"pane\":\"p0\"," ++
                "\"argv\":[\"true\"],\"ack_orphans\":true}}",
        },
    );

    fault.fail_index = std.math.maxInt(usize);
    const deadline = monotonicMs() + 5000;
    while (product.discarded.items.len > 0 and monotonicMs() < deadline) try product.supervise();
    try testing.expectEqual(@as(usize, 0), product.discarded.items.len);
    const parsed = try std.json.parseFromSlice(Value, testing.allocator, conn.output.items, .{});
    defer parsed.deinit();
    if (!parsed.value.object.contains("ok")) {
        try testing.expectEqual(high, events.high);
        try testing.expect(!x.removed and x.archive != null and !sp.removed);
        try testing.expectEqual(@as(u64, 1), w.revision);
        try testing.expectEqualStrings("p0", w.nodes[0].pane.?);
        try testing.expectEqual(@as(usize, 1), product.panes.items.len);
        try testing.expectEqual(@as(usize, 1), server.panes.items.len);
        for (registry.entries.items[principals..]) |entry| try testing.expect(entry.revoked);
        return false;
    }

    // One commit: archive removal, the new pane, the layout, then the new pane's principal.
    try testing.expectEqual(high + 4, events.high);
    const tail = events.entries.items[events.entries.items.len - 4 ..];
    try testing.expectEqualStrings("pane.removed", tail[0].type);
    try testing.expectEqualStrings("pane.created", tail[1].type);
    try testing.expectEqualStrings("workspace.layout_changed", tail[2].type);
    try testing.expectEqualStrings("principal.created", tail[3].type);
    try testing.expect(x.removed and sp.removed);
    try testing.expectEqual(@as(u64, 2), w.revision);
    try testing.expectEqualStrings("p1", w.nodes[0].pane.?);
    const fresh = product.pane("p1").?;
    try testing.expect(fresh.archive == null and fresh.principal != g.unknown);
    try testing.expectEqual(@as(u16, 30), fresh.pane.vt.size().cols);
    // A retry names the removed archive; the new pane is not an archive.
    conn.output.clearRetainingCapacity();
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":2,\"verb\":\"pane.relaunch\",\"params\":{\"pane\":\"p0\"," ++
                "\"argv\":[\"true\"],\"ack_orphans\":true}}",
        },
    );

    try testing.expect(std.mem.indexOf(u8, conn.output.items, "not_found.pane") != null);
    conn.output.clearRetainingCapacity();
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":3,\"verb\":\"pane.relaunch\",\"params\":{\"pane\":\"p1\"," ++
                "\"argv\":[\"true\"],\"ack_orphans\":true}}",
        },
    );

    try testing.expect(std.mem.indexOf(u8, conn.output.items, "conflict.pane_running") != null);
    try testing.expectEqual(high + 4, events.high);
    return true;
}

test "keep_failed removes a pane only after a clean exit" {
    try std.testing.expect(exitRemoves(.keep_failed, .{ .code = 0 }));
    try std.testing.expect(!exitRemoves(.keep_failed, .{ .code = 1 }));
    try std.testing.expect(!exitRemoves(.keep_failed, .{ .signal = "SIGSEGV" }));
    try std.testing.expect(!exitRemoves(.keep_failed, .unknown));
    try std.testing.expect(exitRemoves(.remove, .{ .code = 1 }));
    try std.testing.expect(!exitRemoves(.keep, .{ .code = 0 }));
}

test "pane.relaunch restarts an exited kept pane in place with its tags" {
    const testing = std.testing;
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.create();
    defer d.destroy();
    const conn = &d.owner;
    const registry = &d.registry;
    const product = &d.product;
    const dispatcher = &d.dispatcher;
    try dispatcher.message(conn, .{ .ndjson = "{\"id\":0,\"verb\":\"session.create\"}" });
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":1,\"verb\":\"workspace.create\",\"params\":{\"session\":\"s0\"," ++
                "\"argv\":[\"true\"],\"cols\":40,\"rows\":6,\"restore\":\"relaunch\"," ++
                "\"restore_env\":[\"LANE\"],\"env\":[{\"name\":\"LANE\",\"value\":\"l1\"}]," ++
                "\"tags\":[{\"key\":\"agent\",\"value\":\"a1\"},{\"key\":\"mark\"," ++
                "\"value\":\"○\"}]}}",
        },
    );

    const old = product.pane("p0").?;
    try testing.expectEqualStrings("l1", old.spec.?.env[0].value);
    const old_principal = old.principal;
    // A live pane is not relaunched.
    conn.output.clearRetainingCapacity();
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":2,\"verb\":\"pane.relaunch\",\"params\":{\"pane\":\"p0\"," ++
                "\"argv\":[\"true\"]}}",
        },
    );

    try testing.expect(std.mem.indexOf(u8, conn.output.items, "conflict.pane_running") != null);
    // Its process exits; the pane is kept.
    const deadline = monotonicMs() + 5000;
    while (old.pane.reaped == null and monotonicMs() < deadline) try product.supervise();
    old.pane.status = old.pane.reaped.?;
    conn.output.clearRetainingCapacity();
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":3,\"verb\":\"pane.relaunch\",\"params\":{\"pane\":\"p0\"," ++
                "\"argv\":[\"true\"],\"cwd\":\"/\"}}",
        },
    );

    try testing.expect(std.mem.indexOf(u8, conn.output.items, "\"ok\"") != null);
    const w = product.workspaces.items[0];
    try testing.expect(old.removed and registry.get(old_principal).?.revoked);
    try testing.expectEqualStrings("p1", w.nodes[0].pane.?);
    const fresh = product.pane("p1").?;
    try testing.expectEqual(@as(u16, 40), fresh.pane.vt.size().cols);
    try testing.expectEqualStrings("a1", fresh.tags.get("agent").?);
    try testing.expectEqualStrings("○", fresh.tags.get("mark").?);
    // The restore mode carries over, with the new argv and cwd.
    try testing.expectEqualStrings("/", fresh.spec.?.cwd.?);
    const Restore = @import("../core/root.zig").pane_policy.Restore;
    try testing.expectEqual(Restore.relaunch, fresh.spec.?.mode);
    try testing.expectEqualStrings("LANE", fresh.spec.?.keep[0]);
    while (fresh.pane.reaped == null and monotonicMs() < deadline) try product.supervise();
}

test "pane.list reports a local cwd and cwd_from starts there" {
    const testing = std.testing;
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.create();
    defer d.destroy();
    const conn = &d.owner;
    const product = &d.product;
    const dispatcher = &d.dispatcher;
    const has = struct {
        fn f(out: []const u8, needle: []const u8) bool {
            return std.mem.indexOf(u8, out, needle) != null;
        }
    }.f;

    try dispatcher.message(conn, .{ .ndjson = "{\"id\":0,\"verb\":\"session.create\"}" });
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":1,\"verb\":\"workspace.create\",\"params\":{\"session\":\"s0\"," ++
                "\"argv\":[\"true\"]}}",
        },
    );

    const p0 = product.pane("p0").?;
    // A shell reports its directory with OSC 7.
    try p0.pane.vt.feed("\x1b]7;file://localhost/tmp\x07");
    conn.output.clearRetainingCapacity();
    try dispatcher.message(conn, .{ .ndjson = "{\"id\":2,\"verb\":\"pane.list\"}" });
    try testing.expect(has(conn.output.items, "\"cwd\":\"/tmp\""));
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":3,\"verb\":\"pane.split\",\"params\":{\"pane\":\"p0\"," ++
                "\"axis\":\"cols\",\"argv\":[\"true\"],\"cwd_from\":\"p0\"," ++
                "\"restore\":\"relaunch\"}}",
        },
    );

    try testing.expectEqualStrings("/tmp", product.pane("p1").?.spec.?.cwd.?);
    // Another host's report is ignored: the session's root tag is next.
    try p0.pane.vt.feed("\x1b]7;file://elsewhere.invalid/srv\x07");
    conn.output.clearRetainingCapacity();
    try dispatcher.message(conn, .{ .ndjson = "{\"id\":4,\"verb\":\"pane.list\"}" });
    try testing.expect(!has(conn.output.items, "\"cwd\":"));
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":5,\"verb\":\"session.tag\",\"params\":{\"session\":\"s0\"," ++
                "\"set\":[{\"key\":\"root\",\"value\":\"/\"}]}}",
        },
    );

    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":6,\"verb\":\"pane.split\",\"params\":{\"pane\":\"p0\"," ++
                "\"axis\":\"cols\",\"argv\":[\"true\"],\"cwd_from\":\"p0\"," ++
                "\"restore\":\"relaunch\"}}",
        },
    );

    try testing.expectEqualStrings("/", product.pane("p2").?.spec.?.cwd.?);
    // Not both.
    conn.output.clearRetainingCapacity();
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":7,\"verb\":\"pane.split\",\"params\":{\"pane\":\"p0\"," ++
                "\"axis\":\"cols\",\"argv\":[\"true\"],\"cwd_from\":\"p0\",\"cwd\":\"/\"}}",
        },
    );

    try testing.expect(has(conn.output.items, "invalid_params.cwd"));
    // A pane that reports nothing: its start cwd comes before the root tag.
    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":8,\"verb\":\"pane.split\",\"params\":{\"pane\":\"p0\"," ++
                "\"axis\":\"cols\",\"argv\":[\"true\"],\"cwd\":\"/tmp\",\"restore\":\"relaunch\"}}",
        },
    );

    try dispatcher.message(
        conn,
        .{
            .ndjson = "{\"id\":9,\"verb\":\"pane.split\",\"params\":{\"pane\":\"p3\"," ++
                "\"axis\":\"cols\",\"argv\":[\"true\"],\"cwd_from\":\"p3\"," ++
                "\"restore\":\"relaunch\"}}",
        },
    );

    try testing.expectEqualStrings("/tmp", product.pane("p4").?.spec.?.cwd.?);
    const deadline = monotonicMs() + 5000;
    for ([_][]const u8{ "p0", "p1", "p2", "p3", "p4" }) |id| {
        const p = product.pane(id).?;
        while (p.pane.reaped == null and monotonicMs() < deadline) try product.supervise();
    }
}
