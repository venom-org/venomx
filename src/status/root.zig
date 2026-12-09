//! Status segments and their verbs, the status line's config, and the
//! segments made from events and programs: status rules and exec sources.

pub const exec = @import("exec.zig");
pub const rules = @import("rules.zig");
pub const config = @import("config.zig");
pub const segments = @import("segments.zig");

test {
    _ = @import("config.zig");
    _ = @import("exec.zig");
    _ = @import("rules.zig");
    _ = @import("segments.zig");
    _ = @import("tests.zig");
}
