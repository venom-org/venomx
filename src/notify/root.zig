//! Notifications: the object and its verbs, the store, the rules,
//! notifications from events, exec forwarding, and the server's
//! own notices.

pub const denied_notice = @import("denied_notice.zig");
pub const exec = @import("exec.zig");
pub const notify = @import("notify.zig");
pub const on = @import("on.zig");
pub const restore_notice = @import("restore_notice.zig");
pub const rules = @import("rules.zig");
pub const store = @import("store.zig");

test {
    _ = @import("denied_notice.zig");
    _ = @import("exec.zig");
    _ = @import("notify.zig");
    _ = @import("on.zig");
    _ = @import("restore_notice.zig");
    _ = @import("rules.zig");
    _ = @import("store.zig");
}
