//! Client-side commands with no TUI: the tmux shim, the standalone entry
//! point, the server list, the CLI output and shell init.

pub const output = @import("output.zig");
pub const server_list = @import("server_list.zig");
pub const shell_init = @import("shell_init.zig");
pub const standalone = @import("standalone.zig");
pub const tmux_shim = @import("tmux_shim.zig");

test {
    _ = @import("output.zig");
    _ = @import("server_list.zig");
    _ = @import("shell_init.zig");
    _ = @import("standalone.zig");
    _ = @import("tmux_shim.zig");
}
