//! The spawn params' syntax checks and failure reasons, shared by the
//! server's spawn path, the schema's error data and the checkpoint reader.
//! Pure: no filesystem access. Not here: the child environment and the
//! credential table (`server/spawn_env.zig`).

const std = @import("std");
const eq = std.mem.eql;
const testing = std.testing;

pub const max_cwd = 4095;
pub const max_name = 255;

pub const env_reasons = [_][]const u8{
    "syntax",
    "size",
    "nul",
    "count",
    "duplicate",
    "reserved",
    "credential",
    "owner_credential",
};

pub const cwd_reasons = [_][]const u8{ "permission", "changed", "other" };

pub const spawn_reasons = [_][]const u8{
    "not_found",
    "permission",
    "exec_format",
    "too_large",
    "resource",
    "other",
};

pub fn reasonIndex(comptime list: []const []const u8, reason: []const u8) usize {
    for (list, 0..) |r, i| if (eq(u8, r, reason)) return i;
    unreachable;
}

/// Cwd syntax: absolute, 1–4095 bytes, no NUL. No filesystem access.
pub fn checkCwd(cwd: []const u8) ?[]const u8 {
    if (cwd.len == 0 or cwd[0] != '/') return "relative";
    if (cwd.len > max_cwd) return "size";
    if (std.mem.indexOfScalar(u8, cwd, 0) != null) return "nul";
    return null;
}

pub fn nameSyntax(name: []const u8) bool {
    if (name.len == 0 or name.len > max_name) return false;
    if (!(std.ascii.isAlphabetic(name[0]) or name[0] == '_')) return false;
    for (name) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '_')) return false;
    return true;
}

test "cwd syntax" {
    const a4095: [4095]u8 = @splat('a');
    const a4094: [4094]u8 = @splat('a');
    try testing.expectEqualStrings("relative", checkCwd(".").?);
    try testing.expectEqualStrings("relative", checkCwd("").?);
    try testing.expectEqualStrings("size", checkCwd("/" ++ a4095).?);
    try testing.expectEqualStrings("nul", checkCwd("/tmp\x00x").?);
    try testing.expect(checkCwd("/" ++ a4094) == null);
}
