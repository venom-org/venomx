//! Notification rules (`notify.rules` in config): policy applied to each
//! post as it arrives. An ordered list; every rule that matches applies, in
//! order, so a later rule's effect wins over an earlier one's.
//!
//! A rule matches on the post as it arrived: its `app` (exact, or a prefix
//! with a trailing `*`), `origin`, `session` (the name or id of the session
//! of the pane it is about, else of its sender's pane), `urgency` and a
//! `summary_prefix`. Effects: `mute` (kept in the history but read by no one:
//! no toast, not counted, not forwarded), `urgency`, `ttl_ms`, `style`, and
//! `forward` (true forwards it whatever the urgency, mute or
//! do-not-disturb, false never).

const std = @import("std");
const notify = @import("notify.zig");
const Style = @import("../core/root.zig").notification.Style;
const validText = @import("../server/root.zig").tags.validText;
const eq = std.mem.eql;

pub const max_rules = 256;
pub const max_ttl_ms = 86_400_000;

pub const When = struct {
    /// The notification's app: exact, or a prefix when it ends in `*`.
    app: ?[]const u8 = null,
    origin: ?notify.Origin = null,
    /// The session's name or id.
    session: ?[]const u8 = null,
    urgency: ?notify.Urgency = null,
    /// The summary starts with this.
    summary_prefix: ?[]const u8 = null,
};

pub const Rule = struct {
    when: When = .{},
    mute: ?bool = null,
    urgency: ?notify.Urgency = null,
    ttl_ms: ?u32 = null,
    style: ?Style = null,
    forward: ?bool = null,
};

/// What a rule matches against: the post as it arrived.
pub const Subject = struct {
    app: []const u8,
    origin: notify.Origin,
    /// The session's id and name; empty when it is about no pane.
    session_id: []const u8 = "",
    session_name: []const u8 = "",
    urgency: notify.Urgency,
    summary: []const u8,
};

pub fn matches(r: Rule, s: Subject) bool {
    const w = r.when;
    if (w.app) |pattern| if (!@import(
        "../server/root.zig",
    ).rules.appMatches(pattern, s.app)) return false;
    if (w.origin) |o| if (o != s.origin) return false;
    if (w.session) |x| if (s.session_id.len == 0 or
        !(eq(u8, x, s.session_id) or eq(u8, x, s.session_name))) return false;
    if (w.urgency) |u| if (u != s.urgency) return false;
    if (w.summary_prefix) |x| if (!std.mem.startsWith(u8, s.summary, x)) return false;
    return true;
}

/// Each effect as the last matching rule that sets it says; null where none
/// does.
pub const Effects = struct {
    mute: ?bool = null,
    urgency: ?notify.Urgency = null,
    ttl_ms: ?u32 = null,
    style: ?Style = null,
    forward: ?bool = null,
};

pub fn effects(rules: []const Rule, s: Subject) Effects {
    var out: Effects = .{};
    for (rules) |r| if (matches(r, s)) {
        if (r.mute) |x| out.mute = x;
        if (r.urgency) |x| out.urgency = x;
        if (r.ttl_ms) |x| out.ttl_ms = x;
        if (r.style) |x| out.style = x;
        if (r.forward) |x| out.forward = x;
    };
    return out;
}

threadlocal var validation_key: [64]u8 = undefined;

/// The key of the first invalid rule field (`notify.rules.1.when.app`), or
/// null.
pub fn failure(rules: []const Rule) ?[]const u8 {
    if (rules.len > max_rules) return "notify.rules";
    for (rules, 0..) |r, i| if (fieldFailure(r)) |field|
        return std.fmt.bufPrint(
            &validation_key,
            "notify.rules.{d}.{s}",
            .{ i, field },
        ) catch "notify.rules";
    return null;
}

fn fieldFailure(r: Rule) ?[]const u8 {
    const w = r.when;
    if (w.app) |x| if (!validText(x, 1, 128)) return "when.app";
    if (w.session) |x| if (!validText(x, 1, 128)) return "when.session";
    if (w.summary_prefix) |x| if (!validText(
        x,
        1,
        notify.max_summary,
    )) return "when.summary_prefix";
    if (r.ttl_ms) |x| if (x > max_ttl_ms) return "ttl_ms";
    if (r.mute == null and
        r.urgency == null and
        r.ttl_ms == null and
        r.style == null and
        r.forward == null) return "mute";
    return null;
}

const testing = std.testing;

test "every matching rule applies in order; a later one wins" {
    const rules = [_]Rule{
        .{ .when = .{ .app = "cargo" }, .urgency = .low, .ttl_ms = 1000 },
        .{ .when = .{ .app = "claude*", .origin = .osc }, .urgency = .critical, .ttl_ms = 0 },
        .{ .when = .{ .session = "scratch" }, .mute = true },
        .{ .when = .{ .summary_prefix = "build" }, .ttl_ms = 5 },
    };

    const e = effects(
        &rules,
        .{ .app = "cargo", .origin = .verb, .urgency = .normal, .summary = "build ok" },
    );

    try testing.expectEqual(notify.Urgency.low, e.urgency.?);
    try testing.expectEqual(@as(u32, 5), e.ttl_ms.?);
    try testing.expect(e.mute == null);
    const c = effects(
        &rules,
        .{
            .app = "claude-code",
            .origin = .osc,
            .session_id = "s2",
            .session_name = "scratch",
            .urgency = .normal,
            .summary = "done",
        },
    );

    try testing.expectEqual(notify.Urgency.critical, c.urgency.?);
    try testing.expectEqual(@as(u32, 0), c.ttl_ms.?);
    try testing.expect(c.mute.?);
    // Origin and session must match too.
    const v = effects(
        &rules,
        .{ .app = "claude", .origin = .verb, .urgency = .normal, .summary = "x" },
    );

    try testing.expect(v.urgency == null and v.mute == null);
}

test "a rule with a bad field or no effect is named by its key" {
    try testing.expect(failure(&.{.{ .mute = true }}) == null);
    try testing.expectEqualStrings(
        "notify.rules.1.when.app",
        failure(&.{ .{ .mute = true }, .{ .when = .{ .app = "" }, .mute = true } }).?,
    );
    try testing.expectEqualStrings(
        "notify.rules.0.ttl_ms",
        failure(&.{.{ .ttl_ms = max_ttl_ms + 1 }}).?,
    );
    try testing.expectEqualStrings(
        "notify.rules.0.mute",
        failure(&.{.{ .when = .{ .app = "x" } }}).?,
    );
}
