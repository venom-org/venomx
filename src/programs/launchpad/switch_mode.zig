//! The launchpad's switch mode (`@`): every session, its workspaces in
//! number order and their panes, to move the screen that opened the menu
//! there or to close one. It reads `session.list`, `workspace.list`,
//! `pane.list`, `pane.get` and `screen.list`, and moves screens with
//! `screen.show`, `screen.focus` and `screen.switch`: public verbs only.
//! Switching session moves every screen of the session, as the session
//! picker does.

const std = @import("std");
const json = @import("proto").json;
const fuzzy = @import("../../core/root.zig").fuzzy;
const menu_cli = @import("cli.zig");
const errorCode = @import("../host.zig").errorCode;
const okValue = @import("../host.zig").okValue;
const Value = std.json.Value;

pub const Kind = enum { session, workspace, pane };

pub const Attention = struct { urgent: u32 = 0, warn: u32 = 0, info: u32 = 0 };

/// One listed thing.
pub const Row = struct {
    kind: Kind,
    session: []const u8,
    session_name: []const u8,
    /// The workspace's ID (workspace and pane rows).
    workspace: ?[]const u8 = null,
    number: u32 = 0,
    /// A session's or workspace's name; a pane's app.
    name: []const u8,
    /// A workspace's number as text, for matching.
    number_text: []const u8 = "",
    title: []const u8 = "",
    cwd: ?[]const u8 = null,
    /// Workspaces of a session, panes of a workspace.
    count: usize = 0,
    /// The screens showing a workspace (names, else IDs).
    shown_on: []const []const u8 = &.{},
    /// A session's roll-up, or a pane's own level counted once.
    attention: Attention = .{},
    stashed: bool = false,
    exited: bool = false,
    /// A pane row's pane.
    id: ?[]const u8 = null,
    /// The pane a move focuses: the pane itself, or a workspace's first
    /// tile (else float); null when there is none to focus.
    pane: ?[]const u8 = null,
};

/// Where the menu runs: the screen showing its pane and what that screen
/// shows.
pub const Here = struct {
    /// The menu's own pane ($VENOMX_PANE).
    own: ?[]const u8 = null,
    screen: ?[]const u8 = null,
    session: ?[]const u8 = null,
    workspace: ?[]const u8 = null,
};

pub const World = struct { rows: []Row, here: Here };

/// A count member: 0 when absent, negative or not an integer.
fn count(v: Value, key: []const u8) u32 {
    const n = json.int(v, key) orelse return 0;
    return if (n >= 0) @intCast(@min(n, std.math.maxInt(u32))) else 0;
}

fn items(v: ?Value) []const Value {
    const x = v orelse return &.{};
    return if (x == .array) x.array.items else &.{};
}

/// The rows from `session.list`'s sessions, each session's
/// `workspace.list` workspaces (same order) and `pane.list`'s panes:
/// each session, then its workspaces in number order, each followed by its
/// panes. Popups and drawers are left out.
pub fn build(
    a: std.mem.Allocator,
    sessions: []const Value,
    workspaces: []const []const Value,
    panes: []const Value,
) ![]Row {
    var out: std.ArrayList(Row) = .empty;
    errdefer out.deinit(a);
    for (sessions, workspaces) |s, ws| {
        const sid = json.str(s, "session") orelse continue;
        const given = json.str(s, "name") orelse "";
        const sname = if (given.len > 0) given else sid;
        var att: Attention = .{};
        if (s.object.get("attention")) |x| if (x == .object) {
            att = .{
                .urgent = count(x, "urgent"),
                .warn = count(x, "warn"),
                .info = count(x, "info"),
            };
        };
        try out.append(
            a,
            .{
                .kind = .session,
                .session = sid,
                .session_name = sname,
                .name = sname,
                .count = ws.len,
                .attention = att,
            },
        );
        for (ws) |w| {
            const wid = json.str(w, "workspace") orelse continue;
            const number = count(w, "number");
            var shown: std.ArrayList([]const u8) = .empty;
            for (items(w.object.get("screens"))) |x| if (x == .object) {
                if (json.str(x, "name") orelse json.str(x, "screen")) |n| try shown.append(a, n);
            };
            const at = out.items.len;
            try out.append(a, .{
                .kind = .workspace,
                .session = sid,
                .session_name = sname,
                .workspace = wid,
                .number = number,
                .name = json.str(w, "name") orelse "",
                .number_text = try std.fmt.allocPrint(a, "{d}", .{number}),
                .shown_on = try shown.toOwnedSlice(a),
            });
            var float: ?[]const u8 = null;
            for (panes) |p| {
                if (!std.mem.eql(u8, json.str(p, "workspace") orelse "", wid)) continue;
                const layer = json.str(p, "layer") orelse "tile";
                if (std.mem.eql(u8, layer, "popup") or std.mem.eql(u8, layer, "drawer")) continue;
                const pid = json.str(p, "pane") orelse continue;
                const stashed = json.flag(p, "stashed");
                const focusable = !stashed;
                if (focusable and out.items[at].pane == null and std.mem.eql(u8, layer, "tile"))
                    out.items[at].pane = pid;
                if (focusable and float == null and std.mem.eql(u8, layer, "float")) float = pid;
                out.items[at].count += 1;
                const level = json.str(p, "attention") orelse "none";
                try out.append(a, .{
                    .kind = .pane,
                    .session = sid,
                    .session_name = sname,
                    .workspace = wid,
                    .number = number,
                    .name = app(p),
                    .title = json.str(p, "title") orelse "",
                    .cwd = json.str(p, "cwd"),
                    .attention = .{
                        .urgent = @intFromBool(std.mem.eql(u8, level, "urgent")),
                        .warn = @intFromBool(std.mem.eql(u8, level, "warn")),
                        .info = @intFromBool(std.mem.eql(u8, level, "info")),
                    },
                    .stashed = stashed,
                    .exited = json.flag(p, "exited"),
                    .id = pid,
                    .pane = if (focusable) pid else null,
                });
            }
            if (out.items[at].pane == null) out.items[at].pane = float;
        }
    }

    return out.toOwnedSlice(a);
}

/// A pane's app: its foreground process, else its program's name, else
/// its title.
fn app(p: Value) []const u8 {
    if (json.str(p, "process")) |x| if (x.len > 0) return x;
    if (json.str(p, "argv0")) |x| if (x.len > 0) return std.fs.path.basename(x);
    return json.str(p, "title") orelse "";
}

/// How well `r` matches `query`; null when it does not.
pub fn score(r: Row, query: []const u8) ?i32 {
    const fields: []const []const u8 = switch (r.kind) {
        .session => &.{r.name},
        .workspace => &.{ r.name, r.number_text, r.session_name },
        .pane => &.{ r.name, r.title, r.cwd orelse "", r.session_name },
    };
    return fuzzy.scoreFields(fields, query);
}

/// How a row is named in a confirm or a notice.
pub fn label(a: std.mem.Allocator, row: Row) ![]const u8 {
    return switch (row.kind) {
        .session => std.fmt.allocPrint(a, "session {s}", .{row.name}),
        .workspace => if (row.name.len > 0)
            std.fmt.allocPrint(
                a,
                "workspace {d} {s} of {s}",
                .{ row.number, row.name, row.session_name },
            )
        else
            std.fmt.allocPrint(a, "workspace {d} of {s}", .{ row.number, row.session_name }),
        .pane => std.fmt.allocPrint(a, "pane {s} ({s})", .{ row.id orelse "", row.name }),
    };
}

/// The rows matching `query`, as indexes: with no query all of them in
/// order; else best first (fuzzy match over the name, a workspace's number,
/// a pane's title and cwd and the session's name), then in order.
pub fn rank(a: std.mem.Allocator, rows: []const Row, query: []const u8) ![]usize {
    const Scored = struct { index: usize, score: i32 };
    var scored: std.ArrayList(Scored) = .empty;
    defer scored.deinit(a);
    for (rows, 0..) |r, i| {
        const s = score(r, query) orelse continue;
        try scored.append(a, .{ .index = i, .score = s });
    }
    std.sort.insertion(Scored, scored.items, {}, struct {
        fn lt(_: void, x: Scored, y: Scored) bool {
            if (x.score != y.score) return x.score > y.score;
            return x.index < y.index;
        }
    }.lt);
    const out = try a.alloc(usize, scored.items.len);
    for (scored.items, out) |x, *o| o.* = x.index;
    return out;
}

/// What enter does with a row.
pub const Go = union(enum) {
    /// The screen is there already.
    stay,
    /// `screen.show`: a workspace of the screen's session.
    show: []const u8,
    /// `screen.focus`: a pane of the screen's session.
    focus: []const u8,
    /// `screen.switch` with `all`: every screen of this session moves to
    /// that session, each to the workspace it showed there last.
    switch_session: []const u8,
    /// Another session's workspace: `screen.switch` with `workspace` and
    /// `all`, so this screen lands on it and the others switch too.
    land: []const u8,
    /// Another session's pane: `screen.focus` with `all`, so this screen
    /// moves to the pane and the others switch too.
    across: []const u8,
    /// A minimized pane, of any session: the screen runs `restore-pane`.
    restore: []const u8,
};

pub fn plan(here: Here, row: Row) Go {
    const same = if (here.session) |s| std.mem.eql(u8, s, row.session) else false;
    if (row.kind == .session) return if (same) .stay else .{ .switch_session = row.session };
    if (row.kind == .pane and row.stashed) if (row.id) |p| return .{ .restore = p };
    if (same) {
        if (row.kind == .pane) if (row.pane) |p| return .{ .focus = p };
        const w = row.workspace.?;
        if (here.workspace) |x| if (row.kind == .workspace and std.mem.eql(u8, x, w)) return .stay;
        return .{ .show = w };
    }
    if (row.kind == .pane) if (row.pane) |p| return .{ .across = p };
    return .{ .land = row.workspace.? };
}

/// Why the world could not be read: a line for the menu, and the reply.
pub const Failed = struct { text: []const u8, reply: Value };

pub const Loaded = union(enum) { ok: World, failure: Failed };

/// Reads the world: every session the menu may read, its workspaces and
/// panes, and where the menu runs. Allocates in `ctx.a`.
pub fn load(ctx: *menu_cli.Ctx) !Loaded {
    const a = ctx.a;
    const listed = try ctx.request("session.list", .{});
    if (errorCode(listed)) |code| return .{ .failure = .{
        .text = try failText(a, "session.list", code, listed),
        .reply = listed,
    } };
    const sessions = items(okValue(listed).?.object.get("sessions"));
    const workspaces = try a.alloc([]const Value, sessions.len);
    for (sessions, workspaces) |s, *ws| {
        ws.* = &.{};
        const sid = json.str(s, "session") orelse continue;
        const v = try ctx.request("workspace.list", .{ .session = sid });
        if (errorCode(v) != null) continue;
        ws.* = items(okValue(v).?.object.get("workspaces"));
    }
    const pl = try ctx.request("pane.list", .{});
    if (errorCode(pl)) |code| return .{ .failure = .{
        .text = try failText(a, "pane.list", code, pl),
        .reply = pl,
    } };
    const rows = try build(
        a,
        sessions,
        workspaces,
        items(okValue(pl).?.object.get("panes")),
    );
    return .{ .ok = .{ .rows = rows, .here = try where(ctx) } };
}

/// The screen viewing the menu's pane and what it shows; empty when the
/// menu runs in no pane or no screen shows it.
fn where(ctx: *menu_cli.Ctx) !Here {
    const own = ctx.environ.getPosix("VENOMX_PANE") orelse return .{};
    var here: Here = .{ .own = own };
    const got = try ctx.request("pane.get", .{ .pane = own });
    if (errorCode(got) != null) return here;
    const viewers = items(okValue(got).?.object.get("screens"));
    if (viewers.len == 0 or viewers[0] != .string) return here;
    here.screen = viewers[0].string;
    const sl = try ctx.request("screen.list", .{});
    if (errorCode(sl) != null) return here;
    const screens = items(okValue(sl).?.object.get("screens"));
    for (screens) |x| if (std.mem.eql(u8, json.str(x, "screen") orelse "", here.screen.?)) {
        here.session = json.str(x, "session");
        here.workspace = json.str(x, "workspace");
    };
    return here;
}

/// Moves the menu's screen to `row`; null when it went, else why not.
pub fn go(ctx: *menu_cli.Ctx, here: Here, row: Row) !?[]const u8 {
    const a = ctx.a;
    const step = plan(here, row);
    if (step == .stay) return null;
    const screen = here.screen orelse return "no screen shows this menu: run it from a venomx pane";
    switch (step) {
        .stay => unreachable,
        .show => |w| return check(
            a,
            "screen.show",
            try ctx.request("screen.show", .{ .screen = screen, .workspace = w }),
        ),
        .focus => |p| return check(
            a,
            "screen.focus",
            try ctx.request("screen.focus", .{ .from_pane = here.own.?, .pane = p }),
        ),
        .restore => |p| return check(
            a,
            "screen.run",
            try ctx.request("screen.run", .{
                .from_pane = here.own.?,
                .command = "restore-pane",
                .args = try std.json.Stringify.valueAlloc(a, .{ .pane = p }, .{}),
            }),
        ),
        .switch_session => |s| return check(
            a,
            "screen.switch",
            try ctx.request("screen.switch", .{ .screen = screen, .session = s, .all = true }),
        ),
        .land => |w| return check(
            a,
            "screen.switch",
            try ctx.request("screen.switch", .{ .screen = screen, .workspace = w, .all = true }),
        ),
        .across => |p| return check(
            a,
            "screen.focus",
            try ctx.request(
                "screen.focus",
                .{ .from_pane = here.own.?, .pane = p, .all = true },
            ),
        ),
    }
}

/// Closes `row`: the session or workspace with every pane in it, or the
/// pane (terminated and removed). Null when done, else why not.
/// The built-in bind lets the menu close only in its own session: a
/// refusal says so in one line.
pub fn close(ctx: *menu_cli.Ctx, row: Row) !?[]const u8 {
    const a = ctx.a;
    const v = switch (row.kind) {
        .session => try ctx.request(
            "session.remove",
            .{ .session = row.session, .recursive = true },
        ),
        .workspace => try ctx.request(
            "workspace.remove",
            .{ .workspace = row.workspace.?, .recursive = true },
        ),
        .pane => try ctx.request("pane.kill", .{ .pane = row.id.?, .remove = true }),
    };
    const code = errorCode(v) orelse return null;
    if (std.mem.startsWith(u8, code, "denied"))
        return "not allowed here: the menu may close only in its own session";
    return try failText(a, @tagName(row.kind), code, v);
}

fn check(a: std.mem.Allocator, verb: []const u8, v: Value) !?[]const u8 {
    const code = errorCode(v) orelse return null;
    return try failText(a, verb, code, v);
}

fn failText(a: std.mem.Allocator, verb: []const u8, code: []const u8, v: Value) ![]const u8 {
    const e = v.object.get("error").?;
    const message = if (e == .object) json.str(e, "message") orelse code else code;
    return std.fmt.allocPrint(a, "{s}: {s}: {s}", .{ verb, code, message });
}

const testing = std.testing;

fn parse(a: std.mem.Allocator, text: []const u8) ![]const Value {
    const v = try std.json.parseFromSliceLeaky(Value, a, text, .{});
    return v.array.items;
}

test "rows: sessions, workspaces in order, panes; popups and drawers left out" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sessions = try parse(a,
        \\[{"session":"s0","name":"main","attention":{"urgent":1,"warn":0,"info":0}},
        \\ {"session":"s2","name":""}]
    );

    const ws0 = try parse(a,
        \\[{"workspace":"w0","name":"","number":1,"screens":[{"screen":"scr0","name":"left"}]},
        \\ {"workspace":"w3","name":"logs","number":2,"screens":[]}]
    );

    const ws2 = try parse(a,
        \\[{"workspace":"w5","name":"","number":1,"screens":[]}]
    );

    const panes = try parse(a,
        \\[{"pane":"p0","workspace":"w0","layer":"tile","title":"zsh","process":"nvim","cwd":"/src"},
        \\ {"pane":"p1","workspace":"w0","layer":"popup","title":"menu"},
        \\ {"pane":"p2","workspace":"w3","layer":"tile","stashed":true,"argv0":"/usr/bin/htop","attention":"warn"},
        \\ {"pane":"p3","workspace":"w3","layer":"float","title":"f"},
        \\ {"pane":"p4","session":"s2","layer":"drawer"}]
    );

    const rows = try build(a, sessions, &.{ ws0, ws2 }, panes);
    const kinds = [_]Kind{
        .session,
        .workspace,
        .pane,
        .workspace,
        .pane,
        .pane,
        .session,
        .workspace,
    };

    try testing.expectEqual(kinds.len, rows.len);
    for (kinds, rows) |k, r| try testing.expectEqual(k, r.kind);
    try testing.expectEqual(@as(u32, 1), rows[0].attention.urgent);
    try testing.expectEqualStrings("nvim", rows[2].name);
    try testing.expectEqualStrings("left", rows[1].shown_on[0]);
    try testing.expectEqualStrings("p0", rows[1].pane.?);
    // A stashed pane is not a focus target; the float is the workspace's.
    try testing.expectEqualStrings("htop", rows[4].name);
    try testing.expect(rows[4].pane == null);
    try testing.expectEqualStrings("p3", rows[3].pane.?);
    try testing.expectEqual(@as(usize, 2), rows[3].count);
    // An unnamed session shows its ID; an empty workspace has no target.
    try testing.expectEqualStrings("s2", rows[6].name);
    try testing.expect(rows[7].pane == null);
}

test "enter: show, focus, switch with every screen, or across sessions" {
    const here: Here = .{ .own = "p9", .screen = "scr0", .session = "s0", .workspace = "w0" };
    try testing.expect(
        plan(here, .{ .kind = .session, .session = "s0", .session_name = "", .name = "" }) == .stay,
    );

    try testing.expectEqualStrings(
        "s1",
        plan(
            here,
            .{ .kind = .session, .session = "s1", .session_name = "", .name = "" },
        ).switch_session,
    );

    try testing.expect(
        plan(
            here,
            .{
                .kind = .workspace,
                .session = "s0",
                .session_name = "",
                .name = "",
                .workspace = "w0",
                .pane = "p0",
            },
        ) == .stay,
    );

    try testing.expectEqualStrings(
        "w3",
        plan(
            here,
            .{
                .kind = .workspace,
                .session = "s0",
                .session_name = "",
                .name = "",
                .workspace = "w3",
                .pane = "p2",
            },
        ).show,
    );

    try testing.expectEqualStrings(
        "p2",
        plan(
            here,
            .{
                .kind = .pane,
                .session = "s0",
                .session_name = "",
                .name = "",
                .workspace = "w3",
                .pane = "p2",
            },
        ).focus,
    );

    // A minimized pane comes back, in this session or another.
    for ([_][]const u8{ "s0", "s1" }) |session| try testing.expectEqualStrings("p4", plan(here, .{
        .kind = .pane,
        .session = session,
        .session_name = "",
        .name = "",
        .workspace = "w3",
        .id = "p4",
        .stashed = true,
    }).restore);

    // Another session: a pane is focused, a workspace (empty too) landed on.
    try testing.expectEqualStrings(
        "p7",
        plan(
            here,
            .{ .kind = .pane, .session = "s1", .session_name = "", .name = "", .pane = "p7" },
        ).across,
    );
    try testing.expectEqualStrings(
        "w8",
        plan(
            here,
            .{
                .kind = .workspace,
                .session = "s1",
                .session_name = "",
                .name = "",
                .workspace = "w8",
            },
        ).land,
    );
}

test "rank: tree order without a query, best match first with one" {
    const a = testing.allocator;
    const rows = [_]Row{
        .{ .kind = .session, .session = "s0", .session_name = "main", .name = "main" },
        .{
            .kind = .workspace,
            .session = "s0",
            .session_name = "main",
            .name = "logs",
            .number_text = "1",
            .workspace = "w0",
        },
        .{
            .kind = .pane,
            .session = "s0",
            .session_name = "main",
            .name = "nvim",
            .title = "notes",
            .workspace = "w0",
        },
    };
    const all = try rank(a, &rows, "");
    defer a.free(all);
    try testing.expectEqualSlices(usize, &.{ 0, 1, 2 }, all);
    const logs = try rank(a, &rows, "logs");
    defer a.free(logs);
    try testing.expectEqualSlices(usize, &.{1}, logs);
    const vim = try rank(a, &rows, "vim");
    defer a.free(vim);
    try testing.expectEqualSlices(usize, &.{2}, vim);
}
