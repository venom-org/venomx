//! Namespaced ids (`<namespace>.<name>`) as status segments, status and
//! placement rules, float presets and key registrations name themselves:
//! their syntax and their namespace. Who may use which namespace is the
//! server's (`server/namespaces.zig`).

const std = @import("std");
const g = @import("proto").grants;

/// `<namespace>.<name>`: the namespace matches `[a-z][a-z0-9-]{0,31}`, the
/// name `[a-z0-9][a-z0-9_.-]{0,63}`.
pub fn valid(id: []const u8) bool {
    const dot = std.mem.indexOfScalar(u8, id, '.') orelse return false;
    if (!g.validNamespace(id[0..dot])) return false;
    const name = id[dot + 1 ..];
    if (name.len == 0 or
        name.len > 64 or
        !(std.ascii.isLower(name[0]) or std.ascii.isDigit(name[0]))) return false;
    for (name) |ch| if (!(std.ascii.isLower(
        ch,
    ) or std.ascii.isDigit(ch) or ch == '_' or ch == '.' or ch == '-')) return false;
    return true;
}

/// The `<namespace>` of `id`: all of it when it has no dot.
pub fn of(id: []const u8) []const u8 {
    return id[0 .. std.mem.indexOfScalar(u8, id, '.') orelse id.len];
}
