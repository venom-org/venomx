//! Test support: the in-process server and screen harness, the event
//! builders screen tests feed their screens, and the server pieces a screen
//! test wires up itself (the stream server, the theme verbs), so screen tests
//! import no server-side package.

pub const harness = @import("harness.zig");
pub const events = @import("events.zig");
pub const wire = @import("wire.zig");
pub const threads = @import("threads.zig");
/// The theme verbs, which the theme tests bind beside the harness daemon's.
pub const theme_verbs = @import("../server/root.zig").theme_verbs;

test {
    _ = @import("harness.zig");
    _ = @import("events.zig");
    _ = @import("wire.zig");
    _ = @import("threads.zig");
}
