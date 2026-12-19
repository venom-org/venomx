//! The server's state root (`Product`) and its verb families: sessions,
//! workspaces, panes, floats, screens, drawers, stash, tags, runs, rules,
//! autostart, keys, themes and principal events.

pub const attention = @import("attention.zig");
pub const autostart = @import("autostart.zig");
pub const autostart_sessions = @import("autostart_sessions.zig");
pub const clipboard = @import("clipboard.zig");
pub const config_read = @import("config_read.zig");
pub const drawers = @import("drawers.zig");
pub const event_rules = @import("event_rules.zig");
pub const floats = @import("floats.zig");
pub const foreground = @import("foreground.zig");
pub const keys_registry = @import("keys_registry.zig");
pub const lifecycle = @import("lifecycle.zig");
pub const namespaces = @import("namespaces.zig");
pub const observation = @import("observation.zig");
pub const pane_move = @import("pane_move.zig");
pub const pane_open = @import("pane_open.zig");
pub const principal_events = @import("principal_events.zig");
pub const product = @import("product.zig");
pub const rule_verbs = @import("rule_verbs.zig");
pub const rules = @import("rules.zig");
pub const run = @import("run.zig");
pub const screen_store = @import("screen_store.zig");
pub const screens = @import("screens.zig");
pub const seam = @import("seam.zig");
pub const sessions = @import("sessions.zig");
pub const spawn_env = @import("spawn_env.zig");
pub const stash = @import("stash.zig");
pub const tags = @import("tags.zig");
pub const theme_verbs = @import("theme_verbs.zig");
pub const workspace_apply = @import("workspace_apply.zig");

test {
    _ = @import("attention.zig");
    _ = @import("attention_tests.zig");
    _ = @import("autostart.zig");
    _ = @import("autostart_sessions.zig");
    _ = @import("clipboard.zig");
    _ = @import("config_read.zig");
    _ = @import("drawers.zig");
    _ = @import("event_rules.zig");
    _ = @import("floats.zig");
    _ = @import("floats_tests.zig");
    _ = @import("foreground.zig");
    _ = @import("isolation_tests.zig");
    _ = @import("keys_registry.zig");
    _ = @import("keys_tests.zig");
    _ = @import("lifecycle.zig");
    _ = @import("namespaces.zig");
    _ = @import("notify_tests.zig");
    _ = @import("observation.zig");
    _ = @import("pane_info_tests.zig");
    _ = @import("pane_move.zig");
    _ = @import("pane_move_tests.zig");
    _ = @import("pane_open.zig");
    _ = @import("principal_events.zig");
    _ = @import("principal_events_tests.zig");
    _ = @import("product.zig");
    _ = @import("rule_verbs.zig");
    _ = @import("rules.zig");
    _ = @import("run.zig");
    _ = @import("screen_store.zig");
    _ = @import("screens.zig");
    _ = @import("screens_tests.zig");
    _ = @import("seam.zig");
    _ = @import("session_env_tests.zig");
    _ = @import("sessions.zig");
    _ = @import("spawn_cwd_tests.zig");
    _ = @import("spawn_env.zig");
    _ = @import("stash.zig");
    _ = @import("tags.zig");
    _ = @import("tags_tests.zig");
    _ = @import("theme_verbs.zig");
    _ = @import("workspace_apply.zig");
}
