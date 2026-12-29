//! Images in a pane on their way to a client: large ones after attach and
//! after an overflow, the cell size they are placed by, and what a slow
//! client costs. The client is a real `PaneStream` on an in-memory wire.

const std = @import("std");
const proto = @import("proto");
const pane_stream = @import("pane_stream");
const PaneStream = pane_stream.PaneStream;
const Vt = @import("vt").Vt;
const wire = @import("../testing/wire.zig");
const Server = wire.Server;
const Wire = wire.Wire;
const s = wire.stream;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

const size: s.Size = .{ .cols = 80, .rows = 24 };
const cell: Vt.CellSize = .{ .width = 10, .height = 20 };
const max_frame = 64 * 1024;
const image_bytes = 8 << 20;

/// An image of 400 by 400 RGB pixels: 480,000 bytes, over seven frames.
const side = 400;

/// Sends an image as programs do, in chunks of 4,096 bytes of base64.
fn sendImage(p: *s.Pane, id: u32, value: u8) !void {
    const pixels: [3072]u8 = @splat(value);
    var text: [4096]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&text, &pixels);
    const total = side * side * 3;
    var buf: [128]u8 = undefined;
    try p.feed(try std.fmt.bufPrint(
        &buf,
        "\x1b_Ga=T,f=24,i={d},s={d},v={d},C=1,q=2,m=1\x1b\\",
        .{ id, side, side },
    ));
    var at: usize = 0;
    while (at < total) : (at += pixels.len) {
        const n: usize = @min(pixels.len, total - at);
        const last = at + n == total;
        try p.feed(if (last) "\x1b_Gm=0;" else "\x1b_Gm=1;");
        try p.feed(text[0 .. n / 3 * 4]);
        try p.feed("\x1b\\");
    }
}

fn client(id: u32, history: u64) !PaneStream {
    var c = try PaneStream.init(a, "p0", id, size, history);
    c.image_bytes = image_bytes;
    c.cell = cell;
    return c;
}

/// The client holds image `id` whole and places it where the server does.
fn expectImage(c: *const PaneStream, p: *s.Pane, id: u32, value: u8) !void {
    const image = (try c.vt.?.image(id)) orelse return error.NoImage;
    try expectEqual(side * side * 3, image.pixels.len);
    try expect(std.mem.allEqual(u8, image.pixels, value));
    const here = try live(c.vt.?);
    defer a.free(here);
    const there = try live(p.vt);
    defer a.free(there);
    try expectEqual(there.len, here.len);
    for (there, here) |x, y| {
        try expectEqual(x.id, y.id);
        try expectEqual(x.row, y.row);
        try expectEqual(x.cols, y.cols);
        try expectEqual(x.rows, y.rows);
    }
}

fn live(vt: Vt) ![]Vt.ImagePlacement {
    const r = vt.rows();
    return vt.imagePlacements(a, r.epoch, r.active);
}

fn imageServer() Server {
    var server = Server.init(a, "venomx/test");
    server.authorize = wire.writer;
    server.image_bytes = image_bytes;
    return server;
}

test "an image larger than a frame arrives after attach, whatever the history" {
    // Rows before the image, and the history the client asks for.
    for ([_]struct { rows: usize, history: u64, alternate: bool = false }{
        .{ .rows = 0, .history = 0 },
        .{ .rows = 0, .history = 10_000 },
        .{ .rows = 500, .history = 0 },
        .{ .rows = 500, .history = 1 },
        .{ .rows = 500, .history = 10_000 },
        .{ .rows = 500, .history = 10_000, .alternate = true },
    }, 0..) |case, i| {
        errdefer std.debug.print("case {d}\n", .{i});
        var server = imageServer();
        defer server.deinit();
        const p = try server.createPane(size);
        try p.vt.setCellSize(cell);
        for (0..case.rows) |_| try p.feed("line\r\n");
        if (case.alternate) try p.feed("\x1b[?1049h");
        try sendImage(p, 1, 0x55);
        var w = try Wire.init(max_frame);
        defer w.deinit(&server);
        var c = try client(1, case.history);
        defer c.deinit();
        try c.attach(null);
        try w.send(&server, &c);
        try w.settle(&server, &.{&c});
        try expectImage(&c, p, 1, 0x55);
        const all = case.history > 1 and !case.alternate;
        const there = p.vt.rows();
        const here = c.vt.?.rows();
        if (all) try expectEqual(there.oldest, here.oldest);
        try expectEqual(there.end, here.end);
    }
}

test "images in history and images not placed come with the whole history" {
    var server = imageServer();
    defer server.deinit();
    const p = try server.createPane(size);
    try p.vt.setCellSize(cell);
    try sendImage(p, 1, 0x11);
    for (0..500) |_| try p.feed("\r\nline");
    try p.feed("\x1b_Ga=t,f=24,i=2,s=1,v=1,q=2;AAAA\x1b\\");
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var c = try client(1, 10_000);
    defer c.deinit();
    try c.attach(null);
    try w.send(&server, &c);
    try w.settle(&server, &.{&c});
    try expectEqual(pane_stream.Backfill.done, c.backfill);
    try expectImage(&c, p, 1, 0x11);
    try expect(try c.vt.?.image(2) != null);
    const r = c.vt.?.rows();
    const top = try c.vt.?.imagePlacements(a, r.epoch, r.oldest);
    defer a.free(top);
    try expectEqual(1, top.len);
}

test "a client with less history has the images of every row it got" {
    var server = imageServer();
    defer server.deinit();
    const p = try server.createPane(size);
    try p.vt.setCellSize(cell);
    const pixels: [40 * 20 * 3]u8 = @splat(0x55);
    var text: [pixels.len / 3 * 4]u8 = undefined;
    _ = std.base64.standard.Encoder.encode(&text, &pixels);
    for (0..1500) |i| {
        var buf: [text.len + 64]u8 = undefined;
        if (i % 60 == 0) try p.feed(try std.fmt.bufPrint(
            &buf,
            "\x1b_Ga=T,f=24,i={d},s=40,v=20,C=1,q=2;{s}\x1b\\",
            .{ i + 1, text },
        ));
        try p.feed("line\r\n");
    }
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    const there = p.vt.rows();
    var fewest: u64 = there.end;
    var most: u64 = 0;
    for ([_]u64{ 0, 100, 300, 500, 800, 1100, 10_000 }, 0..) |history, i| {
        errdefer std.debug.print("history {d}\n", .{history});
        var c = try client(@intCast(2 * i + 1), history);
        defer c.deinit();
        try c.attach(null);
        try w.send(&server, &c);
        try w.settle(&server, &.{&c});
        try expectEqual(pane_stream.Backfill.done, c.backfill);
        const here = c.vt.?.rows();
        try expectEqual(there.end, here.end);
        fewest = @min(fewest, here.end - here.oldest);
        most = @max(most, here.end - here.oldest);
        var top = here.oldest;
        while (top <= here.active) : (top += 1) {
            const want = try p.vt.imagePlacements(a, there.epoch, top);
            defer a.free(want);
            const got = try c.vt.?.imagePlacements(a, here.epoch, top);
            defer a.free(got);
            try expectEqual(want.len, got.len);
            for (want, got) |x, y| {
                try expectEqual(x.id, y.id);
                try expectEqual(x.row, y.row);
            }
        }
        try c.detach();
        try w.send(&server, &c);
    }
    try expect(fewest < most);
    try expectEqual(there.end - there.oldest, most);
}

test "output goes between the pieces of an image, and an overflow brings the image again" {
    var server = imageServer();
    defer server.deinit();
    const p = try server.createPane(size);
    try sendImage(p, 1, 0x22);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var c = try client(1, 10_000);
    defer c.deinit();
    try c.attach(null);
    try w.send(&server, &c);
    try w.until(&server, &.{&c}, &c, .live);
    // Two pieces, then output: the client has it before the image is whole.
    for (0..2) |_| try expect(try w.step(&server, &.{&c}));
    try p.feed("now");
    try expect(try w.step(&server, &.{&c}));
    try expectEqual(p.ring.head, c.offset);
    try expectEqual(null, try c.vt.?.image(1));

    // Far behind, with half the image sent.
    const block: [4096]u8 = @splat('x');
    for (0..p.config.ring_bytes / block.len + 1) |_| try p.feed(&block);
    try p.feed("\x1b[H");
    try sendImage(p, 2, 0x33);
    try w.settle(&server, &.{&c});
    try expect(p.resync_count > 0);
    try expectImage(&c, p, 2, 0x33);
}

test "a resize in the middle of an image has the client ask for it again" {
    var server = imageServer();
    defer server.deinit();
    const p = try server.createPane(size);
    try sendImage(p, 1, 0x44);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var c = try client(1, 0);
    defer c.deinit();
    try c.attach(null);
    try w.send(&server, &c);
    try w.until(&server, &.{&c}, &c, .live);
    try expect(try w.step(&server, &.{&c}));
    try c.viewport(.{ .cols = 100, .rows = 30 });
    try w.send(&server, &c);
    try w.settle(&server, &.{&c});
    try expectEqual(pane_stream.Backfill.aborted, c.backfill);
    try expectEqual(null, try c.vt.?.image(1));

    try c.recoverBackfill(1000);
    try c.recoverBackfill(1000 + pane_stream.backfill_settle_ms);
    try w.send(&server, &c);
    try w.settle(&server, &.{&c});
    try expectEqual(pane_stream.Backfill.done, c.backfill);
    try expectImage(&c, p, 1, 0x44);
}

test "a cell size change reaches every client at its place in the output" {
    var server = imageServer();
    defer server.deinit();
    const p = try server.createPane(size);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var c1 = try client(1, 0);
    defer c1.deinit();
    var c3 = try client(3, 0);
    defer c3.deinit();
    c3.cell = null;
    for ([_]*PaneStream{ &c1, &c3 }) |c| {
        try c.attach(null);
        try w.send(&server, c);
    }
    try w.settle(&server, &.{ &c1, &c3 });
    try sendImage(p, 1, 0x66);
    const epoch = p.vt.rows().epoch;
    try c1.setCell(.{ .width = 20, .height = 40 });
    try w.send(&server, &c1);
    try w.settle(&server, &.{ &c1, &c3 });
    try expectEqual(Vt.CellSize{ .width = 20, .height = 40 }, c3.vt.?.cellSize());
    try expectEqual(epoch, p.vt.rows().epoch);
    // The other client needed no new snapshot for it.
    try expectEqual(1, c3.snap);
    try expectImage(&c3, p, 1, 0x66);
    // A resize carries it as well.
    try c1.viewport(.{ .cols = 100, .rows = 30 });
    try w.send(&server, &c1);
    try w.settle(&server, &.{ &c1, &c3 });
    try expectEqual(Vt.CellSize{ .width = 20, .height = 40 }, c3.vt.?.cellSize());
    try expectEqual(c1.pane_cell, c3.pane_cell);
}

test "a font zoom that outruns the snapshots it asks for ends at the last cell size" {
    var server = imageServer();
    defer server.deinit();
    const p = try server.createPane(size);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var c = try client(1, 100);
    defer c.deinit();
    try c.attach(null);
    try w.send(&server, &c);
    try w.settle(&server, &.{&c});

    // Seven steps at a key repeat of 30 a second, then time to settle.
    var now: i64 = 0;
    for (1..8) |i| {
        const width: u16 = @intCast(10 + i);
        try c.setCell(.{ .width = width, .height = 2 * width });
        try w.send(&server, &c);
        const until = now + if (i < 7) @as(i64, 33) else 1000;
        while (now < until) : (now += 1) {
            while (try w.stepAt(&server, &.{&c}, now)) {}
        }
    }
    try expectEqual(pane_stream.Phase.live, c.phase);
    try expect(!c.discarding);
    try expectEqual(Vt.CellSize{ .width = 17, .height = 34 }, p.vt.cellSize());
}

test "a client that reads nothing costs one snapshot and one frame" {
    var counting: std.testing.FailingAllocator = .init(a, .{});
    var server = Server.init(counting.allocator(), "venomx/test");
    defer server.deinit();
    server.image_bytes = image_bytes;
    const p = try server.createPane(size);
    try p.vt.setCellSize(cell);
    try sendImage(p, 1, 0x77);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var c = try client(1, 10_000);
    defer c.deinit();
    try c.attach(null);
    try w.send(&server, &c);
    // ATTACHED, SNAPSHOT, READY and the first piece; then its socket is full.
    for (0..4) |_| try expect(try w.step(&server, &.{&c}));
    try server.pump(0);
    const held = counting.allocated_bytes - counting.freed_bytes;
    const queued = w.conn.output.items.len;
    const block: [4096]u8 = @splat('x');
    for (0..600) |_| {
        try p.feed(&block);
        try server.pump(0);
    }
    const image = side * side * 3;
    try expect(counting.allocated_bytes - counting.freed_bytes < held + image);
    try expectEqual(queued, w.conn.output.items.len);
}

test "a snapshot due inside a very long sequence waits for its end" {
    var server = imageServer();
    defer server.deinit();
    const p = try server.createPane(size);
    try p.vt.setCellSize(cell);
    // One image in one sequence of over 1 MiB.
    const pixels = 1000 * 400 * 3;
    const text = try a.alloc(u8, pixels / 3 * 4);
    defer a.free(text);
    @memset(text, 'A');
    try p.feed("\x1b_Ga=T,f=24,i=1,s=1000,v=400,C=1,q=2;");
    try p.feed(text);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var c = try client(1, 0);
    defer c.deinit();
    try c.attach(null);
    try w.send(&server, &c);
    try w.settle(&server, &.{&c});
    try expectEqual(pane_stream.Phase.snapshot, c.phase);
    try p.feed("\x1b\\");
    try w.settle(&server, &.{&c});
    try expectEqual(pane_stream.Phase.live, c.phase);
    try expectEqual(pixels, (try c.vt.?.image(1)).?.pixels.len);

    // A program that exited never ends it: say so instead of waiting.
    try p.feed("\x1b_Ga=t,f=24,i=2,s=1000,v=400,q=2;");
    try p.feed(text);
    p.retire();
    var late = try client(3, 0);
    defer late.deinit();
    try late.attach(null);
    try w.send(&server, &late);
    try w.settle(&server, &.{ &c, &late });
    try expectEqual(pane_stream.Phase.closed, late.phase);
}

test "snapshots of one connection wait for room, also behind a pane that floods" {
    var server = imageServer();
    defer server.deinit();
    // Less than one image: a second snapshot with one never fits beside it.
    server.snapshot_budget = 100_000;
    const flooding = try server.createPane(size);
    const quiet = try server.createPane(size);
    const text = try server.createPane(size);
    for ([_]*s.Pane{ flooding, quiet }) |p| {
        try p.vt.setCellSize(cell);
        try sendImage(p, 1, 0x55);
    }
    try text.feed("plain");
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);

    var clients: [6]PaneStream = undefined;
    var views: [clients.len]*PaneStream = undefined;
    for (&clients, &views, 0..) |*c, *view, i| {
        c.* = try client(@intCast(2 * i + 1), 0);
        view.* = c;
        // The last shows a pane with no image, which fits beside a large one.
        const id = if (i == clients.len - 1) text.id else if (i == 0) flooding.id else quiet.id;
        a.free(c.pane);
        c.pane = try a.dupe(u8, id);
    }
    defer for (&clients) |*c| c.deinit();
    for (views) |c| {
        try c.attach(null);
        try w.send(&server, c);
    }

    // Output is pending on the first pane at every turn.
    const image = side * side * 3;
    var text_first = false;
    var tried: usize = 0;
    for (0..2000) |_| {
        try flooding.feed("x");
        _ = try w.step(&server, &views);
        var sum: u64 = 0;
        var largest: u64 = 0;
        var known: usize = 0;
        for (server.attachments.items) |x| {
            sum += x.stream.held();
            largest = @max(largest, x.stream.held());
            if (x.stream.wanted > 0) known += 1;
        }
        // One encode in a turn, whether its snapshot fits or not.
        try expect(known <= tried + 1);
        tried = known;
        try expect(sum - largest <= server.snapshot_budget);
        try expect(largest < 2 * image);
        if (clients[5].phase == .live and clients[4].phase != .live) text_first = true;
    }
    try expect(text_first);
    // The flood has not stopped, and every pane is there.
    for (&clients) |*c| try expectEqual(pane_stream.Phase.live, c.phase);
    try w.settle(&server, &views);
    for (clients[1..5]) |*c| try expectImage(c, quiet, 1, 0x55);
    try expectImage(&clients[0], flooding, 1, 0x55);
    try expectEqual(0, flooding.resync_count + quiet.resync_count);
}

test "attaching in a loop is paced, and a pane not shown before is not held up by it" {
    var server = imageServer();
    defer server.deinit();
    const looped = try server.createPane(size);
    const other = try server.createPane(size);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var shown = try client(1, 0);
    defer shown.deinit();
    a.free(shown.pane);
    shown.pane = try a.dupe(u8, looped.id);
    try shown.attach(null);
    try w.send(&server, &shown);
    try w.settle(&server, &.{&shown});

    // A new stream as soon as the last one is live, for `ms` after `from`.
    const Loop = struct {
        id: u32 = 3,
        fn run(self: *@This(), srv: *Server, link: *Wire, pane: []const u8, from: i64, ms: i64) !usize {
            var c = try client(self.id, 0);
            defer c.deinit();
            a.free(c.pane);
            c.pane = try a.dupe(u8, pane);
            try c.attach(null);
            try link.send(srv, &c);
            var snapshots: usize = 0;
            var now = from;
            while (now < from + ms) {
                if (!try link.stepAt(srv, &.{&c}, now)) now += 1;
                if (c.phase != .live) continue;
                snapshots += 1;
                try c.detach();
                try link.send(srv, &c);
                try c.reattach(self.id + 2);
                self.id += 2;
                try link.send(srv, &c);
            }
            try c.handle(pane_stream.Kind.close, "{}");
            try srv.message(&link.conn, .{ .frame = .{
                .kind = pane_stream.Kind.close,
                .stream = self.id,
                .payload = "{}",
            } });
            self.id += 2;
            return snapshots;
        }
    };
    var loop: Loop = .{};
    // The burst, then a steady rate.
    try expect(try loop.run(&server, &w, looped.id, 1000, 100) > 500);
    const paced = try loop.run(&server, &w, looped.id, 1100, 1000);
    try expect(paced > 100 and paced < 200);
    // The budget is spent: another pane comes at once all the same, and a
    // stream that is live goes on.
    try expect(try loop.run(&server, &w, other.id, 2100, 1) >= 1);
    try looped.feed("still here");
    while (try w.stepAt(&server, &.{&shown}, 2101)) {}
    try expectEqual(looped.ring.head, shown.offset);
}

test "streams that all want snapshots share the connection's limit evenly" {
    var server = imageServer();
    defer server.deinit();
    const p = try server.createPane(size);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var clients: [64]PaneStream = undefined;
    var views: [clients.len]*PaneStream = undefined;
    for (&clients, &views, 0..) |*c, *view, i| {
        c.* = try client(@intCast(2 * i + 1), 0);
        view.* = c;
        a.free(c.pane);
        c.pane = try a.dupe(u8, p.id);
    }
    defer for (&clients) |*c| c.deinit();
    for (views) |c| {
        try c.attach(null);
        try w.send(&server, c);
    }

    // Output goes to the first at every turn, and each other asks again as
    // soon as it is live. The burst is gone after 6 s.
    var asked: [clients.len]usize = @splat(0);
    var now: i64 = 1000;
    while (now < 12_000) {
        if (now >= 8000 and now < 8010) asked = @splat(0);
        for (0..20) |_| {
            try p.feed("x");
            _ = try w.stepAt(&server, &views, now);
        }
        now += 10;
        for (views[1..], asked[1..]) |c, *n| {
            if (c.phase != .live or c.discarding) continue;
            try c.requestResync(.gap);
            try w.send(&server, c);
            n.* += 1;
        }
    }
    const least = std.mem.min(usize, asked[1..]);
    const most = std.mem.max(usize, asked[1..]);
    errdefer std.debug.print("least {d}, most {d}\n", .{ least, most });
    // 160 each second for 63 streams, over 4 s: 10 each.
    try expect(least >= 8 and most <= 12);
}

test "a connection has a limit of open streams, and a closed one makes room" {
    var server = imageServer();
    defer server.deinit();
    server.max_streams = 2;
    _ = try server.createPane(size);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var clients: [4]PaneStream = undefined;
    for (&clients, 0..) |*c, i| c.* = try client(@intCast(2 * i + 1), 0);
    defer for (&clients) |*c| c.deinit();
    const views = [_]*PaneStream{ &clients[0], &clients[1], &clients[2], &clients[3] };
    for (views[0..3]) |c| {
        try c.attach(null);
        try w.send(&server, c);
    }
    try w.settle(&server, &views);
    try expectEqual(pane_stream.Phase.live, clients[0].phase);
    try expectEqual(pane_stream.Phase.live, clients[1].phase);
    try expectEqual(pane_stream.Phase.closed, clients[2].phase);
    try std.testing.expectEqualStrings("conflict.stream_limit", clients[2].closed.?);

    try clients[0].detach();
    try w.send(&server, &clients[0]);
    try clients[3].attach(null);
    try w.send(&server, &clients[3]);
    try w.settle(&server, &views);
    try expectEqual(pane_stream.Phase.live, clients[3].phase);
}

const query = "\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\";

/// Whether a program in `p` that asks for the graphics protocol hears yes.
fn answered(server: *Server, p: *s.Pane) !bool {
    try server.pump(0);
    p.input.clearRetainingCapacity();
    try p.feed(query);
    defer p.input.clearRetainingCapacity();
    if (p.input.items.len == 0) return false;
    try std.testing.expectEqualStrings("\x1b_Gi=31;OK\x1b\\", p.input.items);
    return true;
}

test "programs hear of images while a client shows them; the last to leave decides" {
    var server = imageServer();
    defer server.deinit();
    const shown = try server.createPane(size);
    const hidden = try server.createPane(size);
    try expect(!try answered(&server, shown));

    var w1 = try Wire.init(max_frame);
    var c1 = try client(1, 0);
    defer c1.deinit();
    {
        errdefer w1.deinit(&server);
        try c1.attach(null);
        try w1.send(&server, &c1);
        try w1.settle(&server, &.{&c1});
        try expect(!try answered(&server, shown));
        // The host answered after the attach: no snapshot for it.
        try c1.setImages(true);
        try w1.send(&server, &c1);
        try expectEqual(0, c1.resyncs);
        try expect(try answered(&server, shown));
        try expect(try answered(&server, hidden));
    }

    // A second client without images takes nothing away.
    var w2 = try Wire.init(max_frame);
    var c2 = try client(1, 0);
    defer c2.deinit();
    {
        errdefer w2.deinit(&server);
        try c2.attach(null);
        try w2.send(&server, &c2);
        try w2.settle(&server, &.{&c2});
        try expect(try answered(&server, shown));
    }
    w1.deinit(&server);
    try expect(!try answered(&server, shown));
    w2.deinit(&server);
    try expect(!try answered(&server, shown));

    // One that shows them and leaves: yes stays, for the next.
    var w3 = try Wire.init(max_frame);
    var c3 = try client(1, 0);
    defer c3.deinit();
    c3.images = true;
    {
        errdefer w3.deinit(&server);
        try c3.attach(null);
        try w3.send(&server, &c3);
    }
    w3.deinit(&server);
    try expect(try answered(&server, shown));
}

test "a client that only watches says it shows images with a resync" {
    var server = imageServer();
    server.authorize = wire.reader;
    defer server.deinit();
    const p = try server.createPane(size);
    var w = try Wire.init(max_frame);
    defer w.deinit(&server);
    var c = try client(1, 0);
    defer c.deinit();
    try c.attach(null);
    try w.send(&server, &c);
    try w.settle(&server, &.{&c});
    try c.setImages(true);
    try w.send(&server, &c);
    try expect(!try answered(&server, p));
    try c.requestResync(.cell);
    try w.send(&server, &c);
    try expect(try answered(&server, p));
}

test "a changed image limit reaches open panes: off deletes and answers nothing" {
    var server = imageServer();
    defer server.deinit();
    server.images_shown = true;
    const p = try server.createPane(size);
    try p.vt.setCellSize(cell);
    try sendImage(p, 1, 0x55);
    try expect(try p.vt.image(1) != null);
    server.image_bytes = 0;
    try expect(!try answered(&server, p));
    try expectEqual(null, try p.vt.image(1));
    server.image_bytes = image_bytes;
    try expect(try answered(&server, p));
}

test "a screen shows images with a host that can, 24-bit colour and the setting" {
    const harness = @import("../testing/harness.zig");
    var scene = try harness.Scene.init(100, 32);
    defer scene.deinit();
    const app = &scene.screen.app;
    try expect(app.panes.items.len > 0);
    const view = app.panes.items[0];
    view.stream.vt = try Vt.init(a, .{ .cols = 80, .rows = 24, .image_bytes = app.images.limit() });
    const vt = view.stream.vt.?;
    const dot = "\x1b_Ga=t,f=24,i=1,s=1,v=1,q=2;AAAA\x1b\\";
    for ([_]struct { host: bool, depth: @TypeOf(app.chrome.mode), show: bool, on: bool }{
        .{ .host = true, .depth = .truecolor, .show = true, .on = true },
        .{ .host = false, .depth = .truecolor, .show = true, .on = false },
        .{ .host = true, .depth = .ansi256, .show = true, .on = false },
        .{ .host = true, .depth = .truecolor, .show = false, .on = false },
    }) |case| {
        app.host_images = case.host;
        app.chrome.mode = case.depth;
        app.images.show = case.show;
        try app.syncImages();
        try expectEqual(case.on, view.stream.images);
        // Only the setting decides what the emulator keeps.
        try vt.feed(dot);
        try expectEqual(case.show, try vt.image(1) != null);
    }
}
