//! The `:` command prompt as the screen holds and draws it: the typed
//! line, the selected completion and the history (`Prompt`, one field of
//! `App`), and the box over the pane area. What the line matches and
//! completes to is `command_prompt.zig`.

const std = @import("std");
const term = @import("venom-term");
const text_width = term.widgets.text;
const scroll = term.widgets.list;
const app_mod = @import("app.zig");
const command_prompt = @import("command_prompt.zig");
const attach_keys = @import("app_keys.zig");
const surface_keys = @import("../core/root.zig").surface_keys;
const pick_list = @import("../ui/root.zig").pick_list;
const manifest = @import("../manifest.zig");
const edges = @import("pane_border.zig");
const styles = @import("style.zig");
const surface_frame = @import("surface_frame.zig");
const surface_rows = @import("../ui/root.zig").surface_rows;
const Surface = term.Surface;
const Rect = @import("../core/root.zig").geometry.Rect;
const App = app_mod.App;
const Value = std.json.Value;

/// The open prompt's line (null while closed), its selected completion,
/// and the lines run from it.
pub const Prompt = struct {
    line: ?std.ArrayList(u8) = null,
    /// The selected completion of the open prompt.
    sel: usize = 0,
    /// Lines run from the prompt, for `ctrl+p` / `ctrl+n`.
    history: command_prompt.History = .{},

    pub fn deinit(self: *Prompt, a: std.mem.Allocator) void {
        if (self.line) |*l| l.deinit(a);
        self.history.deinit(a);
    }
};

/// The command prompt: a floating box at the top of the pane area with
/// the input line, the completions (the typed part bold, description
/// dim, at the right a key action's key, else the grant it needs) and
/// the selected verb's flags with their defaults (the focused pane's
/// for `--pane`, `--workspace`, `--session`).
pub fn drawPrompt(self: *App, surface: *Surface) !void {
    const line = self.prompt.line.?.items;
    const area = self.surfaceArea();
    if (area.width < 12 or area.height < 4) return;
    const a = self.a;
    const every = try command_prompt.all(a);
    defer a.free(every);
    const found = try command_prompt.matches(a, every, line);
    defer a.free(found);
    if (found.len > 0) self.prompt.sel = @min(self.prompt.sel, found.len - 1);
    const chosen: ?command_prompt.Candidate = if (found.len > 0)
        found[self.prompt.sel]
    else
        null;

    const ctx: command_prompt.Context = .{
        .pane = self.placeholderValue(0),
        .workspace = self.placeholderValue(1),
        .session = self.placeholderValue(2),
    };

    const flag_list: []command_prompt.Flag = if (chosen != null and chosen.?.verb != null)
        try command_prompt.flags(a, chosen.?.verb.?, ctx, line)
    else
        &.{};

    defer a.free(flag_list);
    const width: u16 = @min(area.width, 84);
    // Rows inside the border: input, completions (the verbs under a
    // `verbs` heading), a rule and the flags.
    const room = area.height -| 2;

    const max_list: usize = @min(8, room -| 2);
    const listed: usize = @min(found.len, max_list);
    const first = scroll.scrollTop(
        .{ .top = 0, .selected = self.prompt.sel, .count = found.len, .room = listed },
        {},
        scroll.oneLine,
    );
    const heading_at: ?usize = for (found[first .. first + listed], first..) |c, i| {
        if (c.verb != null) break i;
    } else null;

    const heading_rows: usize = @intFromBool(heading_at != null);
    const flag_rows: usize = if (flag_list.len > 0)
        @min(flag_list.len, room -| 2 -| listed -| heading_rows)
    else
        0;

    const body: u16 = @intCast(
        1 + @max(
            listed + heading_rows,
            @intFromBool(found.len == 0),
        ) + (if (flag_rows > 0) flag_rows + 1 else 0),
    );

    const outer: Rect = .{
        .x = area.x + (area.width - width) / 2,
        .y = area.y,
        .width = width,
        .height = body + 2,
    };

    var count_buf: [24]u8 = undefined;
    try self.drawFrame(
        surface,
        outer,
        "command",
        surface_frame.count(&count_buf, found.len, found.len),
    );

    // Inside the border and its padding.
    const in = surface_frame.inner(outer);
    const inner = in.width;
    const ground = styles.floatGround(self.chrome, self.look.transparent).bg;
    var dim = self.chrome.text(self.chrome.theme.roles.fg_dim);
    dim.bg = ground;
    var mark = self.chrome.text(self.chrome.signalSwatch());
    mark.bg = ground;
    const in_y = outer.y + 1;
    try self.drawInput(
        surface,
        .{ .x = in.x, .y = in_y, .width = inner, .height = 1 },
        line,
        "type a command",
    );

    var y = in_y + 1;
    if (found.len == 0) {
        try surface.text(
            .{ .x = in.x + 2, .y = y, .width = inner -| 2, .height = 1 },
            "no match",
            dim,
        );
        y += 1;
    }

    const typed = command_prompt.head(line).word;
    var rule = self.chrome.text(self.chrome.theme.roles.border_strong);
    rule.bg = ground;
    var name_w: usize = 0;
    for (found) |c| name_w = @max(name_w, text_width.width(c.name));
    name_w = @min(name_w, 24);
    for (found[first .. first + listed], first..) |c, i| {
        if (heading_at == i) {
            try surface.text(
                .{ .x = in.x, .y = y, .width = inner, .height = 1 },
                "─ verbs ",
                rule,
            );
            y += 1;
        }
        const selected = i == self.prompt.sel;
        const row: Rect = .{ .x = in.x, .y = y, .width = inner, .height = 1 };
        const style = try surface_rows.row(
            surface,
            row.region(),
            styles.rowLook(self.chrome, self.look.transparent),
            selected,
        );
        var name_style = self.chrome.text(self.chrome.theme.roles.fg);
        name_style.bg = style.bg;
        var bold = name_style;
        bold.bold = true;
        // The bytes the typed word matched are bold; names are ASCII.
        const hit = command_prompt.hits(c.name, typed);
        var x = row.x + 2;
        var at_byte: usize = 0;
        while (at_byte < c.name.len) {
            const on = at_byte < 64 and hit & (@as(u64, 1) << @intCast(at_byte)) != 0;
            var end = at_byte + 1;
            while (end < c.name.len and
                (end < 64 and hit & (@as(u64, 1) << @intCast(end)) != 0) == on) end += 1;
            const part = c.name[at_byte..end];
            const w: u16 = @intCast(@min(text_width.width(part), row.x + row.width -| x));
            if (w > 0) try surface.text(
                .{ .x = x, .y = y, .width = w, .height = 1 },
                part,
                if (on) bold else name_style,
            );
            x += w;
            at_byte = end;
        }
        // At the right: a key action's key, else the grant it needs.
        var key_buf: [64]u8 = undefined;
        var key_w: std.Io.Writer = .fixed(&key_buf);
        const right = if (c.verb == null and self.writeActionKeys(&key_w, c.name, ""))
            key_w.buffered()
        else
            c.grant;
        const grant_w: u16 = @intCast(text_width.width(right));
        const desc_x = row.x + 2 + @as(u16, @intCast(name_w)) + 2;
        const grant_x = row.x + row.width -| grant_w -| 1;
        if (desc_x + 2 < grant_x)
            try surface_rows.detail(
                surface,
                .{ .x = desc_x, .y = y, .width = grant_x - desc_x - 1, .height = 1 },
                c.summary,
                style,
            );
        // Keys and grants read in muted, never the signal.
        var grant_style = self.chrome.mutedText();
        grant_style.bg = style.bg;
        try surface.text(
            .{ .x = grant_x, .y = y, .width = grant_w, .height = 1 },
            right,
            grant_style,
        );
        y += 1;
    }

    if (flag_rows == 0) return;
    var buf: [256]u8 = undefined;
    const heading = std.fmt.bufPrint(&buf, "─ {s} flags ", .{chosen.?.name}) catch "─ flags ";
    try surface.text(.{ .x = in.x, .y = y, .width = inner, .height = 1 }, heading, rule);
    y += 1;
    var flag_w: usize = 0;
    for (flag_list) |f| flag_w = @max(flag_w, f.name.len + 2);
    flag_w = @min(flag_w, 20);
    var bone = self.chrome.text(self.chrome.theme.roles.fg);
    bone.bg = ground;
    for (flag_list[0..flag_rows]) |f| {
        var nb: [64]u8 = undefined;
        const name = std.fmt.bufPrint(&nb, "--{s}", .{f.name}) catch f.name;
        try surface.text(
            .{
                .x = in.x + 2,
                .y = y,
                .width = @intCast(@min(flag_w, inner -| 2)),
                .height = 1,
            },
            name,
            if (f.source == .typed) dim else bone,
        );
        var w: std.Io.Writer = .fixed(&buf);
        if (f.choices) |ch| {
            for (ch, 0..) |x, i| w.print("{s}{s}", .{ if (i > 0) "|" else "", x }) catch break;
        } else w.print("<{s}>", .{f.kind}) catch {};
        switch (f.source) {
            .typed => w.writeAll("  given") catch {},
            .context => w.print("  = {s} (focused)", .{f.default.?}) catch {},
            .schema => w.print("  = {s}", .{f.default.?}) catch {},
            .required => w.writeAll("  required") catch {},
            .optional => {},
        }
        const fx = in.x + 2 + @as(u16, @intCast(flag_w)) + 1;
        if (fx < in.x + inner)
            try surface.text(
                .{ .x = fx, .y = y, .width = in.x + inner - fx, .height = 1 },
                w.buffered(),
                if (f.source == .context or
                    f.source == .required) mark else dim,
            );
        y += 1;
    }
}

pub fn promptKey(self: *App, k: term.Input.Key) !void {
    var line = &self.prompt.line.?;
    self.dirty = true;
    const act = attach_keys.surfaceAct(surface_keys.Prompt, &surface_keys.prompt, k);
    if (act == .cancel) {
        line.deinit(self.a);
        self.prompt.line = null;
    } else if (act == .run) {
        // While the first word is typed, enter runs the selected match.
        const every = try command_prompt.all(self.a);
        defer self.a.free(every);
        const typed = std.mem.trim(u8, line.items, " ");
        const picked = try command_prompt.chosenName(self.a, every, typed, self.prompt.sel);
        const text = try self.a.dupe(u8, picked orelse typed);
        defer self.a.free(text);
        line.deinit(self.a);
        self.prompt.line = null;
        try self.prompt.history.add(self.a, text);
        return runPromptLine(self, text);
    } else if (act == .complete) {
        const every = try command_prompt.all(self.a);
        defer self.a.free(every);
        const found = try command_prompt.matches(self.a, every, line.items);
        defer self.a.free(found);
        const chosen: ?command_prompt.Candidate = if (found.len > 0)
            found[@min(self.prompt.sel, found.len - 1)]
        else
            null;
        const done = (try command_prompt.complete(self.a, line.items, chosen)) orelse return;
        defer self.a.free(done);
        line.clearRetainingCapacity();
        try line.appendSlice(self.a, done[0..@min(done.len, command_prompt.max_line)]);
        self.prompt.sel = 0;
    } else if (act == .up) {
        self.prompt.sel -|= 1;
    } else if (act == .down) {
        self.prompt.sel += 1;
    } else if (act == .history_back or act == .history_forward) {
        const shown = self.prompt.history.step(act == .history_back) orelse return;
        line.clearRetainingCapacity();
        try line.appendSlice(self.a, shown);
        self.prompt.sel = 0;
    } else if (act == .delete) {
        pick_list.backspace(line);
        self.prompt.sel = 0;
    } else if (k.mods.ctrl or k.mods.alt) {
        // A chord is not text; the line takes nothing from it.
    } else if (k.text) |t| {
        if (line.items.len + t.len <= command_prompt.max_line) try line.appendSlice(self.a, t);
        self.prompt.sel = 0;
    } else if (App.keyChar(k) < 0x80 and
        App.keyChar(k) >= 0x20 and
        line.items.len < command_prompt.max_line)
    {
        try line.append(self.a, @intCast(App.keyChar(k)));
        self.prompt.sel = 0;
    }
}

/// Run a line from the prompt: a command name as bindings use them,
/// `toggle-segment <id>`, or a schema verb with `--flag value` params
/// (`pane`, `workspace` and `session` default to the focused pane's).
pub fn runPromptLine(self: *App, text: []const u8) !void {
    if (std.mem.startsWith(u8, text, "toggle-segment "))
        return self.toggleSegment(std.mem.trim(u8, text["toggle-segment ".len..], " "));
    const word = command_prompt.head(text).word;
    // `pane-to-workspace 3 [--follow]`, `workspace-here 3`: as a bind with those args.
    if (try command_prompt.numbered(self.a, text)) |r| switch (r) {
        .ok => |line| {
            defer self.a.free(line);
            var arena = std.heap.ArenaAllocator.init(self.a);
            defer arena.deinit();
            const args = try std.json.parseFromSliceLeaky(Value, arena.allocator(), line, .{});
            return self.runTarget(.{ .do = .{ .name = word, .args = args } });
        },
        .bad => |b| return self.say("{s}: {s}{s}", .{ word, b.why, b.what }),
    };

    if (app_mod.parseCommand(text)) |c| return self.run(c);
    for (manifest.model.verbs) |*v| if (!v.streams and std.mem.eql(u8, v.name, word)) {
        switch (try command_prompt.args(self.a, v, text)) {
            .ok => |line| {
                defer self.a.free(line);
                const before = self.next_request;
                var arena = std.heap.ArenaAllocator.init(self.a);
                defer arena.deinit();
                const args = try std.json.parseFromSliceLeaky(
                    Value,
                    arena.allocator(),
                    line,
                    .{},
                );
                try self.runTarget(.{ .do = .{ .name = v.name, .args = args } });
                // Its reply shows a short ok line, or its error.
                // A ticketed verb (pane.popup) waits on its ticket first and keeps its own
                // replies.
                if (self.next_request != before) {
                    const last = &self.pending.items[self.pending.items.len - 1];
                    if (std.mem.eql(u8, last.verb, v.name)) last.reply = .prompt;
                }
                return;
            },
            .bad => |b| return self.say("{s}: {s}{s}", .{ v.name, b.why, b.what }),
        }
    };

    self.say("unknown command: {s}", .{text});
}
