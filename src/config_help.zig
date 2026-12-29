//! One line about every config key, for `config schema` (its
//! `description`) and so for the settings popup, which shows the selected
//! key's line under it. The restart-only keys carry their line with their
//! restart policy (`server/lifecycle.zig`, `config.zig`).

const cfg = @import("cfg");

pub const descriptions = [_]cfg.FieldPolicy{
    .{
        .key = "grants.unknown",
        .description = "What a caller with no token may do while isolation is on.",
    },
    .{
        .key = "grants.interactive",
        .description = "What a pane opened with no grants may do while isolation is on; " ++
            "{session} is its own session.",
    },
    .{ .key = "grants.max_token_ttl", .description = "The longest a token lives, in seconds." },

    .{
        .key = "pane_stream.raw_clipboard",
        .description = "Whether a pane's clipboard writes reach your terminal in raw mode.",
    },
    .{
        .key = "pane_stream.ring_bytes",
        .description = "How much of each pane's output is kept for screens that catch up, in " ++
            "bytes.",
    },
    .{
        .key = "pane_stream.client_backlog_bytes",
        .description = "How far a slow screen may fall behind a pane, in bytes; no more than " ++
            "ring_bytes.",
    },
    .{
        .key = "pane_stream.size_policy",
        .description = "The size of a pane shown at several sizes: the screen that typed in it " ++
            "last, the smallest, or fixed_size.",
    },
    .{
        .key = "pane_stream.fixed_size.cols",
        .description = "The columns of every pane under the fixed size policy.",
    },
    .{
        .key = "pane_stream.fixed_size.rows",
        .description = "The rows of every pane under the fixed size policy.",
    },
    .{
        .key = "pane_stream.latest_hold_ms",
        .description = "How long a screen that typed keeps its size before another screen's " ++
            "takes over, in ms.",
    },
    .{
        .key = "pane_stream.resize_coalesce_ms",
        .description = "Resizes closer together than this are applied as one, in ms.",
    },
    .{
        .key = "pane_stream.max_history_rows",
        .description = "The scrollback each new pane keeps at least, in rows; a full " ++
            "pane holds up to about a tenth plus two pages more.",
    },

    .{ .key = "log.level", .description = "The lowest level any log sink records." },
    .{ .key = "log.stderr_level", .description = "The lowest level written to standard error." },
    .{
        .key = "log.stderr_format",
        .description = "How standard error lines are written: text or JSON.",
    },
    .{ .key = "log.file_format", .description = "How log file lines are written: text or JSON." },

    .{
        .key = "recovery.enabled",
        .description = "Write checkpoints of the sessions, to restore after the server stops.",
    },
    .{
        .key = "recovery.auto",
        .description = "Restore the last checkpoint when an empty server starts.",
    },
    .{ .key = "recovery.interval_ms", .description = "How often a checkpoint is written, in ms." },
    .{ .key = "recovery.max_checkpoints", .description = "How many checkpoints are kept." },
    .{
        .key = "recovery.max_checkpoint_bytes",
        .description = "The largest checkpoint written, in bytes.",
    },
    .{
        .key = "recovery.max_age_seconds",
        .description = "How long a checkpoint is kept, in seconds.",
    },
    .{
        .key = "recovery.terminal_text",
        .description = "Whether a checkpoint keeps the text on each pane's screen: off or plain.",
    },
    .{
        .key = "recovery.text_max_rows",
        .description = "The most rows of text a checkpoint keeps per pane.",
    },
    .{
        .key = "recovery.text_max_bytes",
        .description = "The most bytes of text a checkpoint keeps per pane.",
    },
    .{
        .key = "recovery.text_max_age_seconds",
        .description = "How long saved screen text is kept, in seconds.",
    },
    .{
        .key = "recovery.env_keep",
        .description = "Environment entries a restored pane keeps when it is started again.",
    },

    .{ .key = "run.max_active", .description = "How many `venomx run` commands may run at once." },
    .{ .key = "run.retain_count", .description = "How many finished runs are kept." },
    .{ .key = "run.retain_ms", .description = "How long a finished run is kept, in ms." },
    .{
        .key = "run.retain_bytes",
        .description = "How much output of the finished runs is kept, in bytes.",
    },

    .{
        .key = "attach.on_session_end",
        .description = "What a screen does when its session ends: exit, or go to the most " ++
            "recent other session (next).",
    },
    .{
        .key = "attach.host_title",
        .description = "Set the host terminal's title to the focused pane's title.",
    },

    .{ .key = "status.position", .description = "Where the status line sits: top, bottom or off." },
    .{
        .key = "status.left",
        .description = "The segments on the left of the status line, in order.",
    },
    .{
        .key = "status.center",
        .description = "The segments in the middle of the status line, in order.",
    },
    .{
        .key = "status.right",
        .description = "The segments on the right of the status line, in order.",
    },
    .{
        .key = "status.unlisted",
        .description = "Whether segments no side lists still show: show or hide.",
    },
    .{
        .key = "status.segments",
        .description = "Your own segments, and changes to the built-in ones (format, show, " ++
            "priority).",
    },
    .{
        .key = "status.keys_line",
        .description = "Show the key line at the bottom: the keys that work for the focused pane.",
    },
    .{
        .key = "status.app_glyphs",
        .description = "The glyph before each pane in the top line, by the app in it: off, " ++
            "unicode (plain symbols) or nerd (needs a Nerd Font).",
    },
    .{
        .key = "status.hide",
        .description = "Removed: a status.segments entry with show false replaces it.",
    },
    .{
        .key = "status.priority",
        .description = "Removed: a status.segments entry with a priority replaces it.",
    },

    .{
        .key = "attention.sticky",
        .description = "Keep a pane's attention until it is cleared on purpose; off, focusing " ++
            "the pane clears it.",
    },
    .{
        .key = "attention.from_bell",
        .description = "A bell, or an agent that says it is blocked, marks its pane for attention.",
    },

    .{
        .key = "keys.mod",
        .description = "The modifiers `mod` means in key binds: alt, ctrl+alt or super.",
    },
    .{
        .key = "keys.leader",
        .description = "A key that opens the main map for one bind; pressed twice, it reaches " ++
            "the pane. None by default.",
    },
    .{
        .key = "keys.menu_delay_ms",
        .description = "How long after a key the which-key menu appears, in ms; 0 shows it at " ++
            "once.",
    },
    .{
        .key = "keys.timeout_ms",
        .description = "How long a key sequence waits for its next key, in ms; 0 waits forever.",
    },
    .{
        .key = "keys.start",
        .description = "The map a screen starts in: root, or a map it keeps open until esc.",
    },
    .{
        .key = "keys.root",
        .description = "Binds that work everywhere, by key: an action, a verb, a map, or false " ++
            "to unbind.",
    },
    .{ .key = "keys.main", .description = "The binds the leader opens, by key." },
    .{
        .key = "keys.maps",
        .description = "Named maps a bind enters with `map <name>`: resize, lock and your own.",
    },
    .{
        .key = "keys.labels",
        .description = "Names for levels of keys in a map, shown in the which-key menu.",
    },
    .{
        .key = "keys.app",
        .description = "Per program, by app id: the root binds it keeps (pass) and its own keys " ++
            "(hints).",
    },

    .{
        .key = "floats.default.width",
        .description = "A float's width: cells (80) or a percent of the workspace area (60%).",
    },
    .{
        .key = "floats.default.height",
        .description = "A float's height: cells (24) or a percent of the workspace area (60%).",
    },
    .{
        .key = "floats.default.anchor",
        .description = "Where a float sits: center, an edge or a corner.",
    },
    .{
        .key = "floats.default.x",
        .description = "Columns a float moves right from its anchor; negative moves left.",
    },
    .{
        .key = "floats.default.y",
        .description = "Rows a float moves down from its anchor; negative moves up.",
    },
    .{
        .key = "floats.default.min_cols",
        .description = "Below this many columns a float fills the workspace.",
    },
    .{
        .key = "floats.default.min_rows",
        .description = "Below this many rows a float fills the workspace.",
    },
    .{
        .key = "floats.default.full_below",
        .description = "Under this many columns a float fills the workspace, whatever its size; " ++
            "0: never.",
    },
    .{
        .key = "floats.default.border",
        .description = "A float's border: none, single, rounded or heavy.",
    },
    .{
        .key = "floats.default.title",
        .description = "A float's title; none shows its pane's own.",
    },
    .{
        .key = "floats.drawers.left_width",
        .description = "The left drawer's width when it is set without one, as a percent of " ++
            "the screen's width (30%).",
    },
    .{
        .key = "floats.drawers.right_width",
        .description = "The right drawer's width when it is set without one, as a percent of " ++
            "the screen's width (30%).",
    },
    .{
        .key = "floats.presets",
        .description = "Named float geometries, by <namespace>.<name>; yours win field by field " ++
            "over a program's.",
    },

    .{
        .key = "layout.frames",
        .description = "How tiles' frames are drawn: thin (a fine line on the frame's outer edge, " ++
            "so gaps look their size) or lines (box-drawing lines).",
    },
    .{
        .key = "layout.gaps.enabled",
        .description = "Frame the tiles, with gaps between and around them; off, panes lie " ++
            "edge to edge, parted by single lines, and the gap sizes below are kept.",
    },
    .{
        .key = "layout.gaps.inner.rows",
        .minimum = 0,
        .maximum = 16,
        .description = "Empty rows between tiles stacked on each other, 0 to 16. With 0 the two frames share one line.",
    },
    .{
        .key = "layout.gaps.inner.cols",
        .minimum = 0,
        .maximum = 16,
        .description = "Empty columns between tiles side by side, 0 to 16. With 0 the two frames share one line.",
    },
    .{
        .key = "layout.gaps.outer.rows",
        .minimum = 0,
        .maximum = 16,
        .description = "Empty rows between the tiles' frames and the top and bottom of the workspace area, 0 to 16.",
    },
    .{
        .key = "layout.gaps.outer.cols",
        .minimum = 0,
        .maximum = 16,
        .description = "Empty columns between the tiles' frames and the left and right of the workspace area, 0 to 16.",
    },

    .{
        .key = "screens.same_workspace",
        .description = "A screen asking for a workspace another screen shows: swap them, or " ++
            "mirror it on both.",
    },
    .{
        .key = "screens.order",
        .description = "Screen names in screen order: the named screens first, then attach order.",
    },
    .{
        .key = "screens.follow_move",
        .description = "A screen that moves a pane to another workspace shows that workspace.",
    },
    .{
        .key = "screens.pins",
        .description = "Workspaces pinned to screens by name, and the workspace each screen " ++
            "starts on.",
    },

    .{ .key = "theme.dark", .description = "The theme used when the mode is dark." },
    .{ .key = "theme.light", .description = "The theme used when the mode is light." },
    .{ .key = "theme.mode", .description = "Dark (the default), light, or auto: follow your terminal." },
    .{
        .key = "theme.signal",
        .description = "The signal colour: focus, the selection bar and the mode chip. A colour " ++
            "name or #rrggbb.",
    },
    .{
        .key = "theme.transparent",
        .description = "Leave the background to your terminal, so a translucent or image " ++
            "background shows through. Popups and bars keep their fill.",
    },

    .{
        .key = "notify.enabled",
        .description = "Show notifications. Off, the history still keeps them, but none shows as " ++
            "a toast, is counted or is forwarded, critical ones included.",
    },
    .{ .key = "notify.history", .description = "How many notifications the history keeps." },
    .{
        .key = "notify.history_per_app",
        .description = "How many notifications of one app the history keeps, so a noisy app " ++
            "evicts only its own.",
    },
    .{
        .key = "notify.forward.when",
        .description = "When a notification goes on to the host terminal or a command: never, " ++
            "unseen, detached or always.",
    },
    .{
        .key = "notify.forward.min_urgency",
        .description = "The lowest urgency that is forwarded.",
    },
    .{
        .key = "notify.forward.via",
        .description = "How a notification reaches the host terminal: auto, an escape sequence, " ++
            "or a bell.",
    },
    .{
        .key = "notify.forward.exec",
        .description = "A command that gets each forwarded notification, instead of the host " ++
            "terminal.",
    },
    .{
        .key = "notify.forward.exec_timeout_ms",
        .description = "How long the forward command may run, in ms.",
    },
    .{
        .key = "notify.forward.exec_max",
        .description = "How many forward commands may run at once.",
    },
    .{
        .key = "notify.limits.burst",
        .description = "How many notifications a program may post at once.",
    },
    .{
        .key = "notify.limits.per_minute",
        .description = "How many notifications a program may post per minute after a burst.",
    },
    .{
        .key = "notify.limits.inband_per_minute",
        .description = "How many notifications a pane may post per minute with escape sequences.",
    },
    .{
        .key = "notify.inband",
        .description = "Let a pane's program post notifications with escape sequences.",
    },
    .{
        .key = "notify.bell",
        .description = "What a bell does: mark the pane for attention, post a notification, or " ++
            "nothing.",
    },
    .{
        .key = "notify.rules",
        .description = "Rules that change or mute notifications as they arrive, in order.",
    },
    .{ .key = "notify.on", .description = "The events that become notifications." },

    .{
        .key = "clipboard.write",
        .description = "Let a pane's clipboard write (OSC 52) reach your terminal's clipboard.",
    },
    .{
        .key = "clipboard.max_bytes",
        .description = "A larger clipboard write is dropped, in bytes.",
    },

    .{
        .key = "images.show",
        .description = "Show the images programs send to a pane (kitty graphics), on terminals " ++
            "that can. Off deletes them.",
    },
    .{
        .key = "images.max_bytes",
        .description = "Image memory for each pane, in bytes, 1 MiB to 512 MiB: the oldest " ++
            "images go first. The alternate screen has as much again.",
    },

    .{
        .key = "launchpad.sources",
        .description = "What the launchpad lists: entries, recent, desktop and catalogue.",
    },
    .{
        .key = "launchpad.cwd",
        .description = "Where apps start: focused, session, home, or a path.",
    },
    .{
        .key = "launchpad.on_exit",
        .description = "What an app's pane does when the app exits: keep, remove, or keep only " ++
            "a failure.",
    },
    .{
        .key = "launchpad.history",
        .description = "How many launches the history keeps, to rank apps by.",
    },
    .{
        .key = "launchpad.folders",
        .description = "Project folders for the launchpad's folder mode.",
    },
    .{
        .key = "launchpad.entries",
        .description = "Your apps: a name and argv or cmd, plus where and how they open.",
    },

    .{
        .key = "rules",
        .description = "Placement rules: which apps float, start stashed or go to a workspace, " ++
            "and their tags.",
    },
};
