//! One in-memory binary connection between the real pane stream server and
//! screen-side pane streams, for the attach tests: the server, its frame
//! types, the grant callbacks and the pump that carries frames both ways.
//! Screen tests reach the stream server here, not in `stream/`. No tests.

const std = @import("std");
const proto = @import("proto");
const stream_capability = @import("../core/root.zig").version.stream_capability;
const pane_stream = @import("pane_stream");
const PaneStream = pane_stream.PaneStream;
const a = std.testing.allocator;

/// The pane stream's frame kinds, panes and grants.
pub const stream = @import("../stream/root.zig").stream;
pub const Server = @import("../stream/root.zig").server.Server;
const s = stream;

pub fn reader(_: ?*anyopaque, _: *const proto.Connection, _: []const u8) s.Grants {
    return .{ .read = true };
}

pub fn writer(_: ?*anyopaque, _: *const proto.Connection, _: []const u8) s.Grants {
    return .{ .read = true, .write = true };
}

/// One client connection to the in-process server.
pub const Wire = struct {
    conn: proto.Connection,

    pub fn init(max_frame: u32) !Wire {
        var conn = proto.Connection.init(a, -1);
        conn.protocol = .binary;
        conn.ready = true;
        conn.max_frame = max_frame;
        try conn.caps.append(a, stream_capability);
        return .{ .conn = conn };
    }

    pub fn deinit(self: *Wire, server: *Server) void {
        server.closed(&self.conn);
        self.conn.deinit();
    }

    pub fn send(self: *Wire, server: *Server, c: *PaneStream) !void {
        for (c.outbox.items) |o| {
            defer o.deinit(a);
            try server.message(
                &self.conn,
                .{ .frame = .{ .kind = o.kind, .stream = c.id, .payload = o.payload } },
            );
        }
        c.outbox.clearRetainingCapacity();
    }

    /// One server pump; delivers its frames. Returns false when idle.
    pub fn step(self: *Wire, server: *Server, clients: []const *PaneStream) !bool {
        return self.stepAt(server, clients, 0);
    }

    /// `step` at the time `now`, in milliseconds.
    pub fn stepAt(
        self: *Wire,
        server: *Server,
        clients: []const *PaneStream,
        now: i64,
    ) !bool {
        try server.pump(now);
        const out = self.conn.output.items;
        if (out.len == 0) return false;
        var at: usize = 0;
        while (at < out.len) {
            const kind = std.mem.readInt(u16, out[at..][0..2], .big);
            const id = std.mem.readInt(u32, out[at + 2 ..][0..4], .big);
            const len = std.mem.readInt(u32, out[at + 6 ..][0..4], .big);
            const payload = out[at + 10 ..][0..len];
            for (clients) |c| if (c.id == id) try c.handle(kind, payload);
            at += 10 + len;
        }
        self.conn.output.clearRetainingCapacity();
        self.conn.sent = 0;
        for (clients) |c| try self.send(server, c);
        return true;
    }

    pub fn settle(self: *Wire, server: *Server, clients: []const *PaneStream) !void {
        for (0..100000) |_| if (!try self.step(server, clients)) return;
        return error.NeverIdle;
    }

    pub fn until(
        self: *Wire,
        server: *Server,
        clients: []const *PaneStream,
        c: *const PaneStream,
        phase: pane_stream.Phase,
    ) !void {
        for (0..100000) |_| {
            if (c.phase == phase) return;
            if (!try self.step(server, clients)) break;
        }
        return error.NeverReached;
    }
};
