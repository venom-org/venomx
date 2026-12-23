//! A pane's content as the screen draws it: its rows from the VT (or a
//! placeholder while it has none), the loading band, copy mode's search
//! matches, selection and search line, the command block of a scrolled
//! pane, the exit label of an untiled pane, the scroll label and the cursor. Its border is
//! `pane_border.zig`. Free functions over `App`; no state of their own.

const std = @import("std");
const term = @import("venom-term");
const app_mod = @import("app.zig");
const copy_mode = @import("copy_mode.zig");
const styles = @import("style.zig");
const Surface = term.Surface;
const App = app_mod.App;
const PaneView = app_mod.PaneView;
const centered = app_mod.centered;
const cornerLabel = app_mod.cornerLabel;
const utf8Of = App.utf8Of;

/// The copy mode search line (`/text` or `?text`) on one row, with the
/// cursor at its end and `match i of n` at the right when it fits.
fn drawSearchLine(
    self: *App,
    surface: *Surface,
    row: term.Region,
    dir: copy_mode.Dir,
    cps: []const u21,
    found: ?copy_mode.Count,
) !void {
    var buf: [1 + copy_mode.Pattern.max * 4]u8 = undefined;
    buf[0] = if (dir == .forward) '/' else '?';
    const text = buf[0 .. 1 + utf8Of(buf[1..], cps).len];
    const base = self.chrome.statusBar();
    try surface.clear(row, base);
    try surface.text(row, text, base);
    var cbuf: [48]u8 = undefined;
    const n = if (found) |f| PaneView.matchText(&cbuf, f) else "";
    const w: u16 = @intCast(n.len);
    if (n.len > 0 and 1 + cps.len + 2 + n.len + 1 <= row.width) {
        var dim = self.chrome.mutedText();
        dim.bg = base.bg;
        try surface.text(
            .{ .x = row.x + row.width - w - 1, .y = row.y, .width = w, .height = 1 },
            n,
            dim,
        );
    }
    surface.setCursor(
        .{ .x = row.x + @as(u16, @intCast(@min(1 + cps.len, row.width -| 1))), .y = row.y },
    );
}

/// The last search's matches in view, drawn on a `yellow` fill.
fn searchMatches(self: *App, surface: *Surface, p: *const PaneView, top: u64) !void {
    const st = p.copy orelse return;
    if (st.last.len == 0 or st.editing != null) return;
    const vt = p.stream.vt orelse return;
    const cells: PaneView.CopyCells = .{ .vt = vt, .epoch = st.epoch };
    const g = p.copyGrid(&cells) orelse return;
    const pat = st.last.slice();
    const t = self.chrome.theme;
    const mark = self.chrome.fill(t.hues.yellow, t.roles.bg);
    const r = p.shown();
    for (0..r.height) |y| {
        const row = top + y;
        if (row < g.low or row > g.high) continue;
        var col: u16 = 0;
        while (col < g.cols) : (col += 1) {
            if (!copy_mode.matchAt(g, pat, row, col)) continue;
            for (0..pat.len) |i| {
                const sx: u16 = @intCast(r.x + col + i);
                const sy: u16 = @intCast(r.y + y);
                var cell = surface.get(sx, sy) orelse continue;
                cell.style = mark;
                try surface.put(sx, sy, cell);
            }
            col += @intCast(pat.len - 1);
        }
    }
}

pub const Redraw = enum { all, changed };

pub fn drawPane(self: *App, surface: *Surface, p: *PaneView) !void {
    return drawPaneWith(self, surface, p, .all);
}

pub fn drawPaneWith(self: *App, surface: *Surface, p: *PaneView, redraw: Redraw) !void {
    // The state mark and the needs-you colour are on the pane's border, drawn with it, not over
    // the pane's first row.
    try drawPaneContent(self, surface, p, redraw);
}

fn drawPaneContent(self: *App, surface: *Surface, p: *PaneView, redraw: Redraw) !void {
    const r = p.shown();
    if (r.width == 0 or r.height == 0) return;
    const region = r.region();
    const vt = p.stream.vt orelse {
        const label = if (p.stream.closed) |c|
            c
        else if (p.stream.phase == .closed)
            "closed"
        else
            "loading…";
        var buf: [96]u8 = undefined;
        // An unreadable leaf stays visible as a placeholder.
        const text = if (p.stream.closed != null and std.mem.startsWith(u8, label, "denied"))
            std.fmt.bufPrint(
                &buf,
                "{s}: unavailable ({s})",
                .{ p.stream.pane, label },
            ) catch label
        else
            label;
        return centered(surface, region, text, self.chrome.mutedText());
    };

    const rows = vt.rows();
    // A resize or reset starts a new epoch; an old scroll row is void.
    if (p.scroll != null and p.scroll_epoch != rows.epoch) p.scroll = null;
    const top = p.topRow();
    // Rows still arriving as SCROLLBACK are drawn as a loading band.
    const loading: u16 = if (top < rows.oldest)
        @intCast(@min(rows.oldest - top, r.height))
    else
        0;

    const dim = self.chrome.mutedText();
    for (0..loading) |y| try surface.text(
        .{ .x = r.x, .y = r.y + @as(u16, @intCast(y)), .width = r.width, .height = 1 },
        "·· loading history ··",
        dim,
    );

    if (loading < r.height) {
        const below: term.Region = .{
            .x = r.x,
            .y = r.y + loading,
            .width = r.width,
            .height = r.height - loading,
        };
        const first = top + loading;
        // Indexed colours 0 to 15 in the theme's ANSI 16, as programs are
        // told (OSC 4); other screens leave them to the host's palette.
        p.view.palette = if (self.paintsTheme()) self.chrome.theme.ansi else null;
        if (first == rows.active and p.scroll == null)
            p.view.follow()
        else
            try p.view.scrollTo(vt, first);
        if (redraw == .changed)
            try p.view.drawChanged(vt, surface, below)
        else
            try p.view.draw(vt, surface, below);
    }

    try searchMatches(self, surface, p, top);
    try highlight(self, surface, p, top);
    try commandBlock(self, surface, p, top);
    // A tile in a session says it in its title; a float, popup, drawer or a
    // pane-target screen has no tile frame to carry it.
    const tiled = self.target == .session and self.overlay(p.stream.pane) == null;
    if (p.stream.exit) |e| if (!tiled) {
        var buf: [48]u8 = undefined;
        const label = switch (e) {
            .code => |c| std.fmt.bufPrint(
                &buf,
                " {s} exited {d} ",
                .{ if (c == 0) "●" else "✕", c },
            ) catch " exited ",
            .signal => |sig| std.fmt.bufPrint(&buf, " ✕ {s} ", .{sig}) catch " exited ",
        };
        try cornerLabel(surface, r, label, styles.roleFill(self.chrome, if (e == .code and
            e.code == 0) .ok else .danger));
    };

    // In copy mode the position is in the border instead.
    if (p.scroll != null and p.copy == null) {
        var buf: [48]u8 = undefined;
        const label = std.fmt.bufPrint(&buf, " -{d} ", .{p.liveTop() -| top}) catch "";
        try cornerLabel(surface, r, label, styles.roleFill(self.chrome, .warn));
    }

    if (p.copy) |st| if (st.epoch != rows.epoch) {
        p.copy = null;
        p.selection = null;
    };

    // A scrolled pane keeps its cursor while the cursor's row is
    // in view. In copy mode the copy cursor replaces it.
    if (self.focus) |f| if (std.mem.eql(u8, f, p.stream.pane) and self.prompt.line == null) {
        if (p.copy) |st| {
            // The search line takes the pane's last row.
            if (st.searchLine()) |line|
                return drawSearchLine(
                    self,
                    surface,
                    .{ .x = r.x, .y = r.y + r.height - 1, .width = r.width, .height = 1 },
                    line[0],
                    line[1],
                    st.found,
                );
            if (st.cursor.row >= top and
                st.cursor.row < top + r.height and
                st.cursor.col < r.width)
                surface.setCursor(
                    .{
                        .x = r.x + st.cursor.col,
                        .y = r.y + @as(u16, @intCast(st.cursor.row - top)),
                        .shape = .{ .kind = .block },
                    },
                );
            return;
        }
        const cursor = vt.cursor();
        const y = rows.active + cursor.y;
        // The program's DECSCUSR shape (vim's bar in insert mode)
        // reaches the host; an unshaped cursor keeps the host's own.
        if (cursor.visible and
            p.stream.exit == null and
            cursor.x < r.width and
            y >= top and
            y < top + r.height)
            surface.setCursor(
                .{
                    .x = r.x + cursor.x,
                    .y = r.y + @as(u16, @intCast(y - top)),
                    .shape = try vt.cursorShape(),
                },
            );
    };
}

fn highlight(self: *App, surface: *Surface, p: *const PaneView, top: u64) !void {
    const s = p.selection orelse return;
    const vt = p.stream.vt.?;
    if (s.epoch != vt.rows().epoch) return;
    const start, const end = s.ordered();
    const r = p.shown();
    for (0..r.height) |y| {
        const row = top + y;
        if (row < start.row or row > end.row) continue;
        const from: usize = if (row == start.row) start.col else 0;
        const to: usize = if (row == end.row) end.col else r.width -| 1;
        var x = from;
        while (x <= to and x < r.width) : (x += 1) {
            const sx: u16 = @intCast(r.x + x);
            const sy: u16 = @intCast(r.y + y);
            // Restyled in place: the cell keeps its text and OSC 8 link.
            var cell = surface.get(sx, sy) orelse continue;
            // Pane content, not chrome: a selection inverts whatever colours
            // the program drew the cell in.
            // Copy mode's selection is a `selection` fill instead.
            if (p.copy != null) {
                cell.style.bg = self.chrome.color(self.chrome.theme.roles.selection);
                cell.style.reverse = false;
            } else cell.style.reverse = !cell.style.reverse;
            try surface.put(sx, sy, cell);
        }
    }
}

/// While scrolled, the command block holding the top row
/// (a start row up to before the next one) is drawn on `bg_bar`. The
/// signal goes only on the command-mark cell of its prompt rows: the cell of
/// the tile's own left frame line, which is there for every tiled pane, the
/// leftmost and a lone one included, so a mark never takes a column from the
/// pane's PTY. The mark's colour wins over the frame's on that cell. Without
/// frames it is the separator left of the pane, which the leftmost ones lack.
/// A shell that sends only OSC 133 A (no C) leaves libghostty marking
/// every row up to the next prompt as continuation, so the signal then
/// runs down the whole block.
fn commandBlock(self: *App, surface: *Surface, p: *PaneView, top: u64) !void {
    if (p.scroll == null) return;
    const vt = p.stream.vt orelse return;
    const epoch = vt.rows().epoch;
    if (p.scroll_epoch != epoch) return;
    const r = p.shown();
    if (r.width == 0 or r.height == 0) return;
    // The start row at or above the top, cached for this epoch and top
    // while every row it covers is history, which does not change: an
    // active row can be rewritten in place. A trimmed start row or
    // backfill under a null search needs a new search; trimming alone
    // (every frame once history is full) does not.
    const rows = vt.rows();

    const oldest = rows.oldest;
    const cached = if (p.block_cache) |c|
        c.epoch == epoch and c.top == top and top < rows.active and
            (if (c.first) |f| f >= oldest else oldest >= c.oldest)
    else
        false;

    if (!cached) {
        const found: ?u64 = if ((vt.rowPrompt(epoch, top) catch return) == .start)
            top
        else
            (vt.prevPromptRow(epoch, top) catch return);
        p.block_cache = .{ .epoch = epoch, .oldest = oldest, .top = top, .first = found };
    }

    const first = p.block_cache.?.first orelse return;
    const ground = self.chrome.color(self.chrome.theme.roles.bg_bar);
    var mark = self.chrome.text(self.chrome.signalSwatch());
    mark.bg = ground;
    // A tiled pane has its frame's left line at `r.x - 1`; a float and a
    // pane-target screen have none.
    const first_x = if (self.hairlines()) self.tiledArea().x else 0;
    const on_frame = self.target == .session and
        self.overlay(p.stream.pane) == null and r.x > first_x;

    for (0..r.height) |y| {
        const row = top + y;
        const kind = vt.rowPrompt(epoch, row) catch return;
        // The next start row ends the block.
        if (row > first and kind == .start) break;
        const sy: u16 = @intCast(r.y + y);
        for (0..r.width) |x| {
            const sx: u16 = @intCast(r.x + x);
            var cell = surface.get(sx, sy) orelse continue;
            cell.style.bg = ground;
            try surface.put(sx, sy, cell);
        }
        if (on_frame and kind != .none)
            try surface.put(r.x - 1, sy, .{ .text = "▌", .width = 1, .style = mark });
    }
}
