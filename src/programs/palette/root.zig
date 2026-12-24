//! The command palette (`venomx palette`): the actions it offers, what it
//! lists for a query, and the full-screen program.

pub const actions = @import("actions.zig");
pub const model = @import("model.zig");
pub const tui = @import("tui.zig");

test {
    _ = @import("actions.zig");
    _ = @import("model.zig");
    _ = @import("tui.zig");
}
