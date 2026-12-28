//! Minimized panes on a screen: the keys, the status line's blocks and
//! their list, and going to one that needs attention.

const std = @import("std");
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const harness = @import("../testing/root.zig").harness;
const prompt_box = @import("prompt_box.zig");
const top_line = @import("top_line.zig");
const Screen = harness.Screen;

/// A screen on `s0`: `w0` has the tiles p0 and p1, `w1` has p2.
fn scene(cols: u16) !harness.Scene {
    var s = try harness.Scene.initWith(.{
        .size = .{ .cols = cols, .rows = 24 },
        .sync = false,
    });
    errdefer s.deinit();
    try harness.withPanes(&s.screen);
    try s.screen.sync(s.d);
    return s;
}

fn expectStatus(c: *Screen, want: []const u8, present: bool) !void {
    const st = try c.status();
    defer a.free(st);
    if ((std.mem.indexOf(u8, st, want) != null) == present) return;
    std.debug.print("status line: {s}\n", .{st});
    return error.TestUnexpectedResult;
}

/// Presses `keys` and lets the server answer.
fn press(s: *harness.Scene, keys: []const u8) !void {
    _ = try s.screen.app.feedInput(keys);
    try harness.answer(s.d, &s.conn, &s.screen.app, .{ .keys_list = false });
    try s.screen.sync(s.d);
}

/// A left click on the first cell of `text` in the top line.
fn clickText(s: *harness.Scene, text: []const u8) !void {
    const all = try s.screen.drawn();
    defer a.free(all);
    const line = all[0 .. std.mem.indexOfScalar(u8, all, '\n') orelse all.len];
    const at = std.mem.indexOf(u8, line, text) orelse return error.TestUnexpectedResult;
    const x = try std.unicode.utf8CountCodepoints(line[0..at]);
    var buf: [40]u8 = undefined;
    try press(s, try std.fmt.bufPrint(&buf, "\x1b[<0;{d};1M\x1b[<0;{d};1m", .{ x + 1, x + 1 }));
}

test "alt+m minimizes the focused pane; alt+M brings back the last one first" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    try app.setFocus("p0");
    try press(&s, "\x1bm");
    try expect(app.shared.pane("p0").?.stash != null);
    try expectEqualStrings("p1", app.focus.?);
    try press(&s, "\x1bm");
    try expect(app.shared.pane("p1").?.stash != null);

    try press(&s, "\x1bM");
    try expectEqualStrings("p1", app.focus.?);
    try press(&s, "\x1bM");
    try expectEqualStrings("p0", app.focus.?);
    try expect(app.shared.lastStashed("w0") == null);

    // Nothing left: said, not sent.
    _ = try app.feedInput("\x1bM");
    try expectEqual(@as(usize, 0), app.requests.items.len);
}

test "a minimized float comes back focused where it was, also with the floats hidden" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    try s.d.ok(&s.d.owner, "pane.float", "{\"workspace\":\"w0\",\"argv\":[\"true\"]}");
    try s.screen.sync(s.d);
    const was = app.overlay("p3").?.outer;
    try app.setFocus("p3");
    try press(&s, "\x1bm");
    try expect(app.overlay("p3") == null);

    try app.run(.{ .local = .toggle_floats });
    try press(&s, "\x1bM");
    try expectEqualStrings("p3", app.focus.?);
    try expect(app.visibleNow("p3"));
    try expect(std.meta.eql(was, app.overlay("p3").?.outer));
}

test "restore-pane with a pane goes to it in another workspace" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    try s.d.ok(&s.d.owner, "pane.stash", "{\"pane\":\"p2\"}");
    try s.screen.sync(s.d);
    try expectEqualStrings("w0", app.active.?);
    try prompt_box.runPromptLine(app, "restore-pane p2");
    try harness.answer(s.d, &s.conn, &s.screen.app, .{ .keys_list = false });
    try s.screen.sync(s.d);
    try expectEqualStrings("w1", app.active.?);
    try expectEqualStrings("p2", app.focus.?);
}

test "a click on a minimized pane's block restores it" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    try expectStatus(&s.screen, "▁", false);
    try app.setFocus("p1");
    try press(&s, "\x1bm");
    try expectStatus(&s.screen, "▁ ○ true", true);
    try clickText(&s, "▁");
    try expectEqualStrings("p1", app.focus.?);
    try expectStatus(&s.screen, "▁", false);
}

test "a click on an open pane's block minimizes it, focused or not; another brings it back" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    for ([_][]const u8{ "p0", "p1" }) |id| {
        const tag = try std.fmt.allocPrint(
            a,
            "{{\"pane\":\"{s}\",\"set\":[{{\"key\":\"title\",\"value\":\"name-{s}\"}}]}}",
            .{ id, id },
        );
        defer a.free(tag);
        try s.d.ok(&s.d.owner, "pane.tag", tag);
    }
    try s.screen.sync(s.d);
    try app.setFocus("p0");

    // Not focused: it goes, and the focus stays.
    try clickText(&s, "name-p1");
    try expect(app.shared.pane("p1").?.stash != null);
    try expectEqualStrings("p0", app.focus.?);
    try clickText(&s, "name-p1");
    try expect(app.shared.pane("p1").?.stash == null);
    try expectEqualStrings("p1", app.focus.?);

    // Focused: the focus moves on.
    try clickText(&s, "name-p1");
    try expect(app.shared.pane("p1").?.stash != null);
    try expectEqualStrings("p0", app.focus.?);
}

test "a click on a pane this screen hides brings it to view and does not minimize it" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    try s.d.ok(&s.d.owner, "pane.tag", "{\"pane\":\"p1\",\"set\":[{\"key\":\"title\",\"value\":\"behind\"}]}");
    try s.d.ok(&s.d.owner, "pane.float", "{\"workspace\":\"w0\",\"argv\":[\"true\"]}");
    try s.screen.sync(s.d);

    // A tile behind the zoomed one.
    try app.setFocus("p0");
    try app.run(.{ .local = .zoom });
    try expect(app.zoomed() != null);
    try clickText(&s, "behind");
    try expect(app.zoomed() == null);
    try expectEqualStrings("p1", app.focus.?);
    try expect(app.shared.pane("p1").?.stash == null);

    // A float of the hidden layer.
    try app.run(.{ .local = .toggle_floats });
    try expect(!app.visibleNow("p3"));
    try clickText(&s, "⊘");
    try expect(app.visibleNow("p3"));
    try expectEqualStrings("p3", app.focus.?);
    try expect(app.shared.pane("p3").?.stash == null);
}

test "a focused float that goes away leaves the focus on the zoomed pane" {
    const How = enum {
        minimized,
        /// With the whole float layer.
        hidden,
        removed,
        /// It hands the focus back to a tile that is now behind the zoom.
        with_back,
    };
    for (std.enums.values(How)) |how| {
        var s = try scene(160);
        defer s.deinit();
        const app = &s.screen.app;
        try s.d.ok(&s.d.owner, "pane.float", "{\"workspace\":\"w0\",\"argv\":[\"true\"]}");
        try s.screen.sync(s.d);
        try app.setFocus("p1");
        try app.run(.{ .local = .zoom });
        try app.setFocus("p3");
        switch (how) {
            .minimized => try press(&s, "\x1bm"),
            .hidden => try app.run(.{ .local = .toggle_floats }),
            .removed => try app.control(
                "{\"id\":2,\"item\":{\"type\":\"pane.removed\",\"data\":{\"pane\":\"p3\"}}}",
            ),
            .with_back => {
                app.overlay("p3").?.back = try a.dupe(u8, "p0");
                try press(&s, "\x1bm");
            },
        }
        try expectEqualStrings("p1", app.focus.?);
        try expectEqualStrings("p1", app.zoomed().?.stream.pane);
    }
}

test "a short line folds the minimized panes to a count, whose click lists them" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    try s.d.ok(&s.d.owner, "pane.tag", "{\"pane\":\"p0\",\"set\":[{\"key\":\"title\",\"value\":\"a rather long title\"}]}");
    try s.d.ok(&s.d.owner, "pane.tag", "{\"pane\":\"p1\",\"set\":[{\"key\":\"title\",\"value\":\"another long title\"}]}");
    try s.d.ok(&s.d.owner, "pane.stash", "{\"pane\":\"p0\"}");
    try s.d.ok(&s.d.owner, "pane.stash", "{\"pane\":\"p1\"}");
    try s.screen.sync(s.d);
    try app.resize(44, 24);
    try expectStatus(&s.screen, "▁ 2", true);

    try clickText(&s, "▁");
    const picker = &app.picker.?;
    try expect(picker.kind == .minimized);
    try expectEqual(@as(usize, 2), picker.items.items.len);
    try press(&s, "another\r");
    try expect(app.picker == null);
    try expectEqualStrings("p1", app.focus.?);
    try expect(app.shared.pane("p0").?.stash != null);
}

test "a minimized pane that needs you marks its workspace, and alt+a restores it" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    try s.d.ok(&s.d.owner, "pane.stash", "{\"pane\":\"p2\"}");
    try s.d.ok(
        &s.d.owner,
        "pane.attention",
        "{\"pane\":\"p2\",\"level\":\"urgent\",\"reason\":\"asks\"}",
    );
    try s.screen.sync(s.d);
    try expectStatus(&s.screen, "▲", true);
    try press(&s, "\x1ba");
    try expectEqualStrings("w1", app.active.?);
    try expectEqualStrings("p2", app.focus.?);
}

test "a minimized pane whose program ended shows how it ended, and no longer needs you" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    try s.d.ok(&s.d.owner, "pane.stash", "{\"pane\":\"p1\"}");
    try s.d.ok(&s.d.owner, "pane.attention", "{\"pane\":\"p1\",\"level\":\"warn\",\"reason\":\"asks\"}");
    try s.screen.sync(s.d);
    try expectStatus(&s.screen, "▁ ▲ true", true);

    for ([_]struct { []const u8, []const u8 }{
        .{ ",\"exit_code\":1", "▁ ✕ true" },
        .{ ",\"exit_code\":0", "▁ ● true" },
        // Killed by a signal: no code.
        .{ "", "▁ ✕ true" },
    }) |case| {
        const line = try std.fmt.allocPrint(
            a,
            "{{\"id\":2,\"item\":{{\"type\":\"pane.exited\",\"data\":{{\"pane\":\"p1\"{s}}}}}}}",
            .{case[0]},
        );
        defer a.free(line);
        try app.control(line);
        try expectStatus(&s.screen, case[1], true);
        try expect(!app.paneNeedsYou("p1"));
    }

    // A screen that attaches later reads it from the snapshot.
    const entity = try std.json.parseFromSlice(
        std.json.Value,
        a,
        "{\"pane\":\"p1\",\"session\":\"s0\",\"workspace\":\"w0\",\"stashed\":true," ++
            "\"stash_order\":1,\"exited\":true,\"exit_code\":0}",
        .{},
    );
    defer entity.deinit();
    try app.shared.paneEntity(entity.value);
    try expectStatus(&s.screen, "▁ ● true", true);
}

test "a minimized pane keeps its title, app glyph and format" {
    var s = try scene(160);
    defer s.deinit();
    const app = &s.screen.app;
    app.support.heavy = true;
    app.app_glyphs.catalogue = &.{.{ .name = "pi", .categories = &.{"Development"} }};
    try s.d.ok(&s.d.owner, "pane.stash", "{\"pane\":\"p1\"}");
    try s.screen.sync(s.d);

    // As the snapshot has it, then as the program changes it.
    const entity = try std.json.parseFromSlice(
        std.json.Value,
        a,
        "{\"pane\":\"p1\",\"session\":\"s0\",\"workspace\":\"w0\",\"stashed\":true," ++
            "\"stash_order\":1,\"process\":\"pi\",\"title\":\"pi - ade\",\"title_current\":true}",
        .{},
    );
    defer entity.deinit();
    try app.shared.paneEntity(entity.value);
    try expectStatus(&s.screen, "▁ ○ λ pi - ade", true);
    const key = top_line.statusKey(app);
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.title_changed\"," ++
            "\"data\":{\"pane\":\"p1\",\"title\":\"pi - fix\"}}}",
    );
    try expect(key != top_line.statusKey(app));
    try expectStatus(&s.screen, "▁ ○ λ pi - fix", true);

    try app.shared.applyConfig(
        "status",
        "{ \"segments\": [{ \"id\": \"venomx.panes\", " ++
            "\"format\": \"<{pane.border_title}> {pane.id}\" }] }",
    );
    try expectStatus(&s.screen, "▁ ○ λ <pi - fix> p1", true);

    // A new command makes the title stale.
    try app.shared.applyConfig("status", "{}");
    try app.control(
        "{\"id\":2,\"item\":{\"type\":\"pane.process_changed\"," ++
            "\"data\":{\"pane\":\"p1\",\"process\":\"top\"}}}",
    );
    try expectStatus(&s.screen, "▁ ○ top", true);
}
