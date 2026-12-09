//! How a pane is named: the screen's border title and the server's
//! notices read the same fields in the same order, so both name a pane
//! alike. Borrowed and untrusted.

const std = @import("std");

/// What a pane is named from.
pub const Parts = struct {
    /// The `title` tag.
    tag: ?[]const u8 = null,
    /// The OSC 2 title.
    title: []const u8 = "",
    /// Whether `title` was set after the last command or process change.
    title_current: bool = false,
    /// The active command's shell-reported command line.
    cmdline: ?[]const u8 = null,
    /// The sampled foreground process.
    process: ?[]const u8 = null,
    argv0: ?[]const u8 = null,
};

/// What runs in a pane: a current title, else the active command line,
/// else the foreground process, else `argv0`, else any title.
pub fn running(x: Parts) []const u8 {
    if (x.title_current and x.title.len > 0) return x.title;
    if (x.cmdline) |c| return c;
    if (x.process) |c| return c;
    if (x.argv0) |c| return c;
    return x.title;
}

/// A pane's name: its non-empty `title` tag, else what runs in it
/// (`running`) without a login shell's leading `-`.
pub fn name(x: Parts) []const u8 {
    if (x.tag) |t| if (t.len > 0) return t;
    const r = running(x);
    return if (r.len > 1 and r[0] == '-') r[1..] else r;
}

test name {
    const eq = std.testing.expectEqualStrings;
    try eq("a1  fix the parser", name(.{ .tag = "a1  fix the parser", .process = "-zsh" }));
    try eq("zsh", name(.{ .process = "-zsh" }));
    try eq("vim", name(.{ .tag = "", .process = "vim" }));
    try eq("-", name(.{ .process = "-" }));
    // A stale title loses to the command line and the process.
    try eq("make test", name(.{ .title = "old", .cmdline = "make test", .process = "make" }));
    try eq("zsh", name(.{ .title = "old", .process = "-zsh" }));
    try eq("~/src", name(.{ .title = "~/src", .title_current = true, .process = "zsh" }));
    try eq("old", name(.{ .title = "old" }));
}
