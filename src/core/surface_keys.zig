//! The keys of venomx's own surfaces: copy mode and its search line, the
//! command prompt, the pickers, the rename box and the confirms. One table
//! per surface: the surface finds
//! a key's action in it (`find`), the key line prints its hints, and the
//! every-key list and `keys list` show it. A key not in the table is text
//! where the surface takes text (a filter, the prompt line, a search).

const std = @import("std");
const keys = @import("keys.zig");

/// One key of a surface: the key as a bind writes it (`h`, `ctrl+u`,
/// `escape`), what it does there, and its label. `hint`: shown on the key
/// line; every key is listed in the every-key list.
pub fn Entry(comptime Act: type) type {
    return struct {
        key: []const u8,
        act: Act,
        label: []const u8,
        hint: bool = false,
    };
}

/// The action of `ch` in `table`: the first entry for it.
pub fn find(comptime Act: type, table: []const Entry(Act), ch: keys.Chord) ?Act {
    for (table) |e| if (keys.parseChord(e.key)) |c| if (c.eql(ch)) return e.act;
    return null;
}

/// Whether key `i` of a listed surface is reached: no earlier entry has
/// its key (`ctrl+n` of the session picker hides the filter's).
pub fn reached(sk: []const Listed, i: usize) bool {
    const c = keys.parseChord(sk[i].key) orelse return false;
    for (sk[0..i]) |e| if (keys.parseChord(e.key)) |x| if (x.eql(c)) return false;
    return true;
}

/// Copy mode, outside its search line.
pub const Copy = enum {
    escape,
    exit,
    yank_selection,
    left,
    down,
    up,
    right,
    page_up,
    page_down,
    half_up,
    half_down,
    /// `0`: a digit of the count once one is typed, else the row start.
    zero,
    count,
    row_start,
    first_char,
    row_end,
    word,
    word_blank,
    word_back,
    word_back_blank,
    word_end,
    word_end_blank,
    oldest,
    last,
    view_top,
    view_middle,
    view_bottom,
    search_forward,
    search_back,
    next_match,
    previous_match,
    prompt_prev,
    prompt_next,
    select,
    select_rows,
    other_end,
    yank,
    yank_row,
};

pub const copy = [_]Entry(Copy){
    .{ .key = "h", .act = .left, .label = "move", .hint = true },
    .{ .key = "j", .act = .down, .label = "move", .hint = true },
    .{ .key = "k", .act = .up, .label = "move", .hint = true },
    .{ .key = "l", .act = .right, .label = "move", .hint = true },
    .{ .key = "left", .act = .left, .label = "move" },
    .{ .key = "down", .act = .down, .label = "move" },
    .{ .key = "up", .act = .up, .label = "move" },
    .{ .key = "right", .act = .right, .label = "move" },
    .{ .key = "backspace", .act = .left, .label = "move" },
    .{ .key = "space", .act = .right, .label = "move" },
    .{ .key = "v", .act = .select, .label = "select", .hint = true },
    .{ .key = "V", .act = .select_rows, .label = "select rows" },
    .{ .key = "y", .act = .yank, .label = "copy", .hint = true },
    .{ .key = "enter", .act = .yank_selection, .label = "copy" },
    .{ .key = "Y", .act = .yank_row, .label = "copy the row" },
    .{ .key = "/", .act = .search_forward, .label = "search", .hint = true },
    .{ .key = "?", .act = .search_back, .label = "search", .hint = true },
    .{ .key = "n", .act = .next_match, .label = "next match", .hint = true },
    .{ .key = "N", .act = .previous_match, .label = "previous match" },
    .{ .key = "q", .act = .exit, .label = "exit", .hint = true },
    .{ .key = "ctrl+c", .act = .exit, .label = "exit" },
    .{ .key = "escape", .act = .escape, .label = "drop the selection, then exit" },
    .{ .key = "w", .act = .word, .label = "next word" },
    .{ .key = "b", .act = .word_back, .label = "previous word" },
    .{ .key = "e", .act = .word_end, .label = "end of word" },
    .{ .key = "W", .act = .word_blank, .label = "next word, split by blanks" },
    .{ .key = "B", .act = .word_back_blank, .label = "previous word, split by blanks" },
    .{ .key = "E", .act = .word_end_blank, .label = "end of word, split by blanks" },
    .{ .key = "0", .act = .zero, .label = "start of the row" },
    .{ .key = "home", .act = .row_start, .label = "start of the row" },
    .{ .key = "^", .act = .first_char, .label = "first character" },
    .{ .key = "$", .act = .row_end, .label = "last character" },
    .{ .key = "end", .act = .row_end, .label = "last character" },
    .{ .key = "g", .act = .oldest, .label = "oldest row (g g)" },
    .{ .key = "G", .act = .last, .label = "last row" },
    .{ .key = "H", .act = .view_top, .label = "top of the view" },
    .{ .key = "M", .act = .view_middle, .label = "middle of the view" },
    .{ .key = "L", .act = .view_bottom, .label = "bottom of the view" },
    .{ .key = "ctrl+u", .act = .half_up, .label = "half a page" },
    .{ .key = "ctrl+d", .act = .half_down, .label = "half a page" },
    .{ .key = "ctrl+b", .act = .page_up, .label = "a page" },
    .{ .key = "ctrl+f", .act = .page_down, .label = "a page" },
    .{ .key = "page_up", .act = .page_up, .label = "a page" },
    .{ .key = "page_down", .act = .page_down, .label = "a page" },
    .{ .key = "{", .act = .prompt_prev, .label = "previous command" },
    .{ .key = "}", .act = .prompt_next, .label = "next command" },
    .{ .key = "o", .act = .other_end, .label = "other end of the selection" },
} ++ digits(Copy, .count, "repeat count");

/// Copy mode's search line, being typed.
pub const CopySearch = enum { search, cancel, delete, clear };

pub const copy_search = [_]Entry(CopySearch){
    .{ .key = "enter", .act = .search, .label = "search", .hint = true },
    .{ .key = "escape", .act = .cancel, .label = "cancel", .hint = true },
    .{ .key = "ctrl+c", .act = .cancel, .label = "cancel" },
    .{ .key = "backspace", .act = .delete, .label = "delete" },
    .{ .key = "ctrl+u", .act = .clear, .label = "clear" },
};

/// The command prompt.
pub const Prompt = enum { complete, up, down, history_back, history_forward, run, cancel, delete };

pub const prompt = [_]Entry(Prompt){
    .{ .key = "tab", .act = .complete, .label = "complete", .hint = true },
    .{ .key = "up", .act = .up, .label = "select", .hint = true },
    .{ .key = "down", .act = .down, .label = "select", .hint = true },
    .{ .key = "ctrl+p", .act = .history_back, .label = "history", .hint = true },
    .{ .key = "ctrl+n", .act = .history_forward, .label = "history", .hint = true },
    .{ .key = "enter", .act = .run, .label = "run", .hint = true },
    .{ .key = "escape", .act = .cancel, .label = "cancel", .hint = true },
    .{ .key = "backspace", .act = .delete, .label = "delete" },
};

/// The pickers: the every-key list, the workspaces and the sessions. Each
/// table is the picker's own keys, then the filter's (`picker_filter`).
pub const Picker = enum {
    up,
    down,
    choose,
    close,
    delete,
    clear,
    open_fold,
    close_fold,
    half_down,
    half_up,
    go,
    rename,
    remove,
    new,
    here,
};

/// Every picker's keys: typing filters.
pub const picker_filter = [_]Entry(Picker){
    .{ .key = "up", .act = .up, .label = "move", .hint = true },
    .{ .key = "down", .act = .down, .label = "move", .hint = true },
    .{ .key = "ctrl+p", .act = .up, .label = "move" },
    .{ .key = "ctrl+n", .act = .down, .label = "move" },
    .{ .key = "enter", .act = .choose, .label = "choose", .hint = true },
    .{ .key = "escape", .act = .close, .label = "close", .hint = true },
    .{ .key = "backspace", .act = .delete, .label = "delete" },
    .{ .key = "ctrl+u", .act = .clear, .label = "clear the filter" },
};

/// The every-key list: its folded rows (`alt+1-9`) open with `→`.
pub const keys_picker = [_]Entry(Picker){
    .{ .key = "right", .act = .open_fold, .label = "open/close a fold", .hint = true },
    .{ .key = "left", .act = .close_fold, .label = "open/close a fold", .hint = true },
    .{ .key = "ctrl+d", .act = .half_down, .label = "half a box" },
    .{ .key = "ctrl+u", .act = .half_up, .label = "half a box" },
} ++ picker_filter;

pub const workspace_picker = digits(Picker, .go, "go") ++ [_]Entry(Picker){
    .{ .key = "ctrl+r", .act = .rename, .label = "rename", .hint = true },
    .{ .key = "ctrl+x", .act = .remove, .label = "close workspace (twice)", .hint = true },
} ++ picker_filter;

pub const session_picker = [_]Entry(Picker){
    .{ .key = "alt+enter", .act = .here, .label = "this screen", .hint = true },
    .{ .key = "ctrl+r", .act = .rename, .label = "rename", .hint = true },
    .{ .key = "ctrl+x", .act = .remove, .label = "close session", .hint = true },
    .{ .key = "ctrl+n", .act = .new, .label = "new session", .hint = true },
} ++ picker_filter;

/// The status line's list of minimized panes.
pub const minimized_picker = [_]Entry(Picker){
    .{ .key = "enter", .act = .choose, .label = "restore", .hint = true },
} ++ picker_filter;

/// The rename box: typing edits the name.
pub const Rename = enum { rename, cancel, delete, clear };

pub const rename = [_]Entry(Rename){
    .{ .key = "enter", .act = .rename, .label = "rename", .hint = true },
    .{ .key = "escape", .act = .cancel, .label = "cancel", .hint = true },
    .{ .key = "backspace", .act = .delete, .label = "delete" },
    .{ .key = "ctrl+u", .act = .clear, .label = "clear" },
};

/// The new-session box: typing edits the line that has the cursor.
pub const NewSession = enum { create, cancel, switch_field, delete, clear };

pub const new_session = [_]Entry(NewSession){
    .{ .key = "enter", .act = .create, .label = "create", .hint = true },
    .{ .key = "escape", .act = .cancel, .label = "cancel", .hint = true },
    .{ .key = "tab", .act = .switch_field, .label = "name/cwd", .hint = true },
    .{ .key = "shift+tab", .act = .switch_field, .label = "name/cwd" },
    .{ .key = "up", .act = .switch_field, .label = "name/cwd" },
    .{ .key = "down", .act = .switch_field, .label = "name/cwd" },
    .{ .key = "backspace", .act = .delete, .label = "delete" },
    .{ .key = "ctrl+u", .act = .clear, .label = "clear" },
};

/// The new-session box's directory list, while it is open under the cwd
/// line. venom-term's completion dropdown handles these keys; the table
/// names them for the key line and the every-key list.
pub const CwdList = enum { accept, next, prev, close };

pub const cwd_list = [_]Entry(CwdList){
    .{ .key = "tab", .act = .accept, .label = "accept", .hint = true },
    .{ .key = "down", .act = .next, .label = "next", .hint = true },
    .{ .key = "up", .act = .prev, .label = "previous", .hint = true },
    .{ .key = "ctrl+n", .act = .next, .label = "next" },
    .{ .key = "ctrl+p", .act = .prev, .label = "previous" },
    .{ .key = "escape", .act = .close, .label = "close list", .hint = true },
};

/// The quit and session close confirms: other keys are swallowed.
pub const Confirm = enum { yes, keep };

pub const quit_confirm = [_]Entry(Confirm){
    .{ .key = "y", .act = .yes, .label = "stop", .hint = true },
    .{ .key = "escape", .act = .keep, .label = "keep", .hint = true },
};

pub const session_close_confirm = [_]Entry(Confirm){
    .{ .key = "y", .act = .yes, .label = "close", .hint = true },
    .{ .key = "escape", .act = .keep, .label = "keep", .hint = true },
};

/// The close pane confirm. `s` and `A` work, and show, only when the pane's
/// tags name their actions (`confirm_close.Confirm.offers`).
pub const ClosePane = enum { stop, close, archive, keep };

pub const close_pane = [_]Entry(ClosePane){
    .{ .key = "s", .act = .stop, .label = "stop first", .hint = true },
    .{ .key = "x", .act = .close, .label = "close now", .hint = true },
    .{ .key = "A", .act = .archive, .label = "archive", .hint = true },
    .{ .key = "escape", .act = .keep, .label = "keep", .hint = true },
};

/// `1`..`9`, each `act`, as hints.
fn digits(comptime Act: type, comptime act: Act, comptime label: []const u8) [9]Entry(Act) {
    var out: [9]Entry(Act) = undefined;
    for (&out, 0..) |*e, i| e.* = .{
        .key = &[_]u8{'1' + i},
        .act = act,
        .label = label,
        .hint = true,
    };
    return out;
}

/// A listed surface: its name and its keys, as text.
pub const Listed = struct { key: []const u8, label: []const u8, hint: bool };
pub const Surface = struct { name: []const u8, keys: []const Listed };

fn listed(comptime Act: type, comptime table: []const Entry(Act)) []const Listed {
    comptime var out: []const Listed = &.{};
    inline for (table) |e| out = out ++
        &[_]Listed{.{ .key = e.key, .label = e.label, .hint = e.hint }};
    return out;
}

/// Every surface's keys, for the key line and the every-key list.
pub const surfaces = [_]Surface{
    .{ .name = "copy", .keys = listed(Copy, &copy) },
    .{ .name = "copy search", .keys = listed(CopySearch, &copy_search) },
    .{ .name = "command", .keys = listed(Prompt, &prompt) },
    .{ .name = "keys", .keys = listed(Picker, &keys_picker) },
    .{ .name = "workspaces", .keys = listed(Picker, &workspace_picker) },
    .{ .name = "sessions", .keys = listed(Picker, &session_picker) },
    .{ .name = "minimized", .keys = listed(Picker, &minimized_picker) },
    .{ .name = "rename", .keys = listed(Rename, &rename) },
    .{ .name = "new session", .keys = listed(NewSession, &new_session) },
    .{ .name = "new session cwd list", .keys = listed(CwdList, &cwd_list) },
    .{ .name = "quit", .keys = listed(Confirm, &quit_confirm) },
    .{ .name = "close session", .keys = listed(Confirm, &session_close_confirm) },
    .{ .name = "close pane", .keys = listed(ClosePane, &close_pane) },
};

/// The surface named `name`.
pub fn surface(name: []const u8) ?Surface {
    for (surfaces) |s| if (std.mem.eql(u8, s.name, name)) return s;
    return null;
}

/// `[{surface, keys, label}]`, one per key, for `keys.list`.
pub fn listJson(a: std.mem.Allocator) !std.json.Value {
    var out: std.json.Array = .init(a);
    for (surfaces) |s| for (s.keys, 0..) |k, i| {
        if (!reached(s.keys, i)) continue;
        var o: std.json.ObjectMap = .empty;
        try o.put(a, "surface", .{ .string = s.name });
        try o.put(a, "keys", .{ .string = k.key });
        try o.put(a, "label", .{ .string = k.label });
        try out.append(.{ .object = o });
    };
    return .{ .array = out };
}

const testing = std.testing;

test "surface keys: every key parses, and the first entry for a key wins" {
    inline for (.{
        .{ Copy, &copy },
        .{ CopySearch, &copy_search },
        .{ Prompt, &prompt },
        .{ Picker, &keys_picker },
        .{ Picker, &workspace_picker },
        .{ Picker, &session_picker },
        .{ Picker, &minimized_picker },
        .{ Rename, &rename },
        .{ NewSession, &new_session },
        .{ CwdList, &cwd_list },
        .{ Confirm, &quit_confirm },
        .{ Confirm, &session_close_confirm },
        .{ ClosePane, &close_pane },
    }) |t| {
        for (t[1]) |e| try testing.expect(keys.parseChord(e.key) != null);
    }

    try testing.expectEqual(
        Picker.new,
        find(Picker, &session_picker, keys.parseChord("ctrl+n").?).?,
    );

    try testing.expectEqual(Picker.down, find(Picker, &keys_picker, keys.parseChord("ctrl+n").?).?);
    try testing.expectEqual(Copy.yank_row, find(Copy, &copy, keys.parseChord("shift+y").?).?);
    try testing.expect(find(Copy, &copy, keys.parseChord("x").?) == null);
    try testing.expectEqual(
        ClosePane.archive,
        find(ClosePane, &close_pane, keys.parseChord("shift+a").?).?,
    );

    try testing.expect(find(ClosePane, &close_pane, keys.parseChord("a").?) == null);
    try testing.expect(find(Confirm, &quit_confirm, keys.parseChord("ctrl+y").?) == null);
    // A shadowed key is not listed.
    const sk = surface("sessions").?.keys;
    for (sk, 0..) |k, i| if (std.mem.eql(u8, k.key, "ctrl+n")) try testing.expectEqual(
        std.mem.eql(u8, k.label, "new session"),
        reached(sk, i),
    );
}
