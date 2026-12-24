//! Minimized panes: what a screen calls stashed ones. `minimize-pane` and
//! `restore-pane`, their order, and how the status line and its list name
//! them. The server holds the state (`server/stash.zig`), so every screen
//! shows the same; what the blocks look like is `top_line.zig`'s.

const std = @import("std");
const app_mod = @import("app.zig");
const ac = @import("shared_state.zig");
const edges = @import("pane_border.zig");
const pickers = @import("picker.zig");
const term = @import("venom-term");
const json = @import("proto").json;
const Verb = @import("../core/root.zig").keys.Verb;
const text_width = term.widgets.text;
const App = app_mod.App;
const Value = std.json.Value;

/// A minimized pane's name is cut to this many cells.
const name_cells = 24;

/// `minimize-pane`: stash the focused tile or float. The focus then goes
/// where it goes when that pane closes.
pub fn minimize(self: *App) !void {
    if (self.target != .session) return self.needSession("minimize-pane");
    const id = self.focus orelse return self.say("no pane to minimize", .{});
    if (self.overlay(id)) |o| if (o.layer != .float)
        return self.say("a {s} does not minimize", .{@tagName(o.layer)});
    try self.request(Verb.minimize_pane.wire(), .{ .pane = id });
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
    if (self.overlays.floats_hidden) {
        self.overlays.floats_hidden = false;
        try self.reconcile();
    }
    try self.goToWorkspacePane(id, workspace, info.session);
}

/// The minimized panes' names come from the server, cleaned and cut; a
/// nameless pane goes by its ID.
pub fn nameOf(self: *const App, a: std.mem.Allocator, info: *const ac.PaneInfo) ![]const u8 {
    const raw = self.serverName(info.id);
    const clean = std.mem.trim(u8, edges.clean(try a.alloc(u8, raw.len), raw), " ");
    if (clean.len == 0) return info.id;
    if (text_width.width(clean) <= name_cells) return clean;
    return std.fmt.allocPrint(a, "{s}…", .{text_width.fitPrefix(clean, name_cells - 1)});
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
        try picker.add(self.a, info.id, "{s}", .{try nameOf(self, a, info)});
        const it = &picker.items.items[picker.items.items.len - 1];
        it.mark = self.markOf(info.id);
        if (self.paneNeedsYou(info.id)) it.kind = try self.a.dupe(u8, "needs you");
    }
    if (picker.items.items.len == 0) return;
    try pickers.set(self, picker);
}
