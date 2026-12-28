//! `venomx attach` presentation state, free of I/O so it
//! can be tested headlessly. The daemon owns topology; this screen owns the
//! active workspace, focus, per-pane scroll and selection, and never sends them.
//! Keybindings are `key → Command`: typed local actions, or schema verbs sent
//! to the daemon with the screen's own identity and authorization.

const std = @import("std");
const term = @import("venom-term");
const Vt = @import("vt").Vt;
const layout = @import("../core/root.zig").layout;
const geometry = @import("layout.zig");
const edges = @import("pane_border.zig");
const hairline = @import("hairlines.zig");
const text_width = term.widgets.text;
const manifest = @import("../manifest.zig");
const pane_stream = @import("pane_stream");
const PaneStream = pane_stream.PaneStream;
const ac = @import("shared_state.zig");
const cs = @import("term_chrome").status;
const sessions_seg = @import("sessions_segment.zig");
const keys = @import("../core/root.zig").keys;
const attach_keys = @import("app_keys.zig");
const surface_keys = @import("../core/root.zig").surface_keys;
const Images = @import("../core/root.zig").images.Config;
const float_geometry = @import("../core/root.zig").float_geometry;
const Value = std.json.Value;
const json = @import("proto").json;
const errorCode = @import("../programs/root.zig").host.errorCode;
const Surface = term.Surface;
const Style = term.Style;
const Rect = @import("../core/root.zig").geometry.Rect;
const popup_chrome = @import("term_chrome").leader_popup;
const leader_overlay = @import("leader_overlay.zig");
const chrome_theme = @import("../core/root.zig").theme;
const host_probe = @import("host/root.zig").probe;
const pick_list = @import("../ui/root.zig").pick_list;
const notify_history = @import("../ui/root.zig").notify_history;
const surface_frame = @import("surface_frame.zig");
const styles = @import("style.zig");
const NewSessionBox = @import("NewSessionBox.zig");
const LinePaste = @import("LinePaste.zig");
const surface_rows = @import("../ui/root.zig").surface_rows;
const fangs = @import("fangs.zig");
const pane_text = @import("pane_text.zig");
const pane_name = @import("../core/root.zig").pane_name;
const cwd_report = @import("../core/root.zig").cwd_report;
const host_title = @import("host/root.zig").title;
const top_line = @import("top_line.zig");
const app_glyph = @import("app_glyph.zig");
const pickers = @import("picker.zig");
const Picker = pickers.Picker;
const float_place = @import("float_place.zig");
const minimized = @import("minimized.zig");
const drawer_panel = @import("drawer_panel.zig");
const drawer_resize = @import("drawer_resize.zig");
const split_resize = @import("split_resize.zig");
const overlays = @import("overlays.zig");
const prompt_box = @import("prompt_box.zig");
const toast_stack = @import("toast_stack.zig");
const pane_draw = @import("pane_draw.zig");

/// A session close waiting on its confirm float: the session, its name,
/// and how many workspaces and panes go with it. `server`: the float asks
/// before `quit` stops the server instead (id and name empty).
const SessionClose = struct {
    id: []u8,
    name: []u8,
    workspaces: usize,
    panes: usize,
    server: bool = false,

    fn deinit(self: SessionClose, a: std.mem.Allocator) void {
        a.free(self.id);
        a.free(self.name);
    }
};

/// Session drawers push the tiled area aside from this many columns of
/// workspace area; narrower, they are drawn over the panes.
pub const drawer_push_cols = 100;
/// A second drawer pushes only while every tile keeps this many columns
/// inside its frame.
pub const drawer_min_tile = 40;
/// Screens narrower than this many columns fold the gaps: tiles share their
/// lines and the outer frame sits at the screen's edge.
pub const fold_cols = 100;
/// Columns a pushing drawer leaves the panes.
const drawer_min_rest = 20;

/// The rename box: the new name of a workspace or session being typed.
const RenameBox = struct {
    const Kind = enum { workspace, session };
    /// The daemon's limit on a name, in bytes.
    const max = 128;
    kind: Kind,
    /// The workspace or session renamed.
    id: []u8,
    text: std.ArrayList(u8) = .empty,

    pub fn title(self: RenameBox) []const u8 {
        return switch (self.kind) {
            .workspace => "rename workspace",
            .session => "rename session",
        };
    }

    fn deinit(self: *RenameBox, a: std.mem.Allocator) void {
        a.free(self.id);
        self.text.deinit(a);
    }
};

/// A pane's app-set state mark: tag `mark=<glyph>` (one cell) in
/// `mark_color=<colour>`, a role, a hue or `#rrggbb` (`info`, `warn`,
/// `blue`, `faint`, ...). No tag or an unknown name: `muted`. Null for no
/// `mark` tag or a glyph that isn't one cell.
pub fn tagMark(c: term.theme.Chrome, glyph: ?[]const u8, color: ?[]const u8) ?edges.Mark {
    const g = glyph orelse return null;
    if (text_width.width(g) != 1) return null;
    if (color) |name| if (std.mem.eql(u8, name, "faint")) return .{
        .glyph = g,
        .style = c.faintText(),
    };
    return .{
        .glyph = g,
        .style = c.text(chrome_theme.colour(c.theme, color, c.theme.roles.muted)),
    };
}

/// What another screen shows: its id and workspace (both owned).
pub const ScreenShows = struct {
    screen: []u8,
    workspace: []u8,

    fn deinit(self: ScreenShows, a: std.mem.Allocator) void {
        a.free(self.screen);
        a.free(self.workspace);
    }
};

pub const Target = union(enum) { session: []const u8, pane: []const u8 };

/// Commands, key syntax and tables are shared with the daemon (core/keys.zig).
pub const Local = keys.Local;
pub const Verb = keys.Verb;
pub const Command = keys.Command;
pub const commandName = keys.commandName;
pub const parseCommand = keys.parseCommand;
const named = term.Input.NamedKey;
const copy_mode = @import("copy_mode.zig");
const key_line = @import("key_line.zig");
const command_prompt = @import("command_prompt.zig");
const confirm_close = @import("confirm_close.zig");

/// The binds as `keys.list` reports them; the built-in binds until it
/// answers (or when it is denied).
pub const KeyMap = struct {
    arena: ?std.heap.ArenaAllocator = null,
    settings: keys.Settings = .{},
    /// `keys.start`: the map at attach and in a pane this screen creates.
    start: []const u8 = keys.root,
    keymap: keys.Keymap = .{},
    /// `keys.app`: the root keys each app keeps and its hints.
    apps: []const keys.AppKeys = &.{},

    pub fn deinit(self: *KeyMap) void {
        if (self.arena) |*x| x.deinit();
        self.* = .{};
    }

    /// A `keys.list` result, or the built-in binds for null. Null when the
    /// result is unreadable.
    pub fn load(a: std.mem.Allocator, ok: ?Value) !?KeyMap {
        var arena = std.heap.ArenaAllocator.init(a);
        errdefer arena.deinit();
        const loaded = (if (ok) |v| try keys.fromList(
            arena.allocator(),
            v,
        ) else try keys.builtinLoaded(arena.allocator())) orelse {
            arena.deinit();
            return null;
        };
        return .{
            .arena = arena,
            .settings = loaded.settings,
            .start = loaded.start,
            .keymap = loaded.keymap,
            .apps = loaded.apps,
        };
    }

    /// The leader's text, owned by `a`; null when there is none.
    pub fn leaderText(self: *const KeyMap, a: std.mem.Allocator) ?[]u8 {
        const l = self.settings.leader orelse return null;
        return keys.chordText(a, l) catch null;
    }
};

/// An `exec` binding's argv with placeholders substituted, for the
/// transport to run (exec.zig).
pub const Exec = struct {
    argv: [][]u8,

    pub fn deinit(self: Exec, a: std.mem.Allocator) void {
        for (self.argv) |x| a.free(x);
        a.free(self.argv);
    }
};

pub const PaneView = @import("PaneView.zig");
const Point = PaneView.Point;
const Look = PaneView.Look;

pub const Workspace = struct {
    id: []u8,
    /// The display name from `workspace.created` (empty: unnamed).
    name: []u8,
    /// The stable number in the session (`workspace.created`; 0 until known).
    number: u32 = 0,
    session: []u8,
    revision: u64,
    nodes: []layout.Node,

    fn deinit(self: Workspace, a: std.mem.Allocator) void {
        for (self.nodes) |n| if (n.pane) |p| a.free(p);
        a.free(self.nodes);
        a.free(self.id);
        a.free(self.name);
        a.free(self.session);
    }
};

/// A sent `pane.resize` the workspace's tree does not show yet. `expect` is the
/// workspace revision its `layout_changed` will carry, one per moving press.
const Press = struct {
    id: i64,
    workspace: []u8,
    pane: []u8,
    axis: layout.Axis,
    delta: i64,
    expect: u64,

    fn deinit(self: Press, a: std.mem.Allocator) void {
        a.free(self.workspace);
        a.free(self.pane);
    }
};

pub const Request = struct { id: i64, verb: []const u8, params: []u8 };

/// What a request's reply is for: `control` routes the reply by it.
pub const Reply = union(enum) {
    /// Only an error is news: it goes on the status line.
    none,
    /// A verb the prompt ran: a short ok line or its error.
    prompt,
    /// `pane.capture_rows` for the workspace picker's preview.
    preview,
    /// A split or a new workspace: focus moves there (`wantFocus`).
    focus,
    /// `workspace.create` for `workspace-<n>` (`visitReply`).
    visit,
    /// `pane-to-workspace` taking this screen along (`followMove`).
    follow,
    /// `pane.show` for `restore-pane`: this screen goes to the pane.
    restored,
    /// `pane.list` for `focus-attention` (`jumpAttention`).
    attention,
    /// `notify.list` for the bar's counts.
    notify_counts,
    /// `notify.dnd` for the bar's do-not-disturb mark.
    notify_dnd,
    /// `session.get` for `close-session`.
    close_session,
    /// `pane.list`, then `server.stop`, for `quit`.
    quit,
    /// `session.create`, then `workspace.create`, for `new-session`.
    new_session,
    /// `pane.raise`: a refusal is not news.
    raise,
    /// `pane.place` for a float move or resize: a refusal puts it back.
    float_fix,
    /// `config.get` of one section.
    config: Config,
    /// `session.list` for `session-next` / `-prev`, every screen or this one.
    cycle: Cycle,
    /// `session.list` for the session dropdown; its left edge's column.
    dropdown: u16,
    /// `pane.list` for a tagged command.
    tagged: keys.Tagged,
    /// `screen.list` for a screen move (`screenMove`).
    screens: Local,

    pub const Config = enum { status, attention, attach, screens, launchpad, layout, images };
    pub const Cycle = struct { forward: bool, here: bool };
};

/// A request waiting on its reply.
pub const Pending = struct { id: i64, verb: []const u8, reply: Reply = .none };

/// Status of a restored archive pane, from the `recovery`
/// object of its pane snapshot entity. Shown only in the status line,
/// never inside terminal cells.
pub const Archive = struct {
    pane: []u8,
    process_state: enum { exited, interrupted },
    text_state: enum { omitted, expired, plain },
    cut_rows: u64 = 0,
    /// Wall-clock Unix ms the checkpoint was taken; null when not reported.
    captured_at_ms: ?i64 = null,
};

/// A bracketed paste in progress: it goes to the screen's own input line
/// (`line`) or to the pane it started on (`pane`), else nowhere.
const Paste = struct {
    line: ?LinePaste = null,
    pane: ?[]u8 = null,
    stream: u32 = 0,
    bracketed: bool = false,
    bytes: std.ArrayList(u8) = .empty,

    fn deinit(self: *Paste, a: std.mem.Allocator) void {
        if (self.pane) |id| a.free(id);
        self.bytes.deinit(a);
    }
};

const MouseCapture = struct { pane: []u8, local: bool };

pub const Overlay = overlays.Overlay;

/// A binding waiting for its popup ticket: a verb's params, or an
/// exec argv, with `{ticket}` still in place.
const Deferred = struct {
    id: i64,
    target: union(enum) { verb: struct { name: []const u8, params: []u8 }, exec: [][]u8 },

    fn deinit(self: Deferred, a: std.mem.Allocator) void {
        switch (self.target) {
            .verb => |v| a.free(v.params),
            .exec => |argv| {
                for (argv) |x| a.free(x);
                a.free(argv);
            },
        }
    }
};

/// How long input may stay held waiting for the server.
pub const hold_limit_ms: i64 = 5000;
/// How long a pane's open synchronized-output frame holds rendering before
/// the screen draws anyway, so a program that dies mid-frame cannot freeze
/// the screen. Ghostty's limit too.
pub const sync_limit_ms: i64 = 1000;

/// What a screen shows when its workspace may have gone. `active` and
/// `want` (the one the server put it on) count only while the topology
/// holds them; `placed` is whether it holds the one the server has the
/// screen on, null when the server has it on none. A screen the server
/// tracks shows only what the server says: a removal that races its own
/// switch leaves it where the server has it. Only an untracked screen, or
/// one the server put nowhere, picks for itself.
const Showing = enum {
    keep,
    want,
    placed,
    /// Nothing until the server's workspace for it arrives.
    none,
    pick,

    fn decide(active: bool, want: bool, tracked: bool, placed: ?bool) Showing {
        if (active) return .keep;
        if (want) return .want;
        if (!tracked) return .pick;
        const held = placed orelse return .pick;
        return if (held) .placed else .none;
    }

    test decide {
        const cases = [_]struct {
            active: bool = false,
            want: bool = false,
            tracked: bool = true,
            placed: ?bool = null,
            out: Showing,
        }{
            .{ .active = true, .want = true, .placed = true, .out = .keep },
            .{ .want = true, .placed = true, .out = .want },
            // Its own switch's workspace went before the server heard of it.
            .{ .placed = true, .out = .placed },
            .{ .placed = false, .out = .none },
            // No start asked, or none could be made.
            .{ .out = .pick },
            .{ .tracked = false, .placed = true, .out = .pick },
        };
        for (cases) |x| try std.testing.expectEqual(
            x.out,
            decide(x.active, x.want, x.tracked, x.placed),
        );
    }
};

/// What the last `screen.size` sent, so a change alone sends another. A
/// `screen.workspace_changed` for this screen sets the workspace too: the
/// server already knows it.
const Sized = struct {
    /// What a `screen.size` reports besides the workspace and sizes.
    const Focus = struct {
        /// The focused pane.
        pane: ?[]const u8,
        /// Whether the host terminal has focus.
        host: bool,
        /// The zoomed pane.
        zoom: ?[]const u8,
        /// The key map; null in `root`.
        map: ?[]const u8,
        /// The host terminal's colour scheme.
        scheme: ?chrome_theme.Scheme,
        /// The colour depth the screen paints in.
        depth: term.theme.Mode,
    };

    workspace: ?[]u8 = null,
    /// The terminal's columns and rows, then the workspace area's.
    view: [4]u16 = .{ 0, 0, 0, 0 },
    pane: ?[]u8 = null,
    host: bool = true,
    zoom: ?[]u8 = null,
    map: ?[]u8 = null,
    scheme: ?chrome_theme.Scheme = null,
    depth: term.theme.Mode = .none,

    /// A record of a report, every string copied.
    fn copy(a: std.mem.Allocator, workspace: []const u8, view: [4]u16, now: Focus) !Sized {
        var out: Sized = .{
            .view = view,
            .host = now.host,
            .scheme = now.scheme,
            .depth = now.depth,
        };
        errdefer out.deinit(a);
        out.workspace = try a.dupe(u8, workspace);
        out.pane = if (now.pane) |x| try a.dupe(u8, x) else null;
        out.zoom = if (now.zoom) |x| try a.dupe(u8, x) else null;
        out.map = if (now.map) |x| try a.dupe(u8, x) else null;
        return out;
    }

    fn deinit(self: *Sized, a: std.mem.Allocator) void {
        if (self.workspace) |x| a.free(x);
        if (self.pane) |x| a.free(x);
        if (self.zoom) |x| a.free(x);
        if (self.map) |x| a.free(x);
        self.* = .{};
    }

    /// The server put `workspace` on this screen itself.
    fn setWorkspace(self: *Sized, a: std.mem.Allocator, workspace: []const u8) !void {
        const owned = try a.dupe(u8, workspace);
        if (self.workspace) |x| a.free(x);
        self.workspace = owned;
    }

    /// Whether a report of `workspace`, `view` and `now` was the last sent.
    fn sent(self: *const Sized, workspace: []const u8, view: [4]u16, now: Focus) bool {
        const x = self.workspace orelse return false;
        return std.mem.eql(u8, x, workspace) and
            std.mem.eql(u16, &self.view, &view) and
            !self.focusUnsent(now);
    }

    /// Whether the focused pane, host focus, host scheme, colour depth,
    /// zoomed pane or key map in `now` differs from what was last sent.
    fn focusUnsent(self: *const Sized, now: Focus) bool {
        if (self.host != now.host or self.scheme != now.scheme or self.depth != now.depth)
            return true;
        return !optEql(now.pane, self.pane) or
            !optEql(now.zoom, self.zoom) or
            !optEql(now.map, self.map);
    }

    fn optEql(a: ?[]const u8, b: ?[]const u8) bool {
        const x = a orelse return b == null;
        const y = b orelse return false;
        return std.mem.eql(u8, x, y);
    }
};

/// `attach.host_title`: the host's title follows the focused pane's border
/// title (OSC 2), written when it changes. The host's own title is pushed
/// first, and popped when the option goes off or at detach.
const HostTitle = struct {
    on: bool = false,
    /// A hash of the title last written to the host, null when none is.
    shown: ?u64 = null,
    /// The host's own title is on its title stack, popped at detach.
    pushed: bool = false,

    /// Bring the host's title in line with `title` (null: no pane is
    /// focused), writing to `out`. True when it wrote.
    fn sync(
        self: *HostTitle,
        a: std.mem.Allocator,
        out: *std.ArrayList(u8),
        title: ?[]const u8,
    ) !bool {
        if (!self.on) {
            if (!self.pushed) return false;
            try out.appendSlice(a, host_title.pop);
            self.pushed = false;
            self.shown = null;
            return true;
        }
        const t = title orelse return false;
        const hash = std.hash.Wyhash.hash(0, t);
        if (self.shown == hash) return false;
        if (!self.pushed) try out.appendSlice(a, host_title.push);
        self.pushed = true;
        try host_title.write(out, a, t);
        self.shown = hash;
        return true;
    }
};

/// Key handling's state (`app_keys.zig`): the key tables, the active map
/// and the keys of a pending sequence.
const Keyboard = struct {
    map: KeyMap = .{},
    /// Tables that arrived during leader mode, used once it ends. Replacing
    /// them mid-sequence would end it silently, and with `keys.timeout_ms = 0`
    /// the next key, however much later, would reach the pane.
    next_map: ?KeyMap = null,
    /// The active map and the keys of a pending sequence.
    router: keys.Router = .{},
    /// `keys.start` from the daemon was applied (once per attach).
    mode_started: bool = false,
    /// Keys whose press was taken by the screen: their repeat and release
    /// do not reach the pane either.
    suppressed: std.ArrayList(u21) = .empty,

    fn deinit(self: *Keyboard, a: std.mem.Allocator) void {
        self.map.deinit();
        if (self.next_map) |*m| m.deinit();
        self.suppressed.deinit(a);
    }

    fn suppress(self: *Keyboard, a: std.mem.Allocator, cp: u21) !void {
        for (self.suppressed.items) |old| if (old == cp) return;
        try self.suppressed.append(a, cp);
    }
};

/// Host input held while the server is not ready for it. Until the
/// topology is known and the focused pane's stream can take input, keys
/// would be dropped, so keystrokes typed while attaching (or reconnecting,
/// or resyncing) were lost. A RESYNC or `stream.checkpoint` the server
/// never sends would hold forever, and with the keys still in the tty not
/// even detach could be typed, so a hold gives up after `hold_limit_ms`.
/// Keys typed meanwhile that need the missing state are dropped; leader
/// commands work.
///
/// A hold is timed per key (cause, focused pane, that pane's snapshot
/// generation). A new key restarts the timer, but within one unbroken run
/// of holds only while the run is under twice the limit, so server-driven
/// focus flips cannot hold input forever. A cause the run has not timed,
/// or a snapshot `tick` has not seen, restarts it however long the run.
/// A box over the panes that takes the keys while it is open.
pub const Modal = enum { rename, new_session, picker, prompt, confirm, session_close };

pub const Hold = struct {
    pub const Cause = enum { topology, attaching, snapshot, discarding, no_vt };

    /// `pane` hashes the focused pane's id; `gen` is its `hold_gen`, so a
    /// clear and restart within one `service()` batch is a new key.
    pub const Key = struct { cause: Cause, pane: u64, gen: u32 };

    /// What holds now: its key, whether the focused pane has a snapshot or
    /// resync `tick` has not seen (its `hold_gen` is past its `timed_gen`),
    /// and the time.
    pub const Now = struct { key: Key, fresh: bool = false, at: i64 };

    /// When the timed hold began (set by `tick`).
    since: ?i64 = null,
    /// What `since` was measured for.
    key: ?Key = null,
    /// When the current unbroken run of holds began.
    first: ?i64 = null,
    /// The causes this run has already timed, whatever the pane.
    causes: std.EnumSet(Cause) = .empty,

    /// Whether input stays held at `now`. A key `tick` has not timed yet
    /// holds when it would restart the timer.
    pub fn holds(self: Hold, now: Now) bool {
        if (self.restarts(now)) return true;
        return now.at - self.since.? < hold_limit_ms;
    }

    /// Once per transport turn: time the hold (null: nothing holds, the run
    /// ends).
    pub fn tick(self: *Hold, held: ?Now) void {
        const now = held orelse {
            self.* = .{};
            return;
        };
        // A new generation on the same pane is a new snapshot: a new run.
        if (self.newGeneration(now)) self.* = .{};
        if (!self.restarts(now)) return;
        if (self.first == null) self.first = now.at;
        self.since = now.at;
        self.key = now.key;
        self.causes.insert(now.key.cause);
    }

    /// A snapshot `tick` has not seen starts a new run even past the cap.
    /// It is the focused pane's own (`timed_gen`), not `key`'s, which a
    /// focus flip past the cap leaves naming the old pane.
    fn newGeneration(self: Hold, now: Now) bool {
        return self.key != null and now.fresh;
    }

    /// Whether `now` starts a fresh timer: nothing is timed yet, a new
    /// generation, or a cause this run has not held before. A changed pane
    /// or generation restarts only while the run is under twice the limit.
    fn restarts(self: Hold, now: Now) bool {
        if (self.since == null or self.key == null) return true;
        if (self.newGeneration(now)) return true;
        if (std.meta.eql(self.key.?, now.key)) return false;
        if (!self.causes.contains(now.key.cause)) return true;
        return now.at - (self.first orelse now.at) < 2 * hold_limit_ms;
    }
};

test "a hold gives up after its limit; a new cause, pane or snapshot restarts it within the cap" {
    const limit = hold_limit_ms;
    const k: Hold.Key = .{ .cause = .discarding, .pane = 1, .gen = 0 };
    const other_pane: Hold.Key = .{ .cause = .discarding, .pane = 2, .gen = 0 };
    const new_cause: Hold.Key = .{ .cause = .snapshot, .pane = 1, .gen = 0 };
    const new_gen: Hold.Key = .{ .cause = .discarding, .pane = 1, .gen = 1 };
    const timed: Hold = .{ .since = 0, .key = k, .first = 0, .causes = .initOne(.discarding) };
    const cases = [_]struct { hold: Hold, now: Hold.Now, holds: bool }{
        // Nothing timed yet: it holds.
        .{ .hold = .{}, .now = .{ .key = k, .at = 0 }, .holds = true },
        // The same hold until its limit, then not.
        .{ .hold = timed, .now = .{ .key = k, .at = limit - 1 }, .holds = true },
        .{ .hold = timed, .now = .{ .key = k, .at = limit }, .holds = false },
        // Another pane or a re-entered snapshot: a fresh limit under the cap...
        .{ .hold = timed, .now = .{ .key = other_pane, .at = limit }, .holds = true },
        .{ .hold = timed, .now = .{ .key = new_gen, .at = limit }, .holds = true },
        // ...but not past twice the limit.
        .{ .hold = timed, .now = .{ .key = other_pane, .at = 2 * limit }, .holds = false },
        .{ .hold = timed, .now = .{ .key = new_gen, .at = 3 * limit }, .holds = false },
        // A cause the run has not timed, or a snapshot `tick` has not seen,
        // restarts it however long the run.
        .{ .hold = timed, .now = .{ .key = new_cause, .at = 3 * limit }, .holds = true },
        .{
            .hold = timed,
            .now = .{ .key = new_gen, .fresh = true, .at = 3 * limit },
            .holds = true,
        },
    };
    for (cases) |c| try std.testing.expectEqual(c.holds, c.hold.holds(c.now));
}

test "tick times each key once, starts a new run at a new snapshot or a gap, bounds focus flips" {
    const limit = hold_limit_ms;
    const p1: Hold.Key = .{ .cause = .snapshot, .pane = 1, .gen = 0 };
    const p2: Hold.Key = .{ .cause = .snapshot, .pane = 2, .gen = 0 };
    // Each step ticks, then asks as the screen would after it: the focused
    // pane's generation is timed by then.
    const steps = [_]struct { key: ?Hold.Key, fresh: bool = false, at: i64, holds: bool }{
        .{ .key = p1, .at = 0, .holds = true },
        .{ .key = p1, .at = limit, .holds = false },
        // A focus flip restarts the timer under the cap...
        .{ .key = p2, .at = limit, .holds = true },
        // ...and not at twice the limit: the run's first hold still counts.
        .{ .key = p1, .at = 2 * limit, .holds = false },
        .{ .key = p2, .at = 2 * limit + 500, .holds = false },
        // A snapshot on the focused pane that tick has not seen: a new run.
        .{ .key = p2, .fresh = true, .at = 2 * limit + 500, .holds = true },
        .{ .key = p1, .at = 2 * limit + 1000, .holds = true },
        // Nothing held ends the run; the next hold starts a new one.
        .{ .key = null, .at = 4 * limit, .holds = false },
        .{ .key = p1, .at = 4 * limit, .holds = true },
    };
    var hold: Hold = .{};
    for (steps) |st| {
        hold.tick(if (st.key) |k| .{ .key = k, .fresh = st.fresh, .at = st.at } else null);
        const after: bool = if (st.key) |k| hold.holds(.{ .key = k, .at = st.at }) else false;
        try std.testing.expectEqual(st.holds, after);
    }
}

/// The smallest terminal a screen lays panes out in.
pub const Floor = struct { cols: u16 = 0, rows: u16 = 0 };
pub const floor_size: Floor = .{ .cols = 60, .rows = 16 };

pub const App = struct {
    a: std.mem.Allocator,
    target: Target,
    history: u64,
    shell: []const u8,
    raw: bool = false,
    cols: u16,
    rows: u16,
    /// Below this size the screen draws only the floor notice and leaves
    /// every pane at its last size. Zero (the default) means no floor; an
    /// attached screen sets `floor_size`.
    floor: Floor = .{},
    workspaces: std.ArrayList(Workspace) = .empty,
    /// Snapshot entities stage here until the stream checkpoint.
    staged: ?std.ArrayList(Workspace) = null,
    /// Restored archive panes. An archive never becomes live: relaunch
    /// creates a new pane and removes this one (`pane.removed`).
    archives: std.ArrayList(Archive) = .empty,
    topology_ready: bool = false,
    /// The bar's `venomx.notify` counts, from the daemon's history.
    notify_counts: notify_history.Counts = .{},
    /// Do-not-disturb is on (`notify.dnd`, then `notify.dnd_changed`):
    /// the bar's `venomx.notify` shows a mark.
    notify_dnd: bool = false,
    /// The toasts as the last full render drew them (`toast_stack.zig`).
    toasts: toast_stack.Toasts = .{},
    /// A `notify.list` for the counts is awaiting its reply; `notify_stale`:
    /// another notify event came meanwhile, so ask again after it.
    notify_pending: bool = false,
    notify_stale: bool = false,
    /// Host input held while the server is not ready for it.
    hold: Hold = .{},
    active: ?[]u8 = null,
    /// The workspace shown before `active`, for `workspace-last`; this screen only.
    last_workspace: ?[]u8 = null,
    sized: Sized = .{},
    /// Whether the host terminal has focus (its focus reports, mode 1004).
    host_focused: bool = true,
    /// The host terminal's colour scheme (the probe, then its reports while
    /// mode 2031 is on).
    host_scheme: ?chrome_theme.Scheme = null,
    /// A scheme report came on a screen that leaves panes' colours to the
    /// host: attach asks the host for its colours again
    /// (`host_probe.colour_queries`), as they likely changed with it.
    reprobe_host: bool = false,
    /// The workspace each other screen of the server shows, from the
    /// `screen` entities and `screen.workspace_changed`, so the bar marks
    /// workspaces shown on another screen.
    screens_shown: std.ArrayList(ScreenShows) = .empty,
    focus: ?[]u8 = null,
    /// Where focus goes when a new tree drops the focused tiled pane: the
    /// pane before it in the focus cycle (`cycleHeir`). Set by `upsert`,
    /// used and cleared by `reconcileViews`.
    focus_heir: ?[]u8 = null,
    /// The pane this screen split off or the workspace it created, from
    /// the verb's reply. Focus moves there once the topology shows it.
    want_focus: ?WantFocus = null,
    /// The workspace this screen went to by number, from the
    /// `workspace.create` reply: shown once the topology holds it.
    want_workspace: ?[]u8 = null,
    panes: std.ArrayList(*PaneView) = .empty,
    next_stream: u32 = 1,
    next_request: i64 = 10,
    requests: std.ArrayList(Request) = .empty,
    pending: std.ArrayList(Pending) = .empty,
    /// Resize presses this screen sent whose `workspace.layout_changed` has not
    /// arrived, so the tree still lacks them.
    presses: std.ArrayList(Press) = .empty,
    /// Bytes for the host terminal outside the Surface (OSC 52 copies).
    host: std.ArrayList(u8) = .empty,
    host_title: HostTitle = .{},
    /// `screens.follow_move`: a pane this screen moves to another workspace
    /// takes the screen with it (`pane-to-workspace`).
    follow_move: bool = false,
    /// `layout.gaps` as configured (none while it is off): the empty cells
    /// between and around tiles. Read them through `liveGaps`, which folds
    /// them on a narrow screen.
    gaps: layout.Gaps = .{},
    /// `layout.gaps.enabled`, which `toggle-gaps` turns over; see `hairlines`.
    gaps_on: bool = true,
    /// `layout.frames` as configured: how tiles' frames are drawn.
    frames: layout.Frames = .thin,
    /// Screens narrower than this many columns fold the gaps away (0: never).
    fold_below: u16 = fold_cols,
    input: term.Input = .{},
    keyboard: Keyboard = .{},
    /// Focus moved in steps that `reconcile` finishes: it calls `refocusLeader`.
    refocus_due: bool = false,
    /// When the leader popup is up. `syncPopup` keeps it current.
    popup: popup_chrome.Timer = .{},
    /// Raw attach: the leader byte was seen.
    raw_leader: bool = false,
    /// Verb names of bound `.verb` targets, owned for queued requests.
    verb_names: std.ArrayList([]u8) = .empty,
    /// `exec` targets waiting for the transport.
    execs: std.ArrayList(Exec) = .empty,
    paste: ?Paste = null,
    input_frame_limit: usize = @import("proto").default_max_frame,
    mouse_geometry: Vt.MouseGeometry = .{},
    mouse_capture: ?MouseCapture = null,
    /// The float being moved or resized with the mouse (`float_place.zig`).
    float_drag: ?float_place.FloatDrag = null,
    /// A drawer's gutter held by the mouse (`drawer_resize.grab`).
    drawer_drag: ?drawer_resize.Drag = null,
    /// What the drawers' push-or-overlay decision was last taken from, and
    /// the count of drawer openings that orders them (`decideDrawers`).
    drawer_key: ?DrawerKey = null,
    drawer_seq: u64 = 0,
    /// A gap between two tiles held by the mouse (`split_resize.grab`).
    split_drag: ?split_resize.Drag = null,
    /// The key line's row when floats and popups were last placed: they
    /// are placed again when it comes or goes (`keyLineRow`).
    key_row_placed: ?u16 = null,
    host_input_enabled: bool = false,
    /// The command prompt: its line while open, and its history
    /// (`prompt_box.zig`).
    prompt: prompt_box.Prompt = .{},
    /// The open workspace or session picker.
    picker: ?Picker = null,
    /// The open rename box.
    rename: ?RenameBox = null,
    /// The pane whose close waits on the confirm float (`confirm_close`).
    confirm: ?[]u8 = null,
    /// The session whose close waits on its confirm float.
    session_close: ?SessionClose = null,
    /// The open new-session box (`new-session-options`).
    new_session_box: ?NewSessionBox = null,
    /// The session `new-session` created, until its first workspace answers.
    new_session: ?[]u8 = null,
    /// The working directory the next `new-session` starts its shell in and
    /// tags as the session's root; null for the server's default.
    new_session_cwd: ?[]u8 = null,
    /// The session the user picked: the transport re-attaches to it.
    switch_to: ?[]u8 = null,
    /// The pane to focus in `switch_to` (`screen.focus`).
    switch_focus: ?WantFocus = null,
    /// The pane in another session `focus-attention` picked; its
    /// workspace comes from the `pane.list` reply.
    jump_pane: ?[]u8 = null,
    message: std.ArrayList(u8) = .empty,
    quit: ?[]const u8 = null,
    exit_status: u8 = 0,
    /// The attached session was removed.
    session_ended: bool = false,
    /// server.stop: the server is going away; leave like a detach.
    server_stopped: bool = false,
    /// Anything but pane cells changed: the next render redraws everything.
    dirty: bool = true,
    /// Only pane cells changed (PaneView.damaged): the next render
    /// rewrites just the rows those panes changed.
    pane_damage: bool = false,
    /// Shared content (segments, tags, attention, notifications).
    shared: ac.State,
    /// The locally zoomed pane (a viewing choice of this screen).
    zoom: ?[]u8 = null,
    /// Started inside a venomx pane.
    nested: bool = false,
    /// The server's name, when it is not the default one.
    server_name: ?[]u8 = null,
    /// What the host terminal can draw (heavy lines, the fang).
    support: @import("../core/root.zig").glyphs.Support = .{},
    /// The top line's own state (`top_line.zig`).
    top_line: top_line.TopLine = .{},
    /// Where the pane blocks' app glyphs come from (`app_glyph.zig`).
    app_glyphs: app_glyph.AppGlyphs,
    /// The attached session's name, from its `session` snapshot entity; the
    /// session block shows the ID until then, and when the name is empty.
    session_name: ?[]u8 = null,
    /// Tests pin the clock and the millisecond time.
    fixed_clock: ?[]const u8 = null,
    /// `$HOME` and the local hostname, for the `~` shortening of a pane's
    /// reported cwd. Empty means none. `home` is borrowed; `local_host`
    /// points into `local_host_buf` once read (`readLocalHost`).
    home: []const u8 = "",
    local_host: []const u8 = "",
    local_host_buf: [std.posix.HOST_NAME_MAX]u8 = undefined,
    /// Lists directories for the new-session box's cwd line: the disk once
    /// attached (over `disk`), a fake tree in tests; null lists none.
    dir_fs: ?term.widgets.path_source.Fs = null,
    disk: ?term.widgets.path_source.Disk = null,
    fixed_now: ?i64 = null,
    /// Floats of this session, this screen's popups and the global popups
    /// to show again (`overlays.zig`).
    overlays: overlays.Overlays = .{},
    /// This connection's screen ID, from its first popup ticket.
    screen_id: ?[]u8 = null,
    /// This screen's name, from `screen.hello` (owned): a reconnect keeps it.
    screen_name: ?[]u8 = null,
    /// Bindings waiting for a `screen.ticket` reply.
    deferred: std.ArrayList(Deferred) = .empty,
    /// Set while substituting: the binding needs a popup ticket.
    needs_ticket: bool = false,
    /// Set while running a registered bind: the namespace of its binds, which the
    /// ticket it mints is bound to.
    bind_table: ?[]const u8 = null,
    /// Set while running a product segment's click target: the segment,
    /// whose setter the ticket it mints is bound to.
    click_segment: ?[]const u8 = null,
    /// The chrome's theme with the session's signal, in the host's colour mode.
    /// Its theme is `theme.get`'s (`requestTheme`), read at attach and again
    /// on every `theme.changed`.
    chrome: term.theme.Chrome = chrome_theme.chrome(.trve, .ansi16),
    /// The theme `theme.get` returned, which `chrome` points at (owned).
    theme_got: ?*term.theme.Theme = null,
    /// The default signal and the theme's border options, from `theme.get`.
    look: chrome_theme.Look = .{},
    /// The host terminal's own colours, as its answers to the probe gave
    /// them; null until then, and when it gave none.
    host_colors: ?pane_stream.Colors = null,
    /// The host terminal can show images, if it also shows 24-bit color, as
    /// its answers to the probe said.
    host_images: bool = false,
    /// The `images` settings, for the panes this screen shows.
    images: Images = .{},

    // Key handling lives in `app_keys.zig`.
    pub const applyKeys = attach_keys.applyKeys;
    pub const overlayModel = attach_keys.overlayModel;
    pub const endLeader = attach_keys.endLeader;
    pub const leaderPending = attach_keys.leaderPending;
    pub const runTarget = attach_keys.runTarget;
    pub const toggleDrawer = attach_keys.toggleDrawer;
    pub const runBind = attach_keys.runBind;
    pub const keyEvent = attach_keys.keyEvent;
    pub const refocusLeader = attach_keys.refocusLeader;
    pub const useNextKeymap = attach_keys.useNextKeymap;
    pub const syncPopup = attach_keys.syncPopup;
    pub const openKeysPicker = attach_keys.openKeysPicker;
    pub const runPicked = attach_keys.runPicked;
    pub const keyMode = attach_keys.keyMode;
    pub const setKeyMode = attach_keys.setKeyMode;
    pub const locked = attach_keys.locked;
    pub const keyLine = attach_keys.keyLine;
    pub const copyChip = attach_keys.copyChip;
    pub const resizing = attach_keys.resizing;
    pub const switchKeyMode = attach_keys.switchKeyMode;
    pub const modeText = attach_keys.modeText;
    // The top line lives in `top_line.zig`.
    pub const statusItems = top_line.statusItems;
    pub const toggleSegment = top_line.toggleSegment;
    // The toasts live in `toast_stack.zig`.
    pub const openCentre = toast_stack.openCentre;
    // The prompt's keys live in `prompt_box.zig`.
    pub const promptKey = prompt_box.promptKey;
    // Overlay bookkeeping lives in `overlays.zig`.
    pub const seedGlobal = overlays.seedGlobal;
    pub const reseedGlobal = overlays.reseedGlobal;
    pub const shownGlobals = overlays.shownGlobals;
    pub const focusedGlobal = overlays.focusedGlobal;
    pub const showGlobal = overlays.showGlobal;
    const screenPopup = overlays.screenPopup;
    /// The screen's size in cells.
    pub const Size = struct { cols: u16, rows: u16 };
    pub const InitOptions = struct { history: u64 = 10000, shell: []const u8 = "/bin/sh" };

    pub fn init(a: std.mem.Allocator, target: Target, size: Size, options: InitOptions) !App {
        var app: App = .{
            .a = a,
            .target = target,
            .history = options.history,
            .shell = options.shell,
            .cols = @max(size.cols, 1),
            .rows = @max(size.rows, 1),
            .shared = .{ .a = a },
            .app_glyphs = .{ .gpa = a },
        };
        app.keyboard.map = (try KeyMap.load(a, null)).?;
        if (target == .pane) {
            // A direct pane attach shows exactly one leaf, owned locally.
            try app.addPane(target.pane);
            app.focus = try a.dupe(u8, target.pane);
            app.topology_ready = true;
        }
        return app;
    }

    pub fn deinit(self: *App) void {
        self.freeTheme();
        if (self.session_name) |n| self.a.free(n);
        if (self.server_name) |n| self.a.free(n);
        if (self.want_workspace) |x| self.a.free(x);
        self.top_line.deinit(self.a);
        self.app_glyphs.deinit();
        for (self.workspaces.items) |w| w.deinit(self.a);
        self.workspaces.deinit(self.a);
        for (self.archives.items) |x| self.a.free(x.pane);
        self.archives.deinit(self.a);
        if (self.staged) |*s| {
            for (s.items) |w| w.deinit(self.a);
            s.deinit(self.a);
        }

        for (self.panes.items) |p| {
            p.stream.deinit();
            self.a.destroy(p);
        }

        self.panes.deinit(self.a);
        for (self.requests.items) |r| self.a.free(r.params);
        self.requests.deinit(self.a);
        self.pending.deinit(self.a);
        for (self.presses.items) |x| x.deinit(self.a);
        self.presses.deinit(self.a);
        self.host.deinit(self.a);
        if (self.paste) |*paste| paste.deinit(self.a);
        self.releaseMouse();
        float_place.endFloatDrag(self);
        self.prompt.deinit(self.a);
        if (self.picker) |*p| p.deinit(self.a);
        if (self.rename) |*r| r.deinit(self.a);
        if (self.confirm) |x| self.a.free(x);
        if (self.session_close) |x| x.deinit(self.a);
        if (self.new_session_box) |*b| b.deinit(self.a);
        if (self.new_session) |x| self.a.free(x);
        if (self.new_session_cwd) |x| self.a.free(x);
        if (self.switch_to) |x| self.a.free(x);
        if (self.switch_focus) |x| x.deinit(self.a);
        if (self.jump_pane) |x| self.a.free(x);
        self.message.deinit(self.a);
        if (self.active) |x| self.a.free(x);
        if (self.last_workspace) |x| self.a.free(x);
        if (self.focus) |x| self.a.free(x);
        if (self.focus_heir) |x| self.a.free(x);
        if (self.want_focus) |x| x.deinit(self.a);
        if (self.zoom) |x| self.a.free(x);
        self.shared.deinit();
        self.keyboard.deinit(self.a);
        for (self.verb_names.items) |x| self.a.free(x);
        self.verb_names.deinit(self.a);
        for (self.execs.items) |x| x.deinit(self.a);
        self.execs.deinit(self.a);
        self.overlays.deinit(self.a);
        if (self.screen_id) |x| self.a.free(x);
        if (self.screen_name) |x| self.a.free(x);
        self.sized.deinit(self.a);
        for (self.screens_shown.items) |x| x.deinit(self.a);
        self.screens_shown.deinit(self.a);
        for (self.deferred.items) |d| d.deinit(self.a);
        self.deferred.deinit(self.a);
    }

    /// Detaches every pane's stream.
    pub fn detachAll(self: *App) !void {
        for (self.panes.items) |p| try p.stream.detach();
    }

    /// The box open over the panes that takes the keys: when several are,
    /// the one that gets them first.
    pub fn modal(self: *const App) ?Modal {
        if (self.rename != null) return .rename;
        if (self.new_session_box != null) return .new_session;
        if (self.picker != null) return .picker;
        if (self.prompt.line != null) return .prompt;
        if (self.confirm != null) return .confirm;
        if (self.session_close != null) return .session_close;
        return null;
    }

    pub fn say(self: *App, comptime fmt: []const u8, args: anytype) void {
        self.message.clearRetainingCapacity();
        self.message.print(self.a, fmt, args) catch {};
        self.dirty = true;
    }

    /// Says that command `name` works only on a screen attached with
    /// `attach --session`.
    pub fn needSession(self: *App, name: []const u8) void {
        self.say("{s} needs attach --session", .{name});
    }

    // ------------------------------------------------------------ topology

    pub fn workspace(self: *const App, id: []const u8) ?*Workspace {
        for (self.workspaces.items) |*w| if (std.mem.eql(u8, w.id, id)) return w;
        return null;
    }

    pub fn activeWorkspace(self: *const App) ?*Workspace {
        return self.workspace(self.active orelse return null);
    }

    pub fn pane(self: *const App, id: []const u8) ?*PaneView {
        for (self.panes.items) |p| if (std.mem.eql(u8, p.stream.pane, id)) return p;
        return null;
    }

    pub fn streamPane(self: *const App, stream: u32) ?*PaneView {
        for (self.panes.items) |p| if (p.stream.id == stream) return p;
        return null;
    }

    pub fn overlay(self: *const App, id: []const u8) ?*Overlay {
        for (self.overlays.list.items) |*o| if (std.mem.eql(u8, o.pane, id)) return o;
        return null;
    }

    /// Popups always (global ones while shown here); floats of the active
    /// workspace unless hidden.
    pub fn overlayVisible(self: *const App, o: *const Overlay) bool {
        return switch (o.layer) {
            .popup => if (o.anchor) |x| self.anchorShown(x) else !o.global or o.shown,
            .float => !self.overlays.floats_hidden and
                self.active != null and
                std.mem.eql(u8, self.active.?, o.workspace),
            .drawer => o.shown and
                self.target == .session and
                std.mem.eql(u8, o.drawer.?.session, self.target.session),
            .tile, .stash => false,
        };
    }

    /// Whether this screen shows anchor pane `id`: a leaf of the active
    /// workspace or a visible float, never a popup.
    fn anchorShown(self: *const App, id: []const u8) bool {
        if (self.overlay(id)) |o| return o.layer != .popup and self.overlayVisible(o);
        return self.visibleNow(id);
    }

    /// Whether this screen shows the pane: a leaf of the active workspace, or
    /// a visible float or popup.
    pub fn visibleNow(self: *const App, id: []const u8) bool {
        if (self.target == .pane) return std.mem.eql(u8, id, self.target.pane);
        if (self.activeWorkspace()) |w| if (contains(w.nodes, id)) return true;
        if (self.overlay(id)) |o| return self.overlayVisible(o);
        return false;
    }

    /// Visible overlays bottom to top: floats by z, then popups by z.
    pub fn overlayOrder(self: *const App, a: std.mem.Allocator) ![]*Overlay {
        var out: std.ArrayList(*Overlay) = .empty;
        for (self.overlays.list.items) |*o| if (self.overlayVisible(o)) try out.append(a, o);
        std.mem.sort(*Overlay, out.items, {}, struct {
            fn rank(o: *const Overlay) u8 {
                return switch (o.layer) {
                    .float => 0,
                    .drawer => 1,
                    else => 2,
                };
            }

            fn lt(_: void, x: *Overlay, y: *Overlay) bool {
                if (rank(x) != rank(y)) return rank(x) < rank(y);
                return x.z < y.z;
            }
        }.lt);
        return out.items;
    }

    fn addPane(self: *App, id: []const u8) !void {
        return self.insertPane(self.panes.items.len, id);
    }

    /// A new view for pane `id` at `at` in `panes`.
    fn insertPane(self: *App, at: usize, id: []const u8) !void {
        const view = try self.a.create(PaneView);
        errdefer self.a.destroy(view);
        view.* = .{
            .stream = try PaneStream.init(
                self.a,
                id,
                self.next_stream,
                .{ .cols = 80, .rows = 24 },
                self.history,
            ),
        };
        errdefer view.stream.deinit();
        view.stream.cell = hostCell(self.mouse_geometry);
        view.stream.colors = self.paintedColors();
        view.stream.images = self.drawsImages();
        view.stream.image_bytes = self.images.limit();
        self.next_stream += 2;
        // ATTACH waits for place(): a claiming attach sets the shared size.
        try self.panes.insert(self.a, at, view);
    }

    pub fn reconcile(self: *App) !void {
        try self.reconcileViews();
        // Last: a removed pane moves focus in steps, and only here has it landed.
        if (self.refocus_due) try self.refocusLeader();
    }

    /// Every displayed pane has one stream; hidden ones are detached. Leaves
    /// `refocus_due` to the caller, which may be about to move focus again.
    pub fn reconcileViews(self: *App) !void {
        if (self.target == .pane) return self.place();
        const w = self.activeWorkspace();
        var i: usize = 0;
        while (i < self.panes.items.len) {
            const p = self.panes.items[i];
            if (!self.visibleNow(p.stream.pane)) {
                if (p.stream.phase != .closed) p.leaving = true;
                try p.stream.detach();
                // Keep it until its CLOSE has been handed to the transport.
                if (p.stream.outbox.items.len == 0) {
                    p.stream.deinit();
                    self.a.destroy(self.panes.orderedRemove(i));
                    continue;
                }
            } else if (p.leaving) {
                // Shown again while still closing: the CLOSE goes out as
                // queued, and a fresh view goes ahead of it, so lookups by
                // pane find the live one.
                if (p.stream.outbox.items.len == 0) {
                    p.stream.deinit();
                    self.a.destroy(self.panes.orderedRemove(i));
                    continue;
                }
                if (self.pane(p.stream.pane) == p) {
                    try self.insertPane(i, p.stream.pane);
                    i += 1;
                }
            }
            i += 1;
        }

        if (w) |win| for (win.nodes) |n| if (n.kind == .pane and
            self.pane(n.pane.?) == null) try self.addPane(n.pane.?);
        for (self.overlays.list.items) |*o| if (self.overlayVisible(o) and
            self.pane(o.pane) == null) try self.addPane(o.pane);
        // A removed focused pane hands focus to the zoomed pane, the only
        // tile drawn; with no zoom to its heir, the pane before it in the
        // cycle, else to the lowest-ID surviving pane. A closed overlay may
        // have handed it to a tile behind the zoom, which does not keep it.
        if (self.zoom) |z| if (w == null or !contains(w.?.nodes, z)) self.unzoom();
        if (self.focus) |f| if (!self.visibleNow(f) or self.behindZoom(f)) {
            self.a.free(f);
            self.focus = null;
            self.refocus_due = true;
        };
        const heir = self.focus_heir;
        self.focus_heir = null;
        defer if (heir) |x| self.a.free(x);

        if (self.focus == null) if (w) |win| {
            const live = if (heir) |x| (if (contains(win.nodes, x)) x else null) else null;
            if (self.zoomedId() orelse live orelse lowest(win.nodes)) |id| {
                self.focus = try self.a.dupe(u8, id);
                self.refocus_due = true;
            }
        };

        try self.place();
        self.dirty = true;
    }

    /// Drop streams whose CLOSE has been sent and that are no longer shown.
    /// Hand the queued verb requests to `send` as NDJSON lines, oldest first.
    /// A request leaves the queue before its params are freed, so when `send`
    /// fails part-way the queue holds exactly the unsent requests and `deinit`
    /// frees each once (as `PaneStream.flush` does for frames).
    pub fn flushRequests(
        self: *App,
        ctx: anytype,
        comptime send: fn (@TypeOf(ctx), []const u8) anyerror!void,
    ) !void {
        var sent: usize = 0;
        defer {
            for (self.requests.items[0..sent]) |r| self.a.free(r.params);
            const left = self.requests.items.len - sent;
            std.mem.copyForwards(
                Request,
                self.requests.items[0..left],
                self.requests.items[sent..],
            );
            self.requests.items.len = left;
        }
        for (self.requests.items) |r| {
            const line = try std.fmt.allocPrint(
                self.a,
                "{{\"id\":{d},\"verb\":\"{s}\",\"params\":{s}}}",
                .{ r.id, r.verb, r.params },
            );
            defer self.a.free(line);
            try send(ctx, line);
            sent += 1;
        }
    }

    pub fn collect(self: *App) void {
        var i: usize = 0;
        while (i < self.panes.items.len) {
            const p = self.panes.items[i];
            const gone = !self.visibleNow(p.stream.pane) or
                (p.leaving and self.pane(p.stream.pane) != p);
            if (gone and p.stream.phase == .closed and p.stream.outbox.items.len == 0) {
                p.stream.deinit();
                self.a.destroy(self.panes.orderedRemove(i));
            } else i += 1;
        }
    }

    /// The server picks where a screen starts and moves one whose
    /// workspace goes (`screen.workspace_changed`). Only a terminal it
    /// places nowhere (no screen record, or no workspace for it) picks here.
    fn chooseWorkspace(self: *App) !void {
        const placed = self.placedOn();
        const held = struct {
            fn f(app: *const App, id: ?[]const u8) ?bool {
                return app.workspace(id orelse return null) != null;
            }
        }.f;
        const shown = Showing.decide(
            held(self, self.active) orelse false,
            held(self, self.want_workspace) orelse false,
            self.screen_id != null,
            held(self, placed),
        );
        if (shown == .keep) return;
        if (self.active) |id| self.a.free(id);
        self.active = null;
        switch (shown) {
            .keep, .none => return,
            .want, .placed => {
                const id = if (shown == .want) self.want_workspace.? else placed.?;
                self.active = try self.a.dupe(u8, id);
                return;
            },
            .pick => {},
        }
        // The lowest one no other screen shows, else the lowest.
        var best: ?*Workspace = null;
        for (self.workspaces.items) |*w| {
            const better = if (best) |b|
                (self.shownElsewhere(b.id) and !self.shownElsewhere(w.id)) or
                    (self.shownElsewhere(b.id) == self.shownElsewhere(w.id) and numberLess(w, b))
            else
                true;
            if (better) best = w;
        }
        if (best) |w| self.active = try self.a.dupe(u8, w.id);
    }

    fn parseWorkspace(self: *App, v: Value) !?Workspace {
        // A screen that targets a pane shows no workspace.
        if (self.target != .session) return null;
        const id = json.str(v, "workspace") orelse return error.BadEvent;
        const session = json.str(v, "session") orelse return error.BadEvent;
        if (!std.mem.eql(u8, session, self.target.session)) return null;
        const nodes_value = json.get(v, "nodes") orelse return error.BadEvent;
        if (nodes_value != .array) return error.BadEvent;
        const nodes = try self.a.alloc(layout.Node, nodes_value.array.items.len);
        var filled: usize = 0;
        errdefer {
            for (nodes[0..filled]) |n| if (n.pane) |p| self.a.free(p);
            self.a.free(nodes);
        }

        for (nodes_value.array.items, nodes) |item, *n| {
            const kind = json.str(item, "kind") orelse return error.BadEvent;
            n.* = .{
                .kind = if (std.mem.eql(u8, kind, "pane"))
                    .pane
                else if (std.mem.eql(u8, kind, "split"))
                    .split
                else
                    return error.BadEvent,
            };
            if (json.str(item, "axis")) |axis| n.axis = std.meta.stringToEnum(
                layout.Axis,
                axis,
            ) orelse return error.BadEvent;
            if (json.get(item, "first")) |x| n.first = try index(x);
            if (json.get(item, "second")) |x| n.second = try index(x);
            if (json.get(item, "ratio")) |x| n.ratio = std.math.cast(
                u16,
                try index(x),
            ) orelse return error.BadEvent;
            if (json.str(item, "pane")) |p| n.pane = try self.a.dupe(u8, p);
            filled += 1;
        }

        if (!layout.valid(nodes)) return error.BadEvent;
        const revision: u64 = if (json.get(v, "revision")) |r| @intCast(try index(r)) else 0;
        const owned_id = try self.a.dupe(u8, id);
        errdefer self.a.free(owned_id);
        const owned_name = try self.a.dupe(u8, json.str(v, "name") orelse "");
        errdefer self.a.free(owned_name);
        const number: u32 = if (json.get(v, "number")) |x|
            std.math.cast(u32, try index(x)) orelse return error.BadEvent
        else
            0;

        return .{
            .id = owned_id,
            .name = owned_name,
            .number = number,
            .session = try self.a.dupe(u8, session),
            .revision = revision,
            .nodes = nodes,
        };
    }

    fn upsert(self: *App, list: *std.ArrayList(Workspace), w: Workspace) !void {
        for (list.items) |*old| if (std.mem.eql(u8, old.id, w.id)) {
            // Revisions only increase; a stale replay never rolls topology back.
            if (w.revision != 0 and old.revision > w.revision) return w.deinit(self.a);
            // `workspace.layout_changed` carries no name and a name never changes.
            var next = w;
            if (w.name.len == 0 and old.name.len > 0) {
                const kept = self.a.dupe(u8, old.name) catch |err| {
                    w.deinit(self.a);
                    return err;
                };
                self.a.free(next.name);
                next.name = kept;
            }
            // Nor a number.
            if (next.number == 0) next.number = old.number;
            if (self.focus) |f| if (cycleHeir(old.nodes, next.nodes, f)) |x| {
                const owned = self.a.dupe(u8, x) catch |err| {
                    next.deinit(self.a);
                    return err;
                };
                if (self.focus_heir) |h| self.a.free(h);
                self.focus_heir = owned;
            };
            old.deinit(self.a);
            old.* = next;
            return;
        };
        list.append(self.a, w) catch |err| {
            w.deinit(self.a);
            return err;
        };
        sortList(list.items);
    }

    fn removeWorkspace(list: *std.ArrayList(Workspace), a: std.mem.Allocator, id: []const u8) void {
        for (list.items, 0..) |w, i| if (std.mem.eql(u8, w.id, id)) {
            w.deinit(a);
            _ = list.orderedRemove(i);
            return;
        };
    }

    /// One `state.snapshot` entity; an error means the entity is bad.
    fn snapshotEntity(self: *App, e: Value) !void {
        const t = json.str(e, "entity_type") orelse return;
        if (std.mem.eql(u8, t, "pane")) {
            const content = json.str(e, "content") orelse return error.BadEvent;
            const parsed = try std.json.parseFromSlice(Value, self.a, content, .{});
            defer parsed.deinit();
            try self.noteArchive(parsed.value);
            try self.shared.paneEntity(parsed.value);
            _ = try overlays.noteOverlay(self, parsed.value, false);
        } else if (std.mem.eql(u8, t, "key_hints")) {
            const content = json.str(e, "content") orelse return error.BadEvent;
            const parsed = try std.json.parseFromSlice(Value, self.a, content, .{});
            defer parsed.deinit();
            try self.shared.hintsChanged(parsed.value);
            self.dirty = true;
        } else if (std.mem.eql(u8, t, "program_status")) {
            const content = json.str(e, "content") orelse return error.BadEvent;
            const parsed = try std.json.parseFromSlice(Value, self.a, content, .{});
            defer parsed.deinit();
            try self.shared.programChanged(parsed.value);
            self.dirty = true;
        } else if (std.mem.eql(u8, t, "command")) {
            const content = json.str(e, "content") orelse return error.BadEvent;
            const parsed = try std.json.parseFromSlice(Value, self.a, content, .{});
            defer parsed.deinit();
            try self.shared.commandEntity(parsed.value);
            self.dirty = true;
        } else if (std.mem.eql(u8, t, "status") or std.mem.eql(u8, t, "notification")) {
            const content = json.str(e, "content") orelse return error.BadEvent;
            const parsed = try std.json.parseFromSlice(Value, self.a, content, .{});
            defer parsed.deinit();
            if (t[0] == 's')
                try self.shared.upsertSegment(parsed.value)
            else
                try self.shared.posted(parsed.value, self.now(), self.screen_id);
            self.dirty = true;
        } else if (std.mem.eql(u8, t, "screen")) {
            const content = json.str(e, "content") orelse return error.BadEvent;
            const parsed = try std.json.parseFromSlice(Value, self.a, content, .{});
            defer parsed.deinit();
            try self.noteScreenShows(
                json.str(parsed.value, "screen") orelse return error.BadEvent,
                json.str(parsed.value, "workspace"),
            );
        } else if (std.mem.eql(u8, t, "workspace") and self.target == .session) {
            const content = json.str(e, "content") orelse return error.BadEvent;
            const parsed = try std.json.parseFromSlice(Value, self.a, content, .{});
            defer parsed.deinit();
            if (try self.parseWorkspace(parsed.value)) |w| try self.upsert(&self.staged.?, w);
        } else if (std.mem.eql(u8, t, "session") and self.target == .session) {
            const content = json.str(e, "content") orelse return error.BadEvent;
            const parsed = try std.json.parseFromSlice(Value, self.a, content, .{});
            defer parsed.deinit();
            const sid = json.str(parsed.value, "session") orelse return error.BadEvent;
            try self.shared.sessionEntity(parsed.value);
            self.dirty = true;
            if (!std.mem.eql(u8, sid, self.target.session)) return;
            try ac.setOwned(self.a, &self.session_name, json.str(parsed.value, "name") orelse "");
            self.dirty = true;
        }
    }

    /// One event item from the `events` subscription.
    pub fn event(self: *App, item: Value) !void {
        const kind = json.str(item, "type") orelse return error.BadEvent;
        const data = json.get(item, "data") orelse Value{ .object = .empty };
        if (std.mem.eql(u8, kind, "state.snapshot")) {
            if (self.staged == null) {
                self.staged = .empty;
                // A snapshot replaces every shared chrome item.
                self.shared.reset();
                for (self.screens_shown.items) |x| x.deinit(self.a);
                self.screens_shown.clearRetainingCapacity();
                overlays.clearOverlays(self);
            }
            const entities = json.get(data, "entities") orelse return error.BadEvent;
            if (entities != .array) return error.BadEvent;
            // One bad entity must not drop the rest of the snapshot: skip
            // it. Only running out of memory aborts.
            for (entities.array.items) |e| {
                self.snapshotEntity(e) catch |err| {
                    const any: anyerror = err;
                    if (any == error.OutOfMemory) return err;
                };
            }
            return;
        }

        if (std.mem.eql(u8, kind, "stream.checkpoint")) {
            if (self.staged) |*staged| {
                for (self.workspaces.items) |w| w.deinit(self.a);
                self.workspaces.deinit(self.a);
                self.workspaces = staged.*;
                self.staged = null;
            }
            self.topology_ready = true;
        } else if (std.mem.eql(u8, kind, "workspace.created") or
            std.mem.eql(u8, kind, "workspace.layout_changed"))
        {
            const w = try self.parseWorkspace(data) orelse return;
            try self.upsert(if (self.staged) |*s| s else &self.workspaces, w);
        } else if (std.mem.eql(u8, kind, "pane.created") or
            std.mem.eql(u8, kind, "pane.placed") or
            std.mem.eql(u8, kind, "pane.raised"))
        {
            self.dirty = true;
            const created = std.mem.eql(u8, kind, "pane.created");
            if (created) try self.shared.paneCreated(data);
            if (std.mem.eql(u8, kind, "pane.placed")) try self.shared.layerChanged(kind, data);
            if (std.mem.eql(u8, kind, "pane.raised")) {
                const o = self.overlay(
                    json.str(data, "pane") orelse return error.BadEvent,
                ) orelse return;
                if (json.get(data, "z")) |z| o.z = @intCast(try index(z));
                return self.place();
            }
            if (!try overlays.noteOverlay(self, data, created)) return;
        } else if ((std.mem.eql(
            u8,
            kind,
            "pane.stashed",
        ) or std.mem.eql(u8, kind, "pane.shown")) and
            std.mem.eql(u8, json.str(data, "layer") orelse "", "float"))
        {
            // A float stashes out of the overlays and shows back in.
            try self.shared.layerChanged(kind, data);
            self.dirty = true;
            if (std.mem.eql(u8, kind, "pane.stashed")) {
                const id = json.str(data, "pane") orelse return error.BadEvent;
                if (!overlays.dropOverlay(self, id)) return;
            } else if (!try overlays.noteOverlay(self, data, false)) return;
        } else if (std.mem.eql(u8, kind, "pane.moved")) {
            try self.shared.paneMoved(data);
            self.dirty = true;
        } else if (std.mem.eql(u8, kind, "pane.removed")) {
            const id = json.str(data, "pane") orelse return error.BadEvent;
            if (self.want_focus) |x| if (std.mem.eql(u8, x.pane, id)) self.dropWantFocus();
            self.dropArchive(id);
            self.shared.removePane(id);
            self.dirty = true;
            if (!overlays.dropOverlay(self, id)) return;
        } else if (try self.chromeEvent(kind, data)) {
            self.dirty = true;
            return;
        } else if (std.mem.eql(u8, kind, "screen.moved")) {
            return self.screenMoved(data);
        } else if (std.mem.eql(u8, kind, "screen.workspace_changed")) {
            return self.workspaceChanged(data);
        } else if (std.mem.eql(u8, kind, "screen.detached")) {
            try self.noteScreenShows(json.str(data, "screen") orelse return error.BadEvent, null);
            // Another terminal took this screen's name over.
            const mine = self.screen_id orelse return;
            if (!std.mem.eql(u8, mine, json.str(data, "screen") orelse return) or self.quit != null)
                return;
            try self.detachAll();
            self.quit = "taken over";
            return;
        } else if (std.mem.eql(u8, kind, "server.stopping")) {
            try self.detachAll();
            self.server_stopped = true;
            if (self.quit == null) self.quit = "server stopped";
            return;
        } else if (std.mem.eql(u8, kind, "screen.popup")) {
            return self.screenPopup(data);
        } else if (std.mem.eql(u8, kind, "screen.run")) {
            return attach_keys.screenRun(self, data);
        } else if (std.mem.eql(u8, kind, "session.removed")) {
            const id = json.str(data, "session") orelse return error.BadEvent;
            self.shared.removeSession(id);
            self.dirty = true;
            if (self.target == .session and std.mem.eql(u8, id, self.target.session)) {
                // As in tmux: on to another session, else detach.
                if (self.quit == null)
                    if (self.nextSession(id)) |next| return self.switchSession(next);
                try self.detachAll();
                self.session_ended = true;
                self.quit = "session ended";
            }
            return;
        } else if (std.mem.eql(u8, kind, "workspace.removed")) {
            const id = json.str(data, "workspace") orelse return error.BadEvent;
            removeWorkspace(if (self.staged) |*s| s else &self.workspaces, self.a, id);
        } else if (std.mem.eql(u8, kind, "workspace.renamed")) {
            const id = json.str(data, "workspace") orelse return error.BadEvent;
            const name = json.str(data, "name") orelse return error.BadEvent;
            for ((if (self.staged) |*s| s else &self.workspaces).items) |*w| if (std.mem.eql(
                u8,
                w.id,
                id,
            )) {
                const owned = try self.a.dupe(u8, name);
                self.a.free(w.name);
                w.name = owned;
            };
            self.dirty = true;
            return pickers.refreshWorkspaces(self);
        } else return;

        if (self.staged == null) {
            self.prunePresses();
            try self.chooseWorkspace();
            try self.reconcile();
            try self.applyWantFocus();
            try self.applyWantWorkspace();
            try pickers.refreshWorkspaces(self);
        }
    }

    /// Shared-state events. False when `kind` is not one.
    fn chromeEvent(self: *App, kind: []const u8, data: Value) !bool {
        const is = std.mem.eql;
        if (is(u8, kind, "status.changed")) {
            try self.shared.upsertSegment(json.get(data, "segment") orelse return error.BadEvent);
        } else if (is(u8, kind, "status.clicked")) {
            try top_line.clicked(self, data);
        } else if (is(u8, kind, "status.cleared")) {
            self.shared.dropSegment(json.str(data, "id") orelse return error.BadEvent);
        } else if (is(u8, kind, "pane.tags_changed")) {
            try self.shared.tagsChanged(data);
        } else if (is(u8, kind, "pane.stashed") or is(u8, kind, "pane.shown")) {
            try self.shared.layerChanged(kind, data);
        } else if (is(u8, kind, "pane.attention_changed")) {
            try self.shared.attentionChanged(data);
            try self.clearSeenAttention(data);
        } else if (is(u8, kind, "program.status_changed")) {
            try self.shared.programChanged(data);
        } else if (is(u8, kind, "command.started")) {
            try self.shared.commandStarted(data);
        } else if (is(u8, kind, "pane.exited")) {
            try self.shared.paneExited(data);
        } else if (is(u8, kind, "command.finished")) {
            try self.shared.commandFinished(data);
        } else if (is(u8, kind, "pane.process_changed")) {
            try self.shared.processChanged(data);
        } else if (is(u8, kind, "pane.title_changed")) {
            try self.shared.titleChanged(data);
        } else if (is(u8, kind, "notify.posted")) {
            try self.shared.posted(data, self.now(), self.screen_id);
            try @import("host/root.zig").notify.forward(
                &self.host,
                self.a,
                data,
                self.screen_id,
            );
            try self.requestNotifyCounts();
        } else if (is(u8, kind, "pane.clipboard")) {
            try @import("host/root.zig").clipboard.forward(
                &self.host,
                self.a,
                data,
                self.screen_id,
            );
        } else if (is(u8, kind, "notify.closed")) {
            self.shared.dismiss(json.str(data, "id") orelse return error.BadEvent);
            try self.requestNotifyCounts();
        } else if (is(u8, kind, "notify.read")) {
            try self.requestNotifyCounts();
        } else if (is(u8, kind, "notify.dnd_changed")) {
            self.notifyDnd(data);
        } else if (is(u8, kind, "config.changed") or is(u8, kind, "config.reloaded")) {
            try self.requestConfig();
        } else if (is(u8, kind, "keys.changed")) {
            try self.requestKeys();
        } else if (is(u8, kind, "keys.hints_changed")) {
            try self.shared.hintsChanged(data);
        } else if (is(u8, kind, "theme.changed")) {
            try self.requestTheme();
        } else if (is(u8, kind, "session.created")) {
            try self.shared.sessionEntity(data);
        } else if (is(u8, kind, "session.tags_changed")) {
            try self.shared.sessionTags(data);
        } else if (is(u8, kind, "session.attention_changed")) {
            try self.shared.sessionAttention(data);
        } else if (is(u8, kind, "session.renamed")) {
            try self.shared.sessionRenamed(data);
            if (self.target == .session and
                is(u8, json.str(data, "session") orelse "", self.target.session))
            {
                try ac.setOwned(self.a, &self.session_name, json.str(data, "name") orelse "");
            }
        } else return false;

        return true;
    }

    /// Status-line and attention settings come from the daemon's config (`config.get`).
    pub fn requestConfig(self: *App) !void {
        for (std.enums.values(Reply.Config)) |section| {
            // Raw output draws nothing these settings change but images.
            if (self.raw and section != .images) continue;
            try self.requestKeyed(
                "config.get",
                .{ .config = section },
                .{ .key = @tagName(section) },
            );
        }
        try self.requestKeys();
    }

    /// The screen's `attach` settings; an unreadable reply keeps them.
    fn applyAttachConfig(self: *App, content: []const u8) !void {
        const parsed = std.json.parseFromSlice(
            Value,
            self.a,
            content,
            .{},
        ) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return,
        };
        defer parsed.deinit();
        const on = json.get(parsed.value, "host_title") orelse return;
        if (on == .bool) self.host_title.on = on.bool;
    }

    /// The screen's `layout` settings; an unreadable reply keeps them.
    fn applyLayoutConfig(self: *App, content: []const u8) !void {
        const parsed = std.json.parseFromSlice(layout.Config, self.a, content, .{
            .ignore_unknown_fields = true,
        }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return,
        };
        defer parsed.deinit();
        if (parsed.value.failure() != null) return;
        if (self.frames != parsed.value.frames) {
            self.frames = parsed.value.frames;
            self.dirty = true;
        }
        const on = parsed.value.gaps.enabled;
        const gaps = parsed.value.gaps.gaps();
        if (self.gaps_on == on and std.meta.eql(self.gaps, gaps)) return;
        self.gaps_on = on;
        self.gaps = gaps;
        try self.place();
        self.dirty = true;
    }

    /// The screen's `images` settings; an unreadable reply keeps them.
    fn applyImagesConfig(self: *App, content: []const u8) !void {
        const parsed = std.json.parseFromSlice(Images, self.a, content, .{
            .ignore_unknown_fields = true,
        }) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return,
        };
        defer parsed.deinit();
        if (std.meta.eql(self.images, parsed.value)) return;
        self.images = parsed.value;
        self.dirty = true;
    }

    /// Whether the host terminal can show images, as its answers said.
    pub fn setHostImages(self: *App, on: bool) void {
        if (self.host_images == on) return;
        self.host_images = on;
        self.dirty = true;
    }

    /// Whether this screen shows its panes' images, which their programs are
    /// told.
    pub fn drawsImages(self: *const App) bool {
        return self.images.show and self.host_images and self.chrome.mode == .truecolor;
    }

    /// Once per transport turn, before queued frames go out: every pane's
    /// stream knows whether this screen shows images, and its emulator how
    /// many to keep.
    pub fn syncImages(self: *App) !void {
        const on = self.drawsImages();
        for (self.panes.items) |p| {
            const stream = &p.stream;
            // Raw output that falls back to drawing starts from a snapshot
            // without the pane's cell size, and the server may never say it.
            // No image can be placed without one, so this terminal's stands
            // in for it, in the font size of the moment.
            if (stream.pane_cell == null or std.meta.eql(stream.pane_cell, p.guessed_cell)) {
                stream.pane_cell = stream.cell;
                p.guessed_cell = stream.cell;
            }
            // Sent once the stream is past its handshake, and on a change.
            try stream.setImages(on);
            // A client that only watches has no RESIZE to say it in, so it
            // asks for a snapshot, which says it too. Not for raw output: a
            // snapshot clears the host terminal.
            if (!stream.writer and
                stream.mode != .raw and
                stream.images != stream.reported_images)
                try stream.requestResync(.cell);
            try self.syncImageLimit(stream);
        }
    }

    fn syncImageLimit(self: *App, stream: *PaneStream) !void {
        const limit = self.images.limit();
        // The emulator of a snapshot on its way has the limit from before.
        if (stream.image_bytes == limit or stream.decoder != null) return;
        const more = limit > stream.image_bytes;
        stream.image_bytes = limit;
        const vt = stream.vt orelse return;
        try vt.setImageLimit(limit);
        // The server may hold images this one had no room for.
        if (more) try stream.requestResync(.cell);
    }

    /// The screen's `screens` settings; an unreadable reply keeps them.
    fn applyScreensConfig(self: *App, content: []const u8) !void {
        const parsed = std.json.parseFromSlice(
            Value,
            self.a,
            content,
            .{},
        ) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => return,
        };
        defer parsed.deinit();
        const on = json.get(parsed.value, "follow_move") orelse return;
        if (on == .bool) self.follow_move = on.bool;
    }

    /// With `attach.host_title`, the host's title is the focused pane's
    /// border title (`HostTitle`).
    fn syncHostTitle(self: *App) !void {
        if (self.raw) return;
        const p = if (self.host_title.on) self.focused() else null;
        const title = if (p) |x| self.borderTitle(x) else null;
        // Host bytes go out with the next frame.
        if (try self.host_title.sync(self.a, &self.host, title)) self.dirty = true;
    }

    /// The bar's notification counts (`notify.list` with the history) and
    /// do-not-disturb (`notify.dnd`), at attach and on every notify event;
    /// one request at a time.
    pub fn requestNotifyCounts(self: *App) !void {
        if (self.notify_pending) {
            self.notify_stale = true;
            return;
        }
        try self.requestKeyed("notify.list", .notify_counts, .{ .history = true });
        try self.requestKeyed("notify.dnd", .notify_dnd, struct {}{});
        self.notify_pending = true;
    }

    /// A `notify.dnd` result or `notify.dnd_changed` data; anything else
    /// (an identity that may not read it) keeps the mark as it is.
    fn notifyDnd(self: *App, v: Value) void {
        const on = json.get(v, "dnd") orelse return;
        if (on != .bool or on.bool == self.notify_dnd) return;
        self.notify_dnd = on.bool;
        self.dirty = true;
    }

    fn notifyCountsReply(self: *App, v: Value) !void {
        self.notify_pending = false;
        if (json.get(v, "ok")) |ok| {
            self.notify_counts = notify_history.counts(ok);
            self.dirty = true;
        }
        if (self.notify_stale) {
            self.notify_stale = false;
            try self.requestNotifyCounts();
        }
    }

    /// The daemon's theme for this screen (`theme.get`), at attach and on
    /// every `theme.changed`.
    pub fn requestTheme(self: *App) !void {
        try self.request("theme.get", struct {}{});
    }

    /// A `theme.get` result becomes the chrome's theme; the colour mode
    /// stays this screen's and the signal tag resolves against it at
    /// render. An unreadable reply keeps the theme.
    fn applyTheme(self: *App, ok: Value) !void {
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const name = json.str(ok, "name") orelse return;
        const colours = .{
            .kind = json.get(ok, "kind") orelse return,
            .roles = json.get(ok, "roles") orelse return,
            .hues = json.get(ok, "hues") orelse return,
            .ansi = json.get(ok, "ansi") orelse return,
        };

        const text = try std.json.Stringify.valueAlloc(arena.allocator(), colours, .{});
        const owned_name = try self.a.dupe(u8, name);
        errdefer self.a.free(owned_name);
        const t = term.theme.Theme.fromJson(
            arena.allocator(),
            text,
            owned_name,
        ) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => {
                self.a.free(owned_name);
                return;
            },
        };

        const slot = try self.a.create(term.theme.Theme);
        slot.* = t;
        self.freeTheme();
        self.theme_got = slot;
        self.chrome.theme = slot;
        self.look = lookOf(json.get(ok, "chrome"));
        if (json.get(ok, "transparent")) |x| self.look.transparent = x == .bool and x.bool;
        try self.reportColors();
    }

    /// The colours this screen paints panes in, which their programs are
    /// told (OSC 10/11/12, OSC 4, `CSI ? 996 n`). A truecolor screen paints
    /// the default cells in the theme and a 256-colour one in the palette
    /// entries nearest to it, and reports what it paints; any other screen,
    /// and a raw stream, leaves them to the host terminal, so they are what
    /// the host reported, or none. A transparent ground is the host's on
    /// every screen, and a transparent 256-colour screen leaves the text
    /// colour to the host too.
    pub fn paintedColors(self: *const App) ?pane_stream.Colors {
        if (self.raw) return self.host_colors;
        switch (self.chrome.mode) {
            .truecolor => {
                var colors = chrome_theme.paneColors(self.chrome.theme);
                if (self.look.transparent) colors.bg = if (self.host_colors) |h| h.bg else null;
                return colors;
            },
            .ansi256 => {
                if (self.look.transparent) return self.host_colors;
                return chrome_theme.paneColors256(self.chrome.theme, self.host_colors);
            },
            .ansi16, .none => return self.host_colors,
        }
    }

    /// Whether this screen paints panes' default cells and ANSI 0 to 15
    /// from the theme: only a truecolor one, and never a raw stream.
    pub fn paintsTheme(self: *const App) bool {
        return !self.raw and self.chrome.mode == .truecolor;
    }

    /// Whether this screen paints the grounds (`bg`, `bg_pane`, `fg`) itself:
    /// a truecolor one, or a 256-colour one that is not transparent; never a
    /// raw stream.
    pub fn paintsGrounds(self: *const App) bool {
        return !self.raw and styles.paintsGrounds(self.chrome, self.look.transparent);
    }

    /// What the host probe found: the host's colours and the colour depth
    /// its answers gave (`theme.Mode.detect`).
    pub fn setHostColors(self: *App, colors: ?pane_stream.Colors, depth: term.theme.Mode) !void {
        self.host_colors = colors;
        if (depth != self.chrome.mode) {
            self.chrome.mode = depth;
            self.dirty = true;
        }
        try self.reportColors();
    }

    /// The host terminal is dark or light (null: it did not say). The next
    /// `screen.size` tells the daemon, whose theme follows it in `auto`.
    pub fn setHostScheme(self: *App, scheme: ?chrome_theme.Scheme) void {
        self.host_scheme = scheme;
    }

    /// The host switched scheme. A screen that leaves panes' colours (or
    /// its ground) to the host asks it for them again (`reprobe_host`).
    pub fn hostSchemeSwitched(self: *App) void {
        if (!self.raw and (self.chrome.mode != .truecolor or self.look.transparent))
            self.reprobe_host = true;
    }

    /// Every pane's stream reports the colours this screen paints it in; a
    /// change reaches live panes without a resync.
    pub fn reportColors(self: *App) !void {
        const colors = self.paintedColors();
        for (self.panes.items) |p| try p.stream.setColors(colors);
    }

    /// A `theme.get` reply's `chrome` object; what it lacks keeps the
    /// defaults.
    fn lookOf(v: ?Value) chrome_theme.Look {
        var out: chrome_theme.Look = .{};
        const o = v orelse return out;
        if (json.str(o, "signal")) |x| out.signal = chrome_theme.Signal.parse(x);
        if (json.str(o, "float_border")) |x| out.float_border = std.meta.stringToEnum(
            chrome_theme.FloatBorder,
            x,
        ) orelse .rounded;
        if (json.str(o, "focus_border")) |x| out.focus_border = std.meta.stringToEnum(
            chrome_theme.FocusBorder,
            x,
        ) orelse .heavy;
        return out;
    }

    fn freeTheme(self: *App) void {
        const t = self.theme_got orelse return;
        self.a.free(t.name);
        self.a.destroy(t);
        self.theme_got = null;
    }

    /// Every layer's tables, resolved here against the focused pane.
    pub fn requestKeys(self: *App) !void {
        try self.request("keys.list", struct {}{});
    }

    pub fn now(self: *const App) i64 {
        return self.fixed_now orelse @import("../core/root.zig").clock.monotonicMs();
    }

    /// Once per transport turn: redraw when the clock's minute changes, a
    /// notification expires, or the leader popup comes up or goes away.
    pub fn tick(self: *App) void {
        self.hold.tick(self.holdNow());
        if (self.app_glyphs.tick()) self.dirty = true;

        if (self.focused()) |p| p.timed_gen = p.hold_gen;
        if (self.keyboard.router.tick(self.now())) self.dirty = true;
        if (self.picker) |p| if (p.kind == .workspace and
            self.now() >= p.preview.next) pickers.requestPreview(self) catch {};
        self.useNextKeymap();
        self.syncPopup();
        self.syncHostTitle() catch {};
        const minute = @divFloor(top_line.wallSeconds(), 60);
        if (minute != self.top_line.shown_minute) self.dirty = true;
        // Toasts hidden by a modal surface wait: their time does not run
        // until it closes.
        const held = toast_stack.toastsHeld(self);
        if (self.toasts.wait(&self.shared, held, self.now())) self.dirty = true;

        if (self.shared.notes.items.len > 0) {
            const before = self.shared.notes.items.len;
            _ = self.shared.newest(self.now());
            if (self.shared.notes.items.len != before) self.dirty = true;
        }
    }

    /// Once per transport turn, before queued frames go out: ask for history
    /// that a stream lost, each on its own settle time.
    pub fn recoverBackfill(self: *App) !void {
        for (self.panes.items) |p| try p.stream.recoverBackfill(self.now());
    }

    /// When `tick` must run next for the popup or `keys.timeout_ms`, or
    /// `recoverBackfill` for a stream; null when nothing is waiting, so an
    /// open popup costs no wakeups.
    pub fn nextWake(self: *const App) ?i64 {
        var wake = self.popup.nextWake();
        if (self.hold.since) |since| if (self.holdInput()) {
            wake = if (wake) |w| @min(w, since + hold_limit_ms) else since + hold_limit_ms;
        };
        if (self.keyboard.router.nextDeadline()) |deadline|
            wake = if (wake) |w|
                @min(w, deadline)
            else
                deadline;
        if (self.picker) |p| if (p.kind == .workspace) {
            wake = if (wake) |w| @min(w, p.preview.next) else p.preview.next;
        };
        for (self.panes.items) |p| if (p.stream.recoveryDeadline()) |deadline| {
            wake = if (wake) |w| @min(w, deadline) else deadline;
        };
        for (self.panes.items) |p| if (p.damaged) if (p.sync_since) |since| {
            wake = if (wake) |w| @min(w, since + sync_limit_ms) else since + sync_limit_ms;
        };
        return wake;
    }

    /// The which-key menu, full width at the bottom of the dimmed pane area: groups in
    /// columns, headers in `muted` bold, keys in `fg` bold, labels in `fg_dim`, `›`
    /// on keys that open a level, empty groups faint. Never the signal.
    fn drawLeader(self: *App, surface: *Surface) !void {
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const a = arena.allocator();
        const area = self.surfaceArea();
        try self.dimBehind(surface, area);
        if (area.width < 8 or area.height < 3) return;
        const m = try self.overlayModel(a);
        const lay = try leader_overlay.layout(a, m.groups, m.title, area.width, area.height);
        // Full width, at the bottom of the pane area: just above the key line.
        const outer = surface_frame.place(.w, area, lay.height -| 2);
        try self.drawFrame(surface, outer, m.title, "");
        const ground = styles.floatGround(self.chrome, self.look.transparent).bg;
        const c = self.chrome;
        var key = c.text(c.theme.roles.fg);
        key.bg = ground;
        key.bold = true;
        var head = c.mutedText();
        head.bg = ground;
        head.bold = true;
        var label = c.text(c.theme.roles.fg_dim);
        label.bg = ground;
        var dim = c.faintText();
        dim.bg = ground;
        const right = outer.x + outer.width -| 2;
        const bottom = outer.y + outer.height -| 1;
        for (m.groups, lay.groups) |g, p| {
            const x = outer.x + p.x;
            if (x >= right) continue;
            const w = @min(p.width, right - x);
            var y = outer.y + p.y;
            if (y >= bottom) continue;
            try surface.text(.{ .x = x, .y = y, .width = w, .height = 1 }, try g.header(a), head);
            for (g.rows) |r| {
                y += 1;
                if (y >= bottom) break;
                try surface.text(
                    .{ .x = x, .y = y, .width = w, .height = 1 },
                    r.keys,
                    if (r.dim) dim else key,
                );
                const lx = x + p.key_width + 1;
                if (lx >= x + w) continue;
                const text = if (r.more)
                    try std.fmt.allocPrint(a, "{s} ›", .{r.label})
                else
                    r.label;
                try surface.text(
                    .{ .x = lx, .y = y, .width = x + w - lx, .height = 1 },
                    text,
                    if (r.dim) dim else label,
                );
            }
        }
    }

    fn noteArchive(self: *App, v: Value) !void {
        const id = json.str(v, "pane") orelse return error.BadEvent;
        const meta = json.get(v, "recovery") orelse return;
        const process = std.meta.stringToEnum(
            @FieldType(Archive, "process_state"),
            json.str(meta, "process_state") orelse return error.BadEvent,
        ) orelse return error.BadEvent;
        const text = std.meta.stringToEnum(
            @FieldType(Archive, "text_state"),
            json.str(meta, "text_state") orelse return error.BadEvent,
        ) orelse return error.BadEvent;
        const cut_rows = if (json.get(meta, "cut_rows")) |count| try index(count) else 0;
        const captured: ?i64 = if (json.get(meta, "captured_at_ms")) |t|
            (if (t == .integer) t.integer else null)
        else
            null;
        self.dropArchive(id);
        const owned = try self.a.dupe(u8, id);
        errdefer self.a.free(owned);
        try self.archives.append(
            self.a,
            .{
                .pane = owned,
                .process_state = process,
                .text_state = text,
                .cut_rows = cut_rows,
                .captured_at_ms = captured,
            },
        );
        self.dirty = true;
    }

    fn dropArchive(self: *App, id: []const u8) void {
        for (self.archives.items, 0..) |x, i| if (std.mem.eql(u8, x.pane, id)) {
            self.a.free(x.pane);
            _ = self.archives.orderedRemove(i);
            return;
        };
    }

    pub fn archive(self: *const App, id: []const u8) ?Archive {
        for (self.archives.items) |x| if (std.mem.eql(u8, x.pane, id)) return x;
        return null;
    }

    // ------------------------------------------------------------ control

    pub fn control(self: *App, line: []const u8) !void {
        const parsed = try std.json.parseFromSlice(Value, self.a, line, .{});
        defer parsed.deinit();
        const v = parsed.value;
        if (json.get(v, "item")) |item| return self.event(item);
        const id = json.get(v, "id") orelse return;
        if (id != .integer) return;
        for (self.pending.items, 0..) |p, i| if (p.id == id.integer) {
            _ = self.pending.orderedRemove(i);
            if (std.mem.eql(u8, p.verb, "pane.resize")) {
                // A refused or empty press leaves the tree alone: forget it.
                // A moving one waits for the revision its reply names.
                const ok = json.get(v, "ok");
                const moved = if (ok) |o|
                    (if (json.get(o, "moved")) |m| m == .integer and m.integer > 0 else false)
                else
                    false;
                const revision = if (ok) |o|
                    (if (json.get(o, "revision")) |r| (if (r == .integer and
                        r.integer >= 0) @as(?u64, @intCast(r.integer)) else null) else null)
                else
                    null;
                if (moved and revision != null) {
                    for (self.presses.items) |*x| if (x.id == p.id) {
                        x.expect = revision.?;
                    };
                    self.prunePresses();
                } else self.dropPress(p.id);
            }
            if (p.reply == .prompt) {
                if (json.get(v, "ok")) |ok| {
                    var buf: [160]u8 = undefined;
                    self.say("{s}", .{command_prompt.okLine(&buf, p.verb, ok)});
                } else if (errorCode(v)) |code| self.say(
                    "{s}: {s}",
                    .{ p.verb, code },
                );
                return;
            }
            if (std.mem.eql(u8, p.verb, "screen.ticket")) return self.ticketReply(p.id, v);
            if (p.reply == .preview) return pickers.previewReply(self, v);
            if (p.reply == .focus) if (json.get(v, "ok")) |ok| return self.wantFocus(ok);
            if (p.reply == .visit) return self.visitReply(v);
            if (p.reply == .follow) if (json.get(v, "ok")) |ok| return self.followMove(ok);
            if (p.reply == .restored)
                if (json.get(v, "ok")) |ok| return minimized.restored(self, ok);
            if (std.mem.eql(u8, p.verb, "keys.list")) {
                // An older daemon or a pane-scoped identity keeps the built-ins.
                if (json.get(v, "ok")) |ok| try self.applyKeys(ok);
                return;
            }
            if (p.reply == .attention) if (json.get(v, "ok")) |ok| return self.jumpAttention(ok);
            if (p.reply == .tagged)
                if (json.get(v, "ok")) |ok| return self.runTagged(p.reply.tagged, ok);
            if (p.reply == .notify_counts) return self.notifyCountsReply(v);
            if (p.reply == .notify_dnd) return if (json.get(v, "ok")) |ok| self.notifyDnd(ok);
            if (p.reply == .close_session) return self.closeSessionReply(v);
            if (p.reply == .quit)
                return if (std.mem.eql(u8, p.verb, "pane.list"))
                    self.quitPanesReply(v)
                else
                    self.quitReply(v);
            if (p.reply == .new_session) return self.newSessionReply(p.verb, v);
            if (std.mem.eql(u8, p.verb, "session.list")) {
                const ok = json.get(v, "ok") orelse {
                    if (errorCode(v)) |code| self.say(
                        "session-picker: {s}",
                        .{code},
                    );
                    return;
                };
                return switch (p.reply) {
                    .cycle => |c| self.cycleSession(ok, c.forward, c.here),
                    .dropdown => |x| pickers.openSessions(self, ok, x),
                    else => pickers.openSessions(self, ok, null),
                };
            }
            if (p.reply == .screens) {
                const l = p.reply.screens;
                const ok = json.get(v, "ok") orelse {
                    if (errorCode(v)) |code| self.say(
                        "{s}: {s}",
                        .{ commandName(.{ .local = l }), code },
                    );
                    return;
                };
                return self.screenMove(l, ok);
            }
            if (std.mem.eql(u8, p.verb, "theme.get")) {
                try self.applyTheme(json.get(v, "ok") orelse return);
                self.dirty = true;
                return;
            }
            if (std.mem.eql(u8, p.verb, "config.get")) {
                // Unreadable config keeps the defaults silently.
                const ok = json.get(v, "ok") orelse return;
                // Only the sections this screen asked for; a bound
                // `config.get` is the user's own.
                const section = switch (p.reply) {
                    .config => |c| c,
                    else => return,
                };
                if (section == .attach)
                    return self.applyAttachConfig(json.str(ok, "content") orelse return);
                if (section == .screens)
                    return self.applyScreensConfig(json.str(ok, "content") orelse return);
                if (section == .layout)
                    return self.applyLayoutConfig(json.str(ok, "content") orelse return);
                if (section == .images)
                    return self.applyImagesConfig(json.str(ok, "content") orelse return);
                if (section == .launchpad) {
                    try self.app_glyphs.setEntries(json.str(ok, "content") orelse return);
                    self.dirty = true;
                    return;
                }
                self.shared.applyConfig(
                    @tagName(section),
                    json.str(ok, "content") orelse return,
                ) catch |err| if (err == error.OutOfMemory) return err;
                try self.place();
                self.dirty = true;
                return;
            }
            // A refused size report (an older daemon, a workspace just gone) is not news.
            if (std.mem.eql(u8, p.verb, "screen.size")) return;
            if (p.reply == .raise) return;
            if (errorCode(v)) |code| {
                // A refused move or resize puts the float back.
                if (p.reply == .float_fix)
                    for (self.overlays.list.items) |*o| if (o.place_id == p.id) {
                        o.placing = 0;
                        if (!float_place.dragging(self, o.pane)) o.pinned = null;
                        try self.place();
                        self.dirty = true;
                    };
                self.say("{s}: {s}", .{ p.verb, code });
            }
            return;
        };
    }

    pub fn request(self: *App, verb: []const u8, params: anytype) !void {
        return self.requestKeyed(verb, .none, params);
    }

    pub fn requestKeyed(self: *App, verb: []const u8, reply: Reply, params: anytype) !void {
        const bytes = try std.json.Stringify.valueAlloc(self.a, params, .{});
        return self.queueRequest(verb, reply, bytes);
    }

    /// Like `requestKeyed`, but null optional fields are left out of the
    /// params: the verb schemas refuse null where a field may be absent.
    fn requestOmitNull(self: *App, verb: []const u8, reply: Reply, params: anytype) !void {
        return self.queueRequest(verb, reply, try json.omitNull(self.a, params));
    }

    /// Opens this screen's shell in a pane a human asked for by hand.
    fn openShell(self: *App, verb: []const u8, reply: Reply, at: ShellPane) !void {
        var params = at;
        const argv = [_][]const u8{self.shell};
        params.argv = &argv;
        return self.requestOmitNull(verb, reply, params);
    }

    /// Queue a request whose params `bytes` (owned) are already JSON.
    pub fn queueRequest(self: *App, verb: []const u8, reply: Reply, bytes: []u8) !void {
        errdefer self.a.free(bytes);
        try self.pending.ensureUnusedCapacity(self.a, 1);
        try self.requests.append(
            self.a,
            .{ .id = self.next_request, .verb = verb, .params = bytes },
        );
        self.pending.appendAssumeCapacity(
            .{ .id = self.next_request, .verb = verb, .reply = reply },
        );
        self.next_request += 1;
    }

    pub fn frame(self: *App, stream: u32, kind: u16, payload: []const u8) !void {
        const p = self.streamPane(stream) orelse return;
        const before = Look.of(p);
        const recovering = p.stream.recovering;
        const phase_before = p.stream.phase;
        const resyncs_before = p.stream.resyncs;
        p.stream.handle(kind, payload) catch |err| {
            if (err == error.OutOfMemory or err == error.WriteFailed) return err;
            // A broken stream fails alone; the others keep running.
            try p.stream.detach();
            self.say("{s}: stream error {s}", .{ p.stream.pane, @errorName(err) });
        };

        if ((phase_before != .snapshot and p.stream.phase == .snapshot) or
            p.stream.resyncs != resyncs_before) p.hold_gen +%= 1;
        // After a reflow, partial history numbered rows differently under the
        // same epoch number, so a scroll or selection would point elsewhere.
        if (recovering and !p.stream.recovering) _ = p.follow();

        p.sync_since = if (p.stream.vt) |vt|
            if (vt.syncOutput() catch false)
                p.sync_since orelse self.now()
            else
                null
        else
            null;

        if (std.meta.eql(before, Look.of(p))) {
            p.damaged = true;
            self.pane_damage = true;
        } else self.dirty = true;

        if (self.target == .pane and
            p.stream.phase == .closed and
            p.stream.closed != null and
            !std.mem.eql(u8, p.stream.closed.?, "detached"))
        {
            self.quit = "pane closed";
            self.exit_status = if (std.mem.eql(u8, p.stream.closed.?, "denied.read"))
                4
            else if (std.mem.eql(u8, p.stream.closed.?, "not_found.pane"))
                3
            else
                0;
        }
    }

    // ------------------------------------------------------------ geometry

    /// The host terminal's cell size, for mouse pixel reports and each pane's
    /// pixel size. A change reaches live panes.
    pub fn setHostGeometry(self: *App, g: Vt.MouseGeometry) !void {
        self.mouse_geometry = g;
        for (self.panes.items) |p| try p.stream.setCell(hostCell(g));
    }

    pub fn resize(self: *App, cols: u16, rows: u16) !void {
        self.cols = @max(cols, 1);
        self.rows = @max(rows, 1);
        try self.place();
        self.dirty = true;
    }

    /// Whether the terminal is under the floor: only the notice is drawn,
    /// and panes keep their last size and keep running.
    pub fn belowFloor(self: *const App) bool {
        return !self.raw and (self.cols < self.floor.cols or self.rows < self.floor.rows);
    }

    /// The status line's row, or null when it is off.
    pub fn statusRow(self: *const App) ?u16 {
        if (self.raw) return null;
        return switch (self.shared.status.position) {
            .off => null,
            .top => 0,
            .bottom => self.rows - 1,
        };
    }

    /// The gaps this screen lays out with: the configured ones, or none when
    /// the screen is narrower than `fold_below`, so tiles share their lines
    /// and the outer frame sits at the edge. Floats, popups and toasts keep
    /// their moat; the server measures with the configured gaps, never folded.
    pub fn liveGaps(self: *const App) layout.Gaps {
        return if (self.cols < self.fold_below) layout.Gaps.none else self.gaps;
    }

    /// Whether tiles have no frames: with the gaps off, at any width, panes
    /// lie edge to edge under a title row, parted by one-cell lines. Gaps of
    /// size 0, and the fold of a narrow screen, keep the frames.
    pub fn hairlines(self: *const App) bool {
        return !self.gaps_on;
    }

    /// Whether tiles' frames are drawn thin: `layout.frames` asks for it, no
    /// two frames share a line (an inner gap on both axes), the screen draws
    /// more than ASCII, and it has colour, the thin focus cue.
    pub fn thinFrames(self: *const App) bool {
        const gaps = self.liveGaps();
        return self.frames == .thin and gaps.inner.rows > 0 and gaps.inner.cols > 0 and
            self.support.heavy and self.chrome.mode != .none;
    }

    /// A bar (the status line or the key line) on row `y`: the screen's width
    /// less the outer gap's columns at each end, which stay ground. With no
    /// outer gap, or too narrow a screen to leave anything, it spans the screen.
    pub fn barRect(self: *const App, y: u16) Rect {
        const margin: u16 = self.liveGaps().outer.cols;
        if (self.cols <= 2 *| margin) return .{ .y = y, .width = self.cols, .height = 1 };
        return .{ .x = margin, .y = y, .width = self.cols - 2 * margin, .height = 1 };
    }

    /// The terminal ground (`bg`) that margins and gaps are drawn on; the
    /// terminal's own with a transparent theme.
    pub fn groundStyle(self: *const App) Style {
        if (self.look.transparent) return .{};
        return .{ .bg = styles.outerGround(self.chrome) };
    }

    /// What the area under the tiles is cleared to: `bg` for the gaps and
    /// margins when the screen paints the theme, else (a pane on its own,
    /// a screen that leaves grounds to the host) the default ground.
    fn gapStyle(self: *const App) Style {
        if (self.target != .session or !self.paintsGrounds()) return .{};
        return self.groundStyle();
    }

    /// Gives the inside of every tile's frame `bg_pane`, which is what
    /// default cells are painted in. The frame's line cells stay on the
    /// gap ground (`onGround` finishes them once they are drawn), except a
    /// thin frame's, which are on `bg_pane` too.
    fn fillFrames(self: *App, surface: *Surface, zoomed_pane: ?*PaneView) !void {
        if (self.target != .session) return;
        if (zoomed_pane) |z| return fillInside(surface, z);
        const w = self.activeWorkspace() orelse return;
        for (w.nodes) |n| if (n.kind == .pane) if (self.pane(n.pane.?)) |p|
            try fillInside(surface, p);
    }

    fn fillInside(surface: *Surface, p: *const PaneView) !void {
        const r = p.shown();
        if (r.width == 0 or r.height == 0) return;
        try surface.clear(r.region(), .{});
    }

    /// Gives the cells of `r` that still have the default background the
    /// gap ground (`bg`): the text of the title, marks and padding of a
    /// frame's line and the hints of an empty workspace sit on it, not on
    /// `bg_pane`. Cells that set their own background keep it.
    fn onGround(self: *const App, surface: *Surface, r: term.Region) !void {
        const ground = self.gapStyle().bg;
        if (std.meta.eql(ground, term.Color.default)) return;
        const right = @min(@as(u32, r.x) + r.width, surface.width);
        const bottom = @min(@as(u32, r.y) + r.height, surface.height);
        for (r.y..bottom) |y| for (r.x..right) |x| {
            var cell = surface.get(@intCast(x), @intCast(y)) orelse continue;
            if (!std.meta.eql(cell.style.bg, term.Color.default) or cell.style.reverse) continue;
            cell.style.bg = ground;
            try surface.put(@intCast(x), @intCast(y), cell);
        };
    }

    /// `onGround` on the ring of cells around a tile's inside.
    fn ringOnGround(self: *const App, surface: *Surface, r: Rect) !void {
        if (r.width == 0 or r.height == 0) return;
        const x = r.x -| 1;
        const y = r.y -| 1;
        const w = r.x + r.width + 1 - x;
        const h = r.y + r.height + 1 - y;
        try self.onGround(surface, .{ .x = x, .y = y, .width = w, .height = 1 });
        try self.onGround(surface, .{ .x = x, .y = y + h - 1, .width = w, .height = 1 });
        try self.onGround(surface, .{ .x = x, .y = y, .width = 1, .height = h });
        try self.onGround(surface, .{ .x = x + w - 1, .y = y, .width = 1, .height = h });
    }

    /// The rows of a pane without a lower frame line (a pushing drawer's, a
    /// tile's between hairlines) that the key line covers.
    fn coveredRows(self: *const App, r: Rect) u16 {
        const key = self.keyLineRow() orelse return 0;
        const lower = r.y +| r.height;
        if (lower <= key) return 0;
        return @min(lower - key, r.height -| 1);
    }

    /// How many rows a tile's lower frame line is drawn above the bottom of
    /// its rectangle, so that one gap row stays between it and the key line
    /// (none when there is no outer gap). The panes are not resized: the
    /// frame covers their last rows, which are not drawn.
    pub fn frameLift(self: *const App, r: Rect) u16 {
        if (self.hairlines()) return self.coveredRows(r);
        const key = self.keyLineRow() orelse return 0;
        const gap: u16 = @intFromBool(self.liveGaps().outer.rows > 0);
        const lower = r.y +| r.height;
        const limit = key -| 1 -| gap;
        if (lower <= limit) return 0;
        return @min(lower - limit, r.height -| 1);
    }

    /// The key line's row, or null when it is off, not needed now
    /// (`key_line.needed`) or the terminal is too short for it. It is drawn
    /// over the bottom row of the panes (above a bottom status line), so
    /// no pane is resized when it comes or goes. A float or popup that
    /// reaches that row is moved up above it (`place`); one as tall as the
    /// workspace area has no room to move, so the line folds while it shows.
    pub fn keyLineRow(self: *const App) ?u16 {
        if (self.raw or !self.shared.status.keys_line or self.rows < 3) return null;
        if (!key_line.needed(attach_keys.keyLineNeeds(self))) return null;
        const status = self.statusRow();
        const below: u16 = @intFromBool(status != null and status.? == self.rows - 1);
        const y = self.rows - 1 - below;
        const top = self.paneArea().y;
        for (self.overlays.list.items) |*o| {
            if (o.layer == .drawer or !self.overlayVisible(o)) continue;
            if (float_geometry.clearOfRow(o.outer, y, top) == null) return null;
        }
        return y;
    }

    /// The pane area less the key line's row: where the which-key menu,
    /// pickers, the prompt and confirm boxes go, so the line stays visible.
    pub fn surfaceArea(self: *const App) Rect {
        var r = self.paneArea();
        if (self.keyLineRow()) |y| if (r.height > 0 and y == r.y + r.height - 1) {
            r.height -= 1;
        };
        return r;
    }

    /// The workspace area less the session drawers that push it aside.
    pub fn paneArea(self: *const App) Rect {
        var r = self.fullArea();
        if (self.shownDrawer(.left)) |o| if (self.pushing(o)) {
            const lost = self.drawerLoss(o);
            r.x += lost;
            r.width -|= lost;
        };
        if (self.shownDrawer(.right)) |o| if (self.pushing(o)) {
            r.width -|= self.drawerLoss(o);
        };
        return r;
    }

    /// The columns a pushing drawer takes from the workspace area: its
    /// panel and the inner gap between its edge line and the tiles' frame,
    /// less the tiles' own outer gap on that side.
    fn drawerLoss(self: *const App, o: *const Overlay) u16 {
        const gaps = self.liveGaps();
        return self.drawerCols(o) +| gaps.inner.cols -| gaps.outer.cols;
    }

    /// Whether drawer `o` pushes the tiled area aside rather than being
    /// drawn over it: the workspace area is `drawer_push_cols` wide or
    /// more, and `o` was not drawn as an overlay by `decideDrawers`.
    pub fn pushing(self: *const App, o: *const Overlay) bool {
        return self.fullArea().width >= drawer_push_cols and !o.overlaid;
    }

    /// What `decideDrawers` decides from: the area's width and, per slot,
    /// a shown drawer's opening order and width.
    const DrawerKey = struct {
        cols: u16,
        left: ?struct { seq: u64, width: float_geometry.Size },
        right: ?struct { seq: u64, width: float_geometry.Size },
    };

    /// Decides again which shown drawers push. A lone drawer pushes at
    /// `drawer_push_cols` or more. With two, the one opened earlier pushes
    /// and the other pushes only if every tile of every workspace keeps
    /// `drawer_min_tile` columns inside its frame with both pushing; else
    /// it is drawn as an overlay. It is taken when the screen's width, or
    /// a drawer's opening, closing or width changes, and kept while a
    /// split changes.
    fn decideDrawers(self: *App) !void {
        if (self.target != .session) return;
        const slots = [_]float_geometry.Slot{ .left, .right };
        for (slots) |slot| if (self.shownDrawer(slot)) |o| if (o.seq == 0) {
            self.drawer_seq += 1;
            o.seq = self.drawer_seq;
        };
        const l = self.shownDrawer(.left);
        const r = self.shownDrawer(.right);
        const key: DrawerKey = .{
            .cols = self.fullArea().width,
            .left = if (l) |o| .{ .seq = o.seq, .width = o.geometry.width } else null,
            .right = if (r) |o| .{ .seq = o.seq, .width = o.geometry.width } else null,
        };
        if (std.meta.eql(self.drawer_key, key)) return;
        self.drawer_key = key;
        for (self.overlays.list.items) |*o| o.overlaid = false;
        const first = l orelse return;
        const last = r orelse return;
        if (key.cols < drawer_push_cols) return;
        const second = if (first.seq < last.seq) last else first;
        // With both pushing, as the flags stand now.
        const area = self.tiledArea();
        for (self.workspaces.items) |w| {
            var lay = try geometry.compute(self.a, w.nodes, area, self.liveGaps());
            defer lay.deinit(self.a);
            for (lay.leaves.items) |leaf| if (leaf.rect.width < drawer_min_tile) {
                second.overlaid = true;
                return;
            };
        }
    }

    /// The newest drawer of this session in `slot`, shown here or not.
    pub fn sessionDrawer(self: *const App, slot: float_geometry.Slot) ?*Overlay {
        if (self.target != .session) return null;
        var found: ?*Overlay = null;
        for (self.overlays.list.items) |*o| if (o.drawer) |d| if (d.slot == slot and
            std.mem.eql(u8, d.session, self.target.session))
        {
            found = o;
        };
        return found;
    }

    fn shownDrawer(self: *const App, slot: float_geometry.Slot) ?*Overlay {
        const o = self.sessionDrawer(slot) orelse return null;
        return if (o.shown) o else null;
    }

    /// A drawer's panel: flush against its side of the screen, from the
    /// row of the tiles' top frame lines to the bottom of the workspace
    /// area. Its width counts its edge line.
    fn drawerRect(self: *const App, o: *const Overlay) Rect {
        const full = self.fullArea();
        const w = @min(self.drawerCols(o), full.width);
        const x = if (o.drawer.?.slot == .left) full.x else full.x + full.width - w;
        const rows: u16 = self.liveGaps().outer.rows;
        return .{
            .x = x,
            .y = full.y +| rows,
            .width = w,
            .height = full.height -| rows,
        };
    }

    /// The columns a drawer's width gives it here: its width clamped to
    /// its min/max columns and to the room the screen has.
    pub fn drawerCols(self: *const App, o: *const Overlay) u16 {
        return self.clampDrawer(o, o.geometry.width.of(self.fullArea().width));
    }

    fn clampDrawer(self: *const App, o: *const Overlay, want: u16) u16 {
        const full = self.fullArea();
        const gaps = self.liveGaps();
        const most = if (self.pushing(o))
            full.width +| gaps.outer.cols -| gaps.inner.cols -| drawer_min_rest
        else
            full.width;
        const d = o.drawer.?;
        return float_geometry.drawerCols(want, d.min_width, d.max_width, most);
    }

    /// The columns that put drawer `o`'s edge line under column `x`,
    /// clamped as `drawerCols` clamps.
    pub fn drawerColsAt(self: *const App, o: *const Overlay, x: i16) u16 {
        const full = self.fullArea();
        const at: i32 = x;
        const left: i32 = full.x;
        const right: i32 = @as(i32, full.x) + full.width - 1;
        const base = (if (o.drawer.?.slot == .left) at - left else right - at) + 1;
        return self.clampDrawer(o, @intCast(std.math.clamp(base, 1, std.math.maxInt(u16))));
    }

    /// The column of drawer `o`'s edge line, the one a drag takes hold of,
    /// or null when it is too narrow to have one.
    pub fn drawerGutter(self: *const App, o: *const Overlay) ?u16 {
        _ = self;
        if (o.outer.width < 3) return null;
        return drawer_panel.edgeColumn(o.outer, o.drawer.?.slot == .left);
    }

    /// The width a drawer's percent is of: the terminal's.
    pub fn drawerSpan(self: *const App) u16 {
        return self.fullArea().width;
    }

    /// A drawer's pane area: below its header strip, beside its edge line.
    fn drawerInner(self: *const App, o: *const Overlay) Rect {
        return drawer_panel.inside(self.drawerRect(o), o.drawer.?.slot == .left);
    }

    /// The terminal less the status line. The key line is drawn over it.
    fn fullArea(self: *const App) Rect {
        const status = self.statusRow();
        const top: u16 = if (status != null and status.? == 0) @min(1, self.rows -| 1) else 0;
        const below: u16 = @intFromBool(status != null and status.? != 0);
        return .{ .y = top, .width = self.cols, .height = self.rows -| top -| below };
    }

    /// The area the layout tree divides: the workspace area less the outer
    /// gap and one frame line on each side. The panes' rectangles in it are
    /// the insides of their frames. Without frames, the workspace area less
    /// the title row.
    pub fn tiledArea(self: *const App) Rect {
        if (self.hairlines()) return geometry.titledArea(self.paneArea());
        return geometry.tiledArea(self.paneArea(), self.liveGaps());
    }

    /// The zoomed pane, while it is still shown in the active workspace.
    pub fn zoomed(self: *const App) ?*PaneView {
        const id = self.zoom orelse return null;
        if (self.target == .pane) return null;
        const w = self.activeWorkspace() orelse return null;
        if (!contains(w.nodes, id)) return null;
        return self.pane(id);
    }

    fn unzoom(self: *App) void {
        if (self.zoom) |z| self.a.free(z);
        self.zoom = null;
    }

    pub fn place(self: *App) !void {
        // Nothing is resized below the floor; the next resize above it
        // places everything again.
        if (self.belowFloor()) return;

        try self.decideDrawers();
        self.key_row_placed = self.keyLineRow();
        if (self.target == .pane) {
            const p = self.pane(self.target.pane) orelse return;
            return p.place(self.paneArea());
        }

        const w = self.activeWorkspace() orelse return;
        var l = try geometry.compute(self.a, w.nodes, self.tiledArea(), self.liveGaps());
        defer l.deinit(self.a);
        // The zoomed pane's viewport (and so its PTY) takes the whole tiled
        // area; the panes it hides keep their tiled viewports but draw nothing.
        const z = self.zoomed();

        for (l.leaves.items) |leaf| if (self.pane(leaf.pane)) |p| try p.place(
            if (p == z) self.tiledArea() else leaf.rect,
        );

        if (z != null) for (l.leaves.items) |leaf| if (self.pane(leaf.pane)) |p| if (p != z) {
            p.rect = .{};
        };

        // Each overlay's spec against this screen's area; its inner rectangle
        // is this writer's viewport. Laid out twice: first as the specs put
        // them, which tells whether the key line shows (a float with no room
        // above it folds it); then for good, each kept clear of the line in
        // order, so a popup anchored to a float that moved up follows it.
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const order = try self.overlayOrder(arena.allocator());
        for (order) |o| {
            const r = self.overlayPlaced(o, null);
            o.outer = r.outer;
            if (self.pane(o.pane)) |p| p.rect = r.inner;
        }

        self.key_row_placed = self.keyLineRow();
        for (order) |o| {
            const r = self.overlayPlaced(o, self.key_row_placed);
            o.outer = r.outer;
            o.full = r.full;
            if (self.pane(o.pane)) |p| try p.place(r.inner);
        }

        self.liftFrames(l.leaves.items, z);
        try self.reportSize();
    }

    /// Sets each tiled pane's lifted rows (`frameLift`); no other pane has
    /// any: floats, popups and drawers end above the key line instead.
    fn liftFrames(self: *App, leaves: []const geometry.Leaf, z: ?*PaneView) void {
        for (self.panes.items) |p| {
            const tiled = for (leaves) |leaf| {
                if (std.mem.eql(u8, leaf.pane, p.stream.pane)) break z == null or z.? == p;
            } else false;
            // A pushing drawer keeps its full height, so its program is not
            // resized for the key line; the line covers its last rows.
            const pushed = if (self.overlay(p.stream.pane)) |o| o.layer == .drawer and o.shown and
                self.pushing(o) else false;
            p.setLift(if (tiled and self.overlay(p.stream.pane) == null)
                self.frameLift(p.rect)
            else if (pushed)
                self.coveredRows(p.rect)
            else
                0);
        }
    }

    /// Where overlay `o` goes on this screen, kept clear of `line`, the key
    /// line's row, when given: a float or popup that reaches it moves up, a
    /// drawer ends above it.
    pub fn overlayPlaced(self: *const App, o: *const Overlay, line: ?u16) float_geometry.Placed {
        const drawer = o.layer == .drawer;
        const r: float_geometry.Placed = if (drawer)
            .{ .outer = self.drawerRect(o), .inner = self.drawerInner(o), .full = true }
        else
            float_geometry.rect(float_place.shownGeometry(self, o), self.overlayArea(o));
        const y = line orelse return r;
        // A pushing drawer keeps its size (`coveredRows`).
        if (drawer and self.pushing(o)) return r;
        var out = float_geometry.clearOfLine(r, y, self.paneArea().y, drawer);
        // A drawer cut above the line keeps its strip and edge line.
        if (drawer) out.inner = drawer_panel.inside(out.outer, o.drawer.?.slot == .left);
        return out;
    }

    /// The area overlay `o` is resolved against: the workspace area, or for
    /// a popup anchored to a pane, that pane's rectangle as laid out above
    /// (tiles and floats are placed before popups) while it is big enough.
    fn overlayArea(self: *const App, o: *const Overlay) Rect {
        const area = self.paneArea();
        const id = o.anchor orelse return area;
        const p = self.pane(id) orelse return area;
        return float_geometry.anchoredArea(o.geometry, p.rect, area);
    }

    /// Tell the daemon this screen's workspace, terminal size, workspace area,
    /// focused pane, host focus, colour scheme and depth, zoomed pane and key
    /// map (`screen.size`) when any of them changed.
    /// Not while a workspace the server put on this screen is still to be
    /// shown: the server already has it. `was` is what the server last had
    /// from this screen's view, so a report that crossed a change the server
    /// made is ignored there.
    fn reportSize(self: *App) !void {
        if (self.target != .session or
            self.raw or
            self.screen_id == null or
            self.want_workspace != null) return;

        const w = self.active orelse return;
        const area = self.paneArea();
        const view: [4]u16 = .{ self.cols, self.rows, area.width, area.height };
        const report = self.sizeFocus();
        if (self.sized.sent(w, view, report)) return;

        var next = try Sized.copy(self.a, w, view, report);
        errdefer next.deinit(self.a);
        const params = .{
            .workspace = w,
            .cols = view[0],
            .rows = view[1],
            .area_cols = view[2],
            .area_rows = view[3],
            .pane = report.pane,
            .host_focused = report.host,
            .zoom = report.zoom,
            .map = report.map,
            .scheme = report.scheme,
            .depth = chrome_theme.depthName(report.depth),
            .was = self.sized.workspace,
        };

        try self.requestOmitNull("screen.size", .none, params);

        self.sized.deinit(self.a);
        self.sized = next;
    }

    /// The focused pane, host focus, host scheme, colour depth, zoomed pane or
    /// key map differs from what `screen.size` last sent.
    fn focusUnsent(self: *const App) bool {
        return self.sized.focusUnsent(self.sizeFocus());
    }

    /// What `screen.size` reports besides the workspace and sizes, as now.
    fn sizeFocus(self: *const App) Sized.Focus {
        return .{
            .pane = self.focus,
            .host = self.host_focused,
            .zoom = self.zoomedId(),
            .map = self.activeMap(),
            .scheme = self.host_scheme,
            .depth = self.chrome.mode,
        };
    }

    /// The key map the screen is in; null in `root` (no map).
    fn activeMap(self: *const App) ?[]const u8 {
        const m = self.keyboard.router.activeMap();
        return if (std.mem.eql(u8, m, keys.root)) null else m;
    }

    /// Whether `id` is a tile of the shown workspace that the zoom hides.
    pub fn behindZoom(self: *const App, id: []const u8) bool {
        const z = self.zoomedId() orelse return false;
        return self.overlay(id) == null and !std.mem.eql(u8, z, id);
    }

    /// The id of the zoomed pane, while it is still shown (`zoomed`).
    fn zoomedId(self: *const App) ?[]const u8 {
        return if (self.zoomed() != null) self.zoom else null;
    }

    /// Once per turn: report a changed focus, zoom or key map, so a focus move costs one
    /// `screen.size` however many keys it took. Not while a workspace the
    /// server put on this screen is still to be shown.
    pub fn reportFocus(self: *App) !void {
        if (self.want_workspace != null or !self.focusUnsent()) return;
        try self.reportSize();
    }

    // ------------------------------------------------------------ input

    pub fn focused(self: *const App) ?*PaneView {
        return self.pane(self.focus orelse return null);
    }

    /// Whether host input should stay queued in the terminal for now
    /// (`Hold`). The transport stops reading stdin while this holds; the
    /// kernel keeps the bytes.
    pub fn holdInput(self: *const App) bool {
        return self.hold.holds(self.holdNow() orelse return false);
    }

    /// Forget the hold's start, so the next hold gets a full `hold_limit_ms`.
    /// A reconnect calls this: the stream is attaching again.
    pub fn resetHold(self: *App) void {
        self.hold = .{};
    }

    /// A new connection: every stream attaches again, so the hold starts over.
    pub fn reattachStreams(self: *App) !void {
        self.next_stream = 1;
        // A view on its way out has nothing to resume.
        var i: usize = 0;
        while (i < self.panes.items.len) {
            const p = self.panes.items[i];
            if (!p.leaving) {
                i += 1;
                continue;
            }
            p.stream.deinit();
            self.a.destroy(self.panes.orderedRemove(i));
        }
        for (self.panes.items) |p| {
            try p.stream.reattach(self.next_stream);
            self.next_stream += 2;
        }
        self.resetHold();
    }

    /// The hold as the screen is now; null when nothing holds input.
    fn holdNow(self: *const App) ?Hold.Now {
        const cause = self.holdCause() orelse return null;
        const p = self.focused();
        return .{
            .key = .{
                .cause = cause,
                .pane = std.hash.Wyhash.hash(0, self.focus orelse ""),
                .gen = if (p) |v| v.hold_gen else 0,
            },
            .fresh = if (p) |v| v.hold_gen != v.timed_gen else false,
            .at = self.now(),
        };
    }

    fn holdCause(self: *const App) ?Hold.Cause {
        if (self.quit != null or self.modal() != null) return null;
        if (!self.topology_ready) return .topology;
        const p = self.focused() orelse return null;
        // ATTACHED has not said yet whether this screen may write.
        if (p.stream.phase == .attaching) return .attaching;
        if (!p.stream.writer) return null;
        if (p.stream.phase == .snapshot) return .snapshot;
        if (p.stream.discarding) return .discarding;
        if (p.stream.mode == .emulate and p.stream.vt == null) return .no_vt;
        return null;
    }

    /// Parse host-terminal bytes. Returns how many were consumed; keep the
    /// rest and retry with more input.
    pub fn feedInput(self: *App, bytes: []const u8) !usize {
        var used: usize = 0;
        while (used < bytes.len and self.quit == null) {
            const rest = bytes[used..];
            if (self.paste != null) {
                const end = "\x1b[201~";
                if (std.mem.indexOf(u8, rest, end)) |at| {
                    try self.pasteBytes(rest[0..at]);
                    if (self.paste.?.bracketed) try self.pasteBytes(end);
                    try self.flushPaste();
                    self.paste.?.deinit(self.a);
                    self.paste = null;
                    used += at + end.len;
                    continue;
                }
                // Retain only a possible partial delimiter in the caller's
                // input buffer; all other bytes are literal, including ESC.
                var suffix = @min(rest.len, end.len - 1);
                while (suffix > 0 and !std.mem.endsWith(u8, rest, end[0..suffix])) suffix -= 1;
                try self.pasteBytes(rest[0 .. rest.len - suffix]);
                used += rest.len - suffix;
                break;
            }
            // A lone ESC can begin a split host key or paste delimiter.
            // The transport calls flushEscape after its short ESC timeout.
            if (rest.len == 1 and rest[0] == 0x1b) break;
            if (host_probe.schemeReport(rest)) |r| {
                self.setHostScheme(r.scheme);
                self.hostSchemeSwitched();
                used += r.len;
                continue;
            }
            const result = self.input.parse(rest) catch {
                used += 1;
                continue;
            };
            if (result.consumed == 0) break;
            // Legacy ESC ESC is two Escape presses (held Esc, key repeat),
            // never alt+escape: only an unambiguous report binds that.
            if (result.consumed == 2 and rest[1] == 0x1b) {
                try self.flushEscape();
                try self.flushEscape();
            } else try self.inputEvent(result.event);
            used += result.consumed;
        }

        return used;
    }

    pub fn flushEscape(self: *App) !void {
        if (self.paste != null) return;
        try self.inputEvent(
            .{
                .key = .{
                    .codepoint = @backingInt(named.escape),
                    .text = null,
                    .shifted = null,
                    .base_layout = null,
                    .mods = .{},
                    .action = .press,
                },
            },
        );
    }

    /// One host input event. A key or mouse action that fails is reported
    /// on the status line and the screen goes on; only running out of
    /// memory ends it.
    fn inputEvent(self: *App, ev: ?term.Input.Event) !void {
        self.event_input(ev) catch |err| switch (err) {
            error.OutOfMemory => return err,
            else => self.say("key failed: {s}", .{@errorName(err)}),
        };
    }

    fn event_input(self: *App, ev: ?term.Input.Event) !void {
        const e = ev orelse return;
        switch (e) {
            .mouse => |m| {
                if (self.picker) |*p| if (p.kind == .keys and
                    self.rename == null and
                    self.new_session_box == null and
                    self.confirm == null and
                    self.session_close == null)
                {
                    switch (m.button) {
                        .wheel_up => p.moveBy(-3),
                        .wheel_down => p.moveBy(3),
                        else => return,
                    }
                    self.dirty = true;
                    return;
                };
                if (self.modal() == .picker and self.picker.?.anchor != null)
                    return pickers.dropdownMouse(self, m);
                // With any box but the prompt open, the mouse does nothing.
                if (self.modal()) |box| if (box != .prompt) return;
                if (self.belowFloor()) return;
                return self.mouse(m);
            },
            .paste_start => {
                // The paste goes where typed keys go, and so must the next key.
                if (self.leaderPending()) self.endLeader();
                return self.beginPaste();
            },
            .key => |k| return self.keyEvent(k),
            .focus => |f| self.host_focused = f,
            else => {},
        }
    }

    pub fn copying(self: *const App) bool {
        const p = self.focused() orelse return false;
        return p.copy != null;
    }

    pub fn isBareEscape(k: term.Input.Key) bool {
        return k.codepoint == @backingInt(named.escape) and
            !k.mods.ctrl and
            !k.mods.alt and
            !k.mods.shift and
            !k.mods.super;
    }

    /// Whether `p` is a popup of this screen whose process has exited.
    pub fn exitedPopup(self: *const App, p: *const PaneView) bool {
        const o = self.overlay(p.stream.pane) orelse return false;
        return o.layer == .popup and p.stream.exit != null;
    }

    /// The character a key produces, for the command prompt line.
    pub fn keyChar(k: term.Input.Key) u21 {
        if (k.mods.shift) if (k.shifted) |s| return s;
        if (k.text) |t| if (t.len > 0 and t[0] >= 0x20 and t[0] != 0x7f) {
            const n = std.unicode.utf8ByteSequenceLength(t[0]) catch return k.codepoint;
            if (n == t.len) return std.unicode.utf8Decode(t) catch k.codepoint;
        };
        return k.codepoint;
    }

    /// `exec` placeholders of the focused pane; null when unknown. With no
    /// focused pane, a session screen's `{workspace}` and `{session}` are
    /// the workspace it shows and its session.
    pub fn placeholderValue(self: *const App, which: usize) ?[]const u8 {
        const f = self.focus orelse return switch (which) {
            1 => if (self.target == .session) self.active else null,
            2 => if (self.target == .session) self.target.session else null,
            else => null,
        };
        return switch (which) {
            0 => f,
            1 => switch (self.target) {
                .session => if (self.active) |w|
                    (if (self.activeWorkspace()) |win| (if (contains(
                        win.nodes,
                        f,
                    )) w else null) else null)
                else
                    null,
                .pane => null,
            },
            2 => switch (self.target) {
                .session => |s| s,
                .pane => if (self.shared.pane(f)) |info|
                    (if (info.session.len > 0) info.session else null)
                else
                    null,
            },
            // `{ticket}` is minted per use
            // (`requestTicket`).
            else => null,
        };
    }

    /// The session a popup ticket is minted for.
    fn ticketSession(self: *const App) ?[]const u8 {
        return switch (self.target) {
            .session => |sid| sid,
            .pane => if (self.focus) |f|
                (if (self.shared.pane(
                    f,
                )) |info| (if (info.session.len > 0) info.session else null) else null)
            else
                null,
        };
    }

    /// Mint a ticket for a binding; it runs when the ticket arrives.
    pub fn requestTicket(self: *App, target: @FieldType(Deferred, "target")) !void {
        // On error the caller still owns `target`; otherwise this does.
        const sid = self.ticketSession() orelse {
            (Deferred{ .id = 0, .target = target }).deinit(self.a);
            return self.missing(3);
        };
        const id = self.next_request;
        try self.deferred.ensureUnusedCapacity(self.a, 1);
        const w: ?[]const u8 = if (self.target == .session) self.active else null;
        // An unknown workspace or table is omitted: the schema refuses null.
        const params = .{
            .session = sid,
            .workspace = w,
            .table = self.bind_table,
            .segment = self.click_segment,
        };
        try self.requestOmitNull("screen.ticket", .none, params);
        self.deferred.appendAssumeCapacity(.{ .id = id, .target = target });
    }

    /// A `screen.ticket` reply: run the waiting binding with the ticket.
    fn ticketReply(self: *App, id: i64, v: Value) !void {
        const at = for (self.deferred.items, 0..) |d, i| {
            if (d.id == id) break i;
        } else return;

        const d = self.deferred.orderedRemove(at);
        defer d.deinit(self.a);
        const ok = json.get(v, "ok") orelse {
            const code = errorCode(v) orelse "error";
            return self.say("screen.ticket: {s}", .{code});
        };

        const ticket = json.str(ok, "ticket") orelse return;
        if (json.str(ok, "screen")) |cid| if (self.screen_id == null or
            !std.mem.eql(u8, self.screen_id.?, cid))
        {
            try ac.setOwned(self.a, &self.screen_id, cid);
        };

        switch (d.target) {
            .exec => |argv| {
                const out = try self.a.alloc([]u8, argv.len);
                var filled: usize = 0;
                errdefer {
                    for (out[0..filled]) |x| self.a.free(x);
                    self.a.free(out);
                }
                for (argv, out) |arg, *dst| {
                    dst.* = try self.a.dupe(
                        u8,
                        if (keys.placeholder(arg)) |i|
                            (if (keys.isTicket(i)) ticket else arg)
                        else
                            arg,
                    );
                    filled += 1;
                }
                try self.execs.append(self.a, .{ .argv = out });
            },
            .verb => |vb| {
                var arena = std.heap.ArenaAllocator.init(self.a);
                defer arena.deinit();
                const x = arena.allocator();
                var params = try std.json.parseFromSliceLeaky(Value, x, vb.params, .{});
                params = try replaceTicket(x, params, ticket);
                if (std.mem.eql(u8, vb.name, "pane.popup") and params == .object)
                    try params.object.put(x, "ticket", .{ .string = ticket });
                const bytes = try std.json.Stringify.valueAlloc(self.a, params, .{});
                try self.queueRequest(vb.name, .none, bytes);
            },
        }
    }

    pub fn missing(self: *App, which: usize) void {
        self.say("binding needs {s}, which is unavailable", .{keys.placeholders[which]});
    }

    /// The screen's placeholder values, to fill a bind with.
    pub fn fill(self: *const App) keys.Fill {
        return .{
            .values = .{
                self.placeholderValue(0),
                self.placeholderValue(1),
                self.placeholderValue(2),
            },
        };
    }

    /// Verb args with their placeholders filled; null (and said) when a
    /// required one has no value. Sets `needs_ticket` for a `{ticket}`.
    pub fn substitute(self: *App, a: std.mem.Allocator, v: Value) !?Value {
        var f = self.fill();
        const out = try f.value(a, v);
        if (f.ticket) self.needs_ticket = true;
        if (f.missing) |i| self.missing(i);
        return out;
    }

    pub fn internVerb(self: *App, name: []const u8) ![]const u8 {
        for (self.verb_names.items) |x| if (std.mem.eql(u8, x, name)) return x;
        const owned = try self.a.dupe(u8, name);
        errdefer self.a.free(owned);
        try self.verb_names.append(self.a, owned);
        return owned;
    }

    pub fn suppress(self: *App, cp: u21) !void {
        try self.keyboard.suppress(self.a, cp);
    }

    /// Redraw after a pane view change, if there was one.
    fn scrolled(self: *App, changed: bool) void {
        if (changed) self.dirty = true;
    }

    /// A page of scrolling: the pane's height less one row.
    fn pageRows(p: *const PaneView) i64 {
        return @as(i64, @max(p.rect.height, 2) - 1);
    }

    fn canInput(p: *const PaneView) bool {
        return p.stream.writer and
            p.stream.phase == .live and
            !p.stream.discarding and
            p.stream.vt != null;
    }

    pub fn sendKey(self: *App, p: *PaneView, k: term.Input.Key) !void {
        if (!canInput(p)) return;
        const bytes = p.stream.vt.?.encodeKey(self.a, k) catch |err| switch (err) {
            error.Unavailable, error.InvalidValue => return self.say(
                "key encoding unavailable",
                .{},
            ),
            else => return err,
        };
        defer self.a.free(bytes);
        try p.stream.input(bytes);
    }

    fn beginPaste(self: *App) !void {
        self.paste = .{};
        errdefer {
            self.paste.?.deinit(self.a);
            self.paste = null;
        }
        // An open input line takes the text; it never submits it.
        if (self.inputLine() != null) {
            self.paste.?.line = .{};
            return;
        }
        const p = self.focused() orelse return;
        if (!canInput(p)) return;
        const bracketed = (try p.stream.vt.?.inputModes()).bracketed_paste;
        self.paste.?.pane = try self.a.dupe(u8, p.stream.pane);
        self.paste.?.stream = p.stream.id;
        self.paste.?.bracketed = bracketed;
        if (p.follow()) self.dirty = true;
        if (bracketed) try self.pasteBytes("\x1b[200~");
    }

    fn pasteBytes(self: *App, bytes: []const u8) !void {
        if (self.paste.?.line) |*text| {
            // The line open now: a box that closed mid-paste takes no more.
            const to = self.inputLine() orelse return;
            if (try text.feed(self.a, to.text, to.max, bytes)) try self.lineEdited(to.box);
            return;
        }
        if (self.paste.?.pane == null) return;
        var rest = bytes;
        const limit = @max(self.input_frame_limit, 1);
        while (rest.len > 0) {
            const paste = &self.paste.?;
            if (paste.bytes.items.len >= limit) try self.flushPaste();
            const n = @min(rest.len, limit - paste.bytes.items.len);
            try paste.bytes.appendSlice(self.a, rest[0..n]);
            rest = rest[n..];
        }
    }

    fn flushPaste(self: *App) !void {
        const paste = &self.paste.?;
        if (paste.pane) |id| if (self.pane(id)) |p| if (p.stream.id == paste.stream and
            canInput(p)) try p.stream.input(paste.bytes.items);
        paste.bytes.clearRetainingCapacity();
    }

    /// Discard any unfinished paste on reconnect, while still consuming its
    /// host terminator. It must not continue on a replacement pane stream.
    pub fn cancelPaste(self: *App) void {
        if (self.paste) |*paste| {
            if (paste.pane) |id| self.a.free(id);
            paste.pane = null;
            paste.line = null;
            paste.bytes.clearRetainingCapacity();
        }
    }

    /// An input line of the screen's own: its text and byte limit.
    const InputLine = struct { text: *std.ArrayList(u8), max: usize, box: Modal };

    /// The input line that typed text goes to: the open box's, in `modal`
    /// order. Null while keys go to a confirm float or the pane.
    fn inputLine(self: *App) ?InputLine {
        const box = self.modal() orelse return null;
        return switch (box) {
            .rename => .{ .text = &self.rename.?.text, .max = RenameBox.max, .box = box },
            .new_session => {
                const text, const max = self.new_session_box.?.line();
                return .{ .text = text, .max = max, .box = box };
            },
            .picker => .{ .text = &self.picker.?.query, .max = Picker.max_query, .box = box },
            .prompt => .{ .text = &self.prompt.line.?, .max = command_prompt.max_line, .box = box },
            .confirm, .session_close => null,
        };
    }

    /// After text was added to `box`'s input line: a picker filters again,
    /// the prompt's completion and the new-session box's cwd note reset.
    fn lineEdited(self: *App, box: Modal) !void {
        self.dirty = true;
        switch (box) {
            .picker => try self.picker.?.refilter(self.a),
            .prompt => self.prompt.sel = 0,
            .new_session => {
                self.new_session_box.?.bad_cwd = false;
                try self.new_session_box.?.edited();
            },
            .rename, .confirm, .session_close => {},
        }
    }

    pub fn run(self: *App, command: Command) !void {
        self.dirty = true;
        switch (command) {
            .local => |l| try self.runLocal(l),
            .verb => |v| try self.runVerb(v),
            .tagged => {
                if (self.target != .session)
                    return self.needSession(commandName(command));
                try self.requestKeyed(
                    "pane.list",
                    .{ .tagged = command.tagged },
                    .{ .session = self.target.session },
                );
            },
        }
    }

    /// The `pane.list` reply for a tag-addressed action: the panes of this
    /// session whose tags hold every `when` pair.
    fn runTagged(self: *App, t: keys.Tagged, ok: Value) !void {
        if (self.target != .session or self.quit != null) return;
        const act = keys.tagAction(t);
        const list = json.get(ok, "panes") orelse return;
        if (list != .array) return;
        var matched: std.ArrayList(Value) = .empty;
        defer matched.deinit(self.a);
        for (list.array.items) |item| {
            const session = json.str(item, "session") orelse "";
            if (!std.mem.eql(u8, session, self.target.session)) continue;
            // `tags` is `[{key, value}]`.
            const tags = json.get(item, "tags") orelse continue;
            if (tags != .array) continue;
            for (act.when) |w| {
                const found = for (tags.array.items) |x| {
                    if (std.mem.eql(u8, json.str(x, "key") orelse "", w.key) and
                        std.mem.eql(u8, json.str(x, "value") orelse "", w.value)) break true;
                } else false;
                if (!found) break;
            } else try matched.append(self.a, item);
        }

        if (matched.items.len == 0)
            return self.say("no pane matches {s}", .{commandName(.{ .tagged = t })});
        const stashed = struct {
            fn f(item: Value) bool {
                return if (json.get(item, "stashed")) |x| x == .bool and x.bool else false;
            }
        }.f;

        switch (act.verb) {
            .focus => {
                const item = matched.items[0];
                const pane_id = json.str(item, "pane") orelse return;
                const workspace_id = json.str(item, "workspace") orelse return;
                if (stashed(item)) try self.request("pane.show", .{ .pane = pane_id });
                const pane_owned = try self.a.dupe(u8, pane_id);
                errdefer self.a.free(pane_owned);
                const workspace_owned = try self.a.dupe(u8, workspace_id);
                self.dropWantFocus();
                self.want_focus = .{ .pane = pane_owned, .workspace = workspace_owned };
                try self.applyWantFocus();
            },
            .stash_toggle => {
                // Tiled panes and floats stash; the active workspace's
                // matches first, else the whole session's.
                var tiled: std.ArrayList(Value) = .empty;
                defer tiled.deinit(self.a);
                for ([_]bool{ true, false }) |here_only| {
                    for (matched.items) |item| {
                        const layer = json.str(item, "layer") orelse "tile";
                        if (std.mem.eql(u8, layer, "popup")) continue;
                        if (here_only and
                            (self.active == null or !std.mem.eql(
                                u8,
                                json.str(item, "workspace") orelse "",
                                self.active.?,
                            ))) continue;
                        try tiled.append(self.a, item);
                    }
                    if (tiled.items.len > 0) break;
                }
                if (tiled.items.len == 0)
                    return self.say(
                        "no tiled or floating pane matches {s}",
                        .{commandName(.{ .tagged = t })},
                    );
                const any_shown = for (tiled.items) |item| {
                    if (!stashed(item)) break true;
                } else false;
                for (tiled.items) |item| {
                    if (stashed(item) == any_shown) continue;
                    try self.request(
                        if (any_shown) "pane.stash" else "pane.show",
                        .{ .pane = json.str(item, "pane") orelse continue },
                    );
                }
            },
        }
    }

    pub fn runLocal(self: *App, l: Local) !void {
        const p = self.focused();
        switch (l) {
            .detach => {
                try self.detachAll();
                self.quit = "detached";
            },
            .focus_left => try self.focusDirection(.left),
            .focus_down => try self.focusDirection(.down),
            .focus_up => try self.focusDirection(.up),
            .focus_right => try self.focusDirection(.right),
            .focus_next, .focus_prev => try self.cycleFocus(l == .focus_next),
            .workspace_next, .workspace_prev => try self.cycleWorkspace(l == .workspace_next),
            .workspace_1,
            .workspace_2,
            .workspace_3,
            .workspace_4,
            .workspace_5,
            .workspace_6,
            .workspace_7,
            .workspace_8,
            .workspace_9,
            => try self.selectWorkspace(
                @backingInt(l) - @backingInt(Local.workspace_1),
            ),
            .scroll_line_up => if (p) |x| self.scrolled(x.scrollBy(-1)),
            .scroll_line_down => if (p) |x| self.scrolled(x.scrollBy(1)),
            .scroll_page_up => if (p) |x| self.scrolled(x.scrollBy(-pageRows(x))),
            .scroll_page_down => if (p) |x| self.scrolled(x.scrollBy(pageRows(x))),
            .scroll_prev_command => if (p) |x| self.scrolled(x.jumpCommand(.prev)),
            .scroll_next_command => if (p) |x| self.scrolled(x.jumpCommand(.next)),
            .scroll_bottom => if (p) |x| {
                x.scroll = null;
            },
            .send_leader => if (p) |x| {
                const lk = self.keyboard.map.settings.leader orelse return;
                var key: term.Input.Key = .{
                    .codepoint = lk.cp,
                    .text = null,
                    .shifted = null,
                    .base_layout = null,
                    .mods = .{
                        .ctrl = lk.mods.ctrl,
                        .alt = lk.mods.alt,
                        .shift = lk.mods.shift,
                        .super = lk.mods.super,
                    },
                    .action = .press,
                };
                if (x.follow()) self.dirty = true;
                try self.sendKey(x, key);
                key.action = .release;
                try self.sendKey(x, key);
            },
            .lock, .insert, .normal_mode => self.switchKeyMode(l),
            .swap_left => try self.swapDirection(.left),
            .swap_down => try self.swapDirection(.down),
            .swap_up => try self.swapDirection(.up),
            .swap_right => try self.swapDirection(.right),
            .session_next, .session_prev, .session_next_here, .session_prev_here => {
                if (self.target != .session)
                    return self.needSession(commandName(.{ .local = l }));
                const cycle: Reply.Cycle = .{
                    .forward = l == .session_next or l == .session_next_here,
                    .here = l == .session_next_here or l == .session_prev_here,
                };
                try self.requestKeyed("session.list", .{ .cycle = cycle }, struct {}{});
            },
            .command_prompt => {
                if (self.prompt.line == null) self.prompt.line = .empty;
                self.prompt.sel = 0;
                self.prompt.history.at = null;
            },
            .workspace_picker => try pickers.openWorkspaces(self),
            .rename_workspace => try self.renameWorkspace(),
            .workspace_last => try self.lastWorkspace(),
            .session_picker => {
                if (self.target != .session)
                    return self.needSession("session-picker");
                try self.request("session.list", struct {}{});
            },
            .rename_session => {
                if (self.target != .session)
                    return self.needSession("rename-session");
                try self.openRename(.session, self.target.session, self.session_name orelse "");
            },
            .close_session => {
                if (self.target != .session)
                    return self.needSession("close-session");
                try self.closeSession(self.target.session);
            },
            .quit => try self.quitServer(),
            .new_session => try self.newSession(),
            .new_session_options => try self.openNewSessionBox(),
            .all_keys => try self.openKeysPicker(),
            .notify_open => try toast_stack.newestToast(self, .open),
            .notify_dismiss => try toast_stack.newestToast(self, .dismiss),
            inline .notify_act_1,
            .notify_act_2,
            .notify_act_3,
            .notify_act_4,
            => |x| try toast_stack.newestToast(
                self,
                .{ .act = comptime @tagName(x)["notify_act_".len] - '1' },
            ),
            .clear_selection => if (p) |x| {
                // Escape on a popup with nothing selected dismisses it.
                if (x.selection == null)
                    if (self.overlay(
                        x.stream.pane,
                    )) |o| if (o.layer == .popup) return self.dismissPopup();
                x.selection = null;
                x.copy = null;
            },
            .copy_mode => if (p) |x| {
                self.endLeader();
                self.scrolled(x.enterCopy());
            },
            .zoom => {
                if (self.zoomed() != null) {
                    self.unzoom();
                } else if (self.target == .session) if (self.focus) |f| {
                    self.unzoom();
                    self.zoom = try self.a.dupe(u8, f);
                };
                try self.place();
            },
            .focus_attention => try self.focusAttention(),
            .toggle_floats => {
                self.overlays.floats_hidden = !self.overlays.floats_hidden;
                try self.reconcile();
            },
            .focus_float => try self.focusFloat(),
            .dismiss_popup => try self.dismissPopup(),
            .toggle_left_drawer => try self.toggleDrawer(.left),
            .toggle_right_drawer => try self.toggleDrawer(.right),
            .toggle_gaps => try self.toggleGaps(),
            .open_palette,
            .open_launchpad,
            .open_notifications,
            .open_settings,
            .resize_mode,
            => try attach_keys.runShortcut(self, l.shortcut().?),
            .pane_to_next_screen, .pane_to_prev_screen, .swap_screens => {
                const name = commandName(.{ .local = l });
                if (self.target != .session or self.screen_id == null or self.raw)
                    return self.needSession(name);
                if (l != .swap_screens and self.focus == null)
                    return self.say("no pane to move", .{});
                // The reply names the other screen; the key says what to do.
                try self.requestKeyed("screen.list", .{ .screens = l }, struct {}{});
            },
        }
    }

    /// Turns `layout.gaps` off or on in the config, so every screen follows
    /// and a restart keeps it. This screen lays out again when the server
    /// reports the change; one too narrow for gaps says why turning them on shows none.
    fn toggleGaps(self: *App) !void {
        const on = !self.gaps_on;
        try self.request("config.set", .{
            .key = layout.GapSettings.enabled_key,
            .value = if (on) "true" else "false",
        });
        if (on and self.cols < self.fold_below) self.say(
            "gaps on; a screen under {d} columns never shows them",
            .{self.fold_below},
        );
    }

    /// A `screen.list` reply for a screen move (`l`): the next or previous
    /// screen of this session in screen order, wrapping. With no other
    /// screen nothing moves and the key line says so.
    fn screenMove(self: *App, l: Local, ok: Value) !void {
        if (self.target != .session or self.quit != null) return;
        const mine = self.screen_id orelse return;
        const list = json.get(ok, "screens") orelse return;
        if (list != .array) return;
        var ours: std.ArrayList(Value) = .empty;
        defer ours.deinit(self.a);
        var at: ?usize = null;
        for (list.array.items) |item| {
            const session = json.str(item, "session") orelse "";
            if (!std.mem.eql(u8, session, self.target.session)) continue;
            if (std.mem.eql(u8, json.str(item, "screen") orelse "", mine)) at = ours.items.len;
            try ours.append(self.a, item);
        }

        if (at == null or ours.items.len < 2)
            return self.say("{s}: no other screen", .{commandName(.{ .local = l })});
        const other = ours.items[
            float_geometry.screenStep(
                ours.items.len,
                at.?,
                l != .pane_to_prev_screen,
            )
        ];

        const theirs = json.str(other, "workspace") orelse return self.say(
            "{s}: the other screen shows nothing yet",
            .{commandName(.{ .local = l })},
        );

        switch (l) {
            .pane_to_next_screen, .pane_to_prev_screen => {
                // Focus stays here: the pane goes, this screen keeps its workspace.
                const p = self.focus orelse return self.say("no pane to move", .{});
                try self.request("pane.move", .{ .pane = p, .workspace = theirs });
            },
            .swap_screens => {
                const here = self.active orelse return;
                // This screen first: with swap the other takes the workspace
                // it leaves, and the second call finds it there already. With
                // mirror the second puts this screen's old one on the other;
                // by number, so an empty one that went is made again.
                var buf: [16]u8 = undefined;
                const back: []const u8 = if (self.workspace(here)) |w|
                    (if (w.number > 0) try std.fmt.bufPrint(&buf, "{d}", .{w.number}) else here)
                else
                    here;
                try self.request("screen.show", .{ .screen = mine, .workspace = theirs });
                try self.request(
                    "screen.show",
                    .{ .screen = json.str(other, "screen") orelse return, .workspace = back },
                );
            },
            else => unreachable,
        }
    }

    /// `leader F`: the next visible float or popup above the focused one.
    fn focusFloat(self: *App) !void {
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const order = try self.overlayOrder(arena.allocator());
        const ids = try arena.allocator().alloc([]const u8, order.len);
        for (order, ids) |o, *id| id.* = o.pane;
        const next = edges.nextAfter(ids, self.focus) orelse return self.say(
            "no floats shown",
            .{},
        );
        try self.setFocus(order[next].pane);
    }

    /// Dismiss: the focused popup, else the topmost one, is killed
    /// and removed under this screen's identity.
    pub fn dismissPopup(self: *App) !void {
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const order = try self.overlayOrder(arena.allocator());
        var target: ?*Overlay = null;
        if (self.focus) |f| if (self.overlay(f)) |o| if (o.layer == .popup) {
            target = o;
        };
        if (target == null) {
            var i = order.len;
            while (i > 0) {
                i -= 1;
                if (order[i].layer == .popup) {
                    target = order[i];
                    break;
                }
            }
        }
        const o = target orelse return self.say("no popup", .{});
        // A global popup is shared: dismissing it hides it on this screen.
        if (o.global) return self.showGlobal(o, false);
        try self.request("pane.kill", .{ .pane = o.pane, .remove = true });
    }

    /// The next pane with attention in any session, most urgent first
    /// (this session's first, then by session and pane ID), after the
    /// focused one. A minimized pane is restored first (`minimized.restore`).
    /// Another screen's popup is skipped: going there would not show it. A
    /// pane of this session is focused locally (nothing is
    /// sent except the attention clear of `setFocus`); one of another
    /// session asks `pane.list` for its workspace, then switches session.
    fn focusAttention(self: *App) !void {
        if (self.target != .session) return;
        const here = self.target.session;
        var spots: std.ArrayList(sessions_seg.Spot) = .empty;
        defer spots.deinit(self.a);
        for (self.shared.panes.items) |info| {
            if (info.level == .none) continue;
            if (self.shows(info.id)) {
                try spots.append(
                    self.a,
                    .{ .pane = info.id, .session = here, .level = info.level },
                );
            } else if (info.session.len > 0 and
                (info.stash != null or
                    (!info.hidden and !std.mem.eql(u8, info.session, here))))
            {
                try spots.append(
                    self.a,
                    .{ .pane = info.id, .session = info.session, .level = info.level },
                );
            }
        }
        const sp = spots.items[
            sessions_seg.pick(spots.items, here, self.focus) orelse return self.say(
                "no pane needs attention",
                .{},
            )
        ];
        if (self.shared.pane(sp.pane)) |info| if (info.stash != null)
            return minimized.restore(self, sp.pane);
        return self.goToPane(sp.pane, sp.session);
    }

    /// Show `pane` of `session` and focus it: switch workspace here, or switch
    /// session first and focus it once its workspace shows.
    pub fn goToPane(self: *App, pane_id: []const u8, session: []const u8) !void {
        if (self.target != .session) return;
        if (!std.mem.eql(u8, session, self.target.session)) {
            try ac.setOwned(self.a, &self.jump_pane, pane_id);
            return self.requestKeyed("pane.list", .attention, .{ .session = session });
        }
        const win = self.workspaceOf(pane_id) orelse return self.say(
            "{s} is not in a workspace",
            .{pane_id},
        );
        if (self.active == null or !std.mem.eql(u8, self.active.?, win)) {
            self.setActive(try self.a.dupe(u8, win));
            self.unzoom();
            // Not `reconcile`: its fallback pane must not cancel the sequence.
            try self.reconcileViews();
        }
        return self.setFocus(pane_id);
    }

    /// The workspace of this session holding `pane`, tiled or floating.
    fn workspaceOf(self: *const App, id: []const u8) ?[]const u8 {
        for (self.workspaces.items) |w| if (contains(w.nodes, id)) return w.id;
        // A drawer or global popup is in none.
        if (self.overlay(id)) |o| return if (o.workspace.len > 0) o.workspace else null;
        return null;
    }

    /// The `pane.list` reply for a `focus-attention` jump to another
    /// session: switch there and focus the pane once its workspace shows.
    fn jumpAttention(self: *App, ok: Value) !void {
        const want_pane = self.jump_pane orelse return;
        defer {
            self.a.free(want_pane);
            self.jump_pane = null;
        }

        if (self.target != .session or self.quit != null) return;
        const list = json.get(ok, "panes") orelse return;
        if (list != .array) return;
        for (list.array.items) |item| {
            if (!std.mem.eql(u8, json.str(item, "pane") orelse continue, want_pane)) continue;
            // Minimized since it was picked.
            if (json.flag(item, "stashed")) return minimized.restore(self, want_pane);
            if (std.mem.eql(u8, json.str(item, "layer") orelse "", "popup"))
                return self.say("{s} needs attention but is a popup", .{want_pane});
            const sid = json.str(item, "session") orelse return;
            const wid = json.str(item, "workspace") orelse return;
            return self.goToWorkspacePane(want_pane, wid, sid);
        }
    }

    /// Show workspace `wid` of session `sid` here and focus its pane `id`
    /// once the workspace holds it.
    pub fn goToWorkspacePane(self: *App, id: []const u8, wid: []const u8, sid: []const u8) !void {
        const want: WantFocus = try .init(self.a, id, wid);
        if (!std.mem.eql(u8, sid, self.target.session)) {
            self.switchSession(sid) catch |err| {
                want.deinit(self.a);
                return err;
            };
            if (self.switch_focus) |old| old.deinit(self.a);
            self.switch_focus = want;
            return;
        }
        self.dropWantFocus();
        self.want_focus = want;
        return self.applyWantFocus();
    }

    /// The confirm pane `id`'s tags ask for before a key closes it.
    fn closeConfirm(self: *const App, id: []const u8) ?confirm_close.Confirm {
        const info = self.shared.pane(id) orelse return null;
        return confirm_close.Confirm.fromTags(
            info.tags.get(confirm_close.tag_text),
            info.tags.get(confirm_close.tag_stop),
            info.tags.get(confirm_close.tag_archive),
        );
    }

    /// The pane the confirm float is open over, while it is still the
    /// focused pane and still asks; otherwise the float is dropped.
    fn confirmPane(self: *App) ?[]const u8 {
        const id = self.confirm orelse return null;
        const f = self.focus;
        if (f != null and std.mem.eql(u8, f.?, id) and self.closeConfirm(id) != null) return id;
        self.a.free(id);
        self.confirm = null;
        self.dirty = true;
        return null;
    }

    /// The key line of an open confirm (a pane close, a session close or
    /// quit): its name and keys, which the box itself does not print. Null
    /// when none is open. Allocates in `a` (an arena).
    pub fn confirmLine(self: *const App, a: std.mem.Allocator) !?key_line.Line {
        if (self.confirm) |id| if (self.closeConfirm(id)) |c| {
            // Only the keys whose action the pane's tags name.
            var shown: std.ArrayList(surface_keys.Listed) = .empty;
            for (surface_keys.close_pane) |e| if (c.offers(e.act)) try shown.append(
                a,
                .{ .key = e.key, .label = e.label, .hint = e.hint },
            );
            return .{
                .name = "close pane",
                .hints = try key_line.surfaceHints(a, shown.items, false),
            };
        };
        const sc = self.session_close orelse return null;
        const sk = surface_keys.surface(if (sc.server) "quit" else "close session").?;
        return .{
            .name = if (sc.server) "stop" else "close session",
            .hints = try key_line.surfaceHints(a, sk.keys, false),
        };
    }

    /// A key while the confirm float is open: `s` runs the pane's stop
    /// action and keeps it, `x` closes it, `A` runs its archive action,
    /// `esc` keeps it (`surface_keys.close_pane`); other keys, and `s` or
    /// `A` without their tag, are swallowed.
    pub fn confirmKey(self: *App, k: term.Input.Key) !void {
        if (k.action == .release) return;
        const id = self.confirmPane() orelse return;
        const c = self.closeConfirm(id).?;
        const act = attach_keys.surfaceAct(
            surface_keys.ClosePane,
            &surface_keys.close_pane,
            k,
        ) orelse return;
        if (!c.offers(act)) return;
        // The tags and `id` stay valid until this returns.
        defer self.a.free(id);
        self.confirm = null;
        self.dirty = true;
        switch (act) {
            .close => try self.request(Verb.close_pane.wire(), .{ .pane = id, .remove = true }),
            .stop, .archive => {
                var wb: [confirm_close.max_words][]const u8 = undefined;
                const argv = confirm_close.words(if (act == .stop) c.stop.? else c.archive.?, &wb);
                if (argv.len == 0) return;
                try self.runTarget(.{ .exec = argv });
            },
            .keep => {},
        }
    }

    /// One press of a resize key on tiled pane `p`: `pane.resize` by the PTY
    /// cells that move its divider one cell of this screen's viewport.
    /// `screen_cells` presses at once (a drag) send one request with their summed cells.
    pub fn resizePress(self: *App, p: []const u8, v: Verb, screen_cells: u32) !void {
        const direction: []const u8 = switch (v) {
            .resize_left => "left",
            .resize_down => "down",
            .resize_up => "up",
            else => "right",
        };
        const id = self.next_request;
        const cells = try self.pressCells(p, v, id, screen_cells);
        errdefer self.dropPress(id);
        try self.request(v.wire(), .{ .pane = p, .direction = direction, .cells = cells });
    }

    fn runVerb(self: *App, v: Verb) !void {
        switch (v) {
            .split_right, .split_down => {
                const p = self.focus orelse {
                    // An empty workspace: the new pane starts it.
                    const w = self.activeWorkspace() orelse return self.say(
                        "no pane to split",
                        .{},
                    );
                    return self.openShell("pane.open", .focus, .{ .workspace = w.id });
                };
                // Panes a human creates by hand behave like tmux.
                // Like tmux, the new pane takes this screen's focus.
                // It starts where the focused pane's program reports it is.
                try self.openShell(v.wire(), .focus, .{
                    .pane = p,
                    .axis = if (v == .split_right) "cols" else "rows",
                    .cwd_from = p,
                });
            },
            .resize_left, .resize_down, .resize_up, .resize_right => {
                const p = self.focus orelse return self.say("no pane to resize", .{});
                if (self.target == .session) if (self.overlay(p)) |o| {
                    if (o.layer == .drawer) return drawer_resize.key(self, o, v);
                    return float_place.resizeFloat(self, o, v);
                };
                try self.resizePress(p, v, 1);
            },
            .close_pane => {
                const p = self.focus orelse return self.say("no pane to close", .{});
                // A pane tagged `confirm_close` asks first; the verb never does.
                if (self.closeConfirm(p) != null) {
                    try ac.setOwned(self.a, &self.confirm, p);
                    self.dirty = true;
                    return;
                }
                try self.request(v.wire(), .{ .pane = p, .remove = true });
            },
            .resize_narrower,
            .resize_wider,
            .resize_taller,
            .resize_shorter,
            .resize_narrower_5,
            .resize_wider_5,
            .resize_taller_5,
            .resize_shorter_5,
            => {
                const p = self.focus orelse return self.say("no pane to resize", .{});
                const step = v.resizeStep().?;
                // A drawer only gets wider or narrower, whichever side it is on.
                if (self.target == .session) if (self.overlay(p)) |o| if (o.layer == .drawer) {
                    if (!step.cols) return self.say("a drawer only gets wider or narrower", .{});
                    return drawer_resize.resizeBy(
                        self,
                        o,
                        if (step.grow) @intCast(step.presses) else -@as(i32, @intCast(step.presses)),
                    );
                };
                // A float grows to the right and down; a tiled pane moves
                // whichever divider its nearest split on the axis has.
                const float = self.target == .session and self.overlay(p) != null;
                const nodes: []const layout.Node = if (self.activeWorkspace()) |w|
                    w.nodes
                else
                    &.{};
                const axis: layout.Axis = if (step.cols) .cols else .rows;
                const toward_end = if (float)
                    step.grow
                else
                    (layout.growDirection(nodes, p, axis) > 0) == step.grow;
                const dir: Verb = if (step.cols)
                    (if (toward_end) .resize_right else .resize_left)
                else
                    (if (toward_end) .resize_down else .resize_up);
                for (0..step.presses) |_| try self.runVerb(dir);
            },
            .even_out => {
                const w = self.activeWorkspace() orelse return self.needSession("even-out");
                try self.request(v.wire(), .{ .workspace = w.id });
            },
            .toggle_pane_float => try float_place.togglePaneFloat(self),
            .minimize_pane => try minimized.minimize(self),
            .restore_pane => try minimized.restoreLast(self),
            .pane_flip => {
                const p = self.focus orelse return self.say("no pane to flip", .{});
                try self.request(v.wire(), .{ .pane = p });
            },
            .new_workspace => switch (self.target) {
                .session => |s| try self.openShell(
                    v.wire(),
                    .focus,
                    .{ .session = s, .cwd_from = self.focus },
                ),
                .pane => self.needSession("new-workspace"),
            },
            .close_workspace => {
                const w = self.activeWorkspace() orelse return self.needSession("close-workspace");
                try self.request(v.wire(), .{ .workspace = w.id, .recursive = true });
            },
            .open_terminal => {
                // At the end of the focus cycle, whichever pane has the focus:
                // the last tiled pane is split. It starts where the focused
                // pane's program reports it is.
                const w = self.activeWorkspace() orelse {
                    const f = self.focus orelse
                        return self.say("open-terminal needs a workspace", .{});
                    return self.openShell(v.wire(), .focus, .{ .pane = f, .cwd_from = f });
                };
                const at: ShellPane = if (lastTile(w.nodes)) |last|
                    .{ .pane = last, .cwd_from = self.focus }
                else
                    .{ .workspace = w.id, .cwd_from = self.focus };
                try self.openShell(v.wire(), .focus, at);
            },
            .pane_to_workspace => self.say("pane-to-workspace needs args.workspace", .{}),
            .workspace_here => self.say("workspace-here needs args.workspace", .{}),
            .new_float => {
                const w = self.activeWorkspace() orelse return self.needSession("new-float");
                // The new float takes this screen's focus, so a hidden
                // float layer is shown first.
                if (self.overlays.floats_hidden) {
                    self.overlays.floats_hidden = false;
                    try self.reconcile();
                }
                try self.openShell(
                    v.wire(),
                    .focus,
                    .{ .workspace = w.id, .cwd_from = self.focus },
                );
            },
        }
    }

    /// PTY cells for one press of a resize key: enough to move the divider by
    /// a cell of this screen's viewport. The tree is the
    /// workspace's with this screen's unanswered presses laid on it, so a press
    /// sent before the last one's `layout_changed` still moves.
    /// Records the press as `id` when it moves anything.
    fn pressCells(self: *App, pane_id: []const u8, v: Verb, id: i64, count: u32) !u32 {
        if (self.target == .pane) return 1;
        const w = self.activeWorkspace() orelse return 1;
        const sizes: ViewSizes = .{ .app = self };
        const axis: layout.Axis = if (v == .resize_left or v == .resize_right) .cols else .rows;
        const sign: i64 = if (v == .resize_left or v == .resize_up) -1 else 1;
        self.prunePresses();
        const tree = try self.a.dupe(layout.Node, w.nodes);
        defer self.a.free(tree);
        for (self.presses.items) |x| {
            if (!std.mem.eql(u8, x.workspace, w.id)) continue;
            const m = layout.moveDivider(tree, x.pane, x.axis, x.delta, sizes) orelse continue;
            tree[m.split].ratio = m.ratio;
        }

        var moved = false;
        // `count` cells of this viewport, one after the other on the probe tree: the PTY cells
        // a screen cell takes depend on where the divider is.
        var cells: u32 = 0;
        for (0..count) |_| {
            const n = try geometry.pressCells(
                self.a,
                tree,
                pane_id,
                axis,
                sign,
                self.tiledArea(),
                self.liveGaps(),
                sizes,
            );

            const m = layout.moveDivider(tree, pane_id, axis, sign * @as(i64, n), sizes) orelse {
                if (cells == 0) cells = n;
                break;
            };

            tree[m.split].ratio = m.ratio;
            cells +|= n;
            moved = true;
        }

        const delta = sign * @as(i64, cells);
        if (!moved) return cells;
        const win = try self.a.dupe(u8, w.id);
        errdefer self.a.free(win);
        const pid = try self.a.dupe(u8, pane_id);
        errdefer self.a.free(pid);
        try self.presses.append(
            self.a,
            .{
                .id = id,
                .workspace = win,
                .pane = pid,
                .axis = axis,
                .delta = delta,
                .expect = std.math.maxInt(u64),
            },
        );

        return cells;
    }

    /// Forget the presses whose layout their workspace has taken, and those of
    /// workspaces that are gone.
    fn prunePresses(self: *App) void {
        var i: usize = 0;
        while (i < self.presses.items.len) {
            const x = self.presses.items[i];
            const done = if (self.workspace(x.workspace)) |w| x.expect <= w.revision else true;
            if (done) {
                x.deinit(self.a);
                _ = self.presses.orderedRemove(i);
            } else i += 1;
        }
    }

    /// Replies to the requests behind the presses are lost with a reconnect.
    pub fn clearPresses(self: *App) void {
        for (self.presses.items) |x| x.deinit(self.a);
        self.presses.clearRetainingCapacity();
    }

    fn dropPress(self: *App, id: i64) void {
        for (self.presses.items, 0..) |x, i| if (x.id == id) {
            x.deinit(self.a);
            _ = self.presses.orderedRemove(i);
            return;
        };
    }

    /// The panes' PTY sizes as this screen has them: the daemon's size for the
    /// pane once the stream is past attaching (the Vt lags it while the stream
    /// resyncs), and before that this screen's own viewport.
    const ViewSizes = struct {
        app: *App,

        /// The cells between two panes' insides along `on`, as the server
        /// measures them: the configured gaps, never folded.
        pub fn separator(ctx: @This(), on: layout.Axis) u32 {
            return ctx.app.gaps.separator(on);
        }

        pub fn extent(ctx: @This(), id: []const u8, on: layout.Axis) u32 {
            const p = ctx.app.pane(id) orelse return 1;
            const size: Vt.Size = if (p.stream.phase != .attaching)
                .{
                    .cols = @max(p.stream.pane_size.cols, 1),
                    .rows = @max(p.stream.pane_size.rows, 1),
                }
            else
                .{ .cols = @max(p.rect.width, 1), .rows = @max(p.rect.height, 1) };
            return if (on == .cols) size.cols else size.rows;
        }
    };

    fn cycleFocus(self: *App, forward: bool) !void {
        const w = self.activeWorkspace() orelse return;
        var ids: [256][]const u8 = undefined;
        var n: usize = 0;
        for (w.nodes) |node| if (node.kind == .pane and n < ids.len) {
            ids[n] = node.pane.?;
            n += 1;
        };
        if (n == 0) return;
        var at: usize = 0;
        if (self.focus) |f| for (ids[0..n], 0..) |id, i| if (std.mem.eql(u8, id, f)) {
            at = i;
        };
        const next = if (forward) (at + 1) % n else (at + n - 1) % n;
        try self.setFocus(ids[next]);
    }

    const Direction = enum { left, down, up, right };

    /// Cells from `from` to `to` in direction `d`, and how many they share
    /// across it; null when `to` is not on that side or they share none.
    fn neighbour(from: Rect, to: Rect, d: Direction) ?struct { gap: u32, shared: u32 } {
        const fx: i64 = from.x;
        const fy: i64 = from.y;
        const tx: i64 = to.x;
        const ty: i64 = to.y;
        const gap: i64, const low: i64, const high: i64 = switch (d) {
            .left => .{
                fx - (tx + to.width),
                @max(fy, ty),
                @min(fy + from.height, ty + to.height),
            },
            .right => .{
                tx - (fx + from.width),
                @max(fy, ty),
                @min(fy + from.height, ty + to.height),
            },
            .up => .{ fy - (ty + to.height), @max(fx, tx), @min(fx + from.width, tx + to.width) },
            .down => .{
                ty - (fy + from.height),
                @max(fx, tx),
                @min(fx + from.width, tx + to.width),
            },
        };
        if (gap < 0 or high <= low) return null;
        return .{ .gap = @intCast(gap), .shared = @intCast(high - low) };
    }

    /// The tiled pane next to the focused one: the nearest, then the one
    /// sharing the longest edge, then the lowest ID. It stays put at an edge
    /// and on a float, and moving out of a zoomed pane ends the zoom.
    fn focusDirection(self: *App, d: Direction) !void {
        if (self.target == .session)
            if (self.focus) |f| if (self.overlay(
                f,
            )) |o| if (o.layer == .drawer) return self.leaveDrawer(
                o,
                d,
            );
        var buf: [64]u8 = undefined;
        // Past the edge of a tiled pane: the session drawer on that side,
        // opened here.
        const next = (try self.neighbourOf(d, &buf)) orelse {
            if (self.target == .session)
                if (self.focus) |f| if (self.overlay(f) == null) return self.enterDrawer(d);
            return;
        };
        if (self.zoom != null) {
            self.unzoom();
            try self.place();
        }
        try self.setFocus(next);
    }

    /// `pane.swap` of the focused tiled pane with its neighbour in `d`.
    fn swapDirection(self: *App, d: Direction) !void {
        const f = self.focus orelse return;
        var buf: [64]u8 = undefined;
        const other = (try self.neighbourOf(d, &buf)) orelse return;
        try self.request("pane.swap", .{ .pane = f, .with = other });
    }

    /// The tiled pane next to the focused one in `d`, copied into `buf`.
    fn neighbourOf(self: *App, d: Direction, buf: []u8) !?[]const u8 {
        if (self.target != .session) return null;
        const w = self.activeWorkspace() orelse return null;
        const f = self.focus orelse return null;
        var l = try geometry.compute(self.a, w.nodes, self.tiledArea(), self.liveGaps());
        defer l.deinit(self.a);
        const from = for (l.leaves.items) |leaf| {
            if (std.mem.eql(u8, leaf.pane, f)) break leaf.rect;
        } else return null;
        var best: ?geometry.Leaf = null;
        var best_gap: u32 = 0;
        var best_shared: u32 = 0;
        for (l.leaves.items) |leaf| {
            if (std.mem.eql(u8, leaf.pane, f)) continue;
            const n = neighbour(from, leaf.rect, d) orelse continue;
            const better = best == null or
                n.gap < best_gap or
                (n.gap == best_gap and
                    (n.shared > best_shared or
                        (n.shared == best_shared and idLess(leaf.pane, best.?.pane))));
            if (!better) continue;
            best = leaf;
            best_gap = n.gap;
            best_shared = n.shared;
        }
        const next = best orelse return null;
        if (next.pane.len > buf.len) return null;
        @memcpy(buf[0..next.pane.len], next.pane);
        return buf[0..next.pane.len];
    }

    fn enterDrawer(self: *App, d: Direction) !void {
        const slot: float_geometry.Slot = switch (d) {
            .left => .left,
            .right => .right,
            .up, .down => return,
        };
        const o = self.sessionDrawer(slot) orelse return;
        if (!o.shown) return self.showGlobal(o, true);
        const back = if (self.focus) |f| try self.a.dupe(u8, f) else null;
        if (o.back) |b| self.a.free(b);
        o.back = back;
        try self.setFocus(o.pane);
    }

    /// Moving from a drawer towards the panes: an overlaying drawer
    /// closes; a pushing one hands the focus back.
    fn leaveDrawer(self: *App, o: *Overlay, d: Direction) !void {
        if (d != (if (o.drawer.?.slot == .left) Direction.right else Direction.left)) return;
        if (!self.pushing(o)) return self.showGlobal(o, false);
        if (o.back) |b| if (self.visibleNow(b) and self.overlay(b) == null) return self.setFocus(b);
        const w = self.activeWorkspace() orelse return;
        try self.setFocus(self.zoomedId() orelse lowest(w.nodes) orelse return);
    }

    pub fn setFocus(self: *App, id: []const u8) !void {
        const changed = self.focus == null or !std.mem.eql(u8, self.focus.?, id);
        // Focusing a tiled pane behind the zoomed one ends the zoom, also
        // when it had the focus already (a focused float went away).
        if (self.zoom) |z| if (!std.mem.eql(u8, z, id) and self.overlay(id) == null) {
            self.unzoom();
            try self.place();
        };
        const owned = try self.a.dupe(u8, id);
        if (self.focus) |f| self.a.free(f);
        self.focus = owned;
        self.dirty = true;
        if (changed or self.refocus_due) try self.refocusLeader();
        if (changed) try self.clearAttention(id);
        try self.raiseFloat(id);
    }

    /// A focused float that another float of its workspace covers comes to
    /// the front (`pane.raise`); the daemon's `pane.raised` redraws it.
    /// A viewer without write on the workspace is refused; that reply is
    /// dropped, so focusing only draws.
    fn raiseFloat(self: *App, id: []const u8) !void {
        const o = self.overlay(id) orelse return;
        if (o.layer != .float or !self.overlayVisible(o)) return;
        for (self.overlays.list.items) |*x| {
            if (x == o or x.layer != .float or x.z <= o.z) continue;
            if (!std.mem.eql(u8, x.workspace, o.workspace)) continue;
            return self.requestKeyed("pane.raise", .raise, .{ .pane = id });
        }
    }

    /// A `pane.split` or `workspace.create` reply this screen asked for.
    /// The topology event may come before or after it.
    fn wantFocus(self: *App, ok: Value) !void {
        if (self.target != .session) return;
        const pane_id = json.str(ok, "pane") orelse return;
        const workspace_id = json.str(ok, "workspace") orelse return;
        const pane_owned = try self.a.dupe(u8, pane_id);
        errdefer self.a.free(pane_owned);
        const workspace_owned = try self.a.dupe(u8, workspace_id);
        self.dropWantFocus();
        self.want_focus = .{ .pane = pane_owned, .workspace = workspace_owned };
        // A pane this screen created starts in `keys.start`.
        if (!self.leaderPending()) attach_keys.startIn(self, self.keyboard.map.start);
        try self.applyWantFocus();
    }

    /// A `pane.move` reply for a move this screen follows: show the
    /// workspace the pane went to, the pane focused. A move into another
    /// session (none this screen starts) is not followed.
    fn followMove(self: *App, ok: Value) !void {
        if (self.target != .session or self.quit != null) return;
        if (!std.mem.eql(u8, json.str(ok, "session") orelse return, self.target.session)) return;
        const pane_id = json.str(ok, "pane") orelse return;
        const workspace_id = json.str(ok, "workspace") orelse return;
        const pane_owned = try self.a.dupe(u8, pane_id);
        errdefer self.a.free(pane_owned);
        const workspace_owned = try self.a.dupe(u8, workspace_id);
        self.dropWantFocus();
        self.want_focus = .{ .pane = pane_owned, .workspace = workspace_owned };
        try self.applyWantFocus();
    }

    fn dropWantFocus(self: *App) void {
        if (self.want_focus) |x| x.deinit(self.a);
        self.want_focus = null;
    }

    /// Focus this screen's new pane once its workspace holds it: switch to that
    /// workspace if needed and leave a zoom that would hide it. Only this screen
    /// moves; focus stays screen-local.
    fn applyWantFocus(self: *App) !void {
        const want = self.want_focus orelse return;
        const w = self.workspace(want.workspace) orelse return;
        if (!contains(w.nodes, want.pane) and self.overlay(want.pane) == null) return;
        self.want_focus = null;
        defer want.deinit(self.a);
        if (self.active == null or !std.mem.eql(u8, self.active.?, want.workspace)) {
            self.setActive(try self.a.dupe(u8, want.workspace));
            self.unzoom();
            // Not `reconcile`: its fallback pane would be focused first.
            try self.reconcileViews();
        } else if (self.zoom) |z| if (!std.mem.eql(u8, z, want.pane)) {
            self.unzoom();
            try self.place();
        };
        // Asked for, so it clears attention even where the fallback
        // already put focus.
        const same = self.focus != null and std.mem.eql(u8, self.focus.?, want.pane);
        try self.setFocus(want.pane);
        if (same) try self.clearAttention(want.pane);
    }

    /// Focusing a pane clears its attention, sent under this
    /// screen's own identity, unless `attention.sticky`.
    fn clearAttention(self: *App, id: []const u8) !void {
        if (self.shared.attention.sticky) return;
        const info = self.shared.pane(id) orelse return;
        if (info.level == .none) return;
        try self.request("pane.attention", .{ .pane = id, .clear = true });
    }

    /// The daemon raises `info` for a BEL or a blocked report without
    /// knowing any screen's focus, and on the focused pane the user is already
    /// looking at it. `warn` and `urgent` stay until the user or a product acts.
    fn clearSeenAttention(self: *App, data: Value) !void {
        const f = self.focus orelse return;
        if (!std.mem.eql(u8, json.str(data, "level") orelse return, "info")) return;
        if (std.mem.eql(u8, json.str(data, "pane") orelse return, f)) try self.clearAttention(f);
    }

    // ------------------------------------------------------------ sessions

    /// `close-session`: ask the daemon for the session's workspaces; the reply
    /// closes it, or opens the confirm float when it has any.
    pub fn closeSession(self: *App, id: []const u8) !void {
        try self.requestKeyed("session.get", .close_session, .{ .session = id });
    }

    fn closeSessionReply(self: *App, v: Value) !void {
        const ok = json.get(v, "ok") orelse {
            if (errorCode(v)) |code| self.say(
                "close-session: {s}",
                .{code},
            );
            return;
        };

        // A late reply never covers another surface, nor swaps an open
        // confirm for another under the user's `y`.
        if (self.modal() != null or self.quit != null) return;

        const sid = json.str(ok, "session") orelse return;
        if (sid.len == 0) return;
        const workspaces = if (json.get(ok, "workspaces")) |w|
            (if (w == .array) w.array.items.len else 0)
        else
            0;

        var panes: usize = 0;
        for (self.shared.panes.items) |p| {
            if (std.mem.eql(u8, p.session, sid)) panes += 1;
        }

        if (workspaces == 0 and panes == 0)
            return self.request("session.remove", .{ .session = sid, .recursive = true });
        const id = try self.a.dupe(u8, sid);
        errdefer self.a.free(id);
        const name = try self.a.dupe(u8, json.str(ok, "name") orelse "");
        self.session_close = .{ .id = id, .name = name, .workspaces = workspaces, .panes = panes };
        self.dirty = true;
    }

    /// A key while the session close or quit confirm is open: `y` closes
    /// the session or stops the server, `esc` keeps it
    /// (`surface_keys.session_close_confirm`, `quit_confirm`); other keys
    /// are swallowed.
    pub fn sessionCloseKey(self: *App, k: term.Input.Key) !void {
        if (k.action == .release) return;
        const sc = self.session_close.?;
        const table: []const surface_keys.Entry(surface_keys.Confirm) = if (sc.server)
            &surface_keys.quit_confirm
        else
            &surface_keys.session_close_confirm;
        const act = attach_keys.surfaceAct(surface_keys.Confirm, table, k) orelse return;
        defer sc.deinit(self.a);
        self.session_close = null;
        self.dirty = true;
        if (act == .keep) return;
        if (sc.server) return self.requestKeyed("server.stop", .quit, struct {}{});
        try self.request("session.remove", .{ .session = sc.id, .recursive = true });
    }

    /// `quit`: stop the server (`server.stop`: screens detach, panes end).
    /// With running panes (`pane.list`; exited ones do not count), the
    /// confirm float asks first; `y` stops, `esc` keeps.
    fn quitServer(self: *App) !void {
        if (self.modal() != null or self.quit != null) return;
        try self.requestKeyed("pane.list", .quit, struct {}{});
    }

    fn quitPanesReply(self: *App, v: Value) !void {
        const ok = json.get(v, "ok") orelse {
            if (errorCode(v)) |code| self.say("quit: {s}", .{code});
            return;
        };
        // A late reply never covers another surface.
        if (self.modal() != null or self.quit != null) return;
        var panes: usize = 0;
        if (json.get(ok, "panes")) |list| if (list == .array) for (list.array.items) |p| {
            const exited = json.get(p, "exited");
            if (exited == null or exited.? != .bool or !exited.?.bool) panes += 1;
        };
        if (panes == 0) return self.requestKeyed("server.stop", .quit, struct {}{});
        const id = try self.a.dupe(u8, "");
        errdefer self.a.free(id);
        const name = try self.a.dupe(u8, "");
        self.session_close = .{
            .id = id,
            .name = name,
            .workspaces = 0,
            .panes = panes,
            .server = true,
        };
        self.dirty = true;
    }

    /// A refused `server.stop` says why on the status line; an accepted
    /// one ends the screen with `server.stopping`.
    fn quitReply(self: *App, v: Value) void {
        const code = errorCode(v) orelse return;
        if (std.mem.eql(u8, code, "denied.admin"))
            return self.say(
                "quit: denied.admin: stopping the server needs admin on server:root",
                .{},
            );
        self.say("quit: {s}", .{code});
    }

    /// `new-session`: a session with a shell workspace; this screen switches
    /// to it once the workspace is there.
    pub fn newSession(self: *App) !void {
        if (self.target != .session) return self.needSession("new-session");
        try self.createSession("", null);
    }

    /// `session.create` named `name`; its shell starts in `cwd`, which also
    /// becomes its `root` tag (null: the server's default). It owns `cwd`
    /// once it returns without an error.
    fn createSession(self: *App, name: []const u8, cwd: ?[]u8) !void {
        try self.requestKeyed("session.create", .new_session, .{ .name = name });
        if (self.new_session_cwd) |old| self.a.free(old);
        self.new_session_cwd = cwd;
    }

    fn newSessionReply(self: *App, verb: []const u8, v: Value) !void {
        const err = errorCode(v);
        if (std.mem.eql(u8, verb, "session.create")) {
            const cwd = self.new_session_cwd;
            self.new_session_cwd = null;
            defer if (cwd) |x| self.a.free(x);
            if (err) |code| return self.say("new-session: {s}", .{code});
            const sid = json.str(json.get(v, "ok") orelse return, "session") orelse return;
            if (sid.len == 0) return;
            try ac.setOwned(self.a, &self.new_session, sid);
            if (cwd) |root| {
                const Tag = struct { key: []const u8, value: []const u8 };
                try self.request(
                    "session.tag",
                    .{ .session = sid, .set = &[_]Tag{.{ .key = "root", .value = root }} },
                );
            }
            return self.openShell(
                "workspace.create",
                .new_session,
                .{ .session = sid, .cwd = cwd },
            );
        }
        const sid = self.new_session orelse return;
        defer self.a.free(sid);
        self.new_session = null;
        if (err) |code| {
            // Never leave the empty session behind.
            try self.request("session.remove", .{ .session = sid });
            return self.say("new-session: {s}", .{code});
        }
        try self.switchSession(sid);
    }

    pub fn selectWorkspaceId(self: *App, id: []const u8) !void {
        if (self.workspace(id) == null) return self.say("workspace {s} is gone", .{id});
        if (self.active) |active| if (std.mem.eql(u8, active, id)) return;
        try self.goWorkspace(id);
    }

    /// Ask the server to put workspace `id` on this screen (`screen.show`);
    /// it shows once `screen.workspace_changed` says so. A screen the
    /// server has no id for yet shows it at once.
    fn goWorkspace(self: *App, id: []const u8) !void {
        const mine = self.screen_id orelse return self.showWorkspace(id);
        if (self.raw) return self.showWorkspace(id);
        try self.request("screen.show", .{ .screen = mine, .workspace = id });
    }

    /// A `session.list` reply for `session-next` / `session-prev`: the
    /// neighbour of this session in ID order, wrapping. Every screen of
    /// the session moves there, or with `here` this one only.
    fn cycleSession(self: *App, ok: Value, forward: bool, here_only: bool) !void {
        if (self.target != .session or self.quit != null) return;
        const list = json.get(ok, "sessions") orelse return;
        if (list != .array) return;
        const here = self.target.session;
        var best: ?[]const u8 = null;
        var wrap: ?[]const u8 = null;
        for (list.array.items) |item| {
            const id = json.str(item, "session") orelse continue;
            if (std.mem.eql(u8, id, here)) continue;
            // forward: the smallest ID after this one, else the smallest.
            const after = if (forward) idLess(here, id) else idLess(id, here);
            const better = struct {
                fn f(fwd: bool, x: []const u8, y: ?[]const u8) bool {
                    const cur = y orelse return true;
                    return if (fwd) idLess(x, cur) else idLess(cur, x);
                }
            }.f;
            if (after) {
                if (better(forward, id, best)) best = id;
            } else if (better(forward, id, wrap)) wrap = id;
        }
        const id = best orelse wrap orelse return self.say("no other session", .{});
        try if (here_only) self.switchSession(id) else self.switchSessionAll(id);
    }

    /// `screen.workspace_changed`: what a screen shows. For this screen,
    /// the server put a workspace on it (`screen.show`, its own switch
    /// keys included): show it once the topology holds it.
    fn workspaceChanged(self: *App, data: Value) !void {
        const sid = json.str(data, "screen") orelse return error.BadEvent;
        const wid = json.str(data, "workspace") orelse return error.BadEvent;
        try self.noteScreenShows(sid, wid);
        self.dirty = true;
        const mine = self.screen_id orelse return;
        if (!std.mem.eql(u8, mine, sid) or self.target != .session or self.quit != null) return;
        // The server knows it: no `screen.size` echoes it back.
        try self.sized.setWorkspace(self.a, wid);
        try ac.setOwned(self.a, &self.want_workspace, wid);
        try self.applyWantWorkspace();
    }

    /// Screen `id` shows workspace `to` now; null: it detached.
    fn noteScreenShows(self: *App, id: []const u8, to: ?[]const u8) !void {
        for (self.screens_shown.items, 0..) |*x, i| if (std.mem.eql(u8, x.screen, id)) {
            const w = to orelse {
                x.deinit(self.a);
                _ = self.screens_shown.orderedRemove(i);
                self.dirty = true;
                return;
            };
            const owned = try self.a.dupe(u8, w);
            self.a.free(x.workspace);
            x.workspace = owned;
            return;
        };
        const w = to orelse return;
        try self.screens_shown.ensureUnusedCapacity(self.a, 1);
        const screen = try self.a.dupe(u8, id);
        errdefer self.a.free(screen);
        self.screens_shown.appendAssumeCapacity(
            .{ .screen = screen, .workspace = try self.a.dupe(u8, w) },
        );
    }

    /// Whether a screen other than this one shows workspace `id`.
    pub fn shownElsewhere(self: *const App, id: []const u8) bool {
        for (self.screens_shown.items) |x| {
            if (self.screen_id) |mine| if (std.mem.eql(u8, mine, x.screen)) continue;
            if (std.mem.eql(u8, x.workspace, id)) return true;
        }
        return false;
    }

    /// The workspace the server has this screen on, as its `screen`
    /// entity and `screen.workspace_changed` said; null when none.
    fn placedOn(self: *const App) ?[]const u8 {
        const mine = self.screen_id orelse return null;
        for (self.screens_shown.items) |x| if (std.mem.eql(u8, x.screen, mine)) return x.workspace;
        return null;
    }

    /// `screen.moved` for this screen (a program spent its ticket): show
    /// the session, then focus the pane once its workspace holds it.
    fn screenMoved(self: *App, data: Value) !void {
        const mine = self.screen_id orelse return;
        if (!std.mem.eql(u8, mine, json.str(data, "screen") orelse return)) return;
        if (self.target != .session or self.quit != null) return;
        const sid = json.str(data, "session") orelse return error.BadEvent;
        var want: ?WantFocus = null;
        errdefer if (want) |x| x.deinit(self.a);
        if (json.str(data, "pane")) |pid| if (json.str(data, "workspace")) |wid| {
            const pane_owned = try self.a.dupe(u8, pid);
            errdefer self.a.free(pane_owned);
            want = .{ .pane = pane_owned, .workspace = try self.a.dupe(u8, wid) };
        };
        self.dirty = true;
        if (!std.mem.eql(u8, sid, self.target.session)) {
            try self.switchSession(sid);
            if (self.switch_focus) |old| old.deinit(self.a);
            self.switch_focus = want;
            return;
        }
        const next = want orelse return;
        self.dropWantFocus();
        self.want_focus = next;
        try self.applyWantFocus();
    }

    /// The session to show once `gone` is removed: the next one in ID
    /// order, wrapping.
    fn nextSession(self: *App, gone: []const u8) ?[]const u8 {
        var best: ?[]const u8 = null;
        var wrap: ?[]const u8 = null;
        for (self.shared.sessions.items) |x| {
            if (std.mem.eql(u8, x.id, gone)) continue;
            if (idLess(gone, x.id)) {
                if (best == null or idLess(x.id, best.?)) best = x.id;
            } else if (wrap == null or idLess(x.id, wrap.?)) wrap = x.id;
        }
        return best orelse wrap;
    }

    /// Switch session: every screen of this session moves to `id`
    /// (`screen.switch` with `all`), this one included once
    /// `screen.moved` says so; each shows the workspace it showed there
    /// last. A screen the server has no id for moves alone.
    pub fn switchSessionAll(self: *App, id: []const u8) !void {
        if (self.target != .session or std.mem.eql(u8, self.target.session, id)) return;
        const mine = self.screen_id orelse return self.switchSession(id);
        if (self.raw) return self.switchSession(id);
        try self.request("screen.switch", .{ .screen = mine, .session = id, .all = true });
    }

    /// Re-attach this screen to another session; the transport does the rest.
    pub fn switchSession(self: *App, id: []const u8) !void {
        if (self.target != .session or std.mem.eql(u8, self.target.session, id)) return;
        const owned = try self.a.dupe(u8, id);
        errdefer self.a.free(owned);
        // A failed detach leaves no pending switch for a later quit to act on.
        try self.detachAll();
        if (self.switch_to) |old| self.a.free(old);
        self.switch_to = owned;
        self.quit = "switch session";
    }

    /// The close confirm: an S box centred over the pane, titled
    /// `close pane`, with the pane's text; its keys are on the key line.
    fn drawConfirm(self: *App, surface: *Surface) !void {
        const id = self.confirmPane() orelse return;
        const c = self.closeConfirm(id).?;
        const p = self.pane(id) orelse return;
        try self.drawConfirmBox(
            surface,
            if (p.rect.width > 0) p.rect else self.paneArea(),
            "close pane",
            c.text,
        );
    }

    /// The close confirm over the pane area for a session close: its name,
    /// workspaces and panes; or, for quit, how many panes end.
    fn drawSessionClose(self: *App, surface: *Surface, sc: SessionClose) !void {
        var buf: [256]u8 = undefined;
        if (sc.server) {
            const noun = if (sc.panes == 1) "pane" else "panes";
            var cbuf: [32]u8 = undefined;
            const count = std.fmt.bufPrint(&cbuf, "{d} {s}", .{ sc.panes, noun }) catch "";
            const text = std.fmt.bufPrint(
                &buf,
                "{s} {s} and every screen detaches.",
                .{ count, if (sc.panes == 1) "ends" else "end" },
            ) catch "every pane ends.";
            return self.drawConfirmBoxCounted(
                surface,
                self.surfaceArea(),
                "stop venomx",
                count,
                text,
            );
        }

        const text = std.fmt.bufPrint(
            &buf,
            "{s}: {d} {s}, {d} {s}",
            .{
                if (sc.name.len > 0) sc.name else sc.id,
                sc.workspaces,
                if (sc.workspaces == 1) "workspace" else "workspaces",
                sc.panes,
                if (sc.panes == 1) "pane" else "panes",
            },
        ) catch "close the session?";

        try self.drawConfirmBox(surface, self.surfaceArea(), "close session", text);
    }

    /// A confirm: an S box centred over `r`, everything behind it dimmed,
    /// titled `title`, holding `text`. Its keys are on the key line
    /// (`confirmLine`), never in the box.
    fn drawConfirmBox(
        self: *App,
        surface: *Surface,
        r: Rect,
        title: []const u8,
        text: []const u8,
    ) !void {
        return self.drawConfirmBoxCounted(surface, r, title, "", text);
    }

    /// `drawConfirmBox` with `right` (a count) at the right of the title.
    fn drawConfirmBoxCounted(
        self: *App,
        surface: *Surface,
        r: Rect,
        title: []const u8,
        right: []const u8,
        text: []const u8,
    ) !void {
        if (r.width < 12 or r.height < 3) return;
        surface.setCursor(null);
        try self.dimBehind(surface, self.paneArea());
        const outer = surface_frame.place(.s, r, 1);
        try self.drawFrame(surface, outer, title, right);
        const inner = surface_frame.inner(outer).width;
        try surface.text(
            .{ .x = outer.x + 2, .y = outer.y + 1, .width = inner, .height = 1 },
            text,
            styles.floatTitle(self.chrome, self.look.transparent),
        );
    }

    /// The input row of a floating surface (`surface_rows.input`): `› `,
    /// the text with the cursor after it, or `placeholder` while empty.
    pub fn drawInput(
        self: *App,
        surface: *Surface,
        line: Rect,
        text: []const u8,
        placeholder: []const u8,
    ) !void {
        try surface_rows.input(
            surface,
            line.region(),
            styles.inputLook(self.chrome, self.look.transparent),
            text,
            text.len,
            placeholder,
        );
    }

    /// The rename box: an S box centred over the pane area, titled
    /// `rename workspace` or `rename session`, holding the one input line.
    /// Nothing is listed behind it.
    fn drawRenameBox(self: *App, surface: *Surface, box: *const RenameBox) !void {
        const area = self.surfaceArea();
        if (area.width < 12 or area.height < 3) return;
        const outer = surface_frame.place(.s, area, 1);
        try self.drawFrame(surface, outer, box.title(), "");
        const line = surface_frame.inner(outer);
        // An unnamed session is shown by its ID.
        try self.drawInput(
            surface,
            line,
            box.text.items,
            if (box.kind == .session) box.id else "unnamed",
        );
    }

    pub fn sortWorkspaces(self: *App) void {
        sortList(self.workspaces.items);
    }

    /// `workspace-<n>`: workspace number n + 1. Nobody uses it: the server
    /// creates it empty and this screen shows it once it is there.
    pub fn selectWorkspace(self: *App, n: usize) !void {
        const s = switch (self.target) {
            .session => |x| x,
            .pane => return,
        };
        const number: u32 = @intCast(n + 1);
        for (self.workspaces.items) |w| if (w.number == number) {
            if (self.active) |active| if (std.mem.eql(u8, active, w.id)) return;
            return self.goWorkspace(w.id);
        };
        try self.requestKeyed("workspace.create", .visit, .{ .session = s, .number = number });
    }

    /// A `workspace.create` reply for a workspace this screen went to by number.
    fn visitReply(self: *App, v: Value) !void {
        const ok = json.get(v, "ok") orelse {
            if (errorCode(v)) |code| self.say(
                "workspace: {s}",
                .{code},
            );
            return;
        };
        const id = json.str(ok, "workspace") orelse return;
        if (self.screen_id != null and !self.raw) return self.goWorkspace(id);
        try ac.setOwned(self.a, &self.want_workspace, id);
        try self.applyWantWorkspace();
    }

    /// Show the workspace gone to by number once the topology holds it.
    fn applyWantWorkspace(self: *App) !void {
        const id = self.want_workspace orelse return;
        if (self.workspace(id) == null) return;
        self.want_workspace = null;
        defer self.a.free(id);
        if (self.active) |active| if (std.mem.eql(u8, active, id)) return;
        try self.showWorkspace(id);
    }

    fn cycleWorkspace(self: *App, forward: bool) !void {
        if (self.workspaces.items.len < 2) return;
        self.sortWorkspaces();
        var at: usize = 0;
        if (self.active) |id| for (self.workspaces.items, 0..) |w, i| if (std.mem.eql(
            u8,
            w.id,
            id,
        )) {
            at = i;
        };
        const n = self.workspaces.items.len;
        try self.goWorkspace(
            self.workspaces.items[if (forward) (at + 1) % n else (at + n - 1) % n].id,
        );
    }

    /// `owned` becomes the shown workspace; the one it replaces becomes the last.
    fn setActive(self: *App, owned: []u8) void {
        if (self.active) |old| {
            if (std.mem.eql(u8, old, owned)) {
                self.a.free(old);
            } else {
                if (self.last_workspace) |x| self.a.free(x);
                self.last_workspace = old;
            }
        }
        self.active = owned;
    }

    /// `workspace-last`: back to the workspace shown before this one.
    fn lastWorkspace(self: *App) !void {
        if (self.target != .session) return;
        const id = self.last_workspace orelse return self.say("no last workspace", .{});
        if (self.workspace(id) == null) return self.say("no last workspace", .{});
        try self.goWorkspace(id);
    }

    /// `rename-workspace`: the rename box on the current workspace.
    fn renameWorkspace(self: *App) !void {
        if (self.target != .session) return;
        const id = self.active orelse return self.say("no workspace", .{});
        const w = self.workspace(id) orelse return self.say("no workspace", .{});
        try self.openRename(.workspace, id, w.name);
    }

    /// The rename box on workspace or session `id`, prefilled with `name`; it
    /// replaces any open picker.
    pub fn openRename(self: *App, kind: RenameBox.Kind, id: []const u8, name: []const u8) !void {
        var box: RenameBox = .{ .kind = kind, .id = try self.a.dupe(u8, id) };
        errdefer box.deinit(self.a);
        var buf: [RenameBox.max]u8 = undefined;
        try box.text.appendSlice(self.a, edges.clean(&buf, name[0..@min(name.len, RenameBox.max)]));
        pickers.close(self);
        if (self.rename) |*old| old.deinit(self.a);
        self.rename = box;
        self.dirty = true;
    }

    fn closeRename(self: *App) void {
        if (self.rename) |*r| r.deinit(self.a);
        self.rename = null;
        self.dirty = true;
    }

    /// The rename box's keys (`surface_keys.rename`): `enter` renames,
    /// `esc` cancels, the rest edit.
    pub fn renameKey(self: *App, k: term.Input.Key) !void {
        const box = &self.rename.?;
        const line = &box.text;
        if (attach_keys.surfaceAct(
            surface_keys.Rename,
            &surface_keys.rename,
            k,
        )) |act| switch (act) {
            .cancel => self.closeRename(),
            .rename => {
                const name = std.mem.trim(u8, line.items, " ");
                switch (box.kind) {
                    .workspace => try self.request(
                        "workspace.rename",
                        .{ .workspace = box.id, .name = name },
                    ),
                    .session => try self.request(
                        "session.rename",
                        .{ .session = box.id, .name = name },
                    ),
                }
                self.closeRename();
            },
            .delete => pick_list.backspace(line),
            .clear => line.clearRetainingCapacity(),
        } else try self.typeInto(line, RenameBox.max, k);

        self.dirty = true;
    }

    /// A typed key's text appended to a box's input `line`, while it stays
    /// within `max` bytes; a key with ctrl or alt types nothing.
    fn typeInto(self: *App, line: *std.ArrayList(u8), max: usize, k: term.Input.Key) !void {
        if (k.mods.ctrl or k.mods.alt) return;
        if (k.text) |t| {
            if (t.len > 0 and line.items.len + t.len <= max) try line.appendSlice(self.a, t);
            return;
        }
        const c = keyChar(k);
        if (c >= 0x20 and c < 0x7f and line.items.len < max) try line.append(self.a, @intCast(c));
    }

    /// `new-session-options`: the new-session box, its cwd line holding the
    /// directory the focused pane reports (from `~` under $HOME); it
    /// replaces any open picker.
    fn openNewSessionBox(self: *App) !void {
        if (self.target != .session) return self.needSession("new-session-options");
        const p = self.focused();
        // Another host's directory cannot be entered here: it is left out.
        const dir = try cwd_report.local(self.a, if (p) |x| pwdOf(x) else null, self.local_host);
        defer if (dir) |x| self.a.free(x);
        const shown = if (dir) |x|
            try pane_text.display(self.a, .{ .host = "", .path = x }, self.home, self.local_host)
        else
            try self.a.dupe(u8, "");
        defer self.a.free(shown);
        var box = try NewSessionBox.init(self.a, shown, self.dir_fs, self.home);
        errdefer box.deinit(self.a);
        pickers.close(self);
        if (self.new_session_box) |*old| old.deinit(self.a);
        self.new_session_box = box;
        self.dirty = true;
    }

    /// Reads this machine's hostname into `local_host`, held in the App's
    /// own buffer so it lives as long as the App; empty when unreadable.
    pub fn readLocalHost(self: *App) void {
        self.local_host = std.posix.gethostname(&self.local_host_buf) catch "";
    }

    fn closeNewSessionBox(self: *App) void {
        if (self.new_session_box) |*b| b.deinit(self.a);
        self.new_session_box = null;
        self.dirty = true;
    }

    /// The new-session box's keys (`surface_keys.new_session`): `enter`
    /// makes the session, `esc` cancels, `tab` moves to the other line,
    /// the rest edit the line with the cursor. While the cwd line's
    /// directory list is open, its keys (`surface_keys.cwd_list`) go to it
    /// first: `tab` accepts, `esc` closes the list and not the box.
    pub fn newSessionKey(self: *App, k: term.Input.Key) !void {
        const box = &self.new_session_box.?;
        const line, const max = box.line();
        self.dirty = true;
        // The refused directory's note stays until the next key.
        box.bad_cwd = false;
        if (try box.listKey(k)) return;
        const act = attach_keys.surfaceAct(
            surface_keys.NewSession,
            &surface_keys.new_session,
            k,
        ) orelse {
            const before = line.items.len;
            try self.typeInto(line, max, k);
            if (line.items.len != before) try box.edited();
            return;
        };

        switch (act) {
            .cancel => self.closeNewSessionBox(),
            .switch_field => box.switchField(),
            .delete => {
                pick_list.backspace(line);
                try box.edited();
            },
            .clear => {
                line.clearRetainingCapacity();
                try box.edited();
            },
            .create => {
                const cwd = NewSessionBox.resolveCwd(
                    self.a,
                    box.cwd.value(),
                    self.home,
                ) catch |err| switch (err) {
                    error.NotAbsolute => {
                        box.bad_cwd = true;
                        box.at = .cwd;
                        return;
                    },
                    else => |e| return e,
                };
                errdefer if (cwd) |x| self.a.free(x);
                try self.createSession(box.sessionName(), cwd);
                self.closeNewSessionBox();
            },
        }
    }

    /// The new-session box: an S box centred over the pane area with a
    /// label row over each of its two input lines. The cursor is on the
    /// line that takes the keys.
    fn drawNewSessionBox(self: *App, surface: *Surface, box: *const NewSessionBox) !void {
        const area = self.surfaceArea();
        if (area.width < 12 or area.height < 6) return;
        const outer = surface_frame.place(.s, area, 4);
        try self.drawFrame(surface, outer, "new session", "");
        const in = surface_frame.inner(outer);
        const ground = styles.floatGround(self.chrome, self.look.transparent);
        var faint = self.chrome.faintText();
        faint.bg = ground.bg;
        var warn = self.chrome.text(self.chrome.theme.roles.warn);
        warn.bg = ground.bg;
        const labels = [2]struct { []const u8, Style }{
            .{ "name", faint },
            if (box.bad_cwd)
                .{ "cwd: an absolute path, or one that starts with ~", warn }
            else
                .{ "cwd", faint },
        };
        for (labels, 0..) |l, i| try surface.text(
            .{ .x = in.x, .y = in.y + @as(u16, @intCast(2 * i)), .width = in.width, .height = 1 },
            text_width.fitPrefix(l[0], in.width),
            l[1],
        );

        const name_row: Rect = .{ .x = in.x, .y = in.y + 1, .width = in.width, .height = 1 };
        const cwd_row: Rect = .{ .x = in.x, .y = in.y + 3, .width = in.width, .height = 1 };
        // The line with the cursor is drawn last: its cursor stays.
        const rows = [2]struct { Rect, []const u8, []const u8 }{
            .{ name_row, box.name.items, "unnamed" },
            .{ cwd_row, box.cwd.value(), "the server's working directory" },
        };
        const first: usize = if (box.at == .name) 1 else 0;
        for ([2]usize{ first, 1 - first }) |i|
            try self.drawInput(surface, rows[i][0], rows[i][1], rows[i][2]);

        // The directory list hangs under the cwd line, on the box's ground.
        try box.drawList(surface, cwd_row.region(), &styles.listTheme(self.chrome, self.look.transparent));
    }

    fn showWorkspace(self: *App, id: []const u8) !void {
        const owned = try self.a.dupe(u8, id);
        self.setActive(owned);
        if (self.focus) |f| self.a.free(f);
        self.focus = null;
        self.unzoom();
        try self.reconcile();
    }

    fn paneAt(self: *const App, x: i16, y: i16) ?*PaneView {
        if (x < 0 or y < 0) return null;
        // The topmost overlay under the pointer wins over tiled panes.
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const order = self.overlayOrder(arena.allocator()) catch &.{};
        var i = order.len;
        while (i > 0) {
            i -= 1;
            const o = order[i];
            if (o.outer.contains(x, y)) return self.pane(o.pane);
        }
        for (self.panes.items) |p| {
            if (self.overlay(p.stream.pane) != null) continue;
            if (p.shown().contains(x, y)) return p;
        }
        return null;
    }

    pub fn releaseMouse(self: *App) void {
        if (self.mouse_capture) |capture| self.a.free(capture.pane);
        self.mouse_capture = null;
    }

    fn mouse(self: *App, host_mouse: term.Input.Mouse) !void {
        var m = host_mouse;
        // A held float takes the gesture until the button is let go.
        if (self.float_drag != null) switch (m.action) {
            .drag, .motion => return float_place.floatDragTo(self, m),
            .release => return float_place.dropFloat(self),
            // A press without the release before it ends the old drag.
            .press => try float_place.dropFloat(self),
        };
        // So does a held drawer gutter.
        if (self.drawer_drag != null) switch (m.action) {
            .drag, .motion => return drawer_resize.dragTo(self, m),
            .release => return drawer_resize.drop(self),
            .press => try drawer_resize.drop(self),
        };

        // So does a held gap between tiles.
        if (self.split_drag != null) switch (m.action) {
            .drag, .motion => return split_resize.dragTo(self, m),
            .release => return split_resize.drop(self),
            .press => split_resize.drop(self),
        };

        // The key line is drawn over everything on its row.
        if (self.mouse_capture == null)
            if (self.keyLineRow()) |row| if (m.y == row) return;
        if (self.mouse_capture == null and try toast_stack.toastClick(self, m)) return;
        if (self.mouse_capture == null and try float_place.floatGrab(self, m)) return;
        if (self.mouse_capture == null and try drawer_resize.grab(self, m)) return;
        if (self.mouse_capture == null and try split_resize.grab(self, m)) return;
        if (self.mouse_capture == null)
            if (self.statusRow()) |row| if (m.y == row) return top_line.click(self, m);
        const p = if (self.mouse_capture) |capture| self.pane(capture.pane) orelse {
            self.releaseMouse();
            return;
        } else self.paneAt(m.x, m.y) orelse return;

        const area = p.shown();
        if (area.width == 0 or area.height == 0) {
            self.releaseMouse();
            return;
        }

        // Keep a gesture with the pane where it began; clamp outside drags.
        m.x = @intCast(
            std.math.clamp(@as(i32, m.x), area.x, @as(i32, area.x) + area.width - 1),
        );

        m.y = @intCast(
            std.math.clamp(@as(i32, m.y), area.y, @as(i32, area.y) + area.height - 1),
        );

        const vt = p.stream.vt orelse return;
        const modes = try vt.inputModes();
        const local = if (self.mouse_capture) |capture|
            capture.local
        else
            m.mods.shift or !modes.mouse_tracking;

        if (m.action == .press and
            (m.button == .left or m.button == .middle or m.button == .right))
        {
            self.releaseMouse();
            self.mouse_capture = .{ .pane = try self.a.dupe(u8, p.stream.pane), .local = local };
            try self.setFocus(p.stream.pane);
        }

        defer if (m.action == .release) self.releaseMouse();
        if (!local) {
            if (!canInput(p)) return;
            // Scrolling changes which emulator rows are visible. Program
            // mouse input returns to live before mapping the displayed crop.
            if (p.follow()) self.dirty = true;
            m.x -= @intCast(p.rect.x);
            m.y = @intCast(@as(u64, @intCast(m.y)) - p.rect.y + p.topRow() - vt.rows().active);
            const bytes = vt.encodeMouse(self.a, m, self.mouse_geometry) catch |err| switch (err) {
                error.Unavailable, error.InvalidValue => return self.say(
                    "mouse encoding unavailable (use Shift for local selection)",
                    .{},
                ),
                else => return err,
            };
            defer self.a.free(bytes);
            return p.stream.input(bytes);
        }

        switch (m.button) {
            .wheel_up => return self.scrolled(p.scrollBy(-3)),
            .wheel_down => return self.scrolled(p.scrollBy(3)),
            .left => {},
            else => return,
        }

        const epoch = vt.rows().epoch;
        const point: Point = .{
            .row = p.topRow() + @as(u64, @intCast(m.y - @as(i16, @intCast(p.rect.y)))),
            .col = @intCast(m.x - @as(i16, @intCast(p.rect.x))),
        };

        if (m.action == .press) try self.setFocus(p.stream.pane);
        if (p.select(m.action, point, epoch)) try self.copy(p);

        self.dirty = true;
    }

    /// Copy the selection to the host clipboard with OSC 52. Local only.
    pub fn copy(self: *App, p: *PaneView) !void {
        const text = try p.selectionText(self.a) orelse return;
        defer self.a.free(text);
        const enc = std.base64.standard.Encoder;
        const buf = try self.a.alloc(u8, enc.calcSize(text.len));
        defer self.a.free(buf);
        try self.host.appendSlice(self.a, "\x1b]52;c;");
        try self.host.appendSlice(self.a, enc.encode(buf, text));
        try self.host.appendSlice(self.a, "\x07");
        self.say("copied {d} bytes", .{text.len});
    }

    fn copyKeyOf(k: term.Input.Key) ?copy_mode.Key {
        if (k.mods.alt or k.mods.super) return null;
        const cp = k.codepoint;
        inline for (.{
            "escape",
            "enter",
            "backspace",
            "left",
            "right",
            "up",
            "down",
            "page_up",
            "page_down",
            "home",
            "end",
        }) |name| {
            if (cp == @backingInt(@field(named, name))) return @field(copy_mode.Key, name);
        }
        if (k.mods.ctrl)
            return if (cp < 0x80)
                .{ .ctrl = std.ascii.toLower(@intCast(cp)) }
            else
                null;
        const ch = keyChar(k);
        return if (ch >= 0x20 and ch != 0x7f) .{ .char = ch } else null;
    }

    pub fn copyKey(self: *App, p: *PaneView, k: term.Input.Key) !void {
        self.dirty = true;
        switch (p.copyKey(copyKeyOf(k))) {
            .none => {},
            .not_found => {
                var buf: [copy_mode.Pattern.max * 4]u8 = undefined;
                self.say("pattern not found: {s}", .{utf8Of(&buf, p.copy.?.last.slice())});
            },
            .leave => p.leaveCopy(),
            .yank => {
                try self.copy(p);
                p.leaveCopy();
            },
        }
    }

    pub fn utf8Of(buf: []u8, cps: []const u21) []const u8 {
        var n: usize = 0;
        for (cps) |cp| {
            if (n + 4 > buf.len) break;
            n += std.unicode.utf8Encode(cp, buf[n..][0..4]) catch continue;
        }
        return buf[0..n];
    }

    /// The right label of a tile's top border, the first that applies: the
    /// focused tile's size in resize mode, copy mode's position, the zoom,
    /// an exited tile's close key, `needs you`, the pane's `note` tag, the
    /// cwd its program reported.
    fn borderTag(self: *const App, buf: []u8, p: *const PaneView) []const u8 {
        if (self.resizing() and self.isFocus(p))
            return edges.sizeTag(buf, p.rect.width, p.rect.height, true);
        const note = p.copyNote(buf);
        if (note.len > 0) return note;
        if (self.zoomed() == p) return edges.zoom_tag;
        if (p.stream.exit != null) {
            var kb: [32]u8 = undefined;
            const k = self.bindKeys(&kb, "close-pane", "");
            if (k.len > 0) return std.fmt.bufPrint(buf, "{s} close", .{k}) catch "";
        } else if (self.paneNeedsYou(p.stream.pane)) return "needs you";
        if (self.shared.pane(p.stream.pane)) |info| if (info.tags.get("note")) |n|
            if (n.len > 0) return n;
        return "";
    }

    /// The fill of a border label that is a chip: the focused size in resize
    /// mode in the signal, the zoom in the signal too; `needs you` is in `warn`.
    fn borderTagStyle(self: *const App, p: *const PaneView) ?Style {
        const c = self.chrome;
        if (self.resizing() and self.isFocus(p)) return styles.signalFill(self.chrome);
        if (p.copy != null) return null;
        if (self.zoomed() == p) return styles.signalFill(self.chrome);
        if (self.paneNeedsYou(p.stream.pane)) return c.text(c.theme.roles.warn);
        return null;
    }

    fn isFocus(self: *const App, p: *const PaneView) bool {
        const f = self.focus orelse return false;
        return std.mem.eql(u8, f, p.stream.pane);
    }

    // ------------------------------------------------------------ drawing

    /// Whether the next render would change anything. Not while a pane with
    /// new output is partway through a synchronized-output frame: drawing it
    /// would show the half-drawn frame and the cursor wherever the program
    /// is writing. The frame's end, or `sync_limit_ms`, releases it.
    pub fn needsRender(self: *const App) bool {
        if (self.syncHeld()) return false;
        return self.dirty or self.pane_damage;
    }

    fn syncHeld(self: *const App) bool {
        const t = self.now();
        for (self.panes.items) |p|
            if (p.damaged)
                if (p.sync_since) |since|
                    if (t < since + sync_limit_ms) return true;
        return false;
    }

    /// Draws the screen, its panes' images included. After pane output
    /// alone, only the rows those panes changed are rewritten; anything else
    /// redraws everything.
    pub fn render(self: *App, surface: *Surface) !void {
        const images = self.drawsImages();
        if (surface.images.on != images) {
            try surface.setImages(images);
            self.dirty = true;
        }
        try self.draw(surface);
        try self.releaseImages(surface);
    }

    /// Has the host delete the images no pane here holds any more. A hidden
    /// pane has no emulator, so it sends its images again when it is back.
    fn releaseImages(self: *App, surface: *Surface) !void {
        var vts: std.ArrayList(term.Vt) = .empty;
        defer vts.deinit(self.a);
        for (self.panes.items) |p| if (p.stream.vt) |vt| try vts.append(self.a, vt);
        try surface.releaseImages(vts.items);
    }

    fn draw(self: *App, surface: *Surface) !void {
        // What a pane's programs are told is its ground (OSC 10/11,
        // `paintedColors`) is what its default cells are painted in.
        surface.setDepth(self.chrome.mode);
        surface.setDefaults(styles.groundDefaults(self.chrome, self.look.transparent));

        defer {
            self.pane_damage = false;
            for (self.panes.items) |p| p.damaged = false;
        }

        // The chrome takes the session's signal tag, in the current theme.
        const tag = self.shared.sessionSignal(self.sessionId());
        const signal: ?term.theme.Swatch = tag.swatch(
            self.chrome.theme,
            self.look.defaultSignal(self.chrome.theme),
        );

        if (!std.meta.eql(signal, self.chrome.signal_swatch)) {
            self.chrome.signal_swatch = signal;
            self.dirty = true;
        }

        if (self.belowFloor()) return self.drawFloor(surface);
        if (self.keyLineRow() != self.key_row_placed) {
            try self.place();
            self.dirty = true;
        }

        if (!self.dirty and
            self.pane_damage and
            surface.width == self.cols and
            surface.height == self.rows and
            try self.renderDamage(surface)) return;

        if (surface.width != self.cols or surface.height != self.rows)
            try surface.resize(self.cols, self.rows);
        // The whole workspace area: a pushing drawer's margins and gap are in it.
        try surface.clear(self.fullArea().region(), self.gapStyle());
        for (self.panes.items) |p| p.has_title_line = false;
        surface.setCursor(null);
        const area = self.paneArea();
        switch (self.target) {
            .pane => if (self.pane(self.target.pane)) |p|
                try pane_draw.drawPane(self, surface, p),
            .session => |s| {
                if (!self.topology_ready) {
                    try centered(surface, area.region(), "connecting…", self.chrome.mutedText());
                    try self.onGround(surface, area.region());
                } else if (self.activeWorkspace()) |w| {
                    if (w.nodes.len == 0) {
                        var tb: [48]u8 = undefined;
                        var qb: [48]u8 = undefined;
                        var buf: [160]u8 = undefined;
                        const hint = std.fmt.bufPrint(
                            &buf,
                            "{s} opens a terminal · {s} quits",
                            .{
                                self.bindKeys(&tb, "open-terminal", "alt+t"),
                                self.bindKeys(&qb, "quit", "alt+Q"),
                            },
                        ) catch "empty workspace";
                        try self.drawEmpty(surface, area.region(), hint, !self.sessionHasPanes());
                    }
                    if (self.zoomed()) |z| {
                        try self.fillFrames(surface, z);
                        try self.drawBorders(surface, &.{}, z);
                        try pane_draw.drawPane(self, surface, z);
                    } else {
                        var l = try geometry.compute(self.a, w.nodes, self.tiledArea(), self.liveGaps());
                        defer l.deinit(self.a);
                        try self.fillFrames(surface, null);
                        try self.drawBorders(surface, l.separators.items, null);
                        for (l.leaves.items) |leaf| {
                            const p = self.pane(leaf.pane) orelse continue;
                            try pane_draw.drawPane(self, surface, p);
                        }
                    }
                    try self.drawOverlays(surface);
                } else if (self.overlays.list.items.len > 0) {
                    try self.drawBorders(surface, &.{}, null);
                    try self.drawOverlays(surface);
                } else {
                    var buf: [128]u8 = undefined;
                    const leader = self.keyboard.map.leaderText(self.a);
                    defer if (leader) |l| self.a.free(l);
                    try self.drawEmpty(
                        surface,
                        area.region(),
                        std.fmt.bufPrint(
                            &buf,
                            "session {s} has no workspaces ({s} w n creates one)",
                            .{ s, leader orelse "ctrl+b" },
                        ) catch "no workspaces",
                        true,
                    );
                }
            },
        }

        try toast_stack.drawToasts(self, surface);
        if (self.popup.visible()) try self.drawLeader(surface);
        if (self.picker) |*picker| {
            surface.setCursor(null);
            try self.dimBehind(surface, area);
            try pickers.draw(self, surface, picker);
        }

        if (self.rename) |*r| {
            surface.setCursor(null);
            try self.dimBehind(surface, area);
            try self.drawRenameBox(surface, r);
        }

        if (self.new_session_box) |*b| {
            surface.setCursor(null);
            try self.dimBehind(surface, area);
            try self.drawNewSessionBox(surface, b);
        }

        if (self.prompt.line != null) {
            surface.setCursor(null);
            try self.dimBehind(surface, area);
            try prompt_box.drawPrompt(self, surface);
        }

        if (self.confirm != null) try self.drawConfirm(surface);
        if (self.session_close) |sc| try self.drawSessionClose(surface, sc);
        if (self.statusRow() != null) try top_line.draw(self, surface);
        if (self.keyLineRow() != null) try self.drawKeyLine(surface);
        self.dirty = false;
    }

    /// Under the floor: the session block and `▲n` on the top line, a
    /// centred notice (one line, or one line per part when that does not
    /// fit) and the detach key on the bottom line.
    fn drawFloor(self: *App, surface: *Surface) !void {
        if (surface.width != self.cols or surface.height != self.rows)
            try surface.resize(self.cols, self.rows);
        try surface.clear(.{ .width = self.cols, .height = self.rows }, self.gapStyle());
        defer self.onGround(surface, .{ .width = self.cols, .height = self.rows }) catch {};
        surface.setCursor(null);
        self.dirty = false;
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const a = arena.allocator();
        const base = self.chrome.statusBar();
        try surface.clear(.{ .width = self.cols, .height = 1 }, base);
        const name = switch (self.target) {
            .session => |s| if (self.session_name) |n| (if (n.len > 0) n else s) else s,
            .pane => |p| p,
        };

        var nbuf: [128]u8 = undefined;
        const shown = trimBlank(
            text_width.fitPrefix(edges.clean(&nbuf, name), top_line.session_name_cells),
        );
        const block = try std.fmt.allocPrint(a, " {s} ", .{shown});
        try surface.text(.{ .width = self.cols, .height = 1 }, block, self.chrome.sessionBlock());
        const count = self.floorAttention();
        if (count > 0) {
            var warn = styles.barStyle(self.chrome, "warn");
            warn.bg = base.bg;
            const mark = try std.fmt.allocPrint(a, "{s}{d}", .{ top_line.attention_mark, count });
            const x = cellsU16(block) + 1;
            if (x < self.cols)
                try surface.text(
                    .{ .x = x, .y = 0, .width = self.cols - x, .height = 1 },
                    mark,
                    warn,
                );
        }

        const parts = floorNotice(a, self.cols, self.rows, self.floor) catch return;
        const area: term.Region = .{ .y = 1, .width = self.cols, .height = self.rows -| 2 };
        const top = area.y + (area.height -| @as(u16, @intCast(parts.len))) / 2;
        for (parts, 0..) |line, i| {
            const y = top + @as(u16, @intCast(i));
            if (y >= area.y + area.height) break;
            try centered(
                surface,
                .{ .y = y, .width = self.cols, .height = 1 },
                line,
                self.chrome.mutedText(),
            );
        }

        if (self.rows >= 3) {
            const y = self.rows - 1;
            try surface.clear(.{ .y = y, .width = self.cols, .height = 1 }, base);
            var key = self.chrome.text(self.chrome.theme.roles.fg);
            key.bg = base.bg;
            var dim = self.chrome.mutedText();
            dim.bg = base.bg;
            if (self.keyboard.map.leaderText(a)) |leader| _ = try App.keyHint(
                surface,
                1,
                self.cols,
                y,
                .{ .keys = try std.fmt.allocPrint(a, "{s} d", .{leader}), .label = "detach" },
                key,
                base,
                dim,
            );
        }
    }

    /// The `▲n` of the floor: attention over every session when the screen
    /// knows them, else over the panes it shows.
    fn floorAttention(self: *const App) usize {
        var total: usize = 0;
        for (self.shared.sessions.items) |s| total += s.total();
        return if (self.shared.sessions.items.len > 0) total else self.attentionCount();
    }

    /// The keys of the one-key root bind that runs `action`, written into
    /// `buf`; `fallback` when there is none.
    fn bindKeys(self: *const App, buf: []u8, action: []const u8, fallback: []const u8) []const u8 {
        for (self.keyboard.map.keymap.binds) |b| {
            if (!std.mem.eql(u8, b.map, keys.root) or
                b.seq.len != 1 or
                b.when.len > 0 or
                b.target != .do or
                !std.mem.eql(u8, b.target.do.name, action)) continue;
            var w = std.Io.Writer.fixed(buf);
            keys.formatChord(&w, b.seq.keys[0]) catch return fallback;
            return w.buffered();
        }
        return fallback;
    }

    /// Whether any workspace of the attached session holds a pane.
    fn sessionHasPanes(self: *const App) bool {
        for (self.workspaces.items) |w| for (w.nodes) |n| if (n.pane != null) return true;
        return false;
    }

    /// The empty state of a session with no panes: the fangs
    /// above the message when the area is tall enough, else the message alone.
    fn drawEmpty(
        self: *App,
        surface: *Surface,
        r: term.Region,
        message: []const u8,
        with_fangs: bool,
    ) !void {
        defer self.onGround(surface, r) catch {};
        try centered(surface, r, message, self.chrome.mutedText());
        if (!with_fangs) return;
        const captions = [_][]const u8{ "venomx " ++ fangs.version, fangs.tagline };
        const mid = r.y + r.height / 2;
        const block = fangs.width(&captions);
        if (mid < r.y + fangs.height + 1 or block > r.width) return;
        try fangs.draw(
            surface,
            r,
            self.chrome,
            r.x + (r.width - block) / 2,
            mid - fangs.height - 1,
            &captions,
        );
    }

    /// The damage-only render. False when it cannot stand in for a full
    /// one: a damaged pane is not drawable row by row, or something is
    /// drawn over it.
    fn renderDamage(self: *App, surface: *Surface) !bool {
        // Modal surfaces sit over dimmed panes; only a full render draws them.
        if (self.modal() != null) return false;

        // Toasts sit over the panes; only a full render draws them.
        if (self.shared.notes.items.len > 0) return false;
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const al = arena.allocator();
        // What the full render draws, bottom to top, with what it covers.
        const Shown = struct { p: *PaneView, covers: Rect };
        var shown: std.ArrayList(Shown) = .empty;
        switch (self.target) {
            .pane => |id| if (self.pane(id)) |p| try shown.append(
                al,
                .{ .p = p, .covers = p.rect },
            ),
            .session => {
                if (!self.topology_ready) return false;
                if (self.activeWorkspace()) |w| {
                    if (self.zoomed()) |z| try shown.append(
                        al,
                        .{ .p = z, .covers = z.rect },
                    ) else for (w.nodes) |n| if (n.kind == .pane) if (self.pane(n.pane.?)) |p| {
                        try shown.append(al, .{ .p = p, .covers = p.rect });
                    };
                } else if (self.overlays.list.items.len == 0) return false;
                for (try self.overlayOrder(al)) |o| if (self.pane(o.pane)) |p| {
                    // An overlay with a moat covers it too: a tile damaged
                    // under the ring must not patch text into it.
                    const moated = !o.full and o.geometry.border != .none and
                        o.outer.width >= 3 and o.outer.height >= 3;
                    const covers = if (o.layer == .drawer)
                        (if (self.pushing(o)) o.outer else unionRect(o.outer, self.drawerMoatRect(o)))
                    else if (moated)
                        surface_frame.moatRect(o.outer, self.fullArea())
                    else
                        o.outer;
                    try shown.append(al, .{ .p = p, .covers = covers });
                };
            },
        }

        // The leader popup is on top of everything, and is not a pane. Panes
        // clear of it can still patch.
        // The leader overlay dims everything behind it, which only a full
        // render draws.
        if (self.popup.visible()) return false;

        // Panes below the lowest popup are drawn dimmed.
        const dim_below = for (shown.items, 0..) |s, i| {
            if (self.overlay(s.p.stream.pane)) |o| if (o.layer == .popup) break i;
        } else 0;

        for (shown.items, 0..) |s, i| if (s.p.damaged) {
            if (!s.p.patchable()) return false;
            // A new title is on the border, which only a full render draws.
            if (s.p.has_title_line and s.p.drawn_title != self.lineKey(s.p)) return false;
            // Every listed pane's process and cwd are in the status line's
            // blocks, which a full render draws. With the status line off
            // there is nowhere to show them.
            if (self.statusRow() != null and self.top_line.status_key != top_line.statusKey(self)) return false;
            for (shown.items[i + 1 ..]) |above| if (overlaps(s.p.rect, above.covers)) return false;
            // The key line is drawn over the bottom row.
            if (self.keyLineRow()) |y| if (overlaps(
                s.p.rect,
                .{ .y = y, .width = self.cols, .height = 1 },
            )) return false;
        };

        for (shown.items, 0..) |s, i| if (s.p.damaged) {
            if (self.focus) |f| if (std.mem.eql(u8, f, s.p.stream.pane)) surface.setCursor(null);
            try pane_draw.drawPaneWith(self, surface, s.p, .changed);
            if (i < dim_below) try self.dimArea(surface, s.p.rect);
        };

        return true;
    }

    /// Floats then popups, bottom to top, each over what is below:
    /// cleared, bordered in a theme role with its title, then its pane.
    fn drawOverlays(self: *App, surface: *Surface) !void {
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const order = try self.overlayOrder(arena.allocator());
        var dimmed = false;
        const float_total = self.floatCount();
        var float_i: usize = 0;
        for (order) |o| {
            // A drawer: a panel docked at its screen edge, nothing behind it
            // dimmed. Over the panes it has the overlay moat on its inner side.
            if (o.layer == .drawer) {
                const p = self.pane(o.pane) orelse continue;
                if (o.outer.width == 0 or o.outer.height == 0) continue;
                if (!self.pushing(o)) try surface.clear(self.drawerMoatRect(o).region(), self.groundStyle());
                try self.drawDrawer(surface, o, p);
                continue;
            }
            if (o.layer == .float) float_i += 1;
            if (o.layer == .float) {
                const p = self.pane(o.pane) orelse continue;
                if (o.outer.width == 0 or o.outer.height == 0) continue;
                try self.drawFloat(surface, o, p, float_i, float_total);
                continue;
            }
            const p = self.pane(o.pane) orelse continue;
            const r = o.outer;
            if (r.width == 0 or r.height == 0) continue;
            // A popup is a floating surface: everything behind it is dimmed.
            if (o.layer == .popup and !dimmed) {
                try self.dimBehind(surface, self.paneArea());
                dimmed = true;
            }
            if (!o.full and o.geometry.border != .none and r.width >= 3 and r.height >= 3) {
                // Focus wins; only `urgent` recolours an unfocused border.
                var look = styles.frameLook(
                    self.chrome,
                    self.look,
                    o.geometry.border,
                    self.isFocus(p),
                );
                if (!self.isFocus(p) and self.level(o.pane) == .urgent)
                    look.edge.fg = self.chrome.color(self.chrome.theme.roles.warn);
                // Its name (`frameTitle`); its note at the right. Never its
                // pane id.
                var nbuf: [256]u8 = undefined;
                const name = edges.clean(&nbuf, self.frameTitle(o, p));
                var rbuf: [160]u8 = undefined;
                try self.drawMoat(surface, r);
                try surface_frame.draw(surface, r, look, name, edges.clean(&rbuf, self.noteOf(p)));
                // A changed title or note needs a full redraw, as a tile's does.
                p.drawn_title = self.lineKey(p);
                p.has_title_line = true;
            } else try surface.clear(r.region(), styles.floatGround(self.chrome, self.look.transparent));
            try pane_draw.drawPane(self, surface, p);
        }

        // A focused tiled pane's cursor stays hidden under an overlay.
        self.hideCursorUnder(surface, order);
    }

    /// A float: nothing behind it dimmed, its frame in the signal when
    /// focused, else `rule` (`urgent` recolours it). Its title is a tile's:
    /// the pane's state mark, its name, then `float <i> of <n>` (`exited
    /// <code>` once it has exited) in muted; at the right a tile's label.
    fn drawFloat(
        self: *App,
        surface: *Surface,
        o: *const Overlay,
        p: *PaneView,
        i: usize,
        n: usize,
    ) !void {
        const r = o.outer;
        if (!o.full and o.geometry.border != .none and r.width >= 3 and r.height >= 3) {
            const c = self.chrome;
            const focused_here = self.isFocus(p);
            var look = styles.frameLook(self.chrome, self.look, o.geometry.border, focused_here);
            if (!focused_here and self.level(o.pane) == .urgent)
                look.edge.fg = c.color(c.theme.roles.warn);
            var muted = c.mutedText();
            muted.bg = look.ground.bg;
            var mark = self.paneMark(p);
            mark.style.bg = look.ground.bg;
            var nbuf: [256]u8 = undefined;
            const name = edges.clean(&nbuf, self.frameTitle(o, p));
            var dbuf: [64]u8 = undefined;
            var tbuf: [160]u8 = undefined;
            try self.drawMoat(surface, r);
            try surface.clear(r.region(), look.ground);
            try surface_frame.border(surface, r, look.border, look.edge);
            // The title is a tile's, fitted as a tile's: the detail goes
            // first, then the name, and the right label last.
            try edges.title(surface, .{
                .lines = &.{},
                .styles = .{
                    .rule = look.edge,
                    .needs = look.edge,
                    .focus = look.edge,
                    .title = look.name,
                    .title_focus = look.name,
                    .detail = muted,
                    .tag = look.right,
                },
                .ascii = !self.support.heavy,
            }, .{
                // The inside of the title row, between the corners.
                .rect = .{ .x = r.x + 1, .y = r.y + 1, .width = r.width - 2, .height = 1 },
                .title = name,
                .detail = self.floatDetail(&dbuf, p, i, n),
                .tag = self.floatTag(&tbuf, p),
                .mark = mark,
                .mark_tag = self.markTagOf(p),
                .tag_style = self.borderTagStyle(p),
            });
            // A changed title or tag needs a full redraw, as a tile's does.
            p.drawn_title = self.lineKey(p);
            p.has_title_line = true;
        } else try surface.clear(r.region(), styles.floatGround(self.chrome, self.look.transparent));
        try pane_draw.drawPane(self, surface, p);
    }

    /// The muted detail of a float's title: `exited <code>` (or `killed
    /// <signal>`) once its process ended, else `float <i> of <n>`.
    fn floatDetail(self: *const App, buf: []u8, p: *const PaneView, i: usize, n: usize) []const u8 {
        if (p.stream.exit != null) return self.detailOf(buf, p);
        return std.fmt.bufPrint(buf, "float {d} of {d}", .{ i, n }) catch "";
    }

    /// The right of a float's top border, as a tile's: resize mode's size,
    /// copy mode's state, an exited float's close key, `needs you`, its
    /// note, else the cwd its program reported. No key hints.
    fn floatTag(self: *const App, buf: []u8, p: *const PaneView) []const u8 {
        if (self.resizing())
            return edges.sizeTag(buf, p.rect.width, p.rect.height, self.isFocus(p));
        const tag = self.borderTag(buf, p);
        if (tag.len > 0) return tag;
        var abuf: [256]u8 = undefined;
        var fba = std.heap.FixedBufferAllocator.init(&abuf);
        const cwd = self.cwdOf(fba.allocator(), p) catch return "";
        return edges.clean(buf, cwd);
    }

    /// Writes `prefix` and the keys that run action `name` (no args): its
    /// shortest root bind, else its shortest `main` bind after the leader.
    /// False when no key runs it.
    pub fn writeActionKeys(
        self: *const App,
        w: *std.Io.Writer,
        name: []const u8,
        prefix: []const u8,
    ) bool {
        const leader = self.keyboard.map.settings.leader;
        const b = self.actionBind(
            keys.root,
            name,
        ) orelse (if (leader != null) self.actionBind(
            keys.main,
            name,
        ) else null) orelse return false;
        w.writeAll(prefix) catch return false;
        if (!std.mem.eql(u8, b.map, keys.root)) {
            keys.formatChord(w, leader.?) catch return false;
            w.writeAll(" ") catch return false;
        }
        w.print("{f}", .{&b.seq}) catch return false;
        return true;
    }

    /// The shortest bind of `map` that runs action `name` with no args.
    fn actionBind(self: *const App, map: []const u8, name: []const u8) ?*const keys.Bind {
        var best: ?*const keys.Bind = null;
        for (self.keyboard.map.keymap.binds) |b| {
            if (!std.mem.eql(u8, b.map, map) or b.when.len > 0 or b.target != .do) continue;
            if (b.target.do.args != null or !std.mem.eql(u8, b.target.do.name, name)) continue;
            if (best == null or b.seq.len < best.?.seq.len) best = b;
        }
        return best;
    }

    /// The active workspace's floats, hidden ones included.
    pub fn floatCount(self: *const App) usize {
        if (self.target != .session) return 0;
        const active = self.active orelse return 0;
        var n: usize = 0;
        for (self.overlays.list.items) |o| n += @intFromBool(
            o.layer == .float and std.mem.eql(u8, o.workspace, active),
        );
        return n;
    }

    fn hideCursorUnder(self: *App, surface: *Surface, order: []const *Overlay) void {
        if (self.focus) |f| if (self.overlay(f) == null) if (surface.cursor) |cur| for (order) |o| {
            if (o.outer.contains(cur.x, cur.y)) {
                surface.setCursor(null);
                break;
            }
        };
    }

    pub fn level(self: *const App, pane_id: []const u8) cs.Level {
        return if (self.shared.pane(pane_id)) |info| info.level else .none;
    }

    /// The state mark of a pane's title line: the exit of a pane whose
    /// process ended (`●` or `✕`), else attention (`info` is `◆`, `warn` and
    /// `urgent` are `▲`), then its OSC 7501 report (busy `◆`, waiting `▲`,
    /// done `●`, error `✕`; by summary priority), then the exit of its last
    /// OSC 133 command (`●` or `✕`). A pane with no report is idle `○`: the
    /// mark always stays.
    pub fn paneMark(self: *const App, p: *const PaneView) edges.Mark {
        const m = self.chrome.statusMark(self.paneStatus(p));
        return .{ .glyph = m.glyph, .style = m.style };
    }

    /// The state mark of a pane this screen has no stream of, from what the
    /// server says of it.
    pub fn markOf(self: *const App, id: []const u8) edges.Mark {
        const ended = if (self.shared.pane(id)) |info| info.ended else .none;
        const m = self.chrome.statusMark(switch (ended) {
            .ok => .ok,
            .failed => .danger,
            .none => self.serverStatus(id),
        });
        return .{ .glyph = m.glyph, .style = m.style };
    }

    fn serverStatus(self: *const App, id: []const u8) term.theme.Status {
        return switch (self.level(id)) {
            .info => .info,
            .warn, .urgent => .warn,
            .none => self.reportedStatus(id),
        };
    }

    /// The first `mark` tag of a workspace's panes (tiled, then floats), for
    /// its top-line entry when no pane there has attention.
    pub fn workspaceMark(self: *const App, w: *const Workspace) ?edges.Mark {
        for (w.nodes) |n| if (n.pane) |id| if (self.shared.pane(id)) |info| if (tagMark(
            self.chrome,
            info.tags.get("mark"),
            info.tags.get("mark_color"),
        )) |m| return m;
        for (self.overlays.list.items) |o| if (std.mem.eql(
            u8,
            o.workspace,
            w.id,
        )) if (self.shared.pane(o.pane)) |info| if (tagMark(
            self.chrome,
            info.tags.get("mark"),
            info.tags.get("mark_color"),
        )) |m| return m;
        return null;
    }

    fn paneStatus(self: *const App, p: *const PaneView) term.theme.Status {
        if (p.stream.exit) |e| switch (e) {
            .code => |c| return if (c == 0) .ok else .danger,
            .signal => return .danger,
        };
        return self.serverStatus(p.stream.pane);
    }

    /// Whether the pane shows `▲`: it has not exited, and its attention is
    /// warn or urgent or its process reports waiting.
    pub fn paneNeedsYou(self: *const App, pane_id: []const u8) bool {
        // An exited pane no longer waits for anyone.
        if (self.pane(pane_id)) |p| if (p.stream.exit != null) return false;
        if (self.shared.pane(pane_id)) |info| if (info.ended != .none) return false;
        return switch (self.level(pane_id)) {
            .warn, .urgent => true,
            .info => false,
            .none => self.reportedStatus(pane_id) == .warn,
        };
    }

    fn reportedStatus(self: *const App, pane_id: []const u8) term.theme.Status {
        const info = self.shared.pane(pane_id) orelse return .idle;
        return switch (info.program) {
            .blocked => .warn,
            .failed => .danger,
            .done => .ok,
            .working => .info,
            .idle, .none => switch (info.command) {
                .ok => .ok,
                .failed => .danger,
                .none => .idle,
            },
        };
    }

    /// The pane's OSC 2 title, else `argv0`, else empty. Borrowed; the caller removes control and
    /// bidi characters when drawing.
    pub fn titleOf(self: *const App, p: *const PaneView) []const u8 {
        if (p.stream.vt) |vt| {
            const t = vt.title() catch "";
            if (t.len > 0) return t;
        }
        if (self.shared.pane(p.stream.pane)) |info| if (info.argv0) |x| return x;
        return "";
    }

    /// The naming order for what runs in a pane: a current
    /// OSC 2 title, else the active command's `cmdline`, else the sampled
    /// `process`, else `argv0`, else any title. Borrowed and untrusted.
    pub fn processOf(self: *const App, p: *const PaneView) []const u8 {
        return pane_name.running(self.nameParts(p));
    }

    /// What `pane_name` names a pane from: this screen's title and the
    /// server's pane fields.
    fn nameParts(self: *const App, p: *const PaneView) pane_name.Parts {
        const title: []const u8 = if (p.stream.vt) |vt| vt.title() catch "" else "";
        const info = self.shared.pane(p.stream.pane) orelse return .{ .title = title };
        var parts = serverParts(info);
        parts.title = title;
        parts.title_current = info.title_current;
        return parts;
    }

    /// What the server knows to name a pane by: its `title` tag, command
    /// line, process and `argv0`.
    fn serverParts(info: *const ac.PaneInfo) pane_name.Parts {
        return .{
            .tag = info.tags.get("title"),
            .cmdline = info.cmdline,
            .process = info.process,
            .argv0 = info.argv0,
        };
    }

    /// Pane `id`'s name from the server's fields alone, never this
    /// screen's OSC 2 title: the same whether the pane is shown here or
    /// not, as a drawer's top-line marker needs. Borrowed and untrusted.
    pub fn serverName(self: *const App, id: []const u8) []const u8 {
        const info = self.shared.pane(id) orelse return "";
        return pane_name.name(serverParts(info));
    }

    /// What names a pane this screen has no stream of, its OSC 2 title
    /// from the server: `borderTitle` for a minimized pane, so it keeps the
    /// name it had. Borrowed and untrusted.
    pub fn awayParts(info: *const ac.PaneInfo) pane_name.Parts {
        var parts = serverParts(info);
        parts.title = info.title orelse "";
        parts.title_current = info.title_current;
        return parts;
    }

    /// The right of a float's top border: its app-set `note` tag, else its
    /// `group` tag, else empty.
    fn noteOf(self: *const App, p: *const PaneView) []const u8 {
        const info = self.shared.pane(p.stream.pane) orelse return "";
        if (info.tags.get("note")) |n| if (n.len > 0) return n;
        return info.tags.get("group") orelse "";
    }

    /// A pane's own glyph after its name (tags `mark` and `mark_color`).
    fn markTagOf(self: *const App, p: *const PaneView) ?edges.Mark {
        const info = self.shared.pane(p.stream.pane) orelse return null;
        return tagMark(self.chrome, info.tags.get("mark"), info.tags.get("mark_color"));
    }

    /// The muted detail after a tile's name: `exited <code>` or `killed
    /// <signal>` once its process ended, else its `group` tag. Written to `buf`
    /// or borrowed from the pane's tags.
    fn detailOf(self: *const App, buf: []u8, p: *const PaneView) []const u8 {
        if (p.stream.exit) |e| return switch (e) {
            .code => |c| std.fmt.bufPrint(buf, "exited {d}", .{c}) catch "exited",
            .signal => |sig| std.fmt.bufPrint(buf, "killed {s}", .{sig}) catch "killed",
        };
        const info = self.shared.pane(p.stream.pane) orelse return "";
        return info.tags.get("group") orelse "";
    }

    pub fn pwdOf(p: *const PaneView) ?[]const u8 {
        const vt = p.stream.vt orelse return null;
        return vt.pwd() catch null;
    }

    /// What a title line was drawn from, so a change redraws it: damage-only
    /// renders patch cells, not borders.
    fn lineKey(self: *const App, p: *const PaneView) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(self.borderTitle(p));
        h.update("\x00");
        var buf: [160]u8 = undefined;
        h.update(self.borderTag(&buf, p));
        h.update("\x00");
        h.update(self.detailOf(&buf, p));
        h.update("\x00");
        h.update(pwdOf(p) orelse "");
        h.update(&.{
            @intFromBool(self.paneNeedsYou(p.stream.pane)),
            @intFromBool(p.stream.exit != null),
            @intFromBool(self.isFocus(p)),
            @backingInt(self.level(p.stream.pane)),
        });
        h.update(self.paneMark(p).glyph);
        if (self.shared.pane(p.stream.pane)) |info| {
            h.update("\x00");
            h.update(info.tags.get("mark") orelse "");
            h.update("\x00");
            h.update(info.tags.get("mark_color") orelse "");
            // A popup's frame can be titled by its mode.
            h.update("\x00");
            h.update(info.tags.get("mode") orelse "");
        }
        return h.final();
    }

    /// The cwd the pane reported by OSC 7, shortened; empty when unset.
    /// Copied into `al`.
    fn cwdOf(self: *const App, al: std.mem.Allocator, p: *const PaneView) ![]const u8 {
        return pane_text.rightPart(al, pwdOf(p), self.home, self.local_host);
    }

    /// A border's title: the pane's name (`pane_name.name`), as the
    /// server's notices name it too.
    pub fn borderTitle(self: *const App, p: *const PaneView) []const u8 {
        return pane_name.name(self.nameParts(p));
    }

    /// The mode a pane's program says it is in: its `mode` tag.
    fn modeTag(self: *const App, p: *const PaneView) ?[]const u8 {
        const info = self.shared.pane(p.stream.pane) orelse return null;
        return info.tags.get("mode");
    }

    /// The title on a float's or popup's frame (`Overlay.frameTitle`): the
    /// preset's title, else a popup's mode, else the pane's own name.
    fn frameTitle(self: *const App, o: *const Overlay, p: *const PaneView) []const u8 {
        return o.frameTitle(self.modeTag(p), self.borderTitle(p));
    }

    /// The name a popup goes by on the key line: the mode its program
    /// is in (its `mode` tag), else the title on its frame. Null when `p`
    /// is not a popup.
    pub fn popupName(self: *const App, p: *const PaneView) ?[]const u8 {
        const o = self.overlay(p.stream.pane) orelse return null;
        if (o.layer != .popup) return null;
        if (self.modeTag(p)) |m| if (m.len > 0) return m;
        return self.frameTitle(o, p);
    }

    fn borderLine(self: *const App, al: std.mem.Allocator, p: *PaneView) !edges.Line {
        p.drawn_title = self.lineKey(p);
        p.has_title_line = true;
        var tag_buf: [160]u8 = undefined;
        var tag = self.borderTag(&tag_buf, p);
        if (tag.len == 0) tag = try self.cwdOf(al, p);
        var detail_buf: [64]u8 = undefined;
        return .{
            .rect = p.shown(),
            .title = self.borderTitle(p),
            .detail = try al.dupe(u8, self.detailOf(&detail_buf, p)),
            .tag = try al.dupe(u8, tag),
            .mark = self.paneMark(p),
            .mark_tag = self.markTagOf(p),
            // Focus wins over attention on the frame.
            .look = if (self.isFocus(p))
                .focus
            else if (self.paneNeedsYou(p.stream.pane))
                .needs
            else
                .rule,
            .tag_style = self.borderTagStyle(p),
        };
    }

    /// A drawer's panel: its header strip with its name and `left drawer`
    /// or `right drawer` (`needs you` in `warn` while its pane needs you),
    /// its edge line, and its pane below. Focus shows as a tile's does.
    fn drawDrawer(self: *App, surface: *Surface, o: *const Overlay, p: *PaneView) !void {
        p.drawn_title = self.lineKey(p);
        p.has_title_line = true;
        const left = o.drawer.?.slot == .left;
        const needs = self.paneNeedsYou(p.stream.pane);
        const own = if (o.geometry.title.len > 0) o.geometry.title else self.serverName(o.pane);
        var nbuf: [256]u8 = undefined;
        const bar = self.chrome.statusBar();
        // The panel ends above the key line, whose row is drawn over it.
        var outer = o.outer;
        if (self.keyLineRow()) |y| if (outer.y < y and outer.y + outer.height > y) {
            outer.height = y - outer.y;
        };
        try drawer_panel.draw(surface, .{
            .outer = outer,
            .left = left,
            .name = edges.clean(&nbuf, own),
            .label = if (needs) "needs you" else if (left) "left drawer" else "right drawer",
            .label_style = if (needs) self.chrome.text(self.chrome.theme.roles.warn) else null,
            .mark = self.paneMark(p),
            .look = if (self.isFocus(p)) .focus else if (needs) .needs else .rule,
            .keep_label = needs,
            .styles = self.borderStyles(),
            .bar = bar,
            .ground = self.groundStyle(),
            .heavy = self.support.heavy and self.look.focus_border == .heavy,
            .ascii = !self.support.heavy,
        });
        try fillInside(surface, p);
        try pane_draw.drawPane(self, surface, p);
    }

    /// The cells an overlay drawer clears on its inner side: the moat of a
    /// popup, but only where the drawer has no screen edge.
    fn drawerMoatRect(self: *const App, o: *const Overlay) Rect {
        const area = self.fullArea();
        const moat = surface_frame.moatRect(o.outer, area);
        const edge = o.outer;
        const left = o.drawer.?.slot == .left;
        const x = if (left) edge.x + edge.width else moat.x;
        const w = if (left) moat.x + moat.width -| x else edge.x -| moat.x;
        return .{ .x = x, .y = edge.y, .width = w, .height = edge.height };
    }

    /// Hairlines in `border`; the focused pane's border and name in the
    /// session's signal, a tile that needs you in `warn`.
    fn borderStyles(self: *const App) edges.Styles {
        const c = self.chrome;
        var name = c.text(c.theme.roles.fg);
        name.bold = true;
        var name_focus = c.focusedBorder();
        name_focus.bold = true;
        return .{
            .rule = c.inactiveBorder(),
            .needs = c.text(c.theme.roles.warn),
            .focus = c.focusedBorder(),
            .title = name,
            .title_focus = name_focus,
            .detail = c.mutedText(),
            .tag = c.mutedText(),
        };
    }

    /// Draws the frames (with their title lines) of the tiled panes, or of
    /// the zoomed one alone; `separators` part them when they have none.
    fn drawBorders(
        self: *App,
        surface: *Surface,
        separators: []const geometry.Separator,
        zoomed_pane: ?*PaneView,
    ) !void {
        if (self.target != .session) return;
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        var lines: std.ArrayList(edges.Line) = .empty;
        if (zoomed_pane) |z| {
            try lines.append(arena.allocator(), try self.borderLine(arena.allocator(), z));
        } else if (self.activeWorkspace()) |w| for (w.nodes) |n| if (n.kind == .pane) if (self.pane(
            n.pane.?,
        )) |p| {
            if (p.rect.width > 0 and p.rect.height > 0)
                try lines.append(arena.allocator(), try self.borderLine(arena.allocator(), p));
        };
        if (lines.items.len == 0) return;
        const thin = self.thinFrames();
        const input: edges.Input = .{
            .lines = lines.items,
            .styles = self.borderStyles(),
            // A theme with light focus borders draws them as a terminal
            // without heavy lines would.
            .heavy = self.support.heavy and self.look.focus_border == .heavy,
            .ascii = !self.support.heavy,
            .thin = thin,
        };
        // The lines stay on `bg_pane`: on the gap ground they would look like
        // gaps between the panes.
        if (self.hairlines()) {
            const area = self.paneArea();
            return hairline.draw(surface, .{
                .base = input,
                .separators = separators,
                .title_row = .{ .x = area.x, .y = area.y, .width = area.width, .height = 1 },
                .focus_edges = self.resizing(),
            });
        }
        try edges.draw(surface, input);
        // A thin frame's line is the outer edge of the tile: its cells and
        // the title in them stay on `bg_pane`, like the inside.
        if (!thin) for (lines.items) |l| try self.ringOnGround(surface, l.rect);
    }

    /// The bottom key line (`key_line.zig`): the open surface's name as
    /// the mode chip, its hints (keys `fg`, labels `muted`), and the
    /// leader at the right; hints that do not fit drop from the right.
    fn drawKeyLine(self: *App, surface: *Surface) !void {
        const y = self.keyLineRow().?;
        const base = self.chrome.statusBar();
        const bar = self.barRect(y);
        const bar_end = bar.x +| bar.width;
        try surface.clear(.{ .y = y, .width = self.cols, .height = 1 }, self.groundStyle());
        try surface.clear(bar.region(), base);
        var arena = std.heap.ArenaAllocator.init(self.a);
        defer arena.deinit();
        const a = arena.allocator();
        const line = try self.keyLine(a);
        var key = self.chrome.text(self.chrome.theme.roles.fg);
        key.bg = base.bg;
        var dim = self.chrome.mutedText();
        dim.bg = base.bg;
        var x: u16 = bar.x +| 1;
        var right_edge: u16 = bar_end;
        if (line.right) |r| {
            const w: u16 = @intCast(@min(key_line.width(r) + 1, bar.width));
            right_edge = bar_end - w;
            _ = try App.keyHint(surface, right_edge, bar_end, y, r, key, base, dim);
        }

        if (line.name) |name| if (try keyChip(a, name)) |n| {
            try surface.text(
                .{ .x = x, .y = y, .width = right_edge -| x, .height = 1 },
                n,
                styles.modeChip(self.chrome),
            );
            x +|= cellsU16(n) + 1;
        };

        const room = (right_edge -| x) -| 2;
        const shown = line.hints[0..key_line.fit(line.hints, room)];
        for (shown, 0..) |h, i| {
            if (i > 0) {
                try surface.text(
                    .{ .x = x, .y = y, .width = right_edge -| x, .height = 1 },
                    key_line.separator,
                    dim,
                );
                x +|= cellsU16(key_line.separator);
            }
            x = try App.keyHint(surface, x, bar_end, y, h, key, base, dim);
        }
    }

    /// One hint at `x`, cut at column `end`; returns where it ends.
    fn keyHint(
        surface: *Surface,
        at: u16,
        end: u16,
        y: u16,
        h: key_line.Hint,
        key: Style,
        label: Style,
        dim: Style,
    ) !u16 {
        var x = at;
        const pieces = [_]struct {
            []const u8,
            Style,
        }{ .{ h.keys, key }, .{ " ", label }, .{ h.label, label }, .{
            if (h.normal) " (normal)" else "",
            dim,
        } };
        for (pieces) |p| {
            if (p[0].len == 0 or x >= end) continue;
            try surface.text(.{ .x = x, .y = y, .width = end - x, .height = 1 }, p[0], p[1]);
            x +|= cellsU16(p[0]);
        }
        return x;
    }

    /// Dims what is already in `r`, behind a modal surface: text in `faint`
    /// and grounds in `bg`; with a transparent ground only the text dims.
    pub fn dimArea(self: *const App, surface: *Surface, r: Rect) !void {
        const faint = self.chrome.faintText();
        const bg: ?term.Color = if (self.look.transparent) null else styles.outerGround(self.chrome);
        const right = @min(@as(u32, r.x) + r.width, surface.width);
        const bottom = @min(@as(u32, r.y) + r.height, surface.height);
        for (@min(r.y, surface.height)..bottom) |y| for (@min(r.x, surface.width)..right) |x| {
            var cell = surface.get(@intCast(x), @intCast(y)).?;
            cell.style.fg = faint.fg;
            cell.style.dim = faint.dim;
            cell.style.reverse = false;
            if (bg) |b| cell.style.bg = b;
            try surface.put(@intCast(x), @intCast(y), cell);
        };
    }

    /// `dimArea` for a modal surface over `area`, which also dims the
    /// session drawers that are shown: a pushing drawer sits outside the
    /// pane area, and an overlay drawer is drawn before the surface.
    pub fn dimBehind(self: *const App, surface: *Surface, area: Rect) !void {
        try self.dimArea(surface, area);
        if (self.target != .session) return;
        for ([_]float_geometry.Slot{ .left, .right }) |slot| {
            const o = self.shownDrawer(slot) orelse continue;
            var r = self.drawerRect(o);
            r.y = area.y;
            r.height = area.height;
            try self.dimArea(surface, r);
        }
    }

    /// Clears the moat of an overlay at `outer`: one row above and below,
    /// two columns each side, in `bg`, clipped to the workspace area. Draw
    /// it before the overlay itself.
    pub fn drawMoat(self: *const App, surface: *Surface, outer: Rect) !void {
        try self.drawMoatIn(surface, outer, self.fullArea());
    }

    /// `drawMoat` clipped to `area`.
    pub fn drawMoatIn(self: *const App, surface: *Surface, outer: Rect, area: Rect) !void {
        try surface_frame.moat(surface, outer, area, self.groundStyle());
    }

    /// The frame of a modal surface (which-key, a picker, the prompt, a
    /// confirm, rename): it has the focus while it is open.
    pub fn drawFrame(
        self: *App,
        surface: *Surface,
        outer: Rect,
        name: []const u8,
        right: []const u8,
    ) !void {
        const look = styles.frameLook(self.chrome, self.look, .rounded, true);
        try self.drawMoat(surface, outer);
        try surface_frame.draw(surface, outer, look, name, right);
    }

    pub fn sessionId(self: *const App) []const u8 {
        return switch (self.target) {
            .session => |s| s,
            .pane => |p| if (self.shared.pane(p)) |info| info.session else "",
        };
    }

    pub fn attentionCount(self: *const App) usize {
        var count: usize = 0;
        for (self.shared.panes.items) |info| {
            if (info.level == .none) continue;
            // A minimized pane counts with its workspace's session.
            const here = if (info.stash) |x| self.workspace(x.workspace) != null else false;
            if (here or self.shows(info.id)) count += 1;
        }
        return count;
    }

    /// Whether this screen shows the pane (any workspace of its session, or
    /// its one pane).
    pub fn shows(self: *const App, id: []const u8) bool {
        return switch (self.target) {
            .pane => |p| std.mem.eql(u8, p, id),
            .session => for (self.workspaces.items) |w| {
                if (contains(w.nodes, id)) break true;
            } else self.overlay(id) != null,
        };
    }
};

/// Whether a grapheme draws nothing a reader could see: zero cells wide, or a
/// single Unicode space separator (Zs, other than U+00A0, which `edges.clean`
/// drops). Cell widths come from `term.widgets.text`.
fn isBlank(g: []const u8) bool {
    if (text_width.graphemeWidth(g) == 0) return true;
    const cp = std.unicode.utf8Decode(g) catch return false;
    return cp == ' ' or
        cp == 0x1680 or
        (cp >= 0x2000 and cp <= 0x200a) or
        cp == 0x202f or
        cp == 0x205f or
        cp == 0x3000;
}

/// `s` without its blank graphemes at either end.
pub fn trimBlank(s: []const u8) []const u8 {
    var start: usize = 0;
    while (start < s.len) {
        const next = text_width.nextGrapheme(s, start);
        if (!isBlank(s[start..next])) break;
        start = next;
    }
    var end = s.len;
    while (end > start) {
        const prev = text_width.prevGrapheme(s, start, end);
        if (!isBlank(s[prev..end])) break;
        end = prev;
    }
    return s[start..end];
}

/// The key line's chip for a surface's name, in capitals: ` SESSIONS `,
/// ` APPS `. The name may be a popup's title, its `mode` tag or its app,
/// all set by the pane's program: control characters and invalid UTF-8 are
/// dropped and outer blanks trimmed. Null when nothing visible is left.
pub fn keyChip(a: std.mem.Allocator, name: []const u8) !?[]const u8 {
    const cleaned = trimBlank(edges.clean(try a.alloc(u8, name.len), name));
    if (cleaned.len == 0) return null;
    return try std.fmt.allocPrint(a, " {s} ", .{try std.ascii.allocUpperString(a, cleaned)});
}

test "a key line chip is the name in capitals, cleaned of what a pane may send" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try t.expectEqualStrings(" SESSIONS ", (try keyChip(ar, "sessions")).?);
    // NULs, a CR and a cut UTF-8 sequence from a program's title.
    try t.expectEqualStrings(" VIM ", (try keyChip(ar, " \x00\x00vim\r\xd0 ")).?);
    try t.expect(try keyChip(ar, " \x00\x00\x00\xd0 ") == null);
    try t.expect(try keyChip(ar, "") == null);
}

/// A label at the top right of a pane, by display width, inside the pane.
pub fn cornerLabel(surface: *Surface, r: Rect, label: []const u8, style: Style) !void {
    const w: u16 = @intCast(@min(cs.width(label), r.width));
    try surface.text(.{ .x = r.x + r.width - w, .y = r.y, .width = w, .height = 1 }, label, style);
}

pub fn cellsU16(s: []const u8) u16 {
    return @intCast(@min(cs.width(s), std.math.maxInt(u16)));
}

/// The floor notice for a `cols`×`rows` terminal: one line when it fits
/// in `cols`, else its three parts. Allocates in `a` (an arena).
pub fn floorNotice(a: std.mem.Allocator, cols: u16, rows: u16, floor: Floor) ![]const []const u8 {
    const size = try std.fmt.allocPrint(a, "{d}×{d} is too small", .{ cols, rows });
    const needs = try std.fmt.allocPrint(a, "venomx needs {d}×{d}", .{ floor.cols, floor.rows });
    const running = "panes keep running";
    const one = try std.fmt.allocPrint(a, "{s} · {s} · {s}", .{ size, needs, running });
    if (cs.width(one) <= cols) return try a.dupe([]const u8, &.{one});
    return try a.dupe([]const u8, &.{ size, needs, running });
}

test "the floor notice is one line when it fits, else three" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const narrow = try floorNotice(arena.allocator(), 52, 14, floor_size);
    try std.testing.expectEqual(@as(usize, 3), narrow.len);
    try std.testing.expectEqualStrings("52×14 is too small", narrow[0]);
    const wide = try floorNotice(arena.allocator(), 60, 10, floor_size);
    try std.testing.expectEqual(@as(usize, 1), wide.len);
    try std.testing.expectEqualStrings(
        "60×10 is too small · venomx needs 60×16 · panes keep running",
        wide[0],
    );
}

pub fn centered(surface: *Surface, r: term.Region, text: []const u8, style: Style) !void {
    if (r.width == 0 or r.height == 0) return;
    const len: u16 = @intCast(@min(std.unicode.utf8CountCodepoints(text) catch text.len, r.width));
    try surface.text(
        .{
            .x = r.x + (r.width - len) / 2,
            .y = r.y + r.height / 2,
            .width = r.width - (r.width - len) / 2,
            .height = 1,
        },
        text,
        style,
    );
}

fn replaceTicket(a: std.mem.Allocator, v: Value, ticket: []const u8) !Value {
    switch (v) {
        .string => |s| if (keys.placeholder(s)) |i| if (keys.isTicket(i)) return .{
            .string = ticket,
        },
        .array => |arr| {
            var out: std.json.Array = .init(a);
            for (arr.items) |x| try out.append(try replaceTicket(a, x, ticket));
            return .{ .array = out };
        },
        .object => |o| {
            var out: std.json.ObjectMap = .empty;
            var it = o.iterator();
            while (it.next()) |e| try out.put(
                a,
                e.key_ptr.*,
                try replaceTicket(a, e.value_ptr.*, ticket),
            );
            return .{ .object = out };
        },
        else => {},
    }
    return v;
}

pub const WantFocus = struct {
    pane: []u8,
    workspace: []u8,

    fn init(a: std.mem.Allocator, pane_id: []const u8, workspace_id: []const u8) !WantFocus {
        const pane_owned = try a.dupe(u8, pane_id);
        errdefer a.free(pane_owned);
        return .{ .pane = pane_owned, .workspace = try a.dupe(u8, workspace_id) };
    }

    fn deinit(self: WantFocus, a: std.mem.Allocator) void {
        a.free(self.pane);
        a.free(self.workspace);
    }
};

fn contains(nodes: []const layout.Node, id: []const u8) bool {
    for (nodes) |n| if (n.kind == .pane and std.mem.eql(u8, n.pane.?, id)) return true;
    return false;
}

/// The last tiled pane in the focus cycle (the tree's leaf order): the
/// far right, bottom one.
fn lastTile(nodes: []const layout.Node) ?[]const u8 {
    var i = nodes.len;
    while (i > 0) {
        i -= 1;
        if (nodes[i].kind == .pane) return nodes[i].pane.?;
    }
    return null;
}

/// Where focus goes when `next` drops `focus`, a leaf of `old`: the nearest
/// leaf before it in the focus cycle that `next` keeps, else (it was first)
/// the nearest after it. Null when `focus` is not dropped from `old`, or
/// nothing survives.
fn cycleHeir(old: []const layout.Node, next: []const layout.Node, focus: []const u8) ?[]const u8 {
    if (!contains(old, focus) or contains(next, focus)) return null;
    const at = for (old, 0..) |n, i| {
        if (n.kind == .pane and std.mem.eql(u8, n.pane.?, focus)) break i;
    } else unreachable;
    var i = at;
    while (i > 0) {
        i -= 1;
        if (old[i].kind == .pane and contains(next, old[i].pane.?)) return old[i].pane.?;
    }
    for (old[at + 1 ..]) |n| if (n.kind == .pane and contains(next, n.pane.?)) return n.pane.?;
    return null;
}

fn lowest(nodes: []const layout.Node) ?[]const u8 {
    var best: ?[]const u8 = null;
    for (nodes) |n| if (n.kind == .pane and (best == null or idLess(n.pane.?, best.?))) {
        best = n.pane.?;
    };
    return best;
}

/// IDs are ordered by their numeric counters (`p10` after `p9`).
/// Workspaces by number, then by ID.
fn numberLess(x: *const Workspace, y: *const Workspace) bool {
    if (x.number != y.number) return x.number < y.number;
    return idLess(x.id, y.id);
}

fn sortList(list: []Workspace) void {
    std.mem.sort(Workspace, list, {}, struct {
        fn lt(_: void, x: Workspace, y: Workspace) bool {
            return numberLess(&x, &y);
        }
    }.lt);
}

pub fn idLess(x: []const u8, y: []const u8) bool {
    const nx = std.fmt.parseInt(
        u64,
        if (x.len > 1) x[1..] else "",
        10,
    ) catch return std.mem.lessThan(u8, x, y);
    const ny = std.fmt.parseInt(
        u64,
        if (y.len > 1) y[1..] else "",
        10,
    ) catch return std.mem.lessThan(u8, x, y);
    return nx < ny;
}

/// The params of a `workspace.create` or `pane.open` for a shell pane a
/// human asked for (`App.openShell`, `venomx new`): where the pane opens,
/// what it runs and in which directory. Like tmux, it is removed when its
/// program exits, and relaunched on restore. Null fields stay off the wire.
pub const ShellPane = struct {
    session: ?[]const u8 = null,
    workspace: ?[]const u8 = null,
    pane: ?[]const u8 = null,
    axis: ?[]const u8 = null,
    program: ?[]const u8 = null,
    argv: []const []const u8 = &.{},
    cwd: ?[]const u8 = null,
    cwd_from: ?[]const u8 = null,
    cols: ?u16 = null,
    rows: ?u16 = null,
    on_exit: []const u8 = "remove",
    restore: ?[]const u8 = "relaunch",
};

fn index(v: Value) !usize {
    if (v != .integer or v.integer < 0) return error.BadEvent;
    return @intCast(v.integer);
}

fn overlaps(x: Rect, y: Rect) bool {
    return x.width > 0 and x.height > 0 and y.width > 0 and y.height > 0 and
        @as(u32, x.x) < @as(u32, y.x) + y.width and @as(u32, y.x) < @as(u32, x.x) + x.width and
        @as(u32, x.y) < @as(u32, y.y) + y.height and @as(u32, y.y) < @as(u32, x.y) + x.height;
}

/// The smallest rectangle holding both `a` and `b`.
fn unionRect(a: Rect, b: Rect) Rect {
    if (b.width == 0 or b.height == 0) return a;
    const x0 = @min(a.x, b.x);
    const y0 = @min(a.y, b.y);
    const x1 = @max(@as(u32, a.x) + a.width, @as(u32, b.x) + b.width);
    const y1 = @max(@as(u32, a.y) + a.height, @as(u32, b.y) + b.height);
    return .{ .x = x0, .y = y0, .width = @intCast(x1 - x0), .height = @intCast(y1 - y0) };
}

fn hostCell(g: Vt.MouseGeometry) ?Vt.CellSize {
    return .{
        .width = g.cell_width orelse return null,
        .height = g.cell_height orelse return null,
    };
}
