//! `notify.forward.exec`: an argv from the config run for a forwarded
//! notification when no screen is attached (or with `forward.when`
//! always), e.g. `notify-send` for desktop notifications. Fire and forget:
//! the run is its own process group, adopted by the server's
//! `supervisor.Leaders` and released once reaped. A run still going after
//! `notify.forward.exec_timeout_ms` is killed; at most
//! `notify.forward.exec_max` run at once, and a notification past that cap
//! runs nothing (logged). `doctor` reports the last failed run.
//!
//! The child runs argv directly (no shell), with stdin and stdout on the
//! null device, stderr on the server's log, the cwd at `$HOME`, and the
//! server's base environment (no `*_TOKEN`, no `VENOMX_*`, no token-shaped
//! value). It gets no venomx token. `{app}`, `{summary}`, `{body}`,
//! `{urgency}`, `{session}` and `{pane}` in an argument are replaced with
//! the notification's values (`{session}` and `{pane}` are empty when it is
//! about no pane, `{body}` when it has none).

const std = @import("std");
const spawn_env = @import("../server/root.zig").spawn_env;
const Product = @import("../server/root.zig").product.Product;
const notify = @import("notify.zig");
const Urgency = notify.Urgency;
const Leader = @import("supervisor").Leader;
const c = std.c;

pub const max_argv = 64;
pub const max_arg = 4096;
pub const max_concurrent = 64;

pub const Config = notify.Forward;

/// The `exec` part of `notify.forward`.
pub fn check(self: Config) !void {
    if (self.exec.len > max_argv) return error.InvalidConfig;
    if (self.exec_timeout_ms == 0 or self.exec_max == 0 or self.exec_max > max_concurrent)
        return error.InvalidConfig;
    for (self.exec) |x| if (x.len == 0 or
        x.len > max_arg or
        std.mem.indexOfScalar(u8, x, 0) != null) return error.InvalidConfig;
}

/// Why the last run failed, for `doctor`.
pub const Failure = union(enum) { exit: u8, signal: u32, timeout, spawn };

/// Live runs and doctor counters.
pub const Runs = struct {
    live: std.ArrayList(Run) = .empty,
    runs: u64 = 0,
    failed: u64 = 0,
    dropped: u64 = 0,
    last_failure: ?Failure = null,
    pub const Run = struct { leader: *Leader, deadline: i64, timed_out: bool = false };

    pub fn deinit(self: *Runs, a: std.mem.Allocator) void {
        self.live.deinit(a);
    }

    fn fail(self: *Runs, f: Failure) void {
        self.failed += 1;
        self.last_failure = f;
    }
};

pub const Fields = struct {
    app: []const u8,
    summary: []const u8,
    body: []const u8,
    urgency: Urgency,
    session: []const u8,
    pane: []const u8,
};

/// `arg` with every placeholder replaced, owned by `a`.
pub fn expand(a: std.mem.Allocator, arg: []const u8, f: Fields) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    var i: usize = 0;
    outer: while (i < arg.len) {
        if (arg[i] == '{') {
            const names = [_][]const u8{
                "{app}",
                "{summary}",
                "{body}",
                "{urgency}",
                "{session}",
                "{pane}",
            };
            const values = [_][]const u8{
                f.app,
                f.summary,
                f.body,
                @tagName(f.urgency),
                f.session,
                f.pane,
            };
            for (names, values) |n, v| if (std.mem.startsWith(u8, arg[i..], n)) {
                try out.appendSlice(a, v);
                i += n.len;
                continue :outer;
            };
        }
        try out.append(a, arg[i]);
        i += 1;
    }

    return out.toOwnedSlice(a);
}

/// Runs the hook for one forwarded notification, when configured. A
/// failure to start it is logged, never the caller's error.
pub fn run(p: *Product, config: Config, f: Fields) void {
    if (config.exec.len == 0) return;
    if (p.shutting_down) return;
    const r = &p.notify_runs;
    if (r.live.items.len >= config.exec_max) {
        r.dropped += 1;
        std.log.warn(
            "notify.forward.exec skipped: {d} runs still going (notify.forward.exec_max)",
            .{r.live.items.len},
        );
        return;
    }
    r.runs += 1;
    spawn(p, config, f) catch {
        r.fail(.spawn);
        std.log.warn("notify.forward.exec could not be started", .{});
    };
}

/// One reactor turn: kill runs past their deadline.
pub fn tick(p: *Product) void {
    const now = p.leaders.now();
    for (p.notify_runs.live.items) |*run_| {
        if (run_.timed_out or now < run_.deadline or run_.leader.phase != .running) continue;
        run_.timed_out = true;
        std.log.warn("notify.forward.exec killed after notify.forward.exec_timeout_ms", .{});
        p.signalAndForget(run_.leader, .KILL, now);
    }
}

/// `Product.supervise`'s hook for a reaped leader; true when it was a run.
pub fn exited(p: *Product, l: *Leader) bool {
    const r = &p.notify_runs;
    for (r.live.items, 0..) |run_, i| if (run_.leader == l) {
        _ = r.live.swapRemove(i);
        if (run_.timed_out) r.fail(.timeout) else if (l.status) |st| switch (st) {
            .code => |code| if (code != 0) r.fail(.{ .exit = code }),
            .signal => |sig| r.fail(.{ .signal = sig.number }),
        };
        p.leaders.release(l) catch {};
        return true;
    };
    return false;
}

/// Shutdown: runs stop with the server.
pub fn shutdown(p: *Product, deadline: i64) void {
    for (p.notify_runs.live.items) |run_| if (run_.leader.phase != .exited) {
        p.signalAndForget(run_.leader, .HUP, deadline);
    };
}

pub fn doctor(r: *@import("cli").doctor.Report, p: *const Product) !void {
    const fix = try r.command("{s} config get --key notify.forward --json", r.tool);
    const n = &p.notify_runs;
    const counts = try r.print(
        "{d} runs, {d} failed, {d} skipped at notify.forward.exec_max",
        .{ n.runs, n.failed, n.dropped },
    );

    const f = n.last_failure orelse return r.add("notify.forward.exec", .ok, counts, fix);
    const why = switch (f) {
        .exit => |code| try r.print("exit {d}", .{code}),
        .signal => |sig| try r.print("signal {d}", .{sig}),
        .timeout => "killed after notify.forward.exec_timeout_ms",
        .spawn => "could not start",
    };

    const hint = switch (f) {
        .spawn => "notify.forward.exec[0] could not be started: check that it exists and is " ++
            "executable",
        .timeout => "the command ran past notify.forward.exec_timeout_ms and was killed: raise " ++
            "it, or make the command return sooner",
        else => "the command failed; run notify.forward.exec by hand with a sample summary to " ++
            "see its error",
    };

    const hint_fix = switch (f) {
        .timeout => try r.command(
            "{s} config set --key notify.forward.exec_timeout_ms --value 10000",
            r.tool,
        ),
        else => fix,
    };

    try r.addWhy(
        "notify.forward.exec",
        .warn,
        try r.print("{s}; last failure: {s}", .{ counts, why }),
        hint,
        hint_fix,
    );
}

extern "c" fn setpgid(pid: c.pid_t, pgid: c.pid_t) c_int;
extern "c" fn execve(
    [*:0]const u8,
    [*:null]const ?[*:0]const u8,
    [*:null]const ?[*:0]const u8,
) c_int;
extern "c" fn chdir([*:0]const u8) c_int;

fn spawn(p: *Product, config: Config, f: Fields) !void {
    const argv_in = config.exec;
    const base = try p.baseEnv();
    var scratch: spawn_env.Scratch = .{ .a = p.a };
    defer scratch.deinit();
    const envp = try scratch.pointers(base.entries);
    var args: std.ArrayList([*:0]const u8) = .empty;
    defer args.deinit(p.a);
    for (argv_in) |x| {
        const expanded = try expand(p.a, x, f);
        defer p.a.free(expanded);
        try args.append(p.a, try scratch.printZ("{s}", .{expanded}));
    }

    const argv = try scratch.pointers(args.items);
    const candidates = try spawn_env.candidates(
        &scratch,
        argv_in[0],
        base.get("PATH") orelse base.default_path,
    );

    const home = try scratch.printZ("{s}", .{base.get("HOME") orelse "/"});
    const null_fd = c.open("/dev/null", .{ .ACCMODE = .RDWR, .CLOEXEC = true });
    if (null_fd < 0) return error.SystemResources;
    defer _ = c.close(null_fd);
    try p.notify_runs.live.ensureUnusedCapacity(p.a, 1);
    const pid = c.fork();
    if (pid < 0) return error.SystemResources;
    if (pid == 0) {
        _ = setpgid(0, 0);
        _ = c.dup2(null_fd, 0);
        _ = c.dup2(null_fd, 1);
        _ = chdir(home.ptr);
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

    // Released by `exited` once reaped.
    p.notify_runs.live.appendAssumeCapacity(
        .{ .leader = leader, .deadline = p.leaders.now() + config.exec_timeout_ms },
    );
}

test "notify.forward.exec placeholders" {
    const t = std.testing;
    const f: Fields = .{
        .app = "cargo",
        .summary = "done {pane}",
        .body = "",
        .urgency = .critical,
        .session = "s1",
        .pane = "",
    };
    const out = try expand(
        t.allocator,
        "{app} {urgency}: {summary}{body} in {session}{pane} {other}",
        f,
    );
    defer t.allocator.free(out);
    try t.expectEqualStrings("cargo critical: done {pane} in s1 {other}", out);
    try check(.{ .exec = &.{ "notify-send", "{summary}" } });
    try t.expectError(error.InvalidConfig, check(.{ .exec = &.{""} }));
    try t.expectError(error.InvalidConfig, check(.{ .exec_timeout_ms = 0 }));
    try t.expectError(error.InvalidConfig, check(.{ .exec_max = 0 }));
    try t.expectError(error.InvalidConfig, (notify.Config{ .history_per_app = 300 }).check());
}
