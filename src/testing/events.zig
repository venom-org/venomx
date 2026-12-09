//! Builders for the lines a screen reads on its control stream: an event as
//! the `events` stream delivers it. A test names the event and its fields
//! instead of typing escaped JSON. All comptime: pass the result straight
//! to `App.control`.

const std = @import("std");

/// Event `kind` with the JSON object `data`, as one `events` stream item.
pub fn item(comptime kind: []const u8, comptime data: []const u8) []const u8 {
    return "{\"id\":2,\"item\":{\"type\":\"" ++ kind ++ "\",\"data\":" ++ data ++ "}}";
}

/// The stream's checkpoint: what came before it was the backlog.
pub const checkpoint = item("stream.checkpoint", "{}");

/// A layout of one pane, as JSON nodes.
pub fn lone(comptime pane: []const u8) []const u8 {
    return "[" ++ node(pane) ++ "]";
}

/// Two panes split along `axis` (`cols` or `rows`), as JSON nodes.
pub fn split(
    comptime axis: []const u8,
    comptime first: []const u8,
    comptime second: []const u8,
) []const u8 {
    return "[{\"kind\":\"split\",\"axis\":\"" ++ axis ++ "\",\"first\":1,\"second\":2}," ++
        node(first) ++ "," ++ node(second) ++ "]";
}

fn node(comptime pane: []const u8) []const u8 {
    return "{\"kind\":\"pane\",\"pane\":\"" ++ pane ++ "\"}";
}

pub const Workspace = struct {
    workspace: []const u8,
    session: []const u8 = "s0",
    name: []const u8 = "",
    number: u32 = 1,
    revision: u32 = 1,
    /// The layout, as JSON nodes (`lone`, `split`).
    nodes: []const u8 = "[]",
};

/// A workspace's JSON object, as `workspace.created` and its snapshot
/// entity carry it.
pub fn workspace(comptime w: Workspace) []const u8 {
    return std.fmt.comptimePrint(
        "{{\"workspace\":\"{s}\",\"session\":\"{s}\",\"name\":\"{s}\",\"number\":{d}," ++
            "\"revision\":{d},\"nodes\":{s}}}",
        .{ w.workspace, w.session, w.name, w.number, w.revision, w.nodes },
    );
}

pub fn workspaceCreated(comptime w: Workspace) []const u8 {
    return item("workspace.created", workspace(w));
}

/// `workspace.layout_changed` of a workspace of s0.
pub fn layoutChanged(
    comptime id: []const u8,
    comptime revision: u32,
    comptime nodes: []const u8,
) []const u8 {
    return item("workspace.layout_changed", std.fmt.comptimePrint(
        "{{\"workspace\":\"{s}\",\"session\":\"s0\",\"revision\":{d},\"nodes\":{s}}}",
        .{ id, revision, nodes },
    ));
}

/// `workspace.removed` of a workspace of s0.
pub fn workspaceRemoved(comptime id: []const u8) []const u8 {
    return item("workspace.removed", "{\"workspace\":\"" ++ id ++ "\",\"session\":\"s0\"}");
}

/// A `state.snapshot` of these entities (`entity`, `workspaceEntity`).
pub fn snapshot(comptime entities: []const []const u8) []const u8 {
    comptime var list: []const u8 = "";
    inline for (entities, 0..) |e, i| list = list ++ (if (i > 0) "," else "") ++ e;
    return item("state.snapshot", "{\"entities\":[" ++ list ++ "]}");
}

/// One snapshot entity; `content` is its JSON, escaped here.
pub fn entity(
    comptime resource: []const u8,
    comptime entity_type: []const u8,
    comptime content: []const u8,
) []const u8 {
    return "{\"resource\":\"" ++ resource ++ "\",\"entity_type\":\"" ++ entity_type ++
        "\",\"content\":\"" ++ comptime escape(content) ++ "\",\"event_types\":[]}";
}

pub fn workspaceEntity(comptime w: Workspace) []const u8 {
    return entity("workspace:" ++ w.workspace, "workspace", workspace(w));
}

/// `text` as the inside of a JSON string.
fn escape(comptime text: []const u8) []const u8 {
    @setEvalBranchQuota(20 * text.len + 1000);
    var out: []const u8 = "";
    for (text) |c| out = out ++ switch (c) {
        '"' => "\\\"",
        '\\' => "\\\\",
        else => &[_]u8{c},
    };
    return out;
}

test "a workspace snapshot entity is the workspace's JSON, escaped" {
    const w = workspaceEntity(.{ .workspace = "w0", .nodes = lone("p0") });
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, w, .{});
    defer parsed.deinit();
    try std.testing.expectEqualStrings(
        workspace(.{ .workspace = "w0", .nodes = lone("p0") }),
        parsed.value.object.get("content").?.string,
    );
}
