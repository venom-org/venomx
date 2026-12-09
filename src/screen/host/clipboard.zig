//! A screen's half of a pane's clipboard write: the OSC 52 it writes to its
//! host terminal for a `pane.clipboard` event that names it. The server
//! picks the screen (`server/clipboard.zig`).

const std = @import("std");
const Value = std.json.Value;
const json = @import("proto").json;

/// A screen's side: appends OSC 52 to `out` (the bytes for its host
/// terminal) when the `pane.clipboard` event `data` names `screen`. An
/// event without its text, or with a bad selection or text, writes nothing.
pub fn forward(
    out: *std.ArrayList(u8),
    a: std.mem.Allocator,
    data: Value,
    screen: ?[]const u8,
) !void {
    const mine = screen orelse return;
    if (!std.mem.eql(u8, json.str(data, "screen") orelse return, mine)) return;
    const sel = json.str(data, "selection") orelse return;
    const text = json.str(data, "data") orelse return;
    if (sel.len != 1 or std.mem.indexOfScalar(u8, "cps", sel[0]) == null) return;
    // Base64 only: nothing else may reach the host inside the sequence.
    for (text) |ch| if (!std.ascii.isAlphanumeric(ch) and
        ch != '+' and
        ch != '/' and
        ch != '=') return;
    try out.print(a, "\x1b]52;{s};{s}\x1b\\", .{ sel, text });
}

test "a screen writes OSC 52 only for itself, and only base64" {
    const a = std.testing.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    const Case = struct { json: []const u8, want: []const u8 };
    const cases = [_]Case{
        .{
            .json = "{\"pane\":\"p0\",\"screen\":\"s1\",\"selection\":\"c\",\"data\":\"aGk=\"}",
            .want = "\x1b]52;c;aGk=\x1b\\",
        },
        .{
            .json = "{\"pane\":\"p0\",\"screen\":\"s1\",\"selection\":\"p\",\"data\":\"\"}",
            .want = "\x1b]52;p;\x1b\\",
        },
        .{
            .json = "{\"pane\":\"p0\",\"screen\":\"s2\",\"selection\":\"c\",\"data\":\"aGk=\"}",
            .want = "",
        },
        .{ .json = "{\"pane\":\"p0\",\"screen\":\"s1\",\"selection\":\"c\"}", .want = "" },
        .{
            .json = "{\"pane\":\"p0\",\"screen\":\"s1\",\"selection\":\"x\",\"data\":\"aGk=\"}",
            .want = "",
        },
        .{
            .json = "{\"pane\":\"p0\",\"screen\":\"s1\",\"selection\":\"c\",\"data\":\"aGk=;0\"}",
            .want = "",
        },
    };

    for (cases) |c| {
        out.clearRetainingCapacity();
        const parsed = try std.json.parseFromSlice(Value, a, c.json, .{});
        defer parsed.deinit();
        try forward(&out, a, parsed.value, "s1");
        try std.testing.expectEqualStrings(c.want, out.items);
    }

    // A screen that has no id yet writes nothing.
    out.clearRetainingCapacity();
    const parsed = try std.json.parseFromSlice(Value, a, cases[0].json, .{});
    defer parsed.deinit();
    try forward(&out, a, parsed.value, null);
    try std.testing.expectEqualStrings("", out.items);
}
