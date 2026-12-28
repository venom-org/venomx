//! Top line and pane border cases: workspace entries and their marks, the
//! session and pane blocks, how a narrow line folds, the status line's
//! position, and the process a border names. Screens are `attach` Apps fed
//! events directly. The harness is `testing/harness.zig`.

const std = @import("std");
const term = @import("venom-term");
const App = @import("app.zig").App;
const top_line = @import("top_line.zig");
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;

const harness = @import("../testing/root.zig").harness;
const events = @import("../testing/root.zig").events;
const Screen = harness.Screen;
const leaderApp = harness.leaderApp;
const withPanes = harness.withPanes;

test "workspace entries draw `<n> <name>` (1-based), the index alone for an unnamed workspace" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(
        events.workspaceCreated(.{
            .workspace = "w0",
            .name = "shell",
            .nodes = events.lone("p0"),
        }),
    );

    try c.app.control(
        events.workspaceCreated(.{
            .workspace = "w1",
            .name = "my agents",
            .number = 2,
            .nodes = events.lone("p1"),
        }),
    );

    try c.app.control(
        events.workspaceCreated(.{ .workspace = "w2", .number = 3, .nodes = events.lone("p2") }),
    );

    // layout_changed carries no name; the workspace keeps the one it was created with.
    try c.app.control(
        events.layoutChanged("w0", 2, events.lone("p0")),
    );

    try c.app.run(.{ .local = .workspace_2 });
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try expectEqualStrings(
        "1 shell  2 my agents  3",
        try workspacesItem(&c.app, arena.allocator()),
    );

    try expect(!c.app.top_line.workspace_entries[0].active and c.app.top_line.workspace_entries[1].active);
}

test "leader N selects the workspace drawn with index N" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(
        events.workspaceCreated(.{
            .workspace = "w0",
            .name = "shell",
            .nodes = events.lone("p0"),
        }),
    );
    try c.app.control(
        events.workspaceCreated(.{
            .workspace = "w1",
            .name = "logs",
            .number = 2,
            .nodes = events.lone("p1"),
        }),
    );
    try c.app.control(
        events.workspaceCreated(.{ .workspace = "w2", .number = 3, .nodes = events.lone("p2") }),
    );
    const ids = [_][]const u8{ "w0", "w1", "w2" };
    inline for (.{ .workspace_1, .workspace_2, .workspace_3 }, ids, 0..) |l, id, i| {
        try c.app.run(.{ .local = l });
        try expectEqualStrings(id, c.app.active.?);
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        _ = try c.app.statusItems(arena.allocator());
        for (c.app.top_line.workspace_entries, 0..) |e, j| try expectEqual(i == j, e.active);
    }
}

const lone_workspace = events.workspaceCreated(.{
    .workspace = "w0",
    .name = "shell",
    .nodes = events.lone("p0"),
});

fn workspacesItem(app: *App, arena: std.mem.Allocator) ![]const u8 {
    for (try app.statusItems(arena)) |it| if (std.mem.eql(
        u8,
        it.id,
        "venomx.workspaces",
    )) return it.text;
    return error.NoWorkspacesItem;
}

fn paneLive(
    app: *App,
    id: []const u8,
    cols: u16,
    rows: u16,
) !*@import("PaneView.zig") {
    const p = app.pane(id).?;
    p.stream.vt = try @import("vt").Vt.init(a, .{ .cols = cols, .rows = rows });
    p.stream.phase = .live;
    p.stream.writer = true;
    return p;
}

test "the default top line: session, workspaces and their panes, then the clock at the right; no chip at the root map" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"state.snapshot\"," ++
            "\"data\":{\"entities\":[{\"entity_type\":\"session\"," ++
            "\"content\":\"{\\\"session\\\":\\\"s0\\\",\\\"name\\\":\\\"home\\\"}\"}," ++
            "{\"entity_type\":\"session\",\"content\":\"{\\\"session\\\":\\\"s1\\\"," ++
            "\\\"name\\\":\\\"scratch\\\",\\\"attention\\\":{\\\"urgent\\\":0,\\\"warn\\\":2," ++
            "\\\"info\\\":0}}\"}]}}}",
    );
    try c.app.control(events.checkpoint);
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p0\"," ++
            "\"session\":\"s0\",\"argv0\":\"zsh\"}}}",
    );
    try c.app.control(lone_workspace);
    const all = try c.drawn();
    defer a.free(all);
    const row = screenRow(all, 0);
    // The pane's border title is its taskbar item. The other session is not
    // listed: its attention marks the session block.
    try expect(harness.inOrder(row, &.{ " home ▲2 ", "1 shell", " zsh ", "14:02" }));
    try expect(std.mem.indexOf(u8, row, "scratch") == null);
    try expect(std.mem.endsWith(u8, row, "14:02"));
    try expect(std.mem.indexOf(u8, screenRow(all, 1), " zsh ") != null);
}

test "focused pane notes do not repeat zoom or float state" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);

    try c.app.run(.{ .local = .zoom });
    {
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        var notes: []const u8 = "";
        for (try c.app.statusItems(arena.allocator())) |item| {
            if (std.mem.eql(u8, item.id, "venomx.pane")) notes = item.text;
        }
        try expect(std.mem.indexOf(u8, notes, "[Z]") == null);
        try expect(std.mem.indexOf(u8, notes, "[float]") == null);
    }

    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p9\"," ++
            "\"session\":\"s0\",\"workspace\":\"w0\",\"layer\":\"float\",\"float\":{" ++
            "\"width\":\"20\",\"height\":\"4\",\"anchor\":\"bottom\",\"border\":\"single\"," ++
            "\"x\":0,\"y\":0,\"min_cols\":1,\"min_rows\":1,\"z\":1}}}}",
    );
    a.free(c.app.focus.?);
    c.app.focus = try a.dupe(u8, "p9");
    {
        var arena = std.heap.ArenaAllocator.init(a);
        defer arena.deinit();
        var notes: []const u8 = "";
        for (try c.app.statusItems(arena.allocator())) |item| {
            if (std.mem.eql(u8, item.id, "venomx.pane")) notes = item.text;
        }
        try expect(std.mem.indexOf(u8, notes, "[Z]") == null);
        try expect(std.mem.indexOf(u8, notes, "[float]") == null);
    }
}

test "toggling floats leaves no message; hidden floats show on their block and the count" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p9\"," ++
            "\"session\":\"s0\",\"workspace\":\"w0\",\"layer\":\"float\",\"float\":{" ++
            "\"width\":\"20\",\"height\":\"4\",\"anchor\":\"bottom\",\"border\":\"single\"," ++
            "\"x\":0,\"y\":0,\"min_cols\":1,\"min_rows\":1,\"z\":1}}}}",
    );
    try c.app.run(.{ .local = .toggle_floats });
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    var marked = false;
    var counted = false;
    for (try c.app.statusItems(arena.allocator())) |item| {
        try expect(std.mem.indexOf(u8, item.text, "hidden") == null);
        if (std.mem.indexOf(u8, item.text, "⊘") != null) marked = true;
        if (std.mem.indexOf(u8, item.text, "◰") != null) counted = true;
    }
    try expect(marked);
    try expect(counted);
}

test "a narrow top line drops the clock, folds idle sessions, counts sessions, drops the panes, then cuts workspace names" {
    var c = try Screen.init(120, 6);
    defer c.deinit();
    // The default right list with the sessions segment, which is opt-in.
    try c.app.shared.applyConfig(
        "status",
        "{ \"right\": [\"venomx.message\", \"venomx.notify\", \"venomx.tray\", " ++
            "\"venomx.sessions\", \"venomx.floats\", \"venomx.clock\", \"venomx.drawer-right\"] }",
    );
    const session = "{{\\\"session\\\":\\\"{s}\\\",\\\"name\\\":\\\"{s}\\\"," ++
        "\\\"attention\\\":{{\\\"urgent\\\":0,\\\"warn\\\":{d},\\\"info\\\":0}}}}";
    var buf: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    try w.writeAll("{\"id\":2,\"item\":{\"type\":\"state.snapshot\",\"data\":{\"entities\":[");
    const lanes = [_]struct {
        []const u8,
        []const u8,
        u32,
    }{ .{ "s0", "home", 0 }, .{ "s1", "redesign", 2 }, .{
        "s2",
        "scratchpad",
        0,
    }, .{ "s3", "on-call", 1 } };

    for (lanes, 0..) |l, i| {
        if (i > 0) try w.writeAll(",");
        try w.writeAll("{\"entity_type\":\"session\",\"content\":\"");
        try w.print(session, .{ l[0], l[1], l[2] });
        try w.writeAll("\"}");
    }

    try w.writeAll("]}}}");
    try c.app.control(w.buffered());
    try c.app.control(events.checkpoint);
    try c.app.control(lone_workspace);
    try c.app.control(
        events.workspaceCreated(.{
            .workspace = "w1",
            .name = "orchestrator",
            .number = 2,
            .nodes = events.lone("p1"),
        }),
    );

    // What each width keeps: the clock, the idle session by name, the pane
    // block and the whole workspace name.
    const TopFit = top_line.TopFit;
    const steps = [_]struct { u16, TopFit, [4]bool }{
        .{ 120, .full, .{ true, true, true, true } },
        .{ 90, .no_clock, .{ false, true, true, true } },
        .{ 82, .folded_sessions, .{ false, false, true, true } },
        .{ 60, .session_count, .{ false, false, true, true } },
        .{ 48, .session_count, .{ false, false, false, true } },
        .{ 42, .short_workspaces, .{ false, false, false, false } },
    };

    for (steps) |step| {
        try c.app.resize(step[0], 6);
        const all = try c.drawn();
        defer a.free(all);
        const row = screenRow(all, 0);
        try expectEqual(step[1], c.app.top_line.fit);
        try expect(harness.inOrder(row, &.{ "home", "1 shell", "2 orchest" }));
        for ([_][]const u8{ "14:02", "scratchpad", " p0 ", "orchestrator" }, step[2]) |part, kept|
            try expectEqual(kept, std.mem.indexOf(u8, row, part) != null);
    }
}

test "a workspace with an attention pane shows its mark in gold; the current one is a gold fill" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(
        events.workspaceCreated(.{
            .workspace = "w1",
            .name = "logs",
            .number = 2,
            .nodes = events.lone("p1"),
        }),
    );

    try c.app.control(lone_workspace);
    try c.app.run(.{ .local = .workspace_1 });
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p1\"," ++
            "\"level\":\"warn\",\"reason\":\"\",\"revision\":1}}}",
    );

    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var surface = try term.Surface.init(a, 80, 6);
    defer surface.deinit(&out.writer);
    try c.app.render(&surface);
    const ch = c.app.chrome;
    const gold = ch.color(ch.theme.hues.yellow);
    // The other workspace's mark is gold text.
    var row: [80][]const u8 = undefined;
    for (&row, 0..) |*cell, x| cell.* = surface.get(@intCast(x), 0).?.text;
    const at = for (0..80) |x| {
        if (std.mem.eql(u8, row[x], top_line.attention_mark)) break x;
    } else return error.NoMark;

    try expectEqual(gold, surface.get(@intCast(at), 0).?.style.fg);
    try expect(!std.meta.eql(surface.get(@intCast(at), 0).?.style.bg, gold));
    // Attention on the current workspace: its entry is a gold fill.
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p0\"," ++
            "\"level\":\"warn\",\"reason\":\"\",\"revision\":2}}}",
    );

    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.attention_changed\",\"data\":{\"pane\":\"p1\"," ++
            "\"level\":\"none\",\"reason\":\"\",\"revision\":3}}}",
    );

    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    _ = try c.app.statusItems(arena.allocator());
    const entries = c.app.top_line.workspace_entries;
    try expect(entries[0].active and entries[0].attention and !entries[1].attention);
    c.app.dirty = true;
    try c.app.render(&surface);
    for (&row, 0..) |*cell, x| cell.* = surface.get(@intCast(x), 0).?.text;
    const shell = for (0..80) |x| {
        if (std.mem.eql(u8, row[x], "s") and std.mem.eql(u8, row[x + 1], "h")) break x;
    } else return error.NoEntry;

    var alarm = ch.fill(ch.theme.hues.yellow, ch.theme.roles.bg);
    alarm.bold = true;
    try expectEqual(alarm, surface.get(@intCast(shell), 0).?.style);
}

test "the focused pane's border and title are in the session's signal" {
    var c = try Screen.init(40, 6);
    defer c.deinit();
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p0\"," ++
            "\"session\":\"s0\",\"argv0\":\"zsh\"}}}",
    );
    try c.app.control(lone_workspace);
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"session.created\",\"data\":{\"session\":\"s0\"," ++
            "\"name\":\"s0\"}}}",
    );
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"session.tags_changed\",\"data\":{\"session\":\"s0\"," ++
            "\"tags\":[{\"key\":\"signal\",\"value\":\"blue\"}]}}}",
    );
    var out: std.Io.Writer.Allocating = .init(a);
    defer out.deinit();
    var surface = try term.Surface.init(a, 40, 6);
    defer surface.deinit(&out.writer);
    try c.app.render(&surface);
    const ch = c.app.chrome;
    const blue = ch.color(ch.theme.hues.blue);
    try expectEqual(blue, surface.get(0, 1).?.style.fg);
    try expectEqualStrings("z", surface.get(5, 1).?.text);
    try expectEqual(blue, surface.get(5, 1).?.style.fg);
    try expect(surface.get(5, 1).?.style.bold);
}

test "the pane blocks, when listed, are the active workspace's panes in layout order, the focused one marked" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try withPanes(&c);
    try c.app.control(
        events.workspaceCreated(.{ .workspace = "w0", .nodes = events.split("cols", "p0", "p1") }),
    );
    {
        const all = try c.drawn();
        defer a.free(all);
        try expect(harness.inOrder(screenRow(all, 0), &.{ " s0 ", "1", " p0 ", " p1 " }));
        try expect(c.app.top_line.pane_blocks.len == 0);
    }
    try c.app.run(.{ .local = .focus_next });
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    _ = try c.app.statusItems(arena.allocator());
    try expect(!c.app.top_line.pane_blocks[0].focus and c.app.top_line.pane_blocks[1].focus);
    // A click on a block minimizes its pane (p0 at column 12), not the focused one.
    _ = try c.app.feedInput("\x1b[<0;13;1M\x1b[<0;13;1m");
    const asked = c.app.requests.items[c.app.requests.items.len - 1];
    try expectEqualStrings("pane.stash", asked.verb);
    try expect(std.mem.indexOf(u8, asked.params, "\"p0\"") != null);
    try expectEqualStrings("p1", c.app.focus.?);
}

test "the session block shows the session's name from the snapshot, else its ID" {
    var app = try leaderApp(a, .{ .session = "s0" }, .{ .cols = 60, .rows = 6 }, .{});
    defer app.deinit();
    app.fixed_clock = "14:02";
    app.fixed_now = 1000;
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"state.snapshot\"," ++
            "\"data\":{\"entities\":[{\"entity_type\":\"session\"," ++
            "\"content\":\"{\\\"session\\\":\\\"s1\\\",\\\"name\\\":\\\"other\\\"}\"}," ++
            "{\"entity_type\":\"session\",\"content\":\"{\\\"session\\\":\\\"s0\\\"," ++
            "\\\"name\\\":\\\"my work\\\"}\"}]}}}",
    );

    try app.control(events.checkpoint);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    for (try app.statusItems(arena.allocator())) |it| if (std.mem.eql(
        u8,
        it.id,
        "venomx.session",
    )) try expectEqualStrings(" my work ", it.text);

    // An empty or blank name is the ID.
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"state.snapshot\"," ++
            "\"data\":{\"entities\":[{\"entity_type\":\"session\"," ++
            "\"content\":\"{\\\"session\\\":\\\"s0\\\",\\\"name\\\":\\\"\\\\u3000\\\"}\"}]}}}",
    );

    try app.control(events.checkpoint);
    for (try app.statusItems(arena.allocator())) |it| if (std.mem.eql(
        u8,
        it.id,
        "venomx.session",
    )) try expectEqualStrings(" s0 ", it.text);
}

test "a pane block shows its border title, is cut when narrow, and a format shows cwd and process" {
    const setup = struct {
        fn screen(cols: u16) !Screen {
            var c = try Screen.init(cols, 6);
            errdefer c.deinit();
            try c.app.control(lone_workspace);
            c.app.home = "/home/u";
            const p = try paneLive(&c.app, "p0", cols, 5);
            try p.stream.vt.?.feed("\x1b]7;file:///home/u/a-long-project-dir\x07\x1b]2;nvim\x07");
            return c;
        }
    };

    // Wide: the border title right after the workspace list.
    var wide = try setup.screen(80);
    defer wide.deinit();
    const all = try wide.drawn();
    defer a.free(all);
    try expect(harness.inOrder(screenRow(all, 0), &.{ " s0 ", "1 shell", " nvim " }));
    // `{pane.label}` is `cwd › process`; a deeper cwd loses its start.
    try wide.app.shared.applyConfig(
        "status",
        "{ \"segments\": [{ \"id\": \"venomx.panes\", \"format\": \"{pane.label}\" }] }",
    );

    try wide.app.pane("p0").?.stream.vt.?.feed("\x1b]7;file:///home/u/src/a-long-project-dir\x07");
    const deep = try wide.drawn();
    defer a.free(deep);
    try expect(harness.inOrder(screenRow(deep, 0), &.{ "a-long-project-dir", "nvim" }));
    try expect(std.mem.indexOf(u8, screenRow(deep, 0), "src/") == null);
    // Narrow: the clock gives way first, then the title is cut.
    var small = try setup.screen(32);
    defer small.deinit();
    try small.app.pane("p0").?.stream.vt.?.feed("\x1b]2;a-very-long-program-name\x07");
    const t = try small.drawn();
    defer a.free(t);
    try expect(harness.inOrder(screenRow(t, 0), &.{ " s0 ", "1 shell", " a-very-long-" }));
    try expect(std.mem.indexOf(u8, screenRow(t, 0), "a-very-long-program-name") == null);
}

test "shell-prompt pane titles keep their directory when cut, and a short one is shown whole" {
    var c = try Screen.init(157, 6);
    defer c.deinit();
    try withPanes(&c);
    try c.app.control(
        events.workspaceCreated(.{ .workspace = "w0", .nodes = events.split("cols", "p0", "p1") }),
    );
    const p0 = try paneLive(&c.app, "p0", 78, 5);
    const p1 = try paneLive(&c.app, "p1", 78, 5);
    try p0.stream.vt.?.feed("\x1b]2;user@host:/home/user/work/some-long-directory/venomx\x07");
    try p1.stream.vt.?.feed("\x1b]2;user@host:/home/user/work/some-long-directory/venom-term\x07");
    const all = try c.drawn();
    defer a.free(all);
    const row = screenRow(all, 0);
    try expect(harness.inOrder(row, &.{ "…", "/venomx ", "…", "/venom-term " }));
    try expect(std.mem.indexOf(u8, row, "user@host") == null);

    // A prompt title that fits is shown whole.
    try p0.stream.vt.?.feed("\x1b]2;alice@web1:~\x07");
    try p1.stream.vt.?.feed("\x1b]2;alice@web2:~\x07");
    const short = try c.drawn();
    defer a.free(short);
    try expect(harness.inOrder(screenRow(short, 0), &.{ " alice@web1:~ ", " alice@web2:~ " }));
}

test "shell-prompt pane titles stay cut from the left when blocks share a crowded line" {
    var c = try Screen.init(157, 6);
    defer c.deinit();
    try withPanes(&c);
    try c.app.control(
        events.workspaceCreated(.{ .workspace = "w0", .nodes = events.split("cols", "p0", "p1") }),
    );
    const p0 = try paneLive(&c.app, "p0", 78, 5);
    const p1 = try paneLive(&c.app, "p1", 78, 5);
    try p0.stream.vt.?.feed("\x1b]2;user@host:/home/user/work/some-long-directory/venomx\x07");
    try p1.stream.vt.?.feed("\x1b]2;user@host:/home/user/work/some-long-directory/venom-term\x07");
    c.app.say("a long status message that crowds the line so much that the pane blocks have to share their cells", .{});
    const all = try c.drawn();
    defer a.free(all);
    const row = screenRow(all, 0);
    try expect(harness.inOrder(row, &.{ "…", "venomx ", "…", "venom-term " }));
    try expect(std.mem.indexOf(u8, row, "/ve…") == null);
}

test "{pane.border_title} is the border title: the title tag, else the OSC title" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);
    const p = try paneLive(&c.app, "p0", 80, 5);
    try p.stream.vt.?.feed("\x1b]7;file:///home/u/proj\x07\x1b]2;nvim\x07");
    try c.app.shared.applyConfig(
        "status",
        "{ \"segments\": [{ \"id\": \"venomx.panes\", \"format\": \"<{pane.border_title}>\" }] }",
    );
    const osc = try c.drawn();
    defer a.free(osc);
    try expect(std.mem.indexOf(u8, screenRow(osc, 0), "<nvim>") != null);
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.tags_changed\",\"data\":{\"pane\":\"p0\"," ++
            "\"tags\":[{\"key\":\"title\",\"value\":\"fix the parser\"}]}}}",
    );
    const tagged = try c.drawn();
    defer a.free(tagged);
    try expect(std.mem.indexOf(u8, screenRow(tagged, 0), "<fix the parser>") != null);
}

test "workspace names arrive from the stream snapshot" {
    var app = try leaderApp(a, .{ .session = "s0" }, .{ .cols = 60, .rows = 6 }, .{});
    defer app.deinit();
    app.fixed_clock = "14:02";
    app.fixed_now = 1000;
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"state.snapshot\"," ++
            "\"data\":{\"entities\":[{\"entity_type\":\"workspace\"," ++
            "\"content\":\"{\\\"workspace\\\":\\\"w0\\\",\\\"session\\\":\\\"s0\\\"," ++
            "\\\"name\\\":\\\"agents\\\",\\\"number\\\":1,\\\"revision\\\":1," ++
            "\\\"nodes\\\":[{\\\"kind\\\":\\\"pane\\\",\\\"pane\\\":\\\"p0\\\"}]}\"}]}}}",
    );
    try app.control(events.checkpoint);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const items = try app.statusItems(arena.allocator());
    var found = false;
    for (items) |it| if (std.mem.eql(u8, it.id, "venomx.workspaces")) {
        found = true;
        try expect(std.mem.startsWith(u8, it.text, "1 agents"));
    };
    try expect(found);
}

fn statusItemsOnce(al: std.mem.Allocator, app: *App) !void {
    var arena = std.heap.ArenaAllocator.init(al);
    defer arena.deinit();
    _ = try app.statusItems(arena.allocator());
}

test "the status helpers return OutOfMemory at every allocation and leak nothing" {
    var c = try Screen.init(70, 6);
    defer c.deinit();
    try c.app.control(lone_workspace);
    try std.testing.checkAllAllocationFailures(a, statusItemsOnce, .{&c.app});
}

test "status line config: position and slot overrides (.show, .priority) replace hide and priority" {
    var c = try Screen.init(40, 6);
    defer c.deinit();
    try c.app.control(
        events.workspaceCreated(.{ .workspace = "w0", .nodes = events.lone("p0") }),
    );

    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"status.changed\",\"data\":{\"id\":\"venom.agents\"," ++
            "\"revision\":1,\"segment\":{\"id\":\"venom.agents\",\"text\":\"agents\"," ++
            "\"side\":\"right\",\"priority\":5,\"style\":\"normal\",\"when\":[]," ++
            "\"scope\":\"server\",\"bind\":\"connection\",\"revision\":1}}}}",
    );

    // The clock (10) outranks the segment (5) on a narrow line, until the
    // config hides the clock and raises the segment.
    try c.app.shared.applyConfig(
        "status",
        "{ \"position\": \"top\", \"segments\": [{ \"id\": \"venomx.clock\", \"show\": false }, " ++
            "{ \"id\": \"venom.agents\", \"priority\": 99 }] }",
    );

    try c.app.resize(40, 6);
    const all = try c.drawn();
    defer a.free(all);
    const first = all[0..std.mem.indexOfScalar(u8, all, '\n').?];
    try expect(std.mem.indexOf(u8, first, "agents") != null);
    try expect(std.mem.indexOf(u8, first, "14:02") == null);
    // A lone pane has its border too.
    try expectEqual(@as(u16, 2), c.app.pane("p0").?.rect.y);
    try c.app.shared.applyConfig("status", "{ \"position\": \"off\" }");
    try c.app.resize(40, 6);
    // Every row: no key line at the root map.
    try expectEqual(@as(u16, 4), c.app.pane("p0").?.rect.height);
}

/// Answer the screen's queued `config.get status` the way the daemon does.
fn answerStatusConfig(app: *App, content: []const u8) !void {
    var answered = false;
    var i: usize = 0;
    while (i < app.requests.items.len) {
        const r = app.requests.items[i];
        if (!std.mem.eql(u8, r.verb, "config.get") or
            std.mem.indexOf(u8, r.params, "\"status\"") == null)
        {
            i += 1;
            continue;
        }
        const reply = try std.json.Stringify.valueAlloc(
            a,
            .{ .id = r.id, .ok = .{ .key = "status", .content = content } },
            .{},
        );
        defer a.free(reply);
        a.free(r.params);
        _ = app.requests.orderedRemove(i);
        try app.control(reply);
        answered = true;
    }
    try expect(answered);
}

/// Row `y` of a rendered screen.
fn screenRow(all: []const u8, y: usize) []const u8 {
    var rows = std.mem.splitScalar(u8, all, '\n');
    for (0..y) |_| _ = rows.next();
    return rows.next() orelse "";
}

test "the status line is the top row by default and config changes move it live" {
    var c = try Screen.init(40, 6);
    defer c.deinit();
    try c.app.control(
        events.workspaceCreated(.{ .workspace = "w0", .nodes = events.lone("p0") }),
    );

    const p0 = c.app.pane("p0").?;
    // Built-in default, before (or without) any daemon config.
    const StatusConfig = @import("../core/root.zig").status_layout.StatusConfig;
    try expectEqual(StatusConfig.Position.top, (StatusConfig{}).position);
    try expectEqual(@as(?u16, 0), c.app.statusRow());
    // Below the status line and the pane's border.
    try expectEqual(@as(u16, 2), p0.rect.y);
    try expectEqual(@as(u16, 3), p0.rect.height);
    {
        const all = try c.drawn();
        defer a.free(all);
        try expect(std.mem.startsWith(u8, screenRow(all, 0), " s0 "));
        try expect(std.mem.indexOf(u8, screenRow(all, 5), " s0 ") == null);
    }

    // `config set status.position` emits config.changed; the screen
    // re-reads `status` and moves the line without a restart.
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"config.changed\",\"data\":{\"key\":\"status.position\"}}}",
    );

    try answerStatusConfig(&c.app, "{ \"position\": \"bottom\" }");
    // The last row.
    try expectEqual(@as(?u16, 5), c.app.statusRow());
    try expectEqual(@as(u16, 1), p0.rect.y);
    try expectEqual(@as(u16, 3), p0.rect.height);
    {
        const all = try c.drawn();
        defer a.free(all);
        try expect(std.mem.startsWith(u8, screenRow(all, 5), " s0 "));
        try expect(std.mem.indexOf(u8, screenRow(all, 0), " s0 ") == null);
    }

    // And back to the top.
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"config.changed\",\"data\":{\"key\":\"status.position\"}}}",
    );

    try answerStatusConfig(&c.app, "{ \"position\": \"top\" }");
    try expectEqual(@as(?u16, 0), c.app.statusRow());
    try expectEqual(@as(u16, 2), p0.rect.y);
}

/// One step of the border naming test: a title the pane feeds, an event the
/// daemon sends, or both, then the text the border holds and the text it
/// no longer holds.
const BorderStep = struct {
    event: ?[]const u8,
    feed: []const u8 = "",
    want: []const u8,
    not: ?[]const u8 = null,
};

const border_steps = [_]BorderStep{
    // A title nobody announced as current: argv0 (its dash dropped).
    .{
        .event = null,
        .feed = "\x1b]2;old shell title\x07",
        .want = " zsh ",
        .not = "old shell title",
    },
    .{
        .event = "{\"type\":\"pane.title_changed\",\"data\":{\"pane\":\"p0\"," ++
            "\"title\":\"old shell title\"}}",
        .want = "old shell title",
    },
    // The shell's command line makes the title stale and wins over the process.
    .{
        .event = "{\"type\":\"command.started\",\"data\":{\"pane\":\"p0\"," ++
            "\"command\":\"p0/c0\",\"cmdline\":\"ping google.com\"}}",
        .want = "ping google.com",
    },
    .{
        .event = "{\"type\":\"pane.process_changed\",\"data\":{\"pane\":\"p0\"," ++
            "\"process\":\"ping\"}}",
        .want = "ping google.com",
    },
    .{
        .event = "{\"type\":\"command.finished\",\"data\":{\"pane\":\"p0\"," ++
            "\"command\":\"p0/c0\",\"reason\":\"osc133\",\"exit_code\":0}}",
        .want = " ping ",
        .not = "google",
    },
    // No shell integration: the sampled process.
    .{
        .event = "{\"type\":\"pane.process_changed\",\"data\":{\"pane\":\"p0\"," ++
            "\"process\":\"codex\"}}",
        .want = " codex ",
    },
    // The program's own title, set after it started, wins.
    .{
        .event = "{\"type\":\"pane.title_changed\",\"data\":{\"pane\":\"p0\"," ++
            "\"title\":\"agent task\"}}",
        .feed = "\x1b]2;agent task\x07",
        .want = "agent task",
    },
    // The next process makes it stale; an absent process falls back to argv0.
    .{
        .event = "{\"type\":\"pane.process_changed\",\"data\":{\"pane\":\"p0\"," ++
            "\"process\":\"zsh\"}}",
        .want = " zsh ",
        .not = "agent task",
    },
    .{
        .event = "{\"type\":\"pane.process_changed\",\"data\":{\"pane\":\"p0\"}}",
        .want = " zsh ",
        .not = "agent task",
    },
};

test "the border names the process in this order: current title, cmdline, process, argv0" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p0\"," ++
            "\"session\":\"s0\",\"argv0\":\"-zsh\"}}}",
    );

    try c.app.control(lone_workspace);
    const p = try paneLive(&c.app, "p0", 80, 5);

    for (border_steps) |s| {
        if (s.feed.len > 0) try p.stream.vt.?.feed(s.feed);
        if (s.event) |e| {
            const line = try std.fmt.allocPrint(a, "{{\"id\":2,\"item\":{s}}}", .{e});
            defer a.free(line);
            try c.app.control(line);
        }
        const all = try c.drawn();
        defer a.free(all);
        // The pane's border names it.
        const row = screenRow(all, 1);
        if (std.mem.indexOf(u8, row, s.want) == null) {
            std.debug.print("want {s} in: {s}\n", .{ s.want, row });
            return error.TestUnexpectedResult;
        }
        if (s.not) |n| try expect(std.mem.indexOf(u8, row, n) == null);
    }
}

test "a snapshot carries process, title_current and the active command's cmdline" {
    var c = try Screen.init(80, 6);
    defer c.deinit();
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    try c.app.shared.paneEntity(
        (try std.json.parseFromSliceLeaky(
            std.json.Value,
            arena.allocator(),
            "{\"pane\":\"p0\",\"session\":\"s0\",\"argv0\":\"sh\",\"process\":\"make\"," ++
                "\"title_current\":false}",
            .{},
        )),
    );

    const info = c.app.shared.pane("p0").?;
    try std.testing.expectEqualStrings("make", info.process.?);
    try expect(!info.title_current);
    try c.app.shared.commandEntity(
        try std.json.parseFromSliceLeaky(
            std.json.Value,
            arena.allocator(),
            "{\"pane\":\"p0\",\"command\":\"p0/c3\",\"cmdline\":\"make -j8\"}",
            .{},
        ),
    );

    try std.testing.expectEqualStrings("make -j8", info.cmdline.?);
    // A later entity without them clears both; a non-boolean title_current is bad.
    try c.app.shared.paneEntity(
        try std.json.parseFromSliceLeaky(
            std.json.Value,
            arena.allocator(),
            "{\"pane\":\"p0\",\"session\":\"s0\",\"title_current\":true}",
            .{},
        ),
    );

    try expect(info.process == null and info.title_current);
    try std.testing.expectError(
        error.BadEvent,
        c.app.shared.paneEntity(
            try std.json.parseFromSliceLeaky(
                std.json.Value,
                arena.allocator(),
                "{\"pane\":\"p0\",\"session\":\"s0\",\"title_current\":1}",
                .{},
            ),
        ),
    );
}

/// A one-pane screen whose pane runs `process`, with one desktop entry
/// (`edit`, a text editor whose Name holds an escape sequence) and one
/// catalogue app (`nvtop`, a monitor).
fn glyphScreen(cols: u16, process: []const u8, tmp: *std.testing.TmpDir) !Screen {
    var c = try Screen.init(cols, 6);
    errdefer c.deinit();
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.created\",\"data\":{\"pane\":\"p0\"," ++
            "\"session\":\"s0\",\"argv0\":\"zsh\"}}}",
    );
    try c.app.control(lone_workspace);
    _ = try paneLive(&c.app, "p0", cols, 5);
    try tmp.dir.writeFile(std.testing.io, .{
        .sub_path = "edit.desktop",
        .data = "[Desktop Entry]\nType=Application\nName=Edit\x1b[2J\x1b]0;x\x07\nExec=edit\n" ++
            "Categories=Utility;TextEditor;\n",
    });
    const dir = try tmp.dir.realPathFileAlloc(std.testing.io, ".", a);
    defer a.free(dir);
    try c.app.app_glyphs.setDesktop(std.testing.io, &.{dir});
    c.app.app_glyphs.catalogue = &.{.{ .name = "nvtop", .categories = &.{"Monitor"} }};
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":2,\"item\":{{\"type\":\"pane.process_changed\",\"data\":" ++
            "{{\"pane\":\"p0\",\"process\":\"{s}\"}}}}}}",
        .{process},
    );
    defer a.free(line);
    try c.app.control(line);
    return c;
}

test "a pane block shows the glyph of its app, in the set the config picks, or none" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var c = try glyphScreen(80, "edit", &tmp);
    defer c.deinit();

    const cases = [_]struct { config: []const u8, want: []const u8, not: []const u8 }{
        .{ .config = "{}", .want = " ✎ edit ", .not = "\x1b" },
        .{ .config = "{ \"app_glyphs\": \"nerd\" }", .want = " \u{f040} edit ", .not = "✎" },
        .{ .config = "{ \"app_glyphs\": \"off\" }", .want = " edit ", .not = "✎" },
    };
    for (cases) |case| {
        try c.app.shared.applyConfig("status", case.config);
        const all = try c.drawn();
        defer a.free(all);
        try expect(harness.inOrder(screenRow(all, 0), &.{ " s0 ", "1 shell", case.want }));
        try expect(std.mem.indexOf(u8, all, case.not) == null);
    }

    // The catalogue's app, and a program nothing knows.
    try c.app.shared.applyConfig("status", "{}");
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.process_changed\"," ++
            "\"data\":{\"pane\":\"p0\",\"process\":\"nvtop\"}}}",
    );
    const monitor = try c.drawn();
    defer a.free(monitor);
    try expect(std.mem.indexOf(u8, screenRow(monitor, 0), " ◔ nvtop ") != null);
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.process_changed\"," ++
            "\"data\":{\"pane\":\"p0\",\"process\":\"zsh\"}}}",
    );
    const none = try c.drawn();
    defer a.free(none);
    try expect(std.mem.indexOf(u8, screenRow(none, 0), " zsh ") != null);
    try expect(std.mem.indexOf(u8, screenRow(none, 0), "▪") == null);
}

test "a launchpad entry's icon wins, and the glyph folds and is cut with its block" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var c = try glyphScreen(34, "edit", &tmp);
    defer c.deinit();
    // An escape in the icon is dropped: the rest is cut to two cells.
    try c.app.app_glyphs.setEntries(
        "{ \"entries\": [{ \"name\": \"edit\", \"argv\": [\"edit\"], " ++
            "\"icon\": \"\\u001b[31mλ\" }] }",
    );
    const icon = try c.drawn();
    defer a.free(icon);
    try expect(std.mem.indexOf(u8, icon, "\x1b") == null);
    try expect(std.mem.indexOf(u8, screenRow(icon, 0), " [3 edit ") != null);

    // A long name shortens; the glyph stays in front of it, within the line.
    c.app.app_glyphs.catalogue = &.{.{ .name = "a-very-long-program-name", .categories = &.{"Monitor"} }};
    try c.app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.process_changed\"," ++
            "\"data\":{\"pane\":\"p0\",\"process\":\"a-very-long-program-name\"}}}",
    );
    const long = try c.drawn();
    defer a.free(long);
    const row = screenRow(long, 0);
    try expect(harness.inOrder(row, &.{ " s0 ", "1 shell", " ◔ a-very-", "…" }));
    try expect(term.widgets.text.width(row) <= 34);
}
