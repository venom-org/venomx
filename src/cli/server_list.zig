//! `server list`: the servers running in the runtime directory. The client
//! finds their sockets and asks each server about itself; a socket nobody
//! listens on (a crashed server's) is left out.

const std = @import("std");
const cli = @import("cli");
const proto = @import("proto");
const xdg = @import("xdg");
const core = @import("../core/root.zig");
const server_name = core.server_name;
const Value = std.json.Value;

/// How long one server may take to answer.
const wait_ms = 2000;

/// One row; without the optional fields the server answers, but not this
/// caller or not `server.get`.
const Row = struct {
    name: []const u8,
    socket: []const u8,
    sessions: ?i64 = null,
    config: ?[]const u8 = null,
};

/// `environ` authorizes the calls: the caller's token, else the owner's.
pub fn call(
    gpa: std.mem.Allocator,
    io: std.Io,
    environ: std.process.Environ,
    a: std.mem.Allocator,
) !cli.Local.Outcome {
    const own = xdg.serverSocket(
        a,
        server_name.default,
        server_name.default,
        .{ .environ = environ, .uid = std.c.getuid() },
    ) catch |err| return err;
    const dir = std.fs.path.dirname(own).?;
    var rows: std.ArrayList(Row) = .empty;
    for (try names(a, io, dir)) |name| {
        const socket = try std.fmt.allocPrint(a, "{s}/{s}{s}", .{ dir, name, server_name.suffix });
        var row: Row = .{ .name = name, .socket = socket };
        ask(gpa, a, environ, &row) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.NotRunning, error.ConnectFailed, error.Disconnected => continue,
            else => {},
        };
        try rows.append(a, row);
    }
    const text = try std.json.Stringify.valueAlloc(
        a,
        .{ .servers = rows.items },
        .{ .emit_null_optional_fields = false },
    );
    return .{ .result = try std.json.parseFromSliceLeaky(Value, a, text, .{}) };
}

/// The server names of the sockets in `dir`, the default server first, then
/// by name.
fn names(a: std.mem.Allocator, io: std.Io, dir: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var handle = std.Io.Dir.cwd().openDir(io, dir, .{ .iterate = true }) catch return out.items;
    defer handle.close(io);
    var it = handle.iterate();
    while (it.next(io) catch null) |entry|
        if (server_name.fromFile(entry.name)) |name| try out.append(a, try a.dupe(u8, name));
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            const first = std.mem.eql(u8, x, server_name.default);
            if (first or std.mem.eql(u8, y, server_name.default)) return first;
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return out.items;
}

fn ask(
    gpa: std.mem.Allocator,
    a: std.mem.Allocator,
    environ: std.process.Environ,
    row: *Row,
) !void {
    var client = try proto.Client.init(gpa, .{
        .tool = server_name.default,
        .path = .{ .socket = row.socket, .environ = environ },
        .protocol = .ndjson,
        .hello = .{
            .identity = .{ .name = "venomx-server-list", .version = core.version.version },
            .caps = &.{},
        },
    });
    defer client.deinit();
    try client.waitHello(.{ .timeout_ms = wait_ms });
    var response = try client.call(1, "server.get", struct {}{}, .{ .timeout_ms = wait_ms });
    defer response.deinit();
    if (response.body != .ok or response.body.ok != .object) return;
    const got = response.body.ok.object;
    if (got.get("sessions")) |v| if (v == .integer) {
        row.sessions = v.integer;
    };
    if (got.get("config")) |v| if (v == .string) {
        row.config = try a.dupe(u8, v.string);
    };
}

/// The table a person reads: name, sessions and config file per server.
pub fn writeTable(w: *std.Io.Writer, result: Value, home: ?[]const u8) !void {
    const servers = result.object.get("servers").?.array.items;
    if (servers.len == 0) return w.writeAll("no venomx server is running\n");
    var width: usize = "NAME".len;
    for (servers) |s| width = @max(width, s.object.get("name").?.string.len);
    try cell(w, "NAME", width);
    try w.writeAll("  SESSIONS  CONFIG\n");
    for (servers) |s| {
        try cell(w, s.object.get("name").?.string, width);
        var buf: [20]u8 = undefined;
        const count = if (s.object.get("sessions")) |v|
            std.fmt.bufPrint(&buf, "{d}", .{v.integer}) catch unreachable
        else
            "?";
        try w.writeAll("  ");
        try cell(w, count, "SESSIONS".len);
        const config = if (s.object.get("config")) |v| v.string else "?";
        const short = if (home) |h|
            h.len > 1 and std.mem.startsWith(u8, config, h) and
                config.len > h.len and config[h.len] == '/'
        else
            false;
        if (short)
            try w.print("  ~{s}\n", .{config[home.?.len..]})
        else
            try w.print("  {s}\n", .{config});
    }
}

fn cell(w: *std.Io.Writer, text: []const u8, width: usize) !void {
    try w.writeAll(text);
    try w.splatByteAll(' ', width - @min(width, text.len));
}

test "the table lines up and shortens the home directory" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const parsed = try std.json.parseFromSliceLeaky(Value, arena.allocator(),
        \\{"servers":[{"name":"venomx","socket":"/s","sessions":12,"config":"/home/u/c.json"},
        \\{"name":"w","socket":"/w"}]}
    , .{});
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    try writeTable(&out.writer, parsed, "/home/u");
    try t.expectEqualStrings(
        "NAME    SESSIONS  CONFIG\nvenomx  12        ~/c.json\nw       ?         ?\n",
        out.written(),
    );
}
