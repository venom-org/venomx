//! The built-in programs that run in popups on public verbs: the
//! launcher, the notification centre and settings, and the host layer
//! they share.

pub const launcher = @import("launcher/root.zig");
pub const notify_center = @import("notify_center/root.zig");
pub const settings = @import("settings/root.zig");
pub const host = @import("host.zig");

test {
    _ = @import("launcher/root.zig");
    _ = @import("notify_center/root.zig");
    _ = @import("settings/root.zig");
    _ = @import("host.zig");
}
