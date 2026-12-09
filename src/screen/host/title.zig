//! The host terminal's title, set by a screen from its focused pane
//! when `attach.host_title` is on. The host's own title is pushed on the
//! terminal's title stack before the first write and popped at detach, so
//! the host gets its own title back.

const std = @import("std");

/// Saves the host's title on its title stack (XTWINOPS 22).
pub const push = "\x1b[22;2t";
/// Restores the title `push` saved (XTWINOPS 23).
pub const pop = "\x1b[23;2t";

/// Bytes of a title written to the host, at most.
pub const max_text = 256;

/// Appends OSC 2 with `title` to `out`: cut to `max_text` bytes on a UTF-8
/// boundary, control characters replaced by a space (a title is
/// program-controlled and must not end the sequence early).
pub fn write(out: *std.ArrayList(u8), a: std.mem.Allocator, title: []const u8) !void {
    var end = @min(title.len, max_text);
    if (end < title.len) while (end > 0 and title[end] & 0xc0 == 0x80) : (end -= 1) {};
    try out.appendSlice(a, "\x1b]2;");
    for (title[0..end]) |ch| try out.append(a, if (ch < 0x20 or ch == 0x7f) ' ' else ch);
    try out.appendSlice(a, "\x1b\\");
}

test "host title sequence" {
    const t = std.testing;
    const a = t.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try write(&out, a, "vim\x07 main.zig\x1b");
    try t.expectEqualStrings("\x1b]2;vim  main.zig \x1b\\", out.items);
    out.clearRetainingCapacity();
    // A cut never splits a character: "é" is two bytes at 255 and 256.
    var long: [257]u8 = @splat('x');
    long[255] = 0xc3;
    long[256] = 0xa9;
    try write(&out, a, &long);
    try t.expectEqual(@as(usize, 4 + 255 + 2), out.items.len);
    try t.expectEqual(@as(u8, 'x'), out.items[4 + 254]);
}
