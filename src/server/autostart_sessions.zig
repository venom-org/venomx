//! `autostart.sessions`: sessions the server creates when it starts, each
//! with its workspaces laid out by a split tree.
//!
//! After any automatic restore, every declared session whose name no live
//! session has is created (`session.create`) and given its `tags`
//! (`session.tag`), then each of its workspaces is built by
//! `workspace.apply` with the entry's tree, in config order.
//! The calls run as the owner. A session that exists by name, restored or
//! not, is left as it is. A failure is logged and the next session tried;
//! `doctor` lists what became of each entry.

const std = @import("std");
const proto = @import("proto");
const cfg = @import("cfg");
const g = proto.grants;
const layout = @import("../core/root.zig").layout;
const Product = @import("product.zig").Product;
const sessions = @import("sessions.zig");
const workspace_apply = @import("workspace_apply.zig");
const spawn_env = @import("spawn_env.zig");
const spawn_check = @import("../core/root.zig").spawn_check;
const recovery_spec = @import("../recovery/root.zig").spec;
const max_tags = @import("tags.zig").max_tags;
const validKey = @import("tags.zig").validKey;
const validValue = @import("tags.zig").validValue;
const OnExit = @import("../core/root.zig").pane_policy.OnExit;
const Restore = @import("../core/root.zig").pane_policy.Restore;
const display_name = @import("../core/root.zig").display_name;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const Array = std.json.Array;

pub const max_sessions = 16;
pub const max_workspaces = 32;
/// The splits `workspace.apply` takes in one tree.
pub const max_depth = 5;

/// A `workspace.apply` tree node: a split `{axis, ratio?, children}` or a
/// leaf `{argv, program?, cwd?, env?, env_unset?, tags?, on_exit?, stash?,
/// restore?, restore_env?}`. `cwd` may also be `~` or `~/...`.
pub const Tree = struct {
    axis: ?layout.Axis = null,
    ratio: ?u16 = null,
    children: ?[]const Tree = null,
    argv: ?[]const []const u8 = null,
    program: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    env: ?cfg.StringMap = null,
    env_unset: ?[]const []const u8 = null,
    tags: ?cfg.StringMap = null,
    on_exit: ?OnExit = null,
    stash: ?bool = null,
    restore: ?Restore = null,
    restore_env: ?[]const []const u8 = null,

    /// Why `workspace.apply` would reject the tree's shape, if it would.
    fn invalid(self: Tree, depth: usize, leaves: *usize) ?[]const u8 {
        if (self.children) |ch| {
            if (depth == max_depth) return "more than 5 splits deep";
            if (ch.len != 2) return "a split has exactly two children";
            if (self.axis == null) return "a split needs axis";
            if (self.ratio) |r| if (!layout.validRatio(r)) return "ratio is 1 to 9999";
            inline for (.{
                "argv",
                "program",
                "cwd",
                "env",
                "env_unset",
                "tags",
                "on_exit",
                "stash",
                "restore",
                "restore_env",
            }) |f|
                if (@field(self, f) != null) return "a split takes no leaf fields";
            for (ch) |x| if (x.invalid(depth + 1, leaves)) |why| return why;
            return null;
        }

        if (self.axis != null or self.ratio != null) return "a leaf takes no axis or ratio";
        const argv = self.argv orelse return "a leaf needs argv";
        if (argv.len == 0) return "argv is empty";
        for (argv) |x| if (x.len == 0) return "an argv item is empty";
        if (self.cwd) |dir| if (dir.len == 0 or
            (dir[0] != '/' and !tilde(dir))) return "cwd is absolute, ~ or ~/...";
        if (envReason(
            if (self.env) |m| m.entries else &.{},
            self.env_unset orelse &.{},
        )) |why| return why;

        if (self.restore_env) |x| if (recovery_spec.listReason(
            x,
        ) != null) return "a restore_env name is invalid, repeated, reserved or credential-looking";

        if (self.tags) |m| if (tagsReason(m, true)) |why| return why;
        leaves.* += 1;
        if (leaves.* > workspace_apply.max_leaves) return "more than 32 leaves";
        return null;
    }

    /// The tree as `workspace.apply` takes it, `~` in a cwd made `home`.
    fn wire(self: Tree, a: std.mem.Allocator, home: []const u8) !Value {
        var o: ObjectMap = .empty;
        if (self.axis) |x| try o.put(a, "axis", .{ .string = @tagName(x) });
        if (self.ratio) |x| try o.put(a, "ratio", .{ .integer = x });
        if (self.children) |ch| {
            var arr = Array.init(a);
            for (ch) |x| try arr.append(try x.wire(a, home));
            try o.put(a, "children", .{ .array = arr });
        }
        if (self.argv) |x| try o.put(a, "argv", try strings(a, x));
        if (self.program) |x| try o.put(a, "program", .{ .string = x });
        if (self.cwd) |x| try o.put(
            a,
            "cwd",
            .{ .string = if (tilde(x)) try std.mem.concat(a, u8, &.{ home, x[1..] }) else x },
        );
        if (self.env) |m| try o.put(a, "env", try pairs(a, m, "name"));
        if (self.env_unset) |x| try o.put(a, "env_unset", try strings(a, x));
        if (self.tags) |m| try o.put(a, "tags", try pairs(a, m, "key"));
        if (self.on_exit) |x| try o.put(a, "on_exit", .{ .string = @tagName(x) });
        if (self.stash) |x| try o.put(a, "stash", .{ .bool = x });
        if (self.restore) |x| try o.put(a, "restore", .{ .string = @tagName(x) });
        if (self.restore_env) |x| try o.put(a, "restore_env", try strings(a, x));
        return .{ .object = o };
    }
};

/// Why a leaf's `env` and `env_unset` would fail the spawn's checks, if they would.
fn envReason(env: []const cfg.StringMap.Entry, unset: []const []const u8) ?[]const u8 {
    if (env.len > spawn_env.max_entries or unset.len > spawn_env.max_entries)
        return "more than 256 env or env_unset entries";
    var total: usize = 0;
    for (env, 0..) |e, i| {
        if (!spawn_check.nameSyntax(e.name))
            return "an env name is not a variable name (letters, digits, _)";
        if (std.mem.indexOfScalar(u8, e.value, 0) != null or e.value.len > spawn_env.max_value)
            return "an env value holds a NUL or is over 64 KiB";
        if (std.mem.startsWith(u8, e.name, "VENOMX_")) return "env names VENOMX_* are reserved";
        if (spawn_env.credential(e.name, e.value) != null)
            return "an env value looks like a credential";
        for (env[0..i]) |x| if (std.mem.eql(u8, x.name, e.name)) return "an env name is repeated";
        total += e.name.len + e.value.len + 2;
    }
    if (total > spawn_env.max_total) return "env is over 256 KiB";
    for (unset, 0..) |u, i| {
        if (!spawn_check.nameSyntax(u))
            return "an env_unset name is not a variable name (letters, digits, _)";
        if (std.mem.startsWith(u8, u, "VENOMX_")) return "env names VENOMX_* are reserved";
        for (unset[0..i]) |x| if (std.mem.eql(u8, x, u)) return "an env_unset name is repeated";
        for (env) |e| if (std.mem.eql(u8, e.name, u)) return "a name is in both env and env_unset";
    }
    return null;
}

/// Why `tags` break the tag rules, if they do. A pane's leave room for the
/// `owner` tag the server sets and the `app` tag it adds when none is given.
fn tagsReason(m: cfg.StringMap, pane: bool) ?[]const u8 {
    const spare: usize = if (!pane) 0 else if (m.get("app") != null) 1 else 2;
    if (m.entries.len + spare > max_tags) return "too many tags";
    for (m.entries, 0..) |e, i| {
        if (!validKey(e.name)) return "a tag key is invalid";
        if (!validValue(e.value)) return "a tag value is invalid";
        if (std.mem.eql(u8, e.name, "owner")) return "the owner tag is reserved";
        for (m.entries[0..i]) |x| if (std.mem.eql(
            u8,
            x.name,
            e.name,
        )) return "a tag key is repeated";
    }
    return null;
}

fn tilde(dir: []const u8) bool {
    return std.mem.eql(u8, dir, "~") or std.mem.startsWith(u8, dir, "~/");
}

fn strings(a: std.mem.Allocator, xs: []const []const u8) !Value {
    var arr = try Array.initCapacity(a, xs.len);
    for (xs) |x| arr.appendAssumeCapacity(.{ .string = x });
    return .{ .array = arr };
}

/// `{"k": "v"}` as the wire's `[{<name>: "k", value: "v"}]`.
fn pairs(a: std.mem.Allocator, m: cfg.StringMap, comptime name: []const u8) !Value {
    var arr = try Array.initCapacity(a, m.entries.len);
    for (m.entries) |e| {
        var o: ObjectMap = .empty;
        try o.put(a, name, .{ .string = e.name });
        try o.put(a, "value", .{ .string = e.value });
        arr.appendAssumeCapacity(.{ .object = o });
    }
    return .{ .array = arr };
}

pub const Workspace = struct {
    name: []const u8 = "",
    tree: Tree = .{},
};

pub const Session = struct {
    /// Unique among the entries; a live session of this name is left alone.
    name: []const u8 = "",
    /// Set on the session when it is created, by the `session.tag` rules.
    tags: ?cfg.StringMap = null,
    workspaces: []const Workspace = &.{},
};

/// Holds the last `failure` text; validation runs on one thread at a time.
var why_buf: [192]u8 = undefined;

/// Why the `autostart.sessions` list is invalid, if it is.
pub fn failure(list: []const Session) ?[]const u8 {
    if (list.len > max_sessions) return "more than 16 sessions";
    for (list, 0..) |s, i| {
        if (s.name.len == 0 or !display_name.valid(s.name))
            return whyText(i, null, "invalid session name");
        for (list[0..i]) |before| if (std.mem.eql(u8, before.name, s.name)) return whyText(
            i,
            null,
            "duplicate session name",
        );
        if (s.tags) |m| if (tagsReason(m, false)) |why| return whyText(i, null, why);
        if (s.workspaces.len > max_workspaces) return whyText(i, null, "more than 32 workspaces");
        for (s.workspaces, 0..) |w, j| {
            if (!display_name.valid(w.name)) return whyText(i, j, "invalid workspace name");
            var leaves: usize = 0;
            if (w.tree.invalid(0, &leaves)) |reason| return whyText(i, j, reason);
        }
    }
    return null;
}

fn whyText(session: usize, workspace: ?usize, reason: []const u8) []const u8 {
    return (if (workspace) |j|
        std.fmt.bufPrint(&why_buf, "session {d}, workspace {d}: {s}", .{ session, j, reason })
    else
        std.fmt.bufPrint(&why_buf, "session {d}: {s}", .{ session, reason })) catch reason;
}

fn exists(p: *const Product, name: []const u8) bool {
    for (p.sessions.items) |s| if (!s.removed and std.mem.eql(u8, s.name, name)) return true;
    return false;
}

/// What became of each declared session this server run, for `doctor`.
pub const Outcomes = struct {
    list: std.ArrayList(Outcome) = .empty,
    pub const State = enum { created, existed, failed };

    pub const Outcome = struct {
        name: []u8,
        state: State,
        /// The session id once created; why, when it failed.
        detail: []u8,
        /// The first workspace or tag call that failed, as "workspace 1: why".
        partial: ?[]u8 = null,

        fn note(o: *Outcome, a: std.mem.Allocator, comptime fmt: []const u8, args: anytype) !void {
            if (o.partial == null) o.partial = try std.fmt.allocPrint(a, fmt, args);
        }
    };

    pub fn deinit(self: *Outcomes, a: std.mem.Allocator) void {
        for (self.list.items) |o| {
            a.free(o.name);
            a.free(o.detail);
            if (o.partial) |x| a.free(x);
        }
        self.list.deinit(a);
    }

    fn add(
        self: *Outcomes,
        a: std.mem.Allocator,
        name: []const u8,
        state: State,
        detail: []const u8,
    ) !*Outcome {
        try self.list.ensureUnusedCapacity(a, 1);
        const n = try a.dupe(u8, name);
        errdefer a.free(n);
        self.list.appendAssumeCapacity(
            .{ .name = n, .state = state, .detail = try a.dupe(u8, detail) },
        );
        return &self.list.items[self.list.items.len - 1];
    }
};

/// Creates the declared sessions no live session names. Failures are
/// logged and kept for `doctor`, never the caller's error (but out of memory).
pub fn start(p: *Product, dispatcher: *proto.Dispatcher, list: []const Session) !void {
    if (list.len == 0 or p.shutting_down) return;
    var conn = proto.Connection.init(p.a, -1);
    conn.protocol = .ndjson;
    conn.ready = true;
    conn.max_frame = std.math.maxInt(u32);
    conn.output_limit = std.math.maxInt(usize);
    conn.registry = p.registry;
    conn.identity = .{ .principal = g.owner };
    defer {
        dispatcher.closed(&conn);
        conn.deinit();
    }

    const home = (try p.baseEnv()).get("HOME") orelse "/";
    const out = &p.autostart_sessions;
    for (list) |s| {
        if (exists(p, s.name)) {
            _ = try out.add(p.a, s.name, .existed, "");
            continue;
        }
        var arena = std.heap.ArenaAllocator.init(p.a);
        defer arena.deinit();
        const a = arena.allocator();
        var reply = try call(a, dispatcher, &conn, "session.create", .{ .name = s.name });
        const id = switch (reply) {
            .ok => |v| v.object.get("session").?.string,
            .failed => |why| {
                std.log.warn("autostart session {s}: not created: {s}", .{ s.name, why });
                _ = try out.add(p.a, s.name, .failed, why);
                continue;
            },
        };
        const o = try out.add(p.a, s.name, .created, id);
        if (s.tags) |m| {
            reply = try call(
                a,
                dispatcher,
                &conn,
                "session.tag",
                .{ .session = id, .set = try pairs(a, m, "key") },
            );
            if (reply == .failed) {
                std.log.warn("autostart session {s}: tags: {s}", .{ s.name, reply.failed });
                try o.note(p.a, "tags: {s}", .{reply.failed});
            }
        }
        for (s.workspaces, 0..) |w, i| {
            reply = try call(
                a,
                dispatcher,
                &conn,
                "workspace.apply",
                .{ .session = id, .name = w.name, .tree = try w.tree.wire(a, home) },
            );
            if (reply == .failed) {
                std.log.warn(
                    "autostart session {s}: workspace {d}: {s}",
                    .{ s.name, i, reply.failed },
                );
                try o.note(p.a, "workspace {d}: {s}", .{ i, reply.failed });
            }
        }
        std.log.info("autostart session {s}: created as {s}", .{ s.name, id });
    }
}

/// One doctor line per declared session: created, already there or failed.
pub fn doctor(r: *@import("cli").doctor.Report, p: *const Product) !void {
    const fix = try r.command("{s} config get --key autostart.sessions --json", r.tool);
    const list = p.autostart_sessions.list.items;
    if (list.len == 0)
        return r.add("autostart.sessions", .ok, "no autostart.sessions entries", fix);
    for (list, 0..) |o, i| {
        const id = try r.print("autostart.sessions.{d}", .{i});
        switch (o.state) {
            .existed => try r.add(
                id,
                .ok,
                try r.print("{s}: already there, left as it was", .{o.name}),
                fix,
            ),
            .failed => try r.addWhy(
                id,
                .warn,
                try r.print("{s}: not created: {s}", .{ o.name, o.detail }),
                "the server's log has the details; it is tried again at the next server start",
                fix,
            ),
            .created => if (o.partial) |why|
                try r.addWhy(
                    id,
                    .warn,
                    try r.print("{s}: created as {s}; {s}", .{ o.name, o.detail, why }),
                    "that part was not applied; the rest of the session was built",
                    fix,
                )
            else
                try r.add(id, .ok, try r.print("{s}: created as {s}", .{ o.name, o.detail }), fix),
        }
    }
}

const Reply = union(enum) { ok: Value, failed: []const u8 };

/// One call on `conn`, answered in this turn.
fn call(
    a: std.mem.Allocator,
    dispatcher: *proto.Dispatcher,
    conn: *proto.Connection,
    verb: []const u8,
    params: anytype,
) !Reply {
    conn.output.clearRetainingCapacity();
    const line = try std.json.Stringify.valueAlloc(
        a,
        .{ .id = 1, .verb = verb, .params = params },
        .{},
    );
    dispatcher.message(conn, .{ .ndjson = line }) catch |err| {
        if (err == error.OutOfMemory) return err;
        return .{ .failed = @errorName(err) };
    };
    const text = std.mem.trimEnd(u8, conn.output.items, "\n");
    const last = text[(if (std.mem.lastIndexOfScalar(u8, text, '\n')) |i| i + 1 else 0)..];
    const out = std.json.parseFromSliceLeaky(
        Value,
        a,
        last,
        .{ .allocate = .alloc_always },
    ) catch return .{ .failed = "no reply" };
    if (out != .object) return .{ .failed = "no reply" };
    if (out.object.get("ok")) |v| if (v == .object) return .{ .ok = v };
    if (out.object.get(
        "error",
    )) |e| if (e == .object) if (e.object.get("code")) |code| if (code == .string) return .{
        .failed = code.string,
    };
    return .{ .failed = "no reply" };
}

test "autostart session trees are checked like workspace.apply's" {
    const t = std.testing;
    const leaf: Tree = .{ .argv = &.{"zsh"} };
    const good: Session = .{
        .name = "main",
        .workspaces = &.{
            .{
                .name = "code",
                .tree = .{
                    .axis = .cols,
                    .ratio = 6000,
                    .children = &.{ .{ .argv = &.{"nvim"}, .cwd = "~/src" }, leaf },
                },
            },
        },
    };

    try t.expectEqual(@as(?[]const u8, null), failure(&.{good}));
    try t.expectEqualStrings("session 1: duplicate session name", failure(&.{ good, good }).?);
    try t.expect(failure(&.{.{ .name = "" }}) != null);
    for ([_]Tree{
        .{},
        .{ .argv = &.{} },
        .{ .argv = &.{"x"}, .ratio = 5000 },
        .{ .argv = &.{"x"}, .cwd = "rel" },
        .{ .axis = .cols, .children = &.{leaf} },
        .{ .children = &.{ leaf, leaf } },
        .{ .axis = .rows, .ratio = 10000, .children = &.{ leaf, leaf } },
        .{ .axis = .rows, .argv = &.{"x"}, .children = &.{ leaf, leaf } },
    }) |tree| try t.expect(
        failure(&.{.{ .name = "s", .workspaces = &.{.{ .tree = tree }} }}) != null,
    );

    try t.expectEqualStrings(
        "session 0, workspace 0: a split needs axis",
        failure(
            &.{.{ .name = "s", .workspaces = &.{.{ .tree = .{ .children = &.{ leaf, leaf } } }} }},
        ).?,
    );
}

test "autostart leaf env and tags and session tags are checked as the spawn checks them" {
    const t = std.testing;
    const E = cfg.StringMap.Entry;
    const ok: Tree = .{
        .argv = &.{"x"},
        .env = .{ .entries = &.{.{ .name = "EDITOR", .value = "nvim" }} },
        .env_unset = &.{"PAGER"},
        .restore_env = &.{"EDITOR"},
        .tags = .{ .entries = &.{.{ .name = "role", .value = "edit" }} },
    };

    try t.expectEqual(
        @as(?[]const u8, null),
        failure(
            &.{
                .{
                    .name = "s",
                    .tags = .{ .entries = &.{.{ .name = "signal", .value = "blue" }} },
                    .workspaces = &.{.{ .tree = ok }},
                },
            },
        ),
    );

    for ([_]Tree{
        .{ .argv = &.{"x"}, .env = .{ .entries = &.{E{ .name = "1BAD", .value = "" }} } },
        .{
            .argv = &.{"x"},
            .env = .{ .entries = &.{E{ .name = "VENOMX_SOCKET", .value = "/x" }} },
        },
        .{
            .argv = &.{"x"},
            .env = .{
                .entries = &.{ E{ .name = "A", .value = "1" }, E{ .name = "A", .value = "2" } },
            },
        },
        .{
            .argv = &.{"x"},
            .env = .{ .entries = &.{E{ .name = "A", .value = "1" }} },
            .env_unset = &.{"A"},
        },
        .{ .argv = &.{"x"}, .env_unset = &.{"A-B"} },
        .{ .argv = &.{"x"}, .restore_env = &.{"MY_TOKEN"} },
        .{ .argv = &.{"x"}, .tags = .{ .entries = &.{E{ .name = "owner", .value = "me" }} } },
        .{ .argv = &.{"x"}, .tags = .{ .entries = &.{E{ .name = "bad key", .value = "v" }} } },
    }) |tree| try t.expect(
        failure(&.{.{ .name = "s", .workspaces = &.{.{ .tree = tree }} }}) != null,
    );

    try t.expectEqualStrings(
        "session 0: the owner tag is reserved",
        failure(
            &.{.{ .name = "s", .tags = .{ .entries = &.{.{ .name = "owner", .value = "x" }} } }},
        ).?,
    );
}

test "an autostart tree becomes the workspace.apply tree, which plans" {
    const t = std.testing;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tree: Tree = .{ .axis = .cols, .children = &.{
        .{
            .argv = &.{"nvim"},
            .cwd = "~/src",
            .env = .{ .entries = &.{.{ .name = "A", .value = "1" }} },
            .tags = .{ .entries = &.{.{ .name = "role", .value = "edit" }} },
        },
        .{ .argv = &.{"zsh"}, .stash = true, .on_exit = .remove },
    } };
    const v = try tree.wire(a, "/home/u");
    var leaves: std.ArrayList(workspace_apply.Leaf) = .empty;
    try t.expect(try workspace_apply.plan(a, v, &leaves) == null);
    try t.expectEqual(@as(usize, 2), leaves.items.len);
    try t.expect(leaves.items[1].stash);
    const first = leaves.items[0].spec;
    try t.expectEqualStrings("/home/u/src", first.get("cwd").?.string);
    try t.expectEqualStrings("A", first.get("env").?.array.items[0].object.get("name").?.string);
    try t.expectEqualStrings("role", first.get("tags").?.array.items[0].object.get("key").?.string);
    try t.expectEqualStrings("remove", leaves.items[1].spec.get("on_exit").?.string);
}
