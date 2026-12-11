//! The launchpad's command mode (`>`): the screen's key actions and
//! venomx's verbs, the list the `:` prompt offers, named and matched the
//! same way. An action (`zoom`, `pane-to-workspace 3`, `focus --when
//! app=tasks`) runs in the screen that shows the menu: `screen.run` from
//! the menu's own pane, its words as a bind's args. A verb line
//! (`pane.kill --pane p3`) the menu sends itself, with its own rights;
//! `pane`, `workspace` and `session` default to the pane it opened beside.

const std = @import("std");
const prompt = @import("../../screen/root.zig").command_prompt;
const menu_cli = @import("cli.zig");
const errorCode = @import("../host.zig").errorCode;
const json = @import("proto").json;
const keys = @import("../../core/root.zig").keys;
const Value = std.json.Value;

pub const Candidate = prompt.Candidate;

/// Every action and verb, actions first.
pub fn load(a: std.mem.Allocator) ![]Candidate {
    return prompt.all(a);
}

/// The candidates `query` matches, best first (`prompt.matches`).
pub fn rank(a: std.mem.Allocator, all: []const Candidate, query: []const u8) ![]Candidate {
    return prompt.matches(a, all, query);
}

/// The line that runs: `query` with its first word, while still typed,
/// replaced by the picked candidate's name.
pub fn lineOf(a: std.mem.Allocator, query: []const u8, picked: Candidate) ![]const u8 {
    const h = prompt.head(query);
    if (!h.typing) return query;
    return a.dupe(u8, picked.name);
}

/// Runs `line` (its first word `picked`'s name). Null when it went, else
/// why not. `near` is the pane the menu opened beside.
pub fn run(
    ctx: *menu_cli.Ctx,
    line: []const u8,
    picked: Candidate,
    near: ?[]const u8,
) !?[]const u8 {
    const a = ctx.a;
    const v = picked.verb orelse {
        const own = ctx.environ.getPosix("VENOMX_PANE") orelse
            return "no screen shows this menu: run it from a venomx pane";
        const given = try prompt.numbered(a, line) orelse try whenArgs(a, line);
        const reply = if (given) |r| switch (r) {
            .ok => |args| try ctx.request(
                "screen.run",
                .{ .from_pane = own, .command = picked.name, .args = args },
            ),
            .bad => |b| return try std.fmt.allocPrint(a, "{s}{s}", .{ b.why, b.what }),
        } else try ctx.request("screen.run", .{ .from_pane = own, .command = picked.name });
        return check(a, "screen.run", reply);
    };

    const text = switch (try prompt.args(a, v, line)) {
        .ok => |x| x,
        .bad => |b| return try std.fmt.allocPrint(a, "{s}{s}", .{ b.why, b.what }),
    };
    const params = try std.json.parseFromSliceLeaky(Value, a, text, .{});
    if (try fill(ctx, params, near)) |why| return why;
    return check(a, v.name, try ctx.request(v.name, params));
}

/// A `focus --when k=v` or `stash-toggle --when k=v` line (more pairs
/// comma-separated or in more `--when` flags) as its bind args:
/// `{"when":{"k":"v"}}`. Null for any other action.
fn whenArgs(a: std.mem.Allocator, line: []const u8) !?prompt.Args {
    const name = prompt.head(line).word;
    if (!std.mem.eql(u8, name, "focus") and !std.mem.eql(u8, name, "stash-toggle")) return null;
    const c = keys.parseCommand(std.mem.trim(u8, line, " ")) orelse
        return .{ .bad = .{ .why = "needs --when k=v" } };
    if (c != .tagged) return .{ .bad = .{ .why = "needs --when k=v" } };
    var when: std.json.ObjectMap = .empty;
    defer when.deinit(a);
    for (keys.tagAction(c.tagged).when) |t| try when.put(a, t.key, .{ .string = t.value });
    const args = .{ .when = Value{ .object = when } };
    return .{ .ok = try std.json.Stringify.valueAlloc(a, args, .{}) };
}

/// Fills the `{pane}`, `{workspace}` and `{session}` values a verb line
/// left out with the pane the menu opened beside. Null when done.
fn fill(ctx: *menu_cli.Ctx, params: Value, near: ?[]const u8) !?[]const u8 {
    var it = params.object.iterator();
    var info: ?menu_cli.PaneInfo = null;
    while (it.next()) |e| {
        if (e.value_ptr.* != .string) continue;
        const s = e.value_ptr.string;
        const which = for ([_][]const u8{ "{pane}", "{workspace}", "{session}" }, 0..) |x, i| {
            if (std.mem.eql(u8, s, x)) break i;
        } else continue;
        const id = near orelse return try std.fmt.allocPrint(ctx.a, "needs --{s}", .{e.key_ptr.*});
        if (info == null) info = switch (try menu_cli.paneInfo(ctx, id)) {
            .ok => |x| x,
            .failure => |f| return f.message,
        };
        e.value_ptr.* = .{ .string = switch (which) {
            0 => info.?.pane,
            1 => info.?.workspace,
            else => info.?.session,
        } };
    }
    return null;
}

fn check(a: std.mem.Allocator, verb: []const u8, v: Value) !?[]const u8 {
    const code = errorCode(v) orelse return null;
    const e = v.object.get("error").?;
    const message = if (e == .object) json.str(e, "message") orelse code else code;
    return try std.fmt.allocPrint(a, "{s}: {s}: {s}", .{ verb, code, message });
}

test "the typed first word becomes the picked name; a finished one stays" {
    const a = std.testing.allocator;
    const zoom: Candidate = .{ .name = "zoom", .summary = "", .grant = "local" };
    const typed = try lineOf(a, "zo", zoom);
    defer a.free(typed);
    try std.testing.expectEqualStrings("zoom", typed);
    try std.testing.expectEqualStrings("zoom --x 1", try lineOf(a, "zoom --x 1", zoom));
}

test "a --when line becomes the bind's when args; other actions have none" {
    const a = std.testing.allocator;
    const got = (try whenArgs(a, "stash-toggle --when app=tasks,lane=a")).?.ok;
    defer a.free(got);
    try std.testing.expectEqualStrings("{\"when\":{\"app\":\"tasks\",\"lane\":\"a\"}}", got);
    try std.testing.expect((try whenArgs(a, "focus")).? == .bad);
    try std.testing.expect(try whenArgs(a, "zoom") == null);
}
