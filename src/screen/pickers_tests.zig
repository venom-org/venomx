//! What the leader opens: the workspace and session pickers, the quit
//! confirm, resize mode and lock, and the leader recipe itself. Screens
//! are `attach` Apps, answered by an in-process daemon where a case needs
//! one. The harness is `testing/harness.zig`.

const std = @import("std");
const pane_border = @import("pane_border.zig");
const a = std.testing.allocator;
const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const Value = std.json.Value;

const harness = @import("../testing/root.zig").harness;
const events = @import("../testing/root.zig").events;
const Daemon = harness.Daemon;
const Screen = harness.Screen;
const topology = harness.topology;
const screenHas = harness.screenHas;
const leaderLayers = harness.leaderLayers;

/// Answer the screen's queued preview reads with `text` as each pane's
/// rows, and drop them so `flush` sends only the rest.
fn answerPreview(c: *Screen, text: []const u8) !usize {
    var answered: usize = 0;
    var i: usize = 0;
    while (i < c.app.requests.items.len) {
        const r = c.app.requests.items[i];
        if (!std.mem.eql(u8, r.verb, "pane.capture_rows")) {
            i += 1;
            continue;
        }
        var params = try std.json.parseFromSlice(Value, a, r.params, .{});
        defer params.deinit();
        const line = try std.fmt.allocPrint(
            a,
            "{{\"id\":{d},\"ok\":{{\"pane\":\"{s}\",\"lines\":[\"{s} {s}\",\"\",\"\"]}}}}",
            .{
                r.id,
                params.value.object.get("pane").?.string,
                text,
                params.value.object.get("pane").?.string,
            },
        );
        defer a.free(line);
        a.free(r.params);
        _ = c.app.requests.orderedRemove(i);
        try c.app.control(line);
        answered += 1;
    }
    return answered;
}

test "leader w: the workspace picker lists workspaces, enter switches this screen only, esc closes" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    var one = try Screen.init(80, 24);
    defer one.deinit();
    var two = try Screen.init(80, 24);
    defer two.deinit();
    try one.sync(d);
    try two.sync(d);
    _ = try one.app.feedInput("\x02ww");
    try expect(one.app.picker != null);
    // Each workspace's number, pane count and what runs in it; this one here.
    const picker = &one.app.picker.?;
    try expect(picker.kind == .workspace);
    try expectEqual(@as(usize, 2), picker.items.items.len);
    for (picker.items.items, [_]usize{ 2, 1 }, 1..) |item, panes, n| {
        try expectEqual(n, item.number);
        try expectEqual(panes, item.panes);
        try expectEqualStrings("true", item.kind);
        try expectEqual(n == 1, item.here);
    }
    try expect(two.app.picker == null);
    // esc closes and changes nothing.
    try one.app.flushEscape();
    try expect(one.app.picker == null);
    try expectEqualStrings("w0", one.app.active.?);
    // Keys go to the picker, not the pane, while it is open; enter switches.
    _ = try one.app.feedInput("\x02ww");
    _ = try one.app.feedInput("\x1b[B");
    try expectEqual(@as(usize, 1), one.app.picker.?.selected);
    _ = try one.app.feedInput("\r");
    try expect(one.app.picker == null);
    try expectEqualStrings("w1", one.app.active.?);
    try expectEqualStrings("w0", two.app.active.?);
    // A digit goes to that workspace.
    _ = try one.app.feedInput("\x02ww");
    _ = try one.app.feedInput("1");
    try expect(one.app.picker == null);
    try expectEqualStrings("w0", one.app.active.?);
    // Only the preview reads panes; no workspace verb was asked.
    for (one.app.requests.items) |r| try expect(!std.mem.startsWith(u8, r.verb, "workspace."));
}

test "workspace picker: typing filters, the preview shows the selected workspace's pane rows" {
    const d = try Daemon.create();
    defer d.destroy();
    try topology(d);
    try d.ok(&d.owner, "workspace.rename", "{\"workspace\":\"w1\",\"name\":\"logs\"}");
    var one = try Screen.init(80, 24);
    defer one.deinit();
    try one.sync(d);
    _ = try one.app.feedInput("\x02ww");
    // The selected (current) workspace's two panes are read, and drawn.
    try expectEqual(@as(usize, 2), try answerPreview(&one, "row of"));
    try expect(try screenHas(&one, "row of p0"));
    try expect(try screenHas(&one, "row of p1"));
    // Typing filters by name; the selection moves to the match, whose pane
    // is read in its turn.
    _ = try one.app.feedInput("log");

    try expectEqual(@as(usize, 1), one.app.picker.?.matched);
    try expectEqualStrings("w1", one.app.picker.?.current().?.id);
    try expectEqual(@as(usize, 2), one.app.picker.?.items.items.len);
    try expect(try screenHas(&one, "logs"));
    try expectEqual(@as(usize, 1), try answerPreview(&one, "tail of"));
    try expect(try screenHas(&one, "tail of p2"));
    try expect(!try screenHas(&one, "row of p0"));
    // A late row for a workspace no longer previewed is dropped.
    try one.app.control("{\"id\":1,\"ok\":{\"pane\":\"p0\",\"lines\":[\"stale\"]}}");
    try expect(!try screenHas(&one, "stale"));
    // While it stays selected, the rows are read again.
    one.app.fixed_now = 1000 + 600;
    one.app.tick();
    try expectEqual(@as(usize, 1), try answerPreview(&one, "newer"));
    try expect(try screenHas(&one, "newer p2"));
    // Nothing matches: no row and nothing to go to.
    _ = try one.app.feedInput("zz");
    try expectEqual(@as(usize, 0), one.app.picker.?.matched);
    _ = try one.app.feedInput("\r");
    try expect(one.app.picker != null);
}

test "workspace picker: ctrl+r renames the selected workspace, ctrl+x twice closes it" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;
    _ = try one.app.feedInput("\x02ww");
    _ = try answerPreview(one, "");
    _ = try one.app.feedInput("\x1b[B");
    _ = try answerPreview(one, "");
    // ctrl+r swaps the picker for the rename box on the selected workspace.
    _ = try one.app.feedInput("\x12");
    try expect(one.app.picker == null);
    try expect(one.app.rename.?.kind == .workspace);
    _ = try one.app.feedInput("\x15build");
    try expectEqualStrings("build", one.app.rename.?.text.items);
    _ = try one.app.feedInput("\r");
    try expect(one.app.rename == null);
    try one.flush(d, &d.owner);
    try one.sync(d);
    _ = try one.app.feedInput("\x02ww");
    _ = try answerPreview(one, "");
    _ = try one.app.feedInput("\x1b[B");
    _ = try answerPreview(one, "");
    try expectEqualStrings("build", one.app.picker.?.current().?.label);
    // One ctrl+x asks; another key forgets it.
    _ = try one.app.feedInput("\x18");
    try expect(one.app.picker.?.closing);
    _ = try one.app.feedInput("\x1b[A");
    try expect(!one.app.picker.?.closing);
    _ = try one.app.feedInput("\x1b[B");
    _ = try answerPreview(one, "");
    // Twice closes it: the list follows the daemon.
    _ = try one.app.feedInput("\x18");
    _ = try one.app.feedInput("\x18");
    const last = one.app.requests.items[one.app.requests.items.len - 1];
    try expectEqualStrings("workspace.remove", last.verb);
    try expectEqualStrings("{\"workspace\":\"w1\",\"recursive\":true}", last.params);
    try one.app.control(
        events.workspaceRemoved("w1"),
    );

    try expectEqual(@as(usize, 1), one.app.picker.?.items.items.len);
    try expectEqualStrings("w0", one.app.picker.?.current().?.id);
}

/// Answer the screen's last `session.list` request.
fn answerSessions(c: *Screen) !void {
    const last = c.app.pending.items[c.app.pending.items.len - 1];
    try expectEqualStrings("session.list", last.verb);
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":{d},\"ok\":{{\"sessions\":[{{\"session\":\"s1\",\"name\":\"play\"," ++
            "\"tags\":[{{\"key\":\"kind\",\"value\":\"project\"}},{{\"key\":\"root\"," ++
            "\"value\":\"/home/u/src/play\"}}],\"attention\":{{\"urgent\":0,\"warn\":2," ++
            "\"info\":1}}}},{{\"session\":\"s0\",\"name\":\"work\"}}]}}}}",
        .{last.id},
    );
    defer a.free(line);
    try c.app.control(line);
}

test "leader s s: the session picker lists sessions, typing filters, enter re-attaches this screen, esc closes" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const one = &scene.screen;
    one.app.home = "/home/u";
    // The list is asked for, and shown when it arrives.
    _ = try one.app.feedInput("\x02ss");
    try expect(one.app.picker == null);
    try answerSessions(one);
    try expect(one.app.picker.?.kind == .session);
    try expectEqual(@as(usize, 2), one.app.picker.?.items.items.len);
    // Name, kind and root tags, and the attention roll-up over every level.
    const play = one.app.picker.?.items.items[1];
    try expectEqualStrings("play", play.label);
    try expectEqualStrings("project", play.kind);
    try expectEqualStrings("~/src/play", play.root);
    try expectEqual([3]u32{ 0, 2, 1 }, play.counts);
    // IDs in order, this session selected.
    try expectEqualStrings("s0", one.app.picker.?.items.items[0].id);
    try expectEqual(@as(usize, 0), one.app.picker.?.selected);
    // esc closes and changes nothing.
    try one.app.flushEscape();
    try expect(one.app.picker == null);
    try expect(one.app.quit == null and one.app.switch_to == null);
    // Enter on the attached session is a no-op.
    _ = try one.app.feedInput("\x02ss");
    try answerSessions(one);
    _ = try one.app.feedInput("\r");
    try expect(one.app.picker == null and one.app.quit == null and one.app.switch_to == null);
    // Enter on another one asks the transport to attach there.
    _ = try one.app.feedInput("\x02ss");
    try answerSessions(one);
    // Typing filters: the match comes first, the rest stays listed after it.
    _ = try one.app.feedInput("pl");
    try expectEqual(@as(usize, 1), one.app.picker.?.matched);
    try expectEqual(@as(usize, 2), one.app.picker.?.shown.items.len);
    _ = try one.app.feedInput("\r");
    try expect(one.app.picker == null);
    try expectEqualStrings("s1", one.app.switch_to.?);
    try expect(one.app.quit != null);
}

/// A left click (press and release) at 0-based column `x`, row `y`.
fn clickAt(c: *Screen, x: u16, y: u16) !void {
    var seq: [40]u8 = undefined;
    _ = try c.app.feedInput(
        try std.fmt.bufPrint(&seq, "\x1b[<0;{d};{d}M\x1b[<0;{d};{d}m", .{ x + 1, y + 1, x + 1, y + 1 }),
    );
}

/// The 0-based row of the drawn screen that holds `text`, if any.
fn rowOf(c: *Screen, text: []const u8) !?usize {
    const all = try c.drawn();
    defer a.free(all);
    var rows = std.mem.splitScalar(u8, all, '\n');
    var y: usize = 0;
    while (rows.next()) |row| : (y += 1)
        if (std.mem.indexOf(u8, row, text) != null) return y;
    return null;
}

test "a click on the session block drops the other sessions under it; a click on one switches to it" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const one = &scene.screen;
    one.app.home = "/home/u";
    // The session block starts the top line; the list is asked for.
    try clickAt(one, 1, 0);
    try expect(one.app.picker == null);
    try answerSessions(one);
    const picker = &one.app.picker.?;
    try expect(picker.kind == .session);
    try expectEqual(@as(?u16, 0), picker.anchor);
    // Only the other session, selected, in a box hung from the top line:
    // its border, the query line, then the row.
    try expectEqual(@as(usize, 1), picker.items.items.len);
    try expectEqualStrings("s1", picker.items.items[0].id);
    try expectEqual(@as(?usize, 1), try rowOf(one, "sessions"));
    try expectEqual(@as(?usize, 3), try rowOf(one, "play"));
    // A click on the border does nothing; one on the row switches every
    // screen of the session, as enter does.
    try clickAt(one, 3, 1);
    try expect(one.app.picker != null and one.app.switch_to == null);
    try clickAt(one, 3, 3);
    try expect(one.app.picker == null);
    try expectEqualStrings("s1", one.app.switch_to.?);
}

test "the session dropdown closes on esc, a click outside it or on the block; alone it says so" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const one = &scene.screen;
    for ([_]enum { escape, outside, block }{ .escape, .outside, .block }) |how| {
        try clickAt(one, 1, 0);
        try answerSessions(one);
        try expect(one.app.picker != null);
        const asked = one.app.pending.items.len;
        switch (how) {
            .escape => try one.app.flushEscape(),
            .outside => try clickAt(one, 60, 20),
            .block => try clickAt(one, 1, 0),
        }
        try expect(one.app.picker == null and one.app.switch_to == null);
        // The closing click asks for nothing: the block opens it again only
        // on the next click.
        try expectEqual(asked, one.app.pending.items.len);
    }

    // With no other session the dropdown opens and says so.
    try clickAt(one, 1, 0);
    const last = one.app.pending.items[one.app.pending.items.len - 1];
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":{d},\"ok\":{{\"sessions\":[{{\"session\":\"s0\",\"name\":\"work\"}}]}}}}",
        .{last.id},
    );
    defer a.free(line);
    try one.app.control(line);
    try expectEqual(@as(usize, 0), one.app.picker.?.items.items.len);
    try expectEqual(@as(?usize, 3), try rowOf(one, "no other sessions"));
}

/// Whether the screen has a queued request for `verb` whose params hold `part`.
fn queued(c: *Screen, verb: []const u8, part: []const u8) bool {
    for (c.app.requests.items) |r| if (std.mem.eql(u8, r.verb, verb) and
        std.mem.indexOf(u8, r.params, part) != null) return true;
    return false;
}

test "leader s N: the new-session box makes a named session whose shell starts in the cwd" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;
    one.app.home = "/";

    // Name first; the focused pane reports no directory, so cwd is empty.
    _ = try one.app.feedInput("\x02sN");
    try expect(one.app.new_session_box != null);
    try expect(try screenHas(one, "new session"));
    try expect(try screenHas(one, "the server's working directory"));

    // A relative cwd is refused in the box: nothing is sent.
    _ = try one.app.feedInput("api\ttmp\r");
    try expect(one.app.new_session_box != null);
    try expect(try screenHas(one, "cwd: an absolute path"));
    try expect(!queued(one, "session.create", ""));

    // `~` starts at home; esc would have cancelled, enter makes it.
    _ = try one.app.feedInput("\x15~/tmp\r");
    try expect(one.app.new_session_box == null);
    try expect(queued(one, "session.create", "\"name\":\"api\""));
    try harness.answerFirst(d, &scene.conn, &one.app);
    try expect(queued(one, "session.tag", "{\"key\":\"root\",\"value\":\"/tmp\"}"));
    try expect(queued(one, "workspace.create", "\"cwd\":\"/tmp\""));
    try harness.answer(d, &scene.conn, &one.app, .{});
    try expectEqualStrings("s1", one.app.switch_to.?);

    var list = try harness.okValue(d, &scene.conn, "session.list", "{}");
    defer list.deinit();
    const made = list.value.object.get("ok").?.object.get("sessions").?.array.items[1];
    try expectEqualStrings("api", made.object.get("name").?.string);
    const tag = made.object.get("tags").?.array.items[0].object;
    try expectEqualStrings("root", tag.get("key").?.string);
    try expectEqualStrings("/tmp", tag.get("value").?.string);
}

test "a paste lands in the open input line, cleaned and within its limit, else in the pane" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const one = &scene.screen;
    one.app.home = "/";
    const p0 = try harness.paneLive(&one.app, one.app.focus.?, 40, 10);

    // The new-session box, both lines: a line break is a space, never enter.
    _ = try one.app.feedInput("\x02sN\x1b[200~my\napi\x1b[201~\t\x1b[200~/tmp\r\n\x1b[201~");
    const box = &one.app.new_session_box.?;
    try expectEqualStrings("my api", box.name.items);
    try expectEqualStrings("/tmp ", box.cwd.value());
    _ = try one.app.feedInput("\x1b");
    try one.app.flushEscape();

    // The rename box keeps its byte limit.
    const xs: [200]u8 = @splat('x');
    const long = try std.fmt.allocPrint(a, "\x02wr\x15\x1b[200~{s}\x1b[201~", .{&xs});
    defer a.free(long);
    _ = try one.app.feedInput(long);
    try expectEqualStrings(xs[0..128], one.app.rename.?.text.items);
    _ = try one.app.feedInput("\x1b");
    try one.app.flushEscape();

    // The picker filters on the pasted query.
    _ = try one.app.feedInput("\x02ww\x1b[200~zz\tq\x1b[201~");
    try expectEqualStrings("zz q", one.app.picker.?.query.items);
    try expectEqual(@as(usize, 0), one.app.picker.?.matched);
    _ = try one.app.feedInput("\x1b");
    try one.app.flushEscape();

    // The prompt takes the text and runs nothing.
    _ = try one.app.feedInput("\x02:\x1b[200~detach\r\x1b[201~");
    try expectEqualStrings("detach ", one.app.prompt.line.?.items);
    try expect(one.app.quit == null);
    _ = try one.app.feedInput("\x1b");
    try one.app.flushEscape();
    try expect(one.app.modal() == null);

    // None of it reached the pane; with no box open, a paste does.
    for (p0.stream.outbox.items) |o| o.deinit(a);
    p0.stream.outbox.clearRetainingCapacity();
    _ = try one.app.feedInput("\x1b[200~hi\x1b[201~");
    try expectEqual(@as(usize, 1), p0.stream.outbox.items.len);
    try expectEqualStrings("hi", p0.stream.outbox.items[0].payload);
}

test "leader s N: the cwd line starts at the focused pane's directory, never another host's" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const one = &scene.screen;
    one.app.home = "/home/u";
    one.app.local_host = "box";
    const p0 = try harness.paneLive(&one.app, one.app.focus.?, 40, 10);

    try p0.stream.vt.?.feed("\x1b]7;file://box/home/u/src\x07");
    _ = try one.app.feedInput("\x02sN");
    try expectEqualStrings("~/src", one.app.new_session_box.?.cwd.value());
    _ = try one.app.feedInput("\x1b");
    try one.app.flushEscape();
    try expect(one.app.new_session_box == null);

    try p0.stream.vt.?.feed("\x1b]7;file://other/srv\x07");
    _ = try one.app.feedInput("\x02sN");
    try expectEqualStrings("", one.app.new_session_box.?.cwd.value());
}

test "leader s N: a cwd the server cannot enter leaves no session behind" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;

    _ = try one.app.feedInput("\x02sN\t/no/such/dir\r");
    try harness.answer(d, &scene.conn, &one.app, .{});
    try expect(one.app.switch_to == null);
    try expect(try screenHas(one, "new-session: not_found.cwd"));

    var list = try harness.okValue(d, &scene.conn, "session.list", "{}");
    defer list.deinit();
    const sessions = list.value.object.get("ok").?.object.get("sessions").?.array.items;
    try expectEqual(@as(usize, 1), sessions.len);
}

test "leader s N: the cwd line lists directories; tab picks, esc closes the list, then the box" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const d = scene.d;
    const one = &scene.screen;
    const tree: @import("venom-term").widgets.testing.FakeTree = .{ .dirs = &.{
        .{ .path = "/", .children = &.{ "data", "tmp" } },
        .{ .path = "/tmp", .children = &.{ "scratch-one", "scratch-two" } },
    } };
    one.app.home = "/";
    one.app.dir_fs = tree.fs();

    // `~/` lists the home's directories under the line.
    _ = try one.app.feedInput("\x02sNapi\t\x15~/");
    const box = &one.app.new_session_box.?;
    try expect(box.listOpen());
    try expect(try screenHas(one, "data/"));

    // down, then tab picks `tmp`: the line ends in `/` and lists its children.
    _ = try one.app.feedInput("\x1b[B\t");
    try expectEqualStrings("~/tmp/", box.cwd.value());
    try expect(try screenHas(one, "scratch-two/"));

    // esc closes the list and not the box; tab moves to the name line again.
    _ = try one.app.feedInput("\x1b");
    try one.app.flushEscape();
    try expect(one.app.new_session_box != null);
    try expect(!box.listOpen());
    try expect(!try screenHas(one, "scratch-two/"));
    _ = try one.app.feedInput("\t");
    try expect(box.at == .name);

    // enter makes the session in the typed directory.
    _ = try one.app.feedInput("\r");
    try expect(one.app.new_session_box == null);
    try expect(queued(one, "session.create", "\"name\":\"api\""));
    try harness.answerFirst(d, &scene.conn, &one.app);
    try expect(queued(one, "workspace.create", "\"cwd\":\"/tmp/\""));

    // With the list open, the first esc closes it and the second the box.
    _ = try one.app.feedInput("\x02sN\t\x15~/");
    try expect(one.app.new_session_box.?.listOpen());
    _ = try one.app.feedInput("\x1b");
    try one.app.flushEscape();
    try expect(one.app.new_session_box != null);
    _ = try one.app.feedInput("\x1b");
    try one.app.flushEscape();
    try expect(one.app.new_session_box == null);
}

test "the quit confirm counts the panes that end: one pane ends, three panes end" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const one = &scene.screen;
    for ([_]struct { []const u8, usize }{
        .{ "[{\"pane\":\"p0\"}]", 1 },
        .{
            "[{\"pane\":\"p0\"},{\"pane\":\"p1\"},{\"pane\":\"p2\"},{\"pane\":\"p3\"," ++
                "\"exited\":true}]",
            3,
        },
    }) |case| {
        try one.app.run(.{ .local = .quit });
        const list = one.app.pending.items[one.app.pending.items.len - 1];
        try expectEqualStrings("pane.list", list.verb);
        const line = try std.fmt.allocPrint(
            a,
            "{{\"id\":{d},\"ok\":{{\"panes\":{s}}}}}",
            .{ list.id, case[0] },
        );
        defer a.free(line);
        try one.app.control(line);
        const stop = one.app.session_close.?;
        try expect(stop.server);
        try expectEqual(case[1], stop.panes);
        try one.app.flushEscape();
        try expect(one.app.session_close == null);
    }
}

test "a stale or repeated session.list reply opens no second picker" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const one = &scene.screen;
    // leader s twice asks twice; the first reply opens the picker, the second is stale.
    _ = try one.app.feedInput("\x02ss");
    _ = try one.app.feedInput("\x02ss");
    const second = one.app.pending.items[one.app.pending.items.len - 1];
    try answerSessions(one);
    try expect(one.app.picker != null);
    one.app.picker.?.selected = 0;
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":{d},\"ok\":{{\"sessions\":[{{\"session\":\"s9\"}}]}}}}",
        .{second.id},
    );
    defer a.free(line);
    try one.app.control(line);
    try expectEqual(@as(usize, 2), one.app.picker.?.items.items.len);
    // A reply that lands over the command prompt is dropped.
    try one.app.flushEscape();
    _ = try one.app.feedInput("\x02:");
    try expect(one.app.prompt.line != null);
    try one.app.control(line);
    try expect(one.app.picker == null and one.app.prompt.line != null);
}

test "a session.list error reply says so and opens nothing" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const one = &scene.screen;
    _ = try one.app.feedInput("\x02ss");
    const last = one.app.pending.items[one.app.pending.items.len - 1];
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":{d},\"error\":{{\"code\":\"denied.read\"}}}}",
        .{last.id},
    );
    defer a.free(line);
    try one.app.control(line);
    try expect(one.app.picker == null);
    try expect(std.mem.indexOf(u8, one.app.message.items, "denied.read") != null);
}

test "session picker ctrl+x asks before closing a session with panes; y closes, esc keeps" {
    var scene = try harness.Scene.init(80, 24);
    defer scene.deinit();
    const one = &scene.screen;
    _ = try one.app.feedInput("\x02ss");
    try answerSessions(one);
    _ = try one.app.feedInput("\x18");
    try expect(one.app.picker == null);
    const get = one.app.pending.items[one.app.pending.items.len - 1];
    try expectEqualStrings("session.get", get.verb);
    const line = try std.fmt.allocPrint(
        a,
        "{{\"id\":{d},\"ok\":{{\"session\":\"s0\",\"name\":\"work\"," ++
            "\"workspaces\":[{{\"workspace\":\"w0\"}},{{\"workspace\":\"w1\"}}]}}}}",
        .{get.id},
    );

    defer a.free(line);
    try one.app.control(line);
    const ask = one.app.session_close.?;
    try expectEqualStrings("work", ask.name);
    try expectEqual(@as(usize, 2), ask.workspaces);
    try expectEqual(@as(usize, 3), ask.panes);
    // Other keys are swallowed; esc keeps it.
    _ = try one.app.feedInput("x");
    try expect(one.app.session_close != null);
    try one.app.flushEscape();
    try expect(one.app.session_close == null);
    // Asked again, y closes it with everything in it.
    _ = try one.app.feedInput("\x02sx");
    const again = one.app.pending.items[one.app.pending.items.len - 1];
    const line2 = try std.fmt.allocPrint(
        a,
        "{{\"id\":{d},\"ok\":{{\"session\":\"s0\",\"name\":\"work\"," ++
            "\"workspaces\":[{{\"workspace\":\"w0\"}}]}}}}",
        .{again.id},
    );

    defer a.free(line2);
    try one.app.control(line2);
    _ = try one.app.feedInput("y");
    const last = one.app.requests.items[one.app.requests.items.len - 1];
    try expectEqualStrings("session.remove", last.verb);
    try expectEqualStrings("{\"session\":\"s0\",\"recursive\":true}", last.params);
}

test "resize mode tags each pane with its size; resize mode and lock change no pane size" {
    var scene = try harness.Scene.init(190, 50);
    defer scene.deinit();
    const c = &scene.screen;
    const p0 = c.app.pane("p0").?;
    const p1 = c.app.pane("p1").?;
    const r0 = p0.rect;
    const r1 = p1.rect;
    const frames = p0.stream.outbox.items.len;
    // Resize mode: the focused pane's size, as a chip on its border.
    _ = try c.app.feedInput("\x02r");
    {
        const s = try c.drawn();
        defer a.free(s);
        var buf: [32]u8 = undefined;
        const focused = if (std.mem.eql(u8, c.app.focus.?, "p0")) r0 else r1;
        const tag = pane_border.sizeTag(&buf, focused.width, focused.height, true);
        try expect(std.mem.indexOf(u8, s, tag) != null);
    }

    _ = try c.app.feedInput("\x1b");
    c.app.endLeader();
    // Lock: no pane moves or resizes, and no frame goes out; leader Q unlocks.
    _ = try c.app.feedInput("\x02Q");
    try expect(c.app.locked());
    try expectEqual(r0, p0.rect);
    try expectEqual(r1, p1.rect);
    try expectEqual(frames, p0.stream.outbox.items.len);
    _ = try c.app.feedInput("\x02Q");
    try expect(!c.app.locked());
}

test "the leader recipe is a valid keys config" {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const layers = try leaderLayers(arena.allocator());
    try expect(
        try @import("../core/root.zig").keys.invalid(
            arena.allocator(),
            layers.config,
            .file,
        ) == null,
    );
}
