//! Minimized panes: what a screen calls stashed ones. `minimize-pane` and
//! `restore-pane`, their order, and how the status line and its list name
//! them. The server holds the state (`server/stash.zig`), so every screen
//! shows the same; what the blocks look like is `top_line.zig`'s.

const std = @import("std");
const app_mod = @import("app.zig");
const ac = @import("shared_state.zig");
const pane_name = @import("../core/root.zig").pane_name;
const top_line = @import("top_line.zig");
const pickers = @import("picker.zig");
const term = @import("venom-term");
const json = @import("proto").json;
const Verb = @import("../core/root.zig").keys.Verb;
const App = app_mod.App;
const Value = std.json.Value;

/// `minimize-pane`: stash the focused tile or float. The focus then goes
/// where it goes when that pane closes.
pub fn minimize(self: *App) !void {
    if (self.target != .session) return self.needSession("minimize-pane");
    try minimizePane(self, self.focus orelse return self.say("no pane to minimize", .{}));
}

/// Stash tile or float `id`. A pane that is not focused leaves the focus
/// where it is.
fn minimizePane(self: *App, id: []const u8) !void {
    if (self.overlay(id)) |o| if (o.layer != .float)
        return self.say("a {s} does not minimize", .{@tagName(o.layer)});
    try self.request(Verb.minimize_pane.wire(), .{ .pane = id });
}

/// The status line block of pane `id` was clicked: a minimized pane comes
/// back, one in view is minimized, focused or not. One this screen hides (a
/// float with the floats hidden, a tile behind the zoomed pane) is focused,
/// which brings it to view.
pub fn toggle(self: *App, id: []const u8) !void {
    if (self.target != .session) return self.setFocus(id);
    if (self.shared.pane(id)) |info| if (info.stash != null) return restore(self, id);
    if (inView(self, id)) return minimizePane(self, id);
    if (self.overlay(id) != null) try showFloats(self);
    try self.setFocus(id);
}

/// Ends this screen's hiding of the floats.
fn showFloats(self: *App) !void {
    if (!self.overlays.floats_hidden) return;
    self.overlays.floats_hidden = false;
    try self.reconcile();
}

fn inView(self: *const App, id: []const u8) bool {
    if (!self.visibleNow(id)) return false;
    const zoomed = self.zoomed() orelse return true;
    return self.overlay(id) != null or std.mem.eql(u8, zoomed.stream.pane, id);
}

/// `restore-pane`: show the pane of this workspace minimized last.
pub fn restoreLast(self: *App) !void {
    if (self.target != .session) return self.needSession("restore-pane");
    const w = self.active orelse return self.say("nothing is minimized here", .{});
    const id = self.shared.lastStashed(w) orelse
        return self.say("nothing is minimized here", .{});
    try restore(self, id);
}

/// Show minimized pane `id` in its old place and focus it, in whatever
/// workspace or session it is. A pane that is not minimized is focused.
pub fn restore(self: *App, id: []const u8) !void {
    if (self.target != .session) return self.needSession("restore-pane");
    const info = self.shared.pane(id) orelse return self.say("{s}: no such pane", .{id});
    if (info.stash == null) return self.goToPane(id, info.session);
    // This screen moves once the server has shown it: a refusal moves nothing.
    try self.requestKeyed(Verb.restore_pane.wire(), .restored, .{ .pane = id });
}

/// The `pane.show` reply for `restore`.
pub fn restored(self: *App, ok: Value) !void {
    if (self.target != .session or self.quit != null) return;
    const id = json.str(ok, "pane") orelse return;
    const workspace = json.str(ok, "workspace") orelse return;
    const info = self.shared.pane(id) orelse return;
    // A float would come back into a layer this screen hides.
    try showFloats(self);
    try self.goToWorkspacePane(id, workspace, info.session);
}

/// A minimized pane's name: the one its block had while it was shown, from
/// what the server says of it. A nameless pane goes by its ID.
pub fn nameOf(a: std.mem.Allocator, info: *const ac.PaneInfo) !top_line.BlockTitle {
    return top_line.blockTitle(a, pane_name.name(App.awayParts(info)), info.id);
}

/// The status line's count was clicked: the workspace's minimized panes in
/// a list under column `x`.
pub fn openList(self: *App, x: u16) !void {
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const a = arena.allocator();

    var picker: pickers.Picker = .{ .kind = .minimized, .anchor = x };
    errdefer picker.deinit(self.a);
    for (try self.shared.stashedIn(a, self.active orelse return)) |info| {
        try picker.add(self.a, info.id, "{s}", .{(try nameOf(a, info)).text});
        const it = &picker.items.items[picker.items.items.len - 1];
        it.mark = self.markOf(info.id);
        if (self.paneNeedsYou(info.id)) it.kind = try self.a.dupe(u8, "needs you");
    }
    if (picker.items.items.len == 0) return;
    try pickers.set(self, picker);
}
