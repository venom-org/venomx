//! Key binds, shared by the daemon (registration, `keys.list`,
//! `config check`, `doctor`) and the screen (key routing). The syntax,
//! maps, precedence, JSON form and router are venom-term's `chrome.keys`
//! (one implementation for every venomx screen); this file adds venomx's
//! actions, its built-in binds, the `keys` config and the registered
//! binds, which it turns into binds.
//!
//! A bind is a key sequence in a map. `root` is always on and holds the
//! defaults: direct `mod` binds (`mod` is `alt` unless `keys.mod` says
//! otherwise). `main` is what a leader (`keys.leader`, unset by default)
//! opens for one bind; the user writes it, the defaults leave it empty.
//! `resize` is entered by `mod+r` and kept open until `esc`; `lock` passes
//! every key to the pane but its unlock binds. The config writes binds as maps of keys to
//! actions, as the built-in binds are written. For one key in one map,
//! config beats registered beats built-in.

const std = @import("std");
const json = @import("proto").json;
const ck = @import("term_chrome").keys;
const ct = @import("term_chrome").tags;
const cfg = @import("cfg");
const cfg_json = cfg.json;
const verb_names = @import("verb_names.zig");
const eq = std.mem.eql;
const Value = std.json.Value;

// ------------------------------------------------------------------ chords

pub const Tag = ct.Tag;
pub const Mods = ck.Mods;
pub const Chord = ck.Chord;
pub const named_base = ck.named_base;
pub const parseChord = ck.parseChord;
pub const fromKey = ck.fromKey;
pub const formatChord = ck.formatChord;
pub const chordText = ck.chordText;
pub const max_sequence = ck.max_sequence;
pub const Sequence = ck.Sequence;
pub const parseSequence = ck.parseSequence;
pub const parseSequenceIn = ck.parseSequenceIn;
pub const legacyDeliverable = ck.legacyDeliverable;
pub const legacyByte = ck.legacyByte;

// ------------------------------------------------------------------- binds

pub const Bind = ck.Bind;
pub const BindSpec = ck.BindSpec;
pub const Target = ck.Target;
pub const Source = ck.Source;
pub const How = ck.How;
pub const Level = ck.Level;
pub const LevelSpec = ck.LevelSpec;
pub const Keymap = ck.Keymap;
pub const Router = ck.Router;
pub const Next = ck.Next;
pub const Problem = ck.Problem;
pub const Settings = ck.Settings;
pub const Active = ck.Active;
pub const Failure = ck.Failure;
pub const ParseResult = ck.ParseResult;
pub const validName = ck.validName;
pub const tagsFromJson = ck.tagsFromJson;
pub const placeholders = ck.placeholders;
pub const placeholder = ck.placeholder;
pub const isTicket = ck.isTicket;
/// `{ticket}`, minted per keypress by the screen.
pub const ticket = ck.placeholders[@backingInt(ck.Placeholder.ticket)];

/// `{pane?}`, `{workspace?}`, `{session?}` or `--flag={x?}`: an optional
/// placeholder, dropped when the screen has no value for it.
pub const optional = ck.optional;

/// Fills the placeholders of a bind's argv or verb args from the screen's
/// values. `{ticket}` stays for the screen to mint (`ticket` is set); a
/// required placeholder without a value refuses the bind (`missing`).
pub const Fill = struct {
    /// `{pane}`, `{workspace}`, `{session}`; null when unknown.
    values: [3]?[]const u8,
    ticket: bool = false,
    missing: ?usize = null,

    const Arg = union(enum) { keep: []const u8, drop, missing: usize };

    fn one(self: *Fill, a: std.mem.Allocator, text: []const u8) !Arg {
        if (placeholder(text)) |i| {
            if (isTicket(i)) {
                self.ticket = true;
                return .{ .keep = text };
            }
            return if (self.values[i]) |v| .{ .keep = v } else .{ .missing = i };
        }
        const o = optional(text) orelse return .{ .keep = text };
        const v = self.values[o.which] orelse return .drop;
        if (o.flag.len == 0) return .{ .keep = v };
        return .{ .keep = try std.mem.concat(a, u8, &.{ o.flag, v }) };
    }

    /// The argv filled, in `a`; null when a required value is missing.
    pub fn argv(self: *Fill, a: std.mem.Allocator, in: []const []const u8) !?[]const []const u8 {
        var out: std.ArrayList([]const u8) = try .initCapacity(a, in.len);
        for (in) |x| switch (try self.one(a, x)) {
            .keep => |s| out.appendAssumeCapacity(s),
            .drop => {},
            .missing => |i| {
                self.missing = i;
                return null;
            },
        };
        return out.items;
    }

    /// Verb args filled, in `a` (an arena); null when a required value is
    /// missing. Strings in arrays are filled as argv elements are.
    pub fn value(self: *Fill, a: std.mem.Allocator, v: Value) !?Value {
        return switch (try self.inner(a, v)) {
            .keep => |x| x,
            .drop => v,
            .missing => null,
        };
    }

    const Inner = union(enum) { keep: Value, drop, missing };

    fn inner(self: *Fill, a: std.mem.Allocator, v: Value) !Inner {
        switch (v) {
            .string => |s| return switch (try self.one(a, s)) {
                .keep => |x| .{ .keep = .{ .string = x } },
                .drop => .drop,
                .missing => |i| {
                    self.missing = i;
                    return .missing;
                },
            },
            .array => |arr| {
                var out: std.json.Array = .init(a);
                for (arr.items) |x| switch (try self.inner(a, x)) {
                    .keep => |y| try out.append(y),
                    .drop => {},
                    .missing => return .missing,
                };
                return .{ .keep = .{ .array = out } };
            },
            .object => |o| {
                var out: std.json.ObjectMap = .empty;
                var it = o.iterator();
                while (it.next()) |e| switch (try self.inner(a, e.value_ptr.*)) {
                    .keep => |y| try out.put(a, e.key_ptr.*, y),
                    .drop => {},
                    .missing => return .missing,
                };
                return .{ .keep = .{ .object = out } };
            },
            else => return .{ .keep = v },
        }
    }
};

pub const root = ck.root;
pub const main = ck.main;
/// The map `resize` mode keeps open.
pub const resize_map = "resize";
/// The map lock mode keeps open: every key goes to the pane but its binds.
pub const lock_map = "lock";
pub const esc_key = parseChord("escape").?;

/// What a key does while a focused popup waits for one (`keys.hint`
/// `capture`).
pub const CaptureKey = enum {
    /// The popup gets it, whatever the screen binds; the wait ends.
    take,
    /// `esc`: the wait ends, and the key goes on as usual.
    cancel,
    /// The screen keeps it and the wait goes on: the keys that lock, unlock
    /// or quit are never captured, so a popup cannot swallow them.
    screen,
};

/// What `ch`, typed at the root with nothing pending, does while a popup
/// waits for a key. Lock mode never captures, so this is only asked
/// outside it.
pub fn captureKey(km: *const Keymap, ch: Chord, active: ?Active) CaptureKey {
    if (ch.eql(esc_key)) return .cancel;
    switch (km.lookup(root, &.{ch}, active)) {
        .exact => |b| switch (b.target) {
            .map => |m| if (eq(u8, m.name, lock_map) or m.how == .pass) return .screen,
            .do => |d| if (eq(u8, d.name, "quit")) return .screen,
            else => {},
        },
        else => {},
    }
    // The one-key unlocks (`mod+escape`, `ctrl+alt+b`).
    for (km.binds) |b| if (eq(u8, b.map, lock_map) and
        b.seq.len == 1 and
        b.seq.keys[0].eql(ch)) return .screen;
    return .take;
}

// ---------------------------------------------------------------- commands

/// Local viewport and presentation actions of the screen.
pub const Local = enum {
    detach,
    /// `h j k l` and the arrows move by direction.
    focus_left,
    focus_down,
    focus_up,
    focus_right,
    focus_next,
    focus_prev,
    workspace_next,
    workspace_prev,
    /// The workspace this screen showed before the current one.
    workspace_last,
    /// Rename the current workspace: the workspace picker's rename line.
    rename_workspace,
    /// The n-th workspace of the session, in ID order.
    workspace_1,
    workspace_2,
    workspace_3,
    workspace_4,
    workspace_5,
    workspace_6,
    workspace_7,
    workspace_8,
    workspace_9,
    scroll_line_up,
    scroll_line_down,
    scroll_page_up,
    scroll_page_down,
    scroll_bottom,
    /// `{` / `}` put the previous / next OSC 133 A prompt row at the top.
    scroll_prev_command,
    scroll_next_command,
    /// Send the leader key itself to the focused pane.
    send_leader,
    command_prompt,
    /// Pick a workspace of the attached session; this screen only.
    workspace_picker,
    /// Pick a session to switch to: every screen of the session moves
    /// (`alt+enter` in the list: this screen only).
    session_picker,
    /// Rename the current session in the rename box.
    rename_session,
    /// Close the current session; one with panes asks first.
    close_session,
    /// A new session with a shell; this screen switches to it.
    new_session,
    /// The same, after a box asks for the session's name and the
    /// shell's working directory.
    new_session_options,
    /// List the keys, by opening the leader popup now.
    all_keys,
    /// On the newest toast: open it (focus the pane it is about), dismiss
    /// it, or invoke its first to fourth action.
    notify_open,
    notify_dismiss,
    notify_act_1,
    notify_act_2,
    notify_act_3,
    notify_act_4,
    clear_selection,
    /// vim-style keyboard selection over the focused pane's rows.
    copy_mode,
    /// This screen only; never resizes anyone's panes.
    zoom,
    /// Focus the next pane that needs attention, in any session.
    focus_attention,
    /// Pass every key to the pane until the unlock key (`mod+escape`, or
    /// the leader then `Q`).
    lock,
    /// Stop the server (`server.stop`); asks first while panes run.
    quit,
    /// Leave `normal` for `insert`: every key goes to the pane but the
    /// prefix and the global keys.
    insert,
    /// Normal mode: the map kept open, its keys run without the prefix.
    normal_mode,
    /// Swap the focused tiled pane with its neighbour in that direction.
    swap_left,
    swap_down,
    swap_up,
    swap_right,
    /// Switch to the next / previous session, in ID order: every screen
    /// of the session moves, each to the workspace it showed there last.
    session_next,
    session_prev,
    /// The same, for this screen only.
    session_next_here,
    session_prev_here,
    /// Show or hide the float layer on this screen only.
    toggle_floats,
    /// Cycle focus among the visible floats and popups.
    focus_float,
    /// Close the focused popup.
    dismiss_popup,
    /// Move the focused pane to the workspace the next / previous screen
    /// of the session shows (screen order: `screens.order`, then attach
    /// order); focus stays on this screen.
    pane_to_next_screen,
    pane_to_prev_screen,
    /// Exchange workspaces with the next screen of the session.
    swap_screens,
    /// Open or close the session's left / right drawer on this screen
    /// (`drawer.toggle`); with no drawer on that side, start this screen's
    /// shell there, opened here (`drawer.set`).
    toggle_left_drawer,
    toggle_right_drawer,
    /// Turn the gaps between and around tiles off, or on again, on every
    /// screen (`config.set` of `layout.gaps.enabled`).
    toggle_gaps,
    /// Open one of the built-in popups, or close it when it shows here:
    /// what the bind that opens it does (`Shortcut`).
    open_palette,
    open_launchpad,
    open_notifications,
    open_settings,
    /// Keep the resize map open, as its bind does.
    resize_mode,

    /// What a bind of this action's own key looks like, for the actions
    /// whose keys are popup and map binds rather than the action's name.
    pub fn shortcut(self: Local) ?Shortcut {
        return switch (self) {
            .open_palette => .{ .popup = "venomx.palette" },
            .open_launchpad => .{ .popup = "venomx.launchpad" },
            .open_notifications => .{ .popup = "venomx.notify" },
            .open_settings => .{ .popup = "venomx.settings" },
            .resize_mode => .{ .map = resize_map },
            else => null,
        };
    }
};

/// A bind known by what it opens: a `pane.popup` of a float preset, or a
/// map. A desktop's registered bind is never one: it runs for its owner.
pub const Shortcut = union(enum) {
    popup: []const u8,
    map: []const u8,

    pub fn is(self: Shortcut, b: *const Bind) bool {
        if (b.source == .registered) return false;
        return switch (self) {
            .popup => |preset| b.target == .do and
                eq(u8, b.target.do.name, "pane.popup") and
                eq(u8, json.str(b.target.do.args, "preset") orelse "", preset),
            .map => |name| b.target == .map and eq(u8, b.target.map.name, name),
        };
    }
};

/// Built-in product mutations. Each names a schema verb, checked at compile
/// time, and is sent with the screen's own authorization.
pub const Verb = enum {
    split_right,
    split_down,
    new_workspace,
    close_pane,
    /// `pane.resize` moves a shared split divider one cell.
    resize_left,
    resize_down,
    resize_up,
    resize_right,
    /// Resize mode: the same divider move, said of the focused pane
    /// (`narrower` moves whichever side of it has the split), by one cell
    /// or by five.
    resize_narrower,
    resize_wider,
    resize_taller,
    resize_shorter,
    resize_narrower_5,
    resize_wider_5,
    resize_taller_5,
    resize_shorter_5,
    /// `workspace.even`: every split of the workspace back to equal shares.
    even_out,
    /// `pane.place` floats the focused tiled pane, or tiles
    /// the focused float back into its workspace.
    toggle_pane_float,
    /// `workspace.remove` on the current workspace.
    close_workspace,
    /// `pane.float`: a new shell in a float of the current workspace.
    new_float,
    /// `pane.move`: the focused pane to the workspace numbered `args.workspace`.
    pane_to_workspace,
    /// `screen.show`: the workspace numbered `args.workspace` on this screen.
    workspace_here,
    /// `pane.open`: a shell after the last tiled pane, where the focused one is.
    open_terminal,
    /// `pane.flip`: the focused pane's split between side by side and stacked.
    pane_flip,
    /// `pane.stash`: the focused tile or float leaves the workspace and runs on.
    minimize_pane,
    /// `pane.show`: the pane of the workspace minimized last, or
    /// `args.pane`, back in its place with the focus.
    restore_pane,

    pub fn wire(self: Verb) []const u8 {
        return switch (self) {
            .split_right, .split_down => "pane.split",
            .new_workspace => "workspace.create",
            .close_pane => "pane.kill",
            .resize_left, .resize_down, .resize_up, .resize_right => "pane.resize",
            .resize_narrower, .resize_wider, .resize_taller, .resize_shorter => "pane.resize",
            .resize_narrower_5,
            .resize_wider_5,
            .resize_taller_5,
            .resize_shorter_5,
            => "pane.resize",
            .even_out => "workspace.even",
            .toggle_pane_float => "pane.place",
            .close_workspace => "workspace.remove",
            .new_float => "pane.float",
            .pane_to_workspace => "pane.move",
            .workspace_here => "screen.show",
            .open_terminal => "pane.open",
            .pane_flip => "pane.flip",
            .minimize_pane => "pane.stash",
            .restore_pane => "pane.show",
        };
    }

    /// A resize verb said of the focused pane: its axis, whether it grows the
    /// pane, and by how many presses. Null for the other verbs.
    pub fn resizeStep(self: Verb) ?ResizeStep {
        return switch (self) {
            .resize_narrower => .{ .cols = true, .grow = false, .presses = 1 },
            .resize_wider => .{ .cols = true, .grow = true, .presses = 1 },
            .resize_taller => .{ .cols = false, .grow = true, .presses = 1 },
            .resize_shorter => .{ .cols = false, .grow = false, .presses = 1 },
            .resize_narrower_5 => .{ .cols = true, .grow = false, .presses = 5 },
            .resize_wider_5 => .{ .cols = true, .grow = true, .presses = 5 },
            .resize_taller_5 => .{ .cols = false, .grow = true, .presses = 5 },
            .resize_shorter_5 => .{ .cols = false, .grow = false, .presses = 5 },
            else => null,
        };
    }
};

pub const ResizeStep = struct { cols: bool, grow: bool, presses: u8 };

comptime {
    for (std.enums.values(Verb)) |v| {
        if (!verb_names.known(v.wire()))
            @compileError("binding names an undeclared verb: " ++ v.wire());
    }
}

pub const Command = union(enum) { local: Local, verb: Verb, tagged: Tagged };

/// A local action aimed at panes by tags rather than by position:
/// `focus --when k=v` focuses the first pane of the session with those
/// tags (showing it if stashed); `stash-toggle --when k=v` stashes the
/// matching tiled panes and floats, or shows them when all are stashed. Several
/// pairs, comma-separated or in more `--when` flags, must all match.
pub const TagVerb = enum { focus, stash_toggle };
/// A handle on interned command text, so the command stays a plain value
/// and its name lives as long as the process.
pub const Tagged = struct { slot: u8 };
pub const TagAction = struct { verb: TagVerb, when: []const ct.Tag };
const max_tagged = 64;
const max_tagged_text = 192;

const TaggedSlot = struct {
    verb: TagVerb,
    text: [max_tagged_text]u8,
    len: u8,
    tags: [ct.max_tags]ct.Tag,
    ntags: u8,
};

var tagged_slots: [max_tagged]TaggedSlot = undefined;
var tagged_count: usize = 0;
var tagged_lock: std.atomic.Value(bool) = .init(false);

fn tagVerbName(v: TagVerb) []const u8 {
    return switch (v) {
        inline else => |t| kebab(@tagName(t)),
    };
}

/// `focus --when k=v[,k=v]...`, in canonical form, interned; null when
/// it is not one, or the table of distinct actions is full.
fn parseTagged(name: []const u8) ?Tagged {
    var it = std.mem.tokenizeScalar(u8, name, ' ');
    const head = it.next() orelse return null;
    const verb: TagVerb = for (std.enums.values(TagVerb)) |v| {
        if (eq(u8, head, tagVerbName(v))) break v;
    } else return null;

    var slot: TaggedSlot = .{
        .verb = verb,
        .text = undefined,
        .len = 0,
        .tags = undefined,
        .ntags = 0,
    };

    var w: std.Io.Writer = .fixed(&slot.text);
    w.print("{s} --when ", .{head}) catch return null;
    while (it.next()) |flag| {
        if (!eq(u8, flag, "--when")) return null;
        var pairs = std.mem.splitScalar(u8, it.next() orelse return null, ',');
        while (pairs.next()) |pair| {
            const at = std.mem.indexOfScalar(u8, pair, '=') orelse return null;
            const key, const value = .{ pair[0..at], pair[at + 1 ..] };
            if (!ct.validKey(key) or !ct.validValue(value) or slot.ntags == slot.tags.len)
                return null;
            w.print(
                "{s}{s}={s}",
                .{ if (slot.ntags > 0) "," else "", key, value },
            ) catch return null;
            slot.ntags += 1;
        }
    }

    if (slot.ntags == 0) return null;
    slot.len = @intCast(w.end);
    while (tagged_lock.swap(true, .acquire)) {}
    defer tagged_lock.store(false, .release);
    for (tagged_slots[0..tagged_count], 0..) |*x, i| if (eq(
        u8,
        x.text[0..x.len],
        slot.text[0..slot.len],
    )) return .{ .slot = @intCast(i) };

    if (tagged_count == max_tagged) return null;
    const i = tagged_count;
    tagged_slots[i] = slot;
    // The tags are slices of the slot's own text, which never moves.
    const x = &tagged_slots[i];
    var pairs = std.mem.splitScalar(
        u8,
        x.text[std.mem.indexOf(u8, x.text[0..x.len], "--when ").? + "--when ".len .. x.len],
        ',',
    );

    var n: usize = 0;
    while (pairs.next()) |pair| : (n += 1) {
        const at = std.mem.indexOfScalar(u8, pair, '=').?;
        x.tags[n] = .{ .key = pair[0..at], .value = pair[at + 1 ..] };
    }

    tagged_count += 1;
    return .{ .slot = @intCast(i) };
}

pub fn tagAction(t: Tagged) TagAction {
    const x = &tagged_slots[t.slot];
    return .{ .verb = x.verb, .when = x.tags[0..x.ntags] };
}

/// One name per command, shared by bindings, `.local` targets and the `:`
/// command prompt.
pub fn commandName(c: Command) []const u8 {
    return switch (c) {
        .local => |l| switch (l) {
            inline else => |t| kebab(@tagName(t)),
        },
        .verb => |v| switch (v) {
            inline else => |t| kebab(@tagName(t)),
        },
        .tagged => |t| tagged_slots[t.slot].text[0..tagged_slots[t.slot].len],
    };
}

fn kebab(comptime tag: []const u8) []const u8 {
    const name = comptime blk: {
        var out: [tag.len]u8 = undefined;
        for (tag, 0..) |ch, i| out[i] = if (ch == '_') '-' else ch;
        break :blk out;
    };
    return &name;
}

pub fn parseCommand(name: []const u8) ?Command {
    inline for (comptime std.enums.values(Local)) |v| if (eq(
        u8,
        name,
        commandName(.{ .local = v }),
    )) return .{ .local = v };
    inline for (comptime std.enums.values(Verb)) |v| if (eq(
        u8,
        name,
        commandName(.{ .verb = v }),
    )) return .{ .verb = v };
    if (parseTagged(name)) |t| return .{ .tagged = t };
    return null;
}

// ----------------------------------------------------------------- actions

/// A `do` name venomx knows: a command of the screen, `focus` or
/// `stash-toggle` (with `args.when`), or a venomx verb (a name with a dot).
pub fn knownAction(name: []const u8) bool {
    if (std.mem.indexOfScalar(u8, name, '.') != null) return verb_names.known(name);
    if (parseCommand(name) != null) return true;
    for (std.enums.values(TagVerb)) |v| if (eq(u8, name, tagVerbName(v))) return true;
    return false;
}

/// The screen command a `do` target runs; null for a verb (a name with a
/// dot) or an unknown name. `focus` and `stash-toggle` take their tags from
/// `args.when`, an object of strings (`{"app": "tasks"}`).
pub fn commandOf(d: Target.Do) ?Command {
    if (d.isVerb()) return null;
    if (parseCommand(d.name)) |c| return c;
    const args = d.args orelse return null;
    if (args != .object) return null;
    const when = args.object.get("when") orelse return null;
    if (when != .object or when.object.count() == 0) return null;
    var buf: [max_tagged_text]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    w.print("{s} --when ", .{d.name}) catch return null;
    var it = when.object.iterator();
    var first = true;
    while (it.next()) |e| {
        if (e.value_ptr.* != .string) return null;
        w.print(
            "{s}{s}={s}",
            .{ if (first) "" else ",", e.key_ptr.*, e.value_ptr.string },
        ) catch return null;
        first = false;
    }
    return parseCommand(buf[0..w.end]);
}

/// The which-key menu's columns, in display order. A built-in bind's
/// `section` is one of these names; a bind with another section gets a
/// column of that name; one without, its level's label.
pub const Section = enum {
    move,
    panes,
    go,
    system,

    pub fn of(c: Command) Section {
        return switch (c) {
            .local => |l| switch (l) {
                .focus_left,
                .focus_down,
                .focus_up,
                .focus_right,
                .focus_next,
                .focus_prev,
                .focus_attention,
                => .move,
                .pane_to_next_screen, .pane_to_prev_screen, .swap_screens => .move,
                .swap_left, .swap_down, .swap_up, .swap_right => .move,
                .workspace_1,
                .workspace_2,
                .workspace_3,
                .workspace_4,
                .workspace_5,
                .workspace_6,
                .workspace_7,
                .workspace_8,
                .workspace_9,
                .workspace_last,
                => .move,
                .zoom,
                .toggle_floats,
                .focus_float,
                .dismiss_popup,
                .toggle_left_drawer,
                .toggle_right_drawer,
                .toggle_gaps,
                .resize_mode,
                .copy_mode,
                .clear_selection,
                => .panes,
                .scroll_line_up,
                .scroll_line_down,
                .scroll_page_up,
                .scroll_page_down,
                .scroll_bottom,
                .scroll_prev_command,
                .scroll_next_command,
                => .panes,
                .workspace_next,
                .workspace_prev,
                .workspace_picker,
                .rename_workspace,
                .session_picker,
                .rename_session,
                .close_session,
                .new_session,
                .new_session_options,
                .session_next,
                .session_prev,
                .session_next_here,
                .session_prev_here,
                => .go,
                .notify_open,
                .notify_dismiss,
                .notify_act_1,
                .notify_act_2,
                .notify_act_3,
                .notify_act_4,
                => .go,
                .send_leader,
                .command_prompt,
                .open_palette,
                .open_launchpad,
                .open_notifications,
                .open_settings,
                .all_keys,
                .lock,
                .quit,
                .insert,
                .normal_mode,
                .detach,
                => .system,
            },
            .verb => |v| switch (v) {
                .split_right,
                .split_down,
                .close_pane,
                .resize_left,
                .resize_down,
                .resize_up,
                .resize_right,
                => .panes,
                .resize_narrower,
                .resize_wider,
                .resize_taller,
                .resize_shorter,
                .even_out,
                .pane_flip,
                => .panes,
                .resize_narrower_5, .resize_wider_5, .resize_taller_5, .resize_shorter_5 => .panes,
                .toggle_pane_float, .new_float, .open_terminal => .panes,
                .minimize_pane, .restore_pane => .panes,
                .new_workspace, .close_workspace => .go,
                .pane_to_workspace, .workspace_here => .move,
            },
            .tagged => .system,
        };
    }
};

// ----------------------------------------------------------------- builtin

/// The built-in binds, written as the `keys` config is: `root` holds the
/// defaults, direct `mod` binds that work anywhere; `maps.resize` resize
/// mode and `maps.lock` the keys that end lock mode. There is no `main`:
/// a user who sets a leader writes the binds it opens. Labelled for the which-key menu
/// and the key line (`:` takes the action names). Sections come from the
/// action (`Section.of`) unless a bind names one. A config bind of the same
/// keys in the same map replaces one. A shifted digit is bound as both
/// spellings: Kitty input matches `alt+shift+1` on any layout (the router
/// tries the `shift+` spelling first); legacy input sends only the typed
/// character, so `alt+!` .. `alt+(` are legacy aliases that assume a US
/// layout. `alt+<` / `alt+>` are bound as their US keys too.
/// `root` starts with the binds the key line should keep when it is short.
pub const builtin_json =
    \\{
    \\  "root": {
    \\    "mod+t": { "do": "open-terminal", "label": "terminal" },
    \\    "mod+p": { "do": "pane.popup", "label": "palette", "short": "palette", "section": "system",
    \\      "args": { "preset": "venomx.palette", "program": "{venomx}", "on_exit": "keep_failed",
    \\        "argv": ["venomx", "palette", "--near={pane?}"],
    \\        "grants": [{ "right": "read", "scope": "server:root" }, { "right": "read", "scope": "keys:root" },
    \\          { "right": "write", "scope": "self" }, { "right": "write", "scope": "screen:{popup_screen}" },
    \\          { "right": "write", "scope": "session:{popup_session}" }] } },
    \\    "mod+d": { "do": "pane.popup", "label": "launchpad", "short": "launchpad", "section": "system",
    \\      "args": { "preset": "venomx.launchpad", "program": "{venomx}", "on_exit": "keep_failed",
    \\        "argv": ["venomx", "launchpad", "--near={pane?}"],
    \\        "grants": [{ "right": "read", "scope": "config:launchpad" }, { "right": "read", "scope": "server:root" },
    \\          { "right": "spawn", "scope": "session:{popup_session}" }, { "right": "write", "scope": "self" },
    \\          { "right": "write", "scope": "screen:{popup_screen}" }, { "right": "write", "scope": "session:{popup_session}" }] } },
    \\    "mod+q": { "do": "close-pane", "label": "close pane" },
    \\    "mod+/": { "do": "all-keys", "label": "every key" },
    \\    "mod+h": { "do": "focus-left", "label": "focus" },
    \\    "mod+j": { "do": "focus-down", "label": "focus" },
    \\    "mod+k": { "do": "focus-up", "label": "focus" },
    \\    "mod+l": { "do": "focus-right", "label": "focus" },
    \\    "mod+H": { "do": "swap-left", "label": "swap" },
    \\    "mod+J": { "do": "swap-down", "label": "swap" },
    \\    "mod+K": { "do": "swap-up", "label": "swap" },
    \\    "mod+L": { "do": "swap-right", "label": "swap" },
    \\    "mod+left": { "do": "focus-left", "label": "focus" },
    \\    "mod+down": { "do": "focus-down", "label": "focus" },
    \\    "mod+up": { "do": "focus-up", "label": "focus" },
    \\    "mod+right": { "do": "focus-right", "label": "focus" },
    \\    "mod+shift+left": { "do": "swap-left", "label": "swap" },
    \\    "mod+shift+down": { "do": "swap-down", "label": "swap" },
    \\    "mod+shift+up": { "do": "swap-up", "label": "swap" },
    \\    "mod+shift+right": { "do": "swap-right", "label": "swap" },
    \\    "mod+1": { "do": "workspace-1", "label": "workspace n" },
    \\    "mod+2": { "do": "workspace-2", "label": "workspace n" },
    \\    "mod+3": { "do": "workspace-3", "label": "workspace n" },
    \\    "mod+4": { "do": "workspace-4", "label": "workspace n" },
    \\    "mod+5": { "do": "workspace-5", "label": "workspace n" },
    \\    "mod+6": { "do": "workspace-6", "label": "workspace n" },
    \\    "mod+7": { "do": "workspace-7", "label": "workspace n" },
    \\    "mod+8": { "do": "workspace-8", "label": "workspace n" },
    \\    "mod+9": { "do": "workspace-9", "label": "workspace n" },
    \\    "mod+shift+1": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 1 } },
    \\    "mod+shift+2": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 2 } },
    \\    "mod+shift+3": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 3 } },
    \\    "mod+shift+4": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 4 } },
    \\    "mod+shift+5": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 5 } },
    \\    "mod+shift+6": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 6 } },
    \\    "mod+shift+7": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 7 } },
    \\    "mod+shift+8": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 8 } },
    \\    "mod+shift+9": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 9 } },
    \\    "mod+!": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 1 } },
    \\    "mod+@": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 2 } },
    \\    "mod+#": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 3 } },
    \\    "mod+$": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 4 } },
    \\    "mod+%": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 5 } },
    \\    "mod+^": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 6 } },
    \\    "mod+&": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 7 } },
    \\    "mod+*": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 8 } },
    \\    "mod+(": { "do": "pane-to-workspace", "label": "move to workspace n", "args": { "workspace": 9 } },
    \\    "mod+`": { "do": "workspace-last", "label": "last workspace" },
    \\    "mod+a": { "do": "focus-attention", "label": "next attention" },
    \\    "mod+<": { "do": "pane-to-prev-screen", "label": "pane to previous screen" },
    \\    "mod+>": { "do": "pane-to-next-screen", "label": "pane to next screen" },
    \\    "mod+shift+,": { "do": "pane-to-prev-screen", "label": "pane to previous screen" },
    \\    "mod+shift+.": { "do": "pane-to-next-screen", "label": "pane to next screen" },
    \\    "mod+\\": { "do": "split-right", "label": "split right" },
    \\    "mod+-": { "do": "split-down", "label": "split down" },
    \\    "mod+z": { "do": "zoom", "label": "zoom" },
    \\    "mod+m": { "do": "minimize-pane", "label": "minimize" },
    \\    "mod+M": { "do": "restore-pane", "label": "restore minimized" },
    \\    "mod+v": { "do": "toggle-pane-float", "label": "float or tile" },
    \\    "mod+V": { "do": "toggle-floats", "label": "show or hide floats" },
    \\    "mod+o": { "do": "focus-float", "label": "next float" },
    \\    "mod+T": { "do": "new-float", "label": "float shell" },
    \\    "mod+r": { "do": "map resize", "label": "resize", "section": "panes" },
    \\    "mod+y": { "do": "copy-mode", "label": "copy mode" },
    \\    "mod+page_up": { "do": "scroll-page-up", "label": "page up" },
    \\    "mod+page_down": { "do": "scroll-page-down", "label": "page down" },
    \\    "mod+w w": { "do": "workspace-picker", "label": "workspaces" },
    \\    "mod+w r": { "do": "rename-workspace", "label": "rename workspace" },
    \\    "mod+w n": { "do": "new-workspace", "label": "new workspace" },
    \\    "mod+w x": { "do": "close-workspace", "label": "close workspace" },
    \\    "mod+w s": { "do": "swap-screens", "label": "swap with next screen" },
    \\    "mod+w 1": { "do": "workspace-here", "label": "bring workspace n here", "args": { "workspace": 1 } },
    \\    "mod+w 2": { "do": "workspace-here", "label": "bring workspace n here", "args": { "workspace": 2 } },
    \\    "mod+w 3": { "do": "workspace-here", "label": "bring workspace n here", "args": { "workspace": 3 } },
    \\    "mod+w 4": { "do": "workspace-here", "label": "bring workspace n here", "args": { "workspace": 4 } },
    \\    "mod+w 5": { "do": "workspace-here", "label": "bring workspace n here", "args": { "workspace": 5 } },
    \\    "mod+w 6": { "do": "workspace-here", "label": "bring workspace n here", "args": { "workspace": 6 } },
    \\    "mod+w 7": { "do": "workspace-here", "label": "bring workspace n here", "args": { "workspace": 7 } },
    \\    "mod+w 8": { "do": "workspace-here", "label": "bring workspace n here", "args": { "workspace": 8 } },
    \\    "mod+w 9": { "do": "workspace-here", "label": "bring workspace n here", "args": { "workspace": 9 } },
    \\    "mod+s s": { "do": "session-picker", "label": "sessions" },
    \\    "mod+s r": { "do": "rename-session", "label": "rename session" },
    \\    "mod+s n": { "do": "new-session", "label": "new session" },
    \\    "mod+s N": { "do": "new-session-options", "label": "new session with options" },
    \\    "mod+s x": { "do": "close-session", "label": "close session" },
    \\    "mod+s d": { "do": "detach", "label": "detach" },
    \\    "mod+e h": { "do": "toggle-left-drawer", "label": "left drawer" },
    \\    "mod+e left": { "do": "toggle-left-drawer", "label": "left drawer" },
    \\    "mod+e l": { "do": "toggle-right-drawer", "label": "right drawer" },
    \\    "mod+e right": { "do": "toggle-right-drawer", "label": "right drawer" },
    \\    "mod+;": { "do": "command-prompt", "label": "command" },
    \\    "mod+D": { "do": "detach", "label": "detach" },
    \\    "mod+Q": { "do": "quit", "label": "quit" },
    \\    "mod+escape": { "do": "map lock pass", "label": "lock", "section": "system" },
    \\    "mod+n": { "do": "pane.popup", "label": "notifications", "section": "system",
    \\      "args": { "scope": "global", "preset": "venomx.notify", "program": "{venomx}",
    \\        "on_exit": "keep_failed", "argv": ["venomx", "notify", "center"],
    \\        "grants": [{ "right": "read", "scope": "server:root" }, { "right": "write", "scope": "notify:root" },
    \\          { "right": "write", "scope": "self" }, { "right": "write", "scope": "screen:{popup_screen}" }] } },
    \\    "mod+,": { "do": "pane.popup", "label": "settings", "section": "system",
    \\      "args": { "scope": "global", "preset": "venomx.settings", "program": "{venomx}",
    \\        "on_exit": "keep_failed", "argv": ["venomx", "settings"],
    \\        "grants": [{ "right": "admin", "scope": "config:root" }, { "right": "read", "scope": "keys:root" },
    \\          { "right": "write", "scope": "self" }] } }
    \\  },
    \\  "maps": {
    \\    "resize": {
    \\      "h": { "do": "resize-narrower", "label": "narrower" },
    \\      "left": { "do": "resize-narrower", "label": "narrower" },
    \\      "l": { "do": "resize-wider", "label": "wider" },
    \\      "right": { "do": "resize-wider", "label": "wider" },
    \\      "j": { "do": "resize-taller", "label": "taller" },
    \\      "down": { "do": "resize-taller", "label": "taller" },
    \\      "k": { "do": "resize-shorter", "label": "shorter" },
    \\      "up": { "do": "resize-shorter", "label": "shorter" },
    \\      "H": { "do": "resize-narrower-5", "label": "narrower by 5" },
    \\      "L": { "do": "resize-wider-5", "label": "wider by 5" },
    \\      "J": { "do": "resize-taller-5", "label": "taller by 5" },
    \\      "K": { "do": "resize-shorter-5", "label": "shorter by 5" },
    \\      "=": { "do": "even-out", "label": "even out" },
    \\      "f": { "do": "pane-flip", "label": "flip split" },
    \\      "g": { "do": "toggle-gaps", "label": "gaps on or off" },
    \\      "tab": { "do": "focus-next", "label": "next pane" },
    \\      "enter": { "do": "map root", "label": "done", "section": "panes" }
    \\    },
    \\    "lock": {
    \\      "ctrl+alt+b": { "do": "map root", "label": "unlock" },
    \\      "mod+escape": { "do": "map root", "label": "unlock" },
    \\      "leader Q": { "do": "map root", "label": "unlock" }
    \\    }
    \\  },
    \\  "labels": {
    \\    "root": { "mod+w": "workspaces", "mod+s": "sessions", "mod+e": "drawers" }
    \\  }
    \\}
;

/// The menu column of each built-in level: map, keys, section.
const builtin_level_sections = [_][3][]const u8{
    .{ root, "mod+w", "go" }, .{ root, "mod+s", "go" }, .{ root, "mod+e", "panes" },
};

fn sectionOf(t: Target) ?[]const u8 {
    if (t != .do) return null;
    const c = parseCommand(t.do.name) orelse return null;
    return @tagName(Section.of(c));
}

/// A raw attach reads host bytes, not keys: `ESC` then `next` is the legacy
/// form of `alt+<next>`. True when that chord is a one-key `root` bind of
/// `detach` (`alt+D` by default), so a raw attach with no leader can still
/// detach. `ESC [` and `ESC O` start other keys' sequences and never match.
pub fn rawDetach(km: *const Keymap, next: u8) bool {
    if (next < 0x20 or next > 0x7e or next == '[' or next == 'O') return false;
    return detachBind(km, .{ .cp = next, .mods = .{ .alt = true } });
}

/// The same for a pane program that turned the Kitty keyboard protocol on:
/// the host then sends `alt+D` as `CSI 100;4u` (`CSI 100:68;4u` with
/// alternate keys, `CSI 100;4:1u` with event types). True when `bytes`
/// starts with a press of a one-key `root` bind of `detach` in that form;
/// the caps and num lock bits are ignored.
pub fn rawKittyDetach(km: *const Keymap, bytes: []const u8) bool {
    if (bytes.len < 4 or bytes[0] != 0x1b or bytes[1] != '[') return false;
    const end = for (bytes[2..], 2..) |c, i| {
        if (c == 'u') break i;
        if (!std.ascii.isDigit(c) and c != ':' and c != ';') return false;
    } else return false;
    var fields = std.mem.splitScalar(u8, bytes[2..end], ';');
    var key = std.mem.splitScalar(u8, fields.first(), ':');
    const cp = std.fmt.parseInt(u21, key.first(), 10) catch return false;
    const alt = key.next() orelse "";
    const shifted: ?u21 = if (alt.len == 0)
        null
    else
        std.fmt.parseInt(u21, alt, 10) catch return false;
    var mod_field = std.mem.splitScalar(u8, fields.next() orelse return false, ':');
    const encoded = std.fmt.parseInt(u16, mod_field.first(), 10) catch return false;
    if (mod_field.next()) |event| if (!eq(u8, event, "1")) return false;
    if (encoded == 0) return false;
    const bits = (encoded - 1) & ~@as(u16, 64 | 128);
    if (bits > 15) return false;
    const mods: Mods = .{
        .shift = (bits & 1) != 0,
        .alt = (bits & 2) != 0,
        .ctrl = (bits & 4) != 0,
        .super = (bits & 8) != 0,
    };
    if (!mods.alt and !mods.ctrl and !mods.super) return false;
    return detachBind(km, fromKey(cp, mods, shifted, null));
}

fn detachBind(km: *const Keymap, ch: Chord) bool {
    return switch (km.lookup(root, &.{ch}, null)) {
        .exact => |b| b.target == .do and eq(u8, b.target.do.name, "detach"),
        else => false,
    };
}

/// The chord the router gets for a host key: `Router.chordOf`, which tries
/// a shifted key's `shift+` spelling before the character it typed, unless
/// the character's bind is stronger. A bind in the active map beats one in
/// `root`; in one map config beats registered beats built-in. So a config
/// bind of `alt+/` beats the built-in `alt+shift+7` on a German layout
/// (shift+7 types `/`), while between two built-in binds the `shift+`
/// spelling stays first. A digit key that types a symbol unshifted (AZERTY
/// `&` on 1) keeps its digit's `shift+` spelling: its shifted character is
/// the digit, and a bind of `alt+1` is already its unshifted key's.
pub fn chordOf(
    r: *const Router,
    km: *const Keymap,
    active: ?Active,
    cp: u21,
    mods: Mods,
    shifted: ?u21,
    text: ?[]const u8,
    base_layout: ?u21,
) Chord {
    const ch = r.chordOf(km, active, cp, mods, shifted, text, base_layout);
    if (!mods.shift or r.seq.len > 0 or digitSymbol(cp, base_layout)) return ch;
    const typed = fromKey(cp, mods, shifted, text);
    if (ch.eql(typed)) return ch;
    const keyed_rank = bindRank(r, km, active, ch) orelse return ch;
    const typed_rank = bindRank(r, km, active, typed) orelse return ch;
    return if (typed_rank > keyed_rank) typed else ch;
}

/// An ASCII symbol on a digit key, by its Kitty base-layout key.
fn digitSymbol(cp: u21, base_layout: ?u21) bool {
    const base = base_layout orelse return false;
    if (base < '0' or base > '9' or cp >= 0x80) return false;
    return !std.ascii.isAlphanumeric(@intCast(cp));
}

/// How strong the one-key bind of `ch` is where the router looks: the
/// active map, then `root` unless the map passes other keys. Null when
/// unbound or only the start of a sequence.
fn bindRank(r: *const Router, km: *const Keymap, active: ?Active, ch: Chord) ?u8 {
    const one = [_]Chord{ch};
    const map = r.activeMap();
    if (!eq(u8, map, root)) switch (km.lookup(map, &one, active)) {
        .exact => |b| return 3 + @as(u8, @backingInt(b.source)),
        .partial => return null,
        .none => if (r.activeHow() == .pass) return null,
    };
    return switch (km.lookup(root, &one, active)) {
        .exact => |b| @backingInt(b.source),
        else => null,
    };
}

/// The built-in binds and levels for `vars`: the leader's binds and the
/// leader's unlock when a leader is set. Copied into `a` (an arena).
pub fn builtinBinds(
    a: std.mem.Allocator,
    vars: ck.Vars,
    binds: *std.ArrayList(Bind),
    levels: *std.ArrayList(Level),
) !void {
    const builtin = cfg_json.parseValue(
        Config,
        a,
        builtin_json,
        null,
    ) catch |err| return if (err == error.OutOfMemory)
        err
    else
        error.Unexpected;

    const first_bind = binds.items.len;
    const first_level = levels.items.len;
    _ = try configBinds(a, builtin, .{ .source = .builtin, .vars = vars }, binds, levels);
    for (binds.items[first_bind..]) |*b| if (b.section == null) {
        b.section = sectionOf(b.target);
    };

    for (levels.items[first_level..]) |*l| for (builtin_level_sections) |s| if (parseSequenceIn(
        s[1],
        vars,
    )) |seq| if (eq(
        u8,
        l.map,
        s[0],
    ) and
        seq.len == l.seq.len and
        seq.keys[0].eql(l.seq.keys[0]))
    {
        l.section = s[2];
    };

    if (vars.leader != null) for (ck.leader_binds) |spec| {
        var b = (try ck.parseBind(
            a,
            spec,
            .{ .vars = vars, .source = .builtin, .known = knownAction },
        )).ok;
        b.section = "system";
        try binds.append(a, b);
    };
}

var builtin_lock: std.atomic.Value(bool) = .init(false);
var builtin_arena: ?std.heap.ArenaAllocator = null;
var builtin_cache: ?[]const Bind = null;

/// The built-in binds with no leader, parsed once for the process.
pub fn builtinList() []const Bind {
    while (builtin_lock.swap(true, .acquire)) {}
    defer builtin_lock.store(false, .release);
    if (builtin_cache) |c| return c;
    if (builtin_arena == null) builtin_arena = .init(std.heap.page_allocator);
    const a = builtin_arena.?.allocator();
    var binds: std.ArrayList(Bind) = .empty;
    var levels: std.ArrayList(Level) = .empty;
    builtinBinds(a, (Settings{}).vars(), &binds, &levels) catch return &.{};
    builtin_cache = binds.items;
    return binds.items;
}

/// The label of a built-in bind of `name`, for the `:` prompt.
pub fn builtinLabel(name: []const u8) ?[]const u8 {
    for (builtinList()) |b| if (b.target == .do and eq(u8, b.target.do.name, name)) return b.label;
    return null;
}

// ------------------------------------------------------------------ config

/// `keys.app.<id>`: what one program, by its app id (the pane's `app`
/// tag), keeps of the root binds, and which of its own keys the key line
/// and the menu name.
pub const AppConfig = struct {
    /// Root binds the app gets as typed while it has focus: one key each.
    pass: []const []const u8 = &.{},
    /// The app's own keys and their labels: shown, never bound.
    hints: cfg.StringMap = .{},
};

/// A `pass` entry: one key, or null.
fn passKey(text: []const u8, vars: ck.Vars) ?Chord {
    const seq = parseSequenceIn(text, vars) orelse return null;
    return if (seq.len == 1) seq.keys[0] else null;
}

/// One of an app's own keys, named for the key line and the menu: display
/// only, the app reads the key itself. Set by the app (`keys.hint`) or
/// the user (`keys.app.<id>.hints`).
pub const AppHint = struct {
    /// Key text as `chordText` writes it, keys separated by spaces.
    key: []const u8,
    label: []const u8,
    short: ?[]const u8 = null,
};

pub const max_hints = 32;

/// A hint with its key written the way the key line writes keys; null when
/// the key does not parse or a label is not 1-40 bytes. Allocates in `a`.
pub fn appHint(
    a: std.mem.Allocator,
    key: []const u8,
    label: []const u8,
    short: ?[]const u8,
    vars: ck.Vars,
) !?AppHint {
    const seq = parseSequenceIn(key, vars) orelse return null;
    if (!ck.validLabel(label)) return null;
    if (short) |x| if (!ck.validLabel(x)) return null;
    return .{ .key = try seq.text(a), .label = label, .short = short };
}

/// What the config gives one app, as a screen keys by it.
pub const AppKeys = struct {
    app: []const u8,
    pass: []const Chord = &.{},
    hints: []const AppHint = &.{},

    /// Whether `ch` is one of the root keys the app keeps.
    pub fn passes(self: AppKeys, ch: Chord) bool {
        for (self.pass) |x| if (x.eql(ch)) return true;
        return false;
    }
};

/// The entry of `app` in `apps`, or null.
pub fn appKeys(apps: []const AppKeys, app: []const u8) ?AppKeys {
    for (apps) |x| if (eq(u8, x.app, app)) return x;
    return null;
}

/// The config's `keys.app` entries that parse, keys resolved with `vars`.
/// Allocates in `a` (an arena).
pub fn configApps(a: std.mem.Allocator, c: Config) ![]const AppKeys {
    const vars = c.settings().vars();
    var out: std.ArrayList(AppKeys) = .empty;
    for (c.app.entries) |e| {
        if (!validName(e.name)) continue;
        var pass: std.ArrayList(Chord) = .empty;
        for (e.value.pass) |k| if (passKey(k, vars)) |ch| try pass.append(a, ch);
        var hints: std.ArrayList(AppHint) = .empty;
        for (e.value.hints.entries) |h| if (try appHint(
            a,
            h.name,
            h.value,
            null,
            vars,
        )) |x| try hints.append(a, x);
        try out.append(a, .{ .app = e.name, .pass = pass.items, .hints = hints.items });
    }
    return out.items;
}

/// A bind in the `keys` config: an action name (`"zoom"`, a verb such as
/// `"pane.open"` (a name with a dot), `"map resize"`), `false` (unbind: the
/// key reaches the pane), or an object.
pub const ConfigBind = cfg.StringOrObject(struct {
    /// An action or verb name; or `exec`.
    do: ?[]const u8 = null,
    /// A program to run, argv form; or `do`.
    exec: ?[]const []const u8 = null,
    /// The verb's arguments.
    args: ?cfg.RawObject = null,
    label: ?[]const u8 = null,
    /// The key line's shorter label.
    short: ?[]const u8 = null,
    /// The menu column the bind is listed in.
    section: ?[]const u8 = null,
});

/// The `keys` config. A map is an object of binds: key text (`"mod+h"`,
/// `"w n"`) to a `ConfigBind`. Layers merge per bind: a file's bind of some
/// keys replaces a lower file's bind of the same keys in that map.
pub const Config = struct {
    /// The modifiers `mod` stands for in key text (`alt`, `ctrl+alt`, `super`).
    mod: []const u8 = "alt",
    /// A key that opens `main` for one bind; pressed twice it reaches the
    /// pane. None by default.
    leader: ?[]const u8 = null,
    /// How long after a key the which-key menu appears; 0 shows it at once.
    menu_delay_ms: u32 = 600,
    /// How long a sequence or the leader waits for a key; 0 waits forever.
    timeout_ms: u32 = 0,
    /// The map a screen starts in: `root`, or a map it keeps open.
    start: []const u8 = root,
    /// Always on.
    root: cfg.Map(ConfigBind) = .{},
    /// What the leader opens.
    main: cfg.Map(ConfigBind) = .{},
    /// Maps a bind enters (`"map git"`): `resize`, `lock` and your own.
    /// Each map is one value: a file's map replaces a lower file's whole.
    maps: cfg.Map(cfg.RawObject) = .{},
    /// Names for levels of keys, by map: `{"main": {"w": "workspaces"}}`.
    labels: cfg.Map(cfg.StringMap) = .{},
    app: cfg.Map(AppConfig) = .{},
    pub const max_ms = 60000;

    pub fn settings(self: Config) Settings {
        return .{
            .mod = ck.parseMods(self.mod) orelse .{ .alt = true },
            .leader = if (self.leader) |l| parseChord(l) else null,
            .menu_delay_ms = @min(self.menu_delay_ms, max_ms),
            .timeout_ms = @min(self.timeout_ms, max_ms),
        };
    }
};

/// What is wrong in a `keys` config: the key under `keys` (`root."g g"`),
/// why when it is more than "not valid" (`overlaps "g"`), and whether it is
/// two binds that clash.
pub const Invalid = struct { key: []const u8, why: ?[]const u8 = null, conflict: bool = false };

pub const BindsOptions = struct {
    source: Source,
    vars: ck.Vars = .{},
    /// Return the first bind or label that does not parse, instead of
    /// skipping it.
    strict: bool = false,
};

/// Where a map's binds are in the config, under `keys`.
fn mapPath(a: std.mem.Allocator, map: []const u8) ![]const u8 {
    if (eq(u8, map, root) or eq(u8, map, main)) return map;
    return std.fmt.allocPrint(a, "maps.\"{s}\"", .{map});
}

/// A config bind as a spec. Borrows `v`.
fn bindSpec(map: []const u8, keys: []const u8, v: ConfigBind) BindSpec {
    var spec: BindSpec = .{ .map = map, .keys = keys };
    switch (v) {
        .string => |s| spec.do = s,
        .off => spec.unbind = true,
        .object => |o| {
            spec.do = o.do;
            spec.exec = o.exec;
            if (o.args) |x| spec.args = .{ .object = x.object };
            spec.label = o.label;
            spec.short = o.short;
            spec.section = o.section;
        },
    }
    return spec;
}

/// A bind of a `maps` entry, typed; null when it is not a bind.
fn rawBind(a: std.mem.Allocator, v: Value) !?ConfigBind {
    const text = try std.json.Stringify.valueAlloc(a, v, .{});
    return cfg_json.parseValue(ConfigBind, a, text, null) catch |err| if (err == error.OutOfMemory)
        err
    else
        null;
}

/// Appends the bind of `spec`; false when it does not parse.
fn addBind(
    a: std.mem.Allocator,
    spec: BindSpec,
    parse: ck.ParseOptions,
    binds: *std.ArrayList(Bind),
) !bool {
    switch (try ck.parseBind(a, spec, parse)) {
        .ok => |b| {
            try binds.append(a, b);
            return true;
        },
        .failed => return false,
    }
}

/// The binds and levels of one `keys` config, copied into `a` (an arena).
/// A bind or label that does not parse is skipped, or with `strict`
/// returned.
pub fn configBinds(
    a: std.mem.Allocator,
    c: Config,
    opts: BindsOptions,
    binds: *std.ArrayList(Bind),
    levels: *std.ArrayList(Level),
) !?Invalid {
    const parse: ck.ParseOptions = .{
        .vars = opts.vars,
        .source = opts.source,
        .known = knownAction,
    };

    for (c.maps.entries) |e| if (!validName(e.name) or
        eq(u8, e.name, root) or
        eq(u8, e.name, main))
    {
        if (opts.strict) return .{ .key = try std.fmt.allocPrint(a, "maps.\"{s}\"", .{e.name}) };
    };

    const typed = [_]struct {
        []const u8,
        cfg.Map(ConfigBind),
    }{ .{ root, c.root }, .{ main, c.main } };

    for (typed) |m| for (m[1].entries) |e| {
        if (!try addBind(a, bindSpec(m[0], e.name, e.value), parse, binds) and opts.strict)
            return .{ .key = try std.fmt.allocPrint(a, "{s}.\"{s}\"", .{ m[0], e.name }) };
    };

    for (c.maps.entries) |m| {
        if (!validName(m.name) or eq(u8, m.name, root) or eq(u8, m.name, main)) continue;
        var it = m.value.object.iterator();
        while (it.next()) |e| {
            const keys = e.key_ptr.*;
            const ok = if (try rawBind(a, e.value_ptr.*)) |v|
                try addBind(a, bindSpec(m.name, keys, v), parse, binds)
            else
                false;
            if (!ok and opts.strict)
                return .{
                    .key = try std.fmt.allocPrint(
                        a,
                        "{s}.\"{s}\"",
                        .{ try mapPath(a, m.name), keys },
                    ),
                };
        }
    }

    for (c.labels.entries) |m| for (m.value.entries) |e| switch (try ck.parseLevel(
        a,
        .{ .map = m.name, .keys = e.name, .label = e.value },
        opts.vars,
    )) {
        .ok => |l| try levels.append(a, l),
        .failed => if (opts.strict) return .{
            .key = try std.fmt.allocPrint(a, "labels.\"{s}\".\"{s}\"", .{ m.name, e.name }),
        },
    };

    return null;
}

/// What `invalid` checks: one config file's `keys`, or the `keys` of every
/// file merged, where a bind that overlaps another file's is no clash (the
/// higher file's hides the lower's).
pub const Scope = enum { file, merged };

/// What is wrong with `c`, or null. Allocates in `a` (an arena).
pub fn invalid(a: std.mem.Allocator, c: Config, scope: Scope) !?Invalid {
    if (ck.parseMods(c.mod) == null) return .{ .key = "mod" };
    if (c.leader) |l| {
        const k = parseChord(l) orelse return .{ .key = "leader" };
        if (k.eql(esc_key)) return .{ .key = "leader" };
    }

    if (c.timeout_ms != 0 and (c.timeout_ms < 100 or c.timeout_ms > Config.max_ms))
        return .{ .key = "timeout_ms" };
    if (c.menu_delay_ms > Config.max_ms) return .{ .key = "menu_delay_ms" };
    const known_start = eq(u8, c.start, root) or
        eq(u8, c.start, main) or
        eq(u8, c.start, resize_map) or
        c.maps.get(c.start) != null;

    if (!validName(c.start) or !known_start) return .{ .key = "start" };
    const vars = c.settings().vars();
    var binds: std.ArrayList(Bind) = .empty;
    var levels: std.ArrayList(Level) = .empty;
    if (try configBinds(
        a,
        c,
        .{ .source = .config, .vars = vars, .strict = true },
        &binds,
        &levels,
    )) |bad| return bad;

    // One map binds no key twice, and no key that begins another (`g`, `g g`).
    if (scope == .file) {
        const km = try Keymap.resolve(a, binds.items, &.{});
        for (km.problems) |p| if (p.kind == .overlap) return .{
            .key = try std.fmt.allocPrint(
                a,
                "{s}.\"{s}\"",
                .{ try mapPath(a, p.bind.map), p.bind.keys },
            ),
            .why = try std.fmt.allocPrint(a, "overlaps \"{s}\"", .{p.by.keys}),
            .conflict = true,
        };
    }

    for (c.app.entries) |e| {
        if (!validName(e.name))
            return .{ .key = try std.fmt.allocPrint(a, "app.\"{s}\"", .{e.name}) };
        for (e.value.pass, 0..) |k, i| if (passKey(k, vars) == null) return .{
            .key = try std.fmt.allocPrint(a, "app.\"{s}\".pass.{d}", .{ e.name, i }),
        };
        for (e.value.hints.entries) |h| if (parseSequenceIn(h.name, vars) == null or
            !ck.validLabel(h.value)) return .{
            .key = try std.fmt.allocPrint(a, "app.\"{s}\".hints.\"{s}\"", .{ e.name, h.name }),
        };
    }

    return null;
}

threadlocal var validation_key: [256]u8 = undefined;
threadlocal var validation_why: [128]u8 = undefined;

/// `config check`'s verdict on a `keys` section, as the config store takes
/// it: the key that fails and why (valid until the next call on this
/// thread), and `invalid_params.key_conflict` for two binds that clash.
/// The store checks each file with `.file` and the merged value with
/// `.merged`.
pub fn validation(c: Config, scope: Scope) ?cfg.Validation {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const bad = (invalid(
        arena.allocator(),
        c,
        scope,
    ) catch return .{ .key = "keys" }) orelse return null;
    const full = std.fmt.allocPrint(
        arena.allocator(),
        "keys.{s}",
        .{bad.key},
    ) catch return .{ .key = "keys" };
    const n = @min(full.len, validation_key.len);
    @memcpy(validation_key[0..n], full[0..n]);
    const why: ?[]const u8 = if (bad.why) |w| blk: {
        const m = @min(w.len, validation_why.len);
        @memcpy(validation_why[0..m], w[0..m]);
        break :blk validation_why[0..m];
    } else null;
    return .{
        .key = validation_key[0..n],
        .why = why,
        .code = if (bad.conflict) "invalid_params.key_conflict" else "invalid_params.config_value",
    };
}

// ---------------------------------------------------------------- registered

/// The verb an emit bind runs: the screen fills `{pane?}`, `{workspace?}`,
/// `{session?}` and `{ticket}` and sends it, and the daemon emits
/// `keys.invoked` for the registrant. With no focused pane it still runs,
/// without `pane`.
pub const emit_verb = "keys.emit";

/// One bind `keys.register` gives: exactly one of `do` (with `args`, a JSON
/// object as text), `exec` and `emit`, in `map` (`root` by default), active
/// while the focused pane has every `when` tag.
pub const RegisteredBind = struct {
    map: []const u8 = root,
    keys: []const u8 = "",
    do: ?[]const u8 = null,
    args: ?[]const u8 = null,
    exec: ?[]const []const u8 = null,
    /// The key emits `keys.invoked` for the registrant.
    emit: bool = false,
    label: ?[]const u8 = null,
    short: ?[]const u8 = null,
    section: ?[]const u8 = null,
    when: []const Tag = &.{},
};

/// A level `keys.register` names (`w` before `w n`): shown with its label,
/// dimmed while none of its binds is active.
pub const RegisteredLabel = struct {
    map: []const u8 = root,
    keys: []const u8 = "",
    label: []const u8 = "",
    section: ?[]const u8 = null,
};

/// Everything one registrant gave, under its name.
pub const Registration = struct {
    name: []const u8 = "",
    binds: []const RegisteredBind = &.{},
    labels: []const RegisteredLabel = &.{},
};

/// The binds and levels of one registration, copied into `a` (an arena);
/// its binds name it as their owner. A failure names the field
/// (`binds.2.do`, `labels.0.keys`).
pub fn registrationBinds(
    a: std.mem.Allocator,
    r: Registration,
    vars: ck.Vars,
    binds: *std.ArrayList(Bind),
    levels: *std.ArrayList(Level),
) !ParseResult(void) {
    for (r.binds, 0..) |b, i| {
        var spec: BindSpec = .{
            .map = b.map,
            .keys = b.keys,
            .do = b.do,
            .exec = b.exec,
            .label = b.label,
            .short = b.short,
            .section = b.section,
            .when = b.when,
        };
        if (b.args) |text| spec.args = std.json.parseFromSliceLeaky(
            Value,
            a,
            text,
            .{},
        ) catch return .{
            .failed = .{
                .param = try std.fmt.allocPrint(a, "binds.{d}.args", .{i}),
                .reason = "args",
            },
        };
        if (b.emit) {
            if (b.do != null or b.exec != null or b.args != null)
                return .{
                    .failed = .{
                        .param = try std.fmt.allocPrint(a, "binds.{d}.emit", .{i}),
                        .reason = "target",
                    },
                };
            var o: std.json.ObjectMap = .empty;
            try o.put(a, "name", .{ .string = r.name });
            try o.put(a, "keys", .{ .string = b.keys });
            try o.put(a, "pane", .{ .string = "{pane?}" });
            try o.put(a, "workspace", .{ .string = "{workspace?}" });
            try o.put(a, "session", .{ .string = "{session?}" });
            try o.put(a, "ticket", .{ .string = ticket });
            spec.do = emit_verb;
            spec.args = .{ .object = o };
        }
        switch (try ck.parseBind(
            a,
            spec,
            .{ .vars = vars, .source = .registered, .owner = r.name, .known = knownAction },
        )) {
            .ok => |x| try binds.append(a, x),
            .failed => |f| return .{
                .failed = .{
                    .param = try std.fmt.allocPrint(a, "binds.{d}.{s}", .{ i, f.param }),
                    .reason = f.reason,
                },
            },
        }
    }

    for (r.labels, 0..) |l, i| switch (try ck.parseLevel(
        a,
        .{ .map = l.map, .keys = l.keys, .label = l.label, .section = l.section },
        vars,
    )) {
        .ok => |x| try levels.append(a, x),
        .failed => |f| return .{
            .failed = .{
                .param = try std.fmt.allocPrint(a, "labels.{d}.{s}", .{ i, f.param }),
                .reason = f.reason,
            },
        },
    };

    return .ok;
}

/// The key mode a session switch carries to the next screen.
pub const StartMode = enum { insert, normal };

// -------------------------------------------------------------- config file

/// The `keys` value of a config, as JSON text.
pub fn parseConfig(a: std.mem.Allocator, bytes: []const u8) !Config {
    return cfg_json.parseValue(Config, a, bytes, null) catch |err| if (err == error.OutOfMemory)
        err
    else
        error.Unreadable;
}

/// The effective `keys`, and which of its binds the defaults file gave.
pub const ConfigLayers = struct {
    /// Every config file's `keys`, merged per bind.
    config: Config = .{},
    /// The entries of `config` the defaults file gave, as keys under `keys`
    /// (`root."mod+g"`, `maps."git"`), as `config get keys` reports them: a
    /// user bind that overlaps one in the same map hides it.
    defaults: []const []const u8 = &.{},
};

/// Where the daemon reads the config layers from (the cfg store in `serve`,
/// fixed values in tests).
pub const ConfigSource = struct {
    ptr: *anyopaque,
    f: *const fn (*anyopaque, std.mem.Allocator) anyerror!ConfigLayers,

    pub fn layers(self: ConfigSource, a: std.mem.Allocator) !ConfigLayers {
        return self.f(self.ptr, a);
    }
};

// ------------------------------------------------------------------- every

/// Every bind and level, and the keymap they resolve to.
pub const All = struct {
    config: Config,
    binds: []const Bind,
    levels: []const Level,
    keymap: Keymap,
};

/// The part of `layers.config` the defaults file gave, or (`from_defaults`
/// false) the rest, with the labels.
fn layerOf(a: std.mem.Allocator, layers: ConfigLayers, from_defaults: bool) !Config {
    if (layers.defaults.len == 0) return if (from_defaults) .{} else layers.config;
    var c = layers.config;
    c.root.entries = try entriesOf(
        cfg.Map(ConfigBind),
        a,
        c.root,
        root,
        layers.defaults,
        from_defaults,
    );
    c.main.entries = try entriesOf(
        cfg.Map(ConfigBind),
        a,
        c.main,
        main,
        layers.defaults,
        from_defaults,
    );
    c.maps.entries = try entriesOf(
        cfg.Map(cfg.RawObject),
        a,
        c.maps,
        "maps",
        layers.defaults,
        from_defaults,
    );
    if (from_defaults) c.labels = .{};
    return c;
}

fn entriesOf(
    comptime M: type,
    a: std.mem.Allocator,
    m: M,
    field_name: []const u8,
    defaults: []const []const u8,
    want: bool,
) ![]const M.Entry {
    var out: std.ArrayList(M.Entry) = .empty;
    for (m.entries) |e| {
        const key = try std.fmt.allocPrint(a, "{s}.\"{s}\"", .{ field_name, e.name });
        const from = for (defaults) |d| {
            if (eq(u8, d, key)) break true;
        } else false;
        if (from == want) try out.append(a, e);
    }
    return out.items;
}

/// The built-in binds, the `registered` binds and the config's: the user's
/// (every layer above the defaults file), then the defaults file's binds that
/// no user bind overlaps in the same map. Binds that do not parse are skipped
/// (`config check` reports them). Allocates in `a` (an arena).
pub fn collect(a: std.mem.Allocator, layers: ConfigLayers, registered: []const Registration) !All {
    var binds: std.ArrayList(Bind) = .empty;
    var levels: std.ArrayList(Level) = .empty;
    const vars = layers.config.settings().vars();
    _ = try configBinds(
        a,
        try layerOf(a, layers, false),
        .{ .source = .config, .vars = vars },
        &binds,
        &levels,
    );

    const mine = binds.items.len;
    var theirs: std.ArrayList(Bind) = .empty;
    _ = try configBinds(
        a,
        try layerOf(a, layers, true),
        .{ .source = .config, .vars = vars },
        &theirs,
        &levels,
    );

    for (theirs.items) |b| {
        const hidden = for (binds.items[0..mine]) |m| {
            if (eq(u8, m.map, b.map) and m.seq.overlaps(&b.seq)) break true;
        } else false;
        if (!hidden) try binds.append(a, b);
    }

    // A config bind of a venomx action is listed where the built-in one is.
    for (binds.items) |*b| if (b.section == null) {
        b.section = sectionOf(b.target);
    };

    for (registered) |r| _ = try registrationBinds(a, r, vars, &binds, &levels);
    try builtinBinds(a, vars, &binds, &levels);
    return .{
        .config = layers.config,
        .binds = binds.items,
        .levels = levels.items,
        .keymap = try Keymap.resolve(a, binds.items, levels.items),
    };
}

// -------------------------------------------------------------------- JSON

pub fn levelJson(a: std.mem.Allocator, l: *const Level) !Value {
    var o: std.json.ObjectMap = .empty;
    try o.put(a, "map", .{ .string = l.map });
    try o.put(a, "keys", .{ .string = try l.seq.text(a) });
    try o.put(a, "label", .{ .string = l.label });
    if (l.section) |s| try o.put(a, "section", .{ .string = s });
    return .{ .object = o };
}

pub fn problemJson(a: std.mem.Allocator, p: Problem) !Value {
    var o: std.json.ObjectMap = .empty;
    try o.put(a, "kind", .{ .string = @tagName(p.kind) });
    try o.put(a, "map", .{ .string = p.bind.map });
    try o.put(a, "keys", .{ .string = try p.bind.seq.text(a) });
    try o.put(a, "source", .{ .string = @tagName(p.bind.source) });
    if (p.bind.owner) |x| try o.put(a, "owner", .{ .string = x });
    try o.put(a, "by_keys", .{ .string = try p.by.seq.text(a) });
    try o.put(a, "by_source", .{ .string = @tagName(p.by.source) });
    if (p.by.owner) |x| try o.put(a, "by_owner", .{ .string = x });
    return .{ .object = o };
}

/// The bind kept over `b`, or null when `b` is kept.
fn overriddenBy(km: *const Keymap, b: *const Bind) ?*const Bind {
    for (km.problems) |p| if (p.bind == b) return p.by;
    return null;
}

/// Whether a level has an active bind under it.
fn levelActive(km: *const Keymap, l: *const Level, active: ?Active) bool {
    for (km.binds) |b| if (eq(u8, b.map, l.map) and
        b.seq.len > l.seq.len and
        b.seq.startsWith(l.seq.slice()))
    {
        if (active) |act| if (!act.f(act.ctx, b.when)) continue;
        return true;
    };
    return false;
}

/// `keys.list`'s result: the settings and one flat list of every bind, each
/// with its `state`: `active`, `overridden` (`by` names the bind kept) or,
/// for the binds `active` rules out (one pane's tags), `dimmed`. Levels are
/// `dimmed` while no active bind is under them.
pub fn listJson(a: std.mem.Allocator, all: All, revision: u64, active: ?Active) !Value {
    var o: std.json.ObjectMap = .empty;
    const c = all.config;
    try o.put(a, "mod", .{ .string = c.mod });
    if (c.leader) |l| try o.put(a, "leader", .{ .string = l });
    try o.put(a, "start", .{ .string = c.start });
    try o.put(a, "menu_delay_ms", .{ .integer = c.menu_delay_ms });
    try o.put(a, "timeout_ms", .{ .integer = c.timeout_ms });
    try o.put(a, "revision", .{ .integer = @intCast(revision) });
    // With the config as it is, no key enters a map outside these (e.g.
    // `main` with no leader): its binds are listed `reachable: false`.
    const maps = try reachableMaps(a, &all.keymap, c.start, c.start);

    var binds: std.json.Array = .init(a);
    for (all.binds) |*b| {
        var v = try ck.bindJson(a, b);
        try v.object.put(a, "reachable", .{ .bool = hasMap(maps, b.map) });
        // The verb schema has no open object type: args go as JSON text.
        if (v.object.getPtr("args")) |args| {
            const text = try std.json.Stringify.valueAlloc(a, args.*, .{});
            args.* = .{ .string = text };
        }
        if (overriddenBy(&all.keymap, b)) |by| {
            try v.object.put(a, "state", .{ .string = "overridden" });
            var x: std.json.ObjectMap = .empty;
            try x.put(a, "keys", .{ .string = try by.seq.text(a) });
            try x.put(a, "source", .{ .string = @tagName(by.source) });
            if (by.owner) |w| try x.put(a, "owner", .{ .string = w });
            try v.object.put(a, "by", .{ .object = x });
        } else {
            const on = if (active) |act| act.f(act.ctx, b.when) else true;
            try v.object.put(a, "state", .{ .string = if (on) "active" else "dimmed" });
        }
        try binds.append(v);
    }

    try o.put(a, "binds", .{ .array = binds });
    var levels: std.json.Array = .init(a);
    for (all.levels) |*l| {
        var v = try levelJson(a, l);
        try v.object.put(
            a,
            "state",
            .{ .string = if (levelActive(&all.keymap, l, active)) "active" else "dimmed" },
        );
        try levels.append(v);
    }

    try o.put(a, "levels", .{ .array = levels });
    try o.put(a, "apps", try appsJson(a, try configApps(a, c)));
    try o.put(a, "surfaces", try @import("surface_keys.zig").listJson(a));
    return .{ .object = o };
}

/// `keys.app` for `keys.list`: `[{app, pass, hints: [{key, label}]}]`.
fn appsJson(a: std.mem.Allocator, apps: []const AppKeys) !Value {
    var out: std.json.Array = .init(a);
    for (apps) |x| {
        var o: std.json.ObjectMap = .empty;
        try o.put(a, "app", .{ .string = x.app });
        var pass: std.json.Array = .init(a);
        for (x.pass) |ch| try pass.append(.{ .string = try chordText(a, ch) });
        try o.put(a, "pass", .{ .array = pass });
        try o.put(a, "hints", try hintsJson(a, x.hints));
        try out.append(.{ .object = o });
    }
    return .{ .array = out };
}

/// Hints as `[{key, label, short}]`.
pub fn hintsJson(a: std.mem.Allocator, hints: []const AppHint) !Value {
    var out: std.json.Array = .init(a);
    for (hints) |h| {
        var o: std.json.ObjectMap = .empty;
        try o.put(a, "key", .{ .string = h.key });
        try o.put(a, "label", .{ .string = h.label });
        if (h.short) |x| try o.put(a, "short", .{ .string = x });
        try out.append(.{ .object = o });
    }
    return .{ .array = out };
}

/// `[{key, label, short}]` read back; null when it is not that, or when a
/// hint does not parse. Allocates in `a` (an arena).
pub fn hintsFromJson(a: std.mem.Allocator, v: Value, vars: ck.Vars) !?[]AppHint {
    if (v != .array or v.array.items.len > max_hints) return null;
    const out = try a.alloc(AppHint, v.array.items.len);
    for (v.array.items, out) |item, *dst| {
        if (item != .object) return null;
        const o = item;
        const short: ?[]const u8 = if (json.get(o, "short")) |x|
            (if (x == .string) x.string else return null)
        else
            null;
        dst.* = (try appHint(
            a,
            json.str(o, "key") orelse return null,
            json.str(o, "label") orelse return null,
            short,
            vars,
        )) orelse return null;
    }
    return out;
}

/// `keys list` for a human: one row per bind (`map keys label action
/// source scope state`), then the levels. Reads `listJson`'s result.
pub fn writeTable(a: std.mem.Allocator, w: *std.Io.Writer, list: Value) !void {
    if (list != .object) return;
    const Row = [7][]const u8;
    var rows: std.ArrayList(Row) = .empty;
    try rows.append(a, .{ "MAP", "KEYS", "LABEL", "ACTION", "SOURCE", "SCOPE", "STATE" });
    if (list.object.get("binds")) |v| if (v == .array) for (v.array.items) |item| {
        if (item != .object) continue;
        const b = item;
        var action: std.ArrayList(u8) = .empty;
        if (json.str(b, "do")) |d| {
            try action.appendSlice(a, d);
            if (json.str(b, "args")) |x| try action.print(a, " {s}", .{x});
        } else if (json.get(b, "exec")) |e| {
            if (e == .array) for (e.array.items, 0..) |x, i| if (x == .string) try action.print(
                a,
                "{s}{s}",
                .{ if (i > 0) " " else "", x.string },
            );
        } else try action.appendSlice(a, "unbind");
        var scope: std.ArrayList(u8) = .empty;
        const when = json.get(b, "when") orelse .null;
        if (when == .array) for (when.array.items, 0..) |x, i| if (x == .object) {
            try scope.print(
                a,
                "{s}{s}={s}",
                .{
                    if (i > 0) "," else "",
                    json.str(x, "key") orelse "",
                    json.str(x, "value") orelse "",
                },
            );
        };
        const source = json.str(b, "source") orelse "";
        const reached = if (json.get(b, "reachable")) |x| x != .bool or x.bool else true;
        const state = if (reached)
            json.str(b, "state") orelse ""
        else
            try std.fmt.allocPrint(a, "{s} unreachable", .{json.str(b, "state") orelse ""});
        const by = if (json.get(b, "by")) |x| (if (x == .object) x else null) else null;
        try rows.append(a, .{
            json.str(b, "map") orelse "",
            json.str(b, "keys") orelse "",
            json.str(b, "label") orelse "",
            action.items,
            if (json.str(b, "owner")) |x|
                try std.fmt.allocPrint(a, "{s} ({s})", .{ source, x })
            else
                source,
            if (scope.items.len > 0) scope.items else "-",
            if (by) |x|
                try std.fmt.allocPrint(
                    a,
                    "{s} by {s}{s}{s} {s}",
                    .{
                        state,
                        json.str(x, "source") orelse "",
                        if (json.get(x, "owner") != null) " " else "",
                        json.str(x, "owner") orelse "",
                        json.str(x, "keys") orelse "",
                    },
                )
            else
                state,
        });
    };

    var widths: [7]usize = @splat(0);
    for (rows.items) |r| for (r, &widths) |cell, *wd| {
        wd.* = @max(wd.*, std.unicode.utf8CountCodepoints(cell) catch cell.len);
    };

    for (rows.items) |r| {
        for (r, widths, 0..) |cell, wd, i| {
            try w.writeAll(cell);
            if (i + 1 < r.len)
                try w.splatByteAll(
                    ' ',
                    wd - (std.unicode.utf8CountCodepoints(cell) catch cell.len) + 2,
                );
        }
        try w.writeByte('\n');
    }

    if (list.object.get("apps")) |v| if (v == .array and v.array.items.len > 0) {
        try w.writeAll("\nAPPS\n");
        for (v.array.items) |item| if (item == .object) {
            const app = json.str(item, "app") orelse "";
            if (item.object.get(
                "pass",
            )) |x| if (x == .array) for (x.array.items) |k| if (k == .string) try w.print(
                "{s}  {s}  pass\n",
                .{ app, k.string },
            );
            if (item.object.get(
                "hints",
            )) |x| if (x == .array) for (x.array.items) |h| if (h == .object) {
                try w.print(
                    "{s}  {s}  hint: {s}\n",
                    .{
                        app,
                        json.str(h, "key") orelse "",
                        json.str(h, "label") orelse "",
                    },
                );
            };
        };
    };

    if (list.object.get("surfaces")) |v| if (v == .array and v.array.items.len > 0) {
        try w.writeAll("\nSURFACES\n");
        for (v.array.items) |item| if (item == .object) {
            const x = item;
            try w.print(
                "{s}  {s}  {s}\n",
                .{
                    json.str(x, "surface") orelse "",
                    json.str(x, "keys") orelse "",
                    json.str(x, "label") orelse "",
                },
            );
        };
    };

    if (list.object.get("levels")) |v| if (v == .array and v.array.items.len > 0) {
        try w.writeAll("\nLEVELS\n");
        for (v.array.items) |item| if (item == .object) {
            const l = item;
            try w.print(
                "{s}  {s}  {s}  {s}\n",
                .{
                    json.str(l, "map") orelse "",
                    json.str(l, "keys") orelse "",
                    json.str(l, "label") orelse "",
                    json.str(l, "state") orelse "",
                },
            );
        };
    };
}

/// What a screen keys by: settings, binds and levels, resolved.
pub const Loaded = struct {
    settings: Settings,
    /// `keys.start`: the map the screen starts in.
    start: []const u8 = root,
    binds: []const Bind,
    levels: []const Level,
    keymap: Keymap,
    /// `keys.app`: what each app keeps and the hints the user gives it.
    apps: []const AppKeys = &.{},
};

/// The built-in binds, for a screen that has not heard from the daemon yet.
/// Allocates in `a` (an arena).
pub fn builtinLoaded(a: std.mem.Allocator) !Loaded {
    const all = try collect(a, .{}, &.{});
    return .{
        .settings = all.config.settings(),
        .start = all.config.start,
        .binds = all.binds,
        .levels = all.levels,
        .keymap = all.keymap,
    };
}

/// The maps a key can reach: `root`, `start`, the map open now (`open`),
/// and every map a bind of one of those enters (`map resize`, the leader's
/// `map main once`, `lock`, `normal-mode`). `main` with no leader and no
/// bind into it is not among them. Allocates in `a`.
pub fn reachableMaps(
    a: std.mem.Allocator,
    km: *const Keymap,
    start: []const u8,
    open: []const u8,
) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ root, start, open }) |m| try addMap(a, &out, m);
    var i: usize = 0;
    while (i < out.items.len) : (i += 1) for (km.binds) |b| {
        if (!eq(u8, b.map, out.items[i])) continue;
        const into: []const u8 = switch (b.target) {
            .map => |m| m.name,
            .do => |d| if (commandOf(d)) |c| switch (c) {
                .local => |l| switch (l) {
                    .lock => lock_map,
                    .normal_mode => main,
                    else => continue,
                },
                else => continue,
            } else continue,
            else => continue,
        };
        try addMap(a, &out, into);
    };
    return out.items;
}

/// Whether `map` is one of `maps` (a `reachableMaps` result).
pub fn hasMap(maps: []const []const u8, map: []const u8) bool {
    for (maps) |m| if (eq(u8, m, map)) return true;
    return false;
}

fn addMap(a: std.mem.Allocator, out: *std.ArrayList([]const u8), map: []const u8) !void {
    for (out.items) |m| if (eq(u8, m, map)) return;
    try out.append(a, map);
}

/// A `keys.list` result, into `a` (an arena); null when unreadable.
/// Records that do not parse are skipped.
pub fn fromList(a: std.mem.Allocator, ok: Value) !?Loaded {
    if (ok != .object) return null;
    const o = ok;
    var config: Config = .{};
    config.mod = json.str(o, "mod") orelse return null;
    if (ck.parseMods(config.mod) == null) return null;
    config.leader = json.str(o, "leader");
    if (config.leader) |l| if (parseChord(l) == null) return null;
    // Owned: the screen keeps `start` (and the app names and hint
    // labels below) after the response they came in is freed.
    if (json.str(o, "start")) |m| if (validName(m)) {
        config.start = try a.dupe(u8, m);
    };

    if (json.get(o, "menu_delay_ms")) |v| if (v == .integer and v.integer >= 0) {
        config.menu_delay_ms = @intCast(@min(v.integer, Config.max_ms));
    };

    if (json.get(o, "timeout_ms")) |v| if (v == .integer and v.integer >= 0) {
        config.timeout_ms = @intCast(@min(v.integer, Config.max_ms));
    };

    const vars = config.settings().vars();
    var binds: std.ArrayList(Bind) = .empty;
    if (json.get(o, "binds")) |v| if (v == .array) for (v.array.items) |item| {
        // A bind another one overrides never runs.
        if (item == .object)
            if (json.str(item, "state")) |st| if (eq(u8, st, "overridden")) continue;
        var record = item;
        if (record == .object) if (record.object.get("args")) |args| if (args == .string) {
            record = .{ .object = try record.object.clone(a) };
            const parsed = std.json.parseFromSliceLeaky(Value, a, args.string, .{}) catch continue;
            try record.object.put(a, "args", parsed);
        };
        if (try ck.bindFromJson(a, record, .{ .vars = vars })) |b| try binds.append(a, b);
    };

    var levels: std.ArrayList(Level) = .empty;
    if (json.get(o, "levels")) |v| if (v == .array) for (v.array.items) |item| {
        if (item != .object) continue;
        const spec: LevelSpec = .{
            .map = json.str(item, "map") orelse root,
            .keys = json.str(item, "keys") orelse continue,
            .label = json.str(item, "label") orelse continue,
            .section = json.str(item, "section"),
        };
        switch (try ck.parseLevel(a, spec, vars)) {
            .ok => |l| try levels.append(a, l),
            .failed => {},
        }
    };

    var apps: std.ArrayList(AppKeys) = .empty;
    if (json.get(o, "apps")) |v| if (v == .array) for (v.array.items) |item| {
        if (item != .object) continue;
        const app = try a.dupe(u8, json.str(item, "app") orelse continue);
        var pass: std.ArrayList(Chord) = .empty;
        if (item.object.get(
            "pass",
        )) |x| if (x == .array) for (x.array.items) |k| if (k == .string) if (passKey(
            k.string,
            vars,
        )) |ch| try pass.append(a, ch);
        const hints: []AppHint = if (item.object.get("hints")) |x|
            (try hintsFromJson(a, x, vars)) orelse &.{}
        else
            &.{};
        for (hints) |*h| h.* = .{
            .key = h.key,
            .label = try a.dupe(u8, h.label),
            .short = if (h.short) |t| try a.dupe(u8, t) else null,
        };
        try apps.append(a, .{ .app = app, .pass = pass.items, .hints = hints });
    };

    return .{
        .settings = config.settings(),
        .start = config.start,
        .binds = binds.items,
        .levels = levels.items,
        .keymap = try Keymap.resolve(a, binds.items, levels.items),
        .apps = apps.items,
    };
}

/// A status segment's click target, written as a bind is: `do` (an action,
/// or a verb with `args`) or `exec`, and a `label`. On the wire, as
/// `keys.register` takes a bind, `args` is a JSON object as text.
pub const Click = struct {
    do: ?[]const u8 = null,
    args: ?[]const u8 = null,
    exec: ?[]const []const u8 = null,
    label: ?[]const u8 = null,
};

/// A click as the config writes it: also an action name, or `false`.
pub const ConfigClick = @import("term_chrome").status.Click;

/// A config click (`status.segments[].click`) as a `Click`, its `args`
/// written in `a`; null for `false`. Borrows `c`'s strings.
pub fn configClick(a: std.mem.Allocator, c: ConfigClick) !?Click {
    return switch (c) {
        .off => null,
        .string => |s| .{ .do = s },
        .object => |o| .{
            .do = o.do,
            .exec = o.exec,
            .label = o.label,
            .args = if (o.args) |x|
                try std.json.Stringify.valueAlloc(a, Value{ .object = x.object }, .{})
            else
                null,
        },
    };
}

/// A click target as a bind target, by the bind rules; null when it is not
/// valid. Allocates in `a` (an arena).
pub fn clickTarget(a: std.mem.Allocator, c: Click) !?Target {
    var spec: BindSpec = .{ .keys = "a", .do = c.do, .exec = c.exec, .label = c.label };
    if (c.args) |text| spec.args = std.json.parseFromSliceLeaky(
        Value,
        a,
        text,
        .{},
    ) catch return null;
    return switch (try ck.parseBind(a, spec, .{ .source = .config, .known = knownAction })) {
        .ok => |b| b.target,
        .failed => null,
    };
}

// ------------------------------------------------------------------- tests

const testing = std.testing;

fn run(r: Router.Outcome) *const Bind {
    return r.run;
}

fn userKeys(a: std.mem.Allocator, text: []const u8) !ConfigLayers {
    return .{ .config = try parseConfig(a, text) };
}

test "optional placeholders drop out when unavailable; required ones still refuse the bind" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const no_pane: Fill = .{ .values = .{ null, "w1", "s0" } };
    // A whole element and a --flag= element are dropped; a filled one stays.
    var f = no_pane;
    const argv = (try f.argv(
        a,
        &.{
            "venomx",
            "{pane?}",
            "--near={pane?}",
            "--workspace={workspace?}",
            "{session}",
            "{ticket}",
        },
    )).?;

    try testing.expectEqual(4, argv.len);
    try testing.expectEqualStrings("venomx", argv[0]);
    try testing.expectEqualStrings("--workspace=w1", argv[1]);
    try testing.expectEqualStrings("s0", argv[2]);
    try testing.expectEqualStrings("{ticket}", argv[3]);
    try testing.expect(f.ticket and f.missing == null);
    // A verb args member whose value is unavailable is left out; argv
    // arrays inside args drop elements the same way.
    f = no_pane;

    const args = try std.json.parseFromSliceLeaky(
        Value,
        a,
        "{\"pane\":\"{pane?}\",\"workspace\":\"{workspace?}\",\"argv\":[\"x\",\"--near={pane?}\"]}",
        .{},
    );

    const out = (try f.value(a, args)).?.object;
    try testing.expect(out.get("pane") == null);
    try testing.expectEqualStrings("w1", out.get("workspace").?.string);
    try testing.expectEqual(1, out.get("argv").?.array.items.len);
    // Required: refused, naming it.
    f = no_pane;
    try testing.expect(try f.argv(a, &.{ "venomx", "{pane}" }) == null);
    try testing.expectEqual(@as(?usize, 0), f.missing);
    f = no_pane;
    try testing.expect(
        try f.value(
            a,
            try std.json.parseFromSliceLeaky(Value, a, "{\"pane\":\"{pane}\"}", .{}),
        ) == null,
    );
}

test "an emit bind runs with no focused pane: pane drops out, workspace and session stay" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var binds: std.ArrayList(Bind) = .empty;
    var levels: std.ArrayList(Level) = .empty;
    try testing.expect(
        try registrationBinds(
            a,
            .{ .name = "venom", .binds = &.{.{ .map = main, .keys = "a x", .emit = true }} },
            .{},
            &binds,
            &levels,
        ) == .ok,
    );
    const args = binds.items[0].target.do.args.?;
    var f: Fill = .{ .values = .{ null, "w1", "s0" } };
    const empty = (try f.value(a, args)).?.object;
    try testing.expect(empty.get("pane") == null);
    try testing.expectEqualStrings("w1", empty.get("workspace").?.string);
    try testing.expectEqualStrings("s0", empty.get("session").?.string);
    try testing.expect(f.ticket and f.missing == null);
    f = .{ .values = .{ "p3", "w1", "s0" } };
    try testing.expectEqualStrings("p3", (try f.value(a, args)).?.object.get("pane").?.string);
}

test "a root bind the user adds leaves the built-in root binds working; false unbinds; mod+/ lists every key" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    const all = try collect(
        x,
        try userKeys(x, "{ \"root\": { \"mod+g\": { \"exec\": [\"venom\"] } } }"),
        &.{},
    );

    try testing.expectEqual(@as(usize, 0), all.keymap.problems.len);
    const km = &all.keymap;
    try testing.expect(km.lookup(root, &.{parseChord("alt+g").?}, null) == .exact);
    try testing.expectEqualStrings(
        "focus-left",
        km.lookup(root, &.{parseChord("alt+h").?}, null).exact.target.do.name,
    );

    try testing.expectEqualStrings(
        "all-keys",
        km.lookup(root, &.{parseChord("alt+/").?}, null).exact.target.do.name,
    );

    // A user bind of a built-in key overrides it alone.
    const all2 = try collect(x, try userKeys(x, "{ \"root\": { \"mod+h\": \"zoom\" } }"), &.{});
    try testing.expectEqualStrings(
        "zoom",
        all2.keymap.lookup(root, &.{parseChord("alt+h").?}, null).exact.target.do.name,
    );

    try testing.expect(all2.keymap.lookup(root, &.{parseChord("alt+j").?}, null) == .exact);
    try testing.expectEqual(@as(usize, 1), all2.keymap.problems.len);
    try testing.expect(all2.keymap.problems[0].kind == .override);
    // `false` unbinds: the key reaches the pane.
    const all3 = try collect(x, try userKeys(x, "{ \"root\": { \"mod+h\": false } }"), &.{});
    try testing.expect(all3.keymap.lookup(root, &.{parseChord("alt+h").?}, null) == .none);
    var router: Router = .{};
    try testing.expect(
        router.feed(all3.config.settings(), &all3.keymap, null, parseChord("alt+h").?, 0) == .pass,
    );

    try testing.expect(
        router.feed(all3.config.settings(), &all3.keymap, null, parseChord("alt+j").?, 0) == .run,
    );

    // A user bind hides the defaults file's bind it overlaps, with no
    // problem (the store merges binds of the same keys).
    const layers: ConfigLayers = .{
        .config = try parseConfig(
            x,
            "{ \"root\": { \"mod+g g\": \"zoom\", \"mod+g\": \"detach\", \"mod+x\": \"detach\" } }",
        ),
        .defaults = &.{ "root.\"mod+g\"", "root.\"mod+x\"" },
    };

    const all4 = try collect(x, layers, &.{});
    try testing.expectEqual(@as(usize, 0), all4.keymap.problems.len);
    try testing.expectEqualStrings(
        "zoom",
        all4.keymap.lookup(
            root,
            &.{ parseChord("alt+g").?, parseChord("g").? },
            null,
        ).exact.target.do.name,
    );

    try testing.expectEqualStrings(
        "detach",
        all4.keymap.lookup(root, &.{parseChord("alt+x").?}, null).exact.target.do.name,
    );
}

test "a popup waiting for a key takes what the screen binds, but never lock, unlock or quit" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    const mine = try parseConfig(x, "{ \"leader\": \"ctrl+b\" }");
    const all = try collect(x, .{ .config = mine }, &.{});
    const km = &all.keymap;
    for ([_][]const u8{ "alt+n", "alt+h", "ctrl+b", "x", "alt+D" }) |k| try testing.expectEqual(
        CaptureKey.take,
        captureKey(km, parseChord(k).?, null),
    );
    try testing.expectEqual(CaptureKey.cancel, captureKey(km, esc_key, null));
    for ([_][]const u8{ "alt+escape", "alt+Q", "ctrl+alt+b" }) |k| try testing.expectEqual(
        CaptureKey.screen,
        captureKey(km, parseChord(k).?, null),
    );
}

test "with a leader, leader then a key runs the main bind; mod+r keeps resize open until esc; lock" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    const mine = try parseConfig(
        x,
        "{ \"leader\": \"ctrl+b\", \"main\": { \"h\": \"focus-left\" } }",
    );

    const all = try collect(x, .{ .config = mine }, &.{});
    const settings = all.config.settings();
    const km = &all.keymap;
    const leader = parseChord("ctrl+b").?;
    const h = parseChord("h").?;
    var router: Router = .{};
    // Without the leader, `h` goes to the pane.
    try testing.expect(router.feed(settings, km, null, h, 0) == .pass);
    try testing.expect(router.feed(settings, km, null, leader, 0) == .map);
    const once = run(router.feed(settings, km, null, h, 0));
    try testing.expectEqualStrings("focus-left", once.target.do.name);
    try testing.expectEqualStrings(root, router.activeMap());
    // `mod+r` keeps `resize` open; root binds still run there; `esc` leaves.
    try testing.expect(router.feed(settings, km, null, parseChord("alt+r").?, 0) == .map);
    try testing.expectEqualStrings(resize_map, router.activeMap());
    try testing.expectEqualStrings(
        "resize-narrower",
        run(router.feed(settings, km, null, h, 0)).target.do.name,
    );

    try testing.expectEqualStrings(
        "focus-left",
        run(router.feed(settings, km, null, parseChord("alt+h").?, 0)).target.do.name,
    );

    try testing.expect(router.feed(settings, km, null, esc_key, 0) == .map);
    try testing.expect(router.feed(settings, km, null, h, 0) == .pass);
    // Leader twice sends it to the pane.
    _ = router.feed(settings, km, null, leader, 0);
    try testing.expect(router.feed(settings, km, null, leader, 0) == .pass);
    // Lock: mod+escape (or leader Q); every key passes until mod+escape
    // again (or leader Q).
    try testing.expectEqualStrings(
        "quit",
        km.lookup(root, &.{parseChord("alt+Q").?}, null).exact.target.do.name,
    );

    try testing.expect(router.feed(settings, km, null, parseChord("alt+escape").?, 0) == .map);
    try testing.expectEqualStrings(lock_map, router.activeMap());
    try testing.expect(router.feed(settings, km, null, parseChord("alt+h").?, 0) == .pass);
    try testing.expect(router.feed(settings, km, null, esc_key, 0) == .pass);
    try testing.expect(router.feed(settings, km, null, parseChord("alt+escape").?, 0) == .map);
    try testing.expectEqualStrings(root, router.activeMap());
    // No leader by default: no leader binds, and the defaults leave `main` empty.
    const none = try collect(x, .{}, &.{});
    try testing.expect(none.config.settings().leader == null);
    try testing.expect(none.keymap.lookup(root, &.{leader}, null) == .none);
    try testing.expect(none.keymap.lookup(main, &.{h}, null) == .none);
}

test "reachable maps: root, the maps a bind enters, and main only with a leader or a bind into it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    // The defaults: root, resize and lock; no main, and no leader-only unlock.
    const none = try collect(x, .{}, &.{});
    const d = try reachableMaps(x, &none.keymap, root, root);
    try testing.expectEqual(@as(usize, 3), d.len);
    try testing.expect(hasMap(d, root) and hasMap(d, resize_map) and hasMap(d, lock_map));
    for (none.keymap.binds) |b| {
        try testing.expect(!eq(u8, b.map, main));
        try testing.expect(!std.mem.startsWith(u8, b.keys, "leader"));
    }

    // A registered main bind with no leader stays unreachable.
    var reg_binds: std.ArrayList(Bind) = .empty;
    var reg_levels: std.ArrayList(Level) = .empty;
    try testing.expect(
        try registrationBinds(
            x,
            .{ .name = "venom", .binds = &.{.{ .map = main, .keys = "a x", .emit = true }} },
            .{},
            &reg_binds,
            &reg_levels,
        ) == .ok,
    );

    const km = try Keymap.resolve(x, reg_binds.items, &.{});
    try testing.expect(!hasMap(try reachableMaps(x, &km, root, root), main));
    // A leader and a main map: main is reachable through the leader's bind.
    const mine = try parseConfig(
        x,
        "{ \"leader\": \"ctrl+b\", \"main\": { \"z\": \"zoom\" }, \"root\": { \"mod+u\": \"map " ++
            "user\" }, \"maps\": { \"user\": { \"z\": \"zoom\" }, \"lost\": { \"z\": \"zoom\" } " ++
            "} }",
    );

    const all = try collect(x, .{ .config = mine }, &.{});
    const r = try reachableMaps(x, &all.keymap, root, root);
    try testing.expect(hasMap(r, main) and hasMap(r, "user") and !hasMap(r, "lost"));
    // A map kept open, or the start map, counts.
    try testing.expect(hasMap(try reachableMaps(x, &all.keymap, "lost", root), "lost"));
    // keys.list says which binds no key reaches.
    const listed = try listJson(x, all, 1, null);
    var seen: [2]bool = @splat(false);
    for (listed.object.get("binds").?.array.items) |item| {
        const map = item.object.get("map").?.string;
        const reached = item.object.get("reachable").?.bool;
        try testing.expectEqual(!eq(u8, map, "lost"), reached);
        if (eq(u8, map, main)) seen[0] = true;
        if (eq(u8, map, "lost")) seen[1] = true;
    }

    try testing.expect(seen[0] and seen[1]);
    // Without a leader the same main binds are listed unreachable.
    const bare = try parseConfig(x, "{ \"main\": { \"z\": \"zoom\" } }");
    const no_leader = try collect(x, .{ .config = bare }, &.{});
    for ((try listJson(x, no_leader, 1, null)).object.get("binds").?.array.items) |item| {
        if (eq(u8, item.object.get("map").?.string, main))
            try testing.expect(!item.object.get("reachable").?.bool);
    }
}

/// `why` is set for two binds that clash, and only then.
fn expectInvalid(text: []const u8, key: []const u8, why: ?[]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const bad = (try invalid(
        arena.allocator(),
        try parseConfig(arena.allocator(), text),
        .file,
    )) orelse return error.TestExpectedInvalid;
    try testing.expectEqualStrings(key, bad.key);
    try testing.expectEqual(why != null, bad.conflict);
    if (why) |w|
        try testing.expectEqualStrings(w, bad.why.?)
    else
        try testing.expect(bad.why == null);
}

test "config check: overlaps name both keys, unknown actions and duplicate keys fail, maps and args are objects" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    try testing.expect(try invalid(x, .{}, .file) == null);
    try testing.expect(
        try invalid(x, .{ .leader = "ctrl+b", .timeout_ms = 0, .menu_delay_ms = 0 }, .file) == null,
    );

    try testing.expect((try invalid(x, .{ .leader = "escape" }, .file)) != null);
    try testing.expect((try invalid(x, .{ .mod = "hyper" }, .file)) != null);
    try testing.expect((try invalid(x, .{ .timeout_ms = 99 }, .file)) != null);
    try testing.expect((try invalid(x, .{ .start = "visual" }, .file)) != null);
    try expectInvalid(
        "{ \"main\": { \"g\": \"zoom\", \"g g\": \"detach\" } }",
        "main.\"g g\"",
        "overlaps \"g\"",
    );

    try expectInvalid(
        "{ \"maps\": { \"git\": { \"O\": \"zoom\", \"shift+o\": \"detach\" } } }",
        "maps.\"git\".\"shift+o\"",
        "overlaps \"O\"",
    );

    // Merged, binds of different files may overlap: the higher file's wins.
    try testing.expect(
        try invalid(
            x,
            try parseConfig(x, "{ \"main\": { \"g\": \"zoom\", \"g g\": \"detach\" } }"),
            .merged,
        ) == null,
    );

    try expectInvalid("{ \"root\": { \"mod+x\": \"rm-rf\" } }", "root.\"mod+x\"", null);
    try expectInvalid("{ \"root\": { \"mod+x\": \"pane.nope\" } }", "root.\"mod+x\"", null);
    try expectInvalid("{ \"maps\": { \"git\": { \"x\": true } } }", "maps.\"git\".\"x\"", null);
    try expectInvalid(
        "{ \"maps\": { \"git\": { \"x\": { \"do\": \"zoom\", \"when\": [] } } } }",
        "maps.\"git\".\"x\"",
        null,
    );

    try expectInvalid("{ \"root\": { \"leader x\": \"zoom\" } }", "root.\"leader x\"", null);
    try expectInvalid(
        "{ \"root\": { \"mod+x\": { \"exec\": [\"venom\", \"--pane={pane}\"] } } }",
        "root.\"mod+x\"",
        null,
    );

    try expectInvalid("{ \"maps\": { \"root\": { \"x\": \"zoom\" } } }", "maps.\"root\"", null);
    try expectInvalid(
        "{ \"labels\": { \"main\": { \"w\": \"\" } } }",
        "labels.\"main\".\"w\"",
        null,
    );

    try expectInvalid(
        "{ \"app\": { \"claude\": { \"pass\": [\"mod+\"] } } }",
        "app.\"claude\".pass.0",
        null,
    );

    try expectInvalid(
        "{ \"app\": { \"claude\": { \"pass\": [\"mod+w n\"] } } }",
        "app.\"claude\".pass.0",
        null,
    );

    // A key written twice in one map, `true`, an unknown field or args that
    // are not an object are not valid JSON for the config.
    try testing.expectError(
        error.Unreadable,
        parseConfig(x, "{ \"root\": { \"mod+x\": \"zoom\", \"mod+x\": \"detach\" } }"),
    );

    try testing.expectError(error.Unreadable, parseConfig(x, "{ \"root\": { \"mod+x\": true } }"));
    try testing.expectError(
        error.Unreadable,
        parseConfig(x, "{ \"root\": { \"mod+x\": { \"do\": \"zoom\", \"when\": [] } } }"),
    );

    try testing.expectError(
        error.Unreadable,
        parseConfig(
            x,
            "{ \"main\": { \"x\": { \"do\": \"pane.popup\", \"args\": [\"gitui\"] } } }",
        ),
    );

    // A good one: verbs with object args, exec, maps entered by a bind, labels, apps.
    const good = try parseConfig(x,
        \\{ "leader": "ctrl+b", "start": "git",
        \\  "root": { "mod+g": "map git", "mod+e": { "exec": ["lazygit-float", "{pane}"], "label": "lazygit" } },
        \\  "main": { "v s": { "do": "pane.attention", "args": { "pane": "{pane}", "clear": true }, "label": "seen", "short": "seen" },
        \\            "v f": { "do": "focus", "args": { "when": { "app": "tasks" } } } },
        \\  "maps": { "git": { "s": { "do": "pane.popup", "args": { "argv": ["gitui"] }, "label": "status" } } },
        \\  "labels": { "main": { "v": "venom" } },
        \\  "app": { "claude": { "pass": ["mod+p"], "hints": { "shift+tab": "mode" } } } }
    );

    try testing.expect(try invalid(x, good, .file) == null);
    const all = try collect(x, .{ .config = good }, &.{});
    const keys = [_]Chord{ parseChord("v").?, parseChord("s").? };
    const s = all.keymap.lookup(main, &keys, null).exact;
    try testing.expectEqualStrings("pane.attention", s.target.do.name);
    try testing.expectEqualStrings("venom", all.keymap.levelLabel(main, keys[0..1]).?);
    try testing.expectEqualStrings(
        "pane.popup",
        all.keymap.lookup("git", &.{parseChord("s").?}, null).exact.target.do.name,
    );

    // The tag-addressed action survives the trip through a bind and JSON.
    const f = all.keymap.lookup(main, &.{ parseChord("v").?, parseChord("f").? }, null).exact;
    const list = try listJson(x, all, 1, null);
    const back = (try fromList(x, list)).?;
    try testing.expectEqualStrings("git", back.start);
    try testing.expectEqual(all.keymap.binds.len, back.keymap.binds.len);
    const f2 = back.keymap.lookup(main, &.{ parseChord("v").?, parseChord("f").? }, null).exact;
    try testing.expect(std.meta.eql(commandOf(f.target.do).?, commandOf(f2.target.do).?));
    try testing.expectEqualStrings(
        "focus --when app=tasks",
        commandName(commandOf(f2.target.do).?),
    );

    // keys.app comes back for the screen: what claude keeps, and its hints.
    const claude = appKeys(back.apps, "claude").?;
    try testing.expect(
        claude.passes(parseChord("alt+p").?) and !claude.passes(parseChord("alt+t").?),
    );

    try testing.expectEqualStrings("shift+tab", claude.hints[0].key);
    try testing.expectEqualStrings("mode", claude.hints[0].label);
}

test "the built-in binds parse, with known actions and no clash" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    const builtin = try parseConfig(x, builtin_json);
    const leader: Config = .{ .leader = "ctrl+b" };
    var binds: std.ArrayList(Bind) = .empty;
    var levels: std.ArrayList(Level) = .empty;
    if (try configBinds(
        x,
        builtin,
        .{ .source = .builtin, .vars = leader.settings().vars(), .strict = true },
        &binds,
        &levels,
    )) |bad| {
        std.debug.print("bad: {s}\n", .{bad.key});
        return error.TestUnexpectedResult;
    }

    const all = try collect(x, .{ .config = leader }, &.{});
    try testing.expectEqual(@as(usize, 0), all.keymap.problems.len);
    try testing.expectEqualStrings("go", all.keymap.levels[1].section.?);
    try testing.expectEqualStrings("zoom", builtinLabel("zoom").?);
    // `config check` passes the defaults as a config (`leader Q` needs a leader).
    var checked = builtin;
    checked.leader = "ctrl+b";
    if (try invalid(x, checked, .file)) |bad| {
        std.debug.print("bad: {s}\n", .{bad.key});
        return error.TestUnexpectedResult;
    }

    // No leader by default: every action is a direct `mod` bind in root.
    const none = try collect(x, .{}, &.{});
    const km = &none.keymap;
    for ([_][2][]const u8{
        .{ "alt+h", "focus-left" },         .{ "alt+L", "swap-right" },
        .{ "alt+left", "focus-left" },      .{ "alt+down", "focus-down" },
        .{ "alt+up", "focus-up" },          .{ "alt+right", "focus-right" },
        .{ "alt+shift+left", "swap-left" }, .{ "alt+shift+down", "swap-down" },
        .{ "alt+shift+up", "swap-up" },     .{ "alt+shift+right", "swap-right" },
        .{
            "alt+3",
            "workspace-3",
        },
        .{
            "alt+shift+3",
            "pane-to-workspace",
        },
        .{ "alt+#", "pane-to-workspace" },  .{ "alt+t", "open-terminal" },
        .{ "alt+p", "pane.popup" },         .{ "alt+q", "close-pane" },
        .{ "alt+d", "pane.popup" },
        .{
            "alt+v",
            "toggle-pane-float",
        },
        .{ "alt+z", "zoom" },               .{ "alt+n", "pane.popup" },
        .{ "alt+m", "minimize-pane" },      .{ "alt+M", "restore-pane" },
        .{
            "alt+<",
            "pane-to-prev-screen",
        },
        .{
            "alt+>",
            "pane-to-next-screen",
        },
        .{ "alt+/", "all-keys" },           .{ "alt+Q", "quit" },
        .{ "alt+,", "pane.popup" },
        .{
            "alt+shift+,",
            "pane-to-prev-screen",
        },
        .{ "alt+D", "detach" },
    }) |want| try testing.expectEqualStrings(
        want[1],
        km.lookup(root, &.{parseChord(want[0]).?}, null).exact.target.do.name,
    );

    try testing.expect(km.lookup(root, &.{parseChord("alt+r").?}, null).exact.target == .map);
    try testing.expectEqualStrings(
        lock_map,
        km.lookup(root, &.{parseChord("alt+escape").?}, null).exact.target.map.name,
    );

    const w2 = km.lookup(root, &.{ parseChord("alt+w").?, parseChord("2").? }, null).exact;
    try testing.expectEqualStrings("workspace-here", w2.target.do.name);
    // The drawer keys: a level of their own.
    const drawers = [_]Chord{parseChord("alt+e").?};
    try testing.expectEqualStrings("drawers", km.levelLabel(root, &drawers).?);
    for ([_][2][]const u8{
        .{ "h", "toggle-left-drawer" },
        .{ "left", "toggle-left-drawer" },
        .{ "l", "toggle-right-drawer" },
        .{ "right", "toggle-right-drawer" },
    }) |want| try testing.expectEqualStrings(
        want[1],
        km.lookup(root, &.{ drawers[0], parseChord(want[0]).? }, null).exact.target.do.name,
    );
    // The palette and the launchpad, each found by its action too.
    for ([_]struct { []const u8, Local, Local }{
        .{ "alt+p", .open_palette, .open_launchpad },
        .{ "alt+d", .open_launchpad, .open_palette },
        .{ "alt+n", .open_notifications, .open_settings },
        .{ "alt+,", .open_settings, .open_notifications },
        .{ "alt+r", .resize_mode, .open_palette },
    }) |want| {
        const b = km.lookup(root, &.{parseChord(want[0]).?}, null).exact;
        try testing.expect(want[1].shortcut().?.is(b));
        try testing.expect(!want[2].shortcut().?.is(b));
    }
    // Readline and agent CLI keys stay with the pane.
    for ([_][]const u8{
        "alt+enter",
        "alt+b",
        "alt+f",
        "alt+backspace",
        "alt+.",
    }) |k| try testing.expect(km.lookup(root, &.{parseChord(k).?}, null) == .none);

    // A raw attach detaches on `ESC D`, and on nothing else of that form.
    try testing.expect(rawDetach(km, 'D'));
    for ("dQq[O\x04") |b| try testing.expect(!rawDetach(km, b));
    // Or on its Kitty form, a press only.
    for ([_][]const u8{
        "\x1b[100;4u",
        "\x1b[100:68;4u",
        "\x1b[100;4:1u",
        "\x1b[100;68u",
        "\x1b[100:68:100;4;68u",
    }) |b| try testing.expect(rawKittyDetach(km, b));

    for ([_][]const u8{
        "\x1b[100;3u",
        "\x1b[100;4:3u",
        "\x1b[100u",
        "\x1b[100;4",
        "\x1b[1;4D",
        "\x1b[100;36u",
    }) |b| try testing.expect(!rawKittyDetach(km, b));
}

test "the built-in popups run the server's own venomx and stay when they fail" {
    // A stale venomx on PATH would otherwise run in them and exit at once.
    var popups: usize = 0;
    for (builtinList()) |b| if (b.target == .do and eq(u8, b.target.do.name, "pane.popup")) {
        const args = b.target.do.args;
        try testing.expectEqualStrings("{venomx}", json.str(args, "program").?);
        try testing.expectEqualStrings("keep_failed", json.str(args, "on_exit").?);
        popups += 1;
    };
    try testing.expectEqual(@as(usize, 4), popups);
}

test "a shifted key: its shift+ spelling first, unless the character's bind is stronger" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const x = arena.allocator();
    const r: Router = .{};
    const alt_shift: Mods = .{ .alt = true, .shift = true };
    // German layout, Kitty input: shift+7 types `/`, shift+, types `;`.
    const builtin = (try collect(x, .{}, &.{})).keymap;
    try testing.expect(
        chordOf(
            &r,
            &builtin,
            null,
            '7',
            alt_shift,
            '/',
            null,
            null,
        ).eql(parseChord("alt+shift+7").?),
    );

    try testing.expect(
        chordOf(
            &r,
            &builtin,
            null,
            ',',
            alt_shift,
            ';',
            null,
            null,
        ).eql(parseChord("alt+shift+,").?),
    );

    const user = (try collect(
        x,
        .{ .config = try parseConfig(x, "{ \"root\": { \"mod+/\": \"zoom\" } }") },
        &.{},
    )).keymap;

    try testing.expect(
        chordOf(&r, &user, null, '7', alt_shift, '/', null, null).eql(parseChord("alt+/").?),
    );

    try testing.expect(
        chordOf(&r, &user, null, ',', alt_shift, ';', null, null).eql(parseChord("alt+shift+,").?),
    );

    // AZERTY, Kitty input: the 1 key types `&`, shift+1 types `1`. A user
    // bind of `alt+1` is the unshifted key's; `alt+shift+1` still moves.
    const digit = (try collect(
        x,
        .{ .config = try parseConfig(x, "{ \"root\": { \"mod+1\": \"zoom\" } }") },
        &.{},
    )).keymap;
    for ([_]struct { Mods, []const u8 }{
        .{ alt_shift, "alt+shift+1" },
        .{ .{ .alt = true }, "alt+1" },
    }) |case| try testing.expect(
        chordOf(&r, &digit, null, '&', case[0], '1', null, '1').eql(parseChord(case[1]).?),
    );
}

test "key syntax: chords, sequences, normalization" {
    try testing.expect(parseChord("ctrl+space").?.eql(.{ .cp = ' ', .mods = .{ .ctrl = true } }));
    try testing.expect(parseChord("ctrl+@").?.eql(parseChord("ctrl+space").?));
    try testing.expect(
        parseChord("alt+shift+left").?.eql(
            .{ .cp = named_base + 2, .mods = .{ .alt = true, .shift = true } },
        ),
    );

    try testing.expect(parseChord("%").?.eql(.{ .cp = '%' }));
    try testing.expect(parseChord("shift+o").?.eql(parseChord("O").?));
    try testing.expect(parseChord("ctrl++").?.eql(.{ .cp = '+', .mods = .{ .ctrl = true } }));
    try testing.expect(parseChord("+").?.eql(.{ .cp = '+' }));
    try testing.expect(parseChord("PageUp").?.eql(parseChord("page_up").?));
    try testing.expect(
        parseChord("") == null and parseChord("ctrl+") == null and parseChord(
            "ctrl+ctrl+a",
        ) == null and parseChord("hyper+a") == null and parseChord("ab") == null,
    );

    const s = parseSequence("a  ctrl+b %").?;
    try testing.expectEqual(@as(u8, 3), s.len);
    try testing.expect(parseSequence("a b c d e") == null and parseSequence("  ") == null);
    const text = try s.text(testing.allocator);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("a ctrl+b %", text);
    // Legacy and Kitty input of one key compare equal.
    try testing.expect(fromKey('@', .{ .ctrl = true }, null, null).eql(parseChord("ctrl+space").?));
    try testing.expect(fromKey('5', .{ .shift = true }, '%', "%").eql(parseChord("%").?));
    try testing.expect(fromKey('o', .{ .shift = true }, null, null).eql(parseChord("O").?));
    try testing.expect(fromKey(9, .{ .shift = true }, null, null).eql(parseChord("shift+tab").?));
    try testing.expect(
        legacyDeliverable(
            parseChord("ctrl+space").?,
        ) and legacyDeliverable(
            parseChord("ctrl+b").?,
        ) and legacyDeliverable(parseChord("alt+x").?),
    );

    try testing.expect(
        !legacyDeliverable(
            parseChord("ctrl+shift+a").?,
        ) and !legacyDeliverable(
            parseChord("super+a").?,
        ) and !legacyDeliverable(parseChord("ctrl+1").?),
    );

    try testing.expectEqual(@as(?u8, 0), legacyByte(parseChord("ctrl+space").?));
    try testing.expectEqual(@as(?u8, 2), legacyByte(parseChord("ctrl+b").?));
}

test "tag-addressed actions: parse, canonical name, interned" {
    const c = parseCommand("stash-toggle  --when app=tasks --when lane=a").?;
    try testing.expectEqualStrings("stash-toggle --when app=tasks,lane=a", commandName(c));
    try testing.expect(std.meta.eql(parseCommand(commandName(c)).?, c));
    const act = tagAction(c.tagged);
    try testing.expect(act.verb == .stash_toggle and act.when.len == 2);
    try testing.expectEqualStrings("lane", act.when[1].key);
    try testing.expect(tagAction(parseCommand("focus --when app=tasks").?.tagged).verb == .focus);
    for ([_][]const u8{
        "focus",
        "focus --when",
        "focus --when app",
        "focus --when Bad=x",
        "focus app=tasks",
        "zoom --when a=b",
    }) |bad|
        try testing.expect(parseCommand(bad) == null);
}

test "a status click is written as a bind: an action name, do with args, exec, or false" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const read = struct {
        fn f(x: std.mem.Allocator, text: []const u8) !?Target {
            const c = try cfg_json.parseValue(ConfigClick, x, text, null);
            return clickTarget(x, try configClick(x, c) orelse return null);
        }
    }.f;

    try testing.expectEqualStrings("zoom", (try read(a, "\"zoom\"")).?.do.name);
    const split = (try read(
        a,
        "{\"do\":\"pane.split\",\"args\":{\"axis\":\"cols\"},\"label\":\"split\"}",
    )).?;
    try testing.expectEqualStrings("cols", split.do.args.?.object.get("axis").?.string);
    try testing.expectEqual(2, (try read(a, "{\"exec\":[\"htop\",\"-t\"]}")).?.exec.len);
    try testing.expect(try configClick(a, .off) == null);
    // Both do and exec, an unknown action, or neither: not a target.
    try testing.expect(try read(a, "{\"do\":\"zoom\",\"exec\":[\"x\"]}") == null);
    try testing.expect(try read(a, "\"no-such-action\"") == null);
    try testing.expect(try clickTarget(a, .{}) == null);
}
