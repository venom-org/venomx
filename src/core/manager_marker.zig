//! A process manager's marker beside the socket: whether one matches a
//! process above this caller, and the denial a client prints when it does.
//! Both the CLI launcher and a screen read it before they start a server.

const std = @import("std");
const c = std.c;
const proto = @import("proto");

/// The path of a manager's marker that matches a
/// process above this one, in the directory of `socket`, or null. A server there
/// would refuse this caller its owner token and stay a child of that manager.
/// A missing directory holds no marker and is not created. An unusable one fails
/// closed with the shared path error.
pub fn find(a: std.mem.Allocator, socket: []const u8) !?[]const u8 {
    const dir = proto.os.runtimeDir(
        a,
        socket,
        false,
    ) catch |err| return if (err == error.NotRunning)
        null
    else
        err;
    defer proto.os.close(dir);
    const chain = proto.process.walk(c.getpid(), 0);
    if (chain.len < 2) return null;
    for (chain.refs[1..chain.len]) |ref| {
        // One process at a time, so that the denial can name the match.
        var one: proto.process.Chain = .{ .len = 2 };
        one.refs[0] = chain.refs[0];
        one.refs[1] = ref;
        if (!proto.managers.below(dir, one)) continue;
        return try std.fmt.allocPrint(
            a,
            "{s}/manager-{d}-{d}",
            .{ std.fs.path.dirname(socket) orelse ".", ref.pid, ref.start },
        );
    }
    return null;
}

/// With no server running, `doctor` can't report the marker, so the denial does.
pub fn denial(a: std.mem.Allocator, marker: []const u8) ![]const u8 {
    return std.fmt.allocPrint(
        a,
        "no server started: a manager's marker matches a process above this caller ({s}), so " ++
            "the owner token would be refused here. Expected below a process manager; in a " ++
            "plain terminal the marker was forged, and deleting the file ends this",
        .{marker},
    );
}

test "manager marker: a missing marker directory holds no marker and is not created" {
    const a = std.testing.allocator;
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const missing = try std.fmt.allocPrintSentinel(
        a,
        ".zig-cache/tmp/{s}/venom",
        .{tmp.sub_path},
        0,
    );
    defer a.free(missing);
    const socket = try std.fmt.allocPrint(a, "{s}/venomx.sock", .{missing});
    defer a.free(socket);
    try std.testing.expectEqual(@as(?[]const u8, null), try find(a, socket));
    try std.testing.expectError(error.FileNotFound, proto.os.statAt(c.AT.FDCWD, missing, 0));
}
