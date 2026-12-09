//! `autostart.exec`: programs the server starts once, when it starts.
//! Each entry runs after the socket listens and after any automatic
//! restore, as a plain child process: no PTY, no pane. stdin is the null
//! device; stdout and stderr go to the server's stderr (its log). The
//! child is its own process group, adopted by the server's
//! `supervisor.Leaders`; its exit is logged and it is never restarted.
//! The server stops the ones still running when it stops.
//!
//! The child gets the server's base environment (no `*_TOKEN`, no
//! `VENOMX_*`) plus `VENOMX_SOCKET`. With isolation off it needs no token:
//! it is the user's own process. With isolation on it also gets
//! `VENOMX_TOKEN` and `VENOMX_PRINCIPAL` for a new token principal with the
//! entry's `grants` (default: `grants.interactive` without its `{session}`
//! grants) and `namespace`. The token lives as long as the program: it is
//! bound to the program's process (pid and start time) before the program
//! runs, so it has no expiry (`grants.max_token_ttl` does not apply) and is
//! revoked when that process exits. Bound, the program and the processes
//! it starts are that principal even without presenting the token, as a
//! pane's processes are its pane's.
//!
//! Helpers the program leaves running when it exits are not killed then
//! (only a stop the server asks for sweeps the group), but the token they
//! inherited is revoked with the program. They are killed with the group
//! when the server stops, unless they left it.

const std = @import("std");
const proto = @import("proto");
const g = proto.grants;
const spawn_env = @import("spawn_env.zig");
const spawn_check = @import("../core/root.zig").spawn_check;
const os = @import("../core/root.zig").os;
const Product = @import("product.zig").Product;
const Leader = @import("supervisor").Leader;
const autostart_sessions = @import("autostart_sessions.zig");
const c = std.c;

pub const max_entries = 64;
pub const max_argv = 256;
pub const max_arg = 4096;

/// One program to start.
pub const Entry = struct {
    /// argv[0] is looked up in PATH. No shell.
    argv: []const []const u8 = &.{},
    /// Absolute, `~` or `~/...`. Default: `$HOME`.
    cwd: ?[]const u8 = null,
    /// With isolation on: the token's grants. Default: `grants.interactive`.
    grants: ?[]const g.Grant = null,
    /// With isolation on: the token's namespace. Default: none.
    namespace: ?[]const u8 = null,

    pub fn check(self: Entry) !void {
        if (self.argv.len == 0 or self.argv.len > max_argv) return error.InvalidConfig;
        for (self.argv) |x| if (x.len == 0 or !clean(x)) return error.InvalidConfig;
        if (self.cwd) |dir| {
            const tilde = std.mem.eql(u8, dir, "~") or std.mem.startsWith(u8, dir, "~/");
            if (!tilde and spawn_check.checkCwd(dir) != null) return error.InvalidConfig;
            if (!clean(dir)) return error.InvalidConfig;
        }
        if (self.grants) |gs| for (gs) |x| try g.validateGrant(x);
        if (self.namespace) |ns| if (!g.validNamespace(ns)) return error.InvalidConfig;
    }

    fn clean(s: []const u8) bool {
        return s.len <= max_arg and std.mem.indexOfScalar(u8, s, 0) == null;
    }
};

/// The `autostart` config key.
pub const Config = struct {
    exec: []const Entry = &.{},
    /// Sessions created at start when none has their name.
    sessions: []const autostart_sessions.Session = &.{},

    pub fn check(self: Config) !void {
        if (self.exec.len > max_entries) return error.InvalidConfig;
        for (self.exec) |e| try e.check();
    }
};

/// What became of one entry, for `doctor`.
pub const State = union(enum) {
    running: c.pid_t,
    exited: u8,
    signal: u32,
    /// The token or the process could not be made.
    failed: []const u8,
};

pub const Run = struct {
    label: []const u8,
    state: State,
    leader: ?*Leader = null,
    principal: ?g.Id = null,
};

/// The entries started this server run, in config order.
pub const Runs = struct {
    started: bool = false,
    list: std.ArrayList(Run) = .empty,

    pub fn deinit(self: *Runs, a: std.mem.Allocator) void {
        for (self.list.items) |r| a.free(r.label);
        self.list.deinit(a);
    }
};

/// Starts every entry once per server run. Failures are logged and
/// recorded for `doctor`, never the caller's error (but out of memory).
pub fn start(p: *Product, config: Config) !void {
    const runs = &p.autostart;
    if (runs.started or p.shutting_down) return;
    runs.started = true;
    try runs.list.ensureTotalCapacity(p.a, config.exec.len);
    for (config.exec) |entry| {
        const label = try p.a.dupe(u8, std.fs.path.basename(entry.argv[0]));
        runs.list.appendAssumeCapacity(.{ .label = label, .state = .{ .failed = "not started" } });
        const run = &runs.list.items[runs.list.items.len - 1];
        spawn(p, entry, run) catch |err| {
            if (err == error.OutOfMemory) return err;
            run.state = .{ .failed = switch (err) {
                error.Denied,
                error.Delegation,
                error.InvalidNamespace,
                error.NamespaceDenied,
                => "token denied",
                else => "could not start",
            } };
            std.log.warn("autostart {s}: {s}", .{ label, run.state.failed });
        };
    }
}

extern "c" fn setpgid(pid: c.pid_t, pgid: c.pid_t) c_int;
extern "c" fn execve(
    [*:0]const u8,
    [*:null]const ?[*:0]const u8,
    [*:null]const ?[*:0]const u8,
) c_int;
extern "c" fn chdir([*:0]const u8) c_int;

fn spawn(p: *Product, entry: Entry, run: *Run) !void {
    const base = try p.baseEnv();
    var scratch: spawn_env.Scratch = .{ .a = p.a };
    defer scratch.deinit();
    var env: std.ArrayList([*:0]const u8) = .empty;
    defer env.deinit(p.a);
    try env.appendSlice(p.a, base.entries);
    try env.append(p.a, try scratch.printZ("VENOMX_SOCKET={s}", .{p.socket}));
    var issued: ?g.Issued = null;
    defer if (issued) |x| {
        std.crypto.secureZero(u8, @constCast(x.token));
        p.a.free(x.token);
    };

    var committed = false;
    defer if (!committed) if (issued) |x| {
        p.registry.revoke(.{ .principal = g.owner }, x.principal, g.nowSeconds()) catch {};
    };

    if (p.registry.isolated()) {
        // No session here: `grants.interactive`'s `{session}` grants drop out.
        var arena = std.heap.ArenaAllocator.init(p.a);
        defer arena.deinit();
        const interactive = p.registry.interactiveGrants();
        const gs = entry.grants orelse try Product.withSession(
            arena.allocator(),
            interactive,
            null,
        ) orelse interactive;
        issued = try p.registry.issueChild(
            .{ .principal = g.owner },
            .{ .kind = .token, .grants = gs, .namespace = entry.namespace, .label = "autostart" },
            g.nowSeconds(),
        );
        var buf: [24]u8 = undefined;
        try env.append(p.a, try scratch.printZ("VENOMX_TOKEN={s}", .{issued.?.token}));
        try env.append(
            p.a,
            try scratch.printZ("VENOMX_PRINCIPAL={s}", .{g.name(issued.?.principal, &buf)}),
        );
    }

    const envp = try scratch.pointers(env.items);
    var args: std.ArrayList([*:0]const u8) = .empty;
    defer args.deinit(p.a);
    for (entry.argv) |x| try args.append(p.a, try scratch.printZ("{s}", .{x}));
    const argv = try scratch.pointers(args.items);
    const candidates = try spawn_env.candidates(
        &scratch,
        entry.argv[0],
        base.get("PATH") orelse base.default_path,
    );

    const home = base.get("HOME") orelse "/";
    const cwd = if (entry.cwd) |dir|
        (if (dir[0] == '~') try scratch.printZ(
            "{s}{s}",
            .{ home, dir[1..] },
        ) else try scratch.printZ("{s}", .{dir}))
    else
        try scratch.printZ("{s}", .{home});

    const null_fd = c.open("/dev/null", .{ .ACCMODE = .RDONLY, .CLOEXEC = true });
    if (null_fd < 0) return error.SystemResources;
    defer _ = c.close(null_fd);
    // The child waits at this gate until its token is bound to it: a
    // connection it made earlier would not resolve to its principal.
    var gate: [2]c.fd_t = undefined;

    if (os.pipe2(&gate, .{ .CLOEXEC = true }) != 0) return error.SystemResources;
    defer _ = c.close(gate[0]);
    var gate_open = true;
    defer if (gate_open) {
        _ = c.close(gate[1]);
    };

    const pid = c.fork();
    if (pid < 0) return error.SystemResources;
    if (pid == 0) {
        _ = c.close(gate[1]);
        var byte: [1]u8 = undefined;
        var n = c.read(gate[0], &byte, 1);
        while (n < 0 and c.errno(n) == .INTR) n = c.read(gate[0], &byte, 1);
        if (n != 1) c._exit(127);
        _ = setpgid(0, 0);
        _ = c.dup2(null_fd, 0);
        _ = c.dup2(2, 1);
        if (chdir(cwd.ptr) != 0) c._exit(126);
        var i: usize = 0;
        while (candidates[i]) |candidate| : (i += 1) _ = execve(candidate, argv, envp);
        c._exit(127);
    }

    _ = setpgid(pid, pid);
    const leader = p.leaders.adopt(pid) catch {
        _ = c.kill(pid, .KILL);
        _ = c.waitpid(pid, null, 0);
        return error.SystemResources;
    };

    if (issued) |x| {
        // Still at the gate, so alive: its start time names it.
        const root = proto.process.stat(pid) catch {
            _ = c.kill(pid, .KILL);
            // Leaders reaps it and `exited` logs it; the token goes now.
            run.leader = leader;
            return error.SystemResources;
        };
        bindToProgram(p.registry, x.principal, root.ref);
    }

    const go = [1]u8{1};
    if (c.write(gate[1], &go, 1) != 1) {
        _ = c.kill(pid, .KILL);
        run.leader = leader;
        return error.SystemResources;
    }

    _ = c.close(gate[1]);
    gate_open = false;
    committed = true;
    run.* = .{
        .label = run.label,
        .state = .{ .running = pid },
        .leader = leader,
        .principal = if (issued) |x| x.principal else null,
    };

    std.log.info("autostart {s}: started, pid {d}", .{ run.label, pid });
}

/// The lifetime rule of an autostart token: bound to the program's process,
/// it has no expiry and is revoked when that process exits (the registry's
/// `live` and `sweep` check the root). Its parent is the owner, whose
/// tokens never expire.
pub fn bindToProgram(registry: *g.Registry, id: g.Id, root: proto.process.Ref) void {
    const entry = &registry.entries.items[@intCast(id)];
    entry.root = root;
    entry.expires = null;
}

/// `Product.supervise`'s hook for a reaped leader; true when it was an
/// autostart program. Logs the exit and revokes its token.
pub fn exited(p: *Product, l: *Leader) bool {
    for (p.autostart.list.items) |*run| if (run.leader == l) {
        run.leader = null;
        // A program killed at its start gate keeps its `failed` state.
        if (run.state == .failed) {} else if (l.status) |st| switch (st) {
            .code => |code| {
                run.state = .{ .exited = code };
                if (code == 0)
                    std.log.info("autostart {s}: exited 0", .{run.label})
                else
                    std.log.warn("autostart {s}: exited {d}", .{ run.label, code });
            },
            .signal => |sig| {
                run.state = .{ .signal = sig.number };
                std.log.warn("autostart {s}: killed by signal {d}", .{ run.label, sig.number });
            },
        } else run.state = .{ .signal = 0 };
        if (run.principal) |id| p.registry.revoke(
            .{ .principal = g.owner },
            id,
            g.nowSeconds(),
        ) catch {};
        run.principal = null;
        p.leaders.release(l) catch {};
        return true;
    };
    return false;
}

/// Shutdown: the programs stop with the server.
pub fn shutdown(p: *Product, deadline: i64) void {
    for (p.autostart.list.items) |run| if (run.leader) |l| if (l.phase != .exited) {
        p.signalAndForget(l, .HUP, deadline);
    };
}

/// One line per entry: its program and what became of it.
pub fn doctor(r: *@import("cli").doctor.Report, p: *const Product) !void {
    const fix = try r.command("{s} config get --key autostart --json", r.tool);
    if (p.autostart.list.items.len == 0)
        return r.add("autostart", .ok, "no autostart.exec entries", fix);
    for (p.autostart.list.items, 0..) |run, i| {
        const id = try r.print("autostart.exec.{d}", .{i});
        switch (run.state) {
            .running => |pid| try r.add(
                id,
                .ok,
                try r.print("{s}: running, pid {d}", .{ run.label, pid }),
                fix,
            ),
            .exited => |code| if (code == 0)
                try r.add(id, .ok, try r.print("{s}: exited 0", .{run.label}), fix)
            else
                try r.addWhy(
                    id,
                    .warn,
                    try r.print("{s}: exited {d}", .{ run.label, code }),
                    if (code == 127)
                        "the program could not be started: check that it exists and is executable"
                    else if (code == 126)
                        "its cwd could not be entered"
                    else
                        "it failed; its output is in the server's log. It is not restarted",
                    fix,
                ),
            .signal => |sig| try r.addWhy(
                id,
                .warn,
                try r.print("{s}: killed by signal {d}", .{ run.label, sig }),
                "it is not restarted",
                fix,
            ),
            .failed => |why| try r.addWhy(
                id,
                .warn,
                try r.print("{s}: {s}", .{ run.label, why }),
                "check the entry's argv, grants and namespace",
                fix,
            ),
        }
    }
}

test "autostart entries are checked" {
    const t = std.testing;
    try (Config{ .exec = &.{.{ .argv = &.{ "my-desktop", "serve" }, .cwd = "~" }} }).check();
    try (Entry{ .argv = &.{"x"}, .cwd = "~/src" }).check();
    try (Entry{
        .argv = &.{"x"},
        .cwd = "/tmp",
        .namespace = "desk",
        .grants = &.{.{ .right = .read, .scope = "*" }},
    }).check();
    try t.expectError(error.InvalidConfig, (Entry{}).check());
    try t.expectError(error.InvalidConfig, (Entry{ .argv = &.{""} }).check());
    try t.expectError(error.InvalidConfig, (Entry{ .argv = &.{"x"}, .cwd = "rel" }).check());
    try t.expectError(error.InvalidConfig, (Entry{ .argv = &.{"x"}, .cwd = "~user" }).check());
    try t.expectError(
        error.InvalidConfig,
        (Entry{ .argv = &.{"x"}, .namespace = "Bad Name" }).check(),
    );
}

test "an autostart token lives as long as its program" {
    const t = std.testing;
    const a = t.allocator;
    var r = try g.Registry.init(a, "venomx", .{ .max_token_ttl = 60 });
    defer r.deinit();
    const now = g.nowSeconds();
    const later = now + 61;
    const gs: []const g.Grant = &.{.{ .right = .write, .scope = "*" }};
    const options: g.IssueOptions = .{ .kind = .token, .grants = gs, .label = "autostart" };
    const running = try r.issueChild(.{ .principal = g.owner }, options, now);
    defer a.free(running.token);
    const gone = try r.issueChild(.{ .principal = g.owner }, options, now);
    defer a.free(gone.token);
    const unbound = try r.issueChild(.{ .principal = g.owner }, options, now);
    defer a.free(unbound.token);
    // This test's process stands in for a running program; the same pid
    // with another start time is one that has exited.
    const self = (try proto.process.stat(c.getpid())).ref;

    bindToProgram(&r, running.principal, self);
    bindToProgram(&r, gone.principal, .{ .pid = self.pid, .start = self.start +% 1 });
    try t.expect(r.live(running.principal, later));
    try t.expect(!r.live(unbound.principal, later));
    try t.expect(!r.live(gone.principal, now));
    // The program (and what it starts) is the principal, with its grants.
    var chain: proto.process.Chain = .{};
    chain.refs[0] = self;
    chain.len = 1;
    var who = r.resolve(chain, self.pid, later);
    try t.expectEqual(running.principal, who.principal);
    try t.expect(r.allows(who, .write, null, later));
    try t.expectEqual(@as(?g.TokenFailure, null), r.authenticate(&who, running.token, later));
    r.sweep(later);
    try t.expect(!r.get(running.principal).?.revoked);
    try t.expect(r.get(gone.principal).?.revoked);
    try t.expect(r.get(unbound.principal).?.revoked);
}
