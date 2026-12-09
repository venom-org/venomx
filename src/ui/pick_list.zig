//! The filter of a picker list: a fuzzy query ranks the items that match it,
//! best first, list order breaking ties. A list that keeps the rest lists the
//! items that do not match after the matches, in list order, to be drawn dim.
//! Pure: the caller owns the items and draws them.

const std = @import("std");
const fuzzy = @import("../core/root.zig").fuzzy;
const term = @import("venom-term");
const scroll = term.widgets.list;

/// The indexes of `items` (each the texts a query term may match in) in the
/// order to list them, and how many of the first ones match `query`.
pub const Ranked = struct { order: []usize, matched: usize };

/// Fills `out` with the order for `query`; returns the number of matches. An
/// empty query matches every item and keeps list order.
pub fn rank(
    a: std.mem.Allocator,
    out: *std.ArrayList(usize),
    items: []const []const []const u8,
    query: []const u8,
    keep_rest: bool,
) !usize {
    const Scored = struct { i: usize, s: i32 };
    var scored: std.ArrayList(Scored) = .empty;
    defer scored.deinit(a);
    for (items, 0..) |fields, i| {
        if (fuzzy.scoreFields(fields, query)) |s| try scored.append(a, .{ .i = i, .s = s });
    }
    std.mem.sort(Scored, scored.items, {}, struct {
        fn lt(_: void, x: Scored, y: Scored) bool {
            return x.s > y.s or (x.s == y.s and x.i < y.i);
        }
    }.lt);
    out.clearRetainingCapacity();
    try out.ensureTotalCapacity(a, if (keep_rest) items.len else scored.items.len);
    for (scored.items) |x| out.appendAssumeCapacity(x.i);
    const matched = scored.items.len;
    if (keep_rest) for (0..items.len) |i| {
        if (std.mem.indexOfScalar(usize, out.items[0..matched], i) == null)
            out.appendAssumeCapacity(i);
    };
    return matched;
}

/// Drops the last character of `q`, not just its last byte.
pub fn backspace(q: *std.ArrayList(u8)) void {
    var n = q.items.len;
    while (n > 0) {
        n -= 1;
        if (q.items[n] & 0xc0 != 0x80) break;
    }
    q.items.len = n;
}

/// The outer height of a fixed-height list box in an area `area_rows`
/// high: about 70% of it, the whole area in a short terminal. It depends on
/// the area alone, so filtering never changes it.
pub fn boxHeight(area_rows: u16) u16 {
    if (area_rows <= 20) return area_rows;
    return area_rows * 7 / 10;
}

/// What a scrolled list shows: its first row, and the scroll bar's thumb
/// (row and length within the `rows` rows of the list) when the list is
/// longer than the box.
pub const View = struct {
    top: usize,
    thumb: ?struct { at: usize, len: usize } = null,
};

/// The view of `n` items in `rows` rows with `selected` listed, moving the
/// previous first row `top` as little as it takes.
pub fn view(top: usize, selected: usize, rows: usize, n: usize) View {
    if (rows == 0 or n <= rows) return .{ .top = 0 };
    const t = scroll.scrollTop(
        .{ .top = top, .selected = selected, .count = n, .room = rows },
        {},
        scroll.oneLine,
    );
    const len = @max(1, rows * rows / n);
    return .{ .top = t, .thumb = .{ .at = t * (rows - len) / (n - rows), .len = len } };
}

const testing = std.testing;

fn ranked(
    items: []const []const []const u8,
    query: []const u8,
    keep_rest: bool,
) !struct { std.ArrayList(usize), usize } {
    var out: std.ArrayList(usize) = .empty;
    errdefer out.deinit(testing.allocator);
    const n = try rank(testing.allocator, &out, items, query, keep_rest);
    return .{ out, n };
}

const sessions = [_][]const []const u8{
    &.{ "s0", "home", "standing", "~" },
    &.{ "s1", "docs", "project", "~/work" },
    &.{ "s2", "scratchpad", "standing", "~" },
    &.{ "s3", "payments", "project", "~/src/payments" },
};

test "an empty query lists every item in list order" {
    var r = try ranked(&sessions, "", true);
    defer r[0].deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 4), r[1]);
    try testing.expectEqualSlices(usize, &.{ 0, 1, 2, 3 }, r[0].items);
}

test "matches come first, best first, then the rest in list order" {
    var r = try ranked(&sessions, "pay", true);
    defer r[0].deinit(testing.allocator);
    // Only `payments` holds p, a, y in order.
    try testing.expectEqual(@as(usize, 1), r[1]);
    try testing.expectEqualSlices(usize, &.{ 3, 0, 1, 2 }, r[0].items);
}

test "a term may match the kind or root, and ties keep list order" {
    var r = try ranked(&sessions, "stand", true);
    defer r[0].deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 2), r[1]);
    try testing.expectEqualSlices(usize, &.{ 0, 2, 1, 3 }, r[0].items);
    var by_root = try ranked(&sessions, "work", false);
    defer by_root[0].deinit(testing.allocator);
    try testing.expectEqualSlices(usize, &.{1}, by_root[0].items);
}

test "a fuzzy query ranks a tight match above a scattered one" {
    var r = try ranked(&sessions, "sc", true);
    defer r[0].deinit(testing.allocator);
    // `scratchpad` starts with it; `s0`..`s3` and `standing` match only `s`
    // then a later `c`, if at all.
    try testing.expectEqual(@as(usize, 2), r[0].items[0]);
}

test "without the rest, items that do not match are left out" {
    var r = try ranked(&sessions, "zz", false);
    defer r[0].deinit(testing.allocator);
    try testing.expectEqual(@as(usize, 0), r[1]);
    try testing.expectEqual(@as(usize, 0), r[0].items.len);
}

test "backspace drops a whole character" {
    var q: std.ArrayList(u8) = .empty;
    defer q.deinit(testing.allocator);
    try q.appendSlice(testing.allocator, "a▲");
    backspace(&q);
    try testing.expectEqualStrings("a", q.items);
    backspace(&q);
    backspace(&q);
    try testing.expectEqualStrings("", q.items);
}

test "the box keeps one height for an area and fills a short one" {
    try testing.expectEqual(@as(u16, 14), boxHeight(14));
    try testing.expectEqual(@as(u16, 35), boxHeight(50));
}

test "a short list does not scroll; a long one follows the selection with a thumb" {
    try testing.expectEqual(View{ .top = 0 }, view(5, 3, 10, 8));
    // 40 items in 10 rows: the thumb is 2 rows, at the top, then the bottom.
    const first = view(0, 0, 10, 40);
    try testing.expectEqual(@as(usize, 0), first.top);
    try testing.expectEqual(@as(usize, 0), first.thumb.?.at);
    try testing.expectEqual(@as(usize, 2), first.thumb.?.len);
    const last = view(0, 39, 10, 40);
    try testing.expectEqual(@as(usize, 30), last.top);
    try testing.expectEqual(@as(usize, 8), last.thumb.?.at);
    // Moving up inside the view keeps it; above it, the view follows.
    try testing.expectEqual(@as(usize, 30), view(30, 32, 10, 40).top);
    try testing.expectEqual(@as(usize, 25), view(30, 25, 10, 40).top);
    // A filter that shrinks the list pulls the view back.
    try testing.expectEqual(@as(usize, 2), view(30, 5, 10, 12).top);
}
