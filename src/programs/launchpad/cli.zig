//! `launchpad list` and `launchpad run`: the launchpad's local commands, so a
//! replacement menu (an fzf script, say) reuses its entries, ranking and
//! history. They compose public verbs: `config.get` for the `launchpad`
//! section, `pane.get` and `session.get` for the working directory,
//! `pane.open` or `workspace.create` to start the app and
//! `screen.focus` to move the caller's screens to it. The popup
//! (`tui.zig`) launches through the same `launch`.

const std = @import("std");
const proto = @import("proto");
const json = proto.json;
const cfg = @import("cfg");
const cli = @import("cli");
const launchpad = @import("model.zig");
const switcher = @import("switch_mode.zig");
const history_mod = @import("history.zig");
const standalone = @import("../../cli/root.zig").standalone;
const host_layer = @import("../host.zig");
const errorCode = host_layer.errorCode;
const okValue = host_layer.okValue;
const Value = std.json.Value;
const Outcome = cli.Local.Outcome;

pub const Ctx = struct {
    a: std.mem.Allocator,
    io: std.Io,
    environ: std.process.Environ,
    /// Notes a signal event that comes during a request (the popup follows
    /// the signal).
    call: host_layer.Call,

    pub fn request(self: *Ctx, verb: []const u8, params: anytype) !Value {
        return self.call.request(self.a, verb, params);
    }
};

/// Codes `launchpad list` and `launchpad run` declare; any other server
/// error is reported as its class, with the code in `data.code`.
const declared = [_][]const u8{
    "not_found.entry",
    "not_found.pane",
    "not_found.session",
    "not_found.workspace",
    "invalid_params.config",
    "invalid_params.target",
    "denied.read",
    "denied.spawn",
    "denied.screen_ticket",
    "unavailable.spawn",
    "unavailable.cwd",
    "not_found.cwd",
};

pub fn call(ctx: *Ctx, name: []const u8, params: Value) !Outcome {
    if (std.mem.eql(u8, name, "launchpad.list") and
        std.mem.eql(u8, json.str(params, "mode") orelse "apps", "switch"))
        return switchRows(ctx, json.str(params, "query") orelse "");
    var config = switch (try loadConfig(ctx)) {
        .ok => |x| x,
        .failure => |f| return .{ .failure = f },
    };
    const known = switch (try loadCatalogue(ctx, &config)) {
        .ok => |x| x,
        .failure => |f| return .{ .failure = f },
    };
    const path = ctx.environ.getPosix("PATH") orelse "";
    const apps = try loadDesktop(ctx, &config);
    const list = try launchpad.items(ctx.a, &config, apps, known, path);
    var history = try history_mod.load(ctx.a, ctx.environ);
    const now = proto.grants.nowSeconds();
    if (std.mem.eql(u8, name, "launchpad.list")) {
        const query = json.str(params, "query") orelse "";
        return listed(ctx.a, list, &config, &history, now, query);
    }
    return run(ctx, &config, list, &history, now, params);
}

pub const Loaded = union(enum) { ok: launchpad.Config, failure: cli.Local.Failure };

pub fn loadConfig(ctx: *Ctx) !Loaded {
    const v = try ctx.request("config.get", .{ .key = "launchpad" });
    if (errorCode(v) != null) return .{ .failure = daemonFailure(ctx.a, v) };
    const content = okValue(v).?.object.get("content") orelse return .{
        .failure = .{
            .code = "invalid_params.config",
            .message = "config get returned no launchpad section",
        },
    };
    if (content != .string)
        return .{
            .failure = .{
                .code = "invalid_params.config",
                .message = "config get returned no launchpad section",
            },
        };
    const config = cfg.json.parse(launchpad.Config, ctx.a, content.string, null) catch |err| {
        if (err == error.OutOfMemory) return err;
        return .{
            .failure = .{
                .code = "invalid_params.config",
                .message = "the launchpad section cannot be read",
            },
        };
    };
    return .{ .ok = config };
}

pub const CatalogueLoaded = union(enum) {
    ok: []const launchpad.catalogue.App,
    failure: cli.Local.Failure,
};

/// The catalogue file (`catalogue.zig`); none read when
/// `launchpad.sources` leaves it out.
pub fn loadCatalogue(ctx: *Ctx, config: *const launchpad.Config) !CatalogueLoaded {
    if (!config.has(.catalogue)) return .{ .ok = &.{} };
    return switch (try launchpad.catalogue.load(ctx.a, ctx.environ)) {
        .ok => |x| .{ .ok = x },
        .failure => |why| .{ .failure = .{ .code = "invalid_params.config", .message = why } },
    };
}

/// The terminal apps of the desktop entries (`desktop.zig`); none read when
/// `launchpad.sources` leaves them out. Unreadable files are skipped. This
/// reads the host's files, so only the commands that list call it.
pub fn loadDesktop(ctx: *Ctx, config: *const launchpad.Config) ![]const launchpad.desktop.App {
    if (!config.has(.desktop)) return &.{};
    return launchpad.desktop.load(ctx.a, ctx.io, .{
        .environ = ctx.environ,
        .path = ctx.environ.getPosix("PATH") orelse "",
    });
}

const ListedItem = struct {
    id: []const u8,
    source: []const u8,
    rank: usize,
    score: i32,
    installed: bool,
    argv: []const []const u8,
    description: ?[]const u8 = null,
    layer: ?launchpad.Layer = null,
    workspace: ?[]const u8 = null,
    launches: ?u32 = null,
    last_launch: ?i64 = null,
};

fn listed(
    a: std.mem.Allocator,
    list: []const launchpad.Item,
    config: *const launchpad.Config,
    history: *const history_mod.History,
    now: i64,
    query: []const u8,
) !Outcome {
    const ranked = try launchpad.rank(
        a,
        list,
        if (config.has(.recent)) history else null,
        now,
        query,
    );
    var out: std.ArrayList(ListedItem) = .empty;
    for (ranked, 1..) |r, n| {
        const x = list[r.index];
        const rec = history.find(x.id);
        try out.append(a, .{
            .id = x.id,
            .source = @tagName(x.kind),
            .rank = n,
            .score = r.score,
            .installed = x.installed,
            .argv = x.argv,
            .description = x.description,
            .layer = if (x.entry) |e| e.layer else null,
            .workspace = if (x.entry) |e| e.workspace else null,
            .launches = if (rec) |h| h.count else null,
            .last_launch = if (rec) |h| h.last else null,
        });
    }
    return .{ .result = try toValue(a, .{ .items = out.items }) };
}

const SwitchRow = struct {
    kind: []const u8,
    session: []const u8,
    session_name: []const u8,
    workspace: ?[]const u8,
    number: ?u32,
    name: []const u8,
    title: ?[]const u8,
    cwd: ?[]const u8,
    count: ?usize,
    shown_on: ?[]const []const u8,
    attention: switcher.Attention,
    stashed: bool,
    exited: bool,
    pane: ?[]const u8,
    focus: ?[]const u8,
};

/// `launchpad list --mode switch`: the switch mode's rows, best first, and
/// where the caller runs.
fn switchRows(ctx: *Ctx, query: []const u8) !Outcome {
    const a = ctx.a;
    const world = switch (try switcher.load(ctx)) {
        .ok => |x| x,
        .failure => |why| return .{ .failure = daemonFailure(a, why.reply) },
    };
    const ranked = try switcher.rank(a, world.rows, query);
    const out = try a.alloc(SwitchRow, ranked.len);
    for (ranked, out) |i, *o| {
        const r = world.rows[i];
        const session = r.kind == .session;
        o.* = .{
            .kind = @tagName(r.kind),
            .session = r.session,
            .session_name = r.session_name,
            .workspace = r.workspace,
            .number = if (session) null else r.number,
            .name = r.name,
            .title = if (r.kind == .pane) r.title else null,
            .cwd = r.cwd,
            .count = if (r.kind == .pane) null else r.count,
            .shown_on = if (r.kind == .workspace) r.shown_on else null,
            .attention = r.attention,
            .stashed = r.stashed,
            .exited = r.exited,
            .pane = r.id,
            .focus = r.pane,
        };
    }
    const here = world.here;
    return .{ .result = try toValue(a, .{
        .rows = out,
        .here = .{ .screen = here.screen, .session = here.session, .workspace = here.workspace },
    }) };
}

fn run(
    ctx: *Ctx,
    config: *const launchpad.Config,
    list: []const launchpad.Item,
    history: *history_mod.History,
    now: i64,
    params: Value,
) !Outcome {
    const split: Split = if (json.str(params, "split")) |s|
        std.meta.stringToEnum(Split, s) orelse .beside
    else
        .beside;
    return launch(ctx, config, list, history, now, .{
        .id = json.str(params, "id").?,
        .layer = json.str(params, "layer"),
        .workspace = json.str(params, "workspace"),
        .stashed = json.flag(params, "stashed"),
        .near = json.str(params, "near"),
        .ticket = json.str(params, "ticket"),
        .split = split,
    });
}

/// Where a tiled app goes when nothing else places it: beside the
/// reference pane (along its longer side), to its right, below it, or
/// wherever the server puts it in the reference pane's workspace. For an
/// app (rules_first), a matching rule's workspace or screen beats all but
/// none.
pub const Split = enum { beside, right, down, none };

/// One launch: the app and how it opens.
pub const Request = struct {
    id: []const u8,
    /// tile or float; default: the entry's.
    layer: ?[]const u8 = null,
    /// Default: the entry's, else the reference pane's.
    workspace: ?[]const u8 = null,
    /// Open in a new workspace (the session's lowest free number).
    new_workspace: bool = false,
    stashed: bool = false,
    /// The reference pane; default: the caller's own ($VENOMX_PANE).
    near: ?[]const u8 = null,
    ticket: ?[]const u8 = null,
    split: Split = .beside,
    /// Open the app on this folder (absolute): its working directory, and
    /// the argument of a desktop app whose `Exec` takes a file or URL.
    folder: ?[]const u8 = null,
};

/// Launch `req.id`: open it with `pane.split` beside the reference pane,
/// `workspace.create` for a new workspace, or `pane.open`; record it in
/// the history and move the screens viewing the caller's pane to it. An
/// app whose program is not on PATH starts nothing.
pub fn launch(
    ctx: *Ctx,
    config: *const launchpad.Config,
    list: []const launchpad.Item,
    history: *history_mod.History,
    now: i64,
    req: Request,
) !Outcome {
    const a = ctx.a;
    const item = launchpad.find(list, req.id) orelse return failure(
        "not_found.entry",
        "no launchpad entry has this id (see launchpad list)",
    );
    if (!item.installed) {
        const message = try std.fmt.allocPrint(
            a,
            "{s} is not installed: {s} is not on PATH",
            .{ item.id, item.argv[0] },
        );
        return .{
            .failure = .{
                .code = "unavailable.spawn",
                .message = message,
                .data = try toValue(a, .{ .reason = "not_found" }),
            },
        };
    }
    var entry: launchpad.Entry = if (item.entry) |e| e.* else .{ .name = item.id };
    var argv = item.argv;
    if (req.folder) |dir| {
        entry.cwd = dir;
        if (item.exec) |exec| argv = launchpad.desktop.argvIn(a, exec, item.id, dir) catch
            return failure("invalid_params.target", "the folder cannot be passed to this app");
    }
    const outcome = try start(ctx, config, item.id, null, argv, entry, req, true);
    if (outcome == .result and req.folder == null and config.history > 0) {
        try history.record(a, item.id, now);
        history.trim(a, config.history);
        history_mod.save(a, ctx.environ, history.*) catch {};
    }
    return outcome;
}

/// Runs the command line `text` through the user's shell (`$SHELL -c`,
/// else the login shell, else /bin/sh) in launchpad.cwd, placed as an app,
/// in a pane that stays when it exits so its output can be read. Its `app`
/// tag is the program it names; it is not recorded in the history.
pub fn runCommand(
    ctx: *Ctx,
    config: *const launchpad.Config,
    text: []const u8,
    req: Request,
) !Outcome {
    const a = ctx.a;
    const cmd = launchpad.Command.of(text);
    if (cmd.text.len == 0) return failure("invalid_params.target", "nothing to run");
    const shell = try standalone.defaultShell(a, ctx.environ);
    const argv = try a.dupe([]const u8, &.{ shell, "-c", cmd.text });
    const tags = try a.dupe(
        cfg.StringMap.Entry,
        &.{.{ .name = "app", .value = std.fs.path.basename(cmd.word) }},
    );
    return start(
        ctx,
        config,
        cmd.text,
        null,
        argv,
        .{ .name = cmd.text, .on_exit = .keep, .tags = .{ .entries = tags } },
        req,
        false,
    );
}

/// Opens the user's login shell in directory `dir` (absolute), placed as an
/// app, in a pane that goes when the shell exits; not recorded in the
/// history.
pub fn openShell(
    ctx: *Ctx,
    config: *const launchpad.Config,
    dir: []const u8,
    req: Request,
) !Outcome {
    const a = ctx.a;
    const shell = try standalone.defaultShell(a, ctx.environ);
    return start(
        ctx,
        config,
        dir,
        shell,
        try standalone.loginArgv(a, shell),
        .{ .name = dir, .cwd = dir, .on_exit = .remove, .restore = .relaunch },
        req,
        false,
    );
}

/// Opens `argv` (running `program`, default argv[0]) as `entry` says, placed
/// by `req`, and moves the screens to it. With `rules_first` a matching
/// server rule's workspace, screen and on_exit beat the reference pane and
/// the entry's on_exit.
fn start(
    ctx: *Ctx,
    config: *const launchpad.Config,
    id: []const u8,
    program: ?[]const u8,
    argv: []const []const u8,
    entry: launchpad.Entry,
    req: Request,
    rules_first: bool,
) !Outcome {
    const a = ctx.a;
    const ticket = req.ticket;
    const near = req.near;
    const own = ctx.environ.getPosix("VENOMX_PANE");
    // The pane the app opens beside and takes its cwd from: --near, else
    // the caller's own pane.
    const ref_id = near orelse own;
    const ref = if (ref_id) |p| switch (try paneInfo(ctx, p)) {
        .ok => |x| x,
        .failure => |f| if (near != null) return .{ .failure = f } else null,
    } else null;

    // The working directory: the entry's mode, else launchpad.cwd.
    var places: launchpad.Places = .{ .home = ctx.environ.getPosix("HOME") };
    const mode = entry.cwd orelse config.cwd;
    if (ref) |r| {
        places.focused = r.cwd;
        if (places.focused == null or std.mem.eql(u8, mode, "session"))
            places.root = try sessionRoot(ctx, r.session);
    }
    const cwd = try launchpad.resolveCwd(a, mode, places);

    var open: std.json.ObjectMap = .empty;
    try open.put(a, "argv", try strings(a, argv));
    if (program) |x| try open.put(a, "program", .{ .string = x });
    if (cwd) |dir| try open.put(a, "cwd", .{ .string = dir });
    if (entry.env.entries.len > 0) {
        var env: std.json.Array = .init(a);
        for (entry.env.entries) |e| {
            var pair: std.json.ObjectMap = .empty;
            try pair.put(a, "name", .{ .string = e.name });
            try pair.put(
                a,
                "value",
                .{ .string = (try launchpad.expand(a, e.value, places.home)) orelse e.value },
            );
            try env.append(.{ .object = pair });
        }
        try open.put(a, "env", .{ .array = env });
    }
    if (entry.tags.entries.len > 0) {
        var tags: std.json.Array = .init(a);
        for (entry.tags.entries) |e| {
            var pair: std.json.ObjectMap = .empty;
            try pair.put(a, "key", .{ .string = e.name });
            try pair.put(a, "value", .{ .string = e.value });
            try tags.append(.{ .object = pair });
        }
        try open.put(a, "tags", .{ .array = tags });
    }
    try open.put(a, "on_exit", .{ .string = @tagName(entry.on_exit orelse config.on_exit) });
    if (entry.restore) |r| try open.put(a, "restore", .{ .string = @tagName(r) });
    // Placement: the request, then the entry, then (rules_first) the
    // server's rules, then next to the reference pane.
    const layer = req.layer orelse if (entry.layer) |l| @tagName(l) else null;
    const float = if (layer) |l| std.mem.eql(u8, l, "float") else false;
    const workspace = req.workspace orelse entry.workspace;
    var verb: []const u8 = "pane.open";
    if (ticket == null and req.new_workspace and !req.stashed and !float) {
        const r = ref orelse return failure(
            "invalid_params.target",
            "a new workspace needs a reference pane (--near, or run from a pane)",
        );
        verb = "workspace.create";
        try open.put(a, "session", .{ .string = r.session });
    } else {
        if (ticket) |t| try open.put(a, "ticket", .{ .string = t });
        if (rules_first) try open.put(a, "rules_first", .{ .bool = true });
        if (layer) |l| try open.put(a, "layer", .{ .string = l });
        if (entry.float) |f| try open.put(a, "float", .{ .string = f });
        if (req.stashed) try open.put(a, "stashed", .{ .bool = true });
        if (workspace) |w| {
            try open.put(a, "workspace", .{ .string = w });
            if (ticket == null) if (ref) |r| try open.put(a, "session", .{ .string = r.session });
        } else if (ref) |r| if (!r.popup) {
            // --split none opens in the reference pane's workspace; else next
            // to the pane, splitting a live tile on the --split side.
            if (req.split == .none) {
                try open.put(a, "workspace", .{ .string = r.workspace });
            } else {
                try open.put(a, "pane", .{ .string = r.pane });
                if (splitAxis(req.split)) |x| try open.put(a, "axis", .{ .string = x });
            }
        };
    }

    const opened = try ctx.request(verb, Value{ .object = open });
    if (errorCode(opened) != null) return .{ .failure = daemonFailure(a, opened) };
    const ok = okValue(opened).?;
    const pane = json.str(ok, "pane").?;

    // Focus follows: the screens viewing the caller's pane (else --near)
    // move to the new one.
    var focused = false;
    if (!req.stashed) if (own orelse near) |from| if (!std.mem.eql(u8, from, pane)) {
        const moved = try ctx.request("screen.focus", .{ .from_pane = from, .pane = pane });
        focused = errorCode(moved) == null;
    };
    return .{ .result = try toValue(a, .{
        .id = id,
        .pane = pane,
        .workspace = json.str(ok, "workspace"),
        .session = json.str(ok, "session"),
        .layer = json.str(ok, "layer") orelse if (std.mem.eql(u8, verb, "pane.open"))
            null
        else
            @as(?[]const u8, "tile"),
        .stashed = req.stashed,
        .cwd = cwd,
        .focused = focused,
    }) };
}

/// The split axis --split names; null leaves it to the longer side.
fn splitAxis(split: Split) ?[]const u8 {
    return switch (split) {
        .right => "cols",
        .down => "rows",
        .beside, .none => null,
    };
}

pub const PaneInfo = struct {
    pane: []const u8,
    workspace: []const u8,
    session: []const u8,
    cwd: ?[]const u8,
    title: []const u8 = "",
    popup: bool = false,
};

const PaneLookup = union(enum) { ok: PaneInfo, failure: cli.Local.Failure };

pub fn paneInfo(ctx: *Ctx, id: []const u8) !PaneLookup {
    const v = try ctx.request("pane.get", .{ .pane = id });
    if (errorCode(v) != null) return .{ .failure = daemonFailure(ctx.a, v) };
    const o = okValue(v).?;
    const layer = json.str(o, "layer") orelse "";
    return .{ .ok = .{
        .pane = json.str(o, "pane") orelse id,
        .workspace = json.str(o, "workspace") orelse "",
        .session = json.str(o, "session") orelse "",
        .cwd = json.str(o, "cwd"),
        .title = json.str(o, "title") orelse "",
        .popup = std.mem.eql(u8, layer, "popup"),
    } };
}

/// The session's `root` tag; null when it has none or cannot be read.
fn sessionRoot(ctx: *Ctx, session: []const u8) !?[]const u8 {
    const v = try ctx.request("session.get", .{ .session = session });
    if (errorCode(v) != null) return null;
    const tags = okValue(v).?.object.get("tags") orelse return null;
    if (tags != .array) return null;
    for (tags.array.items) |t| {
        if (t != .object) continue;
        if (std.mem.eql(u8, json.str(t, "key") orelse continue, "root"))
            return json.str(t, "value");
    }
    return null;
}

fn daemonFailure(a: std.mem.Allocator, v: Value) cli.Local.Failure {
    const e = json.get(v, "error").?;
    const code = json.str(e, "code") orelse "internal";
    const message = json.str(e, "message") orelse code;
    for (declared) |d| if (std.mem.eql(u8, d, code)) return .{
        .code = code,
        .message = message,
        .data = json.get(e, "data") orelse .{ .object = .empty },
    };
    var data: std.json.ObjectMap = .empty;
    data.put(a, "code", .{ .string = code }) catch {};
    const class = code[0 .. std.mem.indexOfScalar(u8, code, '.') orelse code.len];
    return .{
        .code = if (proto.errors.knownCode(class)) class else "internal",
        .message = message,
        .data = .{ .object = data },
    };
}

fn failure(code: []const u8, message: []const u8) Outcome {
    return .{ .failure = .{ .code = code, .message = message } };
}

fn strings(a: std.mem.Allocator, xs: []const []const u8) !Value {
    var arr: std.json.Array = .init(a);
    for (xs) |x| try arr.append(.{ .string = x });
    return .{ .array = arr };
}

fn toValue(a: std.mem.Allocator, x: anytype) !Value {
    const text = try proto.json.omitNull(a, x);
    return std.json.parseFromSliceLeaky(Value, a, text, .{ .allocate = .alloc_always });
}

/// Launches `item` on `/srv/my proj` against a daemon that answers one
/// `pane.open`; the request the daemon got.
fn openOnFolder(a: std.mem.Allocator, item: launchpad.Item) ![]const u8 {
    const t = std.testing;
    const c = std.c;
    var fds: [2]c.fd_t = undefined;
    try t.expectEqual(@as(c_int, 0), c.socketpair(c.AF.UNIX, c.SOCK.STREAM, 0, &fds));
    defer _ = c.close(fds[1]);
    const reply = "{\"id\":1,\"ok\":{\"pane\":\"p1\"}}\n";
    try t.expectEqual(@as(isize, reply.len), c.write(fds[1], reply, reply.len));
    var conn = proto.Connection.init(t.allocator, fds[0]);
    conn.protocol = .ndjson;
    var client: proto.Client = .{
        .connection = conn,
        .options = .{
            .tool = "venomx",
            .hello = .{ .identity = .{ .name = "test", .version = "0" } },
        },
    };
    defer client.deinit();
    const stopped: std.atomic.Value(bool) = .init(false);
    var ctx: Ctx = .{
        .a = a,
        .io = undefined,
        .environ = .empty,
        .call = .{ .client = &client, .stopped = &stopped },
    };
    var history: history_mod.History = .{};
    const outcome = try launch(
        &ctx,
        &.{},
        &.{item},
        &history,
        0,
        .{ .id = item.id, .folder = "/srv/my proj" },
    );
    try t.expect(outcome == .result);
    const buf = try a.alloc(u8, 4096);
    const n = c.read(fds[1], buf.ptr, buf.len);
    try t.expect(n > 0);
    return buf[0..@intCast(n)];
}

test "an app opens on a folder: its field code takes the folder, else only the cwd" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entry: launchpad.Entry = .{ .name = "Ed", .cwd = "/elsewhere" };

    const with_code = try openOnFolder(a, .{
        .id = "Ed",
        .kind = .desktop,
        .argv = &.{"/bin/sh"},
        .exec = "/bin/sh -e %f",
        .entry = &entry,
    });
    try std.testing.expect(std.mem.indexOf(u8, with_code, "\"argv\":[\"/bin/sh\",\"-e\",\"/srv/my proj\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, with_code, "\"cwd\":\"/srv/my proj\"") != null);

    const url = try openOnFolder(a, .{
        .id = "Ed",
        .kind = .desktop,
        .argv = &.{"/bin/sh"},
        .exec = "/bin/sh %U",
        .entry = &entry,
    });
    try std.testing.expect(std.mem.indexOf(u8, url, "\"file:///srv/my%20proj\"") != null);

    const without = try openOnFolder(a, .{
        .id = "Ed",
        .kind = .desktop,
        .argv = &.{ "/bin/sh", "-e" },
        .exec = "/bin/sh -e",
        .entry = &entry,
    });
    try std.testing.expect(std.mem.indexOf(u8, without, "\"argv\":[\"/bin/sh\",\"-e\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, without, "\"cwd\":\"/srv/my proj\"") != null);
}
