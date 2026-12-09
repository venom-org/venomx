//! The rule every display name follows (sessions, workspaces, screens):
//! what the server accepts and what a client checks before it asks.

const std = @import("std");

/// At most 128 bytes of UTF-8 with no control character.
pub fn valid(name: []const u8) bool {
    if (name.len > 128 or !std.unicode.utf8ValidateSlice(name)) return false;
    for (name) |ch| if (ch < 32 or ch == 127) return false;
    return true;
}
