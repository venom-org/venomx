//! A pane's saved spawn spec: how restore treats it. `archive` (the default)
//! restores it as an inspectable exited archive; `relaunch` starts its
//! program again, with the saved argv, program, cwd (for a shell, the
//! directory it last reported at checkpoint time, else its process's; for any
//! other program, the one it started in) and the environment
//! entries named in the pane's `restore_env` or in `recovery.env_keep`,
//! under the pane's saved tags.
//! The spec is set at creation (`restore` on the spawn verbs and
//! `workspace.apply` leaves) and changed later with `pane.set_restore`, so a
//! product can store a resume command it only learns after the start.

const std = @import("std");
const proto = @import("proto");
const json = proto.json;
const spawn_env = @import("../server/root.zig").spawn_env;
const spawn_check = @import("../core/root.zig").spawn_check;
const Value = std.json.Value;
const ObjectMap = std.json.ObjectMap;
const eq = std.mem.eql;

const Restore = @import("../core/root.zig").pane_policy.Restore;
pub const Env = spawn_env.Var;
/// Bounds that hold on the wire and on disk.
pub const max_argv = 1024;
pub const max_env = 64;

pub const Spec = struct {
    mode: Restore = .archive,
    argv: []const []const u8,
    program: ?[]const u8 = null,
    cwd: ?[]const u8 = null,
    /// The spawn request's env entries. A live pane holds all of them; only
    /// those `keeps` names are written to a checkpoint.
    env: []const Env = &.{},
    /// The pane's `restore_env`: variable names whose values a checkpoint
    /// keeps, on top of `recovery.env_keep`.
    keep: []const []const u8 = &.{},

    /// A deep copy of the given fields.
    pub fn create(a: std.mem.Allocator, from: Spec) !*Spec {
        const self = try a.create(Spec);
        self.* = .{ .mode = from.mode, .argv = &.{} };
        errdefer self.destroy(a);
        self.argv = try dupeStrings(a, from.argv);
        if (from.program) |x| self.program = try a.dupe(u8, x);
        if (from.cwd) |x| self.cwd = try a.dupe(u8, x);
        self.env = try dupeEnv(a, from.env);
        self.keep = try dupeStrings(a, from.keep);
        return self;
    }

    pub fn destroy(self: *Spec, a: std.mem.Allocator) void {
        freeStrings(a, self.argv);
        if (self.program) |x| a.free(x);
        if (self.cwd) |x| {
            std.crypto.secureZero(u8, @constCast(x));
            a.free(x);
        }
        freeEnv(a, self.env);
        freeStrings(a, self.keep);
        a.destroy(self);
    }

    /// Replaces argv (and drops `program`, which named the old argv's file).
    pub fn setArgv(self: *Spec, a: std.mem.Allocator, argv: []const []const u8) !void {
        const next = try dupeStrings(a, argv);
        freeStrings(a, self.argv);
        if (self.program) |x| a.free(x);
        self.argv = next;
        self.program = null;
    }

    /// Replaces the `restore_env` names.
    pub fn setKeep(self: *Spec, a: std.mem.Allocator, keep: []const []const u8) !void {
        const next = try dupeStrings(a, keep);
        freeStrings(a, self.keep);
        self.keep = next;
    }

    /// Whether a checkpoint keeps the value of `name`: the pane's
    /// `restore_env` or the config's `env_keep` names it.
    pub fn keeps(self: *const Spec, config: []const []const u8, name: []const u8) bool {
        for (self.keep) |k| if (eq(u8, k, name)) return true;
        for (config) |k| if (eq(u8, k, name)) return true;
        return false;
    }

    /// Spawn params that start this spec again (`restore` included), in `a`.
    pub fn params(self: *const Spec, a: std.mem.Allocator) !Value {
        var o: ObjectMap = .empty;
        var argv: std.json.Array = .init(a);
        for (self.argv) |x| try argv.append(.{ .string = x });
        try o.put(a, "argv", .{ .array = argv });
        if (self.program) |x| try o.put(a, "program", .{ .string = x });
        if (self.cwd) |x| try o.put(a, "cwd", .{ .string = x });
        if (self.env.len > 0) {
            var env: std.json.Array = .init(a);
            for (self.env) |e| {
                var entry: ObjectMap = .empty;
                try entry.put(a, "name", .{ .string = e.name });
                try entry.put(a, "value", .{ .string = e.value });
                try env.append(.{ .object = entry });
            }
            try o.put(a, "env", .{ .array = env });
        }
        if (self.keep.len > 0) {
            var keep: std.json.Array = .init(a);
            for (self.keep) |x| try keep.append(.{ .string = x });
            try o.put(a, "restore_env", .{ .array = keep });
        }
        try o.put(a, "restore", .{ .string = @tagName(self.mode) });
        return .{ .object = o };
    }
};

fn freeStrings(a: std.mem.Allocator, list: []const []const u8) void {
    for (list) |x| a.free(x);
    a.free(list);
}

/// Free a list `dupeEnv` made, zeroing each value first.
pub fn freeEnv(a: std.mem.Allocator, list: []const Env) void {
    for (list) |e| {
        a.free(e.name);
        std.crypto.secureZero(u8, @constCast(e.value));
        a.free(e.value);
    }
    a.free(list);
}

fn dupeStrings(a: std.mem.Allocator, src: []const []const u8) ![]const []const u8 {
    const out = try a.alloc([]const u8, src.len);
    var n: usize = 0;
    errdefer {
        for (out[0..n]) |x| a.free(x);
        a.free(out);
    }
    for (src, out) |x, *o| {
        o.* = try a.dupe(u8, x);
        n += 1;
    }
    return out;
}

/// A deep copy of `src`; `freeEnv` frees it.
pub fn dupeEnv(a: std.mem.Allocator, src: []const Env) ![]const Env {
    const out = try a.alloc(Env, src.len);
    var n: usize = 0;
    errdefer {
        for (out[0..n]) |e| {
            a.free(e.name);
            a.free(e.value);
        }
        a.free(out);
    }
    for (src, out) |e, *o| {
        const name = try a.dupe(u8, e.name);
        errdefer a.free(name);
        o.* = .{ .name = name, .value = try a.dupe(u8, e.value) };
        n += 1;
    }
    return out;
}

/// The spec of a pane being spawned by `c` with `restore = relaunch`: its
/// argv, program, cwd (the server's own when none is given), its env entries
/// and its `restore_env` names. Other panes keep none of it (a cwd or value
/// may be sensitive). Call after the spawn params and `check` passed.
pub fn fromCall(a: std.mem.Allocator, c: *proto.Call) !?*Spec {
    if (mode(c) != .relaunch) return null;
    const t = c.arena();
    const argv_v = c.list("argv");
    const argv = try t.alloc([]const u8, argv_v.len);
    for (argv_v, argv) |v, *x| x.* = v.string;
    var cwd: ?[]const u8 = c.str("cwd");
    var buf: [spawn_check.max_cwd + 1]u8 = undefined;
    if (cwd == null) if (std.c.getcwd(&buf, buf.len)) |p| {
        cwd = std.mem.sliceTo(p, 0);
    };
    const request = spawn_env.Request.from(c.params);
    const env = try t.alloc(Env, request.env.len);
    for (env, 0..) |*e, i| e.* = .{ .name = request.name(i), .value = request.value(i) };
    return Spec.create(
        a,
        .{
            .mode = .relaunch,
            .argv = argv,
            .program = c.str("program"),
            .cwd = cwd,
            .env = env,
            .keep = try keepParam(t, c.params),
        },
    );
}

fn keepParam(t: std.mem.Allocator, params: Value) ![]const []const u8 {
    const items = if (json.get(params, "restore_env")) |v| v.array.items else return &.{};
    const out = try t.alloc([]const u8, items.len);
    for (items, out) |v, *x| x.* = v.string;
    return out;
}

fn mode(c: *proto.Call) ?Restore {
    const v = json.get(c.params, "restore") orelse return null;
    return std.meta.stringToEnum(Restore, v.string).?;
}

/// Why a variable name may not be kept for a relaunch, or null: the env
/// name syntax, `VENOMX_*` (reserved), and credential-looking names
/// (`*_TOKEN`, `*_PRINCIPAL`), whose values never reach the disk.
pub fn nameReason(name: []const u8) ?[]const u8 {
    if (!spawn_check.nameSyntax(name)) return "syntax";
    if (std.mem.startsWith(u8, name, "VENOMX_")) return "reserved";
    if (std.mem.endsWith(u8, name, "_TOKEN") or std.mem.endsWith(u8, name, "_PRINCIPAL"))
        return "credential";
    return null;
}

/// Why a list of kept names is invalid, or null: at most `max_env` names,
/// each valid and given once.
pub fn listReason(list: []const []const u8) ?struct { index: ?usize, reason: []const u8 } {
    if (list.len > max_env) return .{ .index = null, .reason = "count" };
    for (list, 0..) |k, i| {
        if (nameReason(k)) |r| return .{ .index = i, .reason = r };
        for (list[0..i]) |prev| if (eq(u8, prev, k)) return .{ .index = i, .reason = "duplicate" };
    }
    return null;
}

/// `recovery.env_keep` holds a valid list.
pub fn keepValid(keep: []const []const u8) bool {
    return listReason(keep) == null;
}

/// A call's `restore_env` param, already schema-validated: the failure an
/// `invalid_params.env` reports, or null. `a` holds `param`.
pub fn check(a: std.mem.Allocator, params: Value) !?spawn_env.Failure {
    const keep = try keepParam(a, params);
    const f = listReason(keep) orelse return null;
    const param = if (f.index) |i|
        try std.fmt.allocPrint(a, "restore_env.{d}", .{i})
    else
        "restore_env";
    return .{ .param = param, .reason = f.reason };
}

/// `pane.set_restore`: change a pane's restore mode, its relaunch argv,
/// its `restore_env` names, or several. A pane without a spec (not created
/// with restore=relaunch) gets one from argv, with no cwd or environment.
pub fn setRestore(
    p: *@import("../server/root.zig").product.Product,
    c: *proto.Call,
    pane: *@import("../server/root.zig").product.Pane,
) !void {
    const t = c.arena();
    const next = mode(c);
    const argv_v = json.get(c.params, "argv");
    const keep_given = json.get(c.params, "restore_env") != null;
    if (next == null and argv_v == null and !keep_given)
        return c.fail(
            "invalid_params.restore",
            "give restore, argv or restore_env",
            .{ .param = "restore" },
        );

    if (try check(t, c.params)) |f| return p.envInvalid(c, f);
    var argv: ?[]const []const u8 = null;
    if (argv_v) |v| {
        const items = v.array.items;
        if (items.len == 0 or items[0].string.len == 0)
            return c.fail("invalid_params.argv", "empty argv", .{ .param = "argv" });
        if (items.len > max_argv)
            return c.fail("invalid_params.argv", "too many arguments", .{ .param = "argv" });
        const out = try t.alloc([]const u8, items.len);
        for (items, out) |x, *o| {
            if (std.mem.indexOfScalar(u8, x.string, 0) != null)
                return c.fail("invalid_params.argv", "NUL in argv", .{ .param = "argv" });
            o.* = x.string;
        }
        argv = out;
    }

    if (pane.spec) |spec| {
        if (argv) |x| try spec.setArgv(p.a, x);
    } else {
        const x = argv orelse return c.fail(
            "invalid_params.argv",
            "the pane has no saved spawn spec; give argv",
            .{ .param = "argv" },
        );
        pane.spec = try Spec.create(p.a, .{ .argv = x });
    }

    const spec = pane.spec.?;
    if (keep_given) try spec.setKeep(p.a, try keepParam(t, c.params));
    if (next) |m| spec.mode = m;
    return c.ok(
        .{
            .pane = pane.id,
            .restore = @tagName(spec.mode),
            .argv = spec.argv,
            .restore_env = spec.keep,
        },
    );
}

test "spec: restore_env names round-trip through relaunch params" {
    const testing = std.testing;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const env = [_]Env{ .{ .name = "LANE", .value = "l1" }, .{ .name = "OTHER", .value = "x" } };
    const spec = try Spec.create(
        testing.allocator,
        .{ .mode = .relaunch, .argv = &.{"sh"}, .env = &env, .keep = &.{"LANE"} },
    );
    defer spec.destroy(testing.allocator);
    // Only restore_env and the config list reach a checkpoint.
    try testing.expect(spec.keeps(&.{}, "LANE"));
    try testing.expect(!spec.keeps(&.{}, "OTHER"));
    try testing.expect(spec.keeps(&.{"OTHER"}, "OTHER"));
    const v = try spec.params(arena.allocator());
    const o = v.object;
    try testing.expectEqualStrings("LANE", o.get("restore_env").?.array.items[0].string);
    try testing.expectEqual(@as(usize, 2), o.get("env").?.array.items.len);
    try testing.expectEqualStrings("LANE", (try keepParam(arena.allocator(), v))[0]);
    try spec.setKeep(testing.allocator, &.{});
    try testing.expect((try spec.params(arena.allocator())).object.get("restore_env") == null);
}

test "spec: restore_env names are checked like env names" {
    const testing = std.testing;
    try testing.expect(listReason(&.{ "LANE", "A_1" }) == null);
    for ([_]struct { []const []const u8, []const u8 }{
        .{ &.{"1X"}, "syntax" },
        .{ &.{"VENOMX_PANE"}, "reserved" },
        .{ &.{"GH_TOKEN"}, "credential" },
        .{ &.{"VENOM_PRINCIPAL"}, "credential" },
        .{ &.{ "A", "A" }, "duplicate" },
    }) |case| try testing.expectEqualStrings(case[1], listReason(case[0]).?.reason);
    const many: [max_env + 1][]const u8 = @splat("A");
    try testing.expect(!keepValid(&many));
}
