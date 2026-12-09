//! The tray's `+n`: venom-term's status-line layout, with a group that
//! lost members for room ending in `+n`, n the members it dropped. The
//! members still go lowest priority first; the marker takes the place of
//! as many as it needs.

const std = @import("std");
const cs = @import("term_chrome").status;
const more_id = @import("../core/root.zig").status_layout.tray_more_id;

pub fn layout(a: std.mem.Allocator, items: []const cs.Item, cols: u16) ![]cs.Placed {
    var cur = items;
    var placed = try cs.layout(a, cur, cols);
    for (items, 0..) |it, i| {
        if (it.members.len == 0) continue;
        const shown = whole(placed, it.id) orelse 0;
        if (shown >= it.members.len) continue;
        var keep = shown;
        while (true) {
            const trial = try a.dupe(cs.Item, cur);
            const members = try a.alloc(cs.Member, keep + 1);
            @memcpy(members[0..keep], it.members[0..keep]);
            members[keep] = .{
                .id = more_id,
                .text = try std.fmt.allocPrint(a, "+{d}", .{it.members.len - keep}),
                .priority = 0,
                .style = "",
            };
            trial[i].members = members;
            const got = try cs.layout(a, trial, cols);
            if (whole(got, it.id) == members.len) {
                cur = trial;
                placed = got;
                break;
            }
            if (keep == 0) break;
            keep -= 1;
        }
    }
    return placed;
}

/// How many members of group `id` were placed whole; null when it was not
/// placed, or was cut short with `…`.
fn whole(placed: []const cs.Placed, id: []const u8) ?usize {
    for (placed) |p| if (std.mem.eql(u8, p.id, id)) {
        var w: usize = 0;
        for (p.members, 0..) |m, i| w += m.width + @intFromBool(i > 0);
        return if (w == cs.width(p.text)) p.members.len else null;
    };
    return null;
}

test "the tray drops its lowest members behind +2 at 60 columns" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var members: [8]cs.Member = undefined;
    const names = [_][]const u8{ "A1", "B2", "C3", "D4", "E5", "F6", "G7", "H8" };
    for (&members, names, 0..) |*m, n, i| m.* = .{
        .id = n,
        .text = n,
        .priority = @intCast(90 - i),
        .style = "",
    };

    // 38 cells on the left and the side gap leave the tray 20 of 60.
    const items = [_]cs.Item{
        .{
            .id = "left",
            .text = &@as([38]u8, @splat('x')),
            .side = .left,
            .priority = 100,
            .style = "",
        },
        .{
            .id = "venomx.tray",
            .text = "",
            .side = .right,
            .priority = 60,
            .style = "",
            .members = &members,
        },
    };

    const placed = try layout(a, &items, 60);
    const tray = for (placed) |p| {
        if (std.mem.eql(u8, p.id, "venomx.tray")) break p;
    } else return error.TestUnexpectedResult;

    try std.testing.expectEqualStrings("A1 B2 C3 D4 E5 F6 +2", tray.text);
    try std.testing.expectEqualStrings(more_id, cs.hit(placed, @intCast(tray.x + 18)).?);
    // Room for all: no marker.
    const wide = try layout(a, &items, 80);
    for (wide) |p| if (std.mem.eql(u8, p.id, "venomx.tray")) try std.testing.expectEqualStrings(
        "A1 B2 C3 D4 E5 F6 G7 H8",
        p.text,
    );

    // Room for the marker alone.
    const narrow = try layout(a, &items, 44);
    for (narrow) |p| if (std.mem.eql(
        u8,
        p.id,
        "venomx.tray",
    )) try std.testing.expectEqualStrings("+8", p.text);
}
