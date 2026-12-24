//! Session variables: set and unset with `session.env`, given to every pane
//! later started in the session under the start call's own `env`, refused
//! when they look like credentials, and never shown by value.

const std = @import("std");
const builtin = @import("builtin");
const harness = @import("../testing/root.zig").harness;
const g = @import("proto").grants;

const a = std.testing.allocator;
const expect = std.testing.expect;
const Daemon = harness.Daemon;

/// A value no reply, event or error may carry.
const canary = "canary-5b1f0e";

/// The environment process `pid` was started with (caller frees). Between
/// its fork and its exec a child still shows this process's own one, or
/// none, so those are waited out.
fn environOf(pid: std.c.pid_t) ![]u8 {
    const own = try readEnviron(std.c.getpid());
    defer a.free(own);
    for (0..5000) |_| {
        const environ = try readEnviron(pid);
        if (environ.len > 0 and !std.mem.eql(u8, environ, own)) return environ;
        a.free(environ);
        _ = std.c.poll(&[0]std.c.pollfd{}, 0, 1);
    }
    return error.TestUnexpectedResult;
}

/// `/proc/<pid>/environ` as it is now (caller frees). A /proc file reports
/// no size, so it is read until its end.
fn readEnviron(pid: std.c.pid_t) ![]u8 {
    var path_buf: [32]u8 = undefined;
    const path = try std.fmt.bufPrintSentinel(&path_buf, "/proc/{d}/environ", .{pid}, 0);
    const fd = std.c.open(path, .{});
    if (fd < 0) return error.TestUnexpectedResult;
    defer _ = std.c.close(fd);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = std.c.read(fd, &buf, buf.len);
        if (n < 0) return error.TestUnexpectedResult;
        if (n == 0) break;
        try out.appendSlice(a, buf[0..@intCast(n)]);
    }
    return out.toOwnedSlice(a);
}

/// The environment of the pane started last (caller frees).
fn lastPaneEnviron(d: *Daemon) ![]u8 {
    const panes = d.product.panes.items;
    return environOf(panes[panes.len - 1].pane.pty.?.pid);
}

/// Whether `environ` (NUL-separated) holds exactly `entry`.
fn has(environ: []const u8, entry: []const u8) bool {
    var it = std.mem.splitScalar(u8, environ, 0);
    while (it.next()) |e| if (std.mem.eql(u8, e, entry)) return true;
    return false;
}

/// Whether `environ` sets `name` at all.
fn sets(environ: []const u8, comptime name: []const u8) bool {
    var it = std.mem.splitScalar(u8, environ, 0);
    while (it.next()) |e| if (std.mem.startsWith(u8, e, name ++ "=")) return true;
    return false;
}

fn expectLast(d: *Daemon, comptime entry: ?[]const u8, comptime name: []const u8) !void {
    const environ = try lastPaneEnviron(d);
    defer a.free(environ);
    if (entry) |e| try expect(has(environ, e)) else try expect(!sets(environ, name));
}

/// Sessions s0 and s1; s0 has a pane p0 started before any variable is set.
fn twoSessions() !*Daemon {
    const d = try Daemon.create();
    errdefer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"lane\"}");
    try d.ok(&d.owner, "session.create", "{\"name\":\"other\"}");
    try d.ok(&d.owner, "workspace.create", "{\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}");
    return d;
}

test "every pane started in a session gets its variables, under the call's own env" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const d = try twoSessions();
    defer d.destroy();
    try d.ok(
        &d.owner,
        "session.env",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"LANE\",\"value\":\"pay\"}," ++
            "{\"name\":\"HOME_DIR\",\"value\":\"" ++ canary ++ "\"}]}",
    );

    const starts = [_]struct { verb: []const u8, params: []const u8 }{
        .{ .verb = "pane.open", .params = "{\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}" },
        // What the screen's new-pane keys send.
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
    for (starts) |x| {
        try d.ok(&d.owner, x.verb, x.params);
        try expectLast(d, "LANE=pay", "LANE");
        try expectLast(d, "HOME_DIR=" ++ canary, "HOME_DIR");
    }

    // The call's env and env_unset win.
    try d.ok(
        &d.owner,
        "pane.open",
        "{\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]," ++
            "\"env\":[{\"name\":\"LANE\",\"value\":\"mine\"}],\"env_unset\":[\"HOME_DIR\"]}",
    );
    try expectLast(d, "LANE=mine", "LANE");
    try expectLast(d, null, "HOME_DIR");
    // Another session's panes get none.
    try d.ok(&d.owner, "pane.open", "{\"session\":\"s1\",\"argv\":[\"sleep\",\"30\"]}");
    try expectLast(d, null, "LANE");
    // A pane started before keeps its environment.
    const before = try environOf(d.product.pane("p0").?.pane.pty.?.pid);
    defer a.free(before);
    try expect(!sets(before, "LANE"));
    // Unset: later panes no longer get it.
    try d.ok(&d.owner, "session.env", "{\"session\":\"s0\",\"env_unset\":[\"LANE\"]}");
    try d.ok(&d.owner, "pane.open", "{\"session\":\"s0\",\"argv\":[\"sleep\",\"30\"]}");
    try expectLast(d, null, "LANE");
    try expectLast(d, "HOME_DIR=" ++ canary, "HOME_DIR");
}

test "session.env shows names only, refuses credentials and keeps at most 64" {
    const d = try twoSessions();
    defer d.destroy();
    const events_before = d.events.entries.items.len;
    var set = try harness.okValue(
        d,
        &d.owner,
        "session.env",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"LANE\",\"value\":\"" ++ canary ++ "\"}]}",
    );
    defer set.deinit();
    const names = set.value.object.get("ok").?.object.get("env_names").?.array.items;
    try std.testing.expectEqual(@as(usize, 1), names.len);
    try std.testing.expectEqualStrings("LANE", names[0].string);
    try expect(std.mem.indexOf(u8, d.owner.output.items, canary) == null);
    var got = try harness.okValue(d, &d.owner, "session.get", "{\"session\":\"s0\"}");
    defer got.deinit();
    try expect(std.mem.indexOf(u8, d.owner.output.items, "\"env_names\":[\"LANE\"]") != null);
    try expect(std.mem.indexOf(u8, d.owner.output.items, canary) == null);
    // One event, with the name and no value; the same request again changes nothing.
    try std.testing.expectEqual(events_before + 1, d.events.entries.items.len);
    const event = d.events.entries.items[events_before].bytes;
    try expect(std.mem.indexOf(u8, event, "session.env_changed") != null);
    try expect(std.mem.indexOf(u8, event, canary) == null);
    try d.ok(
        &d.owner,
        "session.env",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"LANE\",\"value\":\"" ++ canary ++ "\"}]}",
    );
    try std.testing.expectEqual(events_before + 1, d.events.entries.items.len);

    const fake = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ";
    const refused = [_][]const u8{
        "{\"session\":\"s0\",\"env\":[{\"name\":\"GH_TOKEN\",\"value\":\"" ++ canary ++ "\"}]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"VENOM_PRINCIPAL\",\"value\":\"g7\"}]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"N\",\"value\":\"vnt1.venom.g7." ++ fake ++
            "\"}]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"VENOMX_PANE\",\"value\":\"p9\"}]}",
        "{\"session\":\"s0\",\"env_unset\":[\"1X\"]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"PATH\",\"value\":\"/tmp/evil\"}]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"LD_PRELOAD\",\"value\":\"/x.so\"}]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"GIT_SSH_COMMAND\",\"value\":\"x\"}]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"NODE_OPTIONS\",\"value\":\"-r /x.js\"}]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"PYTHONSTARTUP\",\"value\":\"/x.py\"}]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"GIT_ASKPASS\",\"value\":\"/x\"}]}",
        "{\"session\":\"s0\",\"env\":[{\"name\":\"BASH_FUNC_ls\",\"value\":\"x\"}]}",
    };
    for (refused) |params| {
        try d.expectCode(&d.owner, "session.env", params, "invalid_params.env");
        try expect(std.mem.indexOf(u8, d.owner.output.items, canary) == null);
    }

    // 64 at most on a session.
    var many: std.ArrayList(u8) = .empty;
    defer many.deinit(a);
    try many.appendSlice(a, "{\"session\":\"s1\",\"env\":[");
    for (0..65) |i| try many.print(a, "{s}{{\"name\":\"V{d}\",\"value\":\"\"}}", .{
        if (i == 0) "" else ",",
        i,
    });
    try many.appendSlice(a, "]}");
    try d.expectCode(&d.owner, "session.env", many.items, "invalid_params.env");
    try std.testing.expectEqual(events_before + 1, d.events.entries.items.len);
}

test "session.env needs write and spawn on the session" {
    const d = try twoSessions();
    defer d.destroy();
    try d.registry.setPolicy(.{ .isolation = true });
    const params = "{\"session\":\"s0\",\"env\":[{\"name\":\"LANE\",\"value\":\"x\"}]}";
    const cases = [_]struct { grants: []const g.Grant, want: []const u8 }{
        .{ .grants = &.{.{ .right = .write, .scope = "session:s0" }}, .want = "denied.spawn" },
        .{ .grants = &.{.{ .right = .spawn, .scope = "session:s0" }}, .want = "denied.write" },
        .{
            .grants = &.{
                .{ .right = .write, .scope = "session:s0" },
                .{ .right = .spawn, .scope = "session:s0" },
            },
            .want = "ok",
        },
    };
    for (cases) |x| {
        var conn = d.connection(try d.principal(x.grants, null));
        defer conn.deinit();
        try d.expectCode(&conn, "session.env", params, x.want);
    }
}
