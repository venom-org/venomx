//! What the screen and the programs share to draw lists and their
//! state: rows, the pick list filter and notification counts.

pub const notify_history = @import("notify_history.zig");
pub const pick_list = @import("pick_list.zig");
pub const surface_rows = @import("surface_rows.zig");

test {
    _ = @import("notify_history.zig");
    _ = @import("pick_list.zig");
    _ = @import("surface_rows.zig");
}
