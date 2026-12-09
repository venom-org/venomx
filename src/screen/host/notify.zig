//! Forwarding a notification to the host terminal. The server decides
//! whether a post is forwarded and on which screen (`notify.forward`): it
//! names that screen in the `notify.posted` event, so a post is forwarded
//! once however many screens are attached. That screen
//! writes the sequence here to its host: OSC 9, OSC 777, OSC 99 or BEL. A
//! nested venomx reads OSC 9 and OSC 777 from its pane as notifications of
//! its own.

const std = @import("std");
const json = @import("proto").json;
const Value = std.json.Value;
const Via = @import("../../core/root.zig").notification.Via;

/// Bytes of the summary and of the body written to the host, at most.
pub const max_text = 256;

/// What `auto` means on a host whose `TERM` is `term`: kitty reads OSC 99,
/// foot and rxvt OSC 777, the Linux console only a bell, the rest OSC 9.
pub fn resolve(via: Via, term: []const u8) Via {
    if (via != .auto) return via;
    if (std.mem.indexOf(u8, term, "kitty") != null) return .osc99;
    if (std.mem.startsWith(u8, term, "foot") or std.mem.startsWith(u8, term, "rxvt"))
        return .osc777;
    if (std.mem.eql(u8, term, "linux")) return .bell;
    return .osc9;
}

/// `text` cut to `max_text` bytes with control characters (and, for OSC
/// 777, its `;` separator) replaced by a space.
fn clean(out: *std.ArrayList(u8), a: std.mem.Allocator, text: []const u8, semicolon: bool) !void {
    for (text[0..@min(text.len, max_text)]) |ch| {
        const bad = ch < 0x20 or ch == 0x7f or (semicolon and ch == ';');
        try out.append(a, if (bad) ' ' else ch);
    }
}

pub const Note = struct {
    id: []const u8,
    summary: []const u8,
    body: []const u8 = "",
    critical: bool = false,
};

/// Appends `n` as `via` (not `auto`) to `out`.
pub fn write(out: *std.ArrayList(u8), a: std.mem.Allocator, via: Via, n: Note) !void {
    switch (via) {
        .auto, .bell => try out.append(a, 0x07),
        .osc9 => {
            try out.appendSlice(a, "\x1b]9;");
            // Some terminals read `9;<digit>;` as a progress report.
            if (n.summary.len > 0 and std.ascii.isDigit(n.summary[0])) try out.append(a, ' ');
            try clean(out, a, n.summary, false);
            try out.append(a, 0x07);
        },
        .osc777 => {
            try out.appendSlice(a, "\x1b]777;notify;");
            try clean(out, a, n.summary, true);
            try out.append(a, ';');
            try clean(out, a, n.body, true);
            try out.append(a, 0x07);
        },
        .osc99 => {
            // The id is `n<digits>`, inside the protocol's id characters.
            const urgency: u8 = if (n.critical) '2' else '1';
            try out.print(a, "\x1b]99;i={s}:u={c}", .{ n.id, urgency });
            if (n.body.len > 0) try out.appendSlice(a, ":d=0");
            try out.append(a, ';');
            try clean(out, a, n.summary, false);
            try out.appendSlice(a, "\x1b\\");
            if (n.body.len > 0) {
                try out.print(a, "\x1b]99;i={s}:p=body;", .{n.id});
                try clean(out, a, n.body, false);
                try out.appendSlice(a, "\x1b\\");
            }
        },
    }
}

/// The screen's half: a `notify.posted` event `v` that names
/// `screen` as the one to forward on goes to the host, in `out`.
pub fn forward(out: *std.ArrayList(u8), a: std.mem.Allocator, v: Value, screen: ?[]const u8) !void {
    const mine = screen orelse return;
    const f = json.get(v, "forward") orelse return;
    if (!std.mem.eql(u8, json.str(f, "screen") orelse return, mine)) return;
    const via = std.meta.stringToEnum(Via, json.str(f, "via") orelse "auto") orelse .auto;
    const term = if (std.c.getenv("TERM")) |t| std.mem.span(t) else "";
    try write(out, a, resolve(via, term), .{
        .id = json.str(v, "id") orelse return,
        .summary = json.str(v, "summary") orelse return,
        .body = json.str(v, "body") orelse "",
        .critical = std.mem.eql(u8, json.str(v, "urgency") orelse "", "critical"),
    });
}

test "host notification sequences" {
    const t = std.testing;
    const a = t.allocator;
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    const n: Note = .{ .id = "n7", .summary = "build; done", .body = "exit\n0" };
    try write(&out, a, .osc9, n);
    try t.expectEqualStrings("\x1b]9;build; done\x07", out.items);
    out.clearRetainingCapacity();
    try write(&out, a, .osc777, n);
    try t.expectEqualStrings("\x1b]777;notify;build  done;exit 0\x07", out.items);
    out.clearRetainingCapacity();
    try write(&out, a, .osc99, n);
    try t.expectEqualStrings(
        "\x1b]99;i=n7:u=1:d=0;build; done\x1b\\\x1b]99;i=n7:p=body;exit 0\x1b\\",
        out.items,
    );
    out.clearRetainingCapacity();
    try write(&out, a, .osc9, .{ .id = "n1", .summary = "4;1" });
    try t.expectEqualStrings("\x1b]9; 4;1\x07", out.items);
    try t.expectEqual(Via.osc99, resolve(.auto, "xterm-kitty"));
    try t.expectEqual(Via.osc777, resolve(.auto, "foot"));
    try t.expectEqual(Via.osc9, resolve(.auto, "xterm-256color"));
    try t.expectEqual(Via.bell, resolve(.bell, "xterm-kitty"));
}

test "only the named screen forwards" {
    const t = std.testing;
    const a = t.allocator;
    const line =
        \\{"id":"n3","summary":"hi","urgency":"normal","forward":{"screen":"s2","via":"bell"}}
    ;
    const v = try std.json.parseFromSlice(Value, a, line, .{});
    defer v.deinit();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(a);
    try forward(&out, a, v.value, "s1");
    try forward(&out, a, v.value, null);
    try t.expectEqual(@as(usize, 0), out.items.len);
    try forward(&out, a, v.value, "s2");
    try t.expectEqualStrings("\x07", out.items);
}
