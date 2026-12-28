//! Pure and shared: layout, geometry, float geometry, keys, themes, names,
//! error text, the version, OS calls, clocks, state files, fuzzy matching
//! and the small types both the server and the screens read. Imports
//! nothing else in src/.

pub const app_glyphs = @import("app_glyphs.zig");
pub const clock = @import("clock.zig");
pub const cwd_report = @import("cwd_report.zig");
pub const display_name = @import("display_name.zig");
pub const error_text = @import("error_text.zig");
pub const float_geometry = @import("float_geometry.zig");
pub const fuzzy = @import("fuzzy.zig");
pub const geometry = @import("geometry.zig");
pub const glyphs = @import("glyphs.zig");
pub const images = @import("images.zig");
pub const keys = @import("keys.zig");
pub const layout = @import("layout.zig");
pub const manager_marker = @import("manager_marker.zig");
pub const namespaced_id = @import("namespaced_id.zig");
pub const notification = @import("notification.zig");
pub const os = @import("os.zig");
pub const pane_name = @import("pane_name.zig");
pub const pane_policy = @import("pane_policy.zig");
pub const scrub = @import("scrub.zig");
pub const server_name = @import("server_name.zig");
pub const spawn_check = @import("spawn_check.zig");
pub const state_file = @import("state_file.zig");
pub const status_layout = @import("status_layout.zig");
pub const surface_keys = @import("surface_keys.zig");
pub const theme = @import("theme.zig");
pub const theme_files = @import("theme_files.zig");
pub const verb_names = @import("verb_names.zig");
pub const version = @import("version.zig");

test {
    _ = @import("app_glyphs.zig");
    _ = @import("clock.zig");
    _ = @import("cwd_report.zig");
    _ = @import("display_name.zig");
    _ = @import("error_text.zig");
    _ = @import("float_geometry.zig");
    _ = @import("fuzzy.zig");
    _ = @import("geometry.zig");
    _ = @import("glyphs.zig");
    _ = @import("images.zig");
    _ = @import("keys.zig");
    _ = @import("layout.zig");
    _ = @import("manager_marker.zig");
    _ = @import("namespaced_id.zig");
    _ = @import("notification.zig");
    _ = @import("os.zig");
    _ = @import("pane_name.zig");
    _ = @import("pane_policy.zig");
    _ = @import("scrub.zig");
    _ = @import("server_name.zig");
    _ = @import("spawn_check.zig");
    _ = @import("state_file.zig");
    _ = @import("status_layout.zig");
    _ = @import("surface_keys.zig");
    _ = @import("theme.zig");
    _ = @import("theme_files.zig");
    _ = @import("verb_names.zig");
    _ = @import("version.zig");
}
