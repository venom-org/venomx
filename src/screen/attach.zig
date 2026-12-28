//! `venomx attach --session <id> | --pane <id>`: the emulating screen. One
//! negotiated binary connection carries CONTROL (verbs, the workspace
//! event subscription) and one odd-ID stream per displayed pane. It is a
//! local presentation entry in the same binary, not a server verb.

const std = @import("std");
const stream_capability = @import("../core/root.zig").version.stream_capability;
const proto = @import("proto");
const json = proto.json;
const cli = @import("cli");
const cfg = @import("cfg");
const term = @import("venom-term");
const app_mod = @import("app.zig");
const KeyMode = @import("../core/root.zig").keys.StartMode;
const App = app_mod.App;
const posix = std.posix;
const exec = @import("exec.zig");
const host_probe = @import("host/root.zig").probe;
const chrome_theme = @import("../core/root.zig").theme;
const raw_filter = @import("host/root.zig").raw_filter;
const pane_stream = @import("pane_stream");

/// `focus`: a pane to focus once attached (`screen.focus` across sessions).
const Focus = struct { pane: []const u8, workspace: []const u8 };

/// `globals`: global popups and drawers the screen showed in the session it came
/// from, which stay shown here (`global_focus` had the focus).
/// `previous`: the screen id there, kept here after a `screen.switch`.
/// `name`: the screen's name (`--name`, else `VENOMX_SCREEN`), sent in
/// every `screen.hello`; `take` takes it over from another terminal.
/// `recall`: no session was given, so the screen starts in the session
/// its name showed last.
pub const Args = struct {
    target: app_mod.Target,
    path: proto.SocketOptions,
    history: u64,
    raw: bool,
    notice: ?[]const u8 = null,
    focus: ?Focus = null,
    mode: ?KeyMode = null,
    globals: []const []const u8 = &.{},
    global_focus: ?[]const u8 = null,
    previous: ?[]const u8 = null,
    name: ?[]const u8 = null,
    take: bool = false,
    recall: bool = false,
    host: ?HostSeen = null,
};

/// What the last session's screen knew of this terminal, so that the next
/// one need not wait for the terminal to say it again: programs that start
/// there ask about images at once.
pub const HostSeen = struct { images: bool, depth: term.theme.Mode };

pub const Context = struct {
    pub const commands = .{
        "attach",
        "new",
        "server.list",
        "shell.init",
        "launchpad.menu",
        "launchpad.list",
        "launchpad.run",
        "notify.center",
        "palette",
        "settings",
    };

    pub fn call(self: *Context, local: cli.Local.Context) anyerror!cli.Local.Outcome {
        if (std.mem.eql(u8, local.name, "shell.init"))
            return @import("../cli/root.zig").shell_init.call(local);
        var ctx = self.*;
        ctx.environ = local.path.environ orelse self.environ;
        ctx.stopped = local.interrupted orelse self.stopped;
        ctx.stderr = local.stderr;
        if (std.mem.eql(u8, local.name, "server.list"))
            return @import("../cli/root.zig").server_list.call(
                ctx.gpa,
                ctx.io,
                ctx.environ,
                try ownerEnviron(local.allocator, ctx.environ) orelse ctx.environ,
                local.allocator,
            );
        // Every verb here but `launchpad list|run` draws in this terminal.
        if (!std.mem.eql(u8, local.name, "launchpad.list") and
            !std.mem.eql(u8, local.name, "launchpad.run"))
            @import("log.zig").open(ctx.gpa, ctx.environ, local.name);

        if (std.mem.eql(u8, local.name, "launchpad.menu")) return launchpadMenu(ctx, local);
        if (std.mem.eql(u8, local.name, "notify.center")) return notifyCenter(ctx, local);
        if (std.mem.eql(u8, local.name, "palette")) return commandPalette(ctx, local);
        if (std.mem.eql(u8, local.name, "settings")) return settingsPopup(ctx, local);
        if (std.mem.startsWith(u8, local.name, "launchpad.")) return launchpad(ctx, local);
        if (std.mem.eql(u8, local.name, "new")) return newSession(ctx, local);
        const session = json.str(local.params, "session");
        const pane = json.str(local.params, "pane");
        if (session != null and pane != null)
            return failure("invalid_params.selector", "give at most one of --session or --pane");
        const raw = json.flag(local.params, "raw");
        if (raw and pane == null)
            return failure("invalid_params.selector", "--raw requires --pane");
        const history: u64 = @intCast(json.int(local.params, "history").?);
        const name = screenName(ctx, local.params) orelse return failure(
            "invalid_params.name",
            "invalid screen name",
        );

        const take = json.flag(local.params, "take");
        if (pane) |v| return run(
            ctx,
            .{
                .target = .{ .pane = v },
                .path = local.path,
                .raw = raw,
                .history = history,
                .name = name,
                .take = take,
            },
        );

        // No selector attaches to the last-used session, else
        // the most recently created one. It never starts or creates anything.
        const found = if (session) |v|
            try resolve(ctx, local.allocator, local.path, v)
        else
            try pick(ctx, local.allocator, local.path, null);

        const id = switch (found) {
            .session => |x| x,
            .failure => |f| return .{ .failure = f },
        };

        return present(
            ctx,
            local.allocator,
            .{
                .target = .{ .session = id },
                .path = local.path,
                .raw = false,
                .history = history,
                .name = name,
                .take = take,
                .recall = session == null,
            },
        );
    }

    gpa: std.mem.Allocator,
    io: std.Io,
    environ: std.process.Environ,
    environ_map: *std.process.Environ.Map,
    stopped: *const std.atomic.Value(bool),
    /// Config and the server launcher, for `new` and `attach.on_session_end`.
    host: ?standalone.Host = null,
    stderr: ?*std.Io.Writer = null,
};

const standalone = @import("../cli/root.zig").standalone;
const program_host = @import("../programs/root.zig").host;
const request = program_host.request;
const errorCode = program_host.errorCode;
const okValue = program_host.okValue;

/// The screen name: `--name` (attach only), else `VENOMX_SCREEN`, else
/// none (the server numbers it). Null when the name is invalid.
fn screenName(ctx: Context, params: Value) ??[]const u8 {
    const given = if (json.str(params, "name")) |v|
        v
    else if (ctx.environ.getPosix("VENOMX_SCREEN")) |v|
        v
    else
        return @as(?[]const u8, null);
    if (given.len == 0 or !@import("../core/root.zig").display_name.valid(given)) return null;
    return given;
}

/// `launchpad list` and `launchpad run`, on a setup connection with the
/// screen's credentials.
fn launchpad(ctx: Context, local: cli.Local.Context) !cli.Local.Outcome {
    var client = programClient(ctx, local) catch |err| return .{ .failure = connectFailure(err) };
    defer client.deinit();
    var menu: @import("../programs/launchpad/root.zig").cli.Ctx = .{
        .a = local.allocator,
        .io = ctx.io,
        .environ = ctx.environ,
        .call = .{ .client = &client, .stopped = ctx.stopped },
    };
    return @import("../programs/launchpad/root.zig").cli.call(&menu, local.name, local.params);
}

/// `launchpad menu`: the launchpad, on a setup connection with the screen's
/// credentials, in this terminal.
fn launchpadMenu(ctx: Context, local: cli.Local.Context) !cli.Local.Outcome {
    var client = programClient(ctx, local) catch |err| return .{ .failure = connectFailure(err) };
    defer client.deinit();
    var app_ctx: @import("../programs/launchpad/root.zig").cli.Ctx = .{
        .a = local.allocator,
        .io = ctx.io,
        .environ = ctx.environ,
        .call = .{ .client = &client, .stopped = ctx.stopped },
    };
    const near = json.str(local.params, "near");
    const tui = @import("../programs/launchpad/root.zig").tui;
    const mode: tui.Mode = if (json.str(local.params, "mode")) |v|
        tui.modeNamed(v)
    else
        .apps;
    return tui.run(&app_ctx, ctx.gpa, ctx.io, ctx.environ_map, near, mode);
}

/// `palette`: the command palette, on a setup connection with the caller's
/// credentials (in its popup, the grants its bind passed), in this terminal.
fn commandPalette(ctx: Context, local: cli.Local.Context) !cli.Local.Outcome {
    var client = programClient(ctx, local) catch |err| return .{ .failure = connectFailure(err) };
    defer client.deinit();
    const programs = @import("../programs/root.zig");
    var app_ctx: programs.launchpad.cli.Ctx = .{
        .a = local.allocator,
        .io = ctx.io,
        .environ = ctx.environ,
        .call = .{ .client = &client, .stopped = ctx.stopped },
    };
    const near = json.str(local.params, "near");
    return programs.palette.tui.run(&app_ctx, ctx.gpa, ctx.io, ctx.environ_map, near);
}

/// `notify center`: the notification centre, on a setup connection with
/// the caller's credentials (in its popup, the grants its bind passed), in
/// this terminal.
fn notifyCenter(ctx: Context, local: cli.Local.Context) !cli.Local.Outcome {
    var client = programClient(ctx, local) catch |err| return .{ .failure = connectFailure(err) };
    defer client.deinit();
    var centre: @import("../programs/notify_center/root.zig").tui.Ctx = .{
        .environ = ctx.environ,
        .call = .{ .client = &client, .stopped = ctx.stopped },
    };
    return @import("../programs/notify_center/root.zig").tui.run(
        &centre,
        local.allocator,
        ctx.gpa,
        ctx.io,
        ctx.environ_map,
    );
}

/// `settings`: the settings popup, on a setup connection with the
/// caller's credentials (in its popup, the grants its bind passed), in
/// this terminal.
fn settingsPopup(ctx: Context, local: cli.Local.Context) !cli.Local.Outcome {
    var client = programClient(ctx, local) catch |err| return .{ .failure = connectFailure(err) };
    defer client.deinit();
    var program: @import("../programs/settings/root.zig").tui.Ctx = .{
        .environ = ctx.environ,
        .call = .{ .client = &client, .stopped = ctx.stopped },
    };
    return @import("../programs/settings/root.zig").tui.run(
        &program,
        local.allocator,
        ctx.gpa,
        ctx.io,
        ctx.environ_map,
    );
}

pub fn failure(code: []const u8, message: []const u8) cli.Local.Outcome {
    return .{ .failure = .{ .code = code, .message = message } };
}

fn note(ctx: Context, comptime fmt: []const u8, args: anytype) void {
    const w = ctx.stderr orelse return;
    w.print(fmt ++ "\n", args) catch {};
    w.flush() catch {};
}

fn settings(ctx: Context, a: std.mem.Allocator) !standalone.Settings {
    const h = ctx.host orelse return .{};
    return h.vtable.settings(h.ptr, a, ctx.environ);
}

/// A ready NDJSON client for the setup verbs, with the same credentials as
/// the presentation connection (owner file unless VENOMX_TOKEN is set; the
/// caller's own rights inside a managed tree).
fn setupClient(ctx: Context, path: proto.SocketOptions, owner: ?std.process.Environ) !proto.Client {
    return connectWith(ctx, path, owner, .ndjson);
}

/// The connection a built-in program (`launchpad`, `notify center`,
/// `settings`) runs on: a setup connection with the caller's credentials
/// (in its popup, the grants its bind passed).
fn programClient(ctx: Context, local: cli.Local.Context) !proto.Client {
    return setupClient(ctx, local.path, try ownerEnviron(local.allocator, ctx.environ));
}

const Pick = union(enum) { session: []const u8, failure: cli.Local.Failure };

/// Selector-less choice of a session against the running server.
fn pick(ctx: Context, a: std.mem.Allocator, path: proto.SocketOptions, exclude: ?[]const u8) !Pick {
    const owner = try ownerEnviron(a, ctx.environ);
    var client = setupClient(ctx, path, owner) catch |err| return .{
        .failure = connectFailure(err),
    };
    defer client.deinit();
    return pickOn(ctx, a, &client, path, exclude);
}

/// `pick` on a ready setup connection.
fn pickOn(
    ctx: Context,
    a: std.mem.Allocator,
    client: *proto.Client,
    path: proto.SocketOptions,
    exclude: ?[]const u8,
) !Pick {
    const listed = try request(a, client, 1, "session.list", struct {}{}, ctx.stopped);
    if (errorCode(listed)) |code| return .{
        .failure = .{
            .code = if (std.mem.startsWith(u8, code, "denied"))
                "denied.read"
            else
                "not_found.session",
            .message = "cannot list sessions",
        },
    };
    const sessions = json.get(okValue(listed), "sessions").?.array.items;
    const epoch = try daemonEpoch(a, client, ctx.stopped);
    const last = try standalone.readLast(a, ctx.environ, try selectedSocket(a, path));
    const id = standalone.choose(sessions, last, epoch, exclude) orelse return .{
        .failure = .{
            .code = "not_found.session",
            .message = "no session to attach to (start one with `venomx`)",
        },
    };
    return .{ .session = try a.dupe(u8, id) };
}

/// `--session` names a session by ID, else by name. A sessions list the
/// caller cannot read leaves the reference to `session.get`.
fn resolve(ctx: Context, a: std.mem.Allocator, path: proto.SocketOptions, ref: []const u8) !Pick {
    const owner = try ownerEnviron(a, ctx.environ);
    var client = setupClient(ctx, path, owner) catch |err| return .{
        .failure = connectFailure(err),
    };
    defer client.deinit();
    const listed = try request(a, &client, 1, "session.list", struct {}{}, ctx.stopped);
    if (errorCode(listed) != null) return .{ .session = ref };
    return byRef(a, json.get(okValue(listed), "sessions").?.array.items, ref);
}

/// The session `ref` names in `sessions` (`session.list` items): its ID
/// wins, else the one session with that name. Several with the name are
/// ambiguous; none is left to `session.get`, which reports it gone.
fn byRef(a: std.mem.Allocator, sessions: []const Value, ref: []const u8) !Pick {
    var matches: std.ArrayList([]const u8) = .empty;
    for (sessions) |s| {
        const id = json.str(s, "session").?;
        if (std.mem.eql(u8, id, ref)) return .{ .session = ref };
        if (std.mem.eql(u8, json.str(s, "name").?, ref)) try matches.append(a, id);
    }
    if (matches.items.len == 1) return .{ .session = matches.items[0] };
    if (matches.items.len == 0) return .{ .session = ref };
    const data = try std.json.parseFromSliceLeaky(
        Value,
        a,
        try std.json.Stringify.valueAlloc(a, .{ .sessions = matches.items }, .{}),
        .{},
    );
    return .{
        .failure = .{
            .code = "conflict.ambiguous_name",
            .message = "several sessions have that name; attach with the session ID",
            .data = data,
        },
    };
}

test "attach --session takes an ID or a unique name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try std.json.parseFromSliceLeaky(Value, a,
        \\[{"session":"s0","name":"work"},{"session":"s1","name":"s0"},{"session":"s2","name":"dup"},{"session":"s3","name":"dup"}]
    , .{});
    const items = list.array.items;
    try std.testing.expectEqualStrings("s0", (try byRef(a, items, "work")).session);
    try std.testing.expectEqualStrings("s0", (try byRef(a, items, "s0")).session);
    try std.testing.expectEqualStrings("s9", (try byRef(a, items, "s9")).session);
    try std.testing.expectEqualStrings(
        "conflict.ambiguous_name",
        (try byRef(a, items, "dup")).failure.code,
    );
}

/// The server's event source identifies its lifetime (the last-session
/// file's epoch). `run.list` is the cheapest read that reports it.
fn daemonEpoch(
    a: std.mem.Allocator,
    client: *proto.Client,
    stopped: *const std.atomic.Value(bool),
) ![]const u8 {
    const r = try request(a, client, 2, "run.list", .{ .limit = 1 }, stopped);
    const ok = okValue(r) orelse return "";
    return json.str(ok, "source") orelse "";
}

fn connectFailure(err: anyerror) cli.Local.Failure {
    return switch (err) {
        error.NotRunning, error.ConnectFailed, error.Timeout => .{
            .code = "unavailable",
            .message = "no venomx server is listening (start one with `venomx`)",
        },
        error.DeniedToken => .{ .code = "denied", .message = "authentication failed" },
        error.Interrupted => .{ .code = "cancelled", .message = "interrupted" },
        else => .{ .code = "unavailable", .message = @errorName(err) },
    };
}

/// The failure a `session.get` error code maps to.
pub fn sessionGetFailure(code: []const u8) cli.Local.Outcome {
    if (std.mem.startsWith(u8, code, "not_found"))
        return failure("not_found.session", "no such session");
    if (std.mem.startsWith(u8, code, "denied"))
        return failure("denied.read", "cannot read session");
    return failure("failed", "session.get failed");
}

/// A notice carried over from the previous attach (a vanished pick) is shown.
pub fn showNotice(app: *App, args: Args) void {
    if (args.notice) |n| app.say("{s}", .{n});
}

fn isGone(outcome: cli.Local.Outcome) bool {
    return switch (outcome) {
        .failure => |f| std.mem.eql(u8, f.code, "not_found.session"),
        else => false,
    };
}

/// Attach to a session, then handle its end: attach to the
/// next session with `attach.on_session_end = "next"`, else exit 0 with a
/// one-line message.
fn present(ctx: Context, a: std.mem.Allocator, first: Args) !cli.Local.Outcome {
    return presentWith(ctx, a, first, runSession);
}

/// `present` over an injectable session runner (tests drive it with scripted
/// sessions). A picked session that vanished before the attach leaves the
/// screen on the session it came from, with a notice, instead of exiting.
pub fn presentWith(
    ctx: Context,
    a: std.mem.Allocator,
    first: Args,
    comptime runner: fn (Context, Args, ?std.mem.Allocator) anyerror!Ended,
) !cli.Local.Outcome {
    var args = first;
    var from: ?[]const u8 = null;
    while (true) {
        const ended = try runner(ctx, args, a);
        if (ended.host) |host| args.host = host;
        if (from) |back| {
            from = null;
            if (isGone(ended.outcome)) {
                const gone = args.target.session;
                args.target = .{ .session = back };
                args.notice = try std.fmt.allocPrint(a, "session {s} is gone", .{gone});
                continue;
            }
        }
        args.notice = null;
        args.focus = null;
        args.mode = null;
        args.globals = &.{};
        args.global_focus = null;
        args.previous = null;
        args.recall = false;
        args.take = false;
        if (ended.switch_to) |next| {
            from = args.target.session;
            args.target = .{ .session = next };
            args.focus = ended.focus;
            args.mode = ended.mode;
            args.globals = ended.globals;
            args.global_focus = ended.global_focus;
            args.previous = ended.screen_id;
            continue;
        }
        if (ended.server_stopped) {
            note(ctx, "[venomx: server stopped]", .{});
            return .{ .status = 0 };
        }
        if (!ended.session_ended) {
            if (ended.taken)
                note(
                    ctx,
                    "[venomx: screen {s} was taken over by another terminal; detached from {s}]",
                    .{ ended.name, args.target.session },
                )
            else if (ended.detached)
                note(
                    ctx,
                    "[venomx: detached from {s}{s}{s}{s}]",
                    .{
                        args.target.session,
                        if (ended.name.len > 0) " (" else "",
                        ended.name,
                        if (ended.name.len > 0) ")" else "",
                    },
                );
            return ended.outcome;
        }
        const policy = settings(ctx, a) catch standalone.Settings{};
        if (std.mem.eql(u8, policy.on_session_end, "next")) {
            switch (pick(ctx, a, args.path, args.target.session) catch Pick{
                .failure = .{ .code = "unavailable", .message = "" },
            }) {
                .session => |next| {
                    args.target = .{ .session = next };
                    continue;
                },
                .failure => {},
            }
        }
        note(
            ctx,
            "[venomx: session {s} ended{s}]",
            .{ args.target.session, if (serverGone(ctx, args.path)) "; server stopped" else "" },
        );
        return .{ .status = 0 };
    }
}

/// After an on-demand server's last session it exits promptly; give it a
/// short bounded moment so the message can say so.
fn serverGone(ctx: Context, path: proto.SocketOptions) bool {
    const deadline = monotonicMs() + 500;
    while (monotonicMs() < deadline) {
        var client = proto.Client.init(
            ctx.gpa,
            .{
                .tool = "venomx",
                .path = .{ .socket = path.socket, .environ = ctx.environ },
                .hello = .{
                    .identity = .{
                        .name = "venomx-attach",
                        .version = @import("../core/root.zig").version.version,
                    },
                    .caps = &.{},
                },
            },
        ) catch |err| return err == error.NotRunning;
        client.deinit();
        var none = [_]posix.pollfd{};
        _ = posix.poll(&none, 20) catch {};
    }
    return false;
}

// ------------------------------------------------------------ new

/// The server error to report: its own code when `new` declares it, else
/// its class (both are valid local failures).
fn relay(a: std.mem.Allocator, v: Value) !cli.Local.Outcome {
    const e = json.get(v, "error").?;
    const code = errorCode(v).?;
    const message = json.str(e, "message") orelse code;

    const declared = comptime blk: {
        var names: [new_errors.len][]const u8 = undefined;
        for (new_errors, 0..) |d, i| names[i] = d.code;
        break :blk names;
    };

    for (declared) |d| if (std.mem.eql(u8, d, code)) {
        const data = if (json.get(e, "data")) |x|
            (if (x == .object) x else Value{ .object = .empty })
        else
            Value{ .object = .empty };
        return .{
            .failure = .{
                .code = try a.dupe(u8, code),
                .message = try a.dupe(u8, message),
                .data = data,
            },
        };
    };

    const class = code[0 .. std.mem.indexOfScalar(u8, code, '.') orelse code.len];
    return .{
        .failure = .{
            .code = if (proto.errors.knownCode(class)) try a.dupe(u8, class) else "internal",
            .message = try a.dupe(u8, message),
        },
    };
}

const manager_marker = @import("../core/root.zig").manager_marker;
const new_errors = @import("../manifest.zig").local[1].errors;
const Value = std.json.Value;

/// Ensure a server, create a session and its shell workspace
/// with ordinary verbs, then attach unless detached.
fn newSession(given: Context, local: cli.Local.Context) !cli.Local.Outcome {
    const a = local.allocator;
    const params = local.params;
    var ctx = given;
    // `--config` is `VENOMX_CONFIG` for this start.
    const config: ?[]const u8 = if (json.str(params, "config")) |named|
        try cfg.absolutePath(a, named)
    else
        null;
    if (config) |file| ctx.environ = try withVariable(a, ctx.environ, "VENOMX_CONFIG", file);
    const env = ctx.environ;
    const nested = json.flag(params, "nested");
    // Before connecting: managed-context markers refuse, even when empty.
    const managed = env.getPosix("VENOMX_PRINCIPAL") != null or env.getPosix("VENOMX_PANE") != null;
    if (managed and !nested)
        return failure(
            "denied.startup_context",
            "venomx new refuses to run inside a venomx pane; use --nested=true with the pane's " ++
                "own token",
        );
    const own_token = env.getPosix("VENOMX_TOKEN");
    if (nested and (own_token == null or std.mem.eql(u8, own_token.?, "@owner")))
        return failure(
            "denied.startup_context",
            "--nested=true needs the caller's own VENOMX_TOKEN and never reads the owner file",
        );
    // Owner intent is implicit outside a pane.
    const owner: ?std.process.Environ = if (nested) null else try ownerEnviron(a, env);
    var started = false;
    var client = setupClient(ctx, local.path, owner) catch |err| blk: {
        if (err != error.NotRunning) return .{ .failure = connectFailure(err) };
        if (nested)
            return failure(
                "unavailable.not_running",
                "no venomx server is running; --nested never starts one",
            );
        var denial: []const u8 = "";
        started = true;
        break :blk startDaemon(
            ctx,
            a,
            local.path,
            owner,
            &denial,
        ) catch |e| return if (e == error.StartupContext)
            failure("denied.startup_context", denial)
        else
            startFailure(e);
    };
    var open = true;
    defer if (open) client.deinit();

    var notice: ?[]const u8 = null;
    const named = ctx.environ.getPosix("VENOMX_CONFIG") orelse "";
    if (config != null or (started and named.len > 0)) {
        const reply = try request(a, &client, 15, "server.get", struct {}{}, ctx.stopped);
        const server = okValue(reply) orelse return relay(a, reply);
        const used = json.str(server, "config").?;
        // Also when another start won the race with a file of its own.
        if (config) |file| if (!try sameFile(a, file, used)) return configConflict(a, file, used);
        if (started and !json.flag(server, "config_exists"))
            notice = try std.fmt.allocPrint(
                a,
                "{s} does not exist: using the default settings",
                .{used},
            );
    }

    // `--join` (bare venomx): a running session gets another screen, which
    // starts in the session its name showed last when that one is live.
    if (json.flag(params, "join") and !json.flag(params, "detached"))
        switch (try pickOn(ctx, a, &client, local.path, null)) {
            .session => |id| {
                client.deinit();
                open = false;
                return present(
                    ctx,
                    a,
                    .{
                        .target = .{ .session = id },
                        .path = local.path,
                        .raw = false,
                        .history = @intCast(json.int(params, "history").?),
                        .name = screenName(ctx, .{ .object = .empty }) orelse null,
                        .notice = notice,
                        .recall = true,
                    },
                );
            },
            // No session to join (or none readable): make one.
            .failure => {},
        };
    const cwd = json.str(params, "cwd") orelse try standalone.currentDir(a);
    const name = json.str(params, "name") orelse try standalone.defaultName(a, cwd);
    if (json.flag(params, "attach_existing")) {
        const listed = try request(
            a,
            &client,
            10,
            "session.list",
            struct {}{},
            ctx.stopped,
        );
        if (errorCode(listed) != null) return relay(a, listed);
        var matches: std.ArrayList([]const u8) = .empty;
        for (json.get(okValue(listed), "sessions").?.array.items) |s| if (std.mem.eql(
            u8,
            json.str(s, "name").?,
            name,
        )) try matches.append(a, json.str(s, "session").?);
        if (matches.items.len > 1) {
            const data = try std.json.parseFromSliceLeaky(
                Value,
                a,
                try std.json.Stringify.valueAlloc(a, .{ .sessions = matches.items }, .{}),
                .{},
            );
            return .{
                .failure = .{
                    .code = "conflict.ambiguous_name",
                    .message = "several sessions have that name; attach with --session",
                    .data = data,
                },
            };
        }
        if (matches.items.len == 1) {
            const id = matches.items[0];
            if (json.flag(params, "detached")) {
                if (notice) |text| note(ctx, "venomx: {s}", .{text});
                return localResult(a, .{ .session = id, .attached = true });
            }
            client.deinit();
            open = false;
            return present(
                ctx,
                a,
                .{
                    .target = .{ .session = id },
                    .path = local.path,
                    .raw = false,
                    .history = @intCast(json.int(params, "history").?),
                    .name = screenName(ctx, .{ .object = .empty }) orelse null,
                    .notice = notice,
                },
            );
        }
    }
    const created = try request(
        a,
        &client,
        11,
        "session.create",
        .{ .name = name },
        ctx.stopped,
    );
    if (errorCode(created) != null) return relay(a, created);
    const sid = json.str(okValue(created), "session").?;

    // The session is tagged `root` with its shell's directory, as the
    // new-session box tags its own, so the session list shows it. A refusal
    // leaves the session untagged.
    const Tag = struct { key: []const u8, value: []const u8 };
    _ = try request(
        a,
        &client,
        14,
        "session.tag",
        .{ .session = sid, .set = &[_]Tag{.{ .key = "root", .value = cwd }} },
        ctx.stopped,
    );

    const size = hostSize();
    var shell: app_mod.ShellPane = .{
        .session = sid,
        .cwd = cwd,
        .cols = size.cols,
        .rows = size.rows,
    };
    if (json.get(params, "argv")) |v| {
        const items = try a.alloc([]const u8, v.array.items.len);
        for (v.array.items, items) |x, *o| o.* = x.string;
        // A given command is sent without `restore`: the server default.
        shell.argv = items;
        shell.restore = null;
    } else {
        shell.program = try standalone.defaultShell(a, env);
        shell.argv = try standalone.loginArgv(a, shell.program.?);
    }
    const workspace = try request(a, &client, 12, "workspace.create", shell, ctx.stopped);
    if (errorCode(workspace) != null) {
        // Best effort: never leave the empty session behind.
        _ = request(
            a,
            &client,
            13,
            "session.remove",
            .{ .session = sid },
            ctx.stopped,
        ) catch {};
        return relay(a, workspace);
    }
    const w = okValue(workspace);
    if (json.flag(params, "detached")) {
        if (notice) |text| note(ctx, "venomx: {s}", .{text});
        return localResult(
            a,
            .{
                .session = sid,
                .workspace = json.str(w, "workspace").?,
                .pane = json.str(w, "pane").?,
            },
        );
    }
    client.deinit();
    open = false;
    return present(
        ctx,
        a,
        .{
            .target = .{ .session = sid },
            .notice = notice,
            .path = local.path,
            .raw = false,
            .history = @intCast(json.int(params, "history").?),
            .name = screenName(ctx, .{ .object = .empty }) orelse null,
        },
    );
}

/// Whether two absolute paths name one file, through symlinks too; for a
/// file that does not exist, its directory counts.
fn sameFile(a: std.mem.Allocator, x: []const u8, y: []const u8) !bool {
    return std.mem.eql(u8, x, y) or
        std.mem.eql(u8, try resolved(a, x), try resolved(a, y));
}

fn resolved(a: std.mem.Allocator, path: []const u8) ![]const u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (std.c.realpath(try a.dupeSentinel(u8, path, 0), &buf)) |real|
        return a.dupe(u8, std.mem.span(real));
    const dir = std.fs.path.dirname(path) orelse return path;
    const real = std.c.realpath(try a.dupeSentinel(u8, dir, 0), &buf) orelse return path;
    return std.fs.path.join(a, &.{ std.mem.span(real), std.fs.path.basename(path) });
}

fn configConflict(a: std.mem.Allocator, asked: []const u8, used: []const u8) !cli.Local.Outcome {
    var data: Value = .{ .object = .empty };
    try data.object.put(a, "config", .{ .string = used });
    return .{ .failure = .{
        .code = "conflict.config",
        .message = try std.fmt.allocPrint(
            a,
            "the running server uses {s}, not {s}; stop it first, or leave out --config",
            .{ used, asked },
        ),
        .data = data,
    } };
}

fn localResult(a: std.mem.Allocator, value: anytype) !cli.Local.Outcome {
    return .{
        .result = try std.json.parseFromSliceLeaky(
            Value,
            a,
            try std.json.Stringify.valueAlloc(a, value, .{}),
            .{},
        ),
    };
}

fn startFailure(err: anyerror) cli.Local.Outcome {
    return switch (err) {
        error.NotAllowed => failure(
            "unavailable.not_running",
            "no venomx server is running and daemon.interactive_start is false",
        ),
        error.StartupConfig => failure(
            "invalid_params.startup_config",
            "the startup configuration could not be read",
        ),
        error.StartupDeadline => failure(
            "unavailable.startup_deadline",
            "the server did not become ready within daemon.startup_timeout_ms",
        ),
        error.Interrupted, error.Cancelled => failure("cancelled", "interrupted"),
        error.DeniedToken => failure("denied.token", "owner authentication failed"),
        else => failure("unavailable.startup_failed", "the server candidate failed during startup"),
    };
}

/// Launch `serve --lifetime on-demand
/// --origin interactive` on the selected socket and wait for readiness
/// within daemon.startup_timeout_ms. A server that wins the race (on-demand
/// or persistent) is used as-is. Below a manager's marker it launches nothing
/// and fails error.StartupContext, with the failure's message in `denial`.
fn startDaemon(
    ctx: Context,
    a: std.mem.Allocator,
    path: proto.SocketOptions,
    owner: ?std.process.Environ,
    denial: *[]const u8,
) !proto.Client {
    const started = monotonicMs();
    const host = ctx.host orelse return error.NotAllowed;
    const policy = host.vtable.settings(
        host.ptr,
        a,
        ctx.environ,
    ) catch |err| return if (err == error.OutOfMemory)
        err
    else
        error.StartupConfig;

    if (!policy.interactive_start) return error.NotAllowed;
    const deadline = started + policy.startup_timeout_ms;
    const socket = try selectedSocket(a, .{ .socket = path.socket, .environ = ctx.environ });
    if (try manager_marker.find(a, socket)) |marker| {
        denial.* = try manager_marker.denial(a, marker);
        return error.StartupContext;
    }

    var failed = false;
    host.vtable.launch(host.ptr, a, socket, ctx.environ) catch |err| {
        if (err == error.OutOfMemory) return err;
        failed = true;
    };

    var delay: i32 = 5;
    while (true) {
        if (ctx.stopped.load(.monotonic)) return error.Interrupted;
        failed = (host.vtable.failed(host.ptr) catch true) or failed;
        if (connectWith(
            ctx,
            .{ .socket = socket, .environ = path.environ },
            owner,
            .ndjson,
        )) |client| {
            return client;
        } else |err| switch (err) {
            error.OutOfMemory, error.Interrupted => return err,
            // Not listening yet, or the owner file is not written yet.
            else => {},
        }
        if (monotonicMs() >= deadline)
            return if (failed) error.StartupFailed else error.StartupDeadline;
        var none = [_]posix.pollfd{};
        _ = posix.poll(&none, @intCast(@max(1, @min(delay, deadline - monotonicMs())))) catch {};
        delay = @min(delay * 2, 100);
    }
}

/// The name of the server on `path`, for the status line; null for the
/// default server and for a socket outside the runtime directory.
fn serverName(
    a: std.mem.Allocator,
    path: proto.SocketOptions,
    environ: std.process.Environ,
) !?[]u8 {
    const names = @import("../core/root.zig").server_name;
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const socket = selectedSocket(
        arena.allocator(),
        .{ .socket = path.socket, .environ = environ },
    ) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    const name = try names.of(arena.allocator(), socket, environ) orelse return null;
    if (std.mem.eql(u8, name, names.default)) return null;
    return try a.dupe(u8, name);
}

fn selectedSocket(a: std.mem.Allocator, path: proto.SocketOptions) ![]const u8 {
    const selected = try proto.os.socketPath(a, "venomx", path);
    if (std.fs.path.isAbsolute(selected)) return selected;
    return std.fs.path.join(a, &.{ try standalone.currentDir(a), selected });
}

/// Screens read the owner file unless the user
/// chose a token. The shared credential loader does the secure read.
fn ownerEnviron(a: std.mem.Allocator, environ: std.process.Environ) !?std.process.Environ {
    if (environ.getPosix("VENOMX_TOKEN") != null) return null;
    return try withVariable(a, environ, "VENOMX_TOKEN", "@owner");
}

/// `environ` with `name` set to `value`, in place of what it had.
fn withVariable(
    a: std.mem.Allocator,
    environ: std.process.Environ,
    name: []const u8,
    value: []const u8,
) !std.process.Environ {
    const old = environ.block.view().slice;
    var out: std.ArrayList(?[*:0]const u8) = .empty;
    for (old) |entry| {
        const bytes = std.mem.span(entry);
        if (std.mem.startsWith(u8, bytes, name) and
            bytes.len > name.len and
            bytes[name.len] == '=') continue;
        try out.append(a, entry);
    }
    try out.append(a, try std.fmt.allocPrintSentinel(a, "{s}={s}", .{ name, value }, 0));
    return .{ .block = .{ .slice = try out.toOwnedSliceSentinel(a, null) } };
}

pub const Link = struct {
    client: proto.Client,

    fn conn(self: *Link) *proto.Connection {
        return &self.client.connection;
    }
};

fn connect(ctx: Context, args: Args, owner: ?std.process.Environ) !proto.Client {
    if (@import("builtin").is_test) if (test_connect) |offline| return offline(ctx.gpa);
    return connectWith(ctx, args.path, owner, .binary);
}

fn connectWith(
    ctx: Context,
    path: proto.SocketOptions,
    owner: ?std.process.Environ,
    protocol: @import("proto").Protocol,
) !proto.Client {
    const caps = [_][]const u8{ "cancel", stream_capability };
    var tries: [2]?std.process.Environ = .{ owner, null };
    const attempts: []const ?std.process.Environ = if (owner != null) &tries else tries[1..];
    var last: anyerror = error.ConnectFailed;
    for (attempts) |env| {
        var client = try proto.Client.init(ctx.gpa, .{
            .tool = "venomx",
            .path = .{ .socket = path.socket, .environ = env orelse ctx.environ },
            .protocol = protocol,
            .hello = .{
                .identity = .{
                    .name = "venomx-attach",
                    .version = @import("../core/root.zig").version.version,
                },
                .caps = &caps,
            },
        });
        client.waitHello(.{ .stopped = ctx.stopped }) catch |err| {
            // Inside a managed tree the owner token is refused; the
            // pane's own rights apply instead.
            const retry = err == error.DeniedToken and
                env != null and
                client.token_failure == .owner_context;
            client.deinit();
            if (!retry) return err;
            last = error.DeniedToken;
            continue;
        };
        return client;
    }

    return last;
}

/// Blocking verb call on the fresh connection, before the presentation loop:
/// the `ok` value (in `a`) or the error code.
fn callValue(
    a: std.mem.Allocator,
    client: *proto.Client,
    id: i64,
    verb: []const u8,
    params: anytype,
) !union(enum) { ok: std.json.Value, err: []const u8 } {
    const v = try request(a, client, id, verb, params, null);
    if (okValue(v)) |ok| return .{ .ok = ok };
    return .{ .err = errorCode(v) orelse "internal" };
}

/// This connection's screen id (`screen.hello`), so a `screen.moved`
/// for this screen (`screen switch --from-pane`) lands even before any
/// ticket, in a session with no workspace yet. After a `screen.switch`,
/// `previous` keeps the id, and `popups` are the global popups shown or
/// hidden on it since the move. A screen of one pane names no session.
/// Only a screen may report its size or mint tickets.
/// `name` is the screen's name (given or numbered by the server);
/// `session` the session its name showed last, to reconnect to (asked
/// with `recall`); `start` the workspace the server put it on (asked with
/// `start`), one no other screen of the session shows.
const Hello = struct {
    id: []const u8,
    name: ?[]const u8 = null,
    session: ?[]const u8 = null,
    start: ?[]const u8 = null,
    popups: []const std.json.Value = &.{},
};

const HelloOptions = struct {
    previous: ?[]const u8 = null,
    name: ?[]const u8 = null,
    take: bool = false,
    recall: bool = false,
    start: bool = false,
    depth: []const u8,
};

/// error.NameInUse: another terminal has the name and `take` was not given.
fn identify(
    a: std.mem.Allocator,
    client: *proto.Client,
    session: ?[]const u8,
    o: HelloOptions,
) !?Hello {
    const reply = if (o.previous) |prev|
        try callValue(
            a,
            client,
            5,
            "screen.hello",
            .{
                .session = session,
                .previous = prev,
                .name = o.name,
                .start = o.start,
                .depth = o.depth,
            },
        )
    else
        try callValue(
            a,
            client,
            5,
            "screen.hello",
            .{
                .session = session,
                .name = o.name,
                .take = o.take,
                .recall = o.recall,
                .start = o.start,
                .depth = o.depth,
            },
        );

    switch (reply) {
        .ok => |v| if (json.str(v, "screen")) |id| {
            const popups = if (json.get(v, "popups")) |x|
                (if (x == .array) x.array.items else &.{})
            else
                &.{};
            return .{
                .id = id,
                .name = json.str(v, "name"),
                .session = json.str(v, "session"),
                .start = json.str(v, "start"),
                .popups = popups,
            };
        },
        .err => |code| if (std.mem.eql(u8, code, "conflict.screen_name")) return error.NameInUse,
    }

    return null;
}

fn sessionOf(target: app_mod.Target) ?[]const u8 {
    return switch (target) {
        .session => |sid| sid,
        .pane => null,
    };
}

fn subscribe(client: *proto.Client, target: app_mod.Target, raw: bool) !void {
    // The authorized `workspace.*` projection, staged through its
    // checkpoint, so new workspaces are not raced by a list-then-listen.
    // `pane.*` brings pane snapshot entities, whose `recovery`
    // object marks restored archives in the status line.
    switch (target) {
        // `session.*` reports the session's end.
        // `status.*` segments, `notify.*` and `config.*` (the
        // screen's status/attention settings) feed the status line.
        // `keys.*`: registered key binds reload on `keys.changed`.
        // `screen.*`: a program moved this screen with its ticket.
        .session => try client.request(
            @as(i64, 2),
            "events",
            .{
                .types = [_][]const u8{
                    "workspace.*",
                    "pane.*",
                    "session.*",
                    "screen.*",
                    "status.*",
                    "notify.*",
                    "config.*",
                    "keys.*",
                    "program.*",
                    "command.*",
                    "theme.*",
                    "server.stopping",
                },
            },
        ),
        // Raw passthrough has no status line: it only learns of a stop, and
        // of a change to the `images` settings.
        .pane => if (raw)
            try client.request(
                @as(i64, 2),
                "events",
                .{ .types = [_][]const u8{ "config.*", "server.stopping" } },
            )
        else
            try client.request(
                @as(i64, 2),
                "events",
                .{
                    .types = [_][]const u8{
                        "pane.*",
                        "status.*",
                        "notify.*",
                        "config.*",
                        "program.*",
                        "command.*",
                        "theme.*",
                        "server.stopping",
                    },
                },
            ),
    }
}

fn run(ctx: Context, args: Args) !cli.Local.Outcome {
    const ended = try runSession(ctx, args, null);
    if (ended.server_stopped) {
        note(ctx, "[venomx: server stopped]", .{});
        return .{ .status = 0 };
    }
    return ended.outcome;
}

pub const Ended = struct {
    outcome: cli.Local.Outcome,
    server_stopped: bool = false,
    session_ended: bool = false,
    detached: bool = false,
    taken: bool = false,
    name: []const u8 = "",
    switch_to: ?[]const u8 = null,
    focus: ?Focus = null,
    mode: ?KeyMode = null,
    globals: []const []const u8 = &.{},
    global_focus: ?[]const u8 = null,
    screen_id: ?[]const u8 = null,
    host: ?HostSeen = null,

    /// How the screen `app` ended with `result`, for the caller to act on:
    /// what it returns, and for a session switch what the next screen
    /// takes over. `keep` owns the copies.
    fn from(
        app: *const App,
        result: Outcome,
        name: []const u8,
        keep: ?std.mem.Allocator,
    ) !Ended {
        // Reasons are printed after the host terminal is restored.
        if (result.message) |m| return .{ .outcome = failure(switch (result.status) {
            3 => "not_found.pane",
            4 => "denied.read",
            6 => "unavailable",
            else => "failed",
        }, m) };
        const taken = if (app.quit) |q| std.mem.eql(u8, q, "taken over") else false;
        const detached = taken or if (app.quit) |q| std.mem.eql(u8, q, "detached") else false;
        // The session-picker's choice: the session to attach to next.
        const switch_to = if (app.switch_to) |id|
            (if (keep) |k| try k.dupe(u8, id) else null)
        else
            null;
        const focus: ?Focus = if (switch_to != null)
            (if (app.switch_focus) |f| Focus{
                .pane = try keep.?.dupe(u8, f.pane),
                .workspace = try keep.?.dupe(u8, f.workspace),
            } else null)
        else
            null;
        const mode: ?KeyMode = if (switch_to != null) app.keyMode() else null;
        // Global popups shown here stay shown in the next session.
        const globals: []const []const u8 = if (switch_to != null)
            try app.shownGlobals(keep.?)
        else
            &.{};
        const global_focus: ?[]const u8 = if (switch_to != null)
            (if (app.focusedGlobal()) |f| try keep.?.dupe(u8, f) else null)
        else
            null;
        const screen_id: ?[]const u8 = if (switch_to != null)
            (if (app.screen_id) |x| try keep.?.dupe(u8, x) else null)
        else
            null;
        return .{
            .screen_id = screen_id,
            .outcome = .{ .status = result.status },
            .server_stopped = app.server_stopped,
            .session_ended = app.session_ended,
            .detached = detached,
            .taken = taken,
            .name = name,
            .switch_to = switch_to,
            .focus = focus,
            .mode = mode,
            .globals = globals,
            .global_focus = global_focus,
            .host = .{ .images = app.host_images, .depth = app.chrome.mode },
        };
    }
};

/// `keep` owns the returned session name.
fn runSession(ctx: Context, args: Args, keep: ?std.mem.Allocator) !Ended {
    var arena_state = std.heap.ArenaAllocator.init(ctx.gpa);
    defer arena_state.deinit();
    const owner = try ownerEnviron(arena_state.allocator(), ctx.environ);
    var link: Link = .{
        .client = connect(ctx, args, owner) catch |err| return .{
            .outcome = .{ .failure = connectFailure(err) },
        },
    };
    defer link.client.deinit();
    if (!link.conn().hasCap(stream_capability))
        return .{
            .outcome = failure("unsupported", "the server does not offer venomx.pane_stream"),
        };
    var name: []const u8 = "";
    if (args.target == .session) {
        const a = arena_state.allocator();
        switch (try callValue(
            a,
            &link.client,
            1,
            "session.get",
            .{ .session = args.target.session },
        )) {
            .err => |code| {
                return .{ .outcome = sessionGetFailure(code) };
            },
            .ok => |v| {
                if (json.str(v, "name")) |n| if (keep) |k| {
                    name = try k.dupe(u8, n);
                };
            },
        }
        // Remember this server's epoch and the session.
        switch (try callValue(a, &link.client, 3, "run.list", .{ .limit = 1 })) {
            .ok => |v| if (json.str(v, "source")) |src| standalone.writeLast(
                a,
                ctx.environ,
                try selectedSocket(a, args.path),
                src,
                args.target.session,
            ),
            .err => {},
        }
    }
    // The colour depth the screen paints in, which the server's theme.get
    // reports. The host's answer to XTGETTCAP RGB may raise it later.
    const colour = if (args.host) |host|
        host.depth
    else
        term.theme.Mode.detect(null, ctx.environ_map);
    // The server picks the workspace the screen starts on (`start`): back
    // to the one its name showed here last, unless another screen shows it;
    // else one no screen shows. Not for a screen going to a pane.
    const start = args.focus == null and args.target == .session;
    const hi = if (!args.raw) identify(
        arena_state.allocator(),
        &link.client,
        sessionOf(args.target),
        .{
            .previous = args.previous,
            .name = args.name,
            .take = args.take,
            .recall = args.recall,
            .start = start,
            .depth = chrome_theme.depthName(colour),
        },
    ) catch |err| {
        if (err == error.NameInUse)
            return .{
                .outcome = failure(
                    "conflict.screen_name",
                    "another terminal has this screen name; --take takes it over",
                ),
            };
        return err;
    } else null;
    // The name showed another session last: reconnect there, keeping the
    // screen, as after a session switch.
    if (hi) |h| if (h.session) |back| if (keep) |k| return .{
        .outcome = .{ .status = 0 },
        .switch_to = try k.dupe(u8, back),
        .screen_id = try k.dupe(u8, h.id),
    };
    try subscribe(&link.client, args.target, args.raw);

    const shell = ctx.environ.getPosix("SHELL") orelse "/bin/sh";
    const size = hostSize();
    var app = try App.init(
        ctx.gpa,
        args.target,
        .{ .cols = size.cols, .rows = size.rows },
        .{ .history = args.history, .shell = shell },
    );
    defer app.deinit();
    try configureApp(&app, ctx, args, hi, size, colour, link.conn().max_frame);

    var probe: host_probe.Probe = .{};
    const result = blk: {
        var tty = try Tty.enter();
        defer tty.leave();
        var surface = try term.Surface.init(ctx.gpa, app.cols, app.rows);
        var out_buf: [64 * 1024]u8 = undefined;
        var stdout = std.Io.File.stdout().writerStreaming(ctx.io, &out_buf);
        const out = &stdout.interface;
        // A raw stream's output filter, between the pane and this terminal.
        var host: raw_filter.Host = .{ .out = out, .images = &app.images };
        defer {
            settleProbe(&probe);
            surface.deinit(out);
            if (app.host_title.pushed) out.writeAll(@import("host/root.zig").title.pop) catch {};
            raw_filter.restoreHost(
                out,
                app.host_input_enabled,
                if (args.raw) &host.filter else null,
            ) catch {};
            out.flush() catch {};
        }
        // Before any pane output, so the answers describe the host from
        // before the pane could change it. Attach doesn't wait: the colours
        // the host paints panes in are reported when the probe ends.
        const probing = std.c.isatty(posix.STDOUT_FILENO) != 0;
        if (probing) {
            try out.writeAll(host_probe.queries);
            probe.start(monotonicMs());
        }
        if (args.raw) {
            app.panes.items[0].stream.passthrough = host.passthrough();
            if (probing) host.filter.snapshot = &probe.snapshot;
        } else try out.writeAll(Tty.enter_sequence);
        try out.flush();
        const raw: ?*raw_filter.Host = if (args.raw) &host else null;
        break :blk try loop(ctx, args, owner, &link, &app, &surface, out, &probe, raw);
    };
    return Ended.from(&app, result, name, keep);
}

/// Sets up a new `app` for this terminal before its first frame: the
/// screen `hi` names, what a session switch carries over (key mode, global
/// popups, focus), and the first requests to the server.
fn configureApp(
    app: *App,
    ctx: Context,
    args: Args,
    hi: ?Hello,
    size: HostSize,
    colour: term.theme.Mode,
    max_frame: u32,
) !void {
    app.raw = args.raw;
    app.floor = app_mod.floor_size;
    app.home = ctx.environ.getPosix("HOME") orelse "";
    app.readLocalHost();
    app.app_glyphs.later(ctx.io, ctx.environ);
    app.disk = .{ .io = ctx.io };
    app.dir_fs = app.disk.?.fs();
    if (hi) |h| {
        app.screen_id = try app.a.dupe(u8, h.id);
        if (h.name) |n| app.screen_name = try app.a.dupe(u8, n);
        if (h.start) |w| app.want_workspace = try app.a.dupe(u8, w);
    }
    showNotice(app, args);
    // A screen moved from another session keeps its key mode there,
    // instead of starting over in `keys.start`.
    if (args.mode) |m| {
        app.setKeyMode(m);
        app.keyboard.mode_started = true;
    }
    for (args.globals) |id| try app.seedGlobal(
        id,
        if (args.global_focus) |f| std.mem.eql(u8, f, id) else false,
    );
    if (hi) |h| for (h.popups) |x| if (x == .object) {
        const pid = json.str(x, "pane") orelse continue;
        const show = json.get(x, "show") orelse continue;
        if (show == .bool) try app.reseedGlobal(pid, show.bool);
    };
    if (args.focus) |f| {
        const pane_owned = try ctx.gpa.dupe(u8, f.pane);
        errdefer ctx.gpa.free(pane_owned);
        app.want_focus = .{ .pane = pane_owned, .workspace = try ctx.gpa.dupe(u8, f.workspace) };
    }
    if (try serverName(app.a, args.path, ctx.environ)) |name| app.server_name = name;
    app.nested = ctx.environ.getPosix("VENOMX_PANE") != null;
    app.support = @import("../core/root.zig").glyphs.hostSupport(ctx.environ);
    try app.requestConfig();
    if (args.host) |host| app.host_images = host.images;
    // The chrome's theme comes from the server, in the host's colour mode.
    app.chrome = chrome_theme.chrome(.trve, colour);
    try app.reportColors();
    if (!args.raw) {
        try app.requestTheme();
        try app.requestNotifyCounts();
    }
    app.input_frame_limit = max_frame;
    try app.setHostGeometry(.{ .cell_width = size.cell_width, .cell_height = size.cell_height });
    app.host_input_enabled = !args.raw;
    if (args.raw) {
        const stream = &app.panes.items[0].stream;
        stream.mode = .raw;
        stream.formats = &.{.vt};
    }
    try app.resize(size.cols, size.rows);
}

/// Room for a frame that is kept for the next one.
const max_kept_frame = 1024 * 1024;

const Outcome = struct { status: u8, message: ?[]const u8 = null };

fn loop(
    ctx: Context,
    args: Args,
    owner: ?std.process.Environ,
    link: *Link,
    app: *App,
    surface: *term.Surface,
    out: *std.Io.Writer,
    probe: *host_probe.Probe,
    raw: ?*raw_filter.Host,
) !Outcome {
    var in_buf: [4096]u8 = undefined;
    var in_len: usize = 0;
    var escape_deadline: ?i64 = null;
    var frame: std.Io.Writer.Allocating = .init(ctx.gpa);
    defer frame.deinit();
    var pace: RenderPace = .{};
    var emulating_started = !args.raw;
    var children: exec.Children = .{};
    defer children.deinit(ctx.gpa);
    var probe_reported = false;
    while (true) {
        if (!probe_reported and probe.done) {
            probe_reported = true;
            try app.setHostColors(
                probe.snapshot.paneColors(),
                term.theme.Mode.detect(
                    if (probe.snapshot.rgb) .truecolor else null,
                    ctx.environ_map,
                ),
            );
            app.setHostImages(probe.snapshot.showsImages());
            app.setHostScheme(probe.snapshot.hostScheme());
            // The probe took in a scheme switch: its colours may predate it.
            if (probe.switched) app.hostSchemeSwitched();
        }
        // The host's colours changed with its scheme: ask again, unless a
        // probe is already asking.
        if (app.reprobe_host) {
            app.reprobe_host = false;
            if (probe.done and std.c.isatty(posix.STDOUT_FILENO) != 0) {
                probe.snapshot.scheme = app.host_scheme;
                try out.writeAll(host_probe.colour_queries);
                try out.flush();
                probe.startColours(monotonicMs());
                probe_reported = false;
            }
        }
        if (ctx.stopped.load(.monotonic)) {
            try app.detachAll();
            try drain(link, app);
            return .{ .status = 0 };
        }
        try app.syncImages();
        try app.recoverBackfill();
        try drain(link, app);
        if (app.quit) |reason| {
            // Hand queued CLOSE frames to the socket before leaving.
            const deadline = monotonicMs() + 200;
            while (link.conn().output.items.len > 0 and monotonicMs() < deadline) {
                _ = link.client.receive(10) catch break;
            }
            return .{
                .status = app.exit_status,
                .message = if (app.exit_status != 0) reason else null,
            };
        }
        const now_us = monotonicUs();
        const now = @divTrunc(now_us, std.time.us_per_ms);
        app.tick();
        try app.reportFocus();
        try runExecs(ctx, app, &children);
        const passthrough = args.raw and (app.panes.items[0].stream.vt == null);
        if (passthrough) {
            if (raw) |host| try host.syncImages();
            try out.flush();
            app.dirty = false;
            app.pane_damage = false;
        }
        if (!passthrough and app.needsRender() and pace.wait(now_us) == 0) {
            if (!emulating_started) {
                // The raw program may have left modes or margins active.
                // Start the presentation renderer on a clean alternate screen.
                // Its images would stay on top when it used that screen too.
                const removed = if (raw) |host| try host.filter.removeImages(out) else false;
                try out.writeAll("\x1b[!p\x1b[r");
                try out.writeAll(Tty.enter_sequence);
                if (removed) try out.writeAll("\x1b[2J");
                app.host_input_enabled = true;
                emulating_started = true;
            }
            try app.render(surface);
            frame.clearRetainingCapacity();
            try surface.present(ctx.io, ctx.environ_map, &frame.writer);
            try out.writeAll(frame.written());
            // A frame that sends images can take many megabytes, the next ones
            // do not.
            if (frame.writer.buffer.len > max_kept_frame) {
                frame.deinit();
                frame = .init(ctx.gpa);
            }
            if (app.host.items.len > 0) {
                try out.writeAll(app.host.items);
                app.host.clearRetainingCapacity();
            }
            try out.flush();
            pace.drew(now_us);
        }
        const conn = link.conn();
        var fds = [_]posix.pollfd{
            // A negative fd is skipped: held input waits in the tty queue.
            .{
                .fd = if (app.holdInput()) -1 else posix.STDIN_FILENO,
                .events = posix.POLL.IN,
                .revents = 0,
            },
            .{
                .fd = conn.fd,
                .events = posix.POLL.IN | (if (conn.output.items.len > 0) posix.POLL.OUT else @as(
                    i16,
                    0,
                )),
                .revents = 0,
            },
            .{ .fd = winch_pipe[0], .events = posix.POLL.IN, .revents = 0 },
        };
        var timeout: i32 = if (app.needsRender())
            @intCast(@max(1, std.math.divCeil(i64, pace.wait(now_us), std.time.us_per_ms) catch 1))
        else
            250;
        if (escape_deadline) |deadline| timeout = @intCast(@min(timeout, @max(0, deadline - now)));
        // The popup's delay and `keys.timeout_ms`; neither wakes an idle screen.
        if (app.nextWake()) |wake| timeout = @intCast(@min(timeout, @max(0, wake - now)));
        // Held input stays in the tty, so the probe has nothing to give back.
        if (!app.holdInput()) if (probe.nextWake()) |wake| {
            timeout = @intCast(@min(timeout, @max(0, wake - now)));
        };
        _ = posix.poll(&fds, timeout) catch |err| if (err != error.Interrupted) return err;
        if (fds[2].revents != 0) {
            var drop: [64]u8 = undefined;
            while (std.c.read(winch_pipe[0], &drop, drop.len) > 0) {}
            const size = hostSize();
            try app.setHostGeometry(
                .{ .cell_width = size.cell_width, .cell_height = size.cell_height },
            );
            try app.resize(size.cols, size.rows);
        }
        // The server first. Both can be queued, in either order; after a stall this
        // lets a key see a focus move that came first (a popup's removal), and a key typed before a
        // lost link is read before the reconnect.
        if (fds[1].revents != 0) {
            const ok = service(link, app, fds[1].revents) catch |err| switch (err) {
                error.OutOfMemory => return err,
                else => false,
            };
            if (fds[1].revents & posix.POLL.IN != 0) pace.received(monotonicUs());
            // A stopping on-demand server closes the connection right after
            // the final session.removed: that is the end.
            // So does a server stopped by server.stop, which said so first.
            if (!ok and (app.session_ended or app.server_stopped)) return .{ .status = 0 };
            if (!ok) {
                app.say("connection lost; reconnecting", .{});
                if (!try reconnect(ctx, args, owner, link, app))
                    return .{
                        .status = 6,
                        .message = "unavailable: lost the connection to the server",
                    };
            }
        }
        // Serving it can start a hold (a reconnect): the bytes then stay in the tty.
        if (!app.holdInput()) {
            // Room for what the probe may give back, as an incomplete
            // sequence that fills the buffer never completes.
            if (!probe.done and in_buf.len - in_len < 3 * host_probe.Probe.max_held) in_len = 0;
            var fresh = probe.tick(in_buf[in_len..], monotonicMs());
            if (fds[0].revents != 0) {
                const n = readHost(probe, in_buf[in_len + fresh ..]);
                if (n == 0) return .{ .status = 0 };
                if (n > 0) fresh += @intCast(n);
            }
            if (fresh > 0) {
                in_len += fresh;
                // Raw input retains host keyboard, mouse and paste encodings.
                // Leader d detaches; leader leader sends a literal leader.
                const used = if (args.raw and !emulating_started)
                    try rawInput(app, in_buf[0..in_len])
                else
                    try app.feedInput(in_buf[0..in_len]);
                if (used > 0) escape_deadline = null;
                std.mem.copyForwards(u8, in_buf[0 .. in_len - used], in_buf[used..in_len]);
                in_len -= used;
                // An incomplete sequence filling the buffer never completes.
                if (in_len == in_buf.len) in_len = 0;
            }
        }
        if (in_len == 1 and in_buf[0] == 0x1b and app.paste == null) {
            if (escape_deadline) |deadline| {
                if (monotonicMs() >= deadline) {
                    try app.flushEscape();
                    in_len = 0;
                    escape_deadline = null;
                }
            } else escape_deadline = monotonicMs() + 25;
        } else escape_deadline = null;
    }
}

/// One read of host input into `dest`. 0 is end of file. While the probe runs,
/// its replies are left out, so a read of nothing but replies returns -1.
fn readHost(probe: *host_probe.Probe, dest: []u8) isize {
    if (probe.done) return std.c.read(posix.STDIN_FILENO, dest.ptr, dest.len);
    var wire: [1024]u8 = undefined;
    const want = @min(wire.len, dest.len - host_probe.Probe.max_held);
    const n = std.c.read(posix.STDIN_FILENO, &wire, want);
    if (n <= 0) return n;
    const kept = probe.feed(wire[0..@intCast(n)], dest, monotonicMs());
    return if (kept == 0) -1 else @intCast(kept);
}

/// On the way out: replies still on their way would be typed at the shell,
/// and the restore wants them. Bounded, so a mute terminal costs `settle_ms`
/// once, and only when leaving within the probe's workspace. Other bytes read
/// here would be discarded by `Tty.leave` anyway.
fn settleProbe(probe: *host_probe.Probe) void {
    const deadline = monotonicMs() + host_probe.settle_ms;
    while (!probe.done) {
        const left = deadline - monotonicMs();
        if (left <= 0) break;
        var fds = [_]posix.pollfd{
            .{ .fd = posix.STDIN_FILENO, .events = posix.POLL.IN, .revents = 0 },
        };
        const ready = posix.poll(&fds, @intCast(left)) catch break;
        if (ready == 0 or fds[0].revents & posix.POLL.IN == 0) break;
        var dest: [1024 + host_probe.Probe.max_held]u8 = undefined;
        if (readHost(probe, &dest) == 0) break;
    }
    probe.giveUp();
}

/// Queue every pane's C→S frames and verb requests on the connection.
fn drain(link: *Link, app: *App) !void {
    const conn = link.conn();
    for (app.panes.items) |p| try p.stream.flush(conn, sendFrame);
    try app.flushRequests(conn, sendLine);
    app.collect();
}

fn sendLine(conn: *proto.Connection, line: []const u8) anyerror!void {
    try conn.sendMessage(.{ .ndjson = line });
}

fn sendFrame(conn: *proto.Connection, stream: u32, o: pane_stream.Out) anyerror!void {
    try conn.sendMessage(.{ .frame = .{ .kind = o.kind, .stream = stream, .payload = o.payload } });
}

/// One socket turn. Returns false when the connection is gone.
/// Socket reads (of at most 8 KiB each) one wakeup may take: 256 KiB, one
/// full PTY frame.
const read_burst = 32;

fn service(link: *Link, app: *App, revents: i16) !bool {
    const conn = link.conn();
    if (revents & (posix.POLL.ERR | posix.POLL.NVAL) != 0) return false;
    if (revents & posix.POLL.OUT != 0) try conn.flush();
    if (revents & posix.POLL.IN != 0) {
        // Drain a bounded burst per wakeup: one 8 KiB read per poll lets a
        // flood outrun this screen into an overflow resync, while
        // the bound still leaves host input and rendering a turn.
        for (0..read_burst) |_| {
            const more = conn.read() catch |err| return if (err == error.EndOfStream)
                false
            else
                err;
            while (try conn.next()) |msg| {
                if (msg != .frame) continue;
                const f = msg.frame;
                if (f.stream == 0) {
                    if (f.kind == proto.Kind.control)
                        app.control(f.payload) catch |err| if (err == error.OutOfMemory) return err;
                    if (f.kind == proto.Kind.err or f.kind == proto.Kind.close) return false;
                    continue;
                }
                try app.frame(f.stream, f.kind, f.payload);
            }
            if (!more) break;
        }
    } else if (revents & posix.POLL.HUP != 0) return false;
    return true;
}

/// A lost connection restores each stream independently. With
/// the same server source each stream resumes at its applied offset;
/// otherwise the server sends a fresh snapshot.
pub fn reconnect(
    ctx: Context,
    args: Args,
    owner: ?std.process.Environ,
    link: *Link,
    app: *App,
) !bool {
    const deadline = monotonicMs() + 5000;
    while (monotonicMs() < deadline) {
        if (ctx.stopped.load(.monotonic)) return false;
        var fresh = connect(ctx, args, owner) catch {
            var none = [_]posix.pollfd{};
            _ = posix.poll(&none, 100) catch {};
            continue;
        };
        link.client.deinit();
        link.client = fresh;
        fresh = undefined;
        app.cancelPaste();
        app.input_frame_limit = link.conn().max_frame;
        // A new connection is a new screen to the server; ask before the
        // streams attach, so no frame is read past.
        const skip = @import("builtin").is_test and test_connect != null;
        if (!args.raw and !skip) {
            var scratch = std.heap.ArenaAllocator.init(app.a);
            defer scratch.deinit();
            const hi = identify(
                scratch.allocator(),
                &link.client,
                sessionOf(args.target),
                .{
                    .name = app.screen_name orelse args.name,
                    .depth = chrome_theme.depthName(app.chrome.mode),
                },
            ) catch |err| if (err == error.NameInUse)
                null
            else
                return err;
            if (app.screen_id) |old| app.a.free(old);
            app.screen_id = if (hi) |h| try app.a.dupe(u8, h.id) else null;
        }
        try app.reattachStreams();
        app.pending.clearRetainingCapacity();
        app.clearPresses();
        if (args.target == .session) {
            app.topology_ready = false;
            try subscribe(&link.client, args.target, args.raw);
        }
        try app.requestConfig();
        if (!args.raw) try app.requestTheme();
        if (!args.raw) {
            app.notify_pending = false;
            try app.requestNotifyCounts();
        }
        app.say("reconnected", .{});
        return true;
    }

    return false;
}

var winch_pipe: [2]posix.fd_t = .{ -1, -1 };

fn onWinch(_: posix.SIG) callconv(.c) void {
    const byte = [_]u8{1};
    _ = std.c.write(winch_pipe[1], &byte, 1);
}

const Tty = struct {
    saved: posix.termios,

    // Request normalized host input independently of each pane's modes,
    // focus reports (1004) so the server knows which screen has focus, and
    // colour scheme reports (2031) so the theme can follow the host's.
    // Unsupported Kitty keyboard requests are ignored by legacy hosts.
    const enter_sequence = "\x1b[?1049h\x1b[?1003h\x1b[?1006h\x1b[?1004h\x1b[?2004h\x1b[?2031h" ++
        "\x1b[>31u";

    fn enter() !Tty {
        if (@import("../core/root.zig").os.pipe2(
            &winch_pipe,
            .{ .NONBLOCK = true, .CLOEXEC = true },
        ) != 0) return error.PipeFailed;

        var act: posix.Sigaction = .{
            .handler = .{ .handler = onWinch },
            .mask = posix.sigemptyset(),
            .flags = posix.SA.RESTART,
        };

        posix.sigaction(.WINCH, &act, null);
        const saved = try posix.tcgetattr(posix.STDIN_FILENO);
        // NOW, not FLUSH: keystrokes typed while the screen was starting
        // (typeahead) stay queued and reach the pane once attached. FLUSH
        // discarded them, so `venomx` followed at once by `exit` lost the
        // exit.
        try posix.tcsetattr(posix.STDIN_FILENO, .NOW, term.Host.rawMode(saved));

        return .{ .saved = saved };
    }

    fn leave(self: *Tty) void {
        posix.tcsetattr(posix.STDIN_FILENO, .FLUSH, self.saved) catch {};
        var act: posix.Sigaction = .{
            .handler = .{ .handler = posix.SIG.DFL },
            .mask = posix.sigemptyset(),
            .flags = 0,
        };
        posix.sigaction(.WINCH, &act, null);
        for (winch_pipe) |fd| if (fd >= 0) {
            _ = std.c.close(fd);
        };
        winch_pipe = .{ -1, -1 };
    }
};

fn ioctlRequest(comptime value: anytype) c_int {
    return @bitCast(@as(u32, @intCast(value)));
}

const HostSize = struct {
    cols: u16,
    rows: u16,
    cell_width: ?u16 = null,
    cell_height: ?u16 = null,
};

fn hostSize() HostSize {
    var ws: posix.winsize = .{ .row = 0, .col = 0, .xpixel = 0, .ypixel = 0 };
    if (std.c.ioctl(posix.STDOUT_FILENO, ioctlRequest(posix.T.IOCGWINSZ), @intFromPtr(&ws)) != 0 or
        ws.col == 0 or
        ws.row == 0) return .{ .cols = 80, .rows = 24 };
    return .{
        .cols = ws.col,
        .rows = ws.row,
        .cell_width = if (ws.xpixel >= ws.col) ws.xpixel / ws.col else null,
        .cell_height = if (ws.ypixel >= ws.row) ws.ypixel / ws.row else null,
    };
}

/// Raw input sees host bytes: only the leader's legacy byte (0x02 for the
/// default `ctrl+b`) and a one-key detach bind are intercepted, the latter
/// in its legacy form (`ESC D` for `alt+D`) or its Kitty one (`CSI 100;4u`).
fn rawInput(app: *App, bytes: []const u8) !usize {
    const stream = &app.panes.items[0].stream;
    const keys_mod = @import("../core/root.zig").keys;
    const leader = if (app.keyboard.map.settings.leader) |l| keys_mod.legacyByte(l) orelse 0 else 0;
    var start: usize = 0;
    for (bytes, 0..) |byte, i| {
        if (!app.raw_leader and
            byte == 0x1b and
            i + 1 < bytes.len and
            (keys_mod.rawDetach(
                &app.keyboard.map.keymap,
                bytes[i + 1],
            ) or keys_mod.rawKittyDetach(&app.keyboard.map.keymap, bytes[i..])))
        {
            try stream.input(bytes[start..i]);
            try app.run(.{ .local = .detach });
            return bytes.len;
        }
        if (app.raw_leader) {
            app.raw_leader = false;
            if (byte == 'd') {
                try app.run(.{ .local = .detach });
                return bytes.len;
            }
            if (byte != leader) try stream.input(&.{leader});
            try stream.input(bytes[i..][0..1]);
            start = i + 1;
        } else if (byte == leader) {
            try stream.input(bytes[start..i]);
            start = i + 1;
            app.raw_leader = true;
        }
    }

    try stream.input(bytes[start..]);
    return bytes.len;
}

/// Run queued `exec` bindings and report failed ones.
fn runExecs(ctx: Context, app: *App, children: *exec.Children) !void {
    if (children.reap()) |failed| app.say(
        "exec binding {s} {d}",
        .{ if (failed.signaled) "killed by signal" else "exited", failed.status },
    );
    if (app.execs.items.len == 0) return;
    var arena = std.heap.ArenaAllocator.init(ctx.gpa);
    defer arena.deinit();
    const env = try exec.childEnviron(arena.allocator(), ctx.environ);
    for (app.execs.items) |x| {
        defer x.deinit(app.a);
        const pid = exec.spawn(ctx.gpa, x.argv, env) catch {
            app.say("exec binding {s} could not start", .{x.argv[0]});
            continue;
        };
        try children.pids.append(ctx.gpa, pid);
    }
    app.execs.clearRetainingCapacity();
}

const monotonicMs = @import("../core/root.zig").clock.monotonicMs;
const monotonicUs = @import("../core/root.zig").clock.monotonicUs;
const RenderPace = @import("RenderPace.zig");

/// Test builds only: when set, `connect` returns this client instead of dialing
/// the socket, and `reconnect` asks no `screen.hello`, so the reconnect lifecycle
/// runs with no server. Production builds never read it.
pub var test_connect: ?*const fn (std.mem.Allocator) proto.Client = null;
