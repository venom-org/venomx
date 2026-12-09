//! Cell geometry both the server and the screens use: a rectangle of
//! terminal cells. Pure, with no layout or drawing of its own.

const Region = @import("venom-term").Region;

pub const Rect = struct {
    x: u16 = 0,
    y: u16 = 0,
    width: u16 = 0,
    height: u16 = 0,

    /// Whether the cell at `x`, `y` is inside.
    pub fn contains(r: Rect, x: i32, y: i32) bool {
        return x >= r.x and
            y >= r.y and
            x < @as(i32, r.x) + r.width and
            y < @as(i32, r.y) + r.height;
    }

    /// The same cells as a venom-term drawing region.
    pub fn region(r: Rect) Region {
        return .{ .x = r.x, .y = r.y, .width = r.width, .height = r.height };
    }
};
