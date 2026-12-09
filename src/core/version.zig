//! What venomx names itself on the wire: its version, shared by `--version`,
//! the doctor header, the fangs caption, XTVERSION and the wire hello, and
//! the capability a hello offers for the pane stream. The version is set at
//! build time with `-Dversion=<semver>`; builds without it report a `-dev`
//! version.

pub const version: []const u8 = @import("build_options").version;

/// The hello capability that turns on the pane stream's frames.
pub const stream_capability = "venomx.pane_stream";
