//! `venomx settings`: the settings popup as a small full-screen program,
//! meant for a global popup (the built-in mod+, bind, the
//! `venomx.settings` float preset). A rail of sections on the left, one
//! row per config key on the right (`model.zig`), the filter input on
//! top. It reads with `config schema` and `config get` and writes with
//! `config set` or `config unset`, then `config reload`, so a change
//! applies at once; public verbs only, so another program can replace it.
//! Under the `keys` maps it lists the built-in and registered binds from
//! `keys list` (the binary's own built-in binds if that is refused).
//! Its keys are on the screen's key line (`keys.hint`), never in its box,
//! and its state is on its frame's title (the pane's `note` tag).

const std = @import("std");
const json = @import("proto").json;
const cli = @import("cli");
const cfg = @import("cfg");
const term = @import("venom-term");
const w = term.widgets;
const model = @import("model.zig");
const keys = @import("../../core/root.zig").keys;
const host_layer = @import("../host.zig");
const Hint = host_layer.Hint;
const errorCode = host_layer.errorCode;
const okValue = host_layer.okValue;
const surface_rows = @import("../../ui/root.zig").surface_rows;
const Surface = term.Surface;
const Key = term.Input.Key;
const NK = term.Input.NamedKey;
const Outcome = cli.Local.Outcome;
const Value = std.json.Value;

pub const Ctx = struct {
    environ: std.process.Environ,
    /// Notes a signal event (settings follows the signal).
    call: host_layer.Call,
};

/// What the keys do now.
const Mode = enum {
    browse,
    /// Typing filters every section.
    filter,
    /// Typing a row's value in place.
    edit,
    /// The next key pressed is the row's value.
    capture,
    /// A list's or map's entries.
    entries,
    /// Typing an entry as JSON in place.
    entry_edit,
    /// Typing a new entry: JSON, or `name = JSON` in a map.
    entry_add,
};

/// Below this width the rail goes and the section's name heads the list.
const rail_cols = 70;
const rail_w: u16 = 20;
const restart_note = "◌ after the server restarts";

const State = struct {
    ctx: *Ctx,
    gpa: std.mem.Allocator,
    /// Messages; lives as long as the program.
    long: std.mem.Allocator,
    /// The rows and the replies they borrow from; replaced by every load.
    data: std.heap.ArenaAllocator,
    rows: []model.Field = &.{},
    section: usize = 0,
    /// Index into `shown()`.
    selected: usize = 0,
    top: usize = 0,
    mode: Mode = .browse,
    filter: w.TextInput,
    edit: w.TextInput,
    /// The entry picked in `entries` mode, and its key.
    entry: usize = 0,
    entry_top: usize = 0,
    /// Under the selected row (or entry): why a value was not saved.
    err: ?[]const u8 = null,
    /// The bottom line: an error that is not about a field.
    notice: ?[]const u8 = null,
    /// Whether the last write was saved, for the title.
    saved: bool = true,
    path: []const u8,
    own: ?[]const u8,
    /// What was last declared on the key line and the title.
    declared: ?Mode = null,
    noted: ?bool = null,
    /// Between a bracketed paste's start and end: keys are pasted text.
    pasting: bool = false,

    fn deinit(self: *State) void {
        self.data.deinit();
        self.filter.deinit();
        self.edit.deinit();
    }

    /// Indices into `rows` of the rows the list shows: those the filter
    /// matches across every section, else the section's.
    fn shown(self: *const State, a: std.mem.Allocator) ![]usize {
        var out: std.ArrayList(usize) = .empty;
        const q = std.mem.trim(u8, self.filter.value(), " ");
        for (self.rows, 0..) |*f, i| {
            if (if (q.len > 0) model.matches(f, q) else f.section == self.section)
                try out.append(a, i);
        }
        return out.items;
    }

    fn picked(self: *State, a: std.mem.Allocator) !?*model.Field {
        const s = try self.shown(a);
        if (s.len == 0) return null;
        if (self.selected >= s.len) self.selected = s.len - 1;
        return &self.rows[s[self.selected]];
    }

    /// Reads the schema and the effective config again; keeps the
    /// selection on the same key.
    fn load(self: *State) !void {
        var keep: ?[]const u8 = null;
        var scratch = std.heap.ArenaAllocator.init(self.gpa);
        defer scratch.deinit();
        if (try self.picked(
            scratch.allocator(),
        )) |f| keep = try scratch.allocator().dupe(u8, f.key);

        var next = std.heap.ArenaAllocator.init(self.gpa);
        errdefer next.deinit();
        const a = next.allocator();
        const schema_reply = try self.ctx.call.request(a, "config.schema", .{});
        const schema_ok = okValue(schema_reply) orelse return self.failLoad(
            &next,
            "config schema",
            schema_reply,
        );

        const schema = try std.json.parseFromSliceLeaky(
            Value,
            a,
            json.str(schema_ok, "content") orelse "{}",
            .{},
        );

        const got = try self.ctx.call.request(a, "config.get", .{ .key = "" });
        const got_ok = okValue(got) orelse return self.failLoad(
            &next,
            "config get",
            got,
        );

        const content = try std.json.parseFromSliceLeaky(
            Value,
            a,
            json.str(got_ok, "content") orelse "{}",
            .{},
        );

        var sources: std.ArrayList(model.Source) = .empty;
        if (got_ok.object.get("sources")) |xs| if (xs == .array) for (xs.array.items) |x| {
            try sources.append(
                a,
                .{
                    .key = json.str(x, "key") orelse continue,
                    .source = json.str(x, "source") orelse continue,
                },
            );
        };

        // The binds the config does not hold, built in or registered, from
        // `keys list` (read on keys:root); without it, the built-in ones
        // this binary has.
        const fallback = try std.json.parseFromSliceLeaky(Value, a, keys.builtin_json, .{});

        const listed = try self.ctx.call.request(a, "keys.list", .{});
        const builtin = (if (okValue(listed)) |l| try model.builtinFromList(
            a,
            l,
            fallback,
        ) else null) orelse model.Builtin{
            .binds = fallback,
        };

        const rows = try model.parse(a, schema, content, sources.items, builtin);
        // The theme slots step through `theme.list`'s themes; without it
        // they stay typed names.
        const themes = try self.ctx.call.request(a, "theme.list", .{});
        if (okValue(themes)) |l| try model.themeChoices(a, rows, l);
        self.data.deinit();
        self.data = next;
        self.rows = rows;
        if (keep) |k| {
            const s = try self.shown(scratch.allocator());
            for (s, 0..) |r, i| if (std.mem.eql(u8, self.rows[r].key, k)) {
                self.selected = i;
            };
        }
    }

    fn failLoad(
        self: *State,
        next: *std.heap.ArenaAllocator,
        verb: []const u8,
        reply: Value,
    ) !void {
        self.notice = try std.fmt.allocPrint(
            self.long,
            "{s}: {s}",
            .{ verb, errorCode(reply) orelse "error" },
        );
        next.deinit();
    }

    /// `config set` of `key` to the JSON `encoded`, then `config reload`.
    /// False when it was refused: the reason goes under the row, `shown`
    /// (what was typed) before it, and nothing is saved.
    fn set(self: *State, key: []const u8, encoded: []const u8, shown_as: []const u8) !bool {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const v = try self.ctx.call.request(a, "config.set", .{ .key = key, .value = encoded });
        if (okValue(v) == null) {
            self.err = try std.fmt.allocPrint(
                self.long,
                "✕ {s}: {s}",
                .{ shown_as, try why(a, v) },
            );
            self.saved = false;
            return false;
        }
        return self.applied(a);
    }

    /// `config unset` of `key`, then `config reload`. `removed` is false
    /// when the user file did not hold it.
    fn unset(self: *State, key: []const u8) !?bool {
        var arena = std.heap.ArenaAllocator.init(self.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const v = try self.ctx.call.request(a, "config.unset", .{ .key = key });
        const ok = okValue(v) orelse {
            self.err = try std.fmt.allocPrint(self.long, "✕ {s}", .{try why(a, v)});
            self.saved = false;
            return null;
        };
        const removed = if (ok.object.get("removed")) |r| r == .bool and r.bool else false;
        if (!try self.applied(a)) return null;
        return removed;
    }

    fn applied(self: *State, a: std.mem.Allocator) !bool {
        self.err = null;
        self.saved = true;
        const r = try self.ctx.call.request(a, "config.reload", .{});
        if (okValue(r) == null)
            self.notice = try std.fmt.allocPrint(
                self.long,
                "saved, not applied: {s}",
                .{try why(a, r)},
            )
        else
            self.notice = null;
        try self.load();
        return true;
    }
};

/// A first load that read nothing: its notice, copied into `out`, as the
/// notice is freed with `run`'s memory before the caller reads it.
fn loadFailure(out: std.mem.Allocator, notice: []const u8) !Outcome {
    return .{ .failure = .{ .code = "denied.read", .message = try out.dupe(u8, notice) } };
}

/// Why a call was refused: the config error's `why`, else its message.
fn why(a: std.mem.Allocator, reply: Value) ![]const u8 {
    const e = reply.object.get("error") orelse return "error";
    if (e != .object) return "error";
    if (e.object.get("data")) |d| if (json.str(d, "why")) |x| return x;
    const code = json.str(e, "code") orelse "error";
    if (std.mem.endsWith(u8, code, "config_value")) return "not a valid value here";
    if (std.mem.startsWith(u8, code, "denied"))
        return try std.fmt.allocPrint(a, "not allowed ({s})", .{code});
    return json.str(e, "message") orelse code;
}

/// Runs settings in this terminal until esc. A failure's message is
/// allocated with `out`, so it outlives the program's own memory.
pub fn run(
    ctx: *Ctx,
    out: std.mem.Allocator,
    gpa: std.mem.Allocator,
    io: std.Io,
    env: *std.process.Environ.Map,
) !Outcome {
    var long_arena = std.heap.ArenaAllocator.init(gpa);
    defer long_arena.deinit();
    const long = long_arena.allocator();
    var state: State = .{
        .ctx = ctx,
        .gpa = gpa,
        .long = long,
        .data = .init(gpa),
        .filter = .init(gpa, .{ .placeholder = "/ filters every section" }),
        .edit = .init(gpa, .{}),
        .path = try configPath(long, ctx),
        .own = ctx.environ.getPosix("VENOMX_PANE"),
    };
    defer state.deinit();
    try state.load();
    if (state.rows.len == 0) if (state.notice) |n| return loadFailure(out, n);
    // Following first, so a change between the read and the subscription
    // is not missed.
    try ctx.call.subscribe(&.{});
    try useSignal(&state);

    var host = term.Host.init(
        gpa,
        io,
        env,
        .{ .suspend_key = false, .focus_events = true, .bracketed_paste = true },
    ) catch |err| return .{ .failure = .{ .code = "unavailable", .message = @errorName(err) } };
    defer host.deinit();
    // Drawn after a key, an event or a new signal; an idle wake draws
    // nothing.
    var stale = true;
    while (true) {
        if (ctx.call.signal) {
            try useSignal(&state);
            // A theme change from elsewhere (a scheme flip, a reload,
            // another screen) moves the theme rows and their in-use mark;
            // a value being typed is left alone, as on focus.
            if (state.mode == .browse) try state.load();
            stale = true;
        }
        if (stale) {
            try declare(&state);
            try draw(&state, &host.surface);
            try host.present();
            stale = false;
        }
        const event = (try ctx.call.next(&host)) orelse continue;
        stale = true;
        switch (event) {
            .quit => return .{ .status = 0 },
            .focus => |on| if (on and state.mode == .browse) try state.load(),
            .key => |key| if (state.pasting)
                try pasteKey(&state, key)
            else if (try onKey(&state, key))
                return .{ .status = 0 },
            .paste_start => state.pasting = true,
            .paste_end => state.pasting = false,
            else => {},
        }
    }
}

/// The config file the server uses, with the home directory as `~`.
fn configPath(a: std.mem.Allocator, ctx: *Ctx) ![]const u8 {
    const reply = try ctx.call.request(a, "server.get", struct {}{});
    const server = okValue(reply) orelse return "config.json";
    const path = json.str(server, "config") orelse return "config.json";
    const home = ctx.environ.getPosix("HOME") orelse return path;
    if (home.len > 1 and
        std.mem.startsWith(u8, path, home) and
        path.len > home.len and
        path[home.len] == '/') return std.fmt.allocPrint(a, "~{s}", .{path[home.len..]});
    return path;
}

fn plain(key: Key, cp: u21) bool {
    return w.keys.char(key, cp);
}

fn down(key: Key) bool {
    return plain(key, 'j') or w.keys.named(key, .down) or w.keys.ctrl(key, 'n');
}

fn up(key: Key) bool {
    return plain(key, 'k') or w.keys.named(key, .up) or w.keys.ctrl(key, 'p');
}

fn back(key: Key) bool {
    return w.keys.named(key, .escape) or w.keys.ctrl(key, 'c');
}

/// A key of pasted text: typed into the input being edited, else into the
/// filter while browsing; dropped anywhere else (a pasted `x` removes
/// nothing). Newlines become spaces: a paste never submits.
fn pasteKey(state: *State, key: Key) !void {
    var buf: [4]u8 = undefined;
    const text = pastedText(key, &buf) orelse return;
    switch (state.mode) {
        .browse => {
            state.mode = .filter;
            state.err = null;
            try state.filter.insert(text);
            state.selected = 0;
            state.top = 0;
        },
        .filter => {
            try state.filter.insert(text);
            state.selected = 0;
            state.top = 0;
        },
        .edit, .entry_edit, .entry_add => try state.edit.insert(text),
        .capture, .entries => {},
    }
}

/// The text a key of a paste stands for, or null (a release, an arrow).
fn pastedText(key: Key, buf: *[4]u8) ?[]const u8 {
    if (!w.keys.pressed(key)) return null;
    if (key.text) |t| if (t.len > 0) return t;
    if (key.codepoint == @backingInt(NK.enter) or key.codepoint == @backingInt(NK.tab)) return " ";
    if (key.mods.ctrl or
        key.mods.alt or
        key.mods.super or
        key.codepoint < 0x20 or
        key.codepoint == 0x7f or
        key.codepoint > 0x10ffff) return null;
    const n = std.unicode.utf8Encode(key.codepoint, buf) catch return null;
    return buf[0..n];
}

/// One key; true when settings should close.
fn onKey(state: *State, key: Key) !bool {
    if (!w.keys.pressed(key)) return false;
    var arena = std.heap.ArenaAllocator.init(state.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    switch (state.mode) {
        .browse => return browseKey(state, a, key),
        .filter => {
            if (w.keys.named(key, .escape)) {
                state.filter.clear();
                state.selected = 0;
                state.mode = .browse;
            } else if (w.keys.named(key, .enter)) {
                state.mode = .browse;
            } else if (w.keys.named(key, .down) or w.keys.ctrl(key, 'n')) {
                state.selected += 1;
            } else if (w.keys.named(key, .up) or w.keys.ctrl(key, 'p')) {
                state.selected -|= 1;
            } else if (try state.filter.handleKey(key)) |done| if (done == .edited) {
                state.selected = 0;
                state.top = 0;
            };
            _ = try state.picked(a);
        },
        .edit => {
            const f = (try state.picked(a)) orelse {
                state.mode = .browse;
                return false;
            };
            if (back(key)) {
                state.err = null;
                state.mode = .browse;
            } else if (try state.edit.handleKey(key)) |done| if (done == .submit) {
                const text = state.edit.value();
                if (try state.set(f.key, try model.valueOf(a, f, text), text)) state.mode = .browse;
            };
        },
        .capture => {
            const f = (try state.picked(a)) orelse {
                state.mode = .browse;
                return false;
            };
            if (w.keys.named(key, .escape)) {
                state.mode = .browse;
                return false;
            }
            const m = key.mods;
            const chord = keys.fromKey(
                key.codepoint,
                .{ .ctrl = m.ctrl, .alt = m.alt, .shift = m.shift, .super = m.super },
                key.shifted,
                key.text,
            );
            const text = try keys.chordText(a, chord);
            _ = try state.set(f.key, try model.valueOf(a, f, text), text);
            state.mode = .browse;
        },
        .entries => try entriesKey(state, a, key),
        .entry_edit, .entry_add => try entryEditKey(state, a, key),
    }

    return false;
}

/// The section `tab` (+1) or `shift+tab` (-1) steps to, or null for
/// another key.
fn sectionStep(key: Key) ?i2 {
    if (!w.keys.namedAny(key, .tab) or key.mods.ctrl or key.mods.alt or key.mods.super) return null;
    return if (key.mods.shift) -1 else 1;
}

fn browseKey(state: *State, a: std.mem.Allocator, key: Key) !bool {
    if (back(key)) return true;
    const count = (try state.shown(a)).len;
    if (down(key)) {
        if (state.selected + 1 < count) state.selected += 1;
        state.err = null;
        return false;
    }

    if (up(key)) {
        state.selected -|= 1;
        state.err = null;
        return false;
    }

    if (w.keys.named(key, .page_down)) {
        state.selected = @min(state.selected + 10, count -| 1);
        return false;
    }

    if (w.keys.named(key, .page_up)) {
        state.selected -|= 10;
        return false;
    }

    if (sectionStep(key)) |step| {
        const n = model.sections.len;
        state.section = if (step < 0) (state.section + n - 1) % n else (state.section + 1) % n;
        state.filter.clear();
        state.selected = 0;
        state.top = 0;
        state.err = null;
        return false;
    }

    if (plain(key, '/')) {
        state.mode = .filter;
        state.err = null;
        return false;
    }

    const f = (try state.picked(a)) orelse return false;
    if (plain(key, ' ')) {
        if (f.kind == .toggle) _ = try state.set(f.key, if (f.value == .bool and
            f.value.bool) "false" else "true", if (f.value == .bool and f.value.bool)
            "off"
        else
            "on");
        return false;
    }

    const left = plain(key, 'h') or w.keys.named(key, .left);
    const right = plain(key, 'l') or w.keys.named(key, .right);
    if ((left or right) and f.kind == .choice) {
        const encoded = try model.cycle(a, f, if (left) -1 else 1);
        _ = try state.set(f.key, encoded, encoded);
        return false;
    }

    if (plain(key, 'u')) {
        _ = try state.unset(f.key);
        return false;
    }

    // A key typed as text: the screen never hands over its lock, unlock
    // and quit keys or `esc` to be pressed.
    if (plain(key, 'e') and f.kind == .key) {
        state.err = null;
        try state.edit.setText(try model.editText(a, f));
        state.mode = .edit;
        return false;
    }

    if (w.keys.named(key, .enter) or (right and (f.kind == .list or f.kind == .map))) {
        state.err = null;
        switch (f.kind) {
            .toggle => _ = try state.set(f.key, if (f.value == .bool and
                f.value.bool) "false" else "true", "toggle"),
            .choice => {
                const encoded = try model.cycle(a, f, 1);
                _ = try state.set(f.key, encoded, encoded);
            },
            .key => state.mode = .capture,
            .list, .map => {
                state.mode = .entries;
                state.entry = 0;
                state.entry_top = 0;
            },
            .integer, .number, .text, .json => {
                try state.edit.setText(try model.editText(a, f));
                state.mode = .edit;
            },
        }
    }

    return false;
}

fn entriesKey(state: *State, a: std.mem.Allocator, key: Key) !void {
    const f = (try state.picked(a)) orelse {
        state.mode = .browse;
        return;
    };

    const list = try model.items(a, f);
    if (back(key) or plain(key, 'h') or w.keys.named(key, .left)) {
        state.err = null;
        state.mode = .browse;
        return;
    }

    if (down(key)) {
        if (state.entry + 1 < list.len) state.entry += 1;
        state.err = null;
    } else if (up(key)) {
        state.entry -|= 1;
        state.err = null;
    } else if (plain(key, 'a')) {
        state.err = null;
        state.edit.clear();
        state.mode = .entry_add;
    } else if (state.entry < list.len) {
        const item = list[state.entry];
        if (item.owner) |owner| if (w.keys.named(key, .enter) or
            plain(key, 'x') or
            plain(key, 'u'))
        {
            state.err = try std.fmt.allocPrint(
                state.long,
                "✕ registered by {s}: it can't be edited here",
                .{owner},
            );
            return;
        };
        if (w.keys.named(key, .enter)) {
            state.err = null;
            try state.edit.setText(try model.compact(a, item.value));
            state.mode = .entry_edit;
        } else if (plain(key, 'x') or plain(key, 'u')) {
            if (item.state != .config) {
                state.err = if (item.state == .merged or item.state == .replaced)
                    "✕ built in: only yours can be removed"
                else if (std.mem.eql(u8, f.key, "keys.maps") or
                    std.mem.eql(u8, f.key, "keys.labels"))
                    "✕ built in: it can't be removed"
                else
                    try std.fmt.allocPrint(
                        state.long,
                        "✕ built in: a adds `{s} = false` to free the keys",
                        .{item.name orelse ""},
                    );
            } else if (item.name) |name| {
                if (try state.unset(try model.entryKey(a, f.key, name))) |removed| {
                    if (!removed) state.err = "✕ a default entry: only yours can be removed";
                }
            } else _ = try state.set(f.key, try model.listWith(a, f, state.entry, null), "remove");
            const after = (try state.picked(a)) orelse return;
            state.entry = @min(state.entry, (try model.items(a, after)).len -| 1);
        }
    }
}

fn entryEditKey(state: *State, a: std.mem.Allocator, key: Key) !void {
    const f = (try state.picked(a)) orelse {
        state.mode = .browse;
        return;
    };

    if (back(key)) {
        state.err = null;
        state.mode = .entries;
        return;
    }

    const done = (try state.edit.handleKey(key)) orelse return;
    if (done != .submit) return;
    const text = std.mem.trim(u8, state.edit.value(), " ");
    const adding = state.mode == .entry_add;
    if (f.kind == .map) {
        const name: []const u8, const encoded: []const u8 = if (adding) blk: {
            const e = model.parseEntry(text) orelse {
                state.err = "✕ write the entry as name = JSON";
                return;
            };
            break :blk .{ e.name, e.json };
        } else .{ (try model.items(a, f))[state.entry].name.?, text };
        const entry_key = try model.entryKey(a, f.key, name);
        if (try state.set(entry_key, encoded, encoded)) state.mode = .entries;
        return;
    }

    const v = std.json.parseFromSliceLeaky(Value, a, text, .{}) catch {
        state.err = try std.fmt.allocPrint(state.long, "✕ {s}: not valid JSON", .{text});
        return;
    };

    const at: ?usize = if (adding) null else state.entry;
    if (try state.set(f.key, try model.listWith(a, f, at, v), text)) {
        state.mode = .entries;
        if (adding) state.entry = model.count((try state.picked(a)).?) -| 1;
    }
}

const browse_hints = [_]Hint{
    .{ .key = "j", .label = "move" },
    .{ .key = "k", .label = "move" },
    .{ .key = "tab", .label = "section" },
    .{ .key = "shift+tab", .label = "section" },
    .{ .key = "space", .label = "toggle" },
    .{ .key = "h", .label = "choose" },
    .{ .key = "l", .label = "choose" },
    .{ .key = "enter", .label = "edit" },
    .{ .key = "u", .label = "default" },
    .{ .key = "/", .label = "filter" },
    .{ .key = "escape", .label = "close" },
};

const filter_hints = [_]Hint{
    .{ .key = "up", .label = "move" },
    .{ .key = "down", .label = "move" },
    .{ .key = "enter", .label = "done" },
    .{ .key = "escape", .label = "clear" },
};

const edit_hints = [_]Hint{
    .{ .key = "enter", .label = "save" },
    .{ .key = "escape", .label = "cancel" },
};

const capture_hints = [_]Hint{
    .{ .key = "escape", .label = "cancel" },
};

const entries_hints = [_]Hint{
    .{ .key = "j", .label = "move" },
    .{ .key = "k", .label = "move" },
    .{ .key = "enter", .label = "edit" },
    .{ .key = "a", .label = "add" },
    .{ .key = "x", .label = "remove" },
    .{ .key = "escape", .label = "back" },
};

/// Names the keys of the mode on the key line, the mode as the popup's
/// `mode` tag (none while browsing: the key line says `settings`), and
/// whether the last change was saved as its `note` (the frame's title).
/// Only in a venomx pane; a refusal is ignored.
fn declare(state: *State) !void {
    const pane = state.own orelse return;
    const call = &state.ctx.call;
    if (state.noted != state.saved) {
        state.noted = state.saved;
        const note = try std.fmt.allocPrint(
            state.gpa,
            "{s} · {s}",
            .{ if (state.saved) "saved" else "not saved", state.path },
        );
        defer state.gpa.free(note);
        try call.tag(pane, "note", note);
    }

    if (state.declared == state.mode) return;
    const was = state.declared;
    state.declared = state.mode;
    const hints: []const Hint = switch (state.mode) {
        .browse => &browse_hints,
        .filter => &filter_hints,
        .edit, .entry_edit, .entry_add => &edit_hints,
        .capture => &capture_hints,
        .entries => &entries_hints,
    };

    // In capture mode the screen hands over the next key even when it binds
    // it (`alt+n`); a refusal leaves only the keys it doesn't bind.
    try call.hint(pane, hints, state.mode == .capture);

    const tag: ?[]const u8 = switch (state.mode) {
        .browse => null,
        .filter => "filter",
        .edit, .entry_edit => "edit",
        .entry_add => "add",
        .capture => "press a key",
        .entries => "entries",
    };

    if (tag != null or was != null) try call.tag(pane, "mode", tag);
}

/// The drawing theme with the session's signal (`useSignal`).
var popup_theme: w.Theme = w.Theme.default;
const theme = &popup_theme;

/// Draws with the signal of the session the popup's pane is in, so its
/// selection bar matches the screen's chrome. Read again after each event
/// that can change it (`programs/host.zig`).
fn useSignal(state: *State) !void {
    popup_theme = try state.ctx.call.signalTheme(state.gpa, state.own);
}

fn draw(state: *State, s: *Surface) !void {
    var arena = std.heap.ArenaAllocator.init(state.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const cols = s.width;
    if (cols == 0 or s.height == 0) return;
    s.setCursor(null);
    try s.clear(.{ .width = cols, .height = s.height }, theme.style(.normal));

    // One cell of padding at each side, inside the frame.
    const left: u16 = if (cols > 4) 1 else 0;
    const inner_w = cols - 2 * left;
    // The filter input, first; its cursor only while filtering.
    try surface_rows.input(
        s,
        .{ .x = left, .width = inner_w, .height = 1 },
        surface_rows.inputLook(theme),
        state.filter.value(),
        state.filter.cursor,
        state.filter.opts.placeholder,
    );
    if (state.mode != .filter) s.setCursor(null);
    if (s.height < 4) return;

    const body_y: u16 = 2;
    const last: u16 = s.height - 1;
    const body_h: u16 = last - body_y;
    const filtering = std.mem.trim(u8, state.filter.value(), " ").len > 0;
    var x: u16 = left;
    if (inner_w >= rail_cols) {
        for (model.sections, 0..) |sec, i| {
            const y = body_y + @as(u16, @intCast(i));
            if (y >= last) break;
            const on = !filtering and i == state.section;
            _ = try w.text.drawSpans(
                s,
                left + surface_rows.content_x,
                y,
                rail_w - 1,
                &.{
                    .{
                        .text = sec.name,
                        .role = if (on) .normal else if (filtering) .faint else .muted,
                        .style = if (on) .{ .bold = true } else null,
                    },
                },
                theme,
                .{ .ellipsis = true },
            );
        }
        x = left + rail_w + 1;
    }
    const lw = (left + inner_w) - x;
    var top_y = body_y;
    var list_h = body_h;
    if (x == left and !filtering) {
        _ = try w.text.drawSpans(
            s,
            x + surface_rows.content_x,
            body_y,
            lw,
            &.{
                .{
                    .text = model.sections[state.section].name,
                    .role = .normal,
                    .style = .{ .bold = true },
                },
            },
            theme,
            .{ .ellipsis = true },
        );
        top_y += 1;
        list_h -|= 1;
    }

    const f = try state.picked(a);
    if (f != null and
        (state.mode == .entries or state.mode == .entry_edit or state.mode == .entry_add))
    {
        try drawEntries(state, a, s, f.?, x, top_y, lw, list_h);
    } else try drawRows(state, a, s, x, top_y, lw, list_h, filtering);

    if (state.notice) |n| _ = try w.text.drawText(
        s,
        left,
        last,
        inner_w,
        n,
        .err,
        theme,
        .{ .ellipsis = true },
    );
}

/// The lines a row takes: itself, then the selected row's description,
/// its restart note and its error.
fn rowLines(state: *const State, f: *const model.Field, selected: bool) u16 {
    if (!selected) return 1;
    return 1 +
        @as(u16, @intFromBool(f.description.len > 0)) +
        @as(u16, @intFromBool(state.err != null));
}

fn drawRows(
    state: *State,
    a: std.mem.Allocator,
    s: *Surface,
    x: u16,
    y0: u16,
    lw: u16,
    h: u16,
    filtering: bool,
) !void {
    const shown = try state.shown(a);
    if (shown.len == 0) {
        _ = try w.text.drawText(
            s,
            x + surface_rows.content_x,
            y0,
            lw -| 1,
            if (filtering) "no key matches the filter" else "no keys",
            .faint,
            theme,
            .{},
        );
        return;
    }

    // The name column: the longest name, within a third of the list.
    var nw: u16 = 12;
    for (shown) |i| nw = @max(
        nw,
        @as(u16, @intCast(@min(w.text.width(rowName(&state.rows[i], filtering)), 200))),
    );

    nw = @min(nw + 2, lw / 3);
    // Scroll so the selected row and its lines show.
    const Shown = struct {
        state: *const State,
        shown: []const usize,

        fn lines(self: @This(), i: usize) usize {
            const f = &self.state.rows[self.shown[i]];
            return rowLines(self.state, f, i == self.state.selected);
        }
    };
    state.top = w.list.scrollTop(
        .{ .top = state.top, .selected = state.selected, .count = shown.len, .room = h },
        Shown{ .state = state, .shown = shown },
        Shown.lines,
    );

    var y = y0;
    const end = y0 + h;
    for (shown[state.top..], state.top..) |ri, i| {
        if (y >= end) break;
        const f = &state.rows[ri];
        const selected = i == state.selected;
        const lines = @min(rowLines(state, f, selected), end - y);
        const fill = try surface_rows.row(
            s,
            .{ .x = x, .y = y, .width = lw, .height = lines },
            surface_rows.rowLook(theme),
            selected,
        );
        const overlay: ?term.Style = if (selected) fill else null;
        const cx = x + surface_rows.content_x;
        _ = try w.text.drawSpans(
            s,
            cx,
            y,
            nw -| 1,
            &.{
                .{
                    .text = rowName(f, filtering),
                    .role = .normal,
                    .style = if (selected) .{ .bold = true } else null,
                },
            },
            theme,
            .{ .ellipsis = true, .overlay = overlay },
        );
        // The source at the right: user in bone, default faint.
        const src_w: u16 = @intCast(w.text.width(f.source));
        const src_x = x + lw -| (src_w + 1);
        _ = try w.text.drawText(
            s,
            src_x,
            y,
            src_w,
            f.source,
            if (f.fromUser()) .normal else .faint,
            theme,
            .{ .overlay = overlay },
        );
        const vx = cx + nw;
        const room = src_x -| (vx + 2);
        if (selected and state.mode == .edit) {
            try surface_rows.input(
                s,
                .{ .x = vx, .y = y, .width = room, .height = 1 },
                surface_rows.inputLook(theme),
                state.edit.value(),
                state.edit.cursor,
                "",
            );
        } else if (selected and state.mode == .capture) {
            _ = try w.text.drawText(
                s,
                vx,
                y,
                room,
                "press a key…  (one the screen binds: esc, then e types it)",
                .muted,
                theme,
                .{ .ellipsis = true, .overlay = overlay },
            );
        } else {
            var spans: std.ArrayList(w.Span) = .empty;
            try controlSpans(a, &spans, f);
            if (f.restart) try spans.append(a, .{ .text = "  " ++ restart_note, .role = .muted });
            if (f.in_use) try spans.append(a, .{ .text = "  in use", .role = .muted });
            _ = try w.text.drawSpans(
                s,
                vx,
                y,
                room,
                spans.items,
                theme,
                .{ .ellipsis = true, .overlay = overlay },
            );
        }
        y += 1;
        if (!selected) continue;
        if (f.description.len > 0 and y < end) {
            try surface_rows.detail(
                s,
                .{ .x = cx, .y = y, .width = lw -| (surface_rows.content_x + 1), .height = 1 },
                f.description,
                styled(.muted, overlay),
            );
            y += 1;
        }
        if (state.err) |e| if (y < end) {
            _ = try w.text.drawText(
                s,
                vx,
                y,
                lw -| (vx - x),
                e,
                .err,
                theme,
                .{ .ellipsis = true, .overlay = overlay },
            );
            y += 1;
        };
    }
}

/// A row's name: in its section without the section's key; while the
/// filter shows every section, the whole key.
fn rowName(f: *const model.Field, filtering: bool) []const u8 {
    return if (filtering) f.key else f.name();
}

fn styled(role: w.Role, overlay: ?term.Style) term.Style {
    var st = theme.style(role);
    if (overlay) |o| st.bg = o.bg;
    return st;
}

/// The value control: the glyph of a switch in its status colour, the
/// arrows of a choice muted.
fn controlSpans(a: std.mem.Allocator, out: *std.ArrayList(w.Span), f: *const model.Field) !void {
    switch (f.kind) {
        .toggle => {
            const on = f.value == .bool and f.value.bool;
            try out.append(a, .{ .text = if (on) "●" else "○", .role = if (on) .ok else .muted });
            try out.append(a, .{ .text = if (on) " on" else " off" });
        },
        .choice => {
            try out.append(a, .{ .text = "‹ ", .role = .muted });
            try out.append(
                a,
                .{
                    .text = if (f.value == .string) f.value.string else "none",
                    .role = if (f.value == .string) .normal else .faint,
                },
            );
            try out.append(a, .{ .text = " ›", .role = .muted });
        },
        else => {
            const text = try model.control(a, f);
            try out.append(a, .{ .text = text, .role = if (f.value == .null) .faint else .normal });
        },
    }
}

fn drawEntries(
    state: *State,
    a: std.mem.Allocator,
    s: *Surface,
    f: *const model.Field,
    x: u16,
    y0: u16,
    lw: u16,
    h: u16,
) !void {
    if (h == 0) return;
    const cx = x + surface_rows.content_x;
    // The key and how many it holds, over its entries.
    _ = try w.text.drawSpans(s, cx, y0, lw -| 1, &.{
        .{ .text = f.key, .role = .normal, .style = .{ .bold = true } },
        .{ .text = "  " },
        .{ .text = try model.control(a, f), .role = .muted },
    }, theme, .{ .ellipsis = true });

    const list = try model.items(a, f);
    const adding = state.mode == .entry_add;
    const total = list.len + @intFromBool(adding);
    const rows_h = h -| 1;
    if (total == 0) {
        if (rows_h > 0)
            _ = try w.text.drawText(
                s,
                cx,
                y0 + 1,
                lw -| 1,
                "none yet: a adds one",
                .faint,
                theme,
                .{},
            );
        return;
    }

    const sel = if (adding) list.len else @min(state.entry, list.len -| 1);
    // Scroll so the selected entry and its error line show.
    const Entries = struct {
        sel: usize,
        err: bool,

        fn lines(self: @This(), i: usize) usize {
            return 1 + @intFromBool(self.err and i == self.sel);
        }
    };
    state.entry_top = w.list.scrollTop(
        .{ .top = state.entry_top, .selected = sel, .count = total, .room = rows_h },
        Entries{ .sel = sel, .err = state.err != null },
        Entries.lines,
    );
    var nw: u16 = 0;
    if (f.kind == .map) {
        for (list) |it| nw = @max(nw, @as(u16, @intCast(@min(w.text.width(it.name.?), 200))));
        nw = @min(nw + 2, lw / 3);
    } else nw = 5;

    var y = y0 + 1;
    const end = y0 + h;
    var i = state.entry_top;
    while (i < total and y < end) : (i += 1) {
        const selected = i == sel;
        const fill = try surface_rows.row(
            s,
            .{ .x = x, .y = y, .width = lw, .height = 1 },
            surface_rows.rowLook(theme),
            selected,
        );
        const overlay: ?term.Style = if (selected) fill else null;
        const label = if (i >= list.len)
            "new"
        else if (list[i].name) |n|
            n
        else
            try std.fmt.allocPrint(a, "{d}", .{i + 1});
        // A built-in entry is dimmed, and says so at the right.
        const builtin = i < list.len and list[i].state != .config;
        const role: w.Role = if (builtin) .faint else .normal;
        _ = try w.text.drawText(
            s,
            cx,
            y,
            nw -| 1,
            label,
            if (builtin) .faint else if (f.kind == .map) .normal else .muted,
            theme,
            .{ .ellipsis = true, .overlay = overlay },
        );
        const vx = cx + nw;
        var room = (x + lw) -| (vx + 1);
        if (builtin) {
            const src = try sourceLabel(a, list[i]);
            const src_w: u16 = @intCast(w.text.width(src));
            if (room > src_w + 12) {
                _ = try w.text.drawText(
                    s,
                    x + lw -| (src_w + 1),
                    y,
                    src_w,
                    src,
                    .faint,
                    theme,
                    .{ .overlay = overlay },
                );
                room -= src_w + 2;
            }
        }
        if (selected and (state.mode == .entry_edit or adding)) {
            try surface_rows.input(
                s,
                .{ .x = vx, .y = y, .width = room, .height = 1 },
                surface_rows.inputLook(theme),
                state.edit.value(),
                state.edit.cursor,
                if (f.kind == .map) "name = JSON" else "JSON",
            );
        } else if (i < list.len) {
            _ = try w.text.drawText(
                s,
                vx,
                y,
                room,
                try model.compact(a, list[i].value),
                role,
                theme,
                .{ .ellipsis = true, .overlay = overlay },
            );
        }
        y += 1;
        if (selected) if (state.err) |e| if (y < end) {
            _ = try w.text.drawText(s, vx, y, room, e, .err, theme, .{ .ellipsis = true });
            y += 1;
        };
    }
}

/// What the right of a built-in or registered entry says.
fn sourceLabel(a: std.mem.Allocator, item: model.Item) ![]const u8 {
    const from = if (item.owner) |o|
        try std.fmt.allocPrint(a, "registered by {s}", .{o})
    else
        "built in";
    return switch (item.state) {
        .config => "user",
        .builtin, .registered => from,
        .replaced => std.fmt.allocPrint(a, "{s} · yours replaces it", .{from}),
        .merged => std.fmt.allocPrint(a, "{s} · yours adds to it", .{from}),
    };
}

test "shift+tab steps back a section, from a legacy or a Kitty terminal" {
    for ([_][]const u8{ "\x1b[Z", "\x1b[9;2u" }) |sent| {
        var input: term.Input = .{};
        const k = (try input.parse(sent)).event.?.key;
        try std.testing.expectEqual(@as(?i2, -1), sectionStep(k));
    }
    var input: term.Input = .{};
    try std.testing.expectEqual(@as(?i2, 1), sectionStep((try input.parse("\t")).event.?.key));
    try std.testing.expectEqual(@as(?i2, null), sectionStep((try input.parse("j")).event.?.key));
}

test "pasted keys are text: a newline is a space, a control key nothing" {
    var buf: [4]u8 = undefined;
    var input: term.Input = .{};
    try std.testing.expectEqualStrings("x", pastedText((try input.parse("x")).event.?.key, &buf).?);
    try std.testing.expectEqualStrings(
        " ",
        pastedText((try input.parse("\r")).event.?.key, &buf).?,
    );
    try std.testing.expectEqualStrings("é", pastedText((try input.parse("é")).event.?.key, &buf).?);
    try std.testing.expect(pastedText((try input.parse("\x01")).event.?.key, &buf) == null);
    try std.testing.expect(pastedText((try input.parse("\x1b[A")).event.?.key, &buf) == null);
}

test "a load failure's message outlives the memory its notice was in" {
    var long = std.heap.ArenaAllocator.init(std.testing.allocator);
    const notice = try long.allocator().dupe(u8, "config.schema: denied.grant");
    const outcome = try loadFailure(std.testing.allocator, notice);
    long.deinit();
    defer std.testing.allocator.free(outcome.failure.message);
    try std.testing.expectEqualStrings("denied.read", outcome.failure.code);
    try std.testing.expectEqualStrings("config.schema: denied.grant", outcome.failure.message);
}
