//! One pane as this screen shows it: its stream, where it is drawn, and the
//! screen's own view of it, which is never sent: the scroll position, the
//! mouse selection and keyboard copy mode. The methods here move that view;
//! the caller redraws when they report a change. Drawing the pane, and
//! writing a copy to the host clipboard, stay with the app.

const std = @import("std");
const term = @import("venom-term");
const Vt = @import("vt").Vt;
const placeholder = @import("vt").placeholder;
const pane_stream = @import("pane_stream");
const copy_mode = @import("copy_mode.zig");
const Rect = @import("../core/root.zig").geometry.Rect;

const PaneView = @This();
const PaneStream = pane_stream.PaneStream;
pub const Point = copy_mode.Point;
const MouseAction = @FieldType(term.Input.Mouse, "action");

stream: PaneStream,
/// The cell size this screen assumed for the pane, until the server says one.
guessed_cell: ?Vt.CellSize = null,
/// Absolute top row while scrolled back; null follows the active area.
scroll: ?u64 = null,
scroll_epoch: u64 = 0,
selection: ?Selection = null,
/// The keyboard copy mode's cursor and selection, when on.
copy: ?copy_mode.State = null,
view: term.VtView = .{},
rect: Rect = .{},
/// Rows at the bottom of `rect` that a lifted frame line covers (`App.frameLift`):
/// the pane is still `rect` big, but they are not drawn, clicked or visited
/// by copy mode. Set when the screen places its panes.
lift: u16 = 0,
started: bool = false,
/// Counts the times this stream entered a snapshot or asked for a resync
/// (`App.frame`), once per hold, so the input hold can tell a re-entered
/// snapshot from the same one.
hold_gen: u32 = 0,
/// The `hold_gen` this pane had when `App.tick` last ran with it focused,
/// so a later `hold_gen` is a new snapshot even after a focus flip past
/// the run's cap.
timed_gen: u32 = 0,
/// Pane output arrived since the last render.
damaged: bool = false,
/// When the pane's program turned synchronized output (mode 2026) on,
/// while it is still on: it is partway through a frame.
sync_since: ?i64 = null,
/// Hash of the title its title line last showed; a different one needs a
/// full redraw, since damage-only renders patch cells, not borders.
drawn_title: u64 = 0,
/// Set by a full render that drew this pane's title line; floats and
/// lone panes have none.
has_title_line: bool = false,
/// The start row of the command block at `top`, so a
/// scrolled frame does not search the history again. `oldest` is the
/// oldest row when it was found: backfill below it can hold a start row
/// a null search missed, while trimming history leaves it valid.
block_cache: ?struct { epoch: u64, oldest: u64, top: u64, first: ?u64 } = null,
/// Detached because the pane left this screen; kept only until its
/// CLOSE is handed to the transport. A pane shown again before then
/// gets a fresh view ahead of this one.
leaving: bool = false,

/// A local selection: rows are absolute, valid only in `epoch`.
pub const Selection = struct {
    epoch: u64,
    anchor: Point,
    head: Point,
    dragging: bool = true,

    /// The ends in reading order.
    pub fn ordered(s: Selection) struct { Point, Point } {
        const forward = s.anchor.row < s.head.row or
            (s.anchor.row == s.head.row and s.anchor.col <= s.head.col);
        return if (forward) .{ s.anchor, s.head } else .{ s.head, s.anchor };
    }
};

/// What a stream frame can change besides the pane's cells: when any of
/// it changes, the whole screen redraws.
pub const Look = struct {
    vt: ?*anyopaque,
    epoch: u64,
    phase: pane_stream.Phase,
    writer: bool,
    backfill: @FieldType(PaneStream, "backfill"),
    exit: bool,
    closed: bool,

    pub fn of(p: *const PaneView) Look {
        const vt = p.stream.vt;
        return .{
            .vt = if (vt) |v| v.impl else null,
            .epoch = if (vt) |v| v.rows().epoch else 0,
            .phase = p.stream.phase,
            .writer = p.stream.writer,
            .backfill = p.stream.backfill,
            .exit = p.stream.exit != null,
            .closed = p.stream.closed != null,
        };
    }
};

/// Lay the pane out at `rect`: the first time attaches its stream, later
/// a changed size resizes the viewport.
pub fn place(p: *PaneView, rect: Rect) !void {
    p.rect = rect;
    // Clipped leaves keep their last positive size.
    const size: Vt.Size = .{ .cols = @max(rect.width, 1), .rows = @max(rect.height, 1) };
    if (!p.started) {
        p.stream.size = size;
        try p.stream.attach(null);
        p.started = true;
    } else if (rect.width > 0 and rect.height > 0) try p.stream.viewport(size);
}

// ------------------------------------------------------------ scroll

/// The absolute row shown at the top of the pane's rectangle.
pub fn topRow(p: *const PaneView) u64 {
    const vt = p.stream.vt orelse return 0;
    const r = vt.rows();
    if (p.scroll) |top| if (p.scroll_epoch == r.epoch) return top;
    return p.liveTop();
}

/// The top row of the live view: `active`, or below it when a pane
/// shorter than the terminal is cropped to keep the cursor visible.
pub fn liveTop(p: *const PaneView) u64 {
    const vt = p.stream.vt orelse return 0;
    const r = vt.rows();
    const cursor = vt.cursor();
    const height = p.rect.height;
    return r.active + if (height > 0 and cursor.y >= height) cursor.y + 1 - height else 0;
}

/// Rows this screen may scroll to: loaded history, or rows still loading,
/// up to the live view's top. That is below `active` when the view is
/// cropped, so the cropped active rows are reachable too.
fn scrollBounds(p: *const PaneView) ?struct { low: u64, high: u64 } {
    const vt = p.stream.vt orelse return null;
    const r = vt.rows();
    const low = if (p.stream.pendingRows()) |pending| pending.low else r.oldest;
    return .{ .low = low, .high = p.liveTop() };
}

/// Scroll `delta` rows, within the scroll bounds; at the live view's top
/// it follows the live view again. False when the pane has no rows yet.
pub fn scrollBy(p: *PaneView, delta: i64) bool {
    const b = p.scrollBounds() orelse return false;
    const epoch = p.stream.vt.?.rows().epoch;
    if (p.scroll != null and p.scroll_epoch != epoch) p.scroll = null;
    const top: i64 = @intCast(p.scroll orelse b.high);
    const next = std.math.clamp(
        top + delta,
        @as(i64, @intCast(b.low)),
        @as(i64, @intCast(b.high)),
    );
    p.scroll = if (next >= b.high) null else @intCast(next);
    p.scroll_epoch = epoch;
    return true;
}

/// `{` / `}`: put the previous / next OSC 133 A prompt row
/// at the top of the view. With no mark that way the view stays (false).
pub fn jumpCommand(p: *PaneView, dir: enum { prev, next }) bool {
    const vt = p.stream.vt orelse return false;
    const b = p.scrollBounds() orelse return false;
    const rows = vt.rows();
    const top = p.topRow();
    const from = std.math.clamp(top, rows.oldest, rows.end);
    // From the loading band the oldest loaded row is below the top too,
    // and `nextPromptRow` only looks strictly below `from`.
    const oldest_starts = dir == .next and top < rows.oldest and rows.oldest < rows.end and
        (vt.rowPrompt(rows.epoch, rows.oldest) catch return false) == .start;
    const found = if (oldest_starts) rows.oldest else (switch (dir) {
        .prev => vt.prevPromptRow(rows.epoch, from),
        .next => vt.nextPromptRow(rows.epoch, from),
    }) catch return false;
    const row = found orelse return false;
    if (row < b.low) return false;
    // A mark at or below the live view's top is the live view.
    p.scroll = if (row >= b.high) null else row;
    p.scroll_epoch = rows.epoch;
    return true;
}

/// Back to the live view, dropping the selection and copy mode. True when
/// anything changed.
pub fn follow(p: *PaneView) bool {
    if (p.scroll == null and p.selection == null and p.copy == null) return false;
    p.scroll = null;
    p.selection = null;
    p.copy = null;
    return true;
}

/// A pane whose last draw can be patched row by row: it follows its
/// live active area, uncropped, with no local selection.
pub fn patchable(p: *const PaneView) bool {
    const vt = p.stream.vt orelse return false;
    if (p.scroll != null or
        p.selection != null or
        p.copy != null or
        p.rect.width == 0 or
        p.rect.height == 0) return false;
    return p.topRow() == vt.rows().active;
}

// ------------------------------------------------------------ selection

/// A mouse gesture at `point` (absolute row) for the local selection: a
/// press starts one, replacing copy mode's; a drag moves its head; a
/// release ends it. True when a release ends a selection worth copying.
pub fn select(p: *PaneView, action: MouseAction, point: Point, epoch: u64) bool {
    switch (action) {
        .press => {
            // A mouse selection replaces the keyboard one.
            p.copy = null;
            p.selection = .{ .epoch = epoch, .anchor = point, .head = point };
        },
        .drag, .motion => if (p.selection) |*s| if (s.dragging and s.epoch == epoch) {
            s.head = point;
        },
        .release => if (p.selection) |*s| {
            s.head = point;
            s.dragging = false;
            return !std.meta.eql(s.anchor, s.head);
        },
    }
    return false;
}

/// A selection worth copying: dragged across cells, or made in copy mode.
pub fn hasSelection(p: *const PaneView) bool {
    const sel = p.selection orelse return false;
    const vt = p.stream.vt orelse return false;
    if (sel.epoch != vt.rows().epoch) return false;
    return p.copy != null or !std.meta.eql(sel.anchor, sel.head);
}

/// The selected text, rows joined by newlines without their trailing
/// blanks; null with no selection in the current epoch. The cells of an
/// image are spaces, whatever text it covers. Owned by `a`.
pub fn selectionText(p: *const PaneView, a: std.mem.Allocator) !?[]u8 {
    const s = p.selection orelse return null;
    const vt = p.stream.vt orelse return null;
    const r = vt.rows();
    if (s.epoch != r.epoch) return null;
    const start, const end = s.ordered();
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(a);
    const shows_images = p.stream.images;
    var images: []Vt.ImagePlacement = &.{};
    defer a.free(images);
    var images_top = @max(start.row, r.oldest);
    var row = images_top;
    while (row <= end.row and row < r.end) : (row += 1) {
        // The placements of one screenful of rows at a time.
        if (shows_images and (row == images_top or row - images_top >= vt.size().rows)) {
            const next = try vt.imagePlacements(a, r.epoch, row);
            a.free(images);
            images = next;
            images_top = row;
        }
        const from: u16 = if (row == start.row) start.col else 0;
        const to: u16 = if (row == end.row)
            @min(end.col, vt.size().cols -| 1)
        else
            vt.size().cols -| 1;
        const line_start = out.items.len;
        var col = from;
        while (col <= to) : (col += 1) {
            const cell = try vt.readCell(a, r.epoch, row, col);
            defer a.free(cell.text);
            if (placeholder.isIn(cell.text) or covered(images, row - images_top, col)) {
                try out.append(a, ' ');
            } else if (cell.width != 0) try out.appendSlice(a, cell.text);
        }
        // Trailing blanks are layout, not text.
        while (out.items.len > line_start and
            out.items[out.items.len - 1] == ' ') out.items.len -= 1;
        if (row != end.row) try out.append(a, '\n');
    }
    return try out.toOwnedSlice(a);
}

/// Whether one of `images` hides the text at `row`, counted from the row
/// they were listed from, and `col`.
fn covered(images: []const Vt.ImagePlacement, row: u64, col: u16) bool {
    return for (images) |i| {
        if (i.z >= 0 and
            row >= i.row and row < @as(i64, i.row) + i.rows and
            col >= i.col and col < @as(i64, i.col) + i.cols) break true;
    } else false;
}

// ------------------------------------------------------------ copy mode

/// Cells as copy mode reads them.
pub const CopyCells = struct {
    vt: term.Vt,
    epoch: u64,

    fn charAt(ctx: *const anyopaque, row: u64, col: u16) u21 {
        const self: *const CopyCells = @ptrCast(@alignCast(ctx));
        var buf: term.Vt.CellBuffer = undefined;
        // A grapheme too long for the buffer is still a word character.
        const cell = (self.vt.readCellBuf(
            &buf,
            self.epoch,
            row,
            col,
        ) catch return ' ') orelse return 'x';
        // A wide character's spacer cell belongs to its word.
        if (cell.text.len == 0) return if (cell.width == 0) 'x' else ' ';
        const n = std.unicode.utf8ByteSequenceLength(cell.text[0]) catch return 'x';
        if (n > cell.text.len) return 'x';
        return std.unicode.utf8Decode(cell.text[0..n]) catch 'x';
    }
};

/// The rows copy mode may visit: loaded history down to the live view's
/// last row.
/// `rect` less the rows a lifted frame line covers: what is drawn.
pub fn shown(p: *const PaneView) Rect {
    var r = p.rect;
    r.height -|= p.lift;
    return r;
}

/// Set the lifted rows. A copy mode cursor that was on one is moved into
/// view.
pub fn setLift(p: *PaneView, lift: u16) void {
    if (p.lift == lift) return;
    p.lift = lift;
    if (p.copy == null) return;
    const vt = p.stream.vt orelse return;
    const cells: CopyCells = .{ .vt = vt, .epoch = vt.rows().epoch };
    const g = p.copyGrid(&cells) orelse return;
    const st = &p.copy.?;
    st.cursor = g.clamp(st.cursor);
    p.keepCopyInView(vt.rows());
}

pub fn copyGrid(p: *const PaneView, cells: *const CopyCells) ?copy_mode.Grid {
    const rows = cells.vt.rows();
    const h = p.shown().height;
    const cols = @min(cells.vt.size().cols, p.rect.width);
    if (h == 0 or cols == 0) return null;
    const end = @min(rows.end, p.liveTop() + h);
    if (end <= rows.oldest) return null;
    return .{
        .ctx = cells,
        .cols = cols,
        .low = rows.oldest,
        .high = end - 1,
        .top = p.topRow(),
        .height = h,
        .charAt = CopyCells.charAt,
    };
}

/// Start copy mode on the pane's cursor, or on the view's last
/// row when the cursor is scrolled out of it. False when the pane has
/// nothing to copy from.
pub fn enterCopy(p: *PaneView) bool {
    const vt = p.stream.vt orelse return false;
    const rows = vt.rows();
    if (p.shown().height == 0) return false;
    if (p.scroll != null and p.scroll_epoch != rows.epoch) p.scroll = null;
    const top = p.topRow();
    const h: u64 = p.shown().height;
    const cur = vt.cursor();
    const y = rows.active + cur.y;
    const at: copy_mode.Point = if (y >= top and y < top + h)
        .{ .row = y, .col = cur.x }
    else
        .{ .row = top + h - 1, .col = 0 };
    p.copy = .{ .epoch = rows.epoch, .cursor = at };
    p.selection = null;
    const cells: CopyCells = .{ .vt = vt, .epoch = rows.epoch };
    if (p.copyGrid(&cells)) |g| p.copy.?.cursor = g.clamp(at);
    return true;
}

pub fn leaveCopy(p: *PaneView) void {
    p.copy = null;
    p.selection = null;
    p.scroll = null;
}

/// What a key in copy mode leaves the caller to do.
pub const CopyResult = enum {
    none,
    /// The search found nothing: say so (`copy.last` is the pattern).
    not_found,
    /// Copy mode is over: `leaveCopy`.
    leave,
    /// Copy the selection, then `leaveCopy`.
    yank,
};

/// A key in copy mode (`key`, null for one copy mode has no use for):
/// move, search or select, keeping the cursor in view by scrolling no
/// further than needed.
pub fn copyKey(p: *PaneView, key: ?copy_mode.Key) CopyResult {
    const vt = p.stream.vt orelse return .leave;
    const rows = vt.rows();
    if (p.copy.?.epoch != rows.epoch) return .leave;
    const cells: CopyCells = .{ .vt = vt, .epoch = rows.epoch };
    const g = p.copyGrid(&cells) orelse return .none;
    const k = key orelse return .none;
    const st = &p.copy.?;
    var result: CopyResult = .none;
    switch (st.key(g, k)) {
        .none, .moved => {},
        .not_found => result = .not_found,
        .exit => return .leave,
        .yank => {
            p.syncCopy(g.cols);
            return .yank;
        },
        .prompt_prev, .prompt_next => |dir| {
            const found = (if (dir == .prompt_prev) vt.prevPromptRow(
                rows.epoch,
                st.cursor.row,
            ) else vt.nextPromptRow(rows.epoch, st.cursor.row)) catch null;
            if (found) |row| if (row >= g.low and row <= g.high) {
                st.cursor = .{ .row = row, .col = 0 };
            };
        },
    }

    p.syncCopy(g.cols);
    st.found = st.matches(g);
    p.keepCopyInView(rows);
    return result;
}

/// Scroll no further than needed to show the copy cursor.
fn keepCopyInView(p: *PaneView, rows: anytype) void {
    const top = p.topRow();
    const h: u64 = p.shown().height;
    const row = p.copy.?.cursor.row;
    const want = if (row < top) row else if (row >= top + h) row + 1 - h else top;
    if (want != top) {
        p.scroll = if (want >= p.liveTop()) null else want;
        p.scroll_epoch = rows.epoch;
    }
}

/// The copy mode's selection is what the screen draws and copies.
fn syncCopy(p: *PaneView, cols: u16) void {
    const st = p.copy orelse return;
    p.selection = if (st.selection(cols)) |ends|
        .{ .epoch = st.epoch, .anchor = ends[0], .head = ends[1], .dragging = false }
    else
        null;
}

/// `match i of n`, `n matches` when the cursor is on none, or `no match`.
pub fn matchText(buf: []u8, c: copy_mode.Count) []const u8 {
    if (c.total == 0) return "no match";
    if (c.index == 0) return std.fmt.bufPrint(buf, "{d} matches", .{c.total}) catch "";
    return std.fmt.bufPrint(buf, "match {d} of {d}", .{ c.index, c.total }) catch "";
}

/// Copy mode's state for the pane's top border:
/// `match i of n · line n of m · p% · following off`. Empty when not in
/// copy mode.
pub fn copyNote(p: *const PaneView, buf: []u8) []const u8 {
    const st = p.copy orelse return "";
    const vt = p.stream.vt orelse return "";
    const cells: CopyCells = .{ .vt = vt, .epoch = st.epoch };
    const g = p.copyGrid(&cells) orelse return "";
    const m = g.high - g.low + 1;
    const n = std.math.clamp(st.cursor.row, g.low, g.high) - g.low + 1;
    var mbuf: [48]u8 = undefined;
    const found = if (st.editing == null) if (st.found) |f| matchText(&mbuf, f) else "" else "";
    return std.fmt.bufPrint(buf, "{s}{s}line {d} of {d} · {d}% · following {s}", .{
        found,
        if (found.len > 0) " · " else "",
        n,
        m,
        n * 100 / m,
        if (p.scroll == null) "on" else "off",
    }) catch "";
}
