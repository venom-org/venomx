//! Key handling of `venomx attach`: the binds from `keys.list`, a key event
//! through the boxes and the router, what a bind runs, and the key line.
//! Functions of `App`.

const std = @import("std");
const term = @import("venom-term");
const app_mod = @import("app.zig");
const keys = @import("../core/root.zig").keys;
const key_line = @import("key_line.zig");
const leader_overlay = @import("leader_overlay.zig");
const surface_keys = @import("../core/root.zig").surface_keys;
const minimized = @import("minimized.zig");
const float_geometry = @import("../core/root.zig").float_geometry;
const App = app_mod.App;
const KeyMap = app_mod.KeyMap;
const PaneView = app_mod.PaneView;
const pickers = @import("picker.zig");
const Picker = pickers.Picker;
const Value = std.json.Value;
const json = @import("proto").json;

/// The binds active for the focused pane.
pub fn active(self: *const App) keys.Active {
    return .{ .ctx = self, .f = whenActive };
}

/// Focus moved, so a pending sequence goes on with the new pane's binds,
/// or ends if the typed keys no longer lead anywhere.
pub fn refocusLeader(self: *App) !void {
    self.refocus_due = false;
    if (!self.keyboard.router.pending()) return;
    // The leader's map ends with the sequence: the next key is the pane's.
    const router = &self.keyboard.router;
    if (router.refocus(&self.keyboard.map.keymap, active(self)) and router.activeHow() == .once)
        router.reset();
    // The popup's rows can change without its level changing.
    self.dirty = true;
    self.syncPopup();
}

/// A `keys.list` result. An unreadable one keeps the previous binds.
pub fn applyKeys(self: *App, ok: Value) !void {
    var map = (try KeyMap.load(self.a, ok)) orelse return;
    errdefer map.deinit();
    if (!self.keyboard.mode_started and !self.keyboard.router.pending()) {
        self.keyboard.mode_started = true;
        startIn(self, map.start);
    }
    if (self.keyboard.next_map) |*old| old.deinit();
    self.keyboard.next_map = map;
    self.useNextKeymap();
}

/// A pending sequence points into the binds, so they change only outside it.
pub fn useNextKeymap(self: *App) void {
    if (self.keyboard.next_map == null or self.keyboard.router.pending()) return;
    self.keyboard.map.deinit();
    self.keyboard.map = self.keyboard.next_map.?;
    self.keyboard.next_map = null;
    self.dirty = true;
}

/// The popup's state after anything that can change the router. When the
/// popup goes away or shrinks the next render redraws everything: its edge
/// can have blanked half a wide glyph outside what it covered.
pub fn syncPopup(self: *App) void {
    const delay = self.keyboard.map.settings.menu_delay_ms;
    if (self.popup.sync(.of(&self.keyboard.router), delay, self.now())) self.dirty = true;
}

/// This frame's which-key menu. Allocates in `a` (an arena).
pub fn overlayModel(self: *const App, a: std.mem.Allocator) !leader_overlay.Model {
    return leader_overlay.model(
        a,
        &self.keyboard.router,
        &self.keyboard.map.keymap,
        active(self),
        self.keyboard.map.settings.leader,
    );
}

/// A key event, after the mouse and paste ones: the boxes on top, the
/// router, copy mode, then the focused pane.
pub fn keyEvent(self: *App, k: term.Input.Key) !void {
    if (k.action == .release) {
        for (self.keyboard.suppressed.items, 0..) |cp, i| if (cp == k.codepoint) {
            _ = self.keyboard.suppressed.swapRemove(i);
            return;
        };
    } else {
        // Holding a key repeats a bind of a kept-open map (resize), and
        // only that. A held motion key repeats in copy mode too.
        if (k.action == .repeat and !stayBinding(self, k) and !self.copying())
            for (self.keyboard.suppressed.items) |cp| if (cp == k.codepoint) return;
        // A host reporting all keys sends Shift (for `%`, or `Q`
        // after the leader) as its own event; it must not consume a
        // pending sequence or a prompt.
        if ((self.modal() != null or self.keyboard.router.pending()) and
            isModifierKey(k.codepoint)) return self.suppress(k.codepoint);
        if (self.modal()) |box| {
            try self.suppress(k.codepoint);
            return switch (box) {
                .rename => self.renameKey(k),
                .new_session => self.newSessionKey(k),
                .picker => pickers.key(self, k),
                .prompt => self.promptKey(k),
                .confirm => self.confirmKey(k),
                .session_close => self.sessionCloseKey(k),
            };
        }
        // `esc` closes a drawer drawn over the panes, before a kept-open
        // map's `esc` sees it.
        if (k.action == .press and
            App.isBareEscape(k) and
            !self.keyboard.router.pending() and
            !locked(self) and
            true) if (self.focus) |f| if (self.overlay(f)) |o| if (o.layer == .drawer and !self.pushing(o))
        {
            try self.suppress(k.codepoint);
            return self.showGlobal(o, false);
        };
        self.useNextKeymap();
        // Copy mode and a focused popup take their own keys: a kept-open
        // map (normal mode) ends, so its bare keys reach them.
        if ((self.copying() or popupFocused(self)) and
            !self.keyboard.router.pending() and
            self.keyboard.router.activeHow() == .stay and
            !std.mem.eql(u8, self.keyboard.router.activeMap(), keys.root))
        {
            self.keyboard.router.reset();
            self.dirty = true;
        }
        const ch = routerChord(self, k);
        // A focused popup waiting for a key gets this one, whatever the
        // screen binds; `esc` and the lock, unlock and quit keys don't go.
        if (k.action == .press and !isModifierKey(k.codepoint))
            if (capturing(self)) |info| switch (keys.captureKey(
                &self.keyboard.map.keymap,
                ch,
                active(self),
            )) {
                .take => {
                    info.capture = false;
                    self.dirty = true;
                    const p = self.focused() orelse return;
                    if (p.follow()) self.dirty = true;
                    return self.sendKey(p, k);
                },
                .cancel => {
                    info.capture = false;
                    self.dirty = true;
                },
                .screen => {},
            };
        const was_locked = locked(self);
        // A root key the focused app keeps (`keys.app.<id>.pass`) is its.
        var out: keys.Router.Outcome = if (appKeeps(self, ch))
            .pass
        else
            self.keyboard.router.feed(
                self.keyboard.map.settings,
                &self.keyboard.map.keymap,
                active(self),
                ch,
                self.now(),
            );
        if (was_locked and out == .cancelled) {
            // Locked, every key reaches the pane: the start of an unlock
            // sequence that did not finish goes to it, and this key starts
            // over (it may be an unlock key itself).
            if (self.focused()) |p|
                for (out.cancelled.slice()[0 .. out.cancelled.len - 1]) |c| try sendChord(
                    self,
                    p,
                    c,
                );
            self.dirty = true;
            out = self.keyboard.router.feed(
                self.keyboard.map.settings,
                &self.keyboard.map.keymap,
                active(self),
                ch,
                self.now(),
            );
        }
        if (out != .pass) {
            try self.suppress(k.codepoint);
            return keyOutcome(self, out);
        } else self.syncPopup();
    }

    const p = self.focused() orelse return;
    // `esc` dismisses a popup whose process has
    // exited (on_exit=keep). A running popup gets the key.
    if (k.action == .press and self.exitedPopup(p) and App.isBareEscape(k)) {
        try self.suppress(k.codepoint);
        return self.dismissPopup();
    }

    // Ctrl+Shift+C copies this screen's selection, as a
    // host terminal's own copy key does; it never reaches the pane.
    // With no selection it passes, as on a host with none.
    if (k.action == .press and isCopyChord(k) and p.hasSelection()) {
        try self.suppress(k.codepoint);
        return self.copy(p);
    }

    if (p.copy != null and k.action != .release) {
        try self.suppress(k.codepoint);
        if (isModifierKey(k.codepoint)) return;
        return self.copyKey(p, k);
    }

    // A Kitty host reporting all keys sends Ctrl or Shift
    // alone. It still reaches the pane but is not typing: the
    // selection and the scroll position stay, so Ctrl+Shift+C or
    // Shift+PageUp after it still finds them.
    if (k.action != .release and !isModifierKey(k.codepoint) and p.follow()) self.dirty = true;

    try self.sendKey(p, k);
}

/// A chord to the pane as a key press and release.
fn sendChord(self: *App, p: *PaneView, c: keys.Chord) !void {
    var key: term.Input.Key = .{
        .codepoint = c.cp,
        .text = null,
        .shifted = null,
        .base_layout = null,
        .mods = .{
            .ctrl = c.mods.ctrl,
            .alt = c.mods.alt,
            .shift = c.mods.shift,
            .super = c.mods.super,
        },
        .action = .press,
    };
    try self.sendKey(p, key);
    key.action = .release;
    try self.sendKey(p, key);
}

/// Ctrl+Shift+C, the Linux terminals' copy key.
pub fn isCopyChord(k: term.Input.Key) bool {
    if (!k.mods.ctrl or !k.mods.shift or k.mods.alt or k.mods.super) return false;
    return k.codepoint == 'c' or k.codepoint == 'C' or (if (k.shifted) |sh| sh == 'C' else false);
}

/// Kitty keyboard protocol modifier and lock keys (CSI u codes 57358-57360
/// and 57441-57454): reported alone by a host in report-all-keys mode.
pub fn isModifierKey(cp: u21) bool {
    return (cp >= 57358 and cp <= 57360) or (cp >= 57441 and cp <= 57454);
}

/// A picker's surface in `surface_keys`.
pub fn pickerSurface(kind: @FieldType(Picker, "kind")) []const u8 {
    return switch (kind) {
        .keys => "keys",
        .workspace => "workspaces",
        .session => "sessions",
        .minimized => "minimized",
    };
}

/// The action of key `k` in a surface's table (`surface_keys`).
pub fn surfaceAct(
    comptime Act: type,
    table: []const surface_keys.Entry(Act),
    k: term.Input.Key,
) ?Act {
    return surface_keys.find(
        Act,
        table,
        keys.fromKey(
            k.codepoint,
            .{
                .ctrl = k.mods.ctrl,
                .alt = k.mods.alt,
                .shift = k.mods.shift,
                .super = k.mods.super,
            },
            k.shifted,
            k.text,
        ),
    );
}

/// The chord the router gets. The pane still gets the key as it came.
pub fn routerChord(self: *const App, k: term.Input.Key) keys.Chord {
    return keys.chordOf(
        &self.keyboard.router,
        &self.keyboard.map.keymap,
        active(self),
        k.codepoint,
        .{ .ctrl = k.mods.ctrl, .alt = k.mods.alt, .shift = k.mods.shift, .super = k.mods.super },
        k.shifted,
        k.text,
        k.base_layout,
    );
}

/// A key that runs a bind of the kept-open map the screen is in (resize).
pub fn stayBinding(self: *const App, k: term.Input.Key) bool {
    if (self.keyboard.router.pending() or
        self.keyboard.router.activeHow() != .stay or
        std.mem.eql(u8, self.keyboard.router.activeMap(), keys.root)) return false;
    return self.keyboard.map.keymap.lookup(
        self.keyboard.router.activeMap(),
        &.{routerChord(self, k)},
        active(self),
    ) == .exact;
}

/// Whether the focused pane is a popup of this screen.
pub fn popupFocused(self: *const App) bool {
    const o = self.overlay(self.focus orelse return false) orelse return false;
    return o.layer == .popup;
}

/// The focused pane's info while it is a popup of this screen waiting for
/// a key (`keys.hint` `capture`), at the root with nothing pending.
pub fn capturing(self: *const App) ?*@import("shared_state.zig").PaneInfo {
    if (!popupFocused(self) or
        self.copying() or
        self.keyboard.router.pending() or
        locked(self)) return null;
    if (!std.mem.eql(u8, self.keyboard.router.activeMap(), keys.root)) return null;
    const p = self.focused() orelse return null;
    if (self.exitedPopup(p)) return null;
    const info = self.shared.pane(self.focus.?) orelse return null;
    return if (info.capture) info else null;
}

/// The focused pane's app (its `app` tag).
pub fn focusedApp(self: *const App) ?[]const u8 {
    const info = self.shared.pane(self.focus orelse return null) orelse return null;
    return info.tags.get("app");
}

/// Whether `ch`, typed with no sequence pending in `root`, is a root key
/// the focused app keeps (`keys.app.<id>.pass`).
pub fn appKeeps(self: *const App, ch: keys.Chord) bool {
    if (self.keyboard.router.pending() or
        !std.mem.eql(u8, self.keyboard.router.activeMap(), keys.root)) return false;
    const x = keys.appKeys(
        self.keyboard.map.apps,
        focusedApp(self) orelse return false,
    ) orelse return false;
    return x.passes(ch);
}

/// Whether `b` is a root bind the focused app keeps: not listed.
fn keptBind(self: *const App, b: *const keys.Bind) bool {
    if (!std.mem.eql(u8, b.map, keys.root)) return false;
    const x = keys.appKeys(
        self.keyboard.map.apps,
        focusedApp(self) orelse return false,
    ) orelse return false;
    return x.passes(b.seq.keys[0]);
}

/// Binds apply while the focused pane has all of their `when` tags.
pub fn whenActive(
    ctx: *const anyopaque,
    when: []const @import("term_chrome").tags.Tag,
) bool {
    const self: *const App = @ptrCast(@alignCast(ctx));
    if (when.len == 0) return true;
    const f = self.focus orelse return false;
    const info = self.shared.pane(f) orelse return false;
    return info.tags.matches(when);
}

/// In lock mode: every key goes to the pane but the unlock binds.
pub fn locked(self: *const App) bool {
    return self.keyboard.router.activeHow() == .pass;
}

pub fn endLeader(self: *App) void {
    if (self.keyboard.router.pending()) {
        // A `once` map ends; a sequence ends where it was typed.
        var buf: [32]u8 = undefined;
        const map = self.keyboard.router.activeMap();
        @memcpy(buf[0..map.len], map);
        if (self.keyboard.router.activeHow() == .once)
            self.keyboard.router.reset()
        else
            self.keyboard.router.enter(buf[0..map.len], self.keyboard.router.activeHow());
    }
    self.syncPopup();
}

pub fn leaderPending(self: *const App) bool {
    return self.keyboard.router.pending();
}

pub fn keyOutcome(self: *App, out: keys.Router.Outcome) !void {
    self.dirty = true;
    switch (out) {
        .pass, .partial, .map => self.syncPopup(),
        // The bind lives in the keymap, not the router.
        .run => |b| {
            self.syncPopup();
            return self.runBind(b);
        },
        // Cancelled; the key is swallowed and needs no message. `esc`
        // clears the selection from any level.
        .cancelled => |seq| {
            self.syncPopup();
            if (seq.keys[seq.len - 1].eql(keys.esc_key)) if (self.focused()) |p| {
                p.selection = null;
            };
        },
    }
}

/// Run a bind from the keymap: a registered one's ticket is bound to its
/// registrant.
pub fn runBind(self: *App, b: *const keys.Bind) !void {
    self.bind_table = if (b.source == .registered) b.owner else null;
    defer self.bind_table = null;
    return self.runTarget(b.target);
}

/// The popup shown on this screen that a `pane.popup` bind with `args`
/// opens: the same float preset and scope (global, or this screen's).
fn shownPopup(self: *App, args: ?Value) ?*app_mod.Overlay {
    const preset = json.str(args, "preset") orelse return null;
    const global = std.mem.eql(u8, json.str(args, "scope") orelse "", "global");
    for (self.overlays.list.items) |*x| {
        if (x.layer != .popup or x.global != global or !self.visibleNow(x.pane)) continue;
        if (std.mem.eql(u8, x.preset orelse continue, preset)) return x;
    }
    return null;
}

/// Gives the focus of a popup to the tiled pane it took it from.
fn focusUnderPopup(self: *App) !void {
    const o = self.overlay(self.focus orelse return) orelse return;
    const back = if (o.layer == .popup) o.back orelse return else return;
    if (!self.visibleNow(back)) return;
    if (self.overlay(back)) |x| if (x.layer != .float) return;
    try self.setFocus(back);
}

/// The palette and the launchpad take each other's place: opening one with
/// `args` closes the other, so both are about the pane under them.
fn replacePicker(self: *App, args: ?Value) !void {
    const o = self.overlay(self.focus orelse return) orelse return;
    const shown = o.preset orelse return;
    const opens = json.str(args, "preset") orelse return;
    if (o.layer != .popup or o.global or !isPicker(shown) or !isPicker(opens)) return;
    try self.request("pane.kill", .{ .pane = o.pane, .remove = true });
    try focusUnderPopup(self);
}

fn isPicker(preset: []const u8) bool {
    return std.mem.eql(u8, preset, keys.Local.open_palette.shortcut().?.popup) or
        std.mem.eql(u8, preset, keys.Local.open_launchpad.shortcut().?.popup);
}

/// `screen.run` for this screen: another program asks it to run an action
/// by name, as if its key were pressed. A popup with the focus (the
/// launchpad, say) hands it to the pane it took the focus from, so the
/// action lands where the human was.
pub fn screenRun(self: *App, data: Value) !void {
    const mine = self.screen_id orelse return;
    if (!std.mem.eql(u8, mine, json.str(data, "screen") orelse return)) return;
    const name = json.str(data, "command") orelse return error.BadEvent;
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const args: ?Value = if (json.str(data, "args")) |text|
        std.json.parseFromSliceLeaky(Value, arena.allocator(), text, .{}) catch
            return error.BadEvent
    else
        null;
    const d: keys.Target.Do = .{ .name = name, .args = args };
    if (keys.commandOf(d) == null) return self.say("{s}: unknown action", .{name});
    try focusUnderPopup(self);
    return runTarget(self, .{ .do = d });
}

/// Runs what the bind that `s` describes runs: the one of the keys as they
/// are, else (the user unbound it) the built-in one.
pub fn runShortcut(self: *App, s: keys.Shortcut) !void {
    for (self.keyboard.map.keymap.binds) |b| if (s.is(b)) return runTarget(self, b.target);
    for (keys.builtinList()) |*b| if (s.is(b)) return runTarget(self, b.target);
}

pub fn runTarget(self: *App, target: keys.Target) !void {
    self.dirty = true;
    switch (target) {
        .do => |d| {
            if (keys.commandOf(d)) |c| {
                if (c == .verb and c.verb == .pane_to_workspace)
                    if (d.args) |args| return paneToWorkspace(self, args);
                if (c == .verb and c.verb == .workspace_here)
                    if (d.args) |args| return workspaceHere(self, args);
                if (c == .verb and c.verb == .restore_pane) if (d.args) |args|
                    return minimized.restore(self, json.str(args, "pane") orelse
                        return self.say("restore-pane: args.pane is a pane", .{}));
                return self.run(c);
            }
            if (!d.isVerb()) return self.say("{s}: unknown action", .{d.name});
            // A popup bind toggles: pressed again while its popup shows
            // on this screen, it closes it.
            if (std.mem.eql(u8, d.name, "pane.popup")) {
                if (shownPopup(self, d.args)) |o| return self.request(
                    "pane.kill",
                    .{ .pane = o.pane, .remove = true },
                );
                try replacePicker(self, d.args);
            }
            var arena = std.heap.ArenaAllocator.init(self.a);
            defer arena.deinit();
            self.needs_ticket = false;
            const params = (try self.substitute(
                arena.allocator(),
                d.args orelse .{ .object = .empty },
            )) orelse return;
            const name = try self.internVerb(d.name);
            const bytes = try std.json.Stringify.valueAlloc(self.a, params, .{});
            // A pane.popup bind mints and uses a ticket itself.
            if (self.needs_ticket or std.mem.eql(u8, d.name, "pane.popup")) {
                errdefer self.a.free(bytes);
                return self.requestTicket(.{ .verb = .{ .name = name, .params = bytes } });
            }
            try self.queueRequest(name, .none, bytes);
        },
        .exec => |argv| {
            var arena = std.heap.ArenaAllocator.init(self.a);
            defer arena.deinit();
            // Whole elements only; anything else stays literal.
            var f = self.fill();
            const filled_argv = (try f.argv(
                arena.allocator(),
                argv,
            )) orelse return self.missing(f.missing.?);
            const out = try self.a.alloc([]u8, filled_argv.len);
            var filled: usize = 0;
            errdefer {
                for (out[0..filled]) |x| self.a.free(x);
                self.a.free(out);
            }
            for (filled_argv, out) |arg, *dst| {
                dst.* = try self.a.dupe(u8, arg);
                filled += 1;
            }
            const ticket = f.ticket;
            if (ticket) return self.requestTicket(.{ .exec = out });
            try self.execs.append(self.a, .{ .argv = out });
        },
        .map => |m| {
            self.keyboard.router.enter(m.name, m.how);
            self.syncPopup();
        },
        // Run from the keys picker: nothing to do outside the router.
        .send, .unbind => {},
    }
}

/// `pane-to-workspace` with `args.workspace` (a number, or its text):
/// `pane.move` of the focused pane to that workspace of its session.
/// Followed (`followMove`), the screen shows that workspace once the move
/// succeeds, the pane focused.
fn paneToWorkspace(self: *App, args: Value) anyerror!void {
    var buf: [24]u8 = undefined;
    const n = try workspaceArg(&buf, args) orelse return self.say(
        "pane-to-workspace: args.workspace is a number",
        .{},
    );
    const follow = followMove(self.follow_move, args) orelse return self.say(
        "pane-to-workspace: args.follow is true or false",
        .{},
    );
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    var o: std.json.ObjectMap = .empty;
    try o.put(arena.allocator(), "pane", .{ .string = "{pane}" });
    try o.put(arena.allocator(), "workspace", .{ .string = n });
    const before = self.next_request;
    try runTarget(
        self,
        .{ .do = .{ .name = keys.Verb.pane_to_workspace.wire(), .args = .{ .object = o } } },
    );
    // Its reply says where the pane went.
    if (follow and self.next_request != before) {
        const last = &self.pending.items[self.pending.items.len - 1];
        if (std.mem.eql(u8, last.verb, keys.Verb.pane_to_workspace.wire())) last.reply = .follow;
    }
}

/// Whether a `pane-to-workspace` move takes the screen with it: the bind's
/// `args.follow`, else `screens.follow_move` (`config`). Null when
/// `args.follow` is not a bool.
pub fn followMove(config: bool, args: Value) ?bool {
    const v = json.get(args, "follow") orelse return config;
    return if (v == .bool) v.bool else null;
}

/// `workspace-here` with `args.workspace` (a number, or its text):
/// `screen.show` of that workspace on this screen. With
/// `screens.same_workspace` swap, a screen showing it takes this one's.
fn workspaceHere(self: *App, args: Value) anyerror!void {
    var buf: [24]u8 = undefined;
    const n = try workspaceArg(&buf, args) orelse return self.say(
        "workspace-here: args.workspace is a number",
        .{},
    );
    const mine = self.screen_id orelse return self.needSession("workspace-here");
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    var o: std.json.ObjectMap = .empty;
    try o.put(arena.allocator(), "screen", .{ .string = mine });
    try o.put(arena.allocator(), "workspace", .{ .string = n });
    return runTarget(
        self,
        .{ .do = .{ .name = keys.Verb.workspace_here.wire(), .args = .{ .object = o } } },
    );
}

/// `toggle-left-drawer` / `toggle-right-drawer`: open or close the
/// session's drawer on that side on this screen; opened it takes the
/// focus, closed the focus goes back. With no drawer there, this screen's
/// shell starts in one, opened here, where the focused pane's program is.
/// A drawer that is there is only toggled, never replaced.
pub fn toggleDrawer(self: *App, slot: float_geometry.Slot) anyerror!void {
    const l: keys.Local = if (slot == .left) .toggle_left_drawer else .toggle_right_drawer;
    if (self.target != .session) return self.needSession(keys.commandName(.{ .local = l }));
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const x = arena.allocator();
    var o: std.json.ObjectMap = .empty;
    try o.put(x, "session", .{ .string = self.target.session });
    try o.put(x, "slot", .{ .string = @tagName(slot) });
    try o.put(x, "ticket", .{ .string = keys.ticket });
    if (self.sessionDrawer(slot) != null)
        return runTarget(self, .{ .do = .{ .name = "drawer.toggle", .args = .{ .object = o } } });

    // Until the first press's drawer shows, a second would replace it.
    if (startingDrawer(self)) return;
    var argv: std.json.Array = .init(x);
    try argv.append(.{ .string = self.shell });
    try o.put(x, "argv", .{ .array = argv });
    try o.put(x, "cwd_from", .{ .string = "{pane?}" });
    try o.put(x, "on_exit", .{ .string = "remove" });
    try o.put(x, "restore", .{ .string = "relaunch" });
    return runTarget(self, .{ .do = .{ .name = "drawer.set", .args = .{ .object = o } } });
}

/// Whether a `drawer.set` from this screen waits for its ticket or reply.
fn startingDrawer(self: *const App) bool {
    for (self.deferred.items) |d| if (d.target == .verb and
        std.mem.eql(u8, d.target.verb.name, "drawer.set")) return true;
    for (self.pending.items) |p| if (std.mem.eql(u8, p.verb, "drawer.set")) return true;
    return false;
}

/// `args.workspace` as text: a number is printed into `buf`.
fn workspaceArg(buf: []u8, args: Value) !?[]const u8 {
    const v = json.get(args, "workspace") orelse return null;
    return switch (v) {
        .integer => |i| try std.fmt.bufPrint(buf, "{d}", .{i}),
        .string => |x| x,
        else => null,
    };
}

/// `alt+/`: every bind active for the focused pane, after precedence, of
/// every map a key can reach (`main` only with a leader or a bind into
/// it): `map › level › label`.
pub fn openKeysPicker(self: *App) !void {
    var arena = std.heap.ArenaAllocator.init(self.a);
    defer arena.deinit();
    const ar = arena.allocator();
    const km = &self.keyboard.map.keymap;
    const maps = try keys.reachableMaps(
        ar,
        km,
        self.keyboard.map.start,
        self.keyboard.router.activeMap(),
    );
    var rows: std.ArrayList(KeyRow) = .empty;
    for (km.binds) |b| {
        if (!whenActive(self, b.when) or b.target == .send or keptBind(self, b)) continue;
        if (!keys.hasMap(maps, b.map)) continue;
        var label: std.ArrayList(u8) = .empty;
        // `main` is the leader's map, the one the keys are typed after.
        if (!std.mem.eql(u8, b.map, keys.root) and !std.mem.eql(u8, b.map, keys.main))
            try label.print(ar, "{s} › ", .{b.map});
        for (try km.path(
            ar,
            b.map,
            b.seq.slice()[0 .. b.seq.len - 1],
        )) |part| try label.print(ar, "{s} › ", .{part});
        try label.appendSlice(ar, b.text());
        try rows.append(ar, .{ .bind = b, .keys = try b.seq.text(ar), .label = label.items });
    }

    var picker: Picker = .{ .kind = .keys };
    errdefer picker.deinit(self.a);
    for (try foldKeyRows(ar, rows.items)) |r| {
        try picker.add(self.a, r.keys, "{s}", .{r.label});
        const item = &picker.items.items[picker.items.items.len - 1];
        item.kind = try self.a.dupe(u8, r.bind.map);
        item.folds = r.folds;
        if (r.folds == 0) item.seq = r.bind.seq;
        if (r.fold) |f| item.fold = picker.items.items.len - 1 - f;
    }

    // The focused app's own keys: listed, not run (no map).
    for (try focusedHints(self, ar)) |h| try picker.add(
        self.a,
        h.key,
        "{s} › {s}",
        .{ focusedApp(self) orelse "app", h.label },
    );

    // venomx's own surfaces' keys (copy mode, the prompt, the pickers):
    // listed, not run; one row per label.
    for (surface_keys.surfaces) |sk| for (try key_line.surfaceHints(
        ar,
        sk.keys,
        true,
    )) |h| try picker.add(
        self.a,
        h.keys,
        "{s} › {s}",
        .{ sk.name, h.label },
    );

    try pickers.set(self, picker);
}

/// One row of the every-key list: a bind, its keys and its label (the
/// path and the bind's label). A fold row (`folds` > 0) stands for the
/// `folds` rows after it; `fold` is how many rows back a member's is.
pub const KeyRow = struct {
    bind: *const keys.Bind,
    keys: []const u8,
    label: []const u8,
    folds: usize = 0,
    fold: ?usize = null,
};

/// The every-key rows with binds of one map and one label folded the way
/// the key line folds them: one row (`alt+1-9 workspace n`) followed by
/// every bind it stands for, aliases too (`alt+!` beside `alt+shift+1`),
/// which give no keys to the fold row. Order follows each group's first
/// bind. Allocates in `a` (an arena).
pub fn foldKeyRows(a: std.mem.Allocator, rows: []const KeyRow) ![]const KeyRow {
    var out: std.ArrayList(KeyRow) = .empty;
    const done = try a.alloc(bool, rows.len);
    @memset(done, false);
    for (rows, 0..) |r, i| {
        if (done[i]) continue;
        var group: std.ArrayList(KeyRow) = .empty;
        for (rows[i..], i..) |x, j| if (!done[j] and
            std.mem.eql(u8, x.bind.map, r.bind.map) and
            std.mem.eql(u8, x.label, r.label))
        {
            done[j] = true;
            try group.append(a, x);
        };
        if (group.items.len == 1) {
            try out.append(a, r);
            continue;
        }
        // The keys of the binds that are not aliases: the last chord of
        // each, after the chords they share (`alt+w 1-9`).
        var lasts: std.ArrayList(u8) = .empty;
        var prefix: ?[]const u8 = null;
        var shared = true;
        for (group.items, 0..) |x, k| {
            const alias = for (group.items[0..k]) |y| {
                if (y.bind.target.eql(x.bind.target)) break true;
            } else false;
            if (alias) continue;
            const cut = std.mem.lastIndexOfScalar(u8, x.keys, ' ');
            const head = if (cut) |c| x.keys[0..c] else "";
            if (prefix) |p| shared = shared and std.mem.eql(u8, p, head) else prefix = head;
            if (lasts.items.len > 0) try lasts.append(a, ' ');
            try lasts.appendSlice(a, if (cut) |c| x.keys[c + 1 ..] else x.keys);
        }
        const folded = key_line.digitRun(try key_line.compactKeys(a, lasts.items));
        const text = if (!shared) blk: {
            var all: std.ArrayList(u8) = .empty;
            for (group.items, 0..) |x, k| {
                if (k > 0) try all.append(a, ' ');
                try all.appendSlice(a, x.keys);
            }
            break :blk all.items;
        } else if (prefix.?.len > 0) try std.fmt.allocPrint(
            a,
            "{s} {s}",
            .{ prefix.?, folded },
        ) else folded;
        try out.append(
            a,
            .{ .bind = r.bind, .keys = text, .label = r.label, .folds = group.items.len },
        );
        for (group.items, 1..) |x, k| {
            var member = x;
            member.fold = k;
            try out.append(a, member);
        }
    }

    return out.items;
}

/// The focused pane's hints: its app's own, then the user's for its app.
/// Allocates in `a` (an arena).
pub fn focusedHints(self: *const App, a: std.mem.Allocator) ![]const keys.AppHint {
    const info = self.shared.pane(self.focus orelse return &.{}) orelse return &.{};
    const app = info.tags.get("app");
    const config: []const keys.AppHint = if (app) |x|
        (if (keys.appKeys(self.keyboard.map.apps, x)) |c| c.hints else &.{})
    else
        &.{};
    return key_line.mergeHints(a, info.hints, config);
}

/// What the screen has open that needs the key line (`key_line.needed`).
pub fn keyLineNeeds(self: *const App) key_line.Needs {
    var n: key_line.Needs = .{
        .map = !std.mem.eql(u8, self.keyboard.router.activeMap(), keys.root) or
            self.keyboard.router.pending(),
        .surface = self.popup.visible() or self.modal() != null,
    };
    if (self.focused()) |p| {
        if (p.copy) |st| {
            n.copy = true;
            n.searching = st.searchLine() != null;
        }
        if (self.overlay(p.stream.pane)) |o| n.popup = o.layer == .popup;
    }
    if (self.focus) |f| if (self.shared.pane(f)) |info| {
        n.hints = info.hints.len > 0;
        const apps = self.keyboard.map.apps;
        if (!n.hints) if (info.tags.get("app")) |x| if (keys.appKeys(apps, x)) |c| {
            n.hints = c.hints.len > 0;
        };
    };
    return n;
}

/// The keys picker's choice: run the bind of `map` reached by `seq`.
pub fn runPicked(self: *App, map: []const u8, seq: keys.Sequence) !void {
    if (map.len == 0) return;
    switch (self.keyboard.map.keymap.lookup(map, seq.slice(), active(self))) {
        .exact => |b| return self.runBind(b),
        else => {},
    }
}

/// What the key line shows now, from the screen's state.
pub fn keyLine(self: *App, a: std.mem.Allocator) !key_line.Line {
    const km = &self.keyboard.map.keymap;
    if (locked(self)) {
        var unlocks: std.ArrayList([]const u8) = .empty;
        for (km.binds) |b| if (std.mem.eql(u8, b.map, self.keyboard.router.activeMap()) and
            whenActive(self, b.when)) try unlocks.append(a, try b.seq.text(a));
        return key_line.lockLine(a, unlocks.items);
    }

    if (self.rename) |r| return .{
        .name = r.title(),
        .hints = try key_line.surfaceHints(a, surface_keys.surface("rename").?.keys, false),
    };
    if (self.new_session_box) |*box| {
        // While the cwd line's directory list is open, its keys come first.
        const name = if (box.listOpen()) "new session cwd list" else "new session";
        return .{
            .name = "new session",
            .hints = try key_line.surfaceHints(a, surface_keys.surface(name).?.keys, false),
        };
    }

    var state: key_line.State = .{
        .mode = if (normalMode(self)) .normal else .insert,
        .leader = if (self.keyboard.map.settings.leader) |l| try keys.chordText(a, l) else null,
        .narrow = self.cols < key_line.narrow_cols,
    };

    if (self.picker == null and self.prompt.line == null)
        if (try self.confirmLine(a)) |line| return line;
    if (self.picker) |picker| {
        state.surface = .picker;
        state.picker = pickerSurface(picker.kind);
    } else if (self.prompt.line != null) {
        state.surface = .prompt;
    } else if (self.resizing()) {
        state.surface = .resize;
        state.map = try km.next(a, keys.resize_map, &.{}, active(self));
    } else if (self.keyboard.router.pending()) {
        // The which-key box lists the keys: the line says only where it is.
        if (self.popup.visible())
            return key_line.pathLine(
                a,
                try leader_overlay.pathTitle(
                    a,
                    &self.keyboard.router,
                    km,
                    self.keyboard.map.settings.leader,
                ),
            );
        state.surface = .leader;
        state.leader_rows = try self.keyboard.router.next(a, km, active(self));
    } else if (self.copying()) {
        state.surface = .copy;
    } else {
        const p = self.focused();
        if (p != null and self.exitedPopup(p.?)) {
            const hints = try a.dupe(key_line.Hint, &.{.{ .keys = "esc", .label = "close" }});
            return .{ .name = self.popupName(p.?) orelse "popup", .hints = hints };
        }
        if (p != null and capturing(self) != null) {
            const hints = try a.dupe(
                key_line.Hint,
                &.{
                    .{ .keys = "press a key", .label = "" },
                    .{ .keys = "esc", .label = "cancels" },
                },
            );
            return .{ .name = self.popupName(p.?) orelse "popup", .hints = hints };
        }
        // A focused popup takes its own keys: the line names it and lists
        // only the keys its program named, never the root keys behind it.
        if (p) |x| if (state.mode == .insert) if (self.popupName(
            x,
        )) |name| return key_line.popupLine(
            a,
            name,
            try focusedHints(self, a),
            state.narrow,
        );
        if (state.mode == .normal)
            state.map = try km.next(a, self.keyboard.router.activeMap(), &.{}, active(self));
        state.root = try notKept(self, a, try km.next(a, keys.root, &.{}, active(self)));
        if (state.mode == .insert) {
            state.app = focusedApp(self);
            state.app_hints = try focusedHints(self, a);
        }
    }

    var line = try key_line.build(a, state);
    if (line.name == null) if (self.focused()) |p| if (self.popupName(p)) |name| {
        line.name = name;
    };

    return line;
}

/// `rows` of `root` but the keys the focused app keeps. Allocates in `a`.
fn notKept(self: *const App, a: std.mem.Allocator, rows: []const keys.Next) ![]const keys.Next {
    var out: std.ArrayList(keys.Next) = .empty;
    for (rows) |r| if (!appKeeps(self, r.key)) try out.append(a, r);
    return out.items;
}

/// Normal mode: `main` kept open.
pub fn normalMode(self: *const App) bool {
    return self.keyboard.router.activeHow() == .stay and
        std.mem.eql(u8, self.keyboard.router.activeMap(), keys.main);
}

/// The key mode a session switch carries to the next screen.
pub fn keyMode(self: *const App) keys.StartMode {
    return if (normalMode(self)) .normal else .insert;
}

/// `keys.start`: `root` leaves every map; another map stays open.
pub fn startIn(self: *App, map: []const u8) void {
    if (std.mem.eql(u8, map, keys.root))
        self.keyboard.router.reset()
    else
        self.keyboard.router.enter(map, .stay);
    self.syncPopup();
}

/// Normal mode keeps `main` open; insert leaves every map.
pub fn setKeyMode(self: *App, m: keys.StartMode) void {
    switch (m) {
        .normal => self.keyboard.router.enter(keys.main, .stay),
        .insert => self.keyboard.router.reset(),
    }
    self.syncPopup();
}

/// Whether the mode chip reads `COPY`: copy mode is on and no leader or
/// lock state takes the chip.
pub fn copyChip(self: *const App) bool {
    if (!self.copying()) return false;
    return std.mem.eql(u8, self.keyboard.router.activeMap(), keys.root) and
        !self.keyboard.router.pending();
}

/// In the `resize` map: resize mode.
pub fn resizing(self: *const App) bool {
    return std.mem.eql(u8, self.keyboard.router.activeMap(), keys.resize_map) and
        !self.keyboard.router.pending();
}

/// `lock`, `insert` and `normal-mode`: enter the map.
pub fn switchKeyMode(self: *App, l: keys.Local) void {
    switch (l) {
        .lock => self.keyboard.router.enter(keys.lock_map, .pass),
        .insert => self.keyboard.router.reset(),
        .normal_mode => self.keyboard.router.enter(keys.main, .stay),
        else => unreachable,
    }
    self.syncPopup();
}

/// The mode chip's text: `LOCKED`, `RESIZE`, `LEADER` while keys are
/// pending, `NORMAL` in normal mode, another kept-open map's name, else
/// empty: the root map draws no chip.
pub fn modeText(self: *const App, a: std.mem.Allocator) ![]const u8 {
    if (locked(self)) return "LOCKED";
    if (self.keyboard.router.pending()) return "LEADER";
    if (resizing(self)) return "RESIZE";
    if (normalMode(self)) return "NORMAL";
    const map = self.keyboard.router.activeMap();
    if (!std.mem.eql(u8, map, keys.root)) {
        const out = try a.dupe(u8, map);
        for (out) |*ch| ch.* = std.ascii.toUpper(ch.*);
        return out;
    }
    return "";
}
