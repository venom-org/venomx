//! Images drawn by a screen: each inside its own pane and under whatever
//! covers the pane, and what a screen asks of the server when its settings
//! or its terminal change. How images reach a screen is in
//! `pane_image_tests.zig`.

const std = @import("std");
const term = @import("venom-term");
const Vt = @import("vt").Vt;
const app_mod = @import("app.zig");
const App = app_mod.App;
const PaneView = app_mod.PaneView;
const Rect = @import("../core/root.zig").geometry.Rect;
const surface_frame = @import("surface_frame.zig");
const raw_filter = @import("host/root.zig").raw_filter;
const harness = @import("../testing/harness.zig");
const wire = @import("../testing/wire.zig");
const Server = wire.Server;
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;

/// Image 1, one pixel, over 200 by 100 cells: more than any pane here has.
const big = "\x1b_Ga=T,f=24,i=1,s=1,v=1,c=200,r=100,C=1,q=2;AAAA\x1b\\";

fn inside(r: Rect, x: usize, y: usize) bool {
    return x >= r.x and x < r.x + r.width and y >= r.y and y < r.y + r.height;
}

/// Pane `id`, live at the size it has on the screen, after `output`.
fn live(app: *App, id: []const u8, output: []const u8) !*PaneView {
    const p = app.pane(id).?;
    p.stream.vt = try Vt.init(a, .{
        .cols = p.rect.width,
        .rows = p.rect.height,
        .image_bytes = app.images.limit(),
        .cell = .{ .width = 10, .height = 20 },
    });
    p.stream.phase = .live;
    p.stream.writer = true;
    try p.stream.vt.?.feed(output);
    return p;
}

/// A screen on a terminal that shows images, and its drawing.
const Shown = struct {
    scene: harness.Scene,
    surface: term.Surface,
    env: std.process.Environ.Map,
    out: std.Io.Writer.Allocating,

    fn init(s: *Shown) !void {
        s.scene = try .init(100, 32);
        errdefer s.scene.deinit();
        const app = &s.scene.screen.app;
        app.chrome.mode = .truecolor;
        app.setHostImages(true);
        s.surface = try .init(a, 100, 32);
        s.env = .init(a);
        s.out = .init(a);
    }

    fn deinit(s: *Shown) void {
        s.surface.deinit(&s.out.writer);
        s.out.deinit();
        s.env.deinit();
        s.scene.deinit();
    }

    /// One frame; returns what the terminal gets.
    fn frame(s: *Shown) ![]const u8 {
        s.out.clearRetainingCapacity();
        try s.scene.screen.app.render(&s.surface);
        try s.surface.present(std.testing.io, &s.env, &s.out.writer);
        return s.out.written();
    }

    fn image(s: *const Shown, x: usize, y: usize) ?u32 {
        const cell = s.surface.get(@intCast(x), @intCast(y)).?;
        return if (cell.image) |i| i.id else null;
    }
};

test "an image is clipped to its pane, and two panes may use one id" {
    var s: Shown = undefined;
    try s.init();
    defer s.deinit();
    const app = &s.scene.screen.app;
    const left = try live(app, "p0", big);
    const right = try live(app, "p1", big);
    _ = try s.frame();
    const ids = [_]u32{
        s.image(left.rect.x, left.rect.y).?,
        s.image(right.rect.x, right.rect.y).?,
    };
    try expect(ids[0] != ids[1]);
    for (0..32) |y| for (0..100) |x| {
        const want: ?u32 = if (inside(left.rect, x, y))
            ids[0]
        else if (inside(right.rect, x, y))
            ids[1]
        else
            null;
        try expectEqual(want, s.image(x, y));
    };
}

test "a float, a popup, a drawer and a toast cover an image, and nothing recolours it" {
    const Cover = enum { float, popup, drawer, toast };
    for (std.enums.values(Cover)) |cover| {
        var s: Shown = undefined;
        try s.init();
        defer s.deinit();
        const app = &s.scene.screen.app;
        _ = try live(app, "p0", big);
        _ = try live(app, "p1", big);
        var buf: [512]u8 = undefined;
        try app.control(switch (cover) {
            .toast => "{\"id\":2,\"item\":{\"type\":\"notify.posted\",\"data\":{\"id\":\"n1\"," ++
                "\"summary\":\"hi\",\"toast\":true,\"style\":\"info\"}}}",
            else => try std.fmt.bufPrint(
                &buf,
                "{{\"id\":2,\"item\":{{\"type\":\"pane.created\",\"data\":{{\"pane\":\"p9\"," ++
                    "\"session\":\"s0\",\"layer\":\"{t}\",{s}" ++
                    "\"float\":{{\"width\":\"24\",\"height\":\"40%\",\"anchor\":\"left\"," ++
                    "\"border\":\"rounded\",\"x\":0,\"y\":0,\"min_cols\":1," ++
                    "\"min_rows\":1,\"z\":1}}}}}}}}",
                .{ cover, if (cover == .drawer)
                    "\"drawer\":{\"slot\":\"left\",\"session\":\"s0\",\"overlaid\":true},"
                else
                    "\"workspace\":\"w0\",\"anchor\":\"p0\"," },
            ),
        });
        if (cover == .drawer) {
            app.overlay("p9").?.shown = true;
            try app.reconcile();
        }
        const upload = try s.frame();
        const covers: Rect = switch (cover) {
            .toast => blk: {
                const hit = app.toasts.hits[0];
                break :blk .{
                    .x = hit.x,
                    .y = hit.y,
                    .width = hit.layout.width,
                    .height = hit.layout.height,
                };
            },
            else => app.overlay("p9").?.outer,
        };
        try expect(covers.width > 0 and covers.height > 0);
        var seen: usize = 0;
        for (0..32) |y| for (0..100) |x| if (s.image(x, y)) |id| {
            try expect(!inside(covers, x, y));
            // What the terminal gets still has the image's id for a colour.
            try expect(s.surface.images.has(id));
            seen += 1;
        };
        try expect(seen > 0);
        var ids: [24]u8 = undefined;
        const id = s.image(99 - 3, 20) orelse s.image(99 - 3, 5).?;
        const colour = try std.fmt.bufPrint(
            &ids,
            "{d}:{d}:{d}",
            .{ id >> 16, id >> 8 & 0xff, id & 0xff },
        );
        try expect(std.mem.indexOf(u8, upload, colour) != null);
    }
}

test "a patched frame has the images of a full one, and a deleted image leaves the terminal" {
    var s: Shown = undefined;
    try s.init();
    defer s.deinit();
    const app = &s.scene.screen.app;
    const p = try live(app, "p0", "\x1b[3;4H\x1b_Ga=T,f=24,i=1,s=1,v=1,c=6,r=4,q=2;AAAA\x1b\\");
    _ = try live(app, "p1", "");
    try expect(std.mem.indexOf(u8, try s.frame(), "a=t") != null);
    const vt = p.stream.vt.?;
    const steps = [_][]const u8{
        "\x1b[4;5Hx",
        "\x1b[1;1H\x1b_Ga=p,i=1,c=3,r=2,q=2\x1b\\",
        "\x1b[99;1H\n\n\n",
        "\x1b_Ga=d,d=I,i=1,q=2\x1b\\",
    };
    for (steps, 0..) |step, i| {
        try vt.feed(step);
        p.damaged = true;
        app.pane_damage = true;
        const wrote = try s.frame();
        try expect(std.mem.indexOf(u8, wrote, "a=t") == null);
        try expectEqual(i == steps.len - 1, std.mem.indexOf(u8, wrote, "a=d") != null);
        var full = try term.Surface.init(a, 100, 32);
        defer full.deinit(&s.out.writer);
        try full.setImages(true);
        try app.render(&full);
        for (0..32) |y| for (0..100) |x| {
            const want = full.get(@intCast(x), @intCast(y)).?.image != null;
            try expectEqual(want, s.image(x, y) != null);
        };
    }
}

test "a scrolled-back view shows the image of its rows" {
    var s: Shown = undefined;
    try s.init();
    defer s.deinit();
    const app = &s.scene.screen.app;
    const p = try live(app, "p0", "\x1b_Ga=T,f=24,i=1,s=1,v=1,c=6,r=4,q=2;AAAA\x1b\\");
    for (0..60) |_| try p.stream.vt.?.feed("\r\n");
    _ = try s.frame();
    try expectEqual(null, s.image(p.rect.x, p.rect.y));
    try expect(p.scrollBy(-1000));
    app.dirty = true;
    _ = try s.frame();
    try expect(s.image(p.rect.x, p.rect.y + 3) != null);
    try expectEqual(null, s.image(p.rect.x, p.rect.y + 4));
}

test "copying an image gives spaces, and its text where images are not shown" {
    var s: Shown = undefined;
    try s.init();
    defer s.deinit();
    const app = &s.scene.screen.app;
    const p = try live(
        app,
        "p0",
        "abcdef\x1b[1;2H\x1b_Ga=T,f=24,i=1,s=1,v=1,c=2,r=1,C=1,q=2;AAAA\x1b\\" ++
            "\x1b[2;1Hx\u{10EEEE}\u{0305}\u{0305}y",
    );
    const rows = p.stream.vt.?.rows();
    p.selection = .{
        .epoch = rows.epoch,
        .anchor = .{ .row = rows.active, .col = 0 },
        .head = .{ .row = rows.active + 1, .col = 10 },
    };
    for ([_]bool{ true, false }) |shown| {
        p.stream.images = shown;
        const text = (try p.selectionText(a)).?;
        defer a.free(text);
        try std.testing.expectEqualStrings(
            if (shown) "a  def\nx y" else "abcdef\nx y",
            text,
        );
    }
}

test "copying text below an image, or from the history above it, loses none" {
    var s: Shown = undefined;
    try s.init();
    defer s.deinit();
    const app = &s.scene.screen.app;
    const image = "\x1b_Ga=T,f=24,i=1,s=1,v=1,c=4,r=2,C=1,q=2;AAAA\x1b\\";
    const p = try live(app, "p0", "above\r\n" ++ image ++ "covered\r\ncovered\r\nbelow");
    const vt = p.stream.vt.?;
    const Case = struct { from: u64, to: u64, text: []const u8 };
    for ([_]Case{
        .{ .from = 0, .to = 1, .text = "above\n    red" },
        .{ .from = 1, .to = 3, .text = "    red\n    red\nbelow" },
        .{ .from = 2, .to = 3, .text = "    red\nbelow" },
        .{ .from = 3, .to = 3, .text = "below" },
    }) |case| {
        // On the live screen, then with its first two rows in the history.
        for ([_]usize{ 0, 2 }) |scrolled| {
            const oldest = vt.rows().oldest;
            const extra = vt.rows().active - oldest;
            if (scrolled > extra) {
                try vt.feed("\x1b[99;1H");
                for (0..scrolled) |_| try vt.feed("\n");
            }
            p.selection = .{
                .epoch = vt.rows().epoch,
                .anchor = .{ .row = oldest + case.from, .col = 0 },
                .head = .{ .row = oldest + case.to, .col = 20 },
            };
            p.stream.images = true;
            const text = (try p.selectionText(a)).?;
            defer a.free(text);
            try std.testing.expectEqualStrings(case.text, text);
        }
    }
}

test "a pane with more rows than its place shows an image at its rows" {
    var s: Shown = undefined;
    try s.init();
    defer s.deinit();
    const app = &s.scene.screen.app;
    const p = try live(app, "p0", "");
    const place = p.rect;
    const vt = p.stream.vt.?;
    try vt.resize(place.width, place.height + 6);
    // Text with an image right below it, at the end of what the pane shows.
    var buf: [128]u8 = undefined;
    try vt.feed(try std.fmt.bufPrint(&buf, "\x1b[{d};1Hmark\r\n{s}\x1b[99;1H", .{
        place.height,
        "\x1b_Ga=T,f=24,i=1,s=1,v=1,c=6,r=2,C=1,q=2;AAAA\x1b\\",
    }));
    _ = try s.frame();
    const mark = for (place.y..place.y + place.height) |y| {
        if (std.mem.eql(u8, s.surface.get(place.x, @intCast(y)).?.text, "m")) break y;
    } else return error.NotShown;
    for (place.y..place.y + place.height) |y| {
        try expectEqual(y == mark + 1 or y == mark + 2, s.image(place.x, y) != null);
    }
}

test "a screen asks for a snapshot only when it must for its images" {
    const Case = struct {
        writer: bool = true,
        raw: bool = false,
        host: bool = false,
        bytes: u32 = 64 << 20,
        resyncs: u32,
    };
    for ([_]Case{
        // One that writes says it in RESIZE.
        .{ .host = true, .resyncs = 0 },
        .{ .host = true, .writer = false, .resyncs = 1 },
        .{ .host = true, .writer = false, .raw = true, .resyncs = 0 },
        .{ .bytes = 128 << 20, .resyncs = 1 },
        .{ .bytes = 32 << 20, .resyncs = 0 },
        .{ .bytes = 128 << 20, .raw = true, .resyncs = 0 },
        .{ .resyncs = 0 },
    }) |case| {
        var scene = try harness.Scene.init(100, 32);
        defer scene.deinit();
        const app = &scene.screen.app;
        app.chrome.mode = .truecolor;
        const stream = &app.pane("p0").?.stream;
        if (case.raw) {
            stream.mode = .raw;
            stream.phase = .live;
        } else _ = try live(app, "p0", "");
        stream.writer = case.writer;
        app.setHostImages(case.host);
        app.images.max_bytes = case.bytes;
        // The second turn has nothing left to say.
        try app.syncImages();
        try app.syncImages();
        try expectEqual(case.resyncs, stream.resyncs);
        try expectEqual(case.host, stream.images);
        try expectEqual(case.bytes, stream.image_bytes);
    }
}

test "raw output that falls back to drawing shows the images that follow" {
    var server = Server.init(a, "venomx/test");
    defer server.deinit();
    server.authorize = wire.writer;
    server.image_bytes = 8 << 20;
    const pane = try server.createPane(.{ .cols = 40, .rows = 6 });
    var w = try wire.Wire.init(1 << 20);
    defer w.deinit(&server);
    var app = try harness.leaderApp(a, .{ .pane = "p0" }, .{ .cols = 40, .rows = 6 }, .{});
    defer app.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var host: raw_filter.Host = .{ .out = &out.writer, .images = &app.images };
    app.raw = true;
    try app.setHostGeometry(.{ .cell_width = 10, .cell_height = 20 });
    const stream = &app.panes.items[0].stream;
    stream.mode = .raw;
    stream.formats = &.{.vt};
    stream.passthrough = host.passthrough();
    try app.resize(40, 6);
    try w.send(&server, stream);
    try w.settle(&server, &.{stream});
    try expect(stream.vt == null);
    try pane.feed(big);
    try w.settle(&server, &.{stream});
    try expect(std.mem.indexOf(u8, out.written(), "a=T") != null);

    // The turns before a new font size are the ones that matter.
    try app.syncImages();
    try app.setHostGeometry(.{ .cell_width = 20, .cell_height = 40 });
    try app.resize(30, 5);
    try app.syncImages();
    try w.send(&server, stream);
    try w.settle(&server, &.{stream});
    try expectEqual(Vt.CellSize{ .width = 20, .height = 40 }, stream.vt.?.cellSize());
    try pane.feed(big);
    try w.settle(&server, &.{stream});
    const vt = stream.vt.?;
    const placed = try vt.imagePlacements(a, vt.rows().epoch, vt.rows().active);
    defer a.free(placed);
    try expectEqual(1, placed.len);
}
