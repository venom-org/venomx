//! The launchpad (`venomx launchpad`): its model, catalogue, history,
//! folder, switch and command modes, local commands and the full-screen program.

pub const catalogue = @import("catalogue.zig");
pub const desktop = @import("desktop.zig");
pub const commands = @import("commands.zig");
pub const cli = @import("cli.zig");
pub const folders = @import("folders.zig");
pub const history = @import("history.zig");
pub const model = @import("model.zig");
pub const switch_mode = @import("switch_mode.zig");
pub const tui = @import("tui.zig");

test {
    _ = @import("catalogue.zig");
    _ = @import("commands.zig");
    _ = @import("desktop.zig");
    _ = @import("cli.zig");
    _ = @import("folders.zig");
    _ = @import("history.zig");
    _ = @import("model.zig");
    _ = @import("switch_mode.zig");
    _ = @import("tui.zig");
}
