//! The glyph a pane block shows for the app in it: freedesktop category
//! names (`TextEditor`, `Monitor`, ...) mapped to one glyph, in a plain
//! Unicode set that draws without a patched font, or in a Nerd Font set.

const std = @import("std");

/// `off` draws no glyph; `unicode` plain symbols from ordinary fonts;
/// `nerd` private-use glyphs, which need a Nerd Font in the terminal.
pub const Mode = enum { off, unicode, nerd };

/// What kind of app a glyph stands for.
pub const Kind = enum { editor, files, monitor, game, media, terminal, develop, network, other };

/// Categories of each kind, kinds in the order they win: an app with
/// `TextEditor` and `Development` is an editor.
const kinds = [_]struct { Kind, []const []const u8 }{
    .{ .editor, &.{"TextEditor"} },
    .{ .files, &.{ "FileManager", "FileTools", "Filesystem" } },
    .{ .monitor, &.{"Monitor"} },
    .{ .game, &.{"Game"} },
    .{ .media, &.{ "AudioVideo", "Audio", "Video", "Player", "Music" } },
    .{ .terminal, &.{"TerminalEmulator"} },
    .{ .develop, &.{ "Development", "IDE", "Debugger", "RevisionControl", "Building" } },
    .{ .network, &.{
        "Network",
        "WebBrowser",
        "Email",
        "Chat",
        "InstantMessaging",
        "FileTransfer",
        "RemoteAccess",
    } },
};

/// The kind of an app with these categories; `other` for none known.
pub fn kindOf(categories: []const []const u8) Kind {
    for (kinds) |k| for (categories) |c| for (k[1]) |name| {
        if (std.mem.eql(u8, c, name)) return k[0];
    };
    return .other;
}

/// The glyph for `kind`, null when `mode` is `off`. One cell wide.
pub fn glyph(mode: Mode, kind: Kind) ?[]const u8 {
    return switch (mode) {
        .off => null,
        // Built-in glyphs avoid the status marks ◆ ▲ ● ✕ ○.
        .unicode => switch (kind) {
            .editor => "✎",
            .files => "▤",
            .monitor => "◔",
            .game => "♟",
            .media => "♪",
            .terminal => "❯",
            .develop => "λ",
            .network => "⇄",
            .other => "▪",
        },
        .nerd => switch (kind) {
            .editor => "\u{f040}",
            .files => "\u{f07b}",
            .monitor => "\u{f080}",
            .game => "\u{f11b}",
            .media => "\u{f001}",
            .terminal => "\u{f120}",
            .develop => "\u{f121}",
            .network => "\u{f0ac}",
            .other => "\u{f013}",
        },
    };
}

test "the first matching kind wins and unknown categories are other" {
    const t = std.testing;
    try t.expectEqual(Kind.editor, kindOf(&.{ "Utility", "Development", "TextEditor" }));
    try t.expectEqual(Kind.develop, kindOf(&.{ "System", "Development" }));
    try t.expectEqual(Kind.monitor, kindOf(&.{ "System", "Monitor" }));
    try t.expectEqual(Kind.other, kindOf(&.{ "X-Custom", "textEditor" }));
    try t.expectEqual(Kind.other, kindOf(&.{}));
}

test "every kind has a one-cell glyph in each mode, and off has none" {
    const t = std.testing;
    const status_marks = [_][]const u8{ "◆", "▲", "●", "✕", "○" };
    for (std.enums.values(Kind)) |kind| {
        try t.expect(glyph(.off, kind) == null);
        for ([_]Mode{ .unicode, .nerd }) |mode| {
            const g = glyph(mode, kind).?;
            try t.expectEqual(@as(usize, 1), try std.unicode.utf8CountCodepoints(g));

            if (mode == .unicode) {
                for (status_marks) |mark| try t.expect(!std.mem.eql(u8, g, mark));
            }
        }
    }
}
