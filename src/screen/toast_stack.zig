//! The toasts as this screen stacks them over the top right of the pane
//! area: drawing the live notifications (`toast.zig` draws one), what a
//! click or a `notify-*` key does to one, and the wait while a modal
//! surface hides them. `App` keeps one `toasts: Toasts`.

const std = @import("std");
const term = @import("venom-term");
const app_mod = @import("app.zig");
const edges = @import("pane_border.zig");
const ac = @import("shared_state.zig");
const styles = @import("style.zig");
const toast = @import("toast.zig");
const surface_frame = @import("surface_frame.zig");
const keys = @import("../core/root.zig").keys;
const pane_name = @import("../core/root.zig").pane_name;
const notify_history = @import("../ui/root.zig").notify_history;
const Surface = term.Surface;
const Rect = @import("../core/root.zig").geometry.Rect;
const App = app_mod.App;
const json = @import("proto").json;
const trimBlank = app_mod.trimBlank;

/// Toasts shown at once, stacked down from the top right; the rest fold
/// into one row under them.
const max_toasts = toast.max_shown;

/// What a key or click does to a toast.
const ToastAct = union(enum) { open, dismiss, act: usize };

/// A toast as last drawn: where, and its id, for a click on it.
const ToastHit = struct {
    x: u16,
    y: u16,
    layout: toast.Layout,
    id_buf: [64]u8 = undefined,
    id_len: usize = 0,

    /// The toast's id, cut to `id_buf`.
    fn id(self: *const ToastHit) []const u8 {
        return self.id_buf[0..self.id_len];
    }
};

/// The toasts as the last full render drew them, of which only the
/// geometry is read (for a click), and the wait added to their expiry
/// while a modal surface hides them.
pub const Toasts = struct {
    hits: [max_toasts]ToastHit = undefined,
    hit_n: usize = 0,
    /// The fold row (`+n more`) the last full render drew; a click on it
    /// opens the centre.
    fold: ?Rect = null,
    /// While a modal surface hides the toasts: the time their wait was last
    /// added to their expiry (`tick`).
    hold: ?i64 = null,

    /// A full render starts: nothing drawn yet.
    fn clear(self: *Toasts) void {
        self.hit_n = 0;
        self.fold = null;
    }

    /// A toast drawn at `x`, `y`.
    fn add(self: *Toasts, x: u16, y: u16, l: toast.Layout, id: []const u8) void {
        var hit: ToastHit = .{ .x = x, .y = y, .layout = l };
        hit.id_len = @min(id.len, hit.id_buf.len);
        @memcpy(hit.id_buf[0..hit.id_len], id[0..hit.id_len]);
        self.hits[self.hit_n] = hit;
        self.hit_n += 1;
    }

    fn drawn(self: *const Toasts) []const ToastHit {
        return self.hits[0..self.hit_n];
    }

    /// Whether the cell at `x`, `y` is on the fold row.
    fn onFold(self: *const Toasts, x: u16, y: u16) bool {
        const r = self.fold orelse return false;
        return r.contains(x, y);
    }

    /// Toasts hidden by a modal surface wait: their time does not run until
    /// it closes. True when they show again, so the screen redraws.
    pub fn wait(self: *Toasts, shared: *ac.State, held: bool, now: i64) bool {
        if (held) {
            if (self.hold) |since| shared.holdToasts(now - since);
            self.hold = now;
            return false;
        }
        const since = self.hold orelse return false;
        shared.holdToasts(now - since);
        self.hold = null;
        return true;
    }
};

/// Whether a modal surface is up: a picker, rename, the prompt, a
/// confirm, which-key or a popup (the centre among them). Toasts never
/// draw over one; they wait until it closes.
pub fn toastsHeld(self: *const App) bool {
    if (self.modal() != null or self.popup.visible()) return true;
    for (self.overlays.list.items) |*o| if (o.layer == .popup and
        self.overlayVisible(o)) return true;
    return false;
}

/// The live notifications as toasts at the top right of the pane area,
/// newest on top (`toast.zig`): at most two, the rest folded into one
/// `+n more` row. Nothing behind them is dimmed, and none shows while a
/// modal surface is up.
pub fn drawToasts(self: *App, surface: *Surface) !void {
    self.toasts.clear();
    if (toastsHeld(self)) return;
    var buf: [ac.max_notes]*const ac.Note = undefined;
    const live = self.shared.toasts(self.now(), &buf);
    if (live.len == 0) return;
    const area = self.paneArea();
    if (area.height < 4) return;
    var y = area.y;
    var key_buf: [48]u8 = undefined;
    const key = centreKeys(self, &key_buf);
    const ground = styles.floatGround(self.chrome, self.look.transparent);
    var muted = self.chrome.mutedText();
    muted.bg = ground.bg;
    var rule = self.chrome.inactiveBorder();
    rule.bg = ground.bg;
    var text = self.chrome.text(self.chrome.theme.roles.fg);
    text.bg = ground.bg;
    var dim = self.chrome.text(self.chrome.theme.roles.fg_dim);
    dim.bg = ground.bg;
    var shown: usize = 0;
    for (live[0..@min(live.len, max_toasts)]) |n| {
        var labels: [toast.max_buttons][]const u8 = undefined;
        for (n.actions[0..@min(
            n.actions.len,
            toast.max_buttons,
        )], 0..) |x, i| labels[i] = x.label;
        var where_buf: [128]u8 = undefined;
        var head_buf: [256]u8 = undefined;
        var age_buf: [16]u8 = undefined;
        const content: toast.Content = .{
            .app = if (n.app.len > 0) n.app else "venomx",
            .where = if (n.pane) |id| toastWhere(self, &where_buf, id) else "",
            .summary = n.summary(),
            .body = n.body(),
            .labels = labels[0..@min(n.actions.len, toast.max_buttons)],
            .age = toast.age(&age_buf, self.now() - n.posted),
            .key = key,
        };
        const l = toast.layout(content, area.width, &head_buf) orelse return;
        if (y + l.height > area.y + area.height) break;
        const x = area.x + area.width - l.width - 1;
        const lv = noteLevel(n);
        var glyph_style = styles.roleStyle(self.chrome, lv.style());
        glyph_style.bg = ground.bg;
        var edge = rule;
        // A toast about a pane that needs you has its border in warn, a
        // critical one in danger.
        if (n.critical) {
            edge = glyph_style;
        } else if (n.pane) |id| if (self.paneNeedsYou(id)) {
            edge = styles.roleStyle(self.chrome, "warn");
            edge.bg = ground.bg;
        };
        try self.drawMoatIn(
            surface,
            .{ .x = x, .y = y, .width = l.width, .height = l.height },
            area,
        );
        try toast.draw(
            surface,
            &l,
            x,
            y,
            .{
                .border = self.look.box(.rounded),
                .edge = edge,
                .ground = ground,
                .glyph = lv.glyph(),
                .glyph_style = glyph_style,
                .text = text,
                .dim = dim,
                .muted = muted,
                .button = text,
            },
        );
        self.toasts.add(x, y, l, n.id);
        // The toast's moat leaves one empty row before the next.
        y += l.height + surface_frame.moat_rows;
        shown += 1;
    }

    if (shown == 0 or shown == live.len) return;
    // The rest: one row with the worst glyph and how many have it.
    const w: u16 = self.toasts.hits[0].layout.width;
    if (y + toast.fold_height > area.y + area.height) return;
    var worst: notify_history.Level = .none;
    for (live[shown..]) |n| worst = worst.worse(noteLevel(n));
    var worst_n: usize = 0;
    for (live[shown..]) |n| worst_n += @intFromBool(noteLevel(n) == worst);
    var glyph_style = styles.roleStyle(self.chrome, worst.style());
    glyph_style.bg = ground.bg;
    const x = area.x + area.width - w - 1;
    try self.drawMoatIn(
        surface,
        .{ .x = x, .y = y, .width = w, .height = toast.fold_height },
        area,
    );
    try toast.drawFold(
        surface,
        x,
        y,
        w,
        .{ .more = live.len - shown, .glyph = worst.glyph(), .glyph_n = worst_n, .key = key },
        .{
            .border = self.look.box(.rounded),
            .edge = rule,
            .ground = ground,
            .glyph = "",
            .glyph_style = glyph_style,
            .text = text,
            .dim = dim,
            .muted = muted,
            .button = text,
        },
    );

    self.toasts.fold = .{ .x = x, .y = y, .width = w, .height = toast.fold_height };
}

fn noteLevel(n: *const ac.Note) notify_history.Level {
    return notify_history.Level.of(n.critical, @tagName(n.style));
}

/// The one-key root bind that opens the notification centre: the popup
/// with the `venomx.notify` preset.
fn centreBind(self: *const App) ?*const keys.Bind {
    for (self.keyboard.map.keymap.binds) |b| {
        if (!std.mem.eql(u8, b.map, keys.root) or
            b.seq.len != 1 or
            b.when.len > 0 or
            b.target != .do) continue;
        if (!std.mem.eql(u8, b.target.do.name, "pane.popup")) continue;
        const args = b.target.do.args orelse continue;
        if (std.mem.eql(u8, json.str(args, "preset") orelse "", "venomx.notify")) return b;
    }
    return null;
}

/// The keys of `centreBind` in `buf`; empty when there is none.
fn centreKeys(self: *const App, buf: []u8) []const u8 {
    const b = centreBind(self) orelse return "";
    var w = std.Io.Writer.fixed(buf);
    keys.formatChord(&w, b.seq.keys[0]) catch return "";
    return w.buffered();
}

/// Opens the notification centre as its key would.
pub fn openCentre(self: *App) !void {
    const b = centreBind(self) orelse return self.say(
        "no key opens the notification centre",
        .{},
    );
    try self.runTarget(b.target);
}

/// The title a toast names its pane by: the border title when this
/// screen shows the pane, else its `title` tag or what runs in it, else
/// its ID. Control characters removed.
fn toastWhere(self: *const App, buf: []u8, id: []const u8) []const u8 {
    const raw = if (self.pane(id)) |p| self.borderTitle(p) else if (self.shared.pane(id)) |info|
        pane_name.name(
            .{
                .tag = info.tags.get("title"),
                .title_current = info.title_current,
                .cmdline = info.cmdline,
                .process = info.process,
                .argv0 = info.argv0,
            },
        )
    else
        "";
    const name = trimBlank(edges.clean(buf, raw));
    return if (name.len > 0) name else id;
}

/// A click on a toast: a button invokes its action, anywhere else
/// opens it. True when the event was on a toast and is taken.
pub fn toastClick(self: *App, m: term.Input.Mouse) !bool {
    if (m.x < 0 or m.y < 0) return false;
    const mx: u16 = @intCast(m.x);
    const my: u16 = @intCast(m.y);
    if (self.toasts.onFold(mx, my)) {
        if (m.action == .press and m.button == .left) try openCentre(self);
        return true;
    }

    for (self.toasts.drawn()) |*h| {
        if (mx < h.x or my < h.y) continue;
        const what = toast.hit(&h.layout, mx - h.x, my - h.y) orelse continue;
        if (m.action != .press or m.button != .left) return true;
        var id_buf: [64]u8 = undefined;
        const id = id_buf[0..h.id().len];
        @memcpy(id, h.id());
        try actOnToast(self, id, switch (what) {
            .open => .open,
            .act => |i| .{ .act = i },
        });
        return true;
    }
    return false;
}

/// Acts on the toast `id`: open it (focus its pane; one about no pane
/// is dismissed), dismiss it, or invoke its action `act`.
fn actOnToast(self: *App, id: []const u8, what: ToastAct) !void {
    const n = for (self.shared.notes.items) |*x| {
        if (std.mem.eql(u8, x.id, id)) break x;
    } else return;
    self.dirty = true;
    switch (what) {
        .open => if (n.pane == null)
            try self.request("notify.dismiss", .{ .id = id })
        else
            try self.request("notify.invoke", .{ .id = id, .action = "open" }),
        .dismiss => try self.request("notify.dismiss", .{ .id = id }),
        .act => |i| {
            if (i >= n.actions.len) return self.say("the toast has no action {d}", .{i + 1});
            try self.request("notify.invoke", .{ .id = id, .action = n.actions[i].id });
        },
    }
}

/// `notify-open`, `notify-dismiss`, `notify-act-<n>` on the newest toast.
pub fn newestToast(self: *App, what: ToastAct) !void {
    const n = self.shared.newest(self.now()) orelse return self.say("no toast", .{});
    var id_buf: [64]u8 = undefined;
    const len = @min(n.id.len, id_buf.len);
    @memcpy(id_buf[0..len], n.id[0..len]);
    try actOnToast(self, id_buf[0..len], what);
}
