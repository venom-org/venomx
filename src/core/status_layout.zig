//! The status line's layout configuration (`status`) that every screen
//! draws by and the server checks: the default lists, the opt-in built-ins,
//! the removed keys and the layout's `config check` code. The rule and exec
//! sources of `.segments` are the server's (`status/config.zig`).

const std = @import("std");
const ct = @import("term_chrome");
const app_glyphs = @import("app_glyphs.zig");

/// venomx's default top line: the left drawer's marker, the session block,
/// the mode chip, the workspaces and their panes on the left; the unread
/// notifications, the float count, the clock and the right drawer's marker
/// on the right. The other sessions are a click on the session block away. `venomx.pane` (the focused pane's notes) is
/// empty most of the time, and a drawer marker is there only while its slot
/// holds a drawer.
pub const default_left = [_][]const u8{
    "venomx.drawer-left",
    "venomx.session",
    "venomx.nested",
    "venomx.mode",
    "venomx.workspaces",
    "venomx.panes",
    "venomx.pane",
};

pub const default_right = [_][]const u8{
    "venomx.message",
    "venomx.notify",
    "venomx.tray",
    "venomx.floats",
    "venomx.clock",
    "venomx.drawer-right",
};

/// `venomx.panes`, `venomx.attention` and `venomx.sessions` are drawn only
/// when listed (or shown by a `.segments` entry): a list of one's own that
/// leaves out the panes leaves them out, a workspace with attention is
/// marked, so the count is off by default, and the session block lists the
/// other sessions and marks their attention.
pub const opt_in = [_][]const u8{ "venomx.panes", "venomx.attention", "venomx.sessions" };

/// Status line configuration, read by every presentation
/// screen: venom-term's `chrome.status.Config` (position, the `.left`,
/// `.center` and `.right` lists, `.unlisted` and `.segments`), plus the removed
/// `hide` and `priority`, kept only so that a config that still sets
/// them fails as `invalid_params.config_key`.
pub const StatusConfig = struct {
    const Shared = ct.status.Config;
    pub const Position = Shared.Position;
    pub const Unlisted = Shared.Unlisted;
    position: Position = .top,
    left: []const []const u8 = &default_left,
    center: []const []const u8 = &.{},
    right: []const []const u8 = &default_right,
    unlisted: Unlisted = .show,
    segments: []const ct.status.Segment = &.{},
    /// The bottom key line: the keys that work for the focused pane, or
    /// those of the open leader, copy mode, prompt or picker.
    keys_line: bool = true,
    /// The glyph before each pane block in the top line: `off`, plain
    /// `unicode` symbols or `nerd` font glyphs.
    app_glyphs: app_glyphs.Mode = .unicode,
    /// Removed: a `.segments` entry with `.show = false` replaces it.
    hide: ?[]const []const u8 = null,
    /// Removed: a `.segments` entry with `.priority` replaces it.
    priority: ?[]const struct { id: []const u8 = "", priority: u8 = 0 } = null,

    /// The screen-side view, venom-term's type.
    pub fn shared(self: StatusConfig) Shared {
        return .{
            .position = self.position,
            .left = self.left,
            .center = self.center,
            .right = self.right,
            .unlisted = self.unlisted,
            .segments = self.segments,
        };
    }

    pub fn segment(self: StatusConfig, id: []const u8) ?ct.status.Segment {
        return self.shared().segment(id);
    }

    pub fn format(self: StatusConfig, id: []const u8) ?[]const u8 {
        return self.shared().format(id);
    }

    /// Whether built-in `id` is drawn: the `opt_in` ones only when listed or
    /// shown by a `.segments` entry; every other one always.
    pub fn wants(self: StatusConfig, id: []const u8) bool {
        for (opt_in) |o| if (std.mem.eql(u8, o, id)) {
            if (self.shared().listed(id) != null) return true;
            const s = self.segment(id) orelse return false;
            return s.show orelse false;
        };
        return true;
    }
};

/// The `config check` error code for an invalid `status`, if any:
/// `invalid_params.config_key` for the removed
/// `hide` and `priority`, then `invalid_params.status_layout`, `.segment`
/// or `.template`.
pub fn statusFailure(config: StatusConfig) ?[]const u8 {
    if (config.hide != null or config.priority != null) return "invalid_params.config_key";
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const failure = (config.shared().check(
        arena.allocator(),
    ) catch return "invalid_params.segment") orelse return null;
    return switch (failure.code) {
        .status_layout => "invalid_params.status_layout",
        .segment => "invalid_params.segment",
        .template => "invalid_params.template",
    };
}

test "the removed status.hide and status.priority fail as invalid_params.config_key" {
    const removed = "invalid_params.config_key";
    try std.testing.expectEqualStrings(removed, statusFailure(.{ .hide = &.{"venomx.clock"} }).?);
    try std.testing.expectEqualStrings(
        removed,
        statusFailure(.{ .priority = &.{.{ .id = "venom.agents", .priority = 99 }} }).?,
    );
}

/// The id `+n` takes in the tray when members are dropped for room.
pub const tray_more_id = "venomx.tray.more";
