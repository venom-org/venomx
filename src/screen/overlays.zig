//! The overlays this screen knows: the session's floats, its popups and
//! drawers, as pane entities and `pane.created` / `pane.placed` give them,
//! and the global popups it showed before a reconnect or a session switch,
//! and showing or hiding a global popup (`screen.popup`). `App` keeps one
//! `overlays: Overlays`; what is visible and drawn stays in `App`.

const std = @import("std");
const app_mod = @import("app.zig");
const ac = @import("shared_state.zig");
const float_place = @import("float_place.zig");
const float_geometry = @import("../core/root.zig").float_geometry;
const Value = std.json.Value;
const json = @import("proto").json;
const Rect = @import("../core/root.zig").geometry.Rect;
const App = app_mod.App;

/// A floating pane of this session, or a popup opened for this
/// screen. The daemon publishes the geometry spec; this screen resolves it
/// against its own workspace area.
pub const Overlay = struct {
    pane: []u8,
    workspace: []u8,
    layer: float_geometry.Layer,
    geometry: float_geometry.Geometry,
    z: u64,
    /// Where this screen drew it last (with border).
    outer: Rect = .{},
    full: bool = false,
    /// The outer rectangle a drag or resize key gave it here, drawn
    /// until the daemon's `pane.placed` for every sent `pane.place` lands.
    pinned: ?Rect = null,
    /// Sent `pane.place` calls not yet seen as `pane.placed`, and the last
    /// one's request ID (its error reply drops the pin).
    placing: u32 = 0,
    place_id: i64 = -1,
    /// Popups: the focus to return to when it closes.
    back: ?[]u8 = null,
    /// A popup anchored to a pane (owned): shown while this screen shows
    /// that pane.
    anchor: ?[]u8 = null,
    /// A global popup (owned by no workspace or session): every screen has
    /// it and shows it only while `shown` (`popup.toggle`, per screen).
    global: bool = false,
    shown: bool = false,
    /// A shown drawer: the order it was opened in here (0 until counted),
    /// and whether it is drawn over the panes though the screen is wide
    /// enough to push (`App.decideDrawers`).
    seq: u64 = 0,
    overlaid: bool = false,
    /// The float preset it was opened with (owned), if any.
    preset: ?[]u8 = null,
    /// A session drawer (layer `drawer`, also `global`): its session
    /// (owned) and side. Shown only on that session.
    drawer: ?struct {
        session: []u8,
        slot: float_geometry.Slot,
        min_width: ?u16 = null,
        max_width: ?u16 = null,
    } = null,

    pub fn deinit(self: *Overlay, a: std.mem.Allocator) void {
        a.free(self.pane);
        a.free(self.workspace);
        if (self.drawer) |d| a.free(d.session);
        a.free(self.geometry.title);
        if (self.back) |b| a.free(b);
        if (self.anchor) |x| a.free(x);
        if (self.preset) |x| a.free(x);
    }

    /// The title on its frame: its preset's title, else for a popup the
    /// mode its program is in (`mode`, its `mode` tag), else `name`, the
    /// pane's own.
    pub fn frameTitle(self: *const Overlay, mode: ?[]const u8, name: []const u8) []const u8 {
        if (self.geometry.title.len > 0) return self.geometry.title;
        if (self.layer == .popup) if (mode) |m| if (m.len > 0) return m;
        return name;
    }
};

/// The overlays of this screen and the global ones to show again.
pub const Overlays = struct {
    /// Floats of this session and this screen's popups.
    list: std.ArrayList(Overlay) = .empty,
    /// Global popups and drawers to show once they appear: the ones this screen
    /// showed before a snapshot (a reconnect) or a session switch. Owned.
    seeds: std.ArrayList([]u8) = .empty,
    /// The one of them that had the focus.
    seed_focus: ?[]u8 = null,
    /// `toggle-floats`: this screen hides the float layer.
    floats_hidden: bool = false,

    pub fn deinit(self: *Overlays, a: std.mem.Allocator) void {
        for (self.list.items) |*o| o.deinit(a);
        self.list.deinit(a);
        for (self.seeds.items) |x| a.free(x);
        self.seeds.deinit(a);
        if (self.seed_focus) |x| a.free(x);
    }
};

/// A pane entity or `pane.created` / `pane.placed` data. True when this
/// screen's overlays changed. `opening`: a new popup takes focus.
pub fn noteOverlay(self: *App, v: Value, opening: bool) !bool {
    const id = json.str(v, "pane") orelse return error.BadEvent;
    const layer = std.meta.stringToEnum(
        float_geometry.Layer,
        json.str(v, "layer") orelse "tile",
    ) orelse return error.BadEvent;

    const stashed = if (json.get(v, "stashed")) |x| x == .bool and x.bool else false;
    if (layer == .tile or stashed) return dropOverlay(self, id);
    if (self.target != .session) return false;
    // Empty for a drawer or global popup: they are in no workspace.
    const workspace_id = json.str(v, "workspace") orelse "";
    const parsed = float_geometry.Geometry.fromWire(
        json.get(v, "float") orelse return error.BadEvent,
    ) orelse return error.BadEvent;

    if (self.overlay(id)) |o| {
        const title = try self.a.dupe(u8, parsed.geometry.title);
        errdefer self.a.free(title);
        const win = try self.a.dupe(u8, workspace_id);
        self.a.free(o.geometry.title);
        self.a.free(o.workspace);
        o.workspace = win;
        o.geometry = parsed.geometry;
        o.geometry.title = title;
        o.z = parsed.z;
        o.layer = layer;
        // The daemon's geometry replaces this screen's pin once
        // every `pane.place` it sent has landed and no drag holds it.
        if (o.placing > 0) o.placing -= 1;
        if (o.placing == 0 and !float_place.dragging(self, id)) o.pinned = null;
        return true;
    }

    // A global popup belongs to every screen, whatever its session;
    // it shows here when opened for this screen or shown before.
    const global = (layer == .popup and std.mem.eql(
        u8,
        json.str(v, "scope") orelse "",
        "global",
    )) or
        layer == .drawer;

    const drawer_v = if (layer == .drawer)
        json.get(v, "drawer") orelse return error.BadEvent
    else
        null;

    const drawer_slot: float_geometry.Slot = if (drawer_v) |d|
        std.meta.stringToEnum(
            float_geometry.Slot,
            json.str(d, "slot") orelse "",
        ) orelse return error.BadEvent
    else
        .left;

    const drawer_session = if (drawer_v) |d|
        json.str(d, "session") orelse return error.BadEvent
    else
        "";

    const anchor = if (layer == .popup) json.str(v, "anchor") else null;
    // An anchored popup is seen where its pane is, and takes focus
    // only from its pane.
    const for_me = if (anchor) |x|
        self.focus != null and std.mem.eql(u8, self.focus.?, x)
    else if (self.screen_id) |mine|
        std.mem.eql(u8, mine, json.str(v, "screen") orelse "")
    else
        false;

    if (!global) {
        if (json.str(v, "session")) |sid| {
            if (!std.mem.eql(u8, sid, self.target.session)) return false;
        } else if (self.workspace(workspace_id) == null) return false;
        // A popup is seen only by the screen it was opened for.
        if (layer == .popup and anchor == null and !for_me) return false;
    }

    const seeded = global and takeSeed(self, id);
    const refocus = seeded and
        self.overlays.seed_focus != null and
        std.mem.eql(u8, self.overlays.seed_focus.?, id);

    try self.overlays.list.ensureUnusedCapacity(self.a, 1);
    const owned = try self.a.dupe(u8, id);
    errdefer self.a.free(owned);
    const win = try self.a.dupe(u8, workspace_id);
    errdefer self.a.free(win);
    const drawer_owned = if (drawer_v != null) try self.a.dupe(u8, drawer_session) else null;
    errdefer if (drawer_owned) |x| self.a.free(x);
    const anchor_owned = if (anchor) |x| try self.a.dupe(u8, x) else null;
    errdefer if (anchor_owned) |x| self.a.free(x);
    const preset_owned = if (json.str(json.get(v, "float").?, "preset")) |x|
        try self.a.dupe(u8, x)
    else
        null;

    errdefer if (preset_owned) |x| self.a.free(x);
    var geo = parsed.geometry;
    geo.title = try self.a.dupe(u8, geo.title);
    self.overlays.list.appendAssumeCapacity(
        .{
            .pane = owned,
            .workspace = win,
            .layer = layer,
            .geometry = geo,
            .z = parsed.z,
            .global = global,
            .shown = seeded or (global and opening and for_me),
            .anchor = anchor_owned,
            .preset = preset_owned,
            .drawer = if (drawer_owned) |x|
                .{
                    .session = x,
                    .slot = drawer_slot,
                    .min_width = drawerCols(drawer_v.?, "min_width"),
                    .max_width = drawerCols(drawer_v.?, "max_width"),
                }
            else
                null,
        },
    );

    // A popup (or a drawer opened here) takes focus on its screen; a
    // float never does.
    if ((layer == .popup or layer == .drawer) and ((opening and for_me) or refocus)) {
        const o = &self.overlays.list.items[self.overlays.list.items.len - 1];
        if (self.focus) |f| o.back = try self.a.dupe(u8, f);
        try self.setFocus(id);
        if (refocus) {
            self.a.free(self.overlays.seed_focus.?);
            self.overlays.seed_focus = null;
        }
    }

    return true;
}

pub fn dropOverlay(self: *App, id: []const u8) bool {
    for (self.overlays.list.items, 0..) |*o, i| if (std.mem.eql(u8, o.pane, id)) {
        var gone = self.overlays.list.orderedRemove(i);
        defer gone.deinit(self.a);
        if (self.focus) |f| if (std.mem.eql(u8, f, id)) {
            self.a.free(f);
            self.focus = null;
            // Back to where the human was, if that is still shown.
            if (gone.back) |b| if (self.visibleNow(b)) {
                self.focus = b;
                gone.back = null;
            };
            self.refocus_due = true;
        };
        return true;
    };
    return false;
}

pub fn clearOverlays(self: *App) void {
    // Global popups shown here stay shown when the snapshot brings
    // them back (a reconnect).
    for (self.overlays.list.items) |o| if (o.global and
        o.shown) seedGlobal(
        self,
        o.pane,
        self.focus != null and std.mem.eql(u8, self.focus.?, o.pane),
    ) catch {};
    for (self.overlays.list.items) |*o| o.deinit(self.a);
    self.overlays.list.clearRetainingCapacity();
}

/// Show global popup or drawer `id` here once it appears (`with_focus`: and focus it).
pub fn seedGlobal(self: *App, id: []const u8, with_focus: bool) !void {
    try self.overlays.seeds.ensureUnusedCapacity(self.a, 1);
    const owned = try self.a.dupe(u8, id);
    errdefer self.a.free(owned);
    if (with_focus) {
        try ac.setOwned(self.a, &self.overlays.seed_focus, id);
    }
    self.overlays.seeds.appendAssumeCapacity(owned);
}

/// After a move: global popup `id` was shown or hidden on this
/// screen while it reconnected (`screen.hello` `popups`).
pub fn reseedGlobal(self: *App, id: []const u8, show: bool) !void {
    const seeded = for (self.overlays.seeds.items) |x| {
        if (std.mem.eql(u8, x, id)) break true;
    } else false;
    if (show and !seeded) return seedGlobal(self, id, false);
    if (!show) while (takeSeed(self, id)) {};
}

/// Whether `id` was seeded; the seed is used up.
fn takeSeed(self: *App, id: []const u8) bool {
    for (self.overlays.seeds.items, 0..) |x, i| if (std.mem.eql(u8, x, id)) {
        self.a.free(self.overlays.seeds.orderedRemove(i));
        return true;
    };
    return false;
}

/// The global popups and drawers this screen shows, for the next session it attaches to.
pub fn shownGlobals(self: *const App, a: std.mem.Allocator) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (self.overlays.list.items) |o| if (o.global and
        o.shown) try out.append(a, try a.dupe(u8, o.pane));
    for (self.overlays.seeds.items) |x| try out.append(a, try a.dupe(u8, x));
    return out.toOwnedSlice(a);
}

/// The focused pane when it is a shown global popup or drawer.
pub fn focusedGlobal(self: *const App) ?[]const u8 {
    const f = self.focus orelse return null;
    const o = self.overlay(f) orelse return null;
    return if (o.global and o.shown) f else null;
}

/// A drawer's column bound, absent or out of range: none.
fn drawerCols(v: Value, key: []const u8) ?u16 {
    const f = json.get(v, key) orelse return null;
    if (f != .integer or f.integer < 1) return null;
    return std.math.cast(u16, f.integer);
}

/// `screen.popup` for this screen: show, hide or flip a global popup.
/// Shown, it takes the focus (back where it was when hidden).
pub fn screenPopup(self: *App, data: Value) !void {
    const mine = self.screen_id orelse return;
    if (!std.mem.eql(u8, mine, json.str(data, "screen") orelse return)) return;
    const o = self.overlay(json.str(data, "pane") orelse return error.BadEvent) orelse return;
    if (!o.global) return;
    const show = if (json.get(data, "show")) |v|
        (if (v == .bool) v.bool else !o.shown)
    else
        !o.shown;
    return self.showGlobal(o, show);
}

pub fn showGlobal(self: *App, o: *Overlay, show: bool) !void {
    if (o.shown == show) {
        if (show) try self.setFocus(o.pane);
        return;
    }
    o.shown = show;
    if (!show) o.seq = 0;
    self.dirty = true;
    if (show) {
        if (o.back) |b| self.a.free(b);
        o.back = null;
        if (self.focus) |f| o.back = try self.a.dupe(u8, f);
        try self.reconcileViews();
        try self.setFocus(o.pane);
    } else {
        if (self.focus) |f| if (std.mem.eql(u8, f, o.pane)) {
            self.a.free(f);
            self.focus = null;
            if (o.back) |b| if (self.visibleNow(b)) {
                self.focus = b;
                o.back = null;
            };
            self.refocus_due = true;
        };
        try self.reconcile();
    }
}

test "a frame shows the preset's title, else a popup's mode, else the pane's name" {
    const cases = [_]struct {
        layer: float_geometry.Layer,
        title: []const u8,
        mode: ?[]const u8,
        want: []const u8,
    }{
        .{ .layer = .popup, .title = "", .mode = "switch", .want = "switch" },
        .{ .layer = .popup, .title = "", .mode = "", .want = "htop" },
        .{ .layer = .popup, .title = "", .mode = null, .want = "htop" },
        .{ .layer = .popup, .title = "settings", .mode = "filter", .want = "settings" },
        .{ .layer = .float, .title = "", .mode = "apps", .want = "htop" },
        .{ .layer = .float, .title = "logs", .mode = null, .want = "logs" },
    };
    for (cases) |c| {
        const o: Overlay = .{
            .pane = &.{},
            .workspace = &.{},
            .layer = c.layer,
            .geometry = .{ .title = c.title },
            .z = 0,
        };
        try std.testing.expectEqualStrings(c.want, o.frameTitle(c.mode, "htop"));
    }
}
