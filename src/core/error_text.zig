//! Plain-word messages for error codes that are sent without a
//! call-specific message. The code stays the machine-readable part; the
//! message is what a person reads.

const std = @import("std");
const proto = @import("proto");

const texts = std.StaticStringMap([]const u8).initComptime(.{
    .{ "not_found.pane", "no such pane" },
    .{ "not_found.session", "no such session" },
    .{ "not_found.workspace", "no such workspace" },
    .{ "not_found.checkpoint", "no such checkpoint" },
    .{ "conflict.removing", "the pane, workspace or session is being removed" },
    .{ "conflict.not_empty", "it still holds sessions, workspaces or panes" },
    .{ "conflict.not_archive", "the pane is not a restored archive" },
    .{ "conflict.pane_running", "the pane's process is still running; kill it first" },
    .{ "conflict.pane_exited", "the pane's process has exited" },
    .{ "conflict.pane_terminating", "the pane's process is being terminated" },
    .{ "conflict.stashed", "the pane is stashed; show it first" },
    .{ "conflict.stream_limit", "the connection has too many pane streams open" },
    .{ "conflict.recovery_busy", "another recovery operation is running; retry shortly" },
    .{ "conflict.checkpoint_corrupt", "the checkpoint is damaged and cannot be read" },
    .{ "conflict.checkpoint_expired", "the checkpoint has expired" },
    .{ "denied.read", "the caller cannot read the target" },
    .{ "denied.write", "the caller cannot write the target" },
    .{ "denied.delegation", "the caller cannot hand out rights it does not hold" },
    .{ "invalid_params", "invalid parameters" },
    .{ "invalid_params.name", "the name is not valid" },
    .{ "invalid_params.argv", "argv is empty or not valid" },
    .{ "invalid_params.size", "the size is out of range" },
    .{ "invalid_params.checkpoint", "the checkpoint id is not valid" },
    .{ "denied.spawn", "the caller cannot start processes here" },
    .{ "denied.admin", "the caller is not an administrator of the server" },
    .{ "unavailable.spawn", "the program could not be started" },
    .{ "timeout.terminate", "the pane's process did not exit in time" },
    .{ "unavailable.entropy", "no randomness available for the ticket; retry" },
    .{ "unavailable.input", "the pane does not accept input right now" },
    .{ "unavailable.shutdown", "the server is stopping" },
    .{ "unavailable.recovery_disabled", "recovery is turned off (recovery.enabled)" },
    .{ "unavailable.recovery_io", "the recovery store could not be read or written" },
    .{ "unsupported.result_size", "the reply is larger than the connection's max_frame" },
    .{ "unsupported.checkpoint_size", "the checkpoint is larger than this server accepts" },
    .{
        "unsupported.checkpoint_format",
        "the checkpoint was written in a format this server cannot read",
    },
    .{ "unsupported.mode", "unsupported stream mode" },
    .{ "unsupported.snapshot_format", "unsupported snapshot format" },
    .{ "protocol.bad_frame", "malformed frame" },
    .{ "internal.snapshot", "the pane's snapshot could not be built" },
    .{ "pane_removed", "the pane was removed" },
    .{ "internal", "internal error in the server" },
});

/// `plain` with its first letter upper-cased, for schema summaries.
pub fn summary(comptime code: []const u8) []const u8 {
    comptime {
        const text = plain(code);
        const out = [_]u8{std.ascii.toUpper(text[0])} ++ text[1..].*;
        const frozen = out;
        return &frozen;
    }
}

/// The plain message for `code`; the code itself if none is known.
pub fn plain(code: []const u8) []const u8 {
    return texts.get(code) orelse code;
}

/// End a verb call with `code` and its plain message, without data.
pub fn fail(c: *proto.Call, code: []const u8) !void {
    return c.fail(code, plain(code), struct {}{});
}

test "plain messages" {
    try std.testing.expectEqualStrings("no such pane", plain("not_found.pane"));
    try std.testing.expectEqualStrings("conflict.unknown_thing", plain("conflict.unknown_thing"));
    try std.testing.expectEqualStrings("No such pane", comptime summary("not_found.pane"));
}
