//! Per-request working directory and environment: validation, the
//! credential table, the child environment and the
//! executable candidate list. Everything here runs in the server before
//! fork; the child only walks the prepared arrays.

const std = @import("std");
const Value = std.json.Value;
const eq = std.mem.eql;
const spawn_check = @import("../core/root.zig").spawn_check;
const max_cwd = spawn_check.max_cwd;
const nameSyntax = spawn_check.nameSyntax;

pub const max_value = 65536;
/// The longest `argv0`, in bytes.
pub const max_argv0 = 255;

/// The display label of the `argv[0]` the server executes.
/// The bytes after the last `/`, none when that is empty, cut to at most
/// `max_argv0` bytes on a UTF-8 code-point boundary. Borrows `argv0`.
pub fn argv0Label(argv0: []const u8) ?[]const u8 {
    const start = if (std.mem.lastIndexOfScalar(u8, argv0, '/')) |i| i + 1 else 0;
    const base = argv0[start..];
    if (base.len == 0) return null;
    if (base.len <= max_argv0) return base;
    var end: usize = max_argv0;
    while (end > 0 and base[end] & 0xC0 == 0x80) end -= 1;
    return if (end == 0) null else base[0..end];
}

/// The longest default `app` tag, in bytes: a tag value's limit.
pub const max_app = 128;

/// The `app` tag a pane gets when its creator gives none: `argv0Label`
/// without a login shell's leading `-`, cut to `max_app` bytes on a UTF-8
/// code-point boundary. Null when nothing is left. Borrows `argv0`.
pub fn appLabel(argv0: []const u8) ?[]const u8 {
    var base = argv0Label(argv0) orelse return null;
    if (base[0] == '-') base = base[1..];
    if (base.len <= max_app) return if (base.len == 0) null else base;
    var end: usize = max_app;
    while (end > 0 and base[end] & 0xC0 == 0x80) end -= 1;
    return if (end == 0) null else base[0..end];
}

pub const max_entries = 256;
pub const max_total = 262144;

/// One environment variable: a session's, or a saved spawn's.
pub const Var = struct { name: []const u8, value: []const u8 };

/// The most variables a session holds: the bound of an environment list in
/// a checkpoint.
pub const max_session = 64;

/// The `data` of an `invalid_params.env` / `invalid_params.cwd` failure.
/// `param` is a dotted path (`env.3.name`); never a name or value.
pub const Failure = struct { param: []const u8, reason: []const u8 };

fn reserved(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "VENOMX_");
}

/// The token-shaped pattern and credential table. They live in
/// venom-term's `chrome.exec_env` so the screens' `exec`
/// environment and this one share one implementation.
const exec_env = @import("term_chrome").exec_env;
pub const Token = exec_env.Token;
pub const findToken = exec_env.findToken;
pub const containsToken = exec_env.containsToken;
pub const credential = exec_env.credential;

/// The `env` and `env_unset` request entries, already schema-validated.
pub const Request = struct {
    env: []const Value = &.{},
    unset: []const Value = &.{},

    pub fn from(params: Value) Request {
        return .{
            .env = if (params.object.get("env")) |v| v.array.items else &.{},
            .unset = if (params.object.get("env_unset")) |v| v.array.items else &.{},
        };
    }

    pub fn name(self: Request, i: usize) []const u8 {
        return self.env[i].object.get("name").?.string;
    }

    pub fn value(self: Request, i: usize) []const u8 {
        return self.env[i].object.get("value").?.string;
    }

    /// Whether the request names `key` in `env` or `env_unset`.
    pub fn names(self: Request, key: []const u8) bool {
        for (0..self.env.len) |i| if (eq(u8, self.name(i), key)) return true;
        for (self.unset) |u| if (eq(u8, u.string, key)) return true;
        return false;
    }
};

/// Validation rules in table order; the first failure wins. `a` holds `param`.
pub fn check(a: std.mem.Allocator, r: Request) !?Failure {
    if (r.env.len > max_entries) return .{ .param = "env", .reason = "count" };
    if (r.unset.len > max_entries) return .{ .param = "env_unset", .reason = "count" };
    // syntax, size and NUL of each entry (NUL first: a NUL name is not a syntax question).
    for (0..r.env.len) |i| {
        const n = r.name(i);
        const v = r.value(i);
        if (std.mem.indexOfScalar(u8, n, 0) != null) return try failAt(a, "env.{d}.name", i, "nul");
        if (!nameSyntax(n)) return try failAt(a, "env.{d}.name", i, "syntax");
        if (std.mem.indexOfScalar(u8, v, 0) != null)
            return try failAt(a, "env.{d}.value", i, "nul");
        if (v.len > max_value) return try failAt(a, "env.{d}.value", i, "size");
    }

    for (r.unset, 0..) |u, i| {
        if (std.mem.indexOfScalar(u8, u.string, 0) != null)
            return try failAt(a, "env_unset.{d}", i, "nul");
        if (!nameSyntax(u.string)) return try failAt(a, "env_unset.{d}", i, "syntax");
    }

    var total: usize = 0;
    for (0..r.env.len) |i| total += r.name(i).len + r.value(i).len + 2;
    if (total > max_total) return .{ .param = "env", .reason = "size" };
    // A name at most once across both arrays; the later occurrence is named.
    for (0..r.env.len) |i| for (0..i) |j| if (eq(u8, r.name(i), r.name(j))) return try failAt(
        a,
        "env.{d}.name",
        i,
        "duplicate",
    );

    for (r.unset, 0..) |u, i| {
        for (0..r.env.len) |j| if (eq(u8, u.string, r.name(j))) return try failAt(
            a,
            "env_unset.{d}",
            i,
            "duplicate",
        );
        for (r.unset[0..i]) |prev| if (eq(u8, u.string, prev.string)) return try failAt(
            a,
            "env_unset.{d}",
            i,
            "duplicate",
        );
    }

    for (0..r.env.len) |i| if (reserved(r.name(i))) return try failAt(
        a,
        "env.{d}.name",
        i,
        "reserved",
    );

    for (r.unset, 0..) |u, i| if (reserved(u.string)) return try failAt(
        a,
        "env_unset.{d}",
        i,
        "reserved",
    );

    for (0..r.env.len) |i| if (credential(r.name(i), r.value(i))) |reason| return try failAt(
        a,
        "env.{d}.value",
        i,
        reason,
    );

    return null;
}

/// Names a session may not set, though a spawn request may: the dynamic
/// loader's, `PATH`, the shells' startup hooks and exported functions, the
/// Node, Python, Perl and Ruby code loaders, the password prompt programs,
/// and git's command, repository and configuration overrides. A session's
/// variables reach every later pane, survive restarts and are chosen by
/// someone other than the pane's creator, so these would quietly change
/// what runs there. `HOME`, `SHELL` and `IFS` stay allowed.
const session_denied = [_][]const u8{
    "PATH",
    "BASH_ENV",
    "ENV",
    "PROMPT_COMMAND",
    "SHELLOPTS",
    "BASHOPTS",
    "ZDOTDIR",
    "NODE_OPTIONS",
    "PYTHONPATH",
    "PYTHONSTARTUP",
    "PYTHONHOME",
    "PERL5OPT",
    "PERL5LIB",
    "RUBYOPT",
    "RUBYLIB",
    "GIT_SSH",
    "GIT_SSH_COMMAND",
    "GIT_EXEC_PATH",
    "GIT_DIR",
    "GIT_ASKPASS",
    "SSH_ASKPASS",
    "SUDO_ASKPASS",
};
const session_denied_prefixes = [_][]const u8{ "LD_", "DYLD_", "GIT_CONFIG", "BASH_FUNC_" };

/// Why a session may not set `name`, past the request rules, or null:
/// `credential` for a name ending in `_TOKEN` or `_PRINCIPAL`, `reserved`
/// for a name that loads or runs code (`session_denied`).
pub fn sessionNameReason(name: []const u8) ?[]const u8 {
    if (std.mem.endsWith(u8, name, "_TOKEN") or std.mem.endsWith(u8, name, "_PRINCIPAL"))
        return "credential";
    for (session_denied) |x| if (eq(u8, name, x)) return "reserved";
    for (session_denied_prefixes) |x| if (std.mem.startsWith(u8, name, x)) return "reserved";
    return null;
}

/// The bytes a list of variables takes in an environment block, counted as
/// the request rules count `env`.
pub fn size(vars: []const Var) usize {
    var total: usize = 0;
    for (vars) |v| total += v.name.len + v.value.len + 2;
    return total;
}

/// `session.env`'s rules: the request rules, then the session's own. A
/// session keeps its variables and writes them to checkpoints, so no
/// `*_TOKEN` or `*_PRINCIPAL` name and no token-shaped value; it reaches
/// every later pane, so no name that loads or runs code
/// (`sessionNameReason`). Last, once `r` is applied to `current`, at most
/// `max_session` variables of at most `max_total` bytes.
pub fn checkSession(a: std.mem.Allocator, r: Request, current: []const Var) !?Failure {
    if (try check(a, r)) |f| return f;
    for (0..r.env.len) |i| {
        if (sessionNameReason(r.name(i))) |reason| return try failAt(a, "env.{d}.name", i, reason);
        if (containsToken(r.value(i))) return try failAt(a, "env.{d}.value", i, "credential");
    }
    const next = try applied(a, current, r);
    if (next.len > max_session) return .{ .param = "env", .reason = "count" };
    if (size(next) > max_total) return .{ .param = "env", .reason = "size" };
    return null;
}

/// `current` with `r` applied: `env_unset` names removed, then each `env`
/// entry replacing the variable of its name in place or added at the end.
/// The strings are borrowed from both; the slice is allocated from `a`.
pub fn applied(a: std.mem.Allocator, current: []const Var, r: Request) ![]Var {
    var out: std.ArrayList(Var) = .empty;
    for (current) |v| {
        for (r.unset) |u| {
            if (eq(u8, u.string, v.name)) break;
        } else try out.append(a, v);
    }
    next: for (0..r.env.len) |i| {
        const v: Var = .{ .name = r.name(i), .value = r.value(i) };
        for (out.items) |*x| if (eq(u8, x.name, v.name)) {
            x.* = v;
            continue :next;
        };
        try out.append(a, v);
    }
    return out.items;
}

fn failAt(a: std.mem.Allocator, comptime fmt: []const u8, i: usize, reason: []const u8) !Failure {
    return .{ .param = try std.fmt.allocPrint(a, fmt, .{i}), .reason = reason };
}

/// Counts of base variables removed by each strip rule.
pub const Stripped = struct {
    token: u64 = 0,
    principal: u64 = 0,
    venomx: u64 = 0,
    token_shaped: u64 = 0,
};

/// A variable that names the terminal the server was started from.
const Outer = enum {
    /// A terminal whose images panes show, while `images.show` is on.
    /// Programs that look only at these names send images because of them.
    shown,
    /// A terminal with image formats panes do not show.
    never,

    const programs = [_]struct { []const u8, Outer }{
        .{ "ghostty", .shown },
        .{ "kitty", .shown },
        .{ "WezTerm", .never },
        .{ "iTerm.app", .never },
        .{ "WarpTerminal", .never },
    };
    const names = std.StaticStringMap(Outer).initComptime(.{
        .{ "GHOSTTY_RESOURCES_DIR", .shown },
        .{ "GHOSTTY_BIN_DIR", .shown },
        .{ "GHOSTTY_SHELL_FEATURES", .shown },
        .{ "KITTY_WINDOW_ID", .shown },
        .{ "KITTY_PID", .shown },
        .{ "KITTY_LISTEN_ON", .shown },
    });
    const prefixes = [_][]const u8{ "WEZTERM_", "ITERM_", "WARP_" };

    /// What `program`, a TERM_PROGRAM value, names; null for any other.
    fn ofProgram(program: []const u8) ?Outer {
        for (programs) |p| if (std.ascii.eqlIgnoreCase(program, p[0])) return p[1];
        return null;
    }

    /// `program` is the environment's TERM_PROGRAM: its version goes with it.
    fn of(key: []const u8, program: []const u8) ?Outer {
        if (eq(u8, key, "TERM_PROGRAM") or eq(u8, key, "TERM_PROGRAM_VERSION"))
            return ofProgram(program);
        for (prefixes) |p| if (std.mem.startsWith(u8, key, p)) return .never;
        return names.get(key);
    }
};

extern "c" fn confstr(name: c_int, buf: ?[*]u8, len: usize) usize;
const cs_path: c_int = 0; // _CS_PATH on Linux (glibc and musl)

/// The server's own environment as captured at `serve` start, after the
/// strip rules. Entries point into the server's environment block.
pub const Base = struct {
    entries: []const [*:0]const u8 = &.{},
    stripped: Stripped = .{},
    /// `confstr(_CS_PATH)`, for a final environment without PATH.
    default_path: []const u8 = "/bin:/usr/bin",
    path_buf: ?[]u8 = null,
    /// Server-supplied terminal type; a request may override it.
    pub const term = "TERM=xterm-256color";
    /// Every pane may use 24-bit colour: attach downsamples it for a host
    /// that cannot show it. A request may override it.
    pub const colorterm = "COLORTERM=truecolor";

    pub fn init(a: std.mem.Allocator, environ: std.process.Environ) !Base {
        var list: std.ArrayList([*:0]const u8) = .empty;
        errdefer list.deinit(a);
        var stripped: Stripped = .{};
        const program: []const u8 = for (environ.block.slice) |entry| {
            const s = std.mem.span(entry.?);
            if (std.mem.cutPrefix(u8, s, "TERM_PROGRAM=")) |v| break v;
        } else "";
        for (environ.block.slice) |entry| {
            const bytes = std.mem.span(entry.?);
            const equal = std.mem.indexOfScalar(u8, bytes, '=') orelse continue;
            const key = bytes[0..equal];
            if (std.mem.endsWith(u8, key, "_TOKEN")) {
                stripped.token += 1;
            } else if (std.mem.endsWith(u8, key, "_PRINCIPAL")) {
                stripped.principal += 1;
            } else if (std.mem.startsWith(u8, key, "VENOMX_")) {
                stripped.venomx += 1;
            } else if (containsToken(bytes[equal + 1 ..])) {
                stripped.token_shaped += 1;
            } else if (Outer.of(key, program) == .never) {
                continue;
            } else if (!eq(u8, key, "TERM") and !eq(u8, key, "COLORTERM"))
                try list.append(a, entry.?);
        }

        try list.append(a, term);
        try list.append(a, colorterm);
        var out: Base = .{ .stripped = stripped };
        const n = confstr(cs_path, null, 0);
        if (n > 1) {
            const buf = try a.alloc(u8, n);
            errdefer a.free(buf);
            _ = confstr(cs_path, buf.ptr, n);
            out.path_buf = buf;
            out.default_path = buf[0 .. n - 1];
        }

        errdefer if (out.path_buf) |b| a.free(b);
        out.entries = try list.toOwnedSlice(a);
        return out;
    }

    pub fn deinit(self: *Base, a: std.mem.Allocator) void {
        a.free(self.entries);
        if (self.path_buf) |b| a.free(b);
        self.* = .{};
    }

    pub fn get(self: Base, key: []const u8) ?[]const u8 {
        for (self.entries) |e| {
            const s = std.mem.span(e);
            if (s.len > key.len and s[key.len] == '=' and eq(u8, s[0..key.len], key))
                return s[key.len + 1 ..];
        }
        return null;
    }

    /// Doctor `spawn.path`: no PATH, or empty / relative entries.
    pub fn pathWarning(self: Base) ?[]const u8 {
        const p = self.get(
            "PATH",
        ) orelse return "the server environment has no PATH; children use confstr(_CS_PATH)";
        var it = std.mem.splitScalar(u8, p, ':');
        while (it.next()) |entry| if (entry.len == 0 or
            entry[0] != '/') return "the server PATH has empty or relative entries, which spawn " ++
            "skips";
        return null;
    }
};

/// Strings built for one spawn. They may hold explicit values, the child
/// token or the resolved cwd, so each is zeroed before it is freed.
pub const Scratch = struct {
    a: std.mem.Allocator,
    owned: std.ArrayList([]u8) = .empty,
    arrays: std.ArrayList([:null]?[*:0]const u8) = .empty,

    pub fn deinit(self: *Scratch) void {
        for (self.owned.items) |s| {
            std.crypto.secureZero(u8, s);
            self.a.free(s);
        }
        self.owned.deinit(self.a);
        for (self.arrays.items) |arr| self.a.free(arr);
        self.arrays.deinit(self.a);
    }

    pub fn keep(self: *Scratch, s: []u8) ![]u8 {
        errdefer {
            std.crypto.secureZero(u8, s);
            self.a.free(s);
        }
        try self.owned.append(self.a, s);
        return s;
    }

    pub fn printZ(self: *Scratch, comptime fmt: []const u8, args: anytype) ![:0]u8 {
        const s = try std.fmt.allocPrintSentinel(self.a, fmt, args, 0);
        _ = try self.keep(s[0 .. s.len + 1]);
        return s;
    }

    pub fn pointers(self: *Scratch, items: []const [*:0]const u8) ![*:null]const ?[*:0]const u8 {
        const out = try self.a.allocSentinel(?[*:0]const u8, items.len, null);
        self.arrays.append(self.a, out) catch |err| {
            self.a.free(out);
            return err;
        };
        for (items, out) |item, *o| o.* = item;
        return out.ptr;
    }
};

fn keyOf(entry: [*:0]const u8) []const u8 {
    const s = std.mem.span(entry);
    return s[0 .. std.mem.indexOfScalar(u8, s, '=') orelse s.len];
}

fn remove(list: *std.ArrayList([*:0]const u8), key: []const u8) void {
    var i: usize = 0;
    while (i < list.items.len) {
        if (eq(u8, keyOf(list.items[i]), key)) _ = list.orderedRemove(i) else i += 1;
    }
}

/// Server-controlled values for a new pane (the last build step).
pub const Identity = struct {
    token: []const u8,
    principal: []const u8,
    pane: []const u8,
    socket: []const u8,
    run: []const u8 = "",
};

pub const Built = struct {
    envp: [*:null]const ?[*:0]const u8,
    /// The final environment's PATH, or the confstr default.
    path: []const u8,
    /// The final environment's TERM, empty when unset: what a pane answers
    /// to an XTGETTCAP `TN` query.
    term: []const u8 = "",
};

/// The child environment build steps and the PWD rule: the base (without the
/// names of terminals that show images, unless `images` says panes do), the
/// session's variables, then the request's `env_unset` and `env`, so the
/// request wins. All storage lives in `scratch`.
pub fn build(
    scratch: *Scratch,
    base: Base,
    images: bool,
    session: []const Var,
    r: Request,
    id: Identity,
    cwd: ?[]const u8,
) !Built {
    const a = scratch.a;
    var list: std.ArrayList([*:0]const u8) = .empty;
    defer list.deinit(a);
    const program = base.get("TERM_PROGRAM") orelse "";
    for (base.entries) |e| {
        if (images or Outer.of(keyOf(e), program) == null) try list.append(a, e);
    }
    for (session) |v| {
        remove(&list, v.name);
        try list.append(a, try scratch.printZ("{s}={s}", .{ v.name, v.value }));
    }
    for (r.unset) |u| remove(&list, u.string);
    for (0..r.env.len) |i| {
        remove(&list, r.name(i));
        try list.append(a, try scratch.printZ("{s}={s}", .{ r.name(i), r.value(i) }));
    }

    if (cwd) |dir| if (!r.names("PWD")) {
        remove(&list, "PWD");
        try list.append(a, try scratch.printZ("PWD={s}", .{dir}));
    };

    for ([_][2][]const u8{
        .{ "VENOMX_TOKEN", id.token },
        .{ "VENOMX_PRINCIPAL", id.principal },
        .{ "VENOMX_PANE", id.pane },
        .{ "VENOMX_SOCKET", id.socket },
    }) |kv| {
        remove(&list, kv[0]);
        try list.append(a, try scratch.printZ("{s}={s}", .{ kv[0], kv[1] }));
    }

    // Informational, never trusted (like VENOMX_PANE).
    if (id.run.len > 0) {
        remove(&list, "VENOMX_RUN");
        try list.append(a, try scratch.printZ("VENOMX_RUN={s}", .{id.run}));
    }

    var path: []const u8 = base.default_path;
    for (list.items) |e| if (eq(u8, keyOf(e), "PATH")) {
        path = std.mem.span(e)[5..];
    };

    var term: []const u8 = "";
    for (list.items) |e| if (eq(u8, keyOf(e), "TERM")) {
        term = std.mem.span(e)[5..];
    };

    return .{ .envp = try scratch.pointers(list.items), .path = path, .term = term };
}

/// The executable candidate list, for `program` or else `argv[0]`: the name itself when it contains
/// `/`, otherwise each absolute PATH entry joined with it; empty and relative entries skipped.
pub fn candidates(
    scratch: *Scratch,
    argv0: []const u8,
    path: []const u8,
) ![*:null]const ?[*:0]const u8 {
    const a = scratch.a;
    var list: std.ArrayList([*:0]const u8) = .empty;
    defer list.deinit(a);
    if (std.mem.indexOfScalar(u8, argv0, '/') != null) {
        try list.append(a, try scratch.printZ("{s}", .{argv0}));
    } else {
        var it = std.mem.splitScalar(u8, path, ':');
        while (it.next()) |entry| {
            if (entry.len == 0 or entry[0] != '/') continue;
            const sep: []const u8 = if (entry[entry.len - 1] == '/') "" else "/";
            if (entry.len + sep.len + argv0.len > max_cwd) continue;
            try list.append(a, try scratch.printZ("{s}{s}{s}", .{ entry, sep, argv0 }));
        }
    }
    return scratch.pointers(list.items);
}

/// `unavailable.spawn` reason for an exec-phase errno.
pub fn execReason(errno: std.posix.E) []const u8 {
    return switch (errno) {
        .NOENT, .NOTDIR, .LOOP, .NAMETOOLONG => "not_found",
        .ACCES => "permission",
        .NOEXEC => "exec_format",
        .@"2BIG" => "too_large",
        .AGAIN, .NOMEM, .MFILE, .NFILE => "resource",
        else => "other",
    };
}

/// `unavailable.cwd` reason for a cwd-phase (chdir) errno.
pub fn chdirReason(errno: std.posix.E) []const u8 {
    return switch (errno) {
        .NOENT, .NOTDIR => "changed",
        .ACCES => "permission",
        else => "other",
    };
}

const testing = std.testing;

fn rep(comptime n: usize, comptime ch: []const u8) *const [n]u8 {
    const frozen = comptime blk: {
        const out: [n]u8 = @splat(ch[0]);
        break :blk out;
    };
    return &frozen;
}

const fake = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQ"; // 43 secret chars

test "token-shaped substrings follow the credential pattern" {
    try testing.expect(containsToken("vnt1.venom.g7." ++ fake));
    try testing.expect(containsToken("x vnt1.venom-desk.owner." ++ fake ++ " y"));
    try testing.expect(containsToken("vnt1.venomx.unknown." ++ fake));
    try testing.expect(!containsToken("vnt1.venom.g0." ++ fake));
    try testing.expect(!containsToken("vnt1.Venom.g1." ++ fake));
    try testing.expect(!containsToken("vnt1.venom.g1." ++ fake[0..42]));
    try testing.expect(!containsToken("vnt1." ++ rep(33, "a") ++ ".g1." ++ fake));
    try testing.expect(containsToken("vnt1." ++ rep(32, "a") ++ ".g1." ++ fake));
    // A failed partial match does not hide a later real one.
    try testing.expect(containsToken("vnt1.vnt1.venom.g2." ++ fake));
}

test "credential table" {
    const venom = "vnt1.venom.g7." ++ fake;
    try testing.expect(credential("GITHUB_TOKEN", "canary") == null);
    try testing.expect(credential("VENOM_TOKEN", venom) == null);
    try testing.expect(credential("VENOM_DESK_TOKEN", "vnt1.venom-desk.g2." ++ fake) == null);
    try testing.expect(credential("VENOM_PRINCIPAL", "g7") == null);
    try testing.expectEqualStrings("owner_credential", credential("VENOM_TOKEN", "@owner").?);
    try testing.expect(credential("NOTE", "@owner") == null);
    try testing.expectEqualStrings(
        "owner_credential",
        credential("VENOM_TOKEN", "vnt1.venom.owner." ++ fake).?,
    );
    try testing.expectEqualStrings(
        "owner_credential",
        credential("NOTE", "prefix vnt1.venom-desk.owner." ++ fake).?,
    );
    try testing.expectEqualStrings("credential", credential("OTHER", "vnt1.venomx.g3." ++ fake).?);
    try testing.expectEqualStrings("credential", credential("VENOM_DESK_TOKEN", venom).?);
    try testing.expectEqualStrings("credential", credential("VENOM_TOKEN", venom ++ " trailing").?);
    try testing.expectEqualStrings("credential", credential("VENOM_TOKEN", venom ++ venom).?);
}

fn parse(a: std.mem.Allocator, json: []const u8) !Request {
    const v = try std.json.parseFromSliceLeaky(Value, a, json, .{});
    return Request.from(v);
}

fn failure(json: []const u8) !?Failure {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const f = try check(arena.allocator(), try parse(arena.allocator(), json)) orelse return null;
    // Copy out of the arena: the param path is a static or tiny string.
    return .{ .param = try std.fmt.bufPrint(&param_buf, "{s}", .{f.param}), .reason = f.reason };
}

var param_buf: [32]u8 = undefined;

fn expectFailure(json: []const u8, param: []const u8, reason: []const u8) !void {
    const f = (try failure(json)) orelse return error.TestExpectedFailure;
    try testing.expectEqualStrings(param, f.param);
    try testing.expectEqualStrings(reason, f.reason);
}

test "validation rules, paths and reasons" {
    try testing.expect(
        try failure("{\"env\":[{\"name\":\"A\",\"value\":\"1\"}],\"env_unset\":[\"B\"]}") == null,
    );

    try testing.expect(try failure("{\"env\":[],\"env_unset\":[]}") == null);
    try expectFailure("{\"env\":[{\"name\":\"1X\",\"value\":\"\"}]}", "env.0.name", "syntax");
    try expectFailure(
        "{\"env\":[{\"name\":\"A\",\"value\":\"\"},{\"name\":\"A-B\",\"value\":\"\"}]}",
        "env.1.name",
        "syntax",
    );

    try expectFailure(
        "{\"env\":[{\"name\":\"" ++ rep(256, "A") ++ "\",\"value\":\"\"}]}",
        "env.0.name",
        "syntax",
    );

    try expectFailure(
        "{\"env\":[{\"name\":\"A\",\"value\":\"" ++ rep(65537, "v") ++ "\"}]}",
        "env.0.value",
        "size",
    );

    try expectFailure("{\"env\":[{\"name\":\"A\\u0000\",\"value\":\"\"}]}", "env.0.name", "nul");
    try expectFailure("{\"env\":[{\"name\":\"A\",\"value\":\"x\\u0000\"}]}", "env.0.value", "nul");
    try expectFailure("{\"env_unset\":[\"A\\u0000\"]}", "env_unset.0", "nul");
    try expectFailure(
        "{\"env\":[{\"name\":\"A\",\"value\":\"\"},{\"name\":\"A\",\"value\":\"\"}]}",
        "env.1.name",
        "duplicate",
    );

    try expectFailure(
        "{\"env\":[{\"name\":\"A\",\"value\":\"\"}],\"env_unset\":[\"A\"]}",
        "env_unset.0",
        "duplicate",
    );

    try expectFailure("{\"env_unset\":[\"B\",\"B\"]}", "env_unset.1", "duplicate");
    try expectFailure(
        "{\"env\":[{\"name\":\"VENOMX_TOKEN\",\"value\":\"x\"}]}",
        "env.0.name",
        "reserved",
    );

    try expectFailure("{\"env_unset\":[\"VENOMX_SOCKET\"]}", "env_unset.0", "reserved");
    try expectFailure(
        "{\"env\":[{\"name\":\"VENOM_TOKEN\",\"value\":\"@owner\"}]}",
        "env.0.value",
        "owner_credential",
    );

    var big: std.ArrayList(u8) = .empty;
    defer big.deinit(testing.allocator);
    try big.appendSlice(testing.allocator, "{\"env\":[");
    for (0..257) |i| try big.print(
        testing.allocator,
        "{s}{{\"name\":\"V{d}\",\"value\":\"\"}}",
        .{ if (i == 0) "" else ",", i },
    );

    try big.appendSlice(testing.allocator, "]}");
    try expectFailure(big.items, "env", "count");
    // 4 values of 65530 bytes plus 4 of ~520: total just over 262144.
    big.clearRetainingCapacity();
    try big.appendSlice(testing.allocator, "{\"env\":[");
    for (0..5) |i| {
        try big.print(
            testing.allocator,
            "{s}{{\"name\":\"V{d}\",\"value\":\"",
            .{ if (i == 0) "" else ",", i },
        );
        try big.appendNTimes(testing.allocator, 'v', if (i < 4) 65530 else 145 - 2);
        try big.appendSlice(testing.allocator, "\"}");
    }

    try big.appendSlice(testing.allocator, "]}");
    try expectFailure(big.items, "env", "size");
}

test "environment build order, PWD and candidates" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const base: Base = .{
        .entries = &.{
            "BASE=1",
            "LANG=C",
            "PWD=/old",
            "PATH=/usr/bin::rel:/bin/",
            Base.term,
            Base.colorterm,
        },
    };

    var scratch: Scratch = .{ .a = testing.allocator };
    defer scratch.deinit();
    const r = try parse(
        arena.allocator(),
        "{\"env\":[{\"name\":\"BASE\",\"value\":\"2\"},{\"name\":\"NEW\",\"value\":\"x=y\"}]," ++
            "\"env_unset\":[\"LANG\",\"ABSENT\"]}",
    );

    const built = try build(
        &scratch,
        base,
        true,
        &.{ .{ .name = "LANE", .value = "a" }, .{ .name = "NEW", .value = "s" } },
        r,
        .{ .token = "tok", .principal = "g2", .pane = "p1", .socket = "/s" },
        "/real",
    );

    var got: std.ArrayList(u8) = .empty;
    defer got.deinit(testing.allocator);
    var i: usize = 0;
    while (built.envp[i]) |e| : (i += 1) try got.print(testing.allocator, "{s};", .{e});
    try testing.expectEqualStrings(
        "PATH=/usr/bin::rel:/bin/;TERM=xterm-256color;COLORTERM=truecolor;LANE=a;BASE=2;" ++
            "NEW=x=y;PWD=/real;VENOMX_TOKEN=tok;VENOMX_PRINCIPAL=g2;VENOMX_PANE=p1;" ++
            "VENOMX_SOCKET=/s;",
        got.items,
    );

    const cands = try candidates(&scratch, "tool", built.path);
    try testing.expectEqualStrings("/usr/bin/tool", std.mem.span(cands[0].?));
    try testing.expectEqualStrings("/bin/tool", std.mem.span(cands[1].?));
    try testing.expect(cands[2] == null);
    const direct = try candidates(&scratch, "./tool", built.path);
    try testing.expectEqualStrings("./tool", std.mem.span(direct[0].?));
    // The caller's PWD choice wins over the resolved cwd.
    const r2 = try parse(arena.allocator(), "{\"env_unset\":[\"PWD\",\"PATH\"]}");
    const b2 = try build(
        &scratch,
        base,
        true,
        &.{},
        r2,
        .{ .token = "t", .principal = "g", .pane = "p", .socket = "s" },
        "/real",
    );

    i = 0;
    while (b2.envp[i]) |e| : (i += 1) try testing.expect(
        !std.mem.startsWith(u8, std.mem.span(e), "PWD="),
    );

    try testing.expectEqualStrings(base.default_path, b2.path);
}

test "base strip rules count by rule" {
    const owner_shaped = "FOO=vnt1.venomx.owner." ++ fake;
    var block = [_:null]?[*:0]const u8{
        "BASE=1",
        "X_TOKEN=a",
        "VENOM_PRINCIPAL=g1",
        "VENOMX_DEBUG=1",
        owner_shaped,
        "VENOMX_TOKEN=@owner",
        "TERM=dumb",
        "COLORTERM=24bit",
        "PATH=/bin",
    };
    var base = try Base.init(testing.allocator, .{ .block = .{ .slice = &block } });
    defer base.deinit(testing.allocator);
    try testing.expectEqual(
        Stripped{ .token = 2, .principal = 1, .venomx = 1, .token_shaped = 1 },
        base.stripped,
    );
    try testing.expectEqual(@as(usize, 4), base.entries.len);
    try testing.expectEqualStrings("1", base.get("BASE").?);
    try testing.expectEqualStrings("xterm-256color", base.get("TERM").?);
    try testing.expectEqualStrings("truecolor", base.get("COLORTERM").?);
    try testing.expect(base.pathWarning() == null);
    try testing.expect(base.default_path.len > 0);
}

test "appLabel is the program's basename without a login dash, cut to a tag value" {
    try testing.expectEqualStrings("nvim", appLabel("/usr/bin/nvim").?);
    try testing.expectEqualStrings("zsh", appLabel("-zsh").?);
    try testing.expectEqualStrings("-x", appLabel("--x").?);
    try testing.expect(appLabel("-") == null);
    try testing.expect(appLabel("/") == null);
    // A code point straddling byte 128 is cut before it.
    var wide: [127 + 2 + 10]u8 = undefined;
    @memset(wide[0..127], 'a');
    @memcpy(wide[127..129], "\u{e9}");
    @memset(wide[129..], 'b');
    try testing.expectEqual(@as(usize, 127), appLabel(&wide).?.len);
    var plain: [200]u8 = undefined;
    @memset(&plain, 'x');
    try testing.expectEqual(@as(usize, 128), appLabel(&plain).?.len);
}

test "argv0Label cuts and rejects like a process label" {
    try testing.expectEqualStrings("nvim", argv0Label("/usr/bin/nvim").?);
    try testing.expectEqualStrings("run.sh", argv0Label("./run.sh").?);
    try testing.expectEqualStrings("-sh", argv0Label("-sh").?);
    try testing.expectEqualStrings("sh", argv0Label("/bin/sh").?);
    try testing.expect(argv0Label("/") == null);
    try testing.expect(argv0Label("a/") == null);
    // A multi-byte code point straddling byte 255 is cut before it.
    var wide: [5 + 254 + 2 + 40]u8 = undefined;
    @memcpy(wide[0..5], "/dir/");
    @memset(wide[5..259], 'a');
    @memcpy(wide[259..261], "\u{e9}");
    @memset(wide[261..], 'b');
    const cut = argv0Label(&wide).?;
    try testing.expectEqual(@as(usize, 254), cut.len);
    try testing.expect(std.unicode.utf8ValidateSlice(cut));
    var plain: [300]u8 = undefined;
    @memset(&plain, 'x');
    try testing.expectEqual(@as(usize, 255), argv0Label(&plain).?.len);
}

test "program and argv syntax, before any environment rule" {
    const harness = @import("../testing/root.zig").harness;
    const d = try harness.Daemon.create();
    defer d.destroy();
    try d.ok(&d.owner, "session.create", "{\"name\":\"work\"}");
    const cases = [_]struct { params: []const u8, param: []const u8 }{
        .{ .params = "\"argv\":[\"sh\"],\"program\":\"\"", .param = "program" },
        .{ .params = "\"argv\":[\"sh\"],\"program\":\"sh\\u0000x\"", .param = "program" },
        .{ .params = "\"argv\":[],\"program\":\"sh\"", .param = "argv" },
        .{ .params = "\"argv\":[\"\"]", .param = "argv" },
        .{ .params = "\"argv\":[\"sh\",\"a\\u0000b\"]", .param = "argv" },
    };
    for (cases) |case| {
        // A bad env entry too: program and argv are checked first.
        const params = try std.fmt.allocPrint(
            testing.allocator,
            "{{\"session\":\"s0\",\"env\":[{{\"name\":\"1X\",\"value\":\"\"}}],{s}}}",
            .{case.params},
        );
        defer testing.allocator.free(params);
        var r = try d.call(&d.owner, "workspace.create", params);
        defer r.deinit();
        const e = r.value.object.get("error").?.object;
        try testing.expectEqualStrings("invalid_params.argv", e.get("code").?.string);
        try testing.expectEqualStrings(case.param, e.get("data").?.object.get("param").?.string);
    }
}

test "panes know the outer terminal only while they show its images" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    const Case = struct {
        base: []const [*:0]const u8,
        images: bool = true,
        json: []const u8 = "{}",
        want: []const u8,
    };
    const ghostty = [_][*:0]const u8{
        "TERM_PROGRAM_VERSION=1.4.0",
        "TERM_PROGRAM=ghostty",
        "GHOSTTY_RESOURCES_DIR=/g",
        "WEZTERM_PANE=0",
        "ITERM_SESSION_ID=w0",
        "WARP_IS_LOCAL_SHELL_SESSION=1",
        "A=1",
    };
    const kitty = [_][*:0]const u8{ "KITTY_WINDOW_ID=1", "KITTY_PID=2", "KITTY_LISTEN_ON=unix:k" };
    const other = [_][*:0]const u8{ "TERM_PROGRAM=tmux", "TERM_PROGRAM_VERSION=3.5" };
    for ([_]Case{
        .{
            .base = &ghostty,
            .want = "TERM_PROGRAM_VERSION=1.4.0;TERM_PROGRAM=ghostty;GHOSTTY_RESOURCES_DIR=/g;A=1;",
        },
        .{ .base = &ghostty, .images = false, .want = "A=1;" },
        .{
            .base = &ghostty,
            .images = false,
            .json = "{\"env\":[{\"name\":\"TERM_PROGRAM\",\"value\":\"x\"}]}",
            .want = "A=1;TERM_PROGRAM=x;",
        },
        .{ .base = &kitty, .want = "KITTY_WINDOW_ID=1;KITTY_PID=2;KITTY_LISTEN_ON=unix:k;" },
        .{ .base = &kitty, .images = false, .want = "" },
        .{ .base = &.{ "TERM_PROGRAM=WezTerm", "TERM_PROGRAM_VERSION=1" }, .want = "" },
        .{ .base = &.{ "TERM_PROGRAM=iTerm.app", "TERM_PROGRAM_VERSION=1" }, .want = "" },
        .{ .base = &.{ "TERM_PROGRAM=warpterminal", "TERM_PROGRAM_VERSION=1" }, .want = "" },
        .{ .base = &other, .images = false, .want = "TERM_PROGRAM=tmux;TERM_PROGRAM_VERSION=3.5;" },
    }) |case| {
        const block = try x.allocSentinel(?[*:0]const u8, case.base.len, null);
        for (block, case.base) |*to, from| to.* = from;
        var base = try Base.init(testing.allocator, .{ .block = .{ .slice = block } });
        defer base.deinit(testing.allocator);
        var scratch: Scratch = .{ .a = testing.allocator };
        defer scratch.deinit();
        const id: Identity = .{ .token = "t", .principal = "g", .pane = "p", .socket = "s" };
        const r = try parse(x, case.json);
        const built = try build(&scratch, base, case.images, &.{}, r, id, null);
        var got: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (built.envp[i]) |e| : (i += 1) {
            const s = std.mem.span(e);
            const ours = eq(u8, s, Base.term) or eq(u8, s, Base.colorterm);
            if (!ours and !reserved(s)) try got.print(x, "{s};", .{s});
        }
        try testing.expectEqualStrings(case.want, got.items);
    }
}

test "session variables: credential rules, the count after applying, and apply order" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    const current = [_]Var{ .{ .name = "A", .value = "1" }, .{ .name = "B", .value = "2" } };
    const Case = struct { json: []const u8, param: ?[]const u8 = null, reason: ?[]const u8 = null };
    const cases = [_]Case{
        .{ .json = "{\"env\":[{\"name\":\"LANE\",\"value\":\"x\"}],\"env_unset\":[\"A\"]}" },
        .{
            .json = "{\"env\":[{\"name\":\"GH_TOKEN\",\"value\":\"x\"}]}",
            .param = "env.0.name",
            .reason = "credential",
        },
        .{
            .json = "{\"env\":[{\"name\":\"VENOM_PRINCIPAL\",\"value\":\"g7\"}]}",
            .param = "env.0.name",
            .reason = "credential",
        },
        .{
            .json = "{\"env\":[{\"name\":\"OK\",\"value\":\"1\"},{\"name\":\"N\",\"value\":\"" ++
                "a vnt1.venom.g7." ++ fake ++ "\"}]}",
            .param = "env.1.value",
            .reason = "credential",
        },
        .{
            .json = "{\"env\":[{\"name\":\"LD_PRELOAD\",\"value\":\"/x.so\"}]}",
            .param = "env.0.name",
            .reason = "reserved",
        },
        // Unsetting a refused name is fine.
        .{ .json = "{\"env_unset\":[\"PATH\",\"GIT_CONFIG_COUNT\"]}" },
        // The request rules come first.
        .{
            .json = "{\"env\":[{\"name\":\"VENOMX_PANE\",\"value\":\"x\"}]}",
            .param = "env.0.name",
            .reason = "reserved",
        },
    };
    for (cases) |c| {
        const f = try checkSession(x, try parse(x, c.json), &current);
        if (c.param) |want| {
            try testing.expectEqualStrings(want, f.?.param);
            try testing.expectEqualStrings(c.reason.?, f.?.reason);
        } else try testing.expect(f == null);
    }

    // At most max_session once applied: replacing does not count twice.
    var full: [max_session]Var = undefined;
    for (&full, 0..) |*v, i| {
        v.* = .{ .name = try std.fmt.allocPrint(x, "V{d}", .{i}), .value = "" };
    }
    const replace = try parse(x, "{\"env\":[{\"name\":\"V0\",\"value\":\"x\"}]}");
    try testing.expect(try checkSession(x, replace, &full) == null);
    const more = try parse(x, "{\"env\":[{\"name\":\"EXTRA\",\"value\":\"x\"}]}");
    try testing.expectEqualStrings("count", (try checkSession(x, more, &full)).?.reason);

    // At most max_total bytes once applied, over several calls.
    const big = [_]Var{
        .{ .name = "A", .value = rep(max_value - 3, "x") },
        .{ .name = "B", .value = rep(max_value - 3, "x") },
        .{ .name = "C", .value = rep(max_value - 3, "x") },
        .{ .name = "D", .value = rep(max_value - 3, "x") },
    };
    try testing.expectEqual(@as(usize, max_total), size(&big));
    // Replacing one with a shorter value fits.
    const shrink = try parse(x, "{\"env\":[{\"name\":\"A\",\"value\":\"y\"}]}");
    try testing.expect(try checkSession(x, shrink, &big) == null);
    const over = try parse(x, "{\"env\":[{\"name\":\"E\",\"value\":\"\"}]}");
    const f = (try checkSession(x, over, &big)).?;
    try testing.expectEqualStrings("env", f.param);
    try testing.expectEqualStrings("size", f.reason);

    // The refused names, exactly and by prefix; their neighbours pass.
    for ([_][]const u8{
        "PATH",             "BASH_ENV",              "ENV",                   "PROMPT_COMMAND",
        "SHELLOPTS",        "BASHOPTS",              "GIT_SSH",               "GIT_SSH_COMMAND",
        "GIT_EXEC_PATH",    "LD_LIBRARY_PATH",       "DYLD_INSERT_LIBRARIES", "GIT_CONFIG",
        "GIT_CONFIG_KEY_0", "GIT_CONFIG_PARAMETERS", "ZDOTDIR",               "NODE_OPTIONS",
        "PYTHONPATH",       "PYTHONSTARTUP",         "PYTHONHOME",            "PERL5OPT",
        "PERL5LIB",         "RUBYOPT",               "RUBYLIB",               "GIT_DIR",
        "GIT_ASKPASS",      "SSH_ASKPASS",           "SUDO_ASKPASS",          "BASH_FUNC_ls",
    }) |n| try testing.expectEqualStrings("reserved", sessionNameReason(n).?);
    for ([_][]const u8{
        "PATHS",            "MANPATH",  "ENVIRONMENT", "GIT_AUTHOR_NAME", "OLD_PWD", "NODE_ENV",
        "PYTHONUNBUFFERED", "GIT_DIRS", "HOME",        "SHELL",           "IFS",     "BASH_FUNC",
    }) |n|
        try testing.expect(sessionNameReason(n) == null);

    // Unset first, then set: replaced in place, new ones at the end.
    const next = try applied(x, &current, try parse(
        x,
        "{\"env\":[{\"name\":\"B\",\"value\":\"3\"},{\"name\":\"C\",\"value\":\"4\"}]," ++
            "\"env_unset\":[\"A\"]}",
    ));
    try testing.expectEqual(@as(usize, 2), next.len);
    try testing.expectEqualStrings("B", next[0].name);
    try testing.expectEqualStrings("3", next[0].value);
    try testing.expectEqualStrings("C", next[1].name);
}
