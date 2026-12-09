//! The host terminal a screen draws on: its colours, raw output
//! filtering, its title and the clipboard and notification sequences written to it.

pub const clipboard = @import("clipboard.zig");
pub const notify = @import("notify.zig");
pub const probe = @import("probe.zig");
pub const raw_filter = @import("raw_filter.zig");
pub const title = @import("title.zig");

test {
    _ = @import("clipboard.zig");
    _ = @import("notify.zig");
    _ = @import("probe.zig");
    _ = @import("raw_filter.zig");
    _ = @import("title.zig");
}
