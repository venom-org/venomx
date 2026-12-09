//! Placement rules (`rules` in config): which apps float, start stashed or
//! go to a workspace, and which tags and `on_exit` they get. An ordered
//! list; for each effect the first matching rule that sets it wins.
//! Rules a desktop sets with `rule.set` (named `<namespace>.<name>`) come
//! after the config's, so the user's rules win; they last as long as the
//! server and are written to checkpoints.
//!
//! A rule matches on the pane's `app` tag (exact, or a prefix with a
//! trailing `*`) and on the tags given at spawn. Placement effects (`layer`,
//! `float`, `workspace`, `screen`, `stashed`) apply only to `pane.open`, and an
//! explicit param beats them; `tags` (each key unless already set) and
//! `on_exit` (when the caller gave none) apply to every spawn, popups too.
//! With `rules_first`, a `pane.open` caller's `pane` and `on_exit` are
//! defaults that a rule's workspace, screen and on_exit beat.

const std = @import("std");
const cfg = @import("cfg");
const namespaces = @import("namespaces.zig");
const namespaced_id = @import("../core/root.zig").namespaced_id;
const Tag = @import("tags.zig").Tag;
const Tags = @import("tags.zig").Tags;
const max_tags = @import("tags.zig").max_tags;
const validKey = @import("tags.zig").validKey;
const validValue = @import("tags.zig").validValue;
const OnExit = @import("../core/root.zig").pane_policy.OnExit;
const eq = std.mem.eql;

pub const max_rules = 256;
pub const Layer = enum { tile, float };

pub const When = struct {
    /// The pane's `app` tag: exact, or a prefix when it ends in `*`.
    app: ?[]const u8 = null,
    /// Tags the pane has at spawn, each with this value.
    tags: cfg.StringMap = .{},
};

pub const Rule = struct {
    when: When = .{},
    layer: ?Layer = null,
    /// Float preset `<namespace>.<name>`; implies layer float.
    float: ?[]const u8 = null,
    /// Workspace number or name in the target session, created when missing.
    workspace: ?[]const u8 = null,
    /// A screen's name: the workspace it shows, while it is attached to
    /// the target session (else `workspace` applies).
    screen: ?[]const u8 = null,
    stashed: ?bool = null,
    tags: cfg.StringMap = .{},
    on_exit: ?OnExit = null,
};

/// What a rule matches against.
pub const Subject = struct {
    app: ?[]const u8 = null,
    tags: []const Tag = &.{},

    fn tag(self: Subject, key: []const u8) ?[]const u8 {
        for (self.tags) |t| if (eq(u8, t.key, key)) return t.value;
        return null;
    }
};

pub fn appMatches(pattern: []const u8, app: []const u8) bool {
    if (pattern.len > 0 and pattern[pattern.len - 1] == '*')
        return std.mem.startsWith(u8, app, pattern[0 .. pattern.len - 1]);
    return eq(u8, pattern, app);
}

pub fn matches(r: Rule, s: Subject) bool {
    if (r.when.app) |pattern| if (!appMatches(pattern, s.app orelse return false)) return false;
    for (r.when.tags.entries) |e| {
        const have = s.tag(e.name) orelse return false;
        if (!eq(u8, have, e.value)) return false;
    }
    return true;
}

/// The placement effects of the first matching rule that sets each one.
pub const Effects = struct {
    layer: ?Layer = null,
    float: ?[]const u8 = null,
    workspace: ?[]const u8 = null,
    screen: ?[]const u8 = null,
    stashed: ?bool = null,
    on_exit: ?OnExit = null,
};

/// A named rule from `rule.set`, owning its strings.
pub const Named = struct {
    arena: std.heap.ArenaAllocator,
    id: []const u8,
    rule: Rule,
    revision: u64,

    pub fn create(gpa: std.mem.Allocator, id: []const u8, r: Rule, revision: u64) !*Named {
        const n = try gpa.create(Named);
        errdefer gpa.destroy(n);
        n.* = .{ .arena = .init(gpa), .id = undefined, .rule = undefined, .revision = revision };
        errdefer n.arena.deinit();
        const a = n.arena.allocator();
        n.id = try a.dupe(u8, id);
        n.rule = try dupe(a, r);
        return n;
    }

    pub fn destroy(self: *Named, gpa: std.mem.Allocator) void {
        self.arena.deinit();
        gpa.destroy(self);
    }
};

/// A deep copy of `r` in `a`.
pub fn dupe(a: std.mem.Allocator, r: Rule) !Rule {
    return .{
        .when = .{
            .app = if (r.when.app) |x| try a.dupe(u8, x) else null,
            .tags = try dupeMap(a, r.when.tags),
        },
        .layer = r.layer,
        .float = if (r.float) |x| try a.dupe(u8, x) else null,
        .workspace = if (r.workspace) |x| try a.dupe(u8, x) else null,
        .screen = if (r.screen) |x| try a.dupe(u8, x) else null,
        .stashed = r.stashed,
        .tags = try dupeMap(a, r.tags),
        .on_exit = r.on_exit,
    };
}

fn dupeMap(a: std.mem.Allocator, m: cfg.StringMap) !cfg.StringMap {
    const out = try a.alloc(cfg.StringMap.Entry, m.entries.len);
    for (m.entries, out) |e, *o| o.* = .{
        .name = try a.dupe(u8, e.name),
        .value = try a.dupe(u8, e.value),
    };
    return .{ .entries = out };
}

/// The rules `rule.set` added, in the order they were first set.
pub const Runtime = struct {
    items: std.ArrayList(*Named) = .empty,
    revision: u64 = 0,
    pub const max = 128;

    pub fn deinit(self: *Runtime, gpa: std.mem.Allocator) void {
        for (self.items.items) |n| n.destroy(gpa);
        self.items.deinit(gpa);
    }

    pub fn get(self: *const Runtime, id: []const u8) ?*Named {
        for (self.items.items) |n| if (eq(u8, n.id, id)) return n;
        return null;
    }

    /// Takes `n`: replaces the rule of the same id in place, else appends.
    /// The caller checked `max`.
    pub fn put(self: *Runtime, gpa: std.mem.Allocator, n: *Named) !void {
        for (self.items.items) |*slot| if (eq(u8, slot.*.id, n.id)) {
            slot.*.destroy(gpa);
            slot.* = n;
            return;
        };
        try self.items.append(gpa, n);
    }

    pub fn remove(self: *Runtime, gpa: std.mem.Allocator, id: []const u8) bool {
        for (self.items.items, 0..) |n, i| if (eq(u8, n.id, id)) {
            _ = self.items.orderedRemove(i);
            n.destroy(gpa);
            return true;
        };
        return false;
    }
};

/// A rule on the wire and in checkpoints: the config's fields, with tag
/// maps as `[{key,value}]`.
pub const Json = struct {
    id: ?[]const u8 = null,
    origin: ?[]const u8 = null,
    revision: ?u64 = null,
    when: struct { app: ?[]const u8 = null, tags: ?[]const Tag = null } = .{},
    layer: ?[]const u8 = null,
    float: ?[]const u8 = null,
    workspace: ?[]const u8 = null,
    screen: ?[]const u8 = null,
    stashed: ?bool = null,
    tags: ?[]const Tag = null,
    on_exit: ?[]const u8 = null,
};

pub fn json(a: std.mem.Allocator, r: Rule) !Json {
    return .{
        .when = .{ .app = r.when.app, .tags = try pairs(a, r.when.tags) },
        .layer = if (r.layer) |x| @tagName(x) else null,
        .float = r.float,
        .workspace = r.workspace,
        .screen = r.screen,
        .stashed = r.stashed,
        .tags = try pairs(a, r.tags),
        .on_exit = if (r.on_exit) |x| @tagName(x) else null,
    };
}

fn pairs(a: std.mem.Allocator, m: cfg.StringMap) !?[]const Tag {
    if (m.entries.len == 0) return null;
    const out = try a.alloc(Tag, m.entries.len);
    for (m.entries, out) |e, *o| o.* = .{ .key = e.name, .value = e.value };
    return out;
}

/// A map from `[{key,value}]` items (each an object with string `key` and
/// `value`), borrowing the strings; null when an item is malformed.
pub fn mapOf(a: std.mem.Allocator, items: []const std.json.Value) !?cfg.StringMap {
    const out = try a.alloc(cfg.StringMap.Entry, items.len);
    for (items, out) |item, *o| {
        if (item != .object) return null;
        const k = item.object.get("key") orelse return null;
        const v = item.object.get("value") orelse return null;
        if (k != .string or v != .string or item.object.count() != 2) return null;
        o.* = .{ .name = k.string, .value = v.string };
    }
    return .{ .entries = out };
}

/// Every rule in match order: the config's, then the runtime ones.
pub const View = struct {
    config: []const Rule = &.{},
    runtime: []const *Named = &.{},

    pub fn len(self: View) usize {
        return self.config.len + self.runtime.len;
    }

    pub fn at(self: View, i: usize) *const Rule {
        return if (i < self.config.len)
            &self.config[i]
        else
            &self.runtime[i - self.config.len].rule;
    }
};

pub fn effects(view: View, s: Subject) Effects {
    var out: Effects = .{};
    for (0..view.len()) |i| {
        const r = view.at(i).*;
        if (!matches(r, s)) continue;
        if (out.layer == null) out.layer = r.layer;
        if (out.float == null) out.float = r.float;
        if (out.workspace == null) out.workspace = r.workspace;
        if (out.screen == null) out.screen = r.screen;
        if (out.stashed == null) out.stashed = r.stashed;
        if (out.on_exit == null) out.on_exit = r.on_exit;
    }
    return out;
}

/// The placement params a `pane.open` caller gave.
pub const Given = struct {
    layer: ?Layer = null,
    float: ?[]const u8 = null,
    stashed: ?bool = null,
    /// A workspace, screen or near param: the rule's workspace and
    /// screen do not apply.
    workspace: bool = false,
};

pub const Placement = struct {
    layer: Layer = .tile,
    float: ?[]const u8 = null,
    stashed: bool = false,
    /// The rule's workspace; null keeps the caller's or the default.
    workspace: ?[]const u8 = null,
    /// The rule's screen, whose workspace beats the rule's workspace.
    screen: ?[]const u8 = null,
};

/// Field by field, the caller's param, else the rule's, else the default.
/// A float preset implies layer float unless a layer is given.
pub fn place(e: Effects, given: Given) Placement {
    const layer: Layer = given.layer orelse if (given.float != null)
        .float
    else
        e.layer orelse if (e.float != null)
            .float
        else
            .tile;
    return .{
        .layer = layer,
        .float = given.float orelse e.float,
        .stashed = given.stashed orelse e.stashed orelse false,
        .workspace = if (given.workspace) null else e.workspace,
        .screen = if (given.workspace) null else e.screen,
    };
}

/// Adds each matching rule's tags the pane lacks, first match first, while
/// room is left. `s` is what matched: the tags before any were added.
pub fn addTags(a: std.mem.Allocator, view: View, s: Subject, tags: *Tags) !void {
    for (0..view.len()) |i| {
        const r = view.at(i).*;
        if (r.tags.entries.len == 0 or !matches(r, s)) continue;
        for (r.tags.entries) |e| {
            if (tags.get(e.name) != null or tags.len() >= max_tags) continue;
            try tags.put(a, e.name, e.value);
        }
    }
}

threadlocal var validation_key: [64]u8 = undefined;

/// The key of the first invalid rule field (`rules.1.float`), or null.
pub fn failure(rules: []const Rule) ?[]const u8 {
    if (rules.len > max_rules) return "rules";
    for (rules, 0..) |r, i| if (fieldFailure(r)) |field|
        return std.fmt.bufPrint(&validation_key, "rules.{d}.{s}", .{ i, field }) catch "rules";
    return null;
}

/// The first invalid field of one rule (`when.app`), or null.
pub fn fieldFailure(r: Rule) ?[]const u8 {
    if (r.when.app) |app| if (app.len == 0 or
        app.len > 64 or
        !validValue(app)) return "when.app";
    if (!tagsValid(r.when.tags, true)) return "when.tags";
    if (r.float) |f| {
        if (!namespaced_id.valid(f)) return "float";
        if (r.layer == .tile) return "float";
    }
    if (r.workspace) |w| if (!workspaceValid(w)) return "workspace";
    if (r.screen) |x| if (!workspaceValid(x)) return "screen";
    if (!tagsValid(r.tags, false)) return "tags";
    return null;
}

fn tagsValid(m: cfg.StringMap, allow_owner: bool) bool {
    if (m.entries.len > max_tags) return false;
    for (m.entries, 0..) |e, i| {
        if (!validKey(e.name) or !validValue(e.value)) return false;
        if (!allow_owner and eq(u8, e.name, "owner")) return false;
        for (m.entries[0..i]) |x| if (eq(u8, x.name, e.name)) return false;
    }
    return true;
}

/// A number or a display name (also a screen name): printable UTF-8 of 1
/// to 128 bytes.
fn workspaceValid(w: []const u8) bool {
    if (w.len == 0 or w.len > 128 or !std.unicode.utf8ValidateSlice(w)) return false;
    for (w) |ch| if (ch < 32 or ch == 127) return false;
    return true;
}

const testing = std.testing;

fn entries(comptime list: []const cfg.StringMap.Entry) cfg.StringMap {
    return .{ .entries = list };
}

test "a rule matches on app (exact or prefix) and on tags" {
    try testing.expect(appMatches("lazygit", "lazygit"));
    try testing.expect(!appMatches("lazygit", "lazygit2"));
    try testing.expect(appMatches("lazy*", "lazygit"));
    try testing.expect(appMatches("*", "htop"));
    const r: Rule = .{
        .when = .{ .app = "htop", .tags = entries(&.{.{ .name = "kind", .value = "mon" }}) },
    };
    const tag = [_]Tag{.{ .key = "kind", .value = "mon" }};
    try testing.expect(matches(r, .{ .app = "htop", .tags = &tag }));
    try testing.expect(!matches(r, .{ .app = "htop" }));
    try testing.expect(!matches(r, .{ .tags = &tag }));
    try testing.expect(matches(.{}, .{}));
}

test "the first matching rule wins per field, and explicit params beat rules" {
    const rules = [_]Rule{
        .{ .when = .{ .app = "vim" }, .layer = .tile },
        .{ .when = .{ .app = "lazy*" }, .float = "user.big" },
        .{ .when = .{ .app = "lazygit" }, .layer = .tile, .workspace = "git", .stashed = true },
    };

    const e = effects(.{ .config = &rules }, .{ .app = "lazygit" });
    try testing.expectEqualStrings("user.big", e.float.?);
    try testing.expectEqual(Layer.tile, e.layer.?);
    // A rule's layer tile with another's preset: the layer is set, tile wins.
    try testing.expectEqual(Layer.tile, place(e, .{}).layer);
    const only_float = effects(.{ .config = rules[1..2] }, .{ .app = "lazygit" });
    var p = place(only_float, .{});
    try testing.expectEqual(Layer.float, p.layer);
    try testing.expectEqualStrings("user.big", p.float.?);
    try testing.expect(!p.stashed);
    // The caller's layer beats the rule's preset; its workspace drops the rule's.
    p = place(e, .{ .layer = .float, .stashed = false, .workspace = true });
    try testing.expectEqual(Layer.float, p.layer);
    try testing.expect(!p.stashed);
    try testing.expectEqual(@as(?[]const u8, null), p.workspace);
    p = place(e, .{});
    try testing.expectEqualStrings("git", p.workspace.?);
    try testing.expect(p.stashed);
    // A screen comes with the workspace, from its own first rule; a
    // workspace param drops both.
    const on_screen = [_]Rule{
        .{ .when = .{ .app = "htop" }, .screen = "right" },
        .{ .screen = "left", .workspace = "mon" },
    };

    p = place(effects(.{ .config = &on_screen }, .{ .app = "htop" }), .{});
    try testing.expectEqualStrings("right", p.screen.?);
    try testing.expectEqualStrings("mon", p.workspace.?);
    p = place(effects(.{ .config = &on_screen }, .{ .app = "htop" }), .{ .workspace = true });
    try testing.expectEqual(@as(?[]const u8, null), p.screen);
    // No match: the defaults.
    p = place(effects(.{ .config = &rules }, .{ .app = "htop" }), .{});
    try testing.expectEqual(Layer.tile, p.layer);
    try testing.expectEqual(@as(?[]const u8, null), p.workspace);
}

test "rule tags fill only keys the pane lacks; config check names the bad field" {
    const a = testing.allocator;
    const rules = [_]Rule{
        .{
            .when = .{ .app = "htop" },
            .tags = entries(
                &.{ .{ .name = "kind", .value = "monitor" }, .{ .name = "role", .value = "rule" } },
            ),
        },
        .{ .tags = entries(&.{.{ .name = "kind", .value = "other" }}) },
    };
    var tags: Tags = .{};
    defer tags.deinit(a);
    try tags.put(a, "role", "mine");
    try tags.put(a, "app", "htop");
    try addTags(a, .{ .config = &rules }, .{ .app = "htop", .tags = tags.slice() }, &tags);
    try testing.expectEqualStrings("monitor", tags.get("kind").?);
    try testing.expectEqualStrings("mine", tags.get("role").?);

    try testing.expectEqual(@as(?[]const u8, null), failure(&rules));
    try testing.expectEqualStrings("rules.1.float", failure(&.{ .{}, .{ .float = "big" } }).?);
    try testing.expectEqualStrings(
        "rules.0.float",
        failure(&.{.{ .layer = .tile, .float = "user.big" }}).?,
    );
    try testing.expectEqualStrings(
        "rules.0.tags",
        failure(&.{.{ .tags = entries(&.{.{ .name = "owner", .value = "x" }}) }}).?,
    );
    try testing.expectEqualStrings("rules.0.when.app", failure(&.{.{ .when = .{ .app = "" } }}).?);
    try testing.expectEqualStrings("rules.0.workspace", failure(&.{.{ .workspace = "" }}).?);
    try testing.expectEqualStrings("rules.0.screen", failure(&.{.{ .screen = "" }}).?);
}

test "runtime rules come after config rules; set replaces in place, clear removes" {
    const a = testing.allocator;
    var rt: Runtime = .{};
    defer rt.deinit(a);
    try rt.put(
        a,
        try Named.create(
            a,
            "desk.git",
            .{
                .when = .{ .app = "lazygit" },
                .float = "desk.big",
                .tags = entries(&.{.{ .name = "kind", .value = "desk" }}),
            },
            1,
        ),
    );

    try rt.put(
        a,
        try Named.create(a, "desk.top", .{ .when = .{ .app = "htop" }, .stashed = true }, 2),
    );

    const config = [_]Rule{
        .{
            .when = .{ .app = "lazygit" },
            .layer = .tile,
            .tags = entries(&.{.{ .name = "kind", .value = "user" }}),
        },
    };

    var view: View = .{ .config = &config, .runtime = rt.items.items };
    try testing.expectEqual(@as(usize, 3), view.len());
    // The user's layer wins; the desktop's preset still fills its own field.
    const e = effects(view, .{ .app = "lazygit" });
    try testing.expectEqual(Layer.tile, e.layer.?);
    try testing.expectEqualStrings("desk.big", e.float.?);
    var tags: Tags = .{};
    defer tags.deinit(a);
    try addTags(a, view, .{ .app = "lazygit" }, &tags);
    try testing.expectEqualStrings("user", tags.get("kind").?);
    // Replacing keeps the rule's place; clearing removes only that one.
    try rt.put(
        a,
        try Named.create(a, "desk.git", .{ .when = .{ .app = "lazygit" }, .workspace = "git" }, 3),
    );

    try testing.expectEqualStrings("desk.git", rt.items.items[0].id);
    try testing.expectEqualStrings("git", rt.get("desk.git").?.rule.workspace.?);
    try testing.expect(rt.remove(a, "desk.git"));
    try testing.expect(!rt.remove(a, "desk.git"));
    view.runtime = rt.items.items;
    try testing.expect(effects(view, .{ .app = "htop" }).stashed.?);
    try testing.expectEqualStrings(
        "when.tags",
        fieldFailure(
            .{
                .when = .{
                    .tags = entries(
                        &.{ .{ .name = "k", .value = "a" }, .{ .name = "k", .value = "b" } },
                    ),
                },
            },
        ).?,
    );
}
