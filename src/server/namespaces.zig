//! Who may use which namespace of a namespaced id (`<namespace>.<name>`,
//! `core/namespaced_id.zig`): status segments, status and placement rules,
//! float presets and key registrations.

const std = @import("std");
const proto = @import("proto");
const g = proto.grants;
const eq = std.mem.eql;
const namespaced_id = @import("../core/root.zig").namespaced_id;

/// What the namespace checks read from the call's registry.
pub const Scope = struct {
    /// The namespace reserved for built-ins: the registry's tool, `venomx`.
    owner: []const u8,
    /// `grants.isolation`.
    isolated: bool,
};

/// The call's scope; without a registry, isolation is on and the reserved
/// namespace is the schema's tool.
pub fn scope(c: *const proto.Call) Scope {
    const r = c.conn.registry orelse return .{
        .owner = @import("../manifest.zig").model.tool,
        .isolated = true,
    };
    return .{ .owner = r.ownerNamespace(), .isolated = r.isolated() };
}

/// A principal sets ids only in its own namespace; `venomx.*` is
/// reserved for built-ins, and a caller in `venomx` (the owner and the panes it
/// created) sets `user.*`. With isolation off any namespace
/// but `venomx` will do.
pub fn mayUse(caller: []const u8, id: []const u8, s: Scope) bool {
    const ns = namespaced_id.of(id);
    if (eq(u8, ns, s.owner)) return false;
    if (!s.isolated) return true;
    return eq(u8, ns, if (eq(u8, caller, s.owner)) g.default_namespace else caller);
}

/// Who may register under `namespace` (a key registration's name, or the
/// `<namespace>.` of a float preset). The `owner` principal may use any but
/// the reserved `venomx`; everyone else only their own namespace. This tests
/// the principal, never the namespace: a pane the owner created reads as
/// `venomx` too and gains nothing from it. With isolation off
/// everyone is treated like the owner.
pub fn mayRegister(principal: g.Id, caller: []const u8, namespace: []const u8, s: Scope) bool {
    if (eq(u8, namespace, s.owner)) return false;
    return !s.isolated or principal == g.owner or eq(u8, namespace, caller);
}

pub fn denied(c: *proto.Call, id: []const u8) !void {
    return c.fail(
        "denied.namespace",
        "id is outside the caller's namespace",
        .{ .id = id, .namespace = c.namespace() },
    );
}

test "tag and segment id syntax" {
    const t = std.testing;
    const tags_mod = @import("tags.zig");
    const validKey = tags_mod.validKey;
    const validValue = tags_mod.validValue;
    try t.expect(
        validKey("role") and validKey(
            "a.b-c_9",
        ) and !validKey("Role") and !validKey("9a") and !validKey(
            &@as([33]u8, @splat('a')),
        ),
    );

    try t.expect(
        validValue(
            "thread-7",
        ) and !validValue("") and !validValue("a\x1bb") and !validValue("\xc2\x85") and !validValue(
            &@as([129]u8, @splat('x')),
        ),
    );

    try t.expect(
        namespaced_id.valid(
            "venom.agents",
        ) and namespaced_id.valid(
            "venom-os.a.b",
        ) and !namespaced_id.valid("venom") and !namespaced_id.valid(
            "Venom.x",
        ) and !namespaced_id.valid("venom.") and !namespaced_id.valid(".x"),
    );

    const on: Scope = .{ .owner = "venomx", .isolated = true };
    const off: Scope = .{ .owner = "venomx", .isolated = false };
    try t.expect(mayUse("venom", "venom.agents", on));
    try t.expect(!mayUse("venom", "venomx.clock", on));
    try t.expect(!mayUse("venom", "user.x", on));
    try t.expect(!mayUse("venomx", "venomx.clock", on));
    try t.expect(mayUse("venomx", "user.mine", on));
    try t.expect(mayUse("user", "user.mine", on));
    // Registered names: the owner principal, not the namespace, gets any name.
    try t.expect(mayRegister(g.owner, "venomx", "venom", on));
    try t.expect(mayRegister(g.owner, "venomx", "user", on));
    try t.expect(!mayRegister(g.owner, "venomx", "venomx", on));
    try t.expect(mayRegister(5, "venom", "venom", on));
    try t.expect(!mayRegister(5, "venom", "venom-os", on));
    try t.expect(!mayRegister(5, "venomx", "venom", on));
    try t.expect(!mayRegister(5, "venomx", "user", on));
    try t.expect(!mayRegister(5, "venomx", "venomx", on));
    try t.expect(!mayRegister(5, "user", "venomx", on));
    // With isolation off the namespace is a name, venomx stays reserved.
    try t.expect(mayRegister(5, "venomx", "venom", off));
    try t.expect(mayRegister(5, "user", "venom-os", off));
    try t.expect(!mayRegister(5, "user", "venomx", off));
    try t.expect(mayUse("user", "venom.x", off));
    try t.expect(mayUse("venom", "user.x", off));
    try t.expect(!mayUse("user", "venomx.x", off));
    try t.expect(!mayUse("user", "venom.x", on));
    var tags: tags_mod.Tags = .{};
    defer tags.deinit(t.allocator);
    try tags.put(t.allocator, "role", "agent");
    try tags.put(t.allocator, "group", "g1");
    try tags.put(t.allocator, "role", "shell");
    try t.expectEqualStrings("group", tags.items.items[0].key);
    try t.expectEqualStrings("shell", tags.get("role").?);
    try t.expect(tags.matches(&.{.{ .key = "role", .value = "shell" }}));
    try t.expect(!tags.matches(&.{.{ .key = "role", .value = "agent" }}));
    tags.remove(t.allocator, "group");
    try t.expectEqual(@as(usize, 1), tags.items.items.len);
}
