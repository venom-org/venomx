//! The notification centre (`venomx notify center`): its model and the
//! full-screen program.

pub const model = @import("model.zig");
pub const tui = @import("tui.zig");

test {
    _ = @import("model.zig");
    _ = @import("tui.zig");
}
