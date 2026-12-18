//! A bracketed paste typed into one of the screen's own input lines: the
//! `:` prompt, a picker's filter, the rename box and the new-session box.
//! The text is cleaned as venom-term's `TextInput.insert` cleans a paste:
//! invalid UTF-8 and control characters are dropped, and newlines and tabs
//! become spaces, so a paste never submits. The line keeps its byte limit:
//! the first character that does not fit ends what the paste adds.
//!
//! The host hands the paste over in reads of any size, so a character
//! split between two reads waits here for its rest. Which line takes the
//! text is the screen's choice (`App.inputLine`), not this type's.

const std = @import("std");

const LinePaste = @This();

/// The start of a UTF-8 sequence that a later read completes.
part: [4]u8 = undefined,
part_len: u8 = 0,
/// The length `part` will have when complete.
part_want: u8 = 0,
/// The last character was a CR: an LF right after it is the same break.
after_cr: bool = false,
/// A character did not fit in the line; the rest of the paste is dropped.
full: bool = false,

/// Types the text in `bytes` into `line`, keeping it within `max` bytes.
/// Returns whether the line changed.
pub fn feed(
    self: *LinePaste,
    a: std.mem.Allocator,
    line: *std.ArrayList(u8),
    max: usize,
    bytes: []const u8,
) !bool {
    var changed = false;
    for (bytes) |b| {
        if (self.part_len > 0) {
            if (b & 0xc0 == 0x80) {
                self.part[self.part_len] = b;
                self.part_len += 1;
                if (self.part_len < self.part_want) continue;
                const seq = self.part[0..self.part_len];
                self.part_len = 0;
                // Overlong forms, surrogates and code points past U+10FFFF.
                self.after_cr = false;
                _ = std.unicode.utf8Decode(seq) catch continue;
                changed = try self.put(a, line, max, seq) or changed;
                continue;
            }
            // A sequence cut short is dropped; `b` starts afresh.
            self.part_len = 0;
            self.after_cr = false;
        }

        if (b >= 0x80) {
            const want = std.unicode.utf8ByteSequenceLength(b) catch {
                self.after_cr = false;
                continue;
            };
            self.part[0] = b;
            self.part_len = 1;
            self.part_want = want;
            continue;
        }

        const was_cr = self.after_cr;
        self.after_cr = b == '\r';
        switch (b) {
            '\n' => if (!was_cr) {
                changed = try self.put(a, line, max, " ") or changed;
            },
            '\r', '\t' => changed = try self.put(a, line, max, " ") or changed,
            0...0x08, 0x0b, 0x0c, 0x0e...0x1f, 0x7f => {},
            else => changed = try self.put(a, line, max, &.{b}) or changed,
        }
    }
    return changed;
}

/// One clean character, when the line still has room for it.
fn put(
    self: *LinePaste,
    a: std.mem.Allocator,
    line: *std.ArrayList(u8),
    max: usize,
    char: []const u8,
) !bool {
    if (self.full) return false;
    if (line.items.len + char.len > max) {
        self.full = true;
        return false;
    }
    try line.appendSlice(a, char);
    return true;
}

const testing = std.testing;

test "feed: text is cleaned as a paste into a one-line input, within the limit" {
    const Case = struct {
        start: []const u8 = "",
        max: usize = 16,
        reads: []const []const u8,
        want: []const u8,
    };
    const cases = [_]Case{
        .{ .reads = &.{"plain"}, .want = "plain" },
        .{ .start = "ab", .reads = &.{"cd"}, .want = "abcd" },
        // A paste never submits: line breaks and tabs are spaces, CRLF one.
        .{ .reads = &.{"a\nb\r\nc\rd\te"}, .want = "a b c d e" },
        .{ .reads = &.{ "a\r", "\nb" }, .want = "a b" },
        .{ .reads = &.{"a\n\nb"}, .want = "a  b" },
        // Control characters, DEL and ESC are dropped, the rest stays literal.
        .{ .reads = &.{"a\x00\x01\x1b[A\x7fb"}, .want = "a[Ab" },
        // UTF-8 survives a read boundary inside a character.
        .{ .reads = &.{ "caf\xc3", "\xa9 \xe2\x82", "\xac" }, .want = "café €" },
        .{ .reads = &.{ "\xf0\x9f", "\x99", "\x82!" }, .want = "🙂!" },
        // Invalid UTF-8 is dropped: stray continuation, bad lead, cut
        // sequence, overlong form, surrogate.
        .{ .reads = &.{"a\x80b\xffc"}, .want = "abc" },
        .{ .reads = &.{"a\xc3b"}, .want = "ab" },
        .{ .reads = &.{"a\xc0\xafb\xed\xa0\x80c"}, .want = "abc" },
        // The limit holds, and never splits a character.
        .{ .max = 4, .reads = &.{"abcdef"}, .want = "abcd" },
        .{ .start = "abc", .max = 4, .reads = &.{ "é", "d" }, .want = "abc" },
        .{ .start = "abcd", .max = 4, .reads = &.{"e"}, .want = "abcd" },
    };
    for (cases) |c| {
        var line: std.ArrayList(u8) = .empty;
        defer line.deinit(testing.allocator);
        try line.appendSlice(testing.allocator, c.start);
        var paste: LinePaste = .{};
        var changed = false;
        for (c.reads) |r| changed = try paste.feed(testing.allocator, &line, c.max, r) or changed;
        try testing.expectEqualStrings(c.want, line.items);
        try testing.expectEqual(!std.mem.eql(u8, c.start, c.want), changed);
    }
}
