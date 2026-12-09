//! The headless module (`pane-stream`): the pane stream without the screen's
//! renderer. The files it reaches (stream.zig, server.zig and pty.zig in
//! stream/, server/seam.zig and a few in core/) import other packages' files
//! directly, not through their root.zig: a test build takes in the tests of
//! every file it reaches, and a package root's test block reaches its whole
//! package, renderer included.

pub const Vt = @import("vt").Vt;
pub const stream = @import("stream/stream.zig");
pub const Pane = stream.Pane;
pub const Server = @import("stream/server.zig").Server;
pub const Pty = @import("stream/pty.zig").Pty;

test {
    @import("std").testing.refAllDecls(@This());
}
