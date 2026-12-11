//! What becomes of a pane: when its program exits (`on_exit`) and when a
//! checkpoint restores it (`restore`); and of a session when its last pane
//! goes (`on_empty`). The config, the launchpad, autostart and the recovery
//! format all name these values; this is their one definition.

pub const OnExit = enum { keep, remove, keep_failed };
pub const OnEmpty = enum { keep, remove };
pub const Restore = enum { archive, relaunch };
