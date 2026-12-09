//! What a notification carries that both the server and the screens read:
//! its style, the theme role a style is drawn in, its declared actions, and
//! the sequence a forwarded one is written to the host terminal as.
//! The object, its lifecycle and its verbs are the server's (`notify/notify.zig`).

const Role = @import("term_chrome").status.Style;

/// Colour only; defaults from the urgency.
pub const Style = enum { accent, ok, warn, @"error" };

/// Actions a notification declares, besides `open`.
pub const max_actions = 4;

/// The theme role a screen draws a style in: `accent` is the `info`
/// role, `error` the `danger` one.
pub fn role(s: Style) Role {
    return switch (s) {
        .accent => "info",
        .ok => "ok",
        .warn => "warn",
        .@"error" => "danger",
    };
}

/// A declared action: what `notify.invoke` names (`id`) and what a toast
/// shows (`label`).
pub const Action = struct { id: []const u8, label: []const u8 };

/// The sequence a screen writes to its host for a forwarded notification
/// (`notify.forward.via`); `auto` picks one from the host's `TERM`.
pub const Via = enum { auto, osc9, osc777, osc99, bell };
