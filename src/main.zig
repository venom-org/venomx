const std = @import("std");
const stream_capability = @import("core/root.zig").version.stream_capability;
const cli = @import("cli");
const cfg = @import("cfg");
const proto = @import("proto");
const monotonicMs = @import("core/root.zig").clock.monotonicMs;
const json = proto.json;
const log = @import("log");
const supervisor = @import("supervisor");
const xdg = @import("xdg");
const stream = @import("stream/root.zig").stream;
const Streams = @import("stream/root.zig").server;
const Product = @import("server/root.zig").product.Product;
const seam = @import("server/root.zig").seam;
const manifest = @import("manifest.zig");
const lifecycle = @import("server/root.zig").lifecycle;
const recovery = @import("recovery/root.zig").recovery;

/// A panic puts back the terminal a program in a popup (the launchpad, the
/// notification centre, settings) holds before it reports.
pub const panic = @import("venom-term").Host.panic;

/// The renderer's debug logs would write over the screen's terminal; a
/// screen sends the rest to its log file (see screen/log.zig).
pub const std_options: std.Options = .{
    .log_scope_levels = &.{.{ .scope = .vaxis, .level = .warn }},
    .logFn = @import("screen/root.zig").log.logFn,
};

const tmux_shim = @import("cli/root.zig").tmux_shim;
const standalone_mod = @import("cli/root.zig").standalone;
const status_config = @import("status/root.zig").config;
const terminal_glyphs = @import("core/root.zig").glyphs;
const keys = @import("core/root.zig").keys;
const os = @import("core/root.zig").os;
const display_name = @import("core/root.zig").display_name;
const state_file = @import("core/root.zig").state_file;
const keys_registry = @import("server/root.zig").keys_registry;
const principal_events_mod = @import("server/root.zig").principal_events;
const floats = @import("server/root.zig").floats;
const theme_verbs = @import("server/root.zig").theme_verbs;
const cli_output = @import("cli/root.zig").output;
const config_mod = @import("config.zig");
const Config = config_mod.Config;
const policies = config_mod.policies;
const Store = cfg.Store(Config, &policies);
const validate = config_mod.validate;

/// Per config file: binds of one map in that file's own `keys` that clash
/// fail as `invalid_params.key_conflict`.
fn validateLayer(config: Config, source: cfg.Source) ?cfg.Validation {
    return keys_registry.layerConflict(config.keys, source);
}

/// Checkpoint retention as a pre-activation effect: a reload that
/// would leave forbidden text or excess/expired checkpoints on disk fails.
const Retention = struct {
    recovery: ?*recovery.Recovery = null,

    pub fn apply(self: *Retention, previous: Config, candidate: Config) ?cfg.ActivationFailure {
        _ = previous;
        const r = self.recovery orelse return null;
        if (r.enforce(candidate.recovery)) |failure| return failure;
        r.settings = candidate.recovery;
        return null;
    }
};

const App = cli.WithBootstrap(
    cfg.mergeWith(
        manifest.model,
        .{
            .errors = &(keys_registry.config_errors ++
                status_config.config_errors ++
                theme_verbs.theme_files.config_errors),
        },
    ),
    &.{},
    .{
        .local = manifest.local,
        .serve_params = manifest.serve_params,
        .startup = manifest.startup,
    },
);

/// The capabilities the server offers in its hello. `protocol --json`
/// lists the same ones without a server.
const hello_caps = [_][]const u8{ "cancel", stream_capability };
const Launcher = lifecycle.Launcher(Store, validate, validateLayer, createParamsValid);

fn createParamsValid(params: std.json.Value) bool {
    const name = json.get(params, "name") orelse return true;
    return name == .string and display_name.valid(name.string);
}

const notes =
    \\Humans start with a bare `venomx` in a terminal (the interactive new
    \\command with join): a running session gets that terminal as another
    \\screen; with none, it starts an on-demand server if none runs and creates
    \\a session with a login shell (pane on_exit=remove) shown on that terminal;
    \\exiting the shell leaves the session with an empty workspace (alt+Q stops
    \\the server). Agents must never run
    \\the interactive entry points (bare venomx or new): they need a terminal
    \\and refuse to run inside panes; use the headless verbs. workspace.create and pane.split take --on-exit
    \\keep|remove|keep_failed (default keep: exited panes stay capturable;
    \\keep_failed removes a pane only after exit code 0); session.create
    \\takes --on-empty keep|remove (default keep). run panes ignore on_exit.
    \\Start explicitly with `venomx serve` (default lifetime persistent: it never
    \\stops because of session, pane, child or client counts). Opt-in on-demand
    \\operation: with daemon.startup="on-demand" persisted in config, only an
    \\ordinary CLI `session create` with VENOMX_TOKEN=@owner from outside any pane
    \\may start a missing server (`serve --lifetime on-demand`) on the selected
    \\socket; MCP, wire requests and every other command (reads, ping, events,
    \\doctor, config, grants) never start one; agents must not try to elevate. An
    \\on-demand server waits 5000 ms for its first session, then stays up while
    \\any session exists (empty sessions, empty workspaces and exited panes count;
    \\detach and zero clients do not stop it) and exits right after its last
    \\session is removed. A lost create reply returns unavailable.startup_result:
    \\the outcome is unknown, so inspect state before retrying. daemon.* settings
    \\are restart-only and never change a running server's lifetime.
    \\Sessions, workspaces and panes live in
    \\memory until explicit removal or server shutdown. Disconnecting clients
    \\does not stop processes. Durable checkpoints are on by default
    \\(recovery.enabled): the server writes private versioned checkpoints of the
    \\topology and pane states (terminal text only with
    \\recovery.terminal_text=.plain, which stores sensitive screen content). A
    \\server starts empty by default; with recovery.auto=true, one that starts
    \\with no sessions restores the newest valid checkpoint on its own and emits
    \\recovery.restored. A human with admin (VENOMX_TOKEN=@owner) restores by
    \\hand with `recovery list`, `recovery inspect --checkpoint=<id>` and
    \\`recovery restore --checkpoint=<id>` on an empty daemon: restored panes
    \\are exited archives (pane list/capture show a recovery object;
    \\process_state interrupted means the exit was never observed) with fresh IDs, owners and principals; old
    \\tokens, event cursors and stream offsets confer nothing. Restore runs only
    \\restore=relaunch panes,
    \\signals no process, and cannot verify that old processes stopped
    \\(cleanup_unverified). After a lost restore reply, inspect state before
    \\retrying. Agents must not use @owner and should not attempt recovery
    \\verbs; to run something again, create a new pane with a fresh argv, or
    \\replace an archive in place with `pane relaunch --pane=<archive>
    \\--argv=<json> --ack-orphans=true` (needs spawn and write on the archive).
    \\Relaunch is a new execution, never a continuation: no argv, cwd, env,
    \\grants, screen or input come from the archive; the new pane has a new ID,
    \\principal and token; archive streams close with pane_removed. The ack
    \\only admits that old processes may survive and the new run may repeat
    \\their external work. Relaunch launches at most once: after a lost reply
    \\the archive ID fails not_found.pane, so inspect pane list instead of
    \\retrying; a vanished executable fails unavailable.spawn and leaves the
    \\archive as it was. Ordinary exited panes are not archives
    \\(conflict.not_archive). Creation executes
    \\the nonempty argv array directly, by default in the server's cwd and sanitized
    \\environment, and never implicitly starts a shell. Every mutation checks
    \\scoped grants. With grants.isolation off (the venomx default, like tmux)
    \\unknown callers and panes hold every right everywhere (config, audit,
    \\respond and files included); with it on unknown callers are read-only
    \\and panes write within self. The server reads it only at start. Check
    \\`whoami --json`, never assume either. Use named flags. Agents
    \\use headless verbs and events.
    \\Several servers run side by side: --server <name> (or VENOMX_SERVER) picks
    \\one on any command, and `venomx server list` shows them. A server started
    \\with --config <path> (or VENOMX_CONFIG) uses that file instead of the one
    \\below; `venomx server get` says which.
    \\Config is strict JSON at $XDG_CONFIG_HOME/venomx/config.json (otherwise
    \\$HOME/.config/venomx/config.json), above a read-only defaults file: the
    \\first venomx/defaults.json in $XDG_CONFIG_DIRS (default /etc/xdg), which
    \\a distribution ships. A user key replaces the same default (a user bind
    \\replaces the defaults bind of the same keys); config set always writes the user file and config get --json
    \\reports each value's source (builtin, defaults, user).
    \\Change it with config get/set/check/reload/schema.
    \\Events use source-qualified cursors; stage snapshots through their checkpoint.
    \\Plain pane/workspace/session remove never kills: it fails conflict.pane_running
    \\or conflict.not_empty. `pane kill` and `--recursive=true` removal are
    \\destructive and irreversible once the first signal is sent: they signal the
    \\pane process group (--signal, default SIGHUP), send SIGKILL after
    \\--grace-ms, answer only after every leader is reaped, and need write on the
    \\target and on every affected workspace and pane. Inspect with `workspace get` /
    \\`session get` first, and treat a lost response as an unknown outcome.
    \\`workspace create` and `pane split` take optional --cwd, --env and --env-unset.
    \\--cwd takes an absolute path only; from a shell use
    \\--cwd "$PWD". The CLI never resolves relative paths and `pane split` does
    \\not inherit the source pane's directory. The child's environment is the
    \\server's own, minus inherited *_TOKEN, *_PRINCIPAL, VENOMX_* and
    \\token-shaped values; then the session's variables (`session env`) are
    \\set; then --env-unset names are removed; then --env
    \\entries ([{"name":..,"value":..}]) are set; then venomx sets VENOMX_TOKEN,
    \\VENOMX_PRINCIPAL, VENOMX_PANE and VENOMX_SOCKET. VENOMX_* names are
    \\reserved. The executable is found on the child's final PATH (empty and
    \\relative entries skipped) with no shell fallback. --program names the file
    \\to execute when it differs from argv[0] (--program /bin/sh --argv '["-sh"]'
    \\starts a login shell); it is resolved the same way. venomx and owner tokens
    \\are rejected; another tool's token passes only as exactly <TOOL>_TOKEN.
    \\Values passed with --env are visible in your argv, shell history and MCP
    \\transcripts: pass only what the child needs. venomx never echoes them.
    \\`session env --session <s> --env '[..]' --env-unset '[..]'` sets variables
    \\every pane later started in that session gets (running panes keep theirs).
    \\It needs write and spawn on the session. Values are written to disk in
    \\checkpoints (0600), so keep secrets out: *_TOKEN and *_PRINCIPAL names and
    \\token-shaped values are refused, and so are names that load or run code
    \\(LD_*, DYLD_*, PATH, BASH_ENV, ENV, PROMPT_COMMAND, SHELLOPTS, BASHOPTS,
    \\ZDOTDIR, BASH_FUNC_*, NODE_OPTIONS, PYTHON{PATH,STARTUP,HOME},
    \\PERL5{OPT,LIB}, RUBY{OPT,LIB}, GIT_SSH, GIT_SSH_COMMAND, GIT_CONFIG*,
    \\GIT_EXEC_PATH, GIT_DIR, GIT_ASKPASS, SSH_ASKPASS, SUDO_ASKPASS).
    \\`session get` lists names only.
    \\Read output that scrolled off with `pane capture-rows` (prefer it to a
    \\pane stream client): `--tail N` for the N most recent rows. To read a range, page
    \\with --epoch, --start <next> and the first page's --end until done is true.
    \\conflict.epoch means the pane was resized, cleared, reset or switched
    \\buffers: re-read with --tail. not_found.rows reason evicted means output
    \\outran the reader; data.oldest says where to continue. Lines are physical
    \\rows padded to the pane width (trim trailing spaces for display); wrapped
    \\lines are split. Full-screen programs on the alternate screen have no
    \\history (buffer "alternate"). `pane capture` reads only what is visible.
    \\Trusted commands: prefer `run` over `pane send` for commands
    \\whose result matters. Start with `run --key <unique> --session <s>
    \\--argv '[..]'` and wait with `run wait --run <id>`; on a lost response
    \\retry either with the identical request (the same key and parameters
    \\return the same run, never a second execution). Use --argv (no shell);
    \\add --shell only when shell syntax is needed. A wait timeout or Ctrl-C
    \\does not stop the command: use `run cancel` or --deadline-ms. Trust the
    \\record's outcome, never screen text, OSC 133/7501 or command.* events.
    \\`run wait` exits with status: the exit code, 128+signal, 124 deadline,
    \\125 other termination. Read more output with `pane capture-rows` and
    \\remove finished panes with `pane remove`. Pass --source from an earlier
    \\result to detect a server restart (conflict.source) instead of rerunning.
    \\Keys: never read the human's keys; register binds with `keys register
    \\--name <namespace> --binds '[{"map":"main","keys":"g s","exec":[..]}]'`
    \\and name levels with --labels '[{"map":"main","keys":"g","label":"git"}]'
    \\(exec argv run by the screen with no shell and no venomx token; {pane}
    \\placeholders are whole elements). A key another registrant holds is
    \\refused. `keys list --json` shows every bind and its state.
    \\With grants.isolation on this needs write on keys:root, which a pane
    \\does not hold; the owner, from outside every pane, may register any name
    \\but venomx. With it off (the default) every caller may.
    \\Shared chrome: never draw a status bar or overlay inside a
    \\pane, and never try to move a human's focus (no verb can). Describe panes
    \\with tags: --tags on workspace create / pane split, or `pane tag --set
    \\'[{"key":"role","value":"agent"}]'`; the owner tag is your namespace and is
    \\read-only. Publish status with `status set --id <namespace>.<name> --text ..`
    \\(your own namespace while isolation is on; venomx.* is always reserved;
    \\with --ttl-ms it defaults to bind=daemon and stays until it expires,
    \\otherwise bind=connection removes it when your connection closes). Ask for a human with
    \\`pane attention --pane <p> --level warn|urgent --reason ..` and clear it
    \\with --clear=true; post notifications with `notify post --summary ..`. A BEL
    \\or an OSC 7501 state=blocked report from a pane's program sets info
    \\attention on a pane without any (config attention.from_bell, default true).
    \\Status rules turn events into a segment without a held
    \\connection: `status rule set --id <namespace>.<name> --on
    \\'["command.finished"]' --match '[{"key":"exit_code","op":"ne","value":"0"}]'
    \\--format '{event.command} {event.exit_code}' --ttl-ms 5000` (a rule needs
    \\--ttl-ms, --clear-on or both; it sees only events you can read; --scope
    \\event shows it in the event's session). `status set` takes --group tray
    \\(drawn in the tray), --icon and --click (a key bind's target run as the
    \\clicking screen: '{"do":"<action>","args":"{..}"}' or '{"exec":[..]}').
    \\A program owns one tray item of its own pane with
    \\`status set --pane $VENOMX_PANE --icon B --text ok` (8 cells, no --click). Exec sources come only from the config files and only
    \\the owner changes them; never add one.
    \\Floats and popups: `pane float --workspace <w> --argv '[..]'
    \\--preset <namespace>.<name>` keeps a pane above a workspace for every
    \\screen; it never takes focus. Refer to presets, not raw sizes, so the
    \\human can resize your views in config (floats.presets; sizes are "80"
    \\cells or "60%"); ship defaults with `floats register --name <ns>.<x>`.
    \\Unknown presets fall back to floats.default (doctor reports them). A
    \\popup covers one human's screen: only `pane popup --ticket <t>` with a
    \\ticket the human's key binding passed you ({ticket}, single use,
    \\10 s) opens one; never mint tickets yourself. Without a ticket, a
    \\program in a pane opens one popup anchored to its own pane, shown
    \\only where that pane is shown (not_found.viewer while no screen shows
    \\it; conflict.popup_open while one is open). `pane popup --scope global`
    \\opens one owned by no workspace or session: it
    \\runs while hidden and each screen shows or hides it with
    \\`popup toggle --pane <p> --ticket <t>` ({ticket}), --screen <s>, or
    \\--from-pane for the screens viewing that pane. `drawer set --session <s>
    \\--slot left|right --argv …` puts a pane in a session's drawer, beside
    \\every workspace's panes (over them under 100 columns); each screen opens
    \\it with `drawer toggle` or `drawer focus`. Describe placement with
    \\--near '[{"key":"group","value":"g"}]' on pane split / workspace create
    \\instead of choosing geometry; `pane place` and `pane raise` move panes
    \\between layers and up the float stack.
    \\Placement rules: a desktop sets where apps open with `rule set --id
    \\<namespace>.<name> --when '{"app":"htop"}' --layer float` (or --float
    \\<preset>, --workspace, --stashed, --tags, --on-exit); they come after the
    \\config's rules, so the user's win, and last as long as the server.
    \\`rule list --json` shows both kinds, `rule clear --id` removes yours.
    \\They need write on rules:root (inside server:root).
    \\Screen tickets: a binding's {ticket} (or keys.invoked's ticket,
    \\which only the bind's registrant receives)
    \\lets you move the human who pressed the key: `screen focus --ticket <t>
    \\--pane <p>` or `screen switch --ticket <t> --session <s>` (single use,
    \\10 s). From a shell in a pane, `--from-pane $VENOMX_PANE` instead of
    \\--ticket moves the screens viewing that pane; that needs write on those
    \\screens too, which an app's own grants do not give.
;

/// The `daemon.terminal_glyphs` result for what the server's environment can draw.
fn glyphsCheck(r: *cli.doctor.Report, sup: terminal_glyphs.Support) !void {
    const fix = try r.command("{s} doctor --json", r.tool);
    if (sup.heavy and sup.fang)
        return r.add(
            "daemon.terminal_glyphs",
            .ok,
            "the server's environment (TERM, locale) can draw heavy box lines and ◤; attach " ++
                "checks its own terminal",
            fix,
        );
    try r.addWhy(
        "daemon.terminal_glyphs",
        .warn,
        try r.print(
            "the server's environment (TERM, locale; not necessarily the attaching terminal's) " ++
                "cannot draw heavy box lines or ◤",
            .{},
        ),
        try r.print(
            "where attach finds the same, pane frames fall back to {s}, and ◤ to {s}; " ++
                "the Linux console, TERM=dumb and non-UTF-8 locales cannot draw them",
            .{ terminal_glyphs.Support.heavy_fallback, terminal_glyphs.Support.fang_fallback },
        ),
        try r.command("LANG=C.UTF-8 {s} attach", r.tool),
    );
}

/// Raises the soft open-file limit to the hard one, so the pane ceiling is not
/// the login default (often 1024); logs when it cannot.
fn raiseOpenFiles(logger: *log.Logger) os.OpenFiles {
    const got = os.raiseOpenFiles();
    if (got.failed) |err| logger.warn(
        "could not raise the open-file limit",
        .{ .soft = got.soft, .hard = got.hard, .why = @errorName(err) },
    );
    return got;
}

/// Doctor check: the open-file limit and the rough pane ceiling it sets.
fn openFilesCheck(r: *cli.doctor.Report, of: os.OpenFiles, fix: []const u8) !void {
    const message = try r.print(
        "soft limit {d} of hard {d} (started with {d}); each pane holds {d} descriptors",
        .{ of.soft, of.hard, of.before, os.fds_per_pane },
    );

    const err = of.failed orelse return r.add("daemon.open_files", .ok, message, fix);
    try r.addWhy(
        "daemon.open_files",
        .warn,
        message,
        try r.print(
            "could not raise the soft limit to the hard one ({s}); opening panes fails once the " ++
                "server runs out of descriptors. Start the server from a shell with a higher " ++
                "ulimit -n",
            .{@errorName(err)},
        ),
        fix,
    );
}

const Checks = struct {
    config: *Store,
    product: *Product,
    recovery: *recovery.Recovery,
    open_files: os.OpenFiles,

    pub fn run(self: *Checks, r: *cli.doctor.Report) anyerror!void {
        const fix = try r.command("{s} config check --json", r.tool);
        self.config.check() catch |err| {
            if (err == error.OutOfMemory) return err;
            try r.add("config.valid", .fail, "configuration is invalid", fix);
            return self.runtime(r);
        };
        try r.add("config.valid", .ok, "configuration is valid", fix);
        try self.runtime(r);
        try keys_registry.doctor(r, self.product);
        try @import("status/root.zig").rules.doctor(r, self.product);
        try @import("status/root.zig").exec.doctor(r, self.product);
        try @import("notify/root.zig").exec.doctor(r, self.product);
        try @import("notify/root.zig").on.doctor(r, self.product);
        try @import("server/root.zig").autostart.doctor(r, self.product);
        try @import("server/root.zig").autostart_sessions.doctor(r, self.product);
        try floats.doctor(r, self.product);
        try @import("server/root.zig").rule_verbs.doctor(r, self.product);
        try self.glyphs(r);
    }

    /// Heavy focus lines and the status line's `◤`, which a
    /// Linux console, a dumb terminal or a non-UTF-8 locale cannot draw.
    fn glyphs(self: *Checks, r: *cli.doctor.Report) !void {
        return glyphsCheck(r, terminal_glyphs.hostSupport(self.product.environ));
    }

    /// Latched lifetime, startup policy and budget, isolation (active vs
    /// persisted, pending restart warns), and lifecycle consistency.
    fn daemon(self: *Checks, r: *cli.doctor.Report, p: *Product) !void {
        const fix = try r.command("{s} doctor --json", r.tool);
        const config_fix = try r.command("{s} config check --json", r.tool);
        const st = &p.lifecycle;
        try r.add(
            "daemon.lifetime",
            .ok,
            if (st.lifetime == .on_demand)
                "on-demand (latched from serve --lifetime; exits after its last session)"
            else
                "persistent (latched from serve --lifetime; never stops on resource or client " ++
                    "counts)",
            fix,
        );

        // Who started it; recorded only, grants nothing.
        try r.add(
            "daemon.origin",
            .ok,
            try r.print("origin {s} (serve --origin)", .{@tagName(st.origin)}),
            fix,
        );

        const active = self.config.current().daemon;
        const persisted_startup = self.config.get(
            r.arena,
            "daemon.startup",
        ) catch |err| if (err == error.OutOfMemory)
            return err
        else
            "invalid";

        const persisted_budget = self.config.get(
            r.arena,
            "daemon.startup_timeout_ms",
        ) catch |err| if (err == error.OutOfMemory)
            return err
        else
            "invalid";

        const active_startup = try r.print("\"{s}\"", .{active.startup});
        const active_budget = try r.print("{d}", .{active.startup_timeout_ms});
        const policy_pending = !std.mem.eql(u8, persisted_startup, active_startup);
        try pendingCheck(
            r,
            "daemon.startup_policy",
            "daemon.startup",
            try r.print("active {s}; persisted {s}", .{ active_startup, persisted_startup }),
            active_startup,
            policy_pending,
            config_fix,
        );

        const budget_pending = !std.mem.eql(u8, persisted_budget, active_budget);
        try pendingCheck(
            r,
            "daemon.startup_deadline",
            "daemon.startup_timeout_ms",
            try r.print(
                "client startup budget {s} ms; persisted {s}",
                .{ active_budget, persisted_budget },
            ),
            active_budget,
            budget_pending,
            config_fix,
        );

        const persisted_interactive = self.config.get(
            r.arena,
            "daemon.interactive_start",
        ) catch |err| if (err == error.OutOfMemory)
            return err
        else
            "invalid";

        const active_interactive = if (active.interactive_start) "true" else "false";
        const interactive_pending = !std.mem.eql(u8, persisted_interactive, active_interactive);
        try pendingCheck(
            r,
            "daemon.interactive_start",
            "daemon.interactive_start",
            try r.print(
                "active {s}; persisted {s}",
                .{ active_interactive, persisted_interactive },
            ),
            active_interactive,
            interactive_pending,
            config_fix,
        );

        const persisted_isolation = self.config.get(
            r.arena,
            "grants.isolation",
        ) catch |err| if (err == error.OutOfMemory)
            return err
        else
            "invalid";

        const active_isolation = if (p.registry.policy.isolation) "true" else "false";
        try pendingCheck(
            r,
            "grants.isolation_pending",
            "grants.isolation",
            try r.print(
                "running with isolation {s}; persisted {s}",
                .{ if (p.registry.policy.isolation) "on" else "off", persisted_isolation },
            ),
            active_isolation,
            !std.mem.eql(u8, persisted_isolation, active_isolation),
            config_fix,
        );

        try openFilesCheck(r, self.open_files, fix);
        try lastSessionCheck(r, p, fix);
        const config_missing = if (std.Io.Dir.cwd().access(
            self.config.options.io,
            p.config_path,
            .{},
        )) |_| false else |err| err == error.FileNotFound;
        try r.add(
            "config.file",
            .ok,
            try r.print(
                "{s}{s}",
                .{
                    p.config_path,
                    if (config_missing) " does not exist: the settings are the defaults" else "",
                },
            ),
            config_fix,
        );
        if (try @import("screen/root.zig").log.path(r.arena, p.environ)) |log_path| {
            try r.add(
                "attach.log",
                .ok,
                try r.print(
                    "screens write their warnings to {s} (not to the terminal they draw on)",
                    .{log_path},
                ),
                try r.command("tail -n 50 -- {s}", log_path),
            );
        } else try r.add(
            "attach.log",
            .warn,
            "screens have no log file (no absolute XDG_STATE_HOME or HOME); their warnings go " ++
                "to stderr, under the screen",
            fix,
        );

        var sessions: usize = 0;
        for (p.sessions.items) |s| if (!s.removed) {
            sessions += 1;
        };

        const now = monotonicMs();
        try r.add(
            "daemon.lifecycle",
            if (st.consistent(sessions)) .ok else .fail,
            try r.print(
                "state {s}; {d} sessions; first-session grace remaining {d} ms",
                .{ @tagName(st.phase), sessions, st.graceRemainingMs(now) },
            ),
            fix,
        );
    }

    /// Doctor check: a last-session file naming another
    /// server epoch (or a session gone from this one) is stale; it is
    /// ignored by selector-less attach.
    fn lastSessionCheck(r: *cli.doctor.Report, p: *Product, fix: []const u8) !void {
        const standalone = @import("cli/root.zig").standalone;
        const last = try standalone.readLast(r.arena, p.environ, p.socket) orelse return r.add(
            "attach.last_session",
            .ok,
            "no last-session file",
            fix,
        );

        const current = std.mem.eql(u8, last.epoch, p.events.source) and
            p.session(last.session) != null;
        if (current)
            return r.add(
                "attach.last_session",
                .ok,
                "last-session file names a live session of this server",
                fix,
            );

        const path = try standalone.lastPath(r.arena, p.environ, p.socket) orelse return r.addWhy(
            "attach.last_session",
            .warn,
            "last-session file is stale (another server epoch or a removed session)",
            "selector-less attach ignores it and picks another session",
            fix,
        );

        try r.addWhy(
            "attach.last_session",
            .warn,
            "last-session file is stale (another server epoch or a removed session)",
            "selector-less attach ignores it and picks another session; the next attach " ++
                "rewrites it",
            try r.command("rm -- {s}", path),
        );
    }

    fn runtime(self: *Checks, r: *cli.doctor.Report) !void {
        const p = self.product;
        const st = p.events.status();
        const fix = try r.command("{s} doctor --json", r.tool);
        try r.add(
            "events.log",
            .ok,
            try r.print(
                "source {s}; retention seq {d}..{d}, {d}/{d} bytes",
                .{ st.source, st.low, st.high, st.bytes, st.limits.bytes },
            ),
            fix,
        );

        var sessions: usize = 0;
        var workspaces: usize = 0;
        var panes: usize = 0;
        var valid = true;
        for (p.sessions.items) |s| if (!s.removed) {
            sessions += 1;
        };

        for (p.workspaces.items) |w| if (!w.removed) {
            workspaces += 1;
            valid = valid and @import("core/root.zig").layout.valid(w.nodes);
        };

        for (p.panes.items) |pane| if (!pane.removed) {
            panes += 1;
        };

        try r.add(
            "resources.tree",
            if (valid) .ok else .fail,
            try r.print(
                "{d} sessions, {d} workspaces, {d} panes; authoritative preorder topology",
                .{ sessions, workspaces, panes },
            ),
            fix,
        );

        try r.add(
            "process.supervision",
            .ok,
            "PTY groups, bound principals, child start barrier and bounded HUP/KILL shutdown; " ++
                "escaped descendants are not sandboxed",
            fix,
        );

        // Doctor checks: termination state and counters.
        try r.add(
            "panes.terminating",
            .ok,
            try r.print("{d} panes terminating", .{p.terminatingCount()}),
            fix,
        );

        var stuck: std.ArrayList(u8) = .empty;
        var groups: std.ArrayList(u8) = .empty;
        for (p.panes.items) |pane| if (!pane.removed and pane.stuck) {
            if (stuck.items.len > 0) try stuck.appendSlice(r.arena, ", ");
            try stuck.appendSlice(r.arena, pane.id);
            if (p.liveRoot(pane)) |root| try groups.print(
                r.arena,
                "{s}{d}",
                .{ if (groups.items.len > 0) "," else "", root.pid },
            );
        };

        if (stuck.items.len == 0) {
            try r.add("panes.stuck", .ok, "no pane past its kill-wait deadline", fix);
        } else try r.addWhy(
            "panes.stuck",
            .warn,
            try r.print("past their kill-wait deadline: {s}", .{stuck.items}),
            "their processes survived SIGKILL, usually blocked in the kernel (state D, e.g. on " ++
                "a dead network mount); the panes stay until the processes go",
            if (groups.items.len > 0)
                try r.print("ps -o pid,stat,wchan:20,args -g {s}", .{groups.items})
            else
                fix,
        );

        try r.add(
            "panes.termination",
            .ok,
            try r.print(
                "{d} kills, {d} escalations, {d} timeout.terminate, {d} discarded input bytes, " ++
                    "{d} escaped descendants reaped",
                .{ p.kills, p.escalations, p.timeouts, p.discardedInput(), p.orphansReaped() },
            ),
            fix,
        );

        try r.add(
            "events.removed_records",
            .ok,
            try r.print(
                "{d} frozen authorization records of removed resources",
                .{p.removedRecords()},
            ),
            fix,
        );

        try self.daemon(r, p);
        try spawnChecks(p, r, fix);
        // capture_rows counters; never text, ranges or contents.
        const rs = p.rows_stats;
        const rows_message = try r.print(
            "{d} calls, {d} pages not done; errors: {d} denied.read, {d} not_found.pane, {d} " ++
                "invalid_params.rows, {d} not_found.rows evicted, {d} not_found.rows future, " ++
                "{d} conflict.epoch, {d} unsupported.result_size; max pane-thread hold {d} us " ++
                "(warn above 50000)",
            .{
                rs.calls,
                rs.partial,
                rs.denied,
                rs.missing,
                rs.params,
                rs.evicted,
                rs.future,
                rs.epoch,
                rs.size,
                rs.max_hold_us,
            },
        );

        if (rs.max_hold_us > 50_000) {
            const head = try r.command("{s} pane capture-rows --pane", r.tool);
            const slow = rs.slowPane();
            const rows_fix = if (slow.len > 0)
                try r.print(
                    "{s} {s} --tail 200 --max-rows 200 --json",
                    .{ head, try r.command("{s}", slow) },
                )
            else
                try r.command("{s} pane list --json", r.tool);
            try r.addWhy(
                "capture_rows",
                .warn,
                rows_message,
                "a large capture page holds the pane's thread, so its output and streams stall " ++
                    "meanwhile; ask for fewer rows per page",
                rows_fix,
            );
        } else try r.add("capture_rows", .ok, rows_message, fix);

        try self.recovery.doctor(r);
        try runChecks(p, r, fix);
        // Stream resync counters; counts the panes that still exist.
        var resyncs: u64 = 0;
        for (p.streams.panes.items) |pane| resyncs += pane.resync_count;
        try r.add(
            "pane_stream.state",
            .ok,
            try r.print(
                "{d} clients; ring budget {d}, client backlog {d}; resize policy {s}; {d} " ++
                    "stream resyncs",
                .{
                    p.streams.peers.items.len,
                    p.streams.config.ring_bytes,
                    p.streams.config.client_backlog_bytes,
                    @tagName(p.streams.config.size_policy),
                    resyncs,
                },
            ),
            fix,
        );
    }
};

/// A server setting latched at start whose persisted value differs.
fn pendingCheck(
    r: *cli.doctor.Report,
    id: []const u8,
    key: []const u8,
    message: []const u8,
    active: []const u8,
    pending: bool,
    fix: []const u8,
) !void {
    if (!pending) return r.add(id, .ok, message, fix);
    const why = try r.print(
        "the running server read {s} when it started; the persisted value applies after a " ++
            "restart, which ends its panes (recovery can bring the layout back). To keep the " ++
            "running value instead: {s}",
        .{
            key,
            try r.print(
                "{s} config set --key {s} --value {s}",
                .{ r.tool, key, try r.command("{s}", active) },
            ),
        },
    );
    try r.addWhy(
        id,
        .warn,
        try r.print("{s}; restart required to apply", .{message}),
        why,
        try r.print("kill -TERM {d}", .{std.c.getpid()}),
    );
}

fn counts(
    r: *cli.doctor.Report,
    comptime names: []const []const u8,
    values: []const u64,
) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (names, values, 0..) |name, n, i| try out.print(
        r.arena,
        "{s}{s} {d}",
        .{ if (i == 0) "" else ", ", name, n },
    );
    return out.items;
}

/// Doctor checks for pane cwd and environment. Never reports paths, names or values.
fn spawnChecks(p: *Product, r: *cli.doctor.Report, fix: []const u8) !void {
    const spawn_check = @import("core/root.zig").spawn_check;
    const base = try p.baseEnv();
    if (base.pathWarning()) |warning|
        try r.addWhy(
            "spawn.path",
            .warn,
            warning,
            "panes cannot find programs in the skipped entries; the server keeps the PATH it " ++
                "started with",
            try r.print("export PATH=\"$(getconf PATH)\" && kill -TERM {d}", .{std.c.getpid()}),
        )
    else
        try r.add("spawn.path", .ok, "the server PATH has only absolute entries", fix);

    const st = base.stripped;
    try r.add(
        "spawn.base_env",
        .ok,
        try r.print(
            "inherited variables stripped: {d} *_TOKEN, {d} *_PRINCIPAL, {d} VENOMX_*, {d} " ++
                "token-shaped values",
            .{ st.token, st.principal, st.venomx, st.token_shaped },
        ),
        fix,
    );

    var buf: [std.posix.PATH_MAX]u8 = undefined;
    const cwd_ok = std.c.getcwd(&buf, buf.len) != null;
    std.crypto.secureZero(u8, &buf);
    if (cwd_ok) {
        try r.add("spawn.cwd", .ok, "the server's working directory exists", fix);
    } else try r.addWhy(
        "spawn.cwd",
        .warn,
        "the server's working directory no longer exists",
        "panes started without --cwd fail with not_found.cwd; pass --cwd to each new pane, or " ++
            "restart the server (which ends its panes) so the next command starts it from a " ++
            "directory that exists",
        try r.print("cd ~ && kill -TERM {d}", .{std.c.getpid()}),
    );

    try r.add(
        "spawn.failures",
        .ok,
        try r.print(
            "invalid_params.env: {s}; not_found.cwd {d}; unavailable.cwd: {s}; " ++
                "unavailable.spawn: {s}",
            .{
                try counts(r, &spawn_check.env_reasons, &p.env_failures),
                p.cwd_not_found,
                try counts(r, &spawn_check.cwd_reasons, &p.cwd_failures),
                try counts(r, &spawn_check.spawn_reasons, &p.spawn_failures),
            },
        ),
        fix,
    );
}

/// Doctor checks for trusted runs. Never argv, shell text, keys, output,
/// env or cwd.
fn runChecks(p: *Product, r: *cli.doctor.Report, fix: []const u8) !void {
    const runs = &p.runs;
    const max = runs.settings.max_active;
    const n = runs.active();
    if (n * 10 >= @as(usize, max) * 9) {
        try r.addWhy(
            "run.active",
            .warn,
            try r.print("{d} runs not yet completed; max_active {d}", .{ n, max }),
            "at max_active, new runs fail with unavailable.run_limit until one completes",
            try r.print(
                "{s} config set --key run.max_active --value {d}",
                .{ r.tool, @min(@as(u32, max) * 2, 4096) },
            ),
        );
    } else try r.add(
        "run.active",
        .ok,
        try r.print("{d} runs not yet completed; max_active {d}", .{ n, max }),
        fix,
    );

    try r.add(
        "run.retained",
        .ok,
        try r.print(
            "{d} records, {d} output bytes; evictions: count {d}, ms {d}, bytes {d}",
            .{
                runs.records.items.len,
                runs.retainedBytes(),
                runs.evictions[0],
                runs.evictions[1],
                runs.evictions[2],
            },
        ),
        fix,
    );

    var stuck: usize = 0;
    for (p.panes.items) |pane| if (pane.run) |x| if (x.state == .terminating and pane.stuck) {
        stuck += 1;
    };

    if (stuck == 0) {
        try r.add("run.stuck", .ok, "0 runs terminating past their kill-wait", fix);
    } else try r.addWhy(
        "run.stuck",
        .warn,
        try r.print("{d} runs terminating past their kill-wait", .{stuck}),
        "their processes survived SIGKILL, usually blocked in the kernel; each still counts " ++
            "toward run.max_active",
        try r.command("{s} run list --json", r.tool),
    );

    try r.add(
        "run.counters",
        .ok,
        try r.print(
            "started {d}, reused {d}; succeeded {d}, failed {d}, signaled {d}, terminated {d}; " ++
                "causes: cancel {d}, deadline {d}, pane_kill {d}, removal {d}, shutdown {d}; " ++
                "escaped descendants reaped {d}",
            .{
                runs.started,
                runs.reused,
                runs.outcomes[0],
                runs.outcomes[1],
                runs.outcomes[2],
                runs.outcomes[3],
                runs.causes[0],
                runs.causes[1],
                runs.causes[2],
                runs.causes[3],
                runs.causes[4],
                p.orphansReaped(),
            },
        ),
        fix,
    );
}

const KeyLayers = keys_registry.KeyLayers(Store);

const Snapshot = struct {
    config: *Store,
    product: *Product,

    pub fn capture(self: *Snapshot, a: std.mem.Allocator) anyerror![]const proto.events.Entity {
        const config = try self.config.capture(a);
        const product = try self.product.capture(a);
        return std.mem.concat(a, proto.events.Entity, &.{ config, product });
    }
};

fn samePolicy(a: proto.grants.Policy, b: proto.grants.Policy) bool {
    if (a.max_token_ttl != b.max_token_ttl or a.isolation != b.isolation) return false;
    for ([_][]const proto.grants.Grant{
        a.unknown,
        a.interactive,
    }, [_][]const proto.grants.Grant{ b.unknown, b.interactive }) |left, right| {
        if (left.len != right.len) return false;
        for (left, right) |l, r| if (l.right != r.right or
            !std.mem.eql(u8, l.scope, r.scope)) return false;
    }
    return true;
}

/// Only the owner principal changes an exec status source.
const ExecGuard = @import("status/root.zig").exec.ExecGuard(Store, Config);

const Loop = struct {
    server: *proto.Server,
    dispatcher: *proto.Dispatcher,
    product: *Product,
    config: *Store,
    logger: *log.Logger,
    recovery: *recovery.Recovery,
    themes: *theme_verbs.Themes,
    /// The config file contents the theme was last read from.
    theme_seen: u64 = 0,
    /// The `.status.segments` last applied; a reload replaces the slice.
    segments: []const status_config.SegmentEntry = &.{},
    /// The config file contents `grants.isolation` was last compared from,
    /// and whether it then differed from the running mode.
    isolation_seen: u64 = 0,
    isolation_differs: bool = false,

    /// Logs once when the config file's `grants.isolation` starts to differ
    /// from the mode the server started with: it applies at restart.
    fn isolationPending(self: *Loop) !void {
        if (self.config.observed == self.isolation_seen) return;
        self.isolation_seen = self.config.observed;
        var arena = std.heap.ArenaAllocator.init(self.product.a);
        defer arena.deinit();
        const text = self.config.get(arena.allocator(), "grants.isolation") catch |err| {
            if (err == error.OutOfMemory) return err;
            return;
        };
        const running = self.product.registry.policy.isolation;
        const differs = !std.mem.eql(u8, text, if (running) "true" else "false");
        if (differs and !self.isolation_differs) self.logger.warn(
            "grants.isolation changed; it applies when the server restarts",
            .{ .running = running },
        );
        self.isolation_differs = differs;
    }

    pub fn run(self: *Loop, stop: *const supervisor.Stop) anyerror!void {
        var polls: std.ArrayList(std.posix.pollfd) = .empty;
        defer polls.deinit(self.product.a);
        // Initialization is complete; the first-session grace
        // of an on-demand server starts at readiness.
        self.product.lifecycle.ready(monotonicMs());

        // An empty server brings back its last checkpoint before serving.
        self.recovery.autoRestore(self.dispatcher);
        // Then the configured sessions that none restored, and the
        // configured programs, once per server run.
        try @import("server/root.zig").autostart_sessions.start(
            self.product,
            self.dispatcher,
            self.config.current().autostart.sessions,
        );

        try @import("server/root.zig").autostart.start(
            self.product,
            self.config.current().autostart,
        );

        while (!stop.requested()) {
            const now = monotonicMs();
            self.product.lifecycle.tick(monotonicMs(), self.product.liveSessions());
            if (self.product.lifecycle.stopping()) {
                // The final removal (or grace expiry) committed: hand its
                // queued response and events to the bounded shutdown drain.
                try self.dispatcher.tick();
                try self.product.events.tick();
                return;
            }
            try self.product.supervise();
            try self.product.streams.pump(now);
            try self.product.tick();
            try self.dispatcher.tick();
            try self.product.events.tick();
            // Include PTYs in the same readiness wait as sockets. Waiting
            // only on sockets adds a 10 ms stall whenever a producer wakes
            // just after its last bounded read drained the PTY.
            polls.clearRetainingCapacity();
            try polls.append(
                self.product.a,
                .{ .fd = self.server.fd, .events = std.posix.POLL.IN, .revents = 0 },
            );
            var buffered = false;
            for (self.server.connections.items) |conn| {
                buffered = buffered or conn.consumed > 0;
                try polls.append(
                    self.product.a,
                    .{
                        .fd = conn.fd,
                        .events = (if (!conn.closing) std.posix.POLL.IN else @as(i16, 0)) |
                            (if (conn.output.items.len > 0) std.posix.POLL.OUT else @as(
                                i16,
                                0,
                            )),
                        .revents = 0,
                    },
                );
            }
            // A pidfd wakes the turn that reaps an exited leader.
            for (self.product.leaders.leaders.items) |l| if (l.pollFd()) |fd| {
                try polls.append(
                    self.product.a,
                    .{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 },
                );
            };
            // PTY output the panes' reader threads hold is pending work;
            // they wake a sleeping reactor through one shared fd.
            buffered = buffered or !self.product.streams.sleeping();
            const wake_at = polls.items.len;
            const wake_fd = self.product.streams.wakeFd();
            if (wake_fd) |fd| try polls.append(
                self.product.a,
                .{ .fd = fd, .events = std.posix.POLL.IN, .revents = 0 },
            );
            // A master is polled only while it holds back queued input.
            for (self.product.streams.panes.items) |pane| if (pane.pty) |pty| if (!pty.eof and
                pane.status == null and
                pane.input_sent < pane.input.items.len)
            {
                try polls.append(
                    self.product.a,
                    .{ .fd = pty.fd, .events = std.posix.POLL.OUT, .revents = 0 },
                );
            };
            _ = std.posix.poll(
                polls.items,
                if (buffered) 0 else @min(
                    self.product.leaders.timeoutMs(10),
                    self.product.streams.holdTimeoutMs() orelse 10,
                ),
            ) catch |err| if (err != error.Interrupted) return err;
            self.product.streams.woke(
                wake_fd != null and polls.items[wake_at].revents != 0,
            );
            try self.server.poll(0);
            self.config.watch(now) catch |err| {
                if (err == error.OutOfMemory) return err;
                self.logger.warn("config reload failed", .{});
            };
            const current = self.config.current();
            // `grants.isolation` (and so the manager marker) is the one the
            // server started with; the rest of the policy reloads live.
            var policy = current.grants.policy();
            policy.isolation = self.product.registry.policy.isolation;
            if (!samePolicy(self.product.registry.policy, policy))
                try self.product.registry.setPolicy(policy);
            try self.isolationPending();
            self.product.streams.config = current.pane_stream;
            self.product.streams.image_bytes = current.images.limit();
            self.product.runs.settings = current.run;
            // A reload re-resolves every float's preset.
            floats.configure(self.product, current.floats);
            self.product.screens.config = current.screens;
            self.product.attention = current.attention;
            self.product.gaps = current.layout.gaps.gaps();
            self.product.notify = current.notify;
            self.product.clipboard = current.clipboard;
            self.product.rules = current.rules;
            // Rule and exec sources follow `.status.segments`.
            if (current.status.segments.ptr != self.segments.ptr or
                current.status.segments.len != self.segments.len)
            {
                try status_config.configure(self.product, current.status);
                self.segments = current.status.segments;
            }
            self.product.streams.source = self.product.events.source;
            // The theme follows the config file (a `config set` too, which
            // does not reload); screens repaint in it and report the colours
            // they paint. A `config reload` reads the theme files again, and
            // a new host scheme from a screen picks the theme again (`auto`).
            if (self.config.observed != self.theme_seen or
                self.themes.stale or
                self.themes.host != self.product.screens.host_scheme)
            {
                self.theme_seen = self.config.observed;
                self.themes.stale = false;
                var arena = std.heap.ArenaAllocator.init(self.product.a);
                defer arena.deinit();
                if (self.config.get(arena.allocator(), "theme")) |text| {
                    if (try self.themes.follow(arena.allocator(), text)) |f| self.logger.warn(
                        "theme not loaded, keeping the current one",
                        .{ .theme = f.theme, .key = f.key, .why = f.why },
                    );
                } else |err| if (err == error.OutOfMemory) return err;
            }
            for (self.product.streams.panes.items) |p| try p.reconfigure(current.pane_stream);
            self.logger.setConfig(current.log);
            self.product.env_keep = current.recovery.env_keep;
            self.recovery.tick(current.recovery);
        }
    }
};

const Daemon = struct {
    a: std.mem.Allocator,
    io: std.Io,
    environ: std.process.Environ,
    stderr: *std.Io.Writer,
    stopped: *const std.atomic.Value(bool),
    entry_ms: i64,

    pub fn serve(self: *Daemon, path: proto.SocketOptions, params: std.json.Value) anyerror!void {
        // After every child is reaped and every path is cleaned up, the single
        // termination record may meet a launcher that already exited.
        defer ignorePipe();

        const lifetime = lifecycle.State.parse(json.str(params, "lifetime").?);
        const origin = lifecycle.Origin.parse(json.str(params, "origin").?);
        var logger = log.Logger.init(.{ .source = "venomx", .stderr = self.stderr });
        defer logger.deinit();
        const open_files = raiseOpenFiles(&logger);
        var events = try proto.events.Log.init(self.a, "venomx", .{}, null);
        defer events.deinit();
        events.catalog = &manifest.catalog;
        const config_flag = json.str(params, "config");
        const config_path = if (config_flag) |named|
            try cfg.absolutePath(self.a, named)
        else
            try cfg.configPath(self.a, "venomx", self.environ);
        defer self.a.free(config_path);
        try lifecycle.regularOrMissing(self.a, config_path);
        if (config_flag != null or named: {
            const value = self.environ.getPosix("VENOMX_CONFIG") orelse break :named false;
            break :named value.len > 0;
        }) std.Io.Dir.cwd().access(self.io, config_path, .{}) catch |err|
            if (err == error.FileNotFound) logger.warn(
                "the config file does not exist, using the default settings",
                .{ .config = config_path },
            );
        var retention: Retention = .{};
        const defaults = try cfg.defaultsPaths(self.a, "venomx", self.environ);
        defer cfg.freePaths(self.a, defaults);
        var config = try Store.init(
            self.a,
            .{
                .io = self.io,
                .path = config_path,
                .defaults = defaults,
                .validate = validate,
                .validate_layer = validateLayer,
                .events = &events,
                .pre_activate = Store.PreActivate.init(&retention),
            },
        );

        defer config.deinit();
        var key_layers: KeyLayers = .{ .store = &config };
        var registry = try proto.grants.Registry.init(
            self.a,
            "venomx",
            config.current().grants.policy(),
        );

        defer registry.deinit();
        var streams = Streams.Server.init(self.a, events.source);
        defer streams.deinit();
        streams.config = config.current().pane_stream;
        streams.image_bytes = config.current().images.limit();
        seam.init(self.environ);
        var leaders = supervisor.Leaders.init(
            self.a,
            if (seam.enabled) .{ .send = seam.send } else .{},
        );

        defer leaders.deinit();
        var product: Product = .{
            .leaders = &leaders,
            .a = self.a,
            .streams = &streams,
            .events = &events,
            .registry = &registry,
            .environ = self.environ,
            .config_path = config_path,
            .lifecycle = .{ .lifetime = lifetime, .origin = origin },
            .runs = .{ .settings = config.current().run },
            .floats = .{ .config = config.current().floats },
            .attention = config.current().attention,
            .gaps = config.current().layout.gaps.gaps(),
            .notify = config.current().notify,
            .clipboard = config.current().clipboard,
            .env_keep = config.current().recovery.env_keep,
            .rules = config.current().rules,
        };

        defer product.deinit();
        product.screens.config = config.current().screens;
        registry.containment = proto.grants.Containment.init(&product);
        // Principal lifecycle events. Set before the server, which chains the audit log in front.
        var principal_events: principal_events_mod.Emitter = .{
            .events = &events,
            .registry = &registry,
        };

        defer principal_events.deinit();
        registry.observer = principal_events.observer();
        product.principals = &principal_events;
        product.keytables.source = key_layers.source();
        streams.authorize = Product.streamGrants;
        streams.on_closed = .{ .context = &product, .f = Product.connectionClosed };
        streams.auth_context = &product;
        var rec = try recovery.Recovery.init(self.a, &product, self.environ);
        rec.logger = &logger;
        defer rec.deinit();
        rec.settings = config.current().recovery;
        var snapshot: Snapshot = .{ .config = &config, .product = &product };
        events.snapshot = proto.events.Snapshot.init(&snapshot);
        var checks: Checks = .{
            .config = &config,
            .product = &product,
            .recovery = &rec,
            .open_files = open_files,
        };

        var server_check: cli.doctor.ServerCheck = .{ .server = undefined };
        const all_checks = [_]cli.doctor.Check{
            .init("product", &checks),
            .init("runtime", &server_check),
        };

        const digest = try App.digest(self.a);
        var standard: cli.Standard(App) = .init(
            .{
                .notes = notes,
                .home = self.environ.getPosix("HOME"),
                .checks = &all_checks,
                .schema = &digest,
            },
        );

        // Only the owner changes an exec source.
        var exec_guard: ExecGuard = .{ .store = &config };
        var config_bindings = config.bindings();
        for (&config_bindings) |*b| if (std.mem.eql(u8, b.verb, "config.set") or
            std.mem.eql(u8, b.verb, "config.unset"))
        {
            b.handler = proto.VerbHandler.init(&exec_guard);
        };

        // User themes live in venomx's config directory, whichever config
        // file is used.
        const themes_dir = xdg.toolPath(
            self.a,
            .config,
            "venomx",
            "themes",
            .{ .environ = self.environ, .uid = 0 },
        ) catch |err| switch (err) {
            // No home at all: beside the config file that was named.
            error.NoHome => try std.fs.path.join(
                self.a,
                &.{ std.fs.path.dirname(config_path) orelse ".", "themes" },
            ),
            else => return err,
        };

        defer self.a.free(themes_dir);
        var themes: theme_verbs.Themes = .{ .product = &product, .io = self.io, .dir = themes_dir };
        defer themes.deinit();
        {
            var arena = std.heap.ArenaAllocator.init(self.a);
            defer arena.deinit();
            if (try themes.configure(arena.allocator(), config.current().theme)) |f| logger.warn(
                "theme not loaded, using trve",
                .{ .theme = f.theme, .key = f.key, .why = f.why },
            );
        }

        // One config section needs read on that section only.
        var section_read: @import("server/root.zig").config_read.SectionRead(Store) = .{
            .store = &config,
        };

        for (&config_bindings) |*b| if (std.mem.eql(u8, b.verb, "config.get")) {
            b.handler = proto.VerbHandler.init(&section_read);
        };

        var config_guard: theme_verbs.ConfigGuard(Store) = .{ .store = &config, .themes = &themes };
        for (&config_bindings) |*b| if (std.mem.eql(u8, b.verb, "config.check") or
            std.mem.eql(u8, b.verb, "config.reload"))
        {
            b.handler = proto.VerbHandler.init(&config_guard);
        };

        const bindings = product.bindings() ++
            .{proto.Binding{ .verb = "events", .handler = proto.VerbHandler.init(&events) }} ++
            config_bindings ++
            rec.bindings() ++
            themes.bindings() ++
            standard.bindings();

        var dispatcher = try proto.Dispatcher.init(
            self.a,
            &App.schema,
            &bindings,
            .{ .events = &manifest.catalog },
            null,
        );

        defer dispatcher.deinit();
        streams.control = dispatcher.handler();
        var server = try proto.Server.init(
            self.a,
            .{
                .hello = .{
                    .identity = .{
                        .name = "venomx",
                        .version = @import("core/root.zig").version.version,
                    },
                    .caps = &hello_caps,
                    .schema = &digest,
                },
                .path = path,
                .registry = &registry,
                .default_policy = (config_mod.Grants{}).policy(),
                .subreaper = true,
                .manager_marker = registry.policy.isolation,
            },
            streams.handler(),
        );

        defer server.deinit();
        product.socket = server.path;
        // Only the socket lock holder touches its store; retention
        // (and temporary cleanup) completes before readiness.
        try rec.bind(server.path);

        // The notification history and what named screens showed persist
        // in the state directory, beside the recovery store.
        const state_dir = try state_file.path(self.a, self.environ, null);
        defer if (state_dir) |d| self.a.free(d);
        try @import("notify/root.zig").notify.open(&product, state_dir, &rec.key);
        if (state_dir) |dir| try product.screens.memory.open(self.a, dir, &rec.key);
        retention.recovery = &rec;
        try rec.startup();
        server_check.server = &server;
        // An on-demand candidate bounds its own initialization by
        // the configured budget measured from process entry, then aborts with
        // cleanup (deferred deinit releases the socket, owner file and lock).
        if (lifetime == .on_demand) {
            const budget: i64 = config.current().daemon.startup_timeout_ms;
            if (seam.startupFailure()) return error.StartupInjected;
            while (seam.startupDelay(monotonicMs() - self.entry_ms)) {
                if (monotonicMs() - self.entry_ms >= budget or
                    self.stopped.load(.acquire)) break;
                var none: [1]std.posix.pollfd = undefined;
                _ = std.posix.poll(none[0..0], 10) catch {};
            }
            if (monotonicMs() - self.entry_ms >= budget) return error.StartupDeadline;
        }

        // The shared supervisor owns the reactor thread; it never restarts PTYs.
        // From this thread it also reaps escaped descendants.
        const status = try xdg.siblingPath(self.a, server.path, "status.json");

        defer self.a.free(status);
        var sup = supervisor.Supervisor.init(
            self.a,
            .{ .status_path = status, .logger = &logger, .reap_orphans = true },
        );

        defer sup.deinit();
        product.orphans_reaped = &sup.orphans_reaped;
        var loop: Loop = .{
            .server = &server,
            .dispatcher = &dispatcher,
            .product = &product,
            .config = &config,
            .logger = &logger,
            .recovery = &rec,
            .themes = &themes,
        };

        try sup.addThread("reactor", supervisor.Task.init(&loop), .{ .restart = .never });
        sup.run(self.stopped, .{ .poll_ms = 10, .grace_ms = 2000 });
        product.shutting_down = true;
        dispatcher.cancelAll();
        server.shutdown();
        // Shutdown through Leaders: SIGHUP, SIGKILL at the deadline, then
        // a short bounded wait to reap; never a blocking wait.
        const deadline = monotonicMs() + 2000;

        product.shutdownLeaders(leaders.now() + 2000);
        while (true) {
            try product.supervise();
            if (leaders.live() == 0 and server.connections.items.len == 0) break;
            const now = monotonicMs();
            if (now >= deadline + 200 or (now >= deadline and leaders.live() == 0)) break;
            try streams.pump(now);
            try server.poll(@intCast(@max(1, @min(10, leaders.timeoutMs(10)))));
        }

        if (leaders.live() != 0) return error.ShutdownFailed;
        // What the reader threads still hold goes into the checkpoint, within
        // the exit drain's bound.
        try streams.drainReaders(monotonicMs() + stream.exit_drain_ms);
        // A final clean checkpoint only after every group was
        // reaped, with its own 2000 ms budget; the lock is still held.
        try rec.finalize(monotonicMs() + 2000);

        for (sup.workers.items) |w| if (w.last_exit) |exit| {
            if (exit.failed()) return error.ReactorFailed;
        };
    }
};

/// `venomx new`: the persisted config and an interactive-origin launcher.
const Interactive = struct {
    launcher: Launcher,

    fn settings(
        ptr: *anyopaque,
        a: std.mem.Allocator,
        environ: std.process.Environ,
    ) anyerror!@import("cli/root.zig").standalone.Settings {
        const self: *Interactive = @ptrCast(@alignCast(ptr));
        const path = try cfg.configPath(a, "venomx", environ);
        lifecycle.regularOrMissing(a, path) catch |err| return if (err == error.OutOfMemory)
            err
        else
            error.StartupConfig;

        const defaults = try cfg.defaultsPaths(a, "venomx", environ);
        var store = Store.init(
            self.launcher.gpa,
            .{
                .io = self.launcher.io,
                .path = path,
                .defaults = defaults,
                .validate = validate,
                .validate_layer = validateLayer,
            },
        ) catch |err| return if (err == error.OutOfMemory)
            err
        else
            error.StartupConfig;

        defer store.deinit();
        const current = store.current();
        return .{
            .interactive_start = current.daemon.interactive_start,
            .startup_timeout_ms = current.daemon.startup_timeout_ms,
            .on_session_end = if (std.mem.eql(u8, current.attach.on_session_end, "next"))
                "next"
            else
                "exit",
        };
    }

    fn launch(
        ptr: *anyopaque,
        a: std.mem.Allocator,
        socket: []const u8,
        environ: std.process.Environ,
    ) anyerror!void {
        const self: *Interactive = @ptrCast(@alignCast(ptr));
        return self.launcher.launch(context(a, socket, environ));
    }

    fn failed(ptr: *anyopaque) anyerror!bool {
        const self: *Interactive = @ptrCast(@alignCast(ptr));
        if (self.launcher.pid == 0) return true;
        return (try self.launcher.poll(context(undefined, "", null))) == .failed;
    }

    fn context(
        a: std.mem.Allocator,
        socket: []const u8,
        environ: ?std.process.Environ,
    ) cli.runtime.Startup.Context {
        return .{
            .allocator = a,
            .call = .{},
            .path = .{ .socket = socket, .environ = environ },
            .started_ms = 0,
            .deadline_ms = 0,
            .interrupted = null,
        };
    }

    const vtable: @import("cli/root.zig").standalone.Host.VTable = .{
        .settings = settings,
        .launch = launch,
        .failed = failed,
    };

    fn host(self: *Interactive) @import("cli/root.zig").standalone.Host {
        return .{ .ptr = self, .vtable = &vtable };
    }
};

fn ignorePipe() void {
    const action: std.posix.Sigaction = .{
        .handler = .{ .handler = std.posix.SIG.IGN },
        .mask = std.posix.sigemptyset(),
        .flags = 0,
    };
    std.posix.sigaction(.PIPE, &action, null);
}

/// serve ignores SIGPIPE on its way out, so a candidate whose launcher already
/// exited sees its termination record fail here (a loser of
/// the on-demand start race, or a winner at shutdown). Nobody is left to read it. Exit at once:
/// returning the error from main symbolizes a stack trace, which takes a debug
/// build about 300 ms of CPU, seconds on a loaded machine.
fn noReader(err: anyerror) anyerror {
    if (err == error.WriteFailed) std.process.exit(1);
    return err;
}

/// Whether `args` is a human `shell init`, whose JSON result `printScript`
/// unwraps to the bare script so `eval "$(venomx shell init ...)"` works.
fn isHumanShellInit(args: []const []const u8) bool {
    return isHuman(args, "shell", "init");
}

/// A command of two words, without --json or --help.
fn isHuman(args: []const []const u8, first: []const u8, second: []const u8) bool {
    var words: [2][]const u8 = .{ "", "" };
    var n: usize = 0;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const x = args[i];
        if (std.mem.startsWith(u8, x, "--json") or
            std.mem.eql(u8, x, "--help") or
            std.mem.eql(u8, x, "-h")) return false;
        if (std.mem.eql(u8, x, "--socket") or std.mem.eql(u8, x, "--server")) {
            i += 1;
        } else if (!std.mem.startsWith(u8, x, "-") and n < 2) {
            words[n] = x;
            n += 1;
        }
    }
    return n == 2 and std.mem.eql(u8, words[0], first) and std.mem.eql(u8, words[1], second);
}

/// A successful `shell init` result line becomes its script; anything else
/// (a usage error) passes through unchanged.
fn printScript(gpa: std.mem.Allocator, captured: []const u8, w: *std.Io.Writer) !void {
    const parsed = std.json.parseFromSlice(
        std.json.Value,
        gpa,
        captured,
        .{},
    ) catch return w.writeAll(captured);
    defer parsed.deinit();
    if (parsed.value == .object)
        if (parsed.value.object.get("script")) |v| if (v == .string) return w.writeAll(v.string);
    try w.writeAll(captured);
}

/// A successful `keys list` result becomes its table; anything else passes
/// through unchanged.
fn printKeys(a: std.mem.Allocator, captured: []const u8, w: *std.Io.Writer) !void {
    const parsed = std.json.parseFromSliceLeaky(
        std.json.Value,
        a,
        captured,
        .{},
    ) catch return w.writeAll(captured);
    if (parsed != .object or parsed.object.get("binds") == null) return w.writeAll(captured);
    try @import("core/root.zig").keys.writeTable(a, w, parsed);
}

/// A successful `server list` result becomes its table; anything else passes
/// through unchanged.
fn printServers(
    a: std.mem.Allocator,
    captured: []const u8,
    home: ?[]const u8,
    w: *std.Io.Writer,
) !void {
    const parsed = std.json.parseFromSliceLeaky(
        std.json.Value,
        a,
        captured,
        .{},
    ) catch return w.writeAll(captured);
    if (parsed != .object or parsed.object.get("servers") == null) return w.writeAll(captured);
    try @import("cli/root.zig").server_list.writeTable(w, parsed, home);
}

/// Whether `args` is a human `notify post --wait`, whose result
/// `printAction` cuts down to the action invoked, for shell scripts.
fn isHumanWait(args: []const []const u8) bool {
    if (!isHuman(args, "notify", "post")) return false;
    for (args) |x| if (std.mem.eql(u8, x, "--wait") or
        std.mem.eql(u8, x, "--wait=true")) return true;
    return false;
}

/// A `notify post --wait` result becomes the id of the action invoked on a
/// line of its own, and nothing when it closed without one; anything else
/// (an error) passes through unchanged.
fn printAction(a: std.mem.Allocator, captured: []const u8, w: *std.Io.Writer) !void {
    const parsed = std.json.parseFromSliceLeaky(
        std.json.Value,
        a,
        captured,
        .{},
    ) catch return w.writeAll(captured);
    if (parsed != .object or parsed.object.get("closed") == null) return w.writeAll(captured);
    if (parsed.object.get("action")) |v| if (v == .string) try w.print("{s}\n", .{v.string});
}

fn wantsHelp(args: []const []const u8) bool {
    for (args) |x| if (std.mem.eql(u8, x, "--help") or std.mem.eql(u8, x, "-h")) return true;
    return false;
}

pub fn main(init: std.process.Init) !void {
    const entry_ms = monotonicMs();
    const stopped = supervisor.installSignalHandlers();
    const argv = try init.minimal.args.toSlice(init.arena.allocator());
    var out_buf: [4096]u8 = undefined;
    var err_buf: [4096]u8 = undefined;
    var out = std.Io.File.stdout().writer(init.io, &out_buf);
    var err = std.Io.File.stderr().writer(init.io, &err_buf);
    var presentation: @import("screen/root.zig").attach.Context = .{
        .gpa = init.gpa,
        .io = init.io,
        .environ = init.minimal.environ,
        .environ_map = init.environ_map,
        .stopped = stopped,
    };

    // Retention: the server's heap is zeroed on every free.
    var scrub: @import("core/root.zig").scrub.Scrub = .{ .child = init.gpa };
    var daemon: Daemon = .{
        .a = scrub.allocator(),
        .io = init.io,
        .environ = init.minimal.environ,
        .stderr = &err.interface,
        .stopped = stopped,
        .entry_ms = entry_ms,
    };

    var launcher: Launcher = .{
        .gpa = init.gpa,
        .io = init.io,
        .environ = init.minimal.environ,
        .stderr = &err.interface,
    };

    defer launcher.deinit();
    var interactive: Interactive = .{
        .launcher = .{
            .gpa = init.gpa,
            .io = init.io,
            .environ = init.minimal.environ,
            .stderr = &err.interface,
            .origin = .interactive,
        },
    };

    defer interactive.launcher.deinit();
    presentation.host = interactive.host();
    // `venomx tmux ...`, or this binary run under the name `tmux`.
    if (tmux_shim.invocation(argv)) |rest| {
        const stderr_w = &err.interface;
        const cwd = try standalone_mod.currentDir(init.arena.allocator());
        const sock = @import("xdg").socketPath(
            init.arena.allocator(),
            "venomx",
            .{ .socket = null, .environ = init.minimal.environ, .uid = std.c.getuid() },
        ) catch |e| {
            stderr_w.print(
                "venomx tmux: cannot work out the server socket path ({s})\n",
                .{@errorName(e)},
            ) catch {};
            stderr_w.flush() catch {};
            std.process.exit(1);
        };
        const lock_path = @import("xdg").siblingPath(
            init.arena.allocator(),
            sock,
            "tmux.lock",
        ) catch |e| {
            stderr_w.print(
                "venomx tmux: cannot build the respawn lock path ({s})\n",
                .{@errorName(e)},
            ) catch {};
            stderr_w.flush() catch {};
            std.process.exit(1);
        };
        const env: tmux_shim.Env = .{
            .lock_path = lock_path,
            .stopped = stopped,
            .pane = init.minimal.environ.getPosix("VENOMX_PANE"),
            .cwd = cwd,
            .shell = init.minimal.environ.getPosix("SHELL") orelse "/bin/sh",
        };
        const plain = try init.arena.allocator().alloc([]const u8, rest.len);
        for (rest, 0..) |r, i| plain[i] = r;
        if (plain.len == 1 and
            (std.mem.eql(u8, plain[0], "--help") or std.mem.eql(u8, plain[0], "-h")))
        {
            try tmux_shim.usage(&out.interface);
            out.interface.flush() catch |e| return noReader(e);
            return;
        }
        var conn = tmux_shim.Daemon.connect(init.gpa, init.minimal.environ, stopped) catch |e| {
            stderr_w.print(
                "venomx tmux: cannot reach the venomx server ({s}); run inside a venomx pane or " ++
                    "set VENOMX_SOCKET\n",
                .{@errorName(e)},
            ) catch {};
            stderr_w.flush() catch {};
            std.process.exit(1);
        };
        const code = tmux_shim.run(
            init.arena.allocator(),
            conn.backend(),
            env,
            plain,
            &out.interface,
            stderr_w,
        );
        // process.exit skips defers: flush and close the connection first.
        var flushed = true;
        out.interface.flush() catch {
            flushed = false;
        };
        err.interface.flush() catch {
            flushed = false;
        };
        conn.deinit();
        if (!flushed) std.process.exit(if (code != 0) code else 1);
        if (code != 0) std.process.exit(code);
        return;
    }

    const out_look = cli_output.look(init.environ_map, 1);
    const err_look = cli_output.look(init.environ_map, 2);
    const request = try cli_output.classify(init.arena.allocator(), argv[1..]);
    if (request) |r| if (r == .version) {
        cli_output.writeVersion(&out.interface, out_look, r.version) catch |e| return noReader(e);
        out.interface.flush() catch |e| return noReader(e);
        return;
    };

    // Bare `venomx` is `new`; `new`'s short forms and trailing
    // argv are rewritten for the shared parser.
    const args = try @import("cli/root.zig").standalone.rewriteArgs(
        init.arena.allocator(),
        argv[1..],
    );

    // A human `doctor` runs as `doctor --json`, then is drawn here.
    var captured: std.Io.Writer.Allocating = .init(init.gpa);
    defer captured.deinit();
    const doctor = if (request) |r| r.doctor else null;
    const script = isHumanShellInit(argv[1..]);
    const key_table = isHuman(argv[1..], "keys", "list");
    const servers = isHuman(argv[1..], "server", "list");
    const action = isHumanWait(argv[1..]);
    const home = init.environ_map.get("HOME");
    var status = App.run(init.gpa, if (doctor) |d| d.args else args, .{
        .stdout = if (doctor != null or script or key_table or servers or action)
            &captured.writer
        else
            &out.interface,
        .stderr = &err.interface,
        .environ = init.minimal.environ,
        .bootstrap = cli.Bootstrap.initWithParams(&daemon),
        .startup = cli.runtime.Startup.init(&launcher),
        .local = cli.Local.init(&presentation),
        .interrupted = stopped,
        .version = cli_output.version,
        // `--help` goes to stdout, errors to stderr.
        .look = if (wantsHelp(args)) out_look else err_look,
        .home = home,
        .caps = &hello_caps,
        .events = &manifest.catalog,
    }) catch |e| return noReader(e);

    if (doctor) |d| status = cli_output.writeDoctor(
        init.arena.allocator(),
        &out.interface,
        &err.interface,
        out_look,
        err_look,
        home,
        d.verbose,
        captured.written(),
    ) catch |e| return noReader(e);

    if (script)
        printScript(init.gpa, captured.written(), &out.interface) catch |e| return noReader(e);
    if (key_table)
        printKeys(
            init.arena.allocator(),
            captured.written(),
            &out.interface,
        ) catch |e| return noReader(e);

    if (servers)
        printServers(
            init.arena.allocator(),
            captured.written(),
            home,
            &out.interface,
        ) catch |e| return noReader(e);

    if (action)
        printAction(
            init.arena.allocator(),
            captured.written(),
            &out.interface,
        ) catch |e| return noReader(e);

    out.interface.flush() catch |e| return noReader(e);
    err.interface.flush() catch |e| return noReader(e);
    if (status != 0) std.process.exit(status);
}

test "daemon.terminal_glyphs is ok where the terminal can draw them, and warns with the remedy where it cannot" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report: cli.doctor.Report = .{ .arena = arena.allocator(), .tool = "venomx" };
    try glyphsCheck(
        &report,
        terminal_glyphs.Support.detect("xterm-256color", null, null, "en_US.UTF-8"),
    );
    try glyphsCheck(&report, terminal_glyphs.Support.detect("linux", null, null, "en_US.UTF-8"));
    try glyphsCheck(&report, terminal_glyphs.Support.detect("xterm-256color", null, null, "C"));
    try std.testing.expectEqual(cli.doctor.Status.ok, report.results.items[0].status);
    for (report.results.items[1..]) |res| {
        try std.testing.expectEqual(cli.doctor.Status.warn, res.status);
        try std.testing.expectEqualStrings("daemon.terminal_glyphs", res.id);
        try std.testing.expect(std.mem.indexOf(u8, res.fix, "LANG=C.UTF-8") != null);
    }
}

test "a human shell init prints the bare script" {
    try std.testing.expect(isHumanShellInit(&.{ "shell", "init", "--shell=zsh" }));
    try std.testing.expect(
        isHumanShellInit(&.{ "--socket", "x", "shell", "init", "--shell=fish" }),
    );
    try std.testing.expect(!isHumanShellInit(&.{ "shell", "init", "--shell=zsh", "--json" }));
    try std.testing.expect(!isHumanShellInit(&.{ "shell", "init", "--help" }));
    try std.testing.expect(!isHumanShellInit(&.{ "attach", "shell", "init" }));
}

test "daemon.open_files reports the limit, and warns when it could not be raised" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var report: cli.doctor.Report = .{ .arena = arena.allocator(), .tool = "venomx" };
    try openFilesCheck(&report, .{ .before = 1024, .soft = 524288, .hard = 524288 }, "fix");
    try openFilesCheck(&report, .{
        .before = 256,
        .soft = 256,
        .hard = 4096,
        .failed = error.PermissionDenied,
    }, "fix");

    const raised = report.results.items[0];
    try std.testing.expectEqualStrings("daemon.open_files", raised.id);
    try std.testing.expectEqual(cli.doctor.Status.ok, raised.status);
    try std.testing.expect(std.mem.indexOf(u8, raised.message, "soft limit 524288") != null);

    const stuck = report.results.items[1];
    try std.testing.expectEqual(cli.doctor.Status.warn, stuck.status);
    try std.testing.expect(std.mem.indexOf(u8, stuck.message, "soft limit 256 of hard 4096") != null);
}

// The test root: the files at src/ and every package root, which lists its
// own files, so each test runs once, in one binary.
test {
    _ = @import("cli/root.zig");
    _ = @import("config.zig");
    _ = @import("config_help.zig");
    _ = @import("core/root.zig");
    _ = @import("manifest.zig");
    _ = @import("notify/root.zig");
    _ = @import("programs/root.zig");
    _ = @import("recovery/root.zig");
    _ = @import("root.zig");
    _ = @import("screen/root.zig");
    _ = @import("server/root.zig");
    _ = @import("status/root.zig");
    _ = @import("stream/root.zig");
    _ = @import("testing/root.zig");
    _ = @import("ui/root.zig");
}
