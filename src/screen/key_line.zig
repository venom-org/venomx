//! The bottom key line: one row listing the keys that work right now for
//! the focused pane. In normal mode (`main` kept open) it lists that map's
//! first level, bare; in insert, the keys the focused app named (its hints)
//! under its name (`LAZYGIT`). Both end
//! with `root`'s labelled binds, and the leader (`menu`) sits at the right.
//! While a sequence, copy mode, the command prompt, a picker, a confirm or
//! a focused popup is open, that surface's name and keys replace it.
//! It is drawn only when needed (`needed`), over the screen's bottom row:
//! panes are never resized for it.
//! Pure: the screen gathers its state, this decides what to show.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const keys = @import("../core/root.zig").keys;
const surface_keys = @import("../core/root.zig").surface_keys;

pub const Hint = struct {
    /// Key text, several keys separated by spaces (`j k`).
    keys: []const u8,
    label: []const u8,
    /// A `normal` key listed while in `insert`.
    normal: bool = false,
};

pub const Line = struct {
    /// The open surface's name (`leader`, `copy`, …), drawn first as the
    /// mode chip: capitals on the signal.
    name: ?[]const u8 = null,
    hints: []const Hint = &.{},
    /// Pinned at the right edge (the leader).
    right: ?Hint = null,
};

/// What is open, in the order it takes the line.
pub const Surface = enum { none, picker, prompt, leader, resize, copy };

/// What the screen has open, for `needed`.
pub const Needs = struct {
    /// A map other than `root` is open (resize, lock, a user map), or a
    /// sequence is pending.
    map: bool = false,
    copy: bool = false,
    /// Copy mode's search line is being typed; it takes the pane's last row.
    searching: bool = false,
    /// The which-key menu, a picker, the command prompt, the rename box or
    /// a confirm box.
    surface: bool = false,
    /// The focused pane is a popup.
    popup: bool = false,
    /// The focused pane's app named key hints.
    hints: bool = false,
};

/// Whether the key line is drawn. At the root map with nothing open there
/// is none and the panes keep the row; otherwise it is drawn over the
/// bottom row, and folds while a copy mode search line is typed.
pub fn needed(n: Needs) bool {
    if (n.searching) return false;
    return n.map or n.copy or n.surface or n.popup or n.hints;
}

/// A map's labelled binds (`root`'s, resize's): one hint per run of rows with the same label,
/// keys that differ in one character written once (`alt+h/j/k/l`). A key
/// that does exactly what an earlier one does (`alt+!` beside
/// `alt+shift+1`) is left out; the every-key list still has it.
fn rootHints(
    a: std.mem.Allocator,
    out: *std.ArrayList(Hint),
    rows: []const keys.Next,
    narrow: bool,
) !void {
    var labelled: std.ArrayList(keys.Next) = .empty;
    for (rows) |r| if (r.more or r.bind.label != null) {
        const alias = !r.more and for (labelled.items) |x| {
            if (!x.more and x.bind.target.eql(r.bind.target)) break true;
        } else false;
        if (!alias) try labelled.append(a, r);
    };
    const first = out.items.len;
    try rowHints(a, out, labelled.items, narrow);
    for (out.items[first..]) |*h| h.keys = digitRun(try compactKeys(a, h.keys));
}

/// A key sequence's chords as `chordText` writes them (`escape` as `esc`), `-` between them
/// (a space already joins the keys of one hint).
fn sequenceText(a: std.mem.Allocator, seq: *const keys.Sequence) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (seq.slice(), 0..) |c, i| {
        if (i > 0) try out.append(a, '-');
        const text = try keys.chordText(a, c);
        // `escape` reads as `esc` on the line, as venomx's own hints write it.
        try out.appendSlice(
            a,
            if (std.mem.endsWith(u8, text, "escape")) text[0 .. text.len - "ape".len] else text,
        );
    }
    return out.items;
}

/// Keys that share their modifiers and differ in one character, written
/// once: `alt+h alt+j alt+k alt+l` is `alt+h/j/k/l`. Others stay as they are.
pub fn compactKeys(a: std.mem.Allocator, text: []const u8) ![]const u8 {
    const head = std.mem.sliceTo(text, ' ');
    if (head.len == text.len) return text;
    const at = std.mem.lastIndexOfScalar(u8, head, '+') orelse return text;
    if (at == 0) return text;
    const mods = head[0 .. at + 1];
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, mods);
    var it = std.mem.splitScalar(u8, text, ' ');
    var n: usize = 0;
    while (it.next()) |k| : (n += 1) {
        if (!std.mem.startsWith(u8, k, mods) or k.len != mods.len + 1 or k[mods.len] == '+')
            return text;
        if (n > 0) try out.append(a, '/');
        try out.append(a, k[mods.len]);
    }
    // `alt+1/2/…/9` reads as `alt+1-9`.
    var spaced: std.ArrayList(u8) = .empty;
    for (out.items[mods.len..]) |ch| try spaced.append(a, if (ch == '/') ' ' else ch);
    const run = digitRun(spaced.items);
    if (run.ptr != spaced.items.ptr) return std.mem.concat(a, u8, &.{ mods, run });
    return out.items;
}

/// The keys after the leader, one hint per run of rows with the same label
/// (`h ← focus left`, `1-9 workspace n`), then `esc cancel`.
pub fn leaderHints(a: std.mem.Allocator, out: *std.ArrayList(Hint), rows: []const keys.Next) !void {
    try rowHints(a, out, rows, false);
    try out.append(a, .{ .keys = "esc", .label = "cancel" });
}

/// While the which-key box is open: the box lists the keys, so the line
/// names only the path typed so far (`alt+w › workspaces`) and, at the
/// right, how to leave.
/// Allocates in `a`.
pub fn pathLine(a: std.mem.Allocator, path: []const u8) !Line {
    const hints: []const Hint = if (path.len > 0)
        try a.dupe(Hint, &.{.{ .keys = path, .label = "" }})
    else
        &.{};
    return .{ .name = "leader", .hints = hints, .right = .{ .keys = "esc", .label = "cancel" } };
}

/// One hint per run of rows with the same label; a level ends in `›`. With
/// `narrow`, a binding's `short` label.
pub fn rowHints(
    a: std.mem.Allocator,
    out: *std.ArrayList(Hint),
    rows: []const keys.Next,
    narrow: bool,
) !void {
    var i: usize = 0;
    while (i < rows.len) : (i += 1) {
        var text = try keys.chordText(a, rows[i].key);
        while (i + 1 < rows.len and sameLabel(rows[i], rows[i + 1])) : (i += 1)
            text = try std.fmt.allocPrint(
                a,
                "{s} {s}",
                .{ text, try keys.chordText(a, rows[i + 1].key) },
            );
        const label = if (narrow and !rows[i].more)
            rows[i].bind.short orelse rows[i].label
        else
            rows[i].label;
        try out.append(
            a,
            .{
                .keys = digitRun(text),
                .label = if (rows[i].more) try std.fmt.allocPrint(a, "{s} ›", .{label}) else label,
            },
        );
    }
}

/// Two bindings that read as one hint: same label, neither opens a level.
pub fn sameLabel(x: keys.Next, y: keys.Next) bool {
    return !x.more and !y.more and std.mem.eql(u8, x.label, y.label);
}

/// `1 2 3 … 9` as `1-9`: three or more consecutive digits, space-separated.
/// Anything else is returned as it is. The result borrows `text`.
pub fn digitRun(text: []const u8) []const u8 {
    if (text.len < 5 or text.len % 2 == 0) return text;
    var i: usize = 0;
    while (i < text.len) : (i += 2) {
        if (!std.ascii.isDigit(text[i]) or (i + 1 < text.len and text[i + 1] != ' ')) return text;
        if (i > 0 and text[i] != text[i - 2] + 1) return text;
    }
    return digit_runs[text[0] - '0'][text[text.len - 1] - '0'];
}

const digit_runs = blk: {
    var out: [10][10][]const u8 = undefined;
    for (0..10) |x| for (0..10) |y| {
        out[x][y] = &[_]u8{ '0' + x, '-', '0' + y };
    };
    break :blk out;
};

/// A surface's hints (`surface_keys`): its keys marked as hints, or with
/// `all` every key, one hint per label, keys written as the line writes
/// them (`esc`, `↑`). Allocates in `a`.
pub fn surfaceHints(
    a: std.mem.Allocator,
    sk: []const surface_keys.Listed,
    all: bool,
) ![]const Hint {
    var out: std.ArrayList(Hint) = .empty;
    for (sk, 0..) |k, i| {
        if ((!all and !k.hint) or !surface_keys.reached(sk, i)) continue;
        const text = shownKey(k.key);
        for (out.items) |*h| {
            if (std.mem.eql(u8, h.label, k.label)) {
                h.keys = try std.fmt.allocPrint(a, "{s} {s}", .{ h.keys, text });
                break;
            }
        } else try out.append(a, .{ .keys = text, .label = k.label });
    }
    for (out.items) |*h| h.keys = digitRun(try compactKeys(a, h.keys));
    return out.items;
}

/// A key as the line writes it: arrows as arrows, `escape` as `esc`.
fn shownKey(key: []const u8) []const u8 {
    const names = [_][2][]const u8{
        .{ "escape", "esc" },
        .{ "up", "↑" },
        .{ "down", "↓" },
        .{ "left", "←" },
        .{ "right", "→" },
    };
    for (names) |n| if (std.mem.eql(u8, key, n[0])) return n[1];
    return key;
}

/// Lock mode: what it does and the keys that end it.
pub fn lockLine(a: std.mem.Allocator, unlocks: []const []const u8) !Line {
    var hints: std.ArrayList(Hint) = .empty;
    try hints.append(a, .{ .keys = "every key", .label = "goes to the pane" });
    for (unlocks) |u| try hints.append(a, .{ .keys = u, .label = "unlocks" });
    return .{ .name = "locked", .hints = hints.items };
}

pub const Mode = enum { normal, insert };

/// The screen state the line is built from.
pub const State = struct {
    surface: Surface = .none,
    /// The picker's name (`keys`, `workspaces`, `sessions`), for `.picker`.
    picker: []const u8 = "",
    mode: Mode = .insert,
    /// Normal mode's first level for the focused pane (`main`, bare); the
    /// resize map's for `.resize`.
    map: []const keys.Next = &.{},
    /// `root`'s first level for the focused pane.
    root: []const keys.Next = &.{},
    /// The rows of a pending sequence, for `.leader`.
    leader_rows: []const keys.Next = &.{},
    /// The leader's text; null when there is none.
    leader: ?[]const u8 = null,
    /// Under `narrow_cols` columns: labels use their short form.
    narrow: bool = false,
    /// The focused pane's app (its `app` tag).
    app: ?[]const u8 = null,
    /// The keys the focused app reads itself and named (`mergeHints`): in
    /// insert it gets them as typed; this only lists them.
    app_hints: []const keys.AppHint = &.{},
};

/// The app's own hints (`keys.hint`), then the user's for it
/// (`keys.app.<id>.hints`); the user's label wins for one key.
/// Allocates in `a`.
pub fn mergeHints(
    a: std.mem.Allocator,
    own: []const keys.AppHint,
    config: []const keys.AppHint,
) ![]const keys.AppHint {
    var out: std.ArrayList(keys.AppHint) = .empty;
    try out.appendSlice(a, own);
    for (config) |c| {
        for (out.items) |*h| {
            if (std.mem.eql(u8, h.key, c.key)) {
                h.* = c;
                break;
            }
        } else try out.append(a, c);
    }
    return out.items;
}

/// App hints as key line hints, those that share a label merged into one.
fn appHints(
    a: std.mem.Allocator,
    out: *std.ArrayList(Hint),
    hints: []const keys.AppHint,
    narrow: bool,
) !void {
    const first = out.items.len;
    for (hints) |h| {
        const label = if (narrow) h.short orelse h.label else h.label;
        const merged = for (out.items[first..], first..) |x, i| {
            if (std.mem.eql(u8, x.label, label)) break i;
        } else null;
        // As a bind's keys read: `esc`, `g-g`.
        const text = if (keys.parseSequence(h.key)) |seq| try sequenceText(a, &seq) else h.key;
        if (merged) |i| {
            out.items[i].keys = try std.fmt.allocPrint(a, "{s} {s}", .{ out.items[i].keys, text });
        } else try out.append(a, .{ .keys = text, .label = label });
    }
    for (out.items[first..]) |*h| h.keys = digitRun(try compactKeys(a, h.keys));
}

/// Below this many columns the key line uses short labels.
pub const narrow_cols = 100;

/// A focused popup's line: its name and only the keys its program named
/// (`keys hint`), never the root keys behind it.
pub fn popupLine(
    a: std.mem.Allocator,
    name: []const u8,
    hints: []const keys.AppHint,
    narrow: bool,
) !Line {
    var out: std.ArrayList(Hint) = .empty;
    try appHints(a, &out, hints, narrow);
    return .{ .name = name, .hints = out.items };
}

pub fn build(a: std.mem.Allocator, s: State) !Line {
    var out: std.ArrayList(Hint) = .empty;
    switch (s.surface) {
        .picker, .prompt, .copy => {
            const name = switch (s.surface) {
                .picker => s.picker,
                .prompt => "command",
                else => "copy",
            };
            const sk = surface_keys.surface(name) orelse return .{ .name = name };
            return .{ .name = name, .hints = try surfaceHints(a, sk.keys, false) };
        },
        // The resize map's own binds.
        .resize => {
            try rootHints(a, &out, s.map, s.narrow);
            return .{ .name = keys.resize_map, .hints = out.items };
        },
        .leader => {
            try leaderHints(a, &out, s.leader_rows);
            return .{ .name = "leader", .hints = out.items };
        },
        .none => {},
    }

    var name: ?[]const u8 = null;
    switch (s.mode) {
        .normal => try rowHints(a, &out, s.map, s.narrow),
        .insert => {
            if (s.app_hints.len > 0) {
                try appHints(a, &out, s.app_hints, s.narrow);
                if (s.app) |x| name = try std.ascii.allocUpperString(a, x);
            }
        },
    }

    try rootHints(a, &out, s.root, s.narrow);
    return .{
        .name = name,
        .hints = out.items,
        .right = if (s.leader) |l| .{ .keys = l, .label = "menu" } else null,
    };
}

/// A hint's cells: `keys label`, plus ` (normal)` when marked.
pub fn width(h: Hint) usize {
    const normal: usize = if (h.normal) " (normal)".len else 0;
    return text_width.width(h.keys) + 1 + text_width.width(h.label) + normal;
}

pub const separator = " · ";

/// How many of `hints` fit in `room` cells, whole hints only, joined by
/// `separator`; hints drop from the right.
pub fn fit(hints: []const Hint, room: usize) usize {
    var used: usize = 0;
    for (hints, 0..) |h, i| {
        const w = width(h) + if (i > 0) text_width.width(separator) else 0;
        if (used + w > room) return i;
        used += w;
    }
    return hints.len;
}

// ------------------------------------------------------------------- tests

const testing = std.testing;

fn testBinds(a: std.mem.Allocator, specs: []const keys.BindSpec) ![]keys.Bind {
    const out = try a.alloc(keys.Bind, specs.len);
    for (specs, out) |spec, *dst| dst.* = (try @import("term_chrome").keys.parseBind(
        a,
        spec,
        .{ .vars = .{ .mod = .{ .alt = true } } },
    )).ok;
    return out;
}

test "key line: normal lists main's first level; both end with root" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const binds = try testBinds(a, &.{
        .{ .map = "main", .keys = "h", .do = "focus-left", .label = "focus" },
        .{ .map = "main", .keys = "l", .do = "focus-left", .label = "focus" },
        .{ .map = "main", .keys = "z", .do = "zoom", .label = "zoom" },
        .{ .map = "main", .keys = "w w", .do = "zoom", .label = "workspaces" },
        .{ .keys = "mod+h", .do = "focus-left", .label = "focus", .short = "f" },
        .{ .keys = "mod+j", .do = "focus-down", .label = "focus", .short = "f" },
        .{ .keys = "mod+a", .exec = &.{"x"} },
    });

    const km = try keys.Keymap.resolve(a, binds, &.{});
    const map = try km.next(a, "main", &.{}, null);
    const root = try km.next(a, "root", &.{}, null);
    const normal = try build(a, .{ .mode = .normal, .map = map, .root = root, .leader = "ctrl+b" });
    try testing.expectEqual(@as(usize, 4), normal.hints.len);
    try testing.expectEqualStrings("h l", normal.hints[0].keys);
    try testing.expectEqualStrings("zoom", normal.hints[1].label);
    try testing.expectEqualStrings("w", normal.hints[2].keys);
    try testing.expect(std.mem.endsWith(u8, normal.hints[2].label, "›"));
    // Unlabelled root binds are left out; a row of four is one hint.
    try testing.expectEqualStrings("alt+h/j", normal.hints[3].keys);
    try testing.expectEqualStrings("menu", normal.right.?.label);
    const insert = try build(
        a,
        .{ .mode = .insert, .root = root, .leader = "ctrl+b", .narrow = true },
    );

    try testing.expectEqual(@as(usize, 1), insert.hints.len);
    try testing.expectEqualStrings("f", insert.hints[0].label);
    // No leader: nothing at the right.
    const bare = try build(a, .{ .mode = .insert, .root = root });
    try testing.expectEqual(@as(usize, 1), bare.hints.len);
    try testing.expect(bare.right == null);
}

test "key line: insert names the focused app and lists its hints first" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const own = [_]keys.AppHint{
        .{ .key = "tab", .label = "next field" },
        .{ .key = "ctrl+n", .label = "next step", .short = "next" },
        .{ .key = "j", .label = "move" },
        .{ .key = "k", .label = "move" },
    };

    // The user's label for a key wins; a key of the user's own is added.
    const config = [_]keys.AppHint{
        .{ .key = "tab", .label = "field" },
        .{ .key = "q", .label = "quit" },
    };

    const hints = try mergeHints(a, &own, &config);
    try testing.expectEqual(@as(usize, 5), hints.len);
    try testing.expectEqualStrings("field", hints[0].label);
    try testing.expectEqualStrings("q", hints[4].key);
    const line = try build(
        a,
        .{ .mode = .insert, .app = "setup", .app_hints = hints, .leader = "ctrl+b" },
    );

    try testing.expectEqualStrings("SETUP", line.name.?);
    try testing.expectEqual(@as(usize, 4), line.hints.len);
    try testing.expectEqualStrings("tab", line.hints[0].keys);
    try testing.expectEqualStrings("j k", line.hints[2].keys);
    const narrow = try build(
        a,
        .{ .mode = .insert, .app = "setup", .app_hints = hints, .narrow = true },
    );

    try testing.expectEqualStrings("next", narrow.hints[1].label);
    // No hints: no name, the plain insert line.
    const bare = try build(a, .{ .mode = .insert, .app = "setup", .leader = "ctrl+b" });
    try testing.expect(bare.name == null);
    try testing.expectEqual(@as(usize, 0), bare.hints.len);
}

test "key line: a popup lists only its own keys under its name" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const hints = [_]keys.AppHint{
        .{ .key = "enter", .label = "open" },
        .{ .key = "1", .label = "act" },
        .{ .key = "2", .label = "act" },
        .{ .key = "3", .label = "act" },
        .{ .key = "escape", .label = "close" },
    };
    const line = try popupLine(a, "notifications", &hints, false);
    try testing.expectEqualStrings("notifications", line.name.?);
    try testing.expectEqual(@as(usize, 3), line.hints.len);
    try testing.expectEqualStrings("1-3", line.hints[1].keys);
    try testing.expectEqualStrings("esc", line.hints[2].keys);
    try testing.expect(line.right == null);
    // No hints: the name alone.
    try testing.expectEqual(@as(usize, 0), (try popupLine(a, "apps", &.{}, false)).hints.len);
}

test "key line: digit runs" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings(
        "alt+1-9",
        try compactKeys(arena.allocator(), "alt+1 alt+2 alt+3 alt+4 alt+5 alt+6 alt+7 alt+8 alt+9"),
    );
    try testing.expectEqualStrings(
        "alt+h/j/k/l",
        try compactKeys(arena.allocator(), "alt+h alt+j alt+k alt+l"),
    );
    try testing.expectEqualStrings("1-9", digitRun("1 2 3 4 5 6 7 8 9"));
    try testing.expectEqualStrings("1 2", digitRun("1 2"));
    try testing.expectEqualStrings("1 3 4", digitRun("1 3 4"));
    try testing.expectEqualStrings("h ←", digitRun("h ←"));
}

test "key line: the default root line folds runs, drops aliases and keeps the main keys at 120 columns" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const loaded = try keys.builtinLoaded(a);
    const root = try loaded.keymap.next(a, keys.root, &.{}, null);
    const line = try build(a, .{ .mode = .insert, .root = root, .leader = "ctrl+b" });
    var moves: usize = 0;
    for (line.hints) |h| {
        try testing.expect(std.mem.indexOfAny(u8, h.keys, "!@#$%^&*(") == null);
        if (std.mem.eql(u8, h.label, "move to workspace n")) {
            moves += 1;
            try testing.expectEqualStrings("alt+shift+1-9", h.keys);
        }
    }
    try testing.expectEqual(@as(usize, 1), moves);
    // As the screen draws it: one cell in, the leader at the right.
    const room = 120 - (width(line.right.?) + 1) - 1 - 2;
    const shown = line.hints[0..fit(line.hints, room)];
    for ([_][]const u8{ "alt+t", "alt+p", "alt+d", "alt+q", "alt+/" }) |k| {
        for (shown) |h| {
            if (std.mem.eql(u8, h.keys, k)) break;
        } else return error.TestExpectedEqual;
    }
}

test "key line: an open surface replaces the line; fit drops from the right" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const copy = try build(a, .{ .surface = .copy, .mode = .insert });
    try testing.expectEqualStrings("copy", copy.name.?);
    try testing.expect(copy.right == null);
    try testing.expectEqualStrings("h j k l", copy.hints[0].keys);
    const prompt = try build(a, .{ .surface = .prompt });
    try testing.expectEqualStrings("command", prompt.name.?);
    // From the prompt's table: same labels fold into one hint.
    try testing.expectEqualStrings("↑ ↓", prompt.hints[1].keys);
    try testing.expectEqualStrings("ctrl+p/n", prompt.hints[2].keys);
    try testing.expectEqualStrings("esc", prompt.hints[4].keys);
    const ws = try build(a, .{ .surface = .picker, .picker = "workspaces" });
    try testing.expectEqualStrings("1-9", ws.hints[0].keys);
    const hints = [_]Hint{ .{ .keys = "a", .label = "bc" }, .{ .keys = "d", .label = "ef" } };
    try testing.expectEqual(@as(usize, 2), fit(&hints, 4 + 3 + 4));
    try testing.expectEqual(@as(usize, 1), fit(&hints, 10));
    try testing.expectEqual(@as(usize, 0), fit(&hints, 3));
}

test "key line: with the which-key box open, only the path and how to leave" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const line = try pathLine(arena.allocator(), "alt+w › workspaces");
    try testing.expectEqualStrings("leader", line.name.?);
    try testing.expectEqual(@as(usize, 1), line.hints.len);
    try testing.expectEqualStrings("alt+w › workspaces", line.hints[0].keys);
    try testing.expectEqualStrings("esc", line.right.?.keys);
    try testing.expectEqual(@as(usize, 0), (try pathLine(arena.allocator(), "")).hints.len);
}

test "key line: shown only when something beyond the root map needs it" {
    try testing.expect(!needed(.{}));
    try testing.expect(needed(.{ .map = true }));
    try testing.expect(needed(.{ .copy = true }));
    try testing.expect(needed(.{ .surface = true }));
    try testing.expect(needed(.{ .popup = true }));
    try testing.expect(needed(.{ .hints = true }));
    // A copy mode search line folds it.
    try testing.expect(!needed(.{ .copy = true, .searching = true }));
}

test "resize and lock lines name their mode first" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The resize map's binds, aliases (`left` beside `h`) left out.
    const loaded = try keys.builtinLoaded(a);
    const resize = try build(
        a,
        .{ .surface = .resize, .map = try loaded.keymap.next(a, keys.resize_map, &.{}, null) },
    );
    try testing.expectEqualStrings("resize", resize.name.?);
    try testing.expectEqualStrings("h", resize.hints[0].keys);
    try testing.expectEqualStrings("narrower", resize.hints[0].label);
    try testing.expectEqualStrings("enter", resize.hints[resize.hints.len - 1].keys);
    const lock = try lockLine(a, &.{ "ctrl+alt+b", "ctrl+b Q" });
    try testing.expectEqualStrings("locked", lock.name.?);
    try testing.expectEqualStrings("ctrl+b Q", lock.hints[2].keys);
}
