//! The pane stream: the PTY and its reader thread, the pane state machine,
//! the stream server for binary connections, and row capture.

pub const capture_rows = @import("capture_rows.zig");
pub const pty = @import("pty.zig");
pub const reader = @import("reader.zig");
pub const server = @import("server.zig");
pub const stream = @import("stream.zig");

test {
    _ = @import("capture_rows.zig");
    _ = @import("pty.zig");
    _ = @import("reader.zig");
    _ = @import("reader_tests.zig");
    _ = @import("server.zig");
    _ = @import("stream.zig");
    _ = @import("tests.zig");
}
