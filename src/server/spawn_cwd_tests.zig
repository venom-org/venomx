//! Where a pane starts when its call names no directory: at its session's
//! `root` tag when that is an existing directory, else at the server's
//! directory. Checked on the started process itself, for every verb that
//! starts a pane in a session. A global popup is in no session, so it keeps
//! the server's directory.

const std = @import("std");
const builtin = @import("builtin");
const harness = @import("../testing/root.zig").harness;
const cwd_report = @import("../core/root.zig").cwd_report;

const a = std.testing.allocator;
const Daemon = harness.Daemon;

/// The working directory of the pane started last (caller frees).
fn lastPaneCwd(d: *Daemon) ![]const u8 {
    const panes = d.product.panes.items;
    const pid = panes[panes.len - 1].pane.pty.?.pid;
    return (try cwd_report.processCwd(a, pid)) orelse error.TestUnexpectedResult;
}

fn expectLastCwd(d: *Daemon, want: []const u8, verb: []const u8) !void {
    const got = try lastPaneCwd(d);
    defer a.free(got);
    if (!std.mem.eql(u8, got, want)) {
        std.debug.print("{s}: want {s}, got {s}\n", .{ verb, want, got });
        return error.TestUnexpectedResult;
    }
}

/// Every verb that starts a pane in session s0, with neither cwd nor cwd_from.
const starts = [_]struct { verb: []const u8, params: []const u8 }{
    .{ .verb = "workspace.create", .params = "{\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}" },
    .{ .verb = "pane.open", .params = "{\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}" },
    // What the screen's new-pane keys send in an empty workspace.
    .{ .verb = "pane.open", .params = "{\"workspace\":\"w0\",\"argv\":[\"sleep\",\"30\"]}" },
    .{
        .verb = "pane.split",
        .params = "{\"pane\":\"p0\",\"axis\":\"cols\",\"argv\":[\"sleep\",\"30\"]}",
    },
    .{
        .verb = "workspace.apply",
        .params = "{\"session\":\"s0\",\"tree\":{\"argv\":[\"sleep\",\"30\"]}}",
    },
    .{
        .verb = "run",
        .params = "{\"key\":\"job\",\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}",
    },
    .{
        .verb = "drawer.set",
        .params = "{\"session\":\"s0\",\"slot\":\"left\",\"argv\":[\"sleep\",\"30\"]}",
    },
};

/// s0 tagged root=`root` (none: untagged), with an empty workspace w0 and
/// a live pane p0 in another workspace.
fn rootedSession(root: ?[]const u8) !*Daemon {
    const d = try Daemon.create();
    errdefer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"lane\"}");
    if (root) |dir| {
        const params = try std.fmt.allocPrint(
            a,
            "{{\"session\":\"s0\",\"set\":[{{\"key\":\"root\",\"value\":\"{s}\"}}]}}",
            .{dir},
        );
        defer a.free(params);
        try d.ok(&d.owner, "session.tag", params);
    }
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"name\":\"empty\"}");
    try d.ok(
        &d.owner,
        "workspace.create",
        "{\"session\":\"s0\",\"cwd\":\"/\",\"argv\":[\"sleep\",\"30\"]}",
    );
    return d;
}

test "a pane started in a session with no cwd starts at the session's root tag" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const d = try rootedSession("/");
    defer d.destroy();
    for (starts) |x| {
        try d.ok(&d.owner, x.verb, x.params);
        try expectLastCwd(d, "/", x.verb);
    }
    // The choice is the call's cwd, so restore saves it.
    try d.ok(
        &d.owner,
        "pane.open",
        "{\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"],\"restore\":\"relaunch\"}",
    );
    const panes = d.product.panes.items;
    try std.testing.expectEqualStrings("/", panes[panes.len - 1].spec.?.cwd.?);
}

test "an explicit cwd wins over the session's root tag" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const d = try rootedSession("/");
    defer d.destroy();
    try d.ok(
        &d.owner,
        "pane.open",
        "{\"session\":\"s0\",\"cwd\":\"/dev\",\"argv\":[\"sleep\",\"30\"]}",
    );
    try expectLastCwd(d, "/dev", "pane.open");
}

test "a missing, relative or non-directory root tag leaves the server's directory" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var buf: [std.posix.PATH_MAX]u8 = undefined;
    const server = std.mem.sliceTo(std.c.getcwd(&buf, buf.len).?, 0);
    const roots = [_]?[]const u8{ null, "/no/such/venomx/dir", "relative", "/dev/null" };
    for (roots) |root| {
        const d = try rootedSession(root);
        defer d.destroy();
        for (starts) |x| {
            try d.ok(&d.owner, x.verb, x.params);
            try expectLastCwd(d, server, x.verb);
        }
    }
}

test "a global popup with no cwd keeps the server's directory, whatever the sessions' roots" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var buf: [std.posix.PATH_MAX]u8 = undefined;
    const server = std.mem.sliceTo(std.c.getcwd(&buf, buf.len).?, 0);
    // A root that differs from the server's directory, so the check tells them apart.
    const root = if (std.mem.eql(u8, server, "/")) "/dev" else "/";
    const d = try rootedSession(root);
    defer d.destroy();
    try d.ok(&d.owner, "pane.popup", "{\"scope\":\"global\",\"argv\":[\"sleep\",\"30\"]}");
    const panes = d.product.panes.items;
    try std.testing.expect(panes[panes.len - 1].session() == null);
    try expectLastCwd(d, server, "pane.popup");
}
