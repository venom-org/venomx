//! The pane stream: the PTY, the pane state machine, the stream server
//! for binary connections, and row capture.

pub const capture_rows = @import("capture_rows.zig");
pub const pty = @import("pty.zig");
pub const server = @import("server.zig");
pub const stream = @import("stream.zig");

test {
    _ = @import("capture_rows.zig");
    _ = @import("pty.zig");
    _ = @import("server.zig");
    _ = @import("stream.zig");
    _ = @import("tests.zig");
}
