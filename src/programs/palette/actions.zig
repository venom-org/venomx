//! The actions the palette offers: every action of the screen a person may
//! want by name, with a title, what it does and the key it is bound to.
//! `offered` is the one place to add one. An action that is deliberately
//! missing is in `left_out`; a test fails for one that is in neither.

const std = @import("std");
const keys = @import("../../core/root.zig").keys;
const prompt = @import("../../screen/root.zig").command_prompt;
const eq = std.mem.eql;

/// What an action is about, and so the heading it stands under.
pub const On = enum { pane, venomx };

/// One action as the palette lists it.
pub const Action = struct {
    name: []const u8,
    title: []const u8,
    on: On,
    /// Listed with nothing typed.
    first: bool,
    /// It needs a workspace, which the palette asks for.
    asks: bool,
    what: []const u8 = "",
    /// The key it is bound to, `alt+z`; empty for none.
    key: []const u8 = "",
};

const Offered = struct {
    []const u8,
    []const u8,
    On,
    enum { first, found, asks },
};

const offered = [_]Offered{
    .{ "split-right", "Split right", .pane, .first },
    .{ "split-down", "Split down", .pane, .first },
    .{ "zoom", "Zoom", .pane, .first },
    .{ "toggle-pane-float", "Float or tile", .pane, .first },
    .{ "minimize-pane", "Minimize", .pane, .first },
    .{ "pane-to-workspace", "Move to a workspace…", .pane, .asks },
    .{ "copy-mode", "Copy mode", .pane, .first },
    .{ "resize-mode", "Resize", .pane, .first },
    .{ "close-pane", "Close the pane", .pane, .first },
    .{ "pane-flip", "Flip the split", .pane, .found },
    .{ "even-out", "Even out the splits", .pane, .found },
    .{ "swap-left", "Swap with the pane on the left", .pane, .found },
    .{ "swap-down", "Swap with the pane below", .pane, .found },
    .{ "swap-up", "Swap with the pane above", .pane, .found },
    .{ "swap-right", "Swap with the pane on the right", .pane, .found },
    .{ "pane-to-next-screen", "Move to the next screen", .pane, .found },
    .{ "pane-to-prev-screen", "Move to the previous screen", .pane, .found },
    .{ "scroll-page-up", "Scroll up a page", .pane, .found },
    .{ "scroll-page-down", "Scroll down a page", .pane, .found },
    .{ "scroll-bottom", "Scroll to the bottom", .pane, .found },
    .{ "scroll-prev-command", "Scroll to the previous prompt", .pane, .found },
    .{ "scroll-next-command", "Scroll to the next prompt", .pane, .found },
    .{ "clear-selection", "Clear the selection", .pane, .found },

    .{ "open-terminal", "New terminal", .venomx, .first },
    .{ "open-launchpad", "Launch an app…", .venomx, .first },
    .{ "new-workspace", "New workspace", .venomx, .first },
    .{ "new-session", "New session", .venomx, .first },
    .{ "restore-pane", "Restore the last minimized pane", .venomx, .first },
    .{ "focus-attention", "Next pane that needs you", .venomx, .first },
    .{ "open-notifications", "Notifications", .venomx, .first },
    .{ "open-settings", "Settings", .venomx, .first },
    .{ "all-keys", "Every key", .venomx, .first },
    .{ "detach", "Detach", .venomx, .first },
    .{ "quit", "Quit venomx", .venomx, .first },
    .{ "new-float", "New terminal in a float", .venomx, .found },
    .{ "new-session-options", "New session with options…", .venomx, .found },
    .{ "command-prompt", "Command prompt", .venomx, .found },
    .{ "workspace-picker", "Pick a workspace", .venomx, .found },
    .{ "workspace-last", "Last workspace", .venomx, .found },
    .{ "workspace-next", "Next workspace", .venomx, .found },
    .{ "workspace-prev", "Previous workspace", .venomx, .found },
    .{ "workspace-here", "Bring a workspace here…", .venomx, .asks },
    .{ "rename-workspace", "Rename the workspace…", .venomx, .found },
    .{ "close-workspace", "Close the workspace", .venomx, .found },
    .{ "swap-screens", "Swap workspaces with the next screen", .venomx, .found },
    .{ "session-picker", "Pick a session", .venomx, .found },
    .{ "session-next", "Next session", .venomx, .found },
    .{ "session-prev", "Previous session", .venomx, .found },
    .{ "session-next-here", "Next session, on this screen only", .venomx, .found },
    .{ "session-prev-here", "Previous session, on this screen only", .venomx, .found },
    .{ "rename-session", "Rename the session…", .venomx, .found },
    .{ "close-session", "Close the session", .venomx, .found },
    .{ "toggle-floats", "Show or hide floats", .venomx, .found },
    .{ "toggle-left-drawer", "Left drawer", .venomx, .found },
    .{ "toggle-right-drawer", "Right drawer", .venomx, .found },
    .{ "toggle-gaps", "Gaps on or off", .venomx, .found },
    .{ "focus-left", "Focus left", .venomx, .found },
    .{ "focus-down", "Focus down", .venomx, .found },
    .{ "focus-up", "Focus up", .venomx, .found },
    .{ "focus-right", "Focus right", .venomx, .found },
    .{ "focus-next", "Focus the next pane", .venomx, .found },
    .{ "focus-prev", "Focus the previous pane", .venomx, .found },
    .{ "notify-open", "Open the newest notification", .venomx, .found },
    .{ "notify-dismiss", "Dismiss the newest notification", .venomx, .found },
    .{ "lock", "Lock the keys", .venomx, .found },
};

/// The actions the palette does not offer.
const left_out = [_][]const u8{
    // Itself, and what would act on its own popup.
    "open-palette",   "dismiss-popup",    "focus-float",
    // Its list has every workspace; the step asks for a number.
    "workspace-1",    "workspace-2",      "workspace-3",
    "workspace-4",    "workspace-5",      "workspace-6",
    "workspace-7",    "workspace-8",      "workspace-9",
    // One step of something `resize-mode` or a page does better.
    "resize-left",    "resize-down",      "resize-up",
    "resize-right",   "resize-narrower",  "resize-wider",
    "resize-taller",  "resize-shorter",   "resize-narrower-5",
    "resize-wider-5", "resize-taller-5",  "resize-shorter-5",
    "scroll-line-up", "scroll-line-down",
    // Of a toast and a leader map, which are gone or need their keys.
    "notify-act-1",
    "notify-act-2",   "notify-act-3",     "notify-act-4",
    "send-leader",    "insert",           "normal-mode",
    // They take arguments: for the command prompt.
    "focus",          "stash-toggle",     "toggle-segment",
};

/// Every action the palette offers, in the order it lists them, with the
/// keys of `loaded`.
pub fn load(a: std.mem.Allocator, loaded: *const keys.Loaded) ![]Action {
    const known = try prompt.all(a);
    const out = try a.alloc(Action, offered.len);
    for (offered, out) |o, *x| x.* = .{
        .name = o[0],
        .title = o[1],
        .on = o[2],
        .first = o[3] == .first or (o[3] == .asks and o[2] == .pane),
        .asks = o[3] == .asks,
        .what = for (known) |k| {
            if (k.verb == null and eq(u8, k.name, o[0])) break k.summary;
        } else "",
        .key = try keyOf(a, loaded, o[0]),
    };
    return out;
}

/// The key that runs the action `name` as it is, the first of the shortest:
/// `ctrl+b z` for one after the leader. Empty when it has none.
fn keyOf(a: std.mem.Allocator, loaded: *const keys.Loaded, name: []const u8) ![]const u8 {
    const command = keys.parseCommand(name) orelse return "";
    const shortcut = if (command == .local) command.local.shortcut() else null;
    for ([_][]const u8{ keys.root, keys.main }) |map| {
        const is_main = eq(u8, map, keys.main);
        if (is_main and loaded.settings.leader == null) continue;
        var found: ?*const keys.Bind = null;
        for (loaded.keymap.binds) |b| {
            if (!eq(u8, b.map, map)) continue;
            const runs = b.target == .do and b.target.do.args == null and
                eq(u8, b.target.do.name, name);
            if (!runs and !(if (shortcut) |s| s.is(b) else false)) continue;
            if (found) |f| if (f.seq.len <= b.seq.len) continue;
            found = b;
        }
        const text = try (found orelse continue).seq.text(a);
        if (!is_main) return text;
        const leader = try keys.chordText(a, loaded.settings.leader.?);
        return std.fmt.allocPrint(a, "{s} {s}", .{ leader, text });
    }
    return "";
}

const testing = std.testing;

test "every action of the screen is offered or left out on purpose, once" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var count: usize = 0;
    for (try prompt.all(arena.allocator())) |k| {
        if (k.verb != null) continue;
        count += 1;
        var found: usize = 0;
        for (offered) |o| found += @intFromBool(eq(u8, o[0], k.name));
        for (left_out) |name| found += @intFromBool(eq(u8, name, k.name));
        testing.expectEqual(@as(usize, 1), found) catch |err| {
            std.debug.print("{s} is in {d} places\n", .{ k.name, found });
            return err;
        };
    }
    try testing.expectEqual(count, offered.len + left_out.len);
}

test "an action has the key that runs it, popups and maps by what they open" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const loaded = try keys.builtinLoaded(arena.allocator());
    const all = try load(arena.allocator(), &loaded);
    for ([_][2][]const u8{
        .{ "zoom", "alt+z" },            .{ "open-launchpad", "alt+d" },
        .{ "open-settings", "alt+," },   .{ "resize-mode", "alt+r" },
        .{ "new-workspace", "alt+w n" }, .{ "pane-flip", "" },
        // `alt+s d` detaches too.
        .{ "detach", "alt+D" },
        // Bound with a number only.
                 .{ "pane-to-workspace", "" },
    }) |want| {
        for (all) |x| {
            if (!eq(u8, x.name, want[0])) continue;
            try testing.expectEqualStrings(want[1], x.key);
            try testing.expect(x.what.len > 0);
            break;
        } else return error.TestExpectedEqual;
    }
}
