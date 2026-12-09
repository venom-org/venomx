//! The fangs on a surface: the empty state of a session with no panes. Two
//! fangs as heavy scanlines in `ansi-7`, the drop in the signal colour.
//! The command line draws the same mark through venom-std's shared screens.

const std = @import("std");
const term = @import("venom-term");

/// The version the fangs' caption prints.
pub const version = @import("../core/root.zig").version.version;
pub const tagline = "terminal multiplexer for humans and agents";

/// One line per row. The drop is the only `●`; every other glyph is a scanline.
pub const rows = @import("cli").screens.fang.rows;
/// Columns the art takes, and where a caption starts (rows 1 and 2).
pub const art_width = 14;
pub const caption_col = 17;
pub const height: u16 = rows.len;
const drop = "●";

fn isDrop(glyph: []const u8) bool {
    return std.mem.eql(u8, glyph, drop);
}

/// `ansi-7` for the scanlines, the signal for the drop.
fn glyphStyle(chrome: term.theme.Chrome, glyph: []const u8) term.Style {
    return .{ .fg = if (isDrop(glyph)) chrome.signal() else chrome.ansi(7) };
}

/// Draws the fangs with their top-left at (`x`, `y`) on a surface, clipped to
/// `region`. Captions go in rows 1 and 2.
pub fn draw(
    surface: *term.Surface,
    region: term.Region,
    chrome: term.theme.Chrome,
    x: u16,
    y: u16,
    captions: []const []const u8,
) !void {
    for (rows, 0..) |row, dy| {
        const row_y = y +| @as(u16, @intCast(dy));
        if (row_y >= region.y +| region.height) break;
        var col: u16 = x;
        var it = (try std.unicode.Utf8View.init(row)).iterator();
        while (it.nextCodepointSlice()) |glyph| : (col +|= 1) {
            if (glyph[0] == ' ' or col >= region.x +| region.width) continue;
            try surface.text(
                .{ .x = col, .y = row_y, .width = 1, .height = 1 },
                glyph,
                glyphStyle(chrome, glyph),
            );
        }
        if (dy >= 1 and dy - 1 < captions.len and x +| caption_col < region.x +| region.width) {
            const style: term.Style = if (dy == 1)
                chrome.text(chrome.theme.roles.fg)
            else
                chrome.mutedText();
            const left = x +| caption_col;
            try surface.text(
                .{ .x = left, .y = row_y, .width = region.x +| region.width -| left, .height = 1 },
                captions[dy - 1],
                style,
            );
        }
    }
}

/// The widest line the fangs and captions need, in columns.
pub fn width(captions: []const []const u8) u16 {
    var w: usize = art_width;
    for (captions) |c| w = @max(w, caption_col + (std.unicode.utf8CountCodepoints(c) catch c.len));
    return @intCast(@min(w, std.math.maxInt(u16)));
}
