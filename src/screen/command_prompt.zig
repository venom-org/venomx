//! The `:` command prompt's completion logic: what the typed line matches
//! (the screen's command names and venomx's schema verbs), what `tab`
//! completes it to, the selected verb's flags with their defaults, and the
//! params a schema verb line sends, and the line a verb's success shows.
//! No drawing and no I/O.

const std = @import("std");
const fuzzy = @import("../core/root.zig").fuzzy;
const s = @import("proto").schema;
const keys = @import("../core/root.zig").keys;
const manifest = @import("../manifest.zig");
const eq = std.mem.eql;

/// The longest line the prompt takes, in bytes.
pub const max_line = 512;
/// Lines kept for `ctrl+p`.
pub const max_history = 50;

/// One completion: a command name of the screen (`split-right`) or a
/// schema verb (`pane.split`), with a one-line description and the grant
/// it needs (`local` for actions of this screen only).
pub const Candidate = struct {
    name: []const u8,
    summary: []const u8,
    grant: []const u8,
    /// The schema verb whose flags the line takes; null for a command name.
    verb: ?*const s.Verb = null,
    /// A schema verb that exactly one key action sends: that action's
    /// name. The action is its entry, so the verb is listed only when the
    /// action is not (and found when typed whole).
    folded: ?[]const u8 = null,
};

/// What the focused pane gives as defaults: `--pane`, `--workspace`, `--session`.
pub const Context = struct {
    pane: ?[]const u8 = null,
    workspace: ?[]const u8 = null,
    session: ?[]const u8 = null,

    fn of(self: Context, name: []const u8) ?[]const u8 {
        if (eq(u8, name, "pane")) return self.pane;
        if (eq(u8, name, "workspace")) return self.workspace;
        if (eq(u8, name, "session")) return self.session;
        return null;
    }
};

/// The first word of the line, and whether the cursor (the line's end) is
/// still in it.
pub fn head(line: []const u8) struct { word: []const u8, typing: bool } {
    const start = std.mem.indexOfNone(u8, line, " ") orelse return .{ .word = "", .typing = true };
    const rest = line[start..];
    const end = std.mem.indexOfScalar(u8, rest, ' ') orelse return .{
        .word = rest,
        .typing = true,
    };
    return .{ .word = rest[0..end], .typing = false };
}

fn label(c: keys.Command) []const u8 {
    return keys.builtinLabel(keys.commandName(c)) orelse "";
}

fn schemaVerb(name: []const u8) ?*const s.Verb {
    for (manifest.model.verbs) |*v| if (eq(u8, v.name, name)) return v;
    return null;
}

/// A schema verb the prompt offers: not a stream.
fn offered(v: *const s.Verb) bool {
    return !v.streams;
}

/// A verb's description as one line: its summary's first sentence.
fn summaryOf(v: *const s.Verb) []const u8 {
    return if (eq(u8, v.summary, v.name)) "" else firstSentence(v.summary);
}

/// `text` up to its first sentence end (". "), without the full stop.
pub fn firstSentence(text: []const u8) []const u8 {
    const end = std.mem.indexOf(u8, text, ". ") orelse text.len;
    return std.mem.trimEnd(u8, text[0..end], ".");
}

/// What a command name does: its key label, or a line of its own where
/// the label alone says too little (or there is none).
fn commandSummary(c: keys.Command) []const u8 {
    switch (c) {
        .local => |l| switch (l) {
            .detach => return "detach this screen; the session keeps running",
            .lock => return "pass every key to the pane until mod+escape (or the leader then Q)",
            .insert => return "leave normal mode: keys go to the pane",
            .normal_mode => return "normal mode: the map's keys run without the prefix",
            .zoom => return "zoom the focused pane, on this screen only",
            .session_next => return "next session, for every screen of this one",
            .session_prev => return "previous session, for every screen of this one",
            .session_next_here => return "next session, for this screen only",
            .session_prev_here => return "previous session, for this screen only",
            .send_leader => return "send the prefix key to the pane",
            .clear_selection => return "clear this screen's selection",
            .focus_next => return "focus the next pane",
            .focus_prev => return "focus the previous pane",
            .workspace_picker => return "every workspace of the session: go to, rename or close one",
            .session_picker => return "every session: go to, rename or close one",
            .copy_mode => return "select and copy with vi keys",
            .focus_attention => return "the next pane that needs attention, in any session",
            .all_keys => return "every key, to search and to run",
            .toggle_floats => return "show or hide the floats, on this screen only",
            .workspace_next => return "next workspace",
            .workspace_prev => return "previous workspace",
            .workspace_last => return "the workspace this screen showed before",
            .rename_workspace => return "rename the current workspace",
            .rename_session => return "rename the current session",
            .close_session => return "close the current session; one with panes asks first",
            .new_session => return "a new session with a shell; this screen switches to it",
            .new_session_options => return "a new session, asking first for its name and the " ++
                "shell's working directory",
            .quit => return "stop the server: every pane ends; asks first while panes run",
            .scroll_line_up => return "scroll up a line",
            .scroll_line_down => return "scroll down a line",
            .scroll_page_up => return "scroll up a page",
            .scroll_page_down => return "scroll down a page",
            .scroll_bottom => return "scroll to the bottom",
            .scroll_prev_command => return "scroll to the previous prompt",
            .scroll_next_command => return "scroll to the next prompt",
            .dismiss_popup => return "close the focused popup",
            .toggle_left_drawer => return "open or close the session's left drawer here; " ++
                "with none, a shell in it",
            .toggle_right_drawer => return "open or close the session's right drawer here; " ++
                "with none, a shell in it",
            .open_palette => return "go to anything or run any action, by typing its name",
            .open_launchpad => return "start an app",
            .open_notifications => return "the notification centre",
            .open_settings => return "every config key, changed live",
            .resize_mode => return "resize the focused pane with h j k l until enter",
            .toggle_gaps => return "turn the gaps around tiles off or on, on every screen",
            .pane_to_next_screen => return "move the focused pane to the workspace the next " ++
                "screen shows",
            .pane_to_prev_screen => return "move the focused pane to the workspace the previous " ++
                "screen shows",
            .swap_screens => return "exchange workspaces with the next screen",
            .notify_open => return "open the newest toast: go to the pane it is about",
            .notify_dismiss => return "dismiss the newest toast",
            inline .notify_act_1,
            .notify_act_2,
            .notify_act_3,
            .notify_act_4,
            => |x| return comptime "invoke the newest toast's action " ++
                @tagName(x)["notify_act_".len..],
            inline .workspace_1,
            .workspace_2,
            .workspace_3,
            .workspace_4,
            .workspace_5,
            .workspace_6,
            .workspace_7,
            .workspace_8,
            .workspace_9,
            => |w| return comptime "go to workspace " ++
                @tagName(w)["workspace_".len..],
            else => {},
        },
        .verb => |v| switch (v) {
            .split_right => return "a shell to the right of the focused pane",
            .split_down => return "a shell below the focused pane",
            .close_pane => return "stop the focused pane's program and remove the pane",
            .new_workspace => return "a new workspace with a shell",
            .close_workspace => return "close the current workspace and what is in it",
            .new_float => return "a shell in a float over the tiles",
            .even_out => return "give every split of the workspace equal shares",
            .resize_left => return "move the divider left",
            .resize_right => return "move the divider right",
            .resize_up => return "move the divider up",
            .resize_down => return "move the divider down",
            .toggle_pane_float => return "float the focused pane, or tile the focused float",
            .pane_to_workspace => return "move the focused pane to a workspace: " ++
                "pane-to-workspace <n> [--follow]",
            .workspace_here => return "show a workspace on this screen: workspace-here <n>",
            .open_terminal => return "a shell after the last tiled pane, where the focused one is",
            .minimize_pane => return "put the focused pane away: it runs on, listed in the " ++
                "status line",
            .restore_pane => return "bring back the pane minimized last, or: restore-pane <pane>",
            .pane_flip => return "turn the focused pane's split between side by side and stacked",
            else => {},
        },
        .tagged => {},
    }

    const l = label(c);
    return if (l.len > 0) l else keys.commandName(c);
}

/// The key action that sends schema verb `name`, when exactly one does.
fn oneAction(name: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    inline for (comptime std.enums.values(keys.Verb)) |v| {
        if (eq(u8, v.wire(), name)) {
            if (found != null) return null;
            found = keys.commandName(.{ .verb = v });
        }
    }
    return found;
}

/// Every candidate, command names first, each group in name order. A
/// schema verb one key action sends is `folded` into that action.
pub fn all(a: std.mem.Allocator) ![]Candidate {
    var out: std.ArrayList(Candidate) = .empty;
    errdefer out.deinit(a);
    inline for (comptime std.enums.values(keys.Local)) |l| {
        const c: keys.Command = .{ .local = l };
        try out.append(
            a,
            .{ .name = keys.commandName(c), .summary = commandSummary(c), .grant = "local" },
        );
    }

    inline for (comptime std.enums.values(keys.Verb)) |v| {
        const c: keys.Command = .{ .verb = v };
        const sv = schemaVerb(v.wire()).?;
        try out.append(
            a,
            .{
                .name = keys.commandName(c),
                .summary = commandSummary(c),
                .grant = @tagName(sv.grant),
            },
        );
    }

    try out.append(
        a,
        .{
            .name = "focus",
            .summary = "focus the pane with these tags: --when k=v",
            .grant = "local",
        },
    );

    try out.append(
        a,
        .{
            .name = "stash-toggle",
            .summary = "stash or show the panes with these tags: --when k=v",
            .grant = "local",
        },
    );

    try out.append(
        a,
        .{
            .name = "toggle-segment",
            .summary = "show or hide a status segment by id",
            .grant = "local",
        },
    );

    const commands = out.items.len;
    std.mem.sort(Candidate, out.items, {}, byName);
    for (manifest.model.verbs) |*v| if (offered(v)) try out.append(
        a,
        .{
            .name = v.name,
            .summary = summaryOf(v),
            .grant = @tagName(v.grant),
            .verb = v,
            .folded = oneAction(v.name),
        },
    );

    std.mem.sort(Candidate, out.items[commands..], {}, byName);
    return out.toOwnedSlice(a);
}

fn byName(_: void, x: Candidate, y: Candidate) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// The candidates for `line`: while the first word is typed, those whose
/// name holds it as a fuzzy subsequence, best match first (ties keep
/// `from`'s order); after it, the one it names exactly, if any. Borrows
/// `from`.
pub fn matches(a: std.mem.Allocator, from: []const Candidate, line: []const u8) ![]Candidate {
    const h = head(line);
    var out: std.ArrayList(Candidate) = .empty;
    errdefer out.deinit(a);
    if (!h.typing) {
        for (from) |c| if (eq(u8, c.name, h.word)) try out.append(a, c);
        return out.toOwnedSlice(a);
    }
    // One entry per thing: a folded verb only where its action is not.
    if (h.word.len == 0) {
        for (from) |c| if (c.folded == null) try out.append(a, c);
        return out.toOwnedSlice(a);
    }
    const Scored = struct { c: Candidate, score: i32 };
    var scored: std.ArrayList(Scored) = .empty;
    defer scored.deinit(a);
    for (from) |c| {
        if (c.folded) |action| if (fuzzy.score(action, h.word) != null) continue;
        if (fuzzy.score(c.name, h.word)) |x| try scored.append(a, .{ .c = c, .score = x });
    }
    // A stable sort, so equal scores keep commands before verbs, by name.
    std.sort.insertion(Scored, scored.items, {}, struct {
        fn f(_: void, x: Scored, y: Scored) bool {
            return x.score > y.score;
        }
    }.f);
    try out.ensureTotalCapacity(a, scored.items.len);
    for (scored.items) |x| out.appendAssumeCapacity(x.c);
    return out.toOwnedSlice(a);
}

/// Which bytes of `name` the typed `word` matches, left to right and
/// ignoring ASCII case, as a mask over the first 64 bytes; drawn bold.
pub fn hits(name: []const u8, word: []const u8) u64 {
    var mask: u64 = 0;
    var k: usize = 0;
    for (name[0..@min(name.len, 64)], 0..) |ch, i| {
        if (k == word.len) break;
        if (std.ascii.toLower(ch) != std.ascii.toLower(word[k])) continue;
        mask |= @as(u64, 1) << @intCast(i);
        k += 1;
    }
    return if (k == word.len) mask else 0;
}

/// The status line for a verb the prompt ran that succeeded: `<verb> ok`,
/// then up to three of the result's top-level fields (`pane p7`, `3
/// panes`, `1 pane`), cut to fit `buf`.
pub fn okLine(buf: []u8, verb: []const u8, result: std.json.Value) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.print("{s} ok", .{verb}) catch return buf[0..w.end];
    if (result != .object) return buf[0..w.end];
    var shown: usize = 0;
    var it = result.object.iterator();
    while (it.next()) |e| {
        if (shown == 3) break;
        const k = e.key_ptr.*;
        const before = w.end;
        const ok = switch (e.value_ptr.*) {
            .string => |x| if (x.len > 0 and x.len <= 40)
                w.print(" · {s} {s}", .{ k, x })
            else
                continue,
            .integer => |x| w.print(" · {s} {d}", .{ k, x }),
            .bool => |x| w.print(" · {s} {}", .{ k, x }),
            .array => |x| w.print(" · {d} {s}", .{ x.items.len, if (x.items.len == 1 and
                k.len > 1 and
                k[k.len - 1] == 's') k[0 .. k.len - 1] else k }),
            else => continue,
        };
        ok catch {
            w.end = before;
            break;
        };
        shown += 1;
    }
    return buf[0..w.end];
}

/// What `enter` runs for `line` with the `sel`-th match selected: while
/// the first word is still typed, the selected candidate's name (so `new`
/// with `new-workspace` selected runs `new-workspace`), unless the word already
/// names a command and the selection was not moved. Null: run the line as
/// typed. Borrows `from`.
pub fn chosenName(
    a: std.mem.Allocator,
    from: []const Candidate,
    line: []const u8,
    sel: usize,
) !?[]const u8 {
    const h = head(line);
    if (!h.typing or h.word.len == 0) return null;
    const found = try matches(a, from, line);
    defer a.free(found);
    if (found.len == 0) return null;
    const pick = @min(sel, found.len - 1);
    if (pick == 0) for (found) |c| if (eq(u8, c.name, h.word)) return null;
    return found[pick].name;
}

/// What `tab` makes of `line` with `chosen` selected: the first word
/// becomes its name (plus a space when it takes flags); in a later word
/// that starts with `--`, the first of its flags with that prefix not yet
/// given. Null when there is nothing to complete. Caller owns the result.
pub fn complete(a: std.mem.Allocator, line: []const u8, chosen: ?Candidate) !?[]u8 {
    const c = chosen orelse return null;
    const h = head(line);
    if (h.typing) {
        const takes = if (c.verb) |v|
            v.params.len > 0
        else
            std.mem.indexOfScalar(u8, c.summary, ':') != null or eq(u8, c.name, "toggle-segment");
        return try std.fmt.allocPrint(a, "{s}{s}", .{ c.name, if (takes) " " else "" });
    }
    const v = c.verb orelse return null;
    const cut = (std.mem.lastIndexOfScalar(u8, line, ' ') orelse return null) + 1;
    const word = line[cut..];
    if (!std.mem.startsWith(u8, word, "--") or std.mem.indexOfScalar(u8, word, '=') != null)
        return null;
    for (v.params) |p| {
        if (!std.mem.startsWith(u8, p.name, word[2..]) or given(line[0..cut], p.name)) continue;
        return try std.fmt.allocPrint(a, "{s}--{s} ", .{ line[0..cut], p.name });
    }
    return null;
}

fn given(line: []const u8, name: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, line, ' ');
    while (it.next()) |w| {
        if (!std.mem.startsWith(u8, w, "--")) continue;
        const n = w[2..(std.mem.indexOfScalar(u8, w, '=') orelse w.len)];
        if (eq(u8, n, name)) return true;
    }
    return false;
}

/// One flag of the selected verb, as the prompt lists it.
pub const Flag = struct {
    name: []const u8,
    /// `string`, `integer`, ...
    kind: []const u8,
    /// The values a string flag takes, when the schema lists them.
    choices: ?[]const []const u8 = null,
    /// The value it takes when not given: the focused pane's, the
    /// schema default, or none.
    default: ?[]const u8,
    source: enum { typed, context, schema, required, optional },
};

/// The flags of `v`, given ones first marked `typed`; required first, then
/// in schema order. Borrows `v`, `ctx` and `line`; caller owns the slice.
pub fn flags(a: std.mem.Allocator, v: *const s.Verb, ctx: Context, line: []const u8) ![]Flag {
    var out: std.ArrayList(Flag) = .empty;
    errdefer out.deinit(a);
    for ([_]bool{ true, false }) |required| for (v.params) |p| {
        if (p.required != required) continue;
        const kind = @tagName(p.type.kind);
        const f: Flag = if (given(line, p.name))
            .{
                .name = p.name,
                .kind = kind,
                .choices = p.type.choices,
                .default = null,
                .source = .typed,
            }
        else if (ctx.of(p.name)) |x|
            .{
                .name = p.name,
                .kind = kind,
                .choices = p.type.choices,
                .default = x,
                .source = .context,
            }
        else if (p.default) |d|
            .{
                .name = p.name,
                .kind = kind,
                .choices = p.type.choices,
                .default = std.mem.trim(u8, d, "\""),
                .source = .schema,
            }
        else
            .{
                .name = p.name,
                .kind = kind,
                .choices = p.type.choices,
                .default = null,
                .source = if (p.required) .required else .optional,
            };
        try out.append(a, f);
    };

    return out.toOwnedSlice(a);
}

pub const Args = union(enum) {
    /// The params as JSON object text; owned by the caller. Required
    /// `pane`, `workspace` and `session` not given are `{pane}` etc., filled
    /// in when the verb is sent.
    ok: []u8,
    /// Why the line cannot run; static or borrowed from the line.
    bad: struct { why: []const u8, what: []const u8 = "" },
};

/// The params of a schema verb line: `--name value`, `--name=value`, a
/// bare `--flag` for a boolean, values in double quotes when they hold
/// spaces, and JSON text for arrays and objects.
pub fn args(a: std.mem.Allocator, v: *const s.Verb, line: []const u8) !Args {
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const x = arena.allocator();
    var obj: std.json.ObjectMap = .empty;
    var words: std.ArrayList([]const u8) = .empty;
    if (split(x, &words, line)) |bad| return .{ .bad = .{ .why = bad } };
    var i: usize = 1;
    while (i < words.items.len) : (i += 1) {
        const w = words.items[i];
        if (!std.mem.startsWith(u8, w, "--") or w.len == 2)
            return .{ .bad = .{ .why = "expected a --flag at ", .what = w } };
        const eq_at = std.mem.indexOfScalar(u8, w, '=');
        const name = w[2..(eq_at orelse w.len)];
        const p = for (v.params) |*p| {
            if (eq(u8, p.name, name)) break p;
        } else return .{ .bad = .{ .why = "unknown flag ", .what = w } };
        var text: ?[]const u8 = if (eq_at) |at| w[at + 1 ..] else null;
        if (text == null) {
            const next = if (i + 1 < words.items.len) words.items[i + 1] else null;
            if (p.type.kind == .boolean and
                (next == null or std.mem.startsWith(u8, next.?, "--")))
            {
                text = "true";
            } else {
                text = next orelse return .{ .bad = .{ .why = "no value for ", .what = w } };
                i += 1;
            }
        }
        const value = parseValue(x, p.type, text.?) orelse return .{
            .bad = .{ .why = "bad value for ", .what = w },
        };
        try obj.put(x, p.name, value);
    }

    for (v.params) |p| {
        if (!p.required or obj.contains(p.name)) continue;
        const ph = if (eq(u8, p.name, "pane"))
            "{pane}"
        else if (eq(u8, p.name, "workspace"))
            "{workspace}"
        else if (eq(u8, p.name, "session"))
            "{session}"
        else
            return .{ .bad = .{ .why = "needs --", .what = p.name } };
        try obj.put(x, p.name, .{ .string = ph });
    }

    return .{ .ok = try std.json.Stringify.valueAlloc(a, std.json.Value{ .object = obj }, .{}) };
}

/// A prompt line of a command that takes arguments, as its bind args:
/// `pane-to-workspace 3` (`{"workspace":3}`), with `--follow`,
/// `--follow=true` or `--follow=false` for `args.follow`, and
/// `workspace-here 3`. `--workspace 3` also names the number.
/// `restore-pane p3` names a pane (`{"pane":"p3"}`); alone it takes no
/// args. Null for any other command.
pub fn lineArgs(a: std.mem.Allocator, line: []const u8) !?Args {
    const name = head(line).word;
    if (eq(u8, name, keys.commandName(.{ .verb = .restore_pane }))) return paneArg(a, line);
    const moves = eq(u8, name, keys.commandName(.{ .verb = .pane_to_workspace }));
    if (!moves and !eq(u8, name, keys.commandName(.{ .verb = .workspace_here }))) return null;
    var number: ?u32 = null;
    var follow: ?bool = null;
    var it = std.mem.tokenizeScalar(u8, line, ' ');
    _ = it.next();
    while (it.next()) |w| {
        const text = if (eq(u8, w, "--workspace"))
            it.next() orelse return .{ .bad = .{ .why = "no value for ", .what = w } }
        else if (std.mem.startsWith(u8, w, "--workspace="))
            w["--workspace=".len..]
        else
            w;
        if (moves and std.mem.startsWith(u8, w, "--follow")) {
            const v = w["--follow".len..];
            follow = if (v.len == 0 or eq(u8, v, "=true"))
                true
            else if (eq(u8, v, "=false"))
                false
            else
                return .{ .bad = .{ .why = "bad value for ", .what = w } };
        } else if (number == null and !std.mem.startsWith(u8, text, "--")) {
            number = std.fmt.parseInt(u32, text, 10) catch return .{
                .bad = .{ .why = "not a workspace number: ", .what = text },
            };
        } else return .{ .bad = .{ .why = "unexpected ", .what = w } };
    }

    const n = number orelse return .{ .bad = .{ .why = "needs a workspace number" } };
    if (follow) |f| return .{
        .ok = try std.fmt.allocPrint(a, "{{\"workspace\":{d},\"follow\":{}}}", .{ n, f }),
    };

    return .{ .ok = try std.fmt.allocPrint(a, "{{\"workspace\":{d}}}", .{n}) };
}

/// The pane after a command name, `p3` or `--pane p3`.
fn paneArg(a: std.mem.Allocator, line: []const u8) !?Args {
    var it = std.mem.tokenizeAny(u8, line, " =");
    _ = it.next();
    var word = it.next() orelse return null;
    if (eq(u8, word, "--pane"))
        word = it.next() orelse return .{ .bad = .{ .why = "no value for ", .what = word } };
    if (std.mem.startsWith(u8, word, "--"))
        return .{ .bad = .{ .why = "unexpected ", .what = word } };
    if (it.next()) |more| return .{ .bad = .{ .why = "unexpected ", .what = more } };
    return .{ .ok = try std.json.Stringify.valueAlloc(a, .{ .pane = word }, .{}) };
}

fn parseValue(a: std.mem.Allocator, t: s.Type, text: []const u8) ?std.json.Value {
    switch (t.kind) {
        .string => {
            if (t.choices) |ch| for (ch) |c| {
                if (eq(u8, c, text)) break;
            } else return null;
            return .{ .string = text };
        },
        .boolean => return if (eq(u8, text, "true"))
            .{ .bool = true }
        else if (eq(u8, text, "false"))
            .{ .bool = false }
        else
            null,
        .integer => return .{ .integer = std.fmt.parseInt(i64, text, 10) catch return null },
        .number => return .{ .float = std.fmt.parseFloat(f64, text) catch return null },
        .null => return if (eq(u8, text, "null")) .null else null,
        .array, .object => {
            const v = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch return null;
            const ok = if (t.kind == .array) v == .array else v == .object;
            return if (ok) v else null;
        },
    }
}

/// Words split on spaces; a word in `"..."` keeps spaces (no escapes). An error
/// text for an unclosed quote.
fn split(a: std.mem.Allocator, out: *std.ArrayList([]const u8), line: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i < line.len) {
        if (line[i] == ' ') {
            i += 1;
            continue;
        }
        // Only a word that starts with `"` is quoted, so JSON keeps its own.
        const word = if (line[i] == '"') blk: {
            const close = std.mem.indexOfScalarPos(
                u8,
                line,
                i + 1,
                '"',
            ) orelse return "unclosed quote";
            defer i = close + 1;
            break :blk line[i + 1 .. close];
        } else blk: {
            const end = std.mem.indexOfScalarPos(u8, line, i, ' ') orelse line.len;
            defer i = end;
            break :blk line[i..end];
        };
        out.append(a, word) catch return "out of memory";
    }
    return null;
}

/// `ctrl+p` / `ctrl+n` over the lines run before, newest last.
pub const History = struct {
    lines: std.ArrayList([]u8) = .empty,
    /// The entry shown, counted from the newest; null: the line being typed.
    at: ?usize = null,

    pub fn deinit(self: *History, a: std.mem.Allocator) void {
        for (self.lines.items) |l| a.free(l);
        self.lines.deinit(a);
    }

    /// Remember a run line; a repeat of the newest is not added twice.
    pub fn add(self: *History, a: std.mem.Allocator, line: []const u8) !void {
        self.at = null;
        if (line.len == 0) return;
        if (self.lines.items.len > 0 and eq(u8, self.lines.items[self.lines.items.len - 1], line))
            return;
        const owned = try a.dupe(u8, line);
        errdefer a.free(owned);
        if (self.lines.items.len == max_history) a.free(self.lines.orderedRemove(0));
        try self.lines.append(a, owned);
    }

    /// The older (`back`) or newer entry, or null past either end (newer
    /// past the newest returns to an empty line: "").
    pub fn step(self: *History, back: bool) ?[]const u8 {
        const n = self.lines.items.len;
        if (n == 0) return null;
        if (back) {
            const next = if (self.at) |x| x + 1 else 0;
            if (next >= n) return null;
            self.at = next;
        } else {
            const x = self.at orelse return null;
            if (x == 0) {
                self.at = null;
                return "";
            }
            self.at = x - 1;
        }
        return self.lines.items[n - 1 - self.at.?];
    }
};

test "matches: fuzzy, best first; after the first word only the exact one" {
    const t = std.testing;
    const a = t.allocator;
    const every = try all(a);
    defer a.free(every);
    const m = try matches(a, every, "split");
    defer a.free(m);
    try t.expect(m.len >= 3);
    try t.expectEqualStrings("split-down", m[0].name);
    try t.expectEqualStrings("split-right", m[1].name);
    try t.expectEqualStrings("spawn", m[0].grant);
    var holds = false;
    for (m) |c| holds = holds or eq(u8, c.name, "pane.split");
    try t.expect(holds);
    const loose = try matches(a, every, "pspl");
    defer a.free(loose);
    try t.expectEqualStrings("pane.split", loose[0].name);
    const none = try matches(a, every, "zzzq");
    defer a.free(none);
    try t.expectEqual(0, none.len);
    try t.expectEqual(0b1101, hits("pane", "pne"));
    const exact = try matches(a, every, "pane.kill --pane p1");
    defer a.free(exact);
    try t.expectEqual(1, exact.len);
    try t.expect(exact[0].verb != null);
    for (every) |c| try t.expect(!eq(u8, c.name, "events"));
}

test "matches: an action and the verb only it sends are one entry" {
    const t = std.testing;
    const a = t.allocator;
    const every = try all(a);
    defer a.free(every);
    const listed = try matches(a, every, "");
    defer a.free(listed);
    var actions: usize = 0;
    for (listed) |c| {
        if (c.verb == null) actions += 1;
        try t.expect(!eq(u8, c.name, "pane.flip") and !eq(u8, c.name, "pane.kill"));
    }
    // Commands first, then the verbs.
    for (listed[0..actions]) |c| try t.expect(c.verb == null);
    const flip = try matches(a, every, "pane-fl");
    defer a.free(flip);
    for (flip) |c| try t.expect(!eq(u8, c.name, "pane.flip"));
    // Typed as a verb its action does not match, it is there; a verb
    // several actions send stays listed.
    const typed = try matches(a, every, "pane.fl");
    defer a.free(typed);
    try t.expectEqualStrings("pane.flip", typed[0].name);
    const kill = try matches(a, every, "kill");
    defer a.free(kill);
    try t.expectEqualStrings("pane.kill", kill[0].name);
    var several = false;
    for (listed) |c| several = several or eq(u8, c.name, "pane.split");
    try t.expect(several);
}

test "every candidate has a one-line description" {
    const t = std.testing;
    const every = try all(t.allocator);
    defer t.allocator.free(every);
    for (every) |c| {
        errdefer std.debug.print("no description: {s}\n", .{c.name});
        try t.expect(c.summary.len > 0 and !eq(u8, c.summary, c.name));
        try t.expect(
            std.mem.indexOfScalar(
                u8,
                c.summary,
                '\n',
            ) == null and std.mem.indexOf(u8, c.summary, ". ") == null,
        );
    }
    try t.expectEqualStrings("Rename a workspace", firstSentence("Rename a workspace."));
}

test "okLine: the verb, then a few result fields" {
    const t = std.testing;
    const parsed = try std.json.parseFromSlice(
        std.json.Value,
        t.allocator,
        "{\"pane\":\"p7\",\"workspace\":\"w2\",\"nodes\":[1,2],\"revision\":4,\"x\":{}}",
        .{},
    );
    defer parsed.deinit();
    var buf: [96]u8 = undefined;
    try t.expectEqualStrings(
        "pane.split ok · pane p7 · workspace w2 · 2 nodes",
        okLine(&buf, "pane.split", parsed.value),
    );
    try t.expectEqualStrings("workspace.even ok", okLine(&buf, "workspace.even", .null));
    var small: [16]u8 = undefined;
    try t.expectEqualStrings("pane.split ok", okLine(&small, "pane.split", parsed.value));
    const one = try std.json.parseFromSlice(
        std.json.Value,
        t.allocator,
        "{\"sessions\":[{}]}",
        .{},
    );
    defer one.deinit();
    try t.expectEqualStrings(
        "session.list ok · 1 session",
        okLine(&buf, "session.list", one.value),
    );
}

test "complete: the name, then a flag not yet given" {
    const t = std.testing;
    const a = t.allocator;
    const every = try all(a);
    defer a.free(every);
    const m = try matches(a, every, "pane.ki");
    defer a.free(m);
    const one = (try complete(a, "pane.ki", m[0])).?;
    defer a.free(one);
    try t.expectEqualStrings("pane.kill ", one);
    const flag = (try complete(a, "pane.kill --pa", m[0])).?;
    defer a.free(flag);
    try t.expectEqualStrings("pane.kill --pane ", flag);
    try t.expect(try complete(a, "pane.kill --pane p1 --pa", m[0]) == null);
    const cmd = (try complete(a, "zo", .{ .name = "zoom", .summary = "zoom", .grant = "local" })).?;
    defer a.free(cmd);
    try t.expectEqualStrings("zoom", cmd);
}

test "enter runs the selected command; every command name parses" {
    const t = std.testing;
    const a = t.allocator;
    const every = try all(a);
    defer a.free(every);
    try t.expectEqualStrings("new-workspace", (try chosenName(a, every, "new-w", 0)).?);
    try t.expectEqualStrings("close-pane", (try chosenName(a, every, "close-p", 0)).?);
    try t.expect(try chosenName(a, every, "split-right", 0) == null);
    try t.expect(try chosenName(a, every, "pane.kill --pane p1", 0) == null);
    try t.expect(try chosenName(a, every, "zzzq", 0) == null);
    const moved = (try chosenName(a, every, "split", 1)).?;
    try t.expectEqualStrings("split-right", moved);
    // Each command name, typed or completed, is one parseCommand takes;
    // the three that take arguments go through their own paths.
    for (every) |c| {
        if (c.verb != null or
            eq(u8, c.name, "focus") or
            eq(u8, c.name, "stash-toggle") or
            eq(u8, c.name, "toggle-segment")) continue;
        errdefer std.debug.print("does not parse: {s}\n", .{c.name});
        try t.expect(keys.parseCommand(c.name) != null);
        const done = (try complete(a, c.name[0..@min(c.name.len, 3)], c)).?;
        defer a.free(done);
        try t.expect(keys.parseCommand(std.mem.trim(u8, done, " ")) != null);
    }
}

test "flags: context defaults, schema defaults, typed ones" {
    const t = std.testing;
    const a = t.allocator;
    const v = schemaVerb("pane.kill").?;
    const f = try flags(a, v, .{ .pane = "p3" }, "pane.kill --remove");
    defer a.free(f);
    try t.expectEqualStrings("pane", f[0].name);
    try t.expectEqualStrings("p3", f[0].default.?);
    try t.expect(f[0].source == .context);
    for (f) |x| if (eq(u8, x.name, "remove")) try t.expect(x.source == .typed);
}

test "args: typed values, context placeholders, errors" {
    const t = std.testing;
    const a = t.allocator;
    const v = schemaVerb("pane.split").?;
    const r = try args(a, v, "pane.split --axis cols --argv '[\"sh\"]' --ratio=4000");
    try t.expect(r == .bad);
    const ok = try args(a, v, "pane.split --axis cols --argv [\"sh\"] --ratio=4000 --stash");
    defer if (ok == .ok) a.free(ok.ok);
    try t.expect(ok == .ok);
    const parsed = try std.json.parseFromSlice(std.json.Value, a, ok.ok, .{});
    defer parsed.deinit();
    const o = parsed.value.object;
    try t.expectEqualStrings("{pane}", o.get("pane").?.string);
    try t.expectEqual(4000, o.get("ratio").?.integer);
    try t.expect(o.get("stash").?.bool);
    try t.expectEqualStrings("sh", o.get("argv").?.array.items[0].string);
    try t.expect((try args(a, v, "pane.split --axis diagonal")) == .bad);
    try t.expect((try args(a, v, "pane.split --nope 1")) == .bad);
    const missing = try args(a, v, "pane.split --axis rows");
    try t.expect(missing == .bad);
    try t.expectEqualStrings("argv", missing.bad.what);
    const quoted = try args(
        a,
        schemaVerb("workspace.rename").?,
        "workspace.rename --name \"two words\"",
    );
    defer if (quoted == .ok) a.free(quoted.ok);
    try t.expect(std.mem.indexOf(u8, quoted.ok, "two words") != null);
}

test "numbered: a workspace number, and follow for pane-to-workspace" {
    const t = std.testing;
    const a = t.allocator;
    const cases = [_]struct { line: []const u8, json: ?[]const u8 }{
        .{ .line = "pane-to-workspace 3", .json = "{\"workspace\":3}" },
        .{ .line = "pane-to-workspace 3 --follow", .json = "{\"workspace\":3,\"follow\":true}" },
        .{
            .line = "pane-to-workspace --follow=false --workspace 12",
            .json = "{\"workspace\":12,\"follow\":false}",
        },
        .{ .line = "workspace-here --workspace=2", .json = "{\"workspace\":2}" },
        .{ .line = "pane-to-workspace", .json = null },
        .{ .line = "pane-to-workspace x", .json = null },
        .{ .line = "pane-to-workspace 3 4", .json = null },
        .{ .line = "workspace-here 3 --follow", .json = null },
        .{ .line = "restore-pane p3", .json = "{\"pane\":\"p3\"}" },
        .{ .line = "restore-pane --pane=p3", .json = "{\"pane\":\"p3\"}" },
        .{ .line = "restore-pane p3 p4", .json = null },
        .{ .line = "restore-pane --all", .json = null },
    };
    for (cases) |c| {
        const r = (try lineArgs(a, c.line)).?;
        if (c.json) |want| {
            defer a.free(r.ok);
            try t.expectEqualStrings(want, r.ok);
        } else try t.expect(r == .bad);
    }
    try t.expect(try lineArgs(a, "split-right") == null);
    try t.expect(try lineArgs(a, "restore-pane") == null);
}

test "history: back and forth, no repeats, capped" {
    const t = std.testing;
    const a = t.allocator;
    var h: History = .{};
    defer h.deinit(a);
    try t.expect(h.step(true) == null);
    try h.add(a, "zoom");
    try h.add(a, "zoom");
    try h.add(a, "split-right");
    try t.expectEqualStrings("split-right", h.step(true).?);
    try t.expectEqualStrings("zoom", h.step(true).?);
    try t.expect(h.step(true) == null);
    try t.expectEqualStrings("split-right", h.step(false).?);
    try t.expectEqualStrings("", h.step(false).?);
    for (0..max_history + 5) |i| {
        var buf: [8]u8 = undefined;
        try h.add(a, try std.fmt.bufPrint(&buf, "l{d}", .{i}));
    }
    try t.expectEqual(max_history, h.lines.items.len);
}
