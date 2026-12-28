//! The settings popup's model (`venomx settings`): every key of
//! `config schema` as one row, grouped in the rail's sections, with its
//! effective value and source from `config get`, and under the `keys`
//! maps the built-in and registered binds `keys list` reports. Pure: the program
//! (`tui.zig`) loads, draws and writes through `config set`.

const std = @import("std");
const json = @import("proto").json;
const keys = @import("../../core/root.zig").keys;
const Value = std.json.Value;

/// How a row is changed, from its schema type.
pub const Kind = enum {
    /// `● on` / `○ off`; space toggles.
    toggle,
    /// `‹ swap ›`; h and l step through the choices.
    choice,
    /// Typed in place.
    integer,
    number,
    text,
    /// enter, then the next key pressed.
    key,
    /// `3 rules ›`: enter opens the entries.
    list,
    map,
    /// Any other shape: typed in place as JSON.
    json,
};

pub const Field = struct {
    key: []const u8,
    section: usize,
    kind: Kind,
    /// The key may be null (shown `none`).
    nullable: bool = false,
    choices: []const []const u8 = &.{},
    restart: bool = false,
    description: []const u8 = "",
    value: Value = .null,
    /// `user`, `default` (built in or a defaults file) or an overlay's name.
    source: []const u8 = "default",
    /// A `keys` map's built-in and registered entries (`keys.root`'s
    /// binds, `keys.maps`' `resize` and `lock`): listed after the config's,
    /// dimmed.
    builtin: Value = .null,
    /// Of `builtin`'s entries, the registered ones: name to who registered it.
    owners: Value = .null,
    /// The key text's variables (`mod`, `leader`), to tell which built-in
    /// binds a config bind of the same keys replaces.
    vars: @import("term_chrome").keys.Vars = .{},
    /// A theme slot (`theme.dark`, `theme.light`) the active theme comes
    /// from: the other one changes nothing on the screen.
    in_use: bool = false,

    /// The row's name: the key without its section's first prefix.
    pub fn name(self: *const Field) []const u8 {
        const head = sections[self.section].prefixes[0];
        if (self.key.len > head.len + 1 and
            std.mem.startsWith(u8, self.key, head) and
            self.key[head.len] == '.') return self.key[head.len + 1 ..];
        return self.key;
    }

    pub fn fromUser(self: *const Field) bool {
        return !std.mem.eql(u8, self.source, "default");
    }
};

/// One section of the rail: the top-level keys it holds.
pub const Section = struct { name: []const u8, prefixes: []const []const u8 };

/// Grouped by what people change. A top-level key no section names goes to
/// `advanced`, the last, so every key has a row.
pub const sections = [_]Section{
    .{ .name = "appearance", .prefixes = &.{ "theme", "layout" } },
    .{ .name = "keys", .prefixes = &.{"keys"} },
    .{ .name = "status line", .prefixes = &.{ "status", "attention" } },
    .{ .name = "notifications", .prefixes = &.{"notify"} },
    .{ .name = "screens and attach", .prefixes = &.{ "screens", "attach" } },
    .{ .name = "floats and apps", .prefixes = &.{ "floats", "launchpad", "rules" } },
    .{ .name = "recovery", .prefixes = &.{"recovery"} },
    .{
        .name = "advanced",
        .prefixes = &.{
            "daemon",
            "grants",
            "log",
            "pane_stream",
            "run",
            "clipboard",
            "images",
            "autostart",
        },
    },
};

pub fn sectionOf(key: []const u8) usize {
    const head = key[0 .. std.mem.indexOfScalar(u8, key, '.') orelse key.len];
    for (sections, 0..) |s, i| for (s.prefixes) |p| if (std.mem.eql(u8, p, head)) return i;
    return sections.len - 1;
}

/// Keys whose value is one key, typed by pressing it.
const key_fields = [_][]const u8{"keys.leader"};

/// Where `config get` says a key's value came from.
pub const Source = struct { key: []const u8, source: []const u8 };

/// The binds the config does not hold, shaped as the `keys` config
/// (`root`, `main`, `maps`, `labels`): built in, or registered at run time.
pub const Builtin = struct {
    binds: Value = .null,
    /// The registered entries, the same shape: keys to who registered them.
    owners: Value = .null,
};

/// `binds` and `owners` from a `keys list` result: every bind but the
/// config's, by map (`root`, `main`, else under `maps`); a bind another
/// built-in or registered bind overrides is left out, as it never runs.
/// The labels are `fallback`'s (`keys.builtin_json`), as `keys list` does
/// not say where a level comes from. Null when `list` has no binds.
pub fn builtinFromList(a: std.mem.Allocator, list: Value, fallback: Value) !?Builtin {
    const xs = json.get(list, "binds") orelse return null;
    if (xs != .array) return null;
    var out: std.json.ObjectMap = .empty;
    var owners: std.json.ObjectMap = .empty;
    if (json.get(fallback, "labels")) |l| try out.put(a, "labels", l);
    for (xs.array.items) |b| {
        const source = json.str(b, "source") orelse continue;
        if (std.mem.eql(u8, source, "config")) continue;
        if (json.get(b, "by")) |by| if (!std.mem.eql(
            u8,
            json.str(by, "source") orelse "",
            "config",
        )) continue;
        const map = json.str(b, "map") orelse continue;
        const name = json.str(b, "keys") orelse continue;
        const entry = try entryOf(a, b) orelse continue;
        const into = try mapIn(a, &out, map);
        const slot = try into.getOrPut(a, name);
        if (slot.found_existing) continue;
        slot.value_ptr.* = entry;
        if (std.mem.eql(u8, source, "registered")) {
            const by = try mapIn(a, &owners, map);
            try by.put(a, name, .{ .string = json.str(b, "owner") orelse "" });
        }
    }
    return .{ .binds = .{ .object = out }, .owners = .{ .object = owners } };
}

/// The entries of `map` in a `keys`-shaped object, made on first use.
fn mapIn(a: std.mem.Allocator, top: *std.json.ObjectMap, map: []const u8) !*std.json.ObjectMap {
    const own = std.mem.eql(u8, map, "root") or std.mem.eql(u8, map, "main");
    var at = top;
    if (!own) {
        const maps = try at.getOrPut(a, "maps");
        if (!maps.found_existing) maps.value_ptr.* = .{ .object = .empty };
        at = &maps.value_ptr.object;
    }
    const slot = try at.getOrPut(a, map);
    if (!slot.found_existing) slot.value_ptr.* = .{ .object = .empty };
    return &slot.value_ptr.object;
}

/// One bind of `keys list` as a config entry: `false` for an unbind, else
/// `{do, args, exec, label, short, section, when}` (`args` parsed back from
/// its JSON text). Null when its args are not JSON.
fn entryOf(a: std.mem.Allocator, b: Value) !?Value {
    if (json.get(b, "unbind")) |u| if (u == .bool and u.bool) return .{ .bool = false };
    var o: std.json.ObjectMap = .empty;
    for ([_][]const u8{ "do", "args", "exec", "label", "short", "section", "when" }) |k| {
        var v = json.get(b, k) orelse continue;
        if (std.mem.eql(u8, k, "args") and v == .string)
            v = std.json.parseFromSliceLeaky(Value, a, v.string, .{}) catch return null;
        try o.put(a, k, v);
    }
    return .{ .object = o };
}

/// The rows from `config schema`'s JSON Schema and `config get`'s
/// effective config and sources, in section order, then schema order.
/// `builtin`'s maps each go with the row of the same key. Everything is
/// allocated in `a`.
pub fn parse(
    a: std.mem.Allocator,
    schema: Value,
    content: Value,
    sources: []const Source,
    builtin: Builtin,
) ![]Field {
    var out: std.ArrayList(Field) = .empty;
    try walk(a, &out, schema, "", content, sources);
    const kc = json.get(content, "keys") orelse .null;
    const config: keys.Config = .{
        .mod = json.str(kc, "mod") orelse "alt",
        .leader = json.str(kc, "leader"),
    };
    for (out.items) |*f| if (f.kind == .map and std.mem.startsWith(u8, f.key, "keys.")) {
        f.builtin = json.get(builtin.binds, f.key["keys.".len..]) orelse .null;
        f.owners = json.get(builtin.owners, f.key["keys.".len..]) orelse .null;
        f.vars = config.settings().vars();
    };
    const Order = struct {
        fn less(_: void, x: Field, y: Field) bool {
            return x.section < y.section;
        }
    };
    std.mem.sort(Field, out.items, {}, Order.less);
    return out.items;
}

fn walk(
    a: std.mem.Allocator,
    out: *std.ArrayList(Field),
    node: Value,
    prefix: []const u8,
    content: Value,
    sources: []const Source,
) !void {
    const props = (json.get(node, "properties") orelse return);
    if (props != .object) return;
    var it = props.object.iterator();
    while (it.next()) |e| {
        const key = if (prefix.len == 0)
            e.key_ptr.*
        else
            try std.fmt.allocPrint(a, "{s}.{s}", .{ prefix, e.key_ptr.* });
        const p = e.value_ptr.*;
        const value = json.get(content, e.key_ptr.*) orelse .null;
        if (json.get(p, "properties") != null) {
            try walk(a, out, p, key, value, sources);
            continue;
        }
        var f: Field = .{
            .key = key,
            .section = sectionOf(key),
            .kind = .json,
            .value = value,
            .source = sourceOf(sources, key),
        };
        if (json.get(p, "description")) |d| if (d == .string) {
            f.description = d.string;
        };
        if (json.get(p, "x-venom-restart-required")) |r| if (r == .bool) {
            f.restart = r.bool;
        };
        // An optional value: `anyOf` the type and null.
        var t = p;
        if (json.get(p, "anyOf")) |any| if (any == .array) {
            var only: ?Value = null;
            var others: usize = 0;
            for (any.array.items) |x| {
                if (isNull(x)) f.nullable = true else {
                    only = x;
                    others += 1;
                }
            }
            t = if (others == 1) only.? else .null;
        };
        kindOf(a, &f, t) catch {};
        for (key_fields) |k| if (std.mem.eql(u8, k, key) and f.kind == .text) {
            f.kind = .key;
        };
        try out.append(a, f);
    }
}

fn kindOf(a: std.mem.Allocator, f: *Field, t: Value) !void {
    if (json.get(t, "enum")) |choices| if (choices == .array) {
        const names = try a.alloc([]const u8, choices.array.items.len);
        for (choices.array.items, names) |c, *n| n.* = if (c == .string) c.string else "";
        f.choices = names;
        f.kind = .choice;
        return;
    };
    const ty = json.get(t, "type") orelse return;
    if (ty != .string) return;
    const s = ty.string;
    f.kind = if (std.mem.eql(u8, s, "boolean"))
        .toggle
    else if (std.mem.eql(u8, s, "integer"))
        .integer
    else if (std.mem.eql(u8, s, "number"))
        .number
    else if (std.mem.eql(u8, s, "string"))
        .text
    else if (std.mem.eql(u8, s, "array"))
        .list
    else if (std.mem.eql(u8, s, "object"))
        .map
    else
        .json;
}

/// The source of `key`, else of the nearest key above it; `default`
/// for the built-in and defaults layers.
pub fn sourceOf(sources: []const Source, key: []const u8) []const u8 {
    var k = key;
    while (true) {
        for (sources) |s| if (std.mem.eql(u8, s.key, k)) return label(s.source);
        k = k[0 .. std.mem.lastIndexOfScalar(u8, k, '.') orelse return "default"];
    }
}

fn label(source: []const u8) []const u8 {
    if (std.mem.eql(u8, source, "builtin") or std.mem.eql(u8, source, "defaults")) return "default";
    return source;
}

/// Whether every word of `query` is in the key or the description, case
/// ignored.
pub fn matches(f: *const Field, query: []const u8) bool {
    var words = std.mem.tokenizeScalar(u8, query, ' ');
    while (words.next()) |word| {
        if (std.ascii.findIgnoreCase(f.key, word) == null and
            std.ascii.findIgnoreCase(f.description, word) == null) return false;
    }
    return true;
}

/// What a list or map holds, in the words of its key.
fn noun(f: *const Field, n: usize) []const u8 {
    const one = n == 1;
    if (std.mem.endsWith(u8, f.key, "rules")) return if (one) "rule" else "rules";
    if (std.mem.eql(u8, f.key, "keys.root") or std.mem.eql(u8, f.key, "keys.main"))
        return if (one)
            "bind"
        else
            "binds";
    if (std.mem.eql(u8, f.key, "keys.maps")) return if (one) "map" else "maps";
    if (std.mem.eql(u8, f.key, "floats.presets")) return if (one) "preset" else "presets";
    if (std.mem.eql(u8, f.key, "launchpad.entries")) return if (one) "app" else "apps";
    if (f.kind == .map) return if (one) "entry" else "entries";
    return if (one) "item" else "items";
}

/// How many entries a list or map holds in the config.
pub fn count(f: *const Field) usize {
    return switch (f.value) {
        .array => |x| x.items.len,
        .object => |x| x.count(),
        else => 0,
    };
}

/// How many entries apply: the config's, and the built-in ones no config
/// entry replaces or adds to.
pub fn effectiveCount(a: std.mem.Allocator, f: *const Field) !usize {
    var n: usize = 0;
    for (try items(a, f)) |it| n += @intFromBool(it.state != .replaced and it.state != .merged);
    return n;
}

/// The row's value control: `● on`, `‹ swap ›`, `600`, `3 rules ›`.
pub fn control(a: std.mem.Allocator, f: *const Field) ![]const u8 {
    return switch (f.kind) {
        .toggle => if (f.value == .bool and f.value.bool) "● on" else "○ off",
        .choice => std.fmt.allocPrint(
            a,
            "‹ {s} ›",
            .{if (f.value == .string) f.value.string else "none"},
        ),
        .list => std.fmt.allocPrint(a, "{d} {s} ›", .{ count(f), noun(f, count(f)) }),
        .map => blk: {
            const n = try effectiveCount(a, f);
            break :blk std.fmt.allocPrint(a, "{d} {s} ›", .{ n, noun(f, n) });
        },
        .text, .key => switch (f.value) {
            .string => |s| if (s.len == 0) "\"\"" else s,
            .null => "none",
            else => compact(a, f.value),
        },
        else => if (f.value == .null) "none" else compact(a, f.value),
    };
}

pub fn compact(a: std.mem.Allocator, v: Value) ![]const u8 {
    return std.json.Stringify.valueAlloc(a, v, .{});
}

/// The JSON of the choice `step` places after the current one (before it
/// when negative), round the list; `none` (null) is a choice of an
/// optional key.
pub fn cycle(a: std.mem.Allocator, f: *const Field, step: i32) ![]const u8 {
    const n: i32 = @intCast(f.choices.len + @intFromBool(f.nullable));
    if (n == 0) return "null";
    var at: i32 = if (f.nullable) n - 1 else 0;
    if (f.value == .string) for (f.choices, 0..) |c, i| if (std.mem.eql(u8, c, f.value.string)) {
        at = @intCast(i);
    };
    const next: usize = @intCast(@mod(at + step, n));
    if (next >= f.choices.len) return "null";
    return compact(a, .{ .string = f.choices[next] });
}

/// The theme slots: their key and the kind of theme each paints with.
const theme_slots = [_]struct { key: []const u8, kind: []const u8 }{
    .{ .key = "theme.dark", .kind = "dark" },
    .{ .key = "theme.light", .kind = "light" },
};

/// Makes `theme.dark` and `theme.light` choice rows from a `theme.list`
/// result: the themes of the slot's kind, in the list's order (a theme
/// file that does not load has no kind, so is left out), then the row's
/// own value when it is none of them, so a step never leaves an unknown
/// name silently. `in_use` marks the slot the active theme (`current`)
/// comes from: the one `theme.mode` names, else the one that holds it.
pub fn themeChoices(a: std.mem.Allocator, rows: []Field, listed: Value) !void {
    const themes = json.get(listed, "themes") orelse return;
    if (themes != .array) return;
    const current = json.str(listed, "current") orelse "";
    var mode: []const u8 = "dark";
    for (rows) |*f| if (std.mem.eql(u8, f.key, "theme.mode") and f.value == .string) {
        mode = f.value.string;
    };
    for (rows) |*f| for (theme_slots) |slot| {
        if (!std.mem.eql(u8, f.key, slot.key)) continue;
        const value = if (f.value == .string) f.value.string else "";
        var names: std.ArrayList([]const u8) = .empty;
        var held = false;
        for (themes.array.items) |t| {
            const name = json.str(t, "name") orelse continue;
            if (!std.mem.eql(u8, json.str(t, "kind") orelse "", slot.kind)) continue;
            try names.append(a, name);
            held = held or std.mem.eql(u8, name, value);
        }
        if (!held and value.len > 0) try names.append(a, value);
        f.kind = .choice;
        f.nullable = false;
        f.choices = names.items;
        f.in_use = if (std.mem.eql(u8, mode, slot.kind))
            true
        else if (std.mem.eql(u8, mode, "auto"))
            std.mem.eql(u8, value, current)
        else
            false;
    };
}

/// The text an edit starts from: the value as typed.
pub fn editText(a: std.mem.Allocator, f: *const Field) ![]const u8 {
    return switch (f.value) {
        .null => "",
        .string => |s| if (f.kind == .json) compact(a, f.value) else s,
        else => compact(a, f.value),
    };
}

/// The JSON `config set` gets for the typed `text`: a string or a key is
/// quoted, an empty optional is null, a number or JSON is sent as typed.
pub fn valueOf(a: std.mem.Allocator, f: *const Field, text: []const u8) ![]const u8 {
    const t = std.mem.trim(u8, text, " ");
    if (t.len == 0 and f.nullable) return "null";
    return switch (f.kind) {
        .text, .key, .choice => compact(a, .{ .string = text }),
        else => t,
    };
}

/// Where an entry comes from.
pub const ItemState = enum {
    /// The config (a file).
    config,
    /// Built into venomx.
    builtin,
    /// Registered at run time (`keys register`): not the config's to edit.
    registered,
    /// Built in or registered, and a config bind of the same keys replaces it.
    replaced,
    /// A built-in map or set of labels the config's entry of the same name
    /// adds to (key by key).
    merged,
};

/// One entry of a list or map: a map entry has a name.
pub const Item = struct {
    name: ?[]const u8 = null,
    value: Value,
    state: ItemState = .config,
    /// Who registered it, for a registered entry.
    owner: ?[]const u8 = null,
};

/// The config's entries, then the built-in ones.
pub fn items(a: std.mem.Allocator, f: *const Field) ![]Item {
    switch (f.value) {
        .array => |x| {
            const out = try a.alloc(Item, x.items.len);
            for (x.items, out) |v, *o| o.* = .{ .value = v };
            return out;
        },
        .object, .null => {
            var out: std.ArrayList(Item) = .empty;
            if (f.value == .object) {
                var it = f.value.object.iterator();
                while (it.next()) |e| try out.append(
                    a,
                    .{ .name = e.key_ptr.*, .value = e.value_ptr.* },
                );
            }
            const mine = out.items.len;
            if (f.builtin == .object) {
                var it = f.builtin.object.iterator();
                while (it.next()) |e| {
                    const owner: ?[]const u8 = if (json.get(f.owners, e.key_ptr.*)) |o|
                        (if (o == .string) o.string else null)
                    else
                        null;
                    const state: ItemState = for (out.items[0..mine]) |m| {
                        if (sameEntry(f, m.name.?, e.key_ptr.*))
                            break if (binds(f))
                                .replaced
                            else
                                .merged;
                    } else if (owner != null) .registered else .builtin;
                    try out.append(
                        a,
                        .{
                            .name = e.key_ptr.*,
                            .value = e.value_ptr.*,
                            .state = state,
                            .owner = owner,
                        },
                    );
                }
            }
            return out.items;
        },
        else => return &.{},
    }
}

/// Whether the entries are binds (key text to an action), not maps of them.
fn binds(f: *const Field) bool {
    return std.mem.eql(u8, f.key, "keys.root") or std.mem.eql(u8, f.key, "keys.main");
}

/// Whether a config entry named `mine` stands for the built-in `theirs`:
/// binds whose keys overlap (one sequence starts the other, `mod` written
/// out or not), else the same name.
fn sameEntry(f: *const Field, mine: []const u8, theirs: []const u8) bool {
    if (!binds(f)) return std.mem.eql(u8, mine, theirs);
    const x = keys.parseSequenceIn(mine, f.vars) orelse return false;
    const y = keys.parseSequenceIn(theirs, f.vars) orelse return false;
    return x.overlaps(&y);
}

/// The list `f` holds with entry `at` replaced by `with` (removed when
/// `with` is null), or with `with` added at the end when `at` is null; as
/// JSON for `config set`.
pub fn listWith(a: std.mem.Allocator, f: *const Field, at: ?usize, with: ?Value) ![]const u8 {
    var list: std.json.Array = .init(a);
    if (f.value == .array) try list.appendSlice(f.value.array.items);
    if (at) |i| {
        if (i >= list.items.len) return error.OutOfRange;
        if (with) |v| list.items[i] = v else _ = list.orderedRemove(i);
    } else if (with) |v| try list.append(v);
    return compact(a, .{ .array = list });
}

/// The key of entry `entry` of map `key`: `key."entry"`.
pub fn entryKey(a: std.mem.Allocator, key: []const u8, entry: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}.\"{s}\"", .{ key, entry });
}

/// A new map entry typed as `name = JSON`.
pub const Entry = struct { name: []const u8, json: []const u8 };

pub fn parseEntry(text: []const u8) ?Entry {
    const at = std.mem.indexOf(u8, text, " = ") orelse return null;
    const name = std.mem.trim(u8, text[0..at], " ");
    const encoded = std.mem.trim(u8, text[at + 3 ..], " ");
    if (name.len == 0 or encoded.len == 0) return null;
    if (std.mem.indexOfScalar(u8, name, '"') != null) return null;
    return .{ .name = name, .json = encoded };
}

fn isNull(v: Value) bool {
    const t = json.get(v, "type") orelse return false;
    return t == .string and std.mem.eql(u8, t.string, "null");
}

const testing = std.testing;

test "rows from a schema: kinds, optional values, sections, names and sources" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const schema = try std.json.parseFromSliceLeaky(Value, a,
        \\{ "type": "object", "properties": {
        \\  "notify": { "type": "object", "properties": {
        \\    "history": { "type": "integer", "minimum": 0, "description": "How many." },
        \\    "rules": { "type": "array", "items": { "type": "object" } },
        \\    "forward": { "type": "object", "properties": { "when": { "type": "string", "enum": ["never", "always"] } } } } },
        \\  "theme": { "type": "object", "properties": { "mode": { "type": "string", "enum": ["dark", "light"] } } },
        \\  "keys": { "type": "object", "properties": {
        \\    "leader": { "anyOf": [ { "type": "string" }, { "type": "null" } ] },
        \\    "root": { "type": "object", "additionalProperties": {} } } },
        \\  "daemon": { "type": "object", "properties": { "startup": { "type": "string", "x-venom-restart-required": true } } },
        \\  "attention": { "type": "object", "properties": { "sticky": { "type": "boolean" } } },
        \\  "rules": { "type": "array" }
        \\} }
    , .{});
    const content = try std.json.parseFromSliceLeaky(Value, a,
        \\{ "notify": { "history": 64, "rules": [ { "mute": true } ], "forward": { "when": "never" } },
        \\  "theme": { "mode": "light" }, "keys": { "leader": null, "root": { "mod+g": "zoom" } },
        \\  "daemon": { "startup": "explicit" }, "attention": { "sticky": true }, "rules": [] }
    , .{});
    const rows = try parse(
        a,
        schema,
        content,
        &.{
            .{ .key = "theme.mode", .source = "user" },
            .{ .key = "keys", .source = "builtin" },
            .{ .key = "keys.root", .source = "user" },
        },
        .{},
    );
    var got: [9][]const u8 = undefined;
    for (rows, 0..) |r, i| got[i] = r.key;
    try testing.expectEqual(@as(usize, 9), rows.len);
    // Section order (appearance, keys, status line, notifications, ...), then schema order.
    const want = [_][]const u8{
        "theme.mode",
        "keys.leader",
        "keys.root",
        "attention.sticky",
        "notify.history",
        "notify.rules",
        "notify.forward.when",
        "rules",
        "daemon.startup",
    };
    for (want, got) |x, y| try testing.expectEqualStrings(x, y);
    try testing.expectEqual(Kind.choice, rows[0].kind);
    try testing.expectEqualStrings("user", rows[0].source);
    try testing.expectEqualStrings("mode", rows[0].name());
    try testing.expectEqual(Kind.key, rows[1].kind);
    try testing.expect(rows[1].nullable);
    try testing.expectEqualStrings("default", rows[1].source);
    try testing.expectEqual(Kind.map, rows[2].kind);
    try testing.expectEqualStrings("user", rows[2].source);
    try testing.expectEqualStrings("attention.sticky", rows[3].name());
    try testing.expectEqualStrings("How many.", rows[4].description);
    try testing.expectEqualStrings("forward.when", rows[6].name());
    try testing.expectEqualStrings("rules", rows[7].name());
    try testing.expect(rows[8].restart);

    try testing.expectEqualStrings("‹ light ›", try control(a, &rows[0]));
    try testing.expectEqualStrings("none", try control(a, &rows[1]));
    try testing.expectEqualStrings("1 bind ›", try control(a, &rows[2]));
    try testing.expectEqualStrings("● on", try control(a, &rows[3]));
    try testing.expectEqualStrings("64", try control(a, &rows[4]));
    try testing.expectEqualStrings("1 rule ›", try control(a, &rows[5]));
    try testing.expectEqualStrings("0 rules ›", try control(a, &rows[7]));
    try testing.expect(matches(&rows[4], "notify MANY"));
    try testing.expect(!matches(&rows[4], "notify few"));
}

test "theme slots step through the themes of their kind; an unknown value stays one" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var rows = [_]Field{
        .{ .key = "theme.mode", .section = 0, .kind = .choice, .value = .{ .string = "auto" } },
        .{ .key = "theme.dark", .section = 0, .kind = .text, .value = .{ .string = "warm" } },
        .{ .key = "theme.light", .section = 0, .kind = .text, .value = .{ .string = "gone" } },
    };
    const listed = try std.json.parseFromSliceLeaky(Value, a,
        \\{"current":"warm","themes":[
        \\ {"name":"trve","kind":"dark"},{"name":"bone","kind":"light"},
        \\ {"name":"broken","kind":null,"error":"no kind"},{"name":"warm","kind":"dark"}]}
    , .{});
    try themeChoices(a, &rows, listed);
    try testing.expectEqual(Kind.choice, rows[1].kind);
    try testing.expectEqual(2, rows[1].choices.len);
    try testing.expectEqualStrings("trve", rows[1].choices[0]);
    try testing.expectEqualStrings("warm", rows[1].choices[1]);
    try testing.expectEqualStrings("\"trve\"", try cycle(a, &rows[1], 1));
    try testing.expectEqual(2, rows[2].choices.len);
    try testing.expectEqualStrings("gone", rows[2].choices[1]);
    try testing.expect(rows[1].in_use and !rows[2].in_use);
    rows[0].value = .{ .string = "light" };
    try themeChoices(a, &rows, listed);
    try testing.expect(!rows[1].in_use and rows[2].in_use);
}

test "choices step round, an optional one through none; typed values become JSON" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Field = .{
        .key = "theme.mode",
        .section = 0,
        .kind = .choice,
        .choices = &.{ "dark", "light", "auto" },
        .value = .{ .string = "auto" },
    };
    try testing.expectEqualStrings("\"dark\"", try cycle(a, &f, 1));
    try testing.expectEqualStrings("\"light\"", try cycle(a, &f, -1));
    f.nullable = true;
    try testing.expectEqualStrings("null", try cycle(a, &f, 1));
    f.value = .null;
    try testing.expectEqualStrings("\"dark\"", try cycle(a, &f, 1));

    const text: Field = .{ .key = "keys.leader", .section = 1, .kind = .key, .nullable = true };
    try testing.expectEqualStrings("\"ctrl+b\"", try valueOf(a, &text, "ctrl+b"));
    try testing.expectEqualStrings("null", try valueOf(a, &text, ""));
    const quoted: Field = .{ .key = "launchpad.cwd", .section = 5, .kind = .text };
    try testing.expectEqualStrings("\"say \\\"hi\\\"\"", try valueOf(a, &quoted, "say \"hi\""));
    const n: Field = .{
        .key = "notify.history",
        .section = 3,
        .kind = .integer,
        .value = .{ .integer = 5 },
    };
    try testing.expectEqualStrings("-5", try valueOf(a, &n, " -5 "));
    try testing.expectEqualStrings("5", try editText(a, &n));
}

test "list and map entries: replace, remove, add; map entry keys" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try std.json.parseFromSliceLeaky(Value, a, "[1, 2, 3]", .{});
    const f: Field = .{ .key = "x", .section = 0, .kind = .list, .value = v };
    try testing.expectEqualStrings("[1,9,3]", try listWith(a, &f, 1, .{ .integer = 9 }));
    try testing.expectEqualStrings("[1,3]", try listWith(a, &f, 1, null));
    try testing.expectEqualStrings("[1,2,3,4]", try listWith(a, &f, null, .{ .integer = 4 }));
    try testing.expectError(error.OutOfRange, listWith(a, &f, 3, null));
    try testing.expectEqualStrings(
        "keys.root.\"mod+w z\"",
        try entryKey(a, "keys.root", "mod+w z"),
    );
    const e = parseEntry("mod+w z = \"zoom\"").?;
    try testing.expectEqualStrings("mod+w z", e.name);
    try testing.expectEqualStrings("\"zoom\"", e.json);
    try testing.expect(parseEntry("nothing") == null);
    try testing.expect(parseEntry(" = 1") == null);
}

test "a keys map lists the built-in entries after the config's, replaced or added to by them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const schema = try std.json.parseFromSliceLeaky(Value, a,
        \\{ "type": "object", "properties": { "keys": { "type": "object", "properties": {
        \\  "mod": { "type": "string" },
        \\  "root": { "type": "object" }, "maps": { "type": "object" }, "main": { "type": "object" } } } } }
    , .{});

    const content = try std.json.parseFromSliceLeaky(Value, a,
        \\{ "keys": { "mod": "alt", "root": { "alt+t": "zoom", "mod+g": "lock" }, "maps": { "resize": { "x": "zoom" } }, "main": {} } }
    , .{});

    const builtin = try std.json.parseFromSliceLeaky(Value, a,
        \\{ "root": { "mod+t": "open-terminal", "mod+q": "close-pane" }, "maps": { "resize": { "h": "resize-narrower" }, "lock": { "mod+escape": "map root" } } }
    , .{});

    const rows = try parse(a, schema, content, &.{}, .{ .binds = builtin });
    const root = rows[1];
    try testing.expectEqualStrings("keys.root", root.key);
    const r = try items(a, &root);
    try testing.expectEqual(@as(usize, 4), r.len);
    try testing.expectEqual(ItemState.config, r[0].state);
    // `alt+t` is `mod+t` with mod alt: the config's replaces the built-in.
    try testing.expectEqualStrings("mod+t", r[2].name.?);
    try testing.expectEqual(ItemState.replaced, r[2].state);
    try testing.expectEqual(ItemState.builtin, r[3].state);
    try testing.expectEqualStrings("3 binds ›", try control(a, &root));
    try testing.expectEqual(@as(usize, 2), count(&root));
    const m = try items(a, &rows[2]);
    try testing.expectEqualStrings("keys.maps", rows[2].key);
    try testing.expectEqual(ItemState.merged, m[1].state);
    try testing.expectEqual(ItemState.builtin, m[2].state);
    try testing.expectEqualStrings("2 maps ›", try control(a, &rows[2]));
    // No built-in main binds; nothing in the config either.
    try testing.expectEqualStrings("0 binds ›", try control(a, &rows[3]));
}

test "keys list into the built-in and registered binds: by map, the config's and overridden ones left out" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const list = try std.json.parseFromSliceLeaky(Value, a,
        \\{ "mod": "alt", "leader": "ctrl+b", "binds": [
        \\  { "map": "root", "keys": "alt+t", "do": "open-terminal", "label": "terminal", "source": "builtin", "state": "overridden", "by": { "keys": "alt+t", "source": "config" } },
        \\  { "map": "root", "keys": "alt+q", "do": "close-pane", "source": "builtin", "state": "overridden", "by": { "keys": "alt+q", "source": "registered", "owner": "desk" } },
        \\  { "map": "root", "keys": "alt+q", "do": "desk.quit", "args": "{\"now\":true}", "source": "registered", "owner": "desk", "state": "active" },
        \\  { "map": "root", "keys": "alt+t", "do": "zoom", "source": "config", "state": "active" },
        \\  { "map": "root", "keys": "ctrl+b", "do": "map main once", "label": "leader", "source": "builtin", "state": "active" },
        \\  { "map": "main", "keys": "ctrl+b", "do": "send", "source": "builtin", "state": "active" },
        \\  { "map": "resize", "keys": "h", "do": "resize-narrower", "source": "builtin", "state": "active" },
        \\  { "map": "root", "keys": "alt+x", "unbind": true, "source": "registered", "owner": "app", "state": "active" }
        \\], "levels": [] }
    , .{});
    const fallback = try std.json.parseFromSliceLeaky(
        Value,
        a,
        "{ \"labels\": { \"root\": { \"mod+w\": \"workspaces\" } } }",
        .{},
    );
    const b = (try builtinFromList(a, list, fallback)).?;
    const root = json.get(b.binds, "root").?.object;
    try testing.expectEqual(@as(usize, 4), root.count());
    try testing.expectEqualStrings("open-terminal", json.str(root.get("alt+t").?, "do").?);
    // The registered bind, not the built-in one it overrides.
    try testing.expectEqualStrings("desk.quit", json.str(root.get("alt+q").?, "do").?);
    try testing.expect(json.get(root.get("alt+q").?, "args").?.object.get("now").?.bool);
    try testing.expectEqual(Value{ .bool = false }, root.get("alt+x").?);
    try testing.expectEqualStrings(
        "send",
        json.str(json.get(b.binds, "main").?.object.get("ctrl+b").?, "do").?,
    );
    try testing.expect(json.get(json.get(json.get(b.binds, "maps").?, "resize").?, "h") != null);
    try testing.expect(json.get(json.get(b.binds, "labels").?, "root") != null);
    try testing.expectEqualStrings("desk", json.str(json.get(b.owners, "root").?, "alt+q").?);
    try testing.expect(json.get(json.get(b.owners, "root").?, "alt+t") == null);
    try testing.expect(try builtinFromList(a, .null, fallback) == null);

    // In the settings row: a registered entry says so, and one the config replaces too.
    const f: Field = .{
        .key = "keys.root",
        .section = 1,
        .kind = .map,
        .value = try std.json.parseFromSliceLeaky(Value, a, "{ \"mod+x\": \"zoom\" }", .{}),
        .builtin = json.get(b.binds, "root").?,
        .owners = json.get(b.owners, "root").?,
        .vars = (keys.Config{ .mod = "alt", .leader = "ctrl+b" }).settings().vars(),
    };
    const r = try items(a, &f);
    for (r) |it| {
        if (std.mem.eql(u8, it.name.?, "alt+q")) {
            try testing.expectEqual(ItemState.registered, it.state);
            try testing.expectEqualStrings("desk", it.owner.?);
        }
        if (std.mem.eql(u8, it.name.?, "alt+x"))
            try testing.expectEqual(ItemState.replaced, it.state);
        if (std.mem.eql(u8, it.name.?, "ctrl+b"))
            try testing.expectEqual(ItemState.builtin, it.state);
    }
}
