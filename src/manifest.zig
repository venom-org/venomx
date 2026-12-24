//! venomx's single format-1 product manifest. Shared bundles merge before
//! CLI/MCP/docs/completions generation and complete-schema digest calculation.

const proto = @import("proto");
const s = proto.schema;
const cli = @import("cli");
pub const str: s.Type = .{ .kind = .string };
const int: s.Type = .{ .kind = .integer, .min = 0, .max = 9007199254740991 };
const boolean: s.Type = .{ .kind = .boolean };

pub fn field(comptime field_name: []const u8, comptime t: s.Type, comptime required: bool) s.Field {
    return .{ .name = field_name, .summary = field_name, .type = t, .required = required };
}

fn obj(comptime fields: []const s.Field) s.Type {
    return .{ .kind = .object, .fields = fields };
}

fn array(comptime t: s.Type) s.Type {
    return .{ .kind = .array, .items = &t };
}

const empty = obj(&.{});
const session = field("session", str, true);
const workspace = field("workspace", str, true);
const pane = field("pane", str, true);

/// A pane's workspace and session: a drawer has no workspace (its session
/// is the drawer's), a global popup neither.
const pane_workspace: s.Field = .{
    .name = "workspace",
    .summary = "The pane's workspace; absent for a drawer or a global popup",
    .type = str,
};

const pane_session: s.Field = .{
    .name = "session",
    .summary = "The pane's session (a drawer's: the drawer's session); absent for a global popup",
    .type = str,
};

/// The basename of the executed argv[0], at most 255 bytes.
const argv0_type: s.Type = str;
const name = field("name", str, true);

const name_param: s.Field = .{
    .name = "name",
    .summary = "Display name (at most 128 UTF-8 bytes)",
    .type = str,
    .default = "\"\"",
};

const session_item = obj(&.{ session, name });

/// A session's attention roll-up: its live panes counted by level.
const attention_counts = obj(
    &.{ field("urgent", int, true), field("warn", int, true), field("info", int, true) },
);

/// A workspace's stable number in its session.
const number = field("number", .{ .kind = .integer, .min = 1, .max = 999 }, true);
const workspace_item = obj(&.{ workspace, name, number });
const axis: s.Type = .{ .kind = .string, .choices = &.{ "cols", "rows" } };

pub const node = obj(
    &.{
        field("kind", .{ .kind = .string, .choices = &.{ "pane", "split" } }, true),
        field("pane", str, false),
        field("axis", axis, false),
        field("first", int, false),
        field("second", int, false),
        .{
            .name = "ratio",
            .summary = "A split's first child's share of its cells, in 1/10000; absent means " ++
                "equal shares",
            .type = .{ .kind = .integer, .min = 1, .max = 9999 },
        },
    },
);

const nodes = field("nodes", array(node), true);
const revision = field("revision", int, true);
pub const layout_fields = [_]s.Field{ workspace, session, name, number, revision, nodes };
pub const layout = obj(&layout_fields);
pub const changed_fields = [_]s.Field{ workspace, session, revision, nodes };

const grants = array(
    obj(
        &.{
            field(
                "right",
                .{
                    .kind = .string,
                    .choices = &.{ "none", "read", "write", "respond", "files", "spawn", "admin" },
                },
                true,
            ),
            field("scope", str, true),
        },
    ),
);

const spawn_params = [_]s.Field{
    field("argv", array(str), true),
    .{
        .name = "cols",
        .summary = "Initial columns",
        .type = .{ .kind = .integer },
        .default = "80",
    },
    .{ .name = "rows", .summary = "Initial rows", .type = .{ .kind = .integer }, .default = "24" },
    field("grants", grants, false),
    // Spawn cwd and environment. Optional with no defaults; absence differs from empty.
    .{
        .name = "cwd",
        .summary = "Absolute working directory for the new process; default: the session's " ++
            "root tag when it names an existing directory, else the server's working directory",
        .type = str,
    },
    .{
        .name = "env",
        .summary = "Environment variables to set or replace in the new process, applied after " ++
            "env_unset",
        .type = array(obj(&.{
            .{ .name = "name", .summary = "Variable name", .type = str, .required = true },
            .{ .name = "value", .summary = "Variable value", .type = str, .required = true },
        })),
    },
    .{
        .name = "env_unset",
        .summary = "Environment variable names to remove from the inherited environment",
        .type = array(str),
    },
    .{
        .name = "cwd_from",
        .summary = "Start in the working directory this pane's program reports (OSC 7, this " ++
            "host only), else, for a shell, its process's working directory, else the directory " ++
            "the pane started in, else the session's root tag, else the server's working " ++
            "directory; needs read on the pane; not with cwd",
        .type = str,
    },
};

/// The file to execute when it differs from argv[0].
const program_param: s.Field = .{
    .name = "program",
    .summary = "File to execute, resolved like argv[0] would be; argv is then passed as given, " ++
        "so argv[0] may be any name, such as -sh for a login shell; {venomx}: the server's own " ++
        "executable, whatever PATH holds (the built-in popups use it); default: argv[0]",
    .type = str,
};

/// Optional closed recovery metadata of a restored archive.
pub const recovery_meta = obj(
    &.{
        field("checkpoint", str, true),
        field("previous_pane", str, true),
        field(
            "process_state",
            .{ .kind = .string, .choices = &.{ "exited", "interrupted" } },
            true,
        ),
        field(
            "text_state",
            .{ .kind = .string, .choices = &.{ "omitted", "expired", "plain" } },
            true,
        ),
        field("cut_rows", int, true),
        field("captured_at_ms", int, false),
    },
);

const recovery_field = field("recovery", recovery_meta, false);

const spawned = obj(
    &.{
        pane,
        pane_workspace,
        pane_session,
        field("principal", str, true),
        field("pid", int, true),
    },
);

const errors = blk: {
    const codes = .{
        "invalid_params.name",
        "invalid_params.argv",
        "invalid_params.size",
        "not_found.session",
        "not_found.workspace",
        "not_found.pane",
        "denied.read",
        "denied.write",
        "denied.spawn",
        "denied.delegation",
        "conflict.not_empty",
        "conflict.pane_running",
        "conflict.pane_exited",
        "unavailable.spawn",
        "unavailable.input",
        "unavailable.shutdown",
        "unsupported.result_size",
        "conflict.pane_terminating",
        "conflict.removing",
        "timeout.terminate",
    };
    var out: [codes.len]s.ErrorDecl = undefined;
    for (codes, 0..) |code, i| out[i] = .{
        .code = code,
        .summary = @import("core/root.zig").error_text.summary(code),
    };
    break :blk out;
};

fn verb(
    comptime n: []const u8,
    comptime params: []const s.Field,
    comptime result: s.Type,
    comptime grant: s.Grant,
) s.Verb {
    return .{
        .name = n,
        .summary = n,
        .params = params,
        .result = result,
        .grant = grant,
        .errors = &errors,
    };
}

fn reasons(comptime choices: []const []const u8) s.Type {
    return obj(&.{field("reason", .{ .kind = .string, .choices = choices }, false)});
}

fn reasoned(comptime param: s.Type, comptime choices: []const []const u8) s.Type {
    return obj(
        &.{
            field("param", param, true),
            field("reason", .{ .kind = .string, .choices = choices }, true),
        },
    );
}

const spawn_check = @import("core/root.zig").spawn_check;

/// The spawn verbs' error set, with the changed
/// `unavailable.spawn` descriptor and the four new codes.
const spawn_errors = blk: {
    var out: [errors.len + 4]s.ErrorDecl = undefined;
    for (errors, 0..) |e, i| out[i] = if (@import("std").mem.eql(u8, e.code, "unavailable.spawn"))
        .{
            .code = e.code,
            .summary = "The program could not be started; data.reason says why",
            .data = reasons(&spawn_check.spawn_reasons),
        }
    else
        e;
    out[errors.len] = .{
        .code = "invalid_params.cwd",
        .summary = "cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and " ++
            "cwd_from are given",
        .data = reasoned(
            .{ .kind = .string, .choices = &.{ "cwd", "cwd_from" } },
            &.{ "relative", "size", "nul", "exclusive" },
        ),
    };
    out[errors.len + 1] = .{
        .code = "invalid_params.env",
        .summary = "An env, env_unset or restore_env entry is invalid (syntax, size, NUL, count," ++
            " duplicate, reserved or credential-looking); data names its path, never its value",
        .data = reasoned(str, &spawn_check.env_reasons),
    };
    out[errors.len + 2] = .{
        .code = "not_found.cwd",
        .summary = "cwd does not name an existing directory",
        .data = empty,
    };
    out[errors.len + 3] = .{
        .code = "unavailable.cwd",
        .summary = "cwd exists but cannot be resolved or entered",
        .data = reasons(&spawn_check.cwd_reasons),
    };
    const frozen = out;
    break :blk frozen;
};

/// What restore does with the pane; changed later with pane.set_restore.
const restore_type: s.Type = .{ .kind = .string, .choices = &.{ "archive", "relaunch" } };

const restore_param: s.Field = .{
    .name = "restore",
    .summary = "What restoring a checkpoint does with this pane: archive (default) shows it as " ++
        "an exited archive; relaunch starts argv again with its tags and the env variables " ++
        "named in restore_env or recovery.env_keep, in the directory its program last reported " ++
        "(else the cwd it started in) (argv, cwd and those values are written to the checkpoint)",
    .type = restore_type,
};

const restore_env_param: s.Field = .{
    .name = "restore_env",
    .summary = "With restore=relaunch: names of env variables whose values (from env) are " ++
        "written to the checkpoint and set again on relaunch, on top of recovery.env_keep. At " ++
        "most 64; names follow env syntax; VENOMX_*, *_TOKEN and *_PRINCIPAL are refused",
    .type = array(str),
};

/// Exited-pane removal policy, fixed at creation.
const on_exit_choices: []const []const u8 = &.{ "keep", "remove", "keep_failed" };

pub const on_exit_param: s.Field = .{
    .name = "on_exit",
    .summary = "What happens when the pane's process exits: keep the exited pane (default), " ++
        "remove it, or keep_failed: remove it after exit code 0 and keep it after any other " ++
        "code or a signal. A removal cascades to an emptied workspace and an on_empty=remove " ++
        "session. Default: the first matching config rule's on_exit, else keep",
    .type = .{ .kind = .string, .choices = on_exit_choices },
};

const on_empty_param: s.Field = .{
    .name = "on_empty",
    .summary = "What happens when its last pane goes (an on_exit cascade or removing it) or, " ++
        "holding no pane, its last workspace (workspace.remove): keep the session with one " ++
        "empty workspace (default) or remove it, as tmux does",
    .type = .{ .kind = .string, .choices = &.{ "keep", "remove" } },
    .default = "\"keep\"",
};

fn spawnVerb(
    comptime n: []const u8,
    comptime params: []const s.Field,
    comptime summary: []const u8,
) s.Verb {
    return .{
        .name = n,
        .summary = summary,
        .params = params,
        .result = spawned,
        .grant = .spawn,
        .errors = &spawn_errors,
    };
}

// Pane tags. Format 1 has no map type, so a tag map is an array
// of `{key, value}` pairs (sorted by key in results and events).
pub const tag_pair = obj(&.{
    .{ .name = "key", .summary = "Tag key, [a-z][a-z0-9_.-]{0,31}", .type = str, .required = true },
    .{
        .name = "value",
        .summary = "Tag value, 1-128 bytes of UTF-8 without control characters",
        .type = str,
        .required = true,
    },
});

pub const tag_map = array(tag_pair);

const tags_error: s.ErrorDecl = .{
    .code = "invalid_params.tags",
    .summary = "A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, " ++
        "or more than 16 tags)",
    .data = reasoned(str, &.{ "key", "value", "duplicate", "owner", "count" }),
};

const tagged_spawn_errors = spawn_errors ++ [_]s.ErrorDecl{tags_error};

const tags_param: s.Field = .{
    .name = "tags",
    .summary = "Pane tags as [{key,value}]; the server adds the read-only owner tag (the " ++
        "creator's namespace) and, when none is given, an app tag: the basename of argv[0] " ++
        "without a leading -, at most 128 bytes",
    .type = tag_map,
};

fn taggedSpawnVerb(
    comptime n: []const u8,
    comptime params: []const s.Field,
    comptime summary: []const u8,
) s.Verb {
    var v = spawnVerb(n, params ++ &[_]s.Field{tags_param}, summary);
    v.errors = &tagged_spawn_errors;
    return v;
}

// Status segments, attention and notifications.
const level: s.Type = .{ .kind = .string, .choices = &.{ "none", "info", "warn", "urgent" } };
const notify_urgency: s.Type = .{ .kind = .string, .choices = &.{ "low", "normal", "critical" } };
const notify_style: s.Type = .{ .kind = .string, .choices = &.{ "accent", "ok", "warn", "error" } };

const notify_origin: s.Type = .{
    .kind = .string,
    .choices = &.{ "verb", "osc", "bell", "rule", "server" },
};

const notify_reason: s.Type = .{
    .kind = .string,
    .choices = &.{ "expired", "dismissed", "withdrawn", "action", "replaced", "evicted" },
};

const notify_source = obj(&.{ field("pane", str, false), field("principal", str, true) });

const notify_forward = obj(
    &.{
        field("screen", str, true),
        field(
            "via",
            .{ .kind = .string, .choices = &.{ "auto", "osc9", "osc777", "osc99", "bell" } },
            true,
        ),
    },
);

const notify_actions = array(obj(&.{ field("id", str, true), field("label", str, true) }));
/// A theme role, a hue or `#rrggbb`; at most 32 bytes.
const segment_style = str;
const side: s.Type = .{ .kind = .string, .choices = &.{ "left", "center", "right" } };
// A segment's group and click target.
const segment_group = str;

pub const click = obj(&.{
    .{
        .name = "do",
        .summary = "An action name (a verb when it has a dot), sent with the clicking screen's " ++
            "own identity",
        .type = str,
    },
    .{ .name = "args", .summary = "The action's params as JSON object text", .type = str },
    .{
        .name = "exec",
        .summary = "An argv the screen runs with no shell and no venomx token",
        .type = array(str),
    },
    .{ .name = "label", .summary = "What the target does, 1-40 bytes", .type = str },
});

const bind: s.Type = .{ .kind = .string, .choices = &.{ "connection", "daemon" } };
const on_click: s.Type = .{ .kind = .string, .choices = &.{ "focus", "event" } };
const ttl: s.Type = .{ .kind = .integer, .min = 1000, .max = 86400000 };

const segment_id: s.Field = .{
    .name = "id",
    .summary = "Segment ID <namespace>.<name>; the namespace must be the caller's (venomx.* is " ++
        "reserved)",
    .type = str,
    .required = true,
};

pub const segment_fields = [_]s.Field{
    field("id", str, true),       field("text", str, true),     field("side", side, true),
    field(
        "priority",
        .{ .kind = .integer, .min = 0, .max = 100 },
        true,
    ),
    field(
        "style",
        segment_style,
        true,
    ),
    field("when", tag_map, true), field("scope", str, true),    field("ttl_ms", ttl, false),
    field("bind", bind, true),    field("revision", int, true),
    field(
        "group",
        segment_group,
        false,
    ),
    field("icon", str, false),    field("click", click, false), field("pane", str, false),
    field(
        "on_click",
        on_click,
        false,
    ),
};

pub const segment = obj(&segment_fields);

const group_param: s.Field = .{
    .name = "group",
    .summary = "Draw inside this group's segment (the tray is tray) instead of on its own",
    .type = segment_group,
};

const icon_param: s.Field = .{
    .name = "icon",
    .summary = "What a group draws for it, at most 2 cells; the text when absent",
    .type = str,
};

const click_param: s.Field = .{
    .name = "click",
    .summary = "Key bind target a left click runs as the clicking screen: do (with args) or " ++
        "exec, and a label",
    .type = click,
};

// Status rules.
const rule_match = obj(&.{
    .{
        .name = "key",
        .summary = "A top-level data field, or type or resource",
        .type = str,
        .required = true,
    },
    .{
        .name = "op",
        .summary = "eq, ne or prefix; values compare as strings",
        .type = .{ .kind = .string, .choices = &.{ "eq", "ne", "prefix" } },
        .required = true,
    },
    .{ .name = "value", .summary = "The value to compare with", .type = str, .required = true },
});

pub const rule_fields = [_]s.Field{
    field("id", str, true),              field("on", array(str), true),
    field(
        "match",
        array(rule_match),
        true,
    ),
    field("clear_on", array(str), true), field("format", str, true),
    field("ttl_ms", ttl, false),         field("side", side, true),
    field(
        "priority",
        .{ .kind = .integer, .min = 0, .max = 100 },
        true,
    ),
    field(
        "style",
        segment_style,
        true,
    ),
    field("when", tag_map, true),        field("scope", str, true),
    field("bind", bind, true),
    field(
        "group",
        segment_group,
        false,
    ),
    field("icon", str, false),           field("click", click, false),
    field("revision", int, true),
    field(
        "origin",
        .{ .kind = .string, .choices = &.{ "config", "runtime" } },
        true,
    ),
};

pub const rule = obj(&rule_fields);

const notification_fields = [_]s.Field{
    field("id", str, true),                  field("app", str, true),
    field(
        "source",
        notify_source,
        true,
    ),
    field("origin", notify_origin, true),    field("subject", str, false),
    field("summary", str, true),             field("body", str, false),
    field(
        "urgency",
        notify_urgency,
        true,
    ),
    field(
        "style",
        notify_style,
        true,
    ),
    field("ttl_ms", int, true),              field("namespace", str, true),
    field("tag", str, false),                field("count", int, false),
    field(
        "posted_at_ms",
        int,
        true,
    ),
    field("toast", boolean, true),           field("muted", boolean, false),
    field("actions", notify_actions, false),
} ++ [_]s.Field{ field("toast_screen", str, false), field("forward", notify_forward, false) };

const notification_listed = notification_fields ++
    [_]s.Field{ field("read", boolean, true), field("closed", notify_reason, false) };

fn chromeErrors(comptime extra: []const s.ErrorDecl) []const s.ErrorDecl {
    const base = [_]s.ErrorDecl{
        .{ .code = "denied.read", .summary = "The caller cannot read the target" },
        .{ .code = "denied.write", .summary = "The caller cannot write the target" },
        .{ .code = "unavailable.shutdown", .summary = "The server is stopping" },
        .{ .code = "unsupported.result_size", .summary = "The reply exceeds max_frame" },
    };
    const out = base ++ extra[0..extra.len].*;
    return &out;
}

const segment_errors = chromeErrors(&.{
    .{
        .code = "invalid_params.segment",
        .summary = "Bad id, text (at most 256 bytes, no control characters; at most 8 cells for " ++
            "a pane's tray item), style, when, group (only tray with pane), icon, click or " ++
            "on_click (only with pane)",
        .data = obj(
            &.{
                field(
                    "param",
                    .{
                        .kind = .string,
                        .choices = &.{
                            "id",
                            "text",
                            "style",
                            "when",
                            "group",
                            "icon",
                            "click",
                            "on_click",
                        },
                    },
                    true,
                ),
            },
        ),
    },
    .{
        .code = "denied.namespace",
        .summary = "The id is outside the caller's namespace, or venomx.*",
        .data = obj(&.{ field("id", str, true), field("namespace", str, true) }),
    },
    .{
        .code = "denied.tray_item",
        .summary = "A pane owns one tray item (reason count, id the one it has) and its click " ++
            "focuses the pane or tells the owner (reason click); more needs a session or server " ++
            "scope",
        .data = obj(
            &.{
                field("reason", .{ .kind = .string, .choices = &.{ "count", "click" } }, true),
                field("id", str, true),
            },
        ),
    },
    .{
        .code = "conflict.segment_limit",
        .summary = "More than 32 segments for one namespace, or 128 in total",
        .data = obj(&.{ field("namespace", str, true), field("limit", int, true) }),
    },
    .{ .code = "not_found.session", .summary = "The scope names no session" },
    .{ .code = "not_found.pane", .summary = "pane names no pane, or one whose program has exited" },
    .{ .code = "not_found.segment", .summary = "No segment has this id" },
});

const status_click_errors = chromeErrors(&.{
    .{ .code = "not_found.segment", .summary = "No segment has this id" },
    .{ .code = "not_found.pane", .summary = "from_pane, or the item's pane, names no pane" },
    .{
        .code = "not_found.screen",
        .summary = "The caller is no screen and named none, screen names no connected " ++
            "screen, or the ticket's screen has detached",
        .data = obj(&.{field("screen", str, false)}),
    },
    .{
        .code = "not_found.viewer",
        .summary = "No screen is viewing the from_pane pane",
        .data = obj(&.{pane}),
    },
    screen_pick_error,
    screen_ticket_error,
});

const rule_errors = chromeErrors(&.{
    .{
        .code = "invalid_params.segment",
        .summary = "Bad id, style, when, group, icon or click",
        .data = obj(
            &.{
                field(
                    "param",
                    .{
                        .kind = .string,
                        .choices = &.{ "id", "style", "when", "group", "icon", "click" },
                    },
                    true,
                ),
            },
        ),
    },
    .{
        .code = "invalid_params.rule",
        .summary = "Bad on, match or clear_on, or neither ttl_ms nor clear_on",
        .data = obj(
            &.{
                field(
                    "param",
                    .{ .kind = .string, .choices = &.{ "on", "match", "clear_on", "ttl_ms" } },
                    true,
                ),
            },
        ),
    },
    .{
        .code = "invalid_params.template",
        .summary = "The format has an unknown variable, a bad spec or unbalanced brackets",
        .data = obj(
            &.{ field("param", str, true), field("offset", int, true), field("reason", str, true) },
        ),
    },
    .{
        .code = "denied.namespace",
        .summary = "The id is outside the caller's namespace, or venomx.*",
        .data = obj(&.{ field("id", str, true), field("namespace", str, true) }),
    },
    .{
        .code = "conflict.rule_limit",
        .summary = "More than 32 rules for one namespace, or 128 in total",
        .data = obj(&.{ field("namespace", str, true), field("limit", int, true) }),
    },
    .{
        .code = "conflict.config_rule",
        .summary = "The id is a rule from the config files, which only config changes",
    },
    .{ .code = "not_found.session", .summary = "The scope names no session" },
    .{ .code = "not_found.rule", .summary = "No rule has this id" },
});

const pane_chrome_errors = chromeErrors(&.{
    .{ .code = "not_found.pane", .summary = "No such pane" },
    tags_error,
    .{
        .code = "invalid_params.attention",
        .summary = "Neither or both of level and clear=true, or a reason over 256 bytes",
        .data = obj(
            &.{
                field(
                    "param",
                    .{ .kind = .string, .choices = &.{ "level", "clear", "reason" } },
                    true,
                ),
            },
        ),
    },
});

const notify_error_list = [_]s.ErrorDecl{
    .{
        .code = "invalid_params.notification",
        .summary = "summary is not one line of 1-128 bytes, body is over 1024 bytes or has " ++
            "control characters other than line breaks, tag is over 128 bytes, for is not a " ++
            "duration of at most 30 days (or is given without set, or with set off), an action " ++
            "is malformed, repeated, one too many or not declared, or both ticket and from_pane " ++
            "are given",
        .data = obj(
            &.{
                field(
                    "param",
                    .{
                        .kind = .string,
                        .choices = &.{ "summary", "body", "tag", "for", "action", "from_pane" },
                    },
                    true,
                ),
            },
        ),
    },
    .{ .code = "not_found.pane", .summary = "No such pane" },
    .{
        .code = "not_found.notification",
        .summary = "No such notification (evicted from the history)",
    },
    .{
        .code = "conflict.notification_closed",
        .summary = "The notification is already closed",
        .data = obj(&.{ field("id", str, true), field("closed", notify_reason, true) }),
    },
};

const notify_errors = chromeErrors(&notify_error_list);

const notify_invoke_errors = chromeErrors(
    &(notify_error_list ++ [_]s.ErrorDecl{
        screen_ticket_error,
        .{
            .code = "not_found.screen",
            .summary = "The ticket's screen has detached",
            .data = obj(&.{field("screen", str, true)}),
        },
    }),
);

fn chromeVerb(
    comptime n: []const u8,
    comptime params: []const s.Field,
    comptime result: s.Type,
    comptime grant: s.Grant,
    comptime errs: []const s.ErrorDecl,
    comptime summary: []const u8,
) s.Verb {
    return .{
        .name = n,
        .summary = summary,
        .params = params,
        .result = result,
        .grant = grant,
        .errors = errs,
    };
}

const session_tag: s.Verb = .{
    .name = "session.tag",
    .summary = "Set or remove a session's tags, by the pane tag rules (owner is reserved). " ++
        "Needs write on the session.",
    .params = &.{
        session,
        .{ .name = "set", .summary = "Tags to add or replace, as [{key,value}]", .type = tag_map },
        .{
            .name = "unset",
            .summary = "Tag keys to remove (applied before set)",
            .type = array(str),
        },
    },
    .result = obj(
        &.{ session, field("tags", tag_map, true) },
    ),
    .grant = .write,
    .errors = &(errors ++ [_]s.ErrorDecl{tags_error}),
};

const env_names: s.Field = .{
    .name = "env_names",
    .summary = "The names of the session's variables, never their values",
    .type = array(str),
    .required = true,
};

const session_env: s.Verb = .{
    .name = "session.env",
    .summary = "Set or remove a session's variables: environment variables every pane started " ++
        "in the session later gets, on top of the server's environment and before the start " ++
        "call's own env_unset and env, which win. Panes already running keep their " ++
        "environment. The values are written to disk in checkpoints (mode 0600) with the " ++
        "session and come back on restore, so secrets don't belong here: names ending in " ++
        "_TOKEN or _PRINCIPAL and token-shaped values are refused. Names that load or run " ++
        "code (LD_*, DYLD_*, PATH, BASH_ENV, ENV, PROMPT_COMMAND, SHELLOPTS, BASHOPTS, " ++
        "ZDOTDIR, BASH_FUNC_*, NODE_OPTIONS, PYTHONPATH, PYTHONSTARTUP, PYTHONHOME, " ++
        "PERL5OPT, PERL5LIB, RUBYOPT, RUBYLIB, GIT_SSH, GIT_SSH_COMMAND, GIT_CONFIG*, " ++
        "GIT_EXEC_PATH, GIT_DIR, GIT_ASKPASS, SSH_ASKPASS, SUDO_ASKPASS) are refused as " ++
        "reserved; unsetting them is allowed. Only names are ever shown. Needs write and spawn " ++
        "on the session.",
    .params = &.{
        session,
        .{
            .name = "env",
            .summary = "Variables to set or replace, as [{name,value}]; a session holds at " ++
                "most 64, of at most 262144 bytes in all (name + value + 2 each)",
            .type = array(obj(&.{
                .{ .name = "name", .summary = "Variable name", .type = str, .required = true },
                .{ .name = "value", .summary = "Variable value", .type = str, .required = true },
            })),
        },
        .{
            .name = "env_unset",
            .summary = "Variable names to remove (applied before env)",
            .type = array(str),
        },
    },
    .result = obj(&.{ session, env_names }),
    .grant = .write,
    .errors = &(errors ++ [_]s.ErrorDecl{.{
        .code = "invalid_params.env",
        .summary = "An env or env_unset entry is invalid (syntax, size, NUL, count, duplicate, " ++
            "reserved, a name a session may not set, or credential-looking), or the session " ++
            "would hold too many variables or bytes; data names its path, never its value",
        .data = reasoned(str, &spawn_check.env_reasons),
    }}),
};

pub const chrome_verbs = [_]s.Verb{
    chromeVerb("pane.tag", &.{
        pane,
        .{ .name = "set", .summary = "Tags to add or replace, as [{key,value}]", .type = tag_map },
        .{
            .name = "unset",
            .summary = "Tag keys to remove (applied before set)",
            .type = array(str),
        },
    }, obj(
        &.{ pane, field("tags", tag_map, true) },
    ), .write, pane_chrome_errors, "Set or remove a pane's tags. Tags describe panes for status " ++
        "segments and key binds; owner is set by the server and is read-only. Needs write on " ++
        "the pane."),
    chromeVerb("pane.attention", &.{
        pane,
        .{
            .name = "level",
            .summary = "Attention level; give exactly one of level or clear=true",
            .type = level,
        },
        .{
            .name = "reason",
            .summary = "Why the pane needs attention (at most 256 bytes)",
            .type = str,
            .default = "\"\"",
        },
        .{
            .name = "clear",
            .summary = "Clear attention (level none)",
            .type = boolean,
            .default = "false",
        },
    }, obj(
        &.{ pane, field("level", level, true) },
    ), .write, pane_chrome_errors, "Mark a pane as needing the human's attention, or clear it. " ++
        "Every screen marks the pane and counts it; nothing moves anyone's focus. Needs write " ++
        "on the pane."),
    chromeVerb("status.set", &.{
        segment_id,
        .{
            .name = "text",
            .summary = "Text shown verbatim (at most 256 bytes, no control characters); screens " ++
                "truncate",
            .type = str,
            .required = true,
        },
        .{ .name = "side", .summary = "Status line side", .type = side, .default = "\"right\"" },
        .{
            .name = "priority",
            .summary = "Higher stays longer when space is short",
            .type = .{ .kind = .integer, .min = 0, .max = 100 },
            .default = "50",
        },
        .{
            .name = "style",
            .summary = "Theme colour name: a role (ok, warn, danger, info, muted, accent, ...), " ++
                "a hue (orange, ...) or #rrggbb; at most 32 bytes. Empty, or a name the theme " ++
                "doesn't know, is the bar's own text",
            .type = segment_style,
            .default = "\"\"",
        },
        .{
            .name = "when",
            .summary = "Show only while the screen's focused pane has all these tags",
            .type = tag_map,
        },
        .{
            .name = "scope",
            .summary = "server, or a session ID to show only on screens of that session; " ++
                "ignored with pane",
            .type = str,
            .default = "\"server\"",
        },
        .{
            .name = "ttl_ms",
            .summary = "Remove the segment after this many milliseconds",
            .type = ttl,
        },
        .{
            .name = "bind",
            .summary = "connection: removed when the setting connection closes; daemon: kept " ++
                "until cleared or ttl_ms. Default: daemon with ttl_ms or pane, else connection",
            .type = bind,
        },
        group_param,
        icon_param,
        click_param,
        .{
            .name = "pane",
            .summary = "Make it this pane's tray item: in the tray on screens of the pane's " ++
                "session, removed with the pane, and needing write on the pane only. One per " ++
                "pane, text of at most 8 cells, no click target",
            .type = str,
        },
        .{
            .name = "on_click",
            .summary = "With pane: a click focuses the pane on the clicking screen (focus, the " ++
                "default) or only sends the owner status.clicked (event)",
            .type = on_click,
        },
    }, obj(
        &.{ field("id", str, true), field("revision", int, true) },
    ), .write, segment_errors, "Publish or replace a status segment shown in every screen's " ++
        "status line. Needs write on the scope (status:root, inside server:root, for server). " ++
        "With pane it is that pane's one tray item, and needs write on the pane alone."),
    chromeVerb(
        "status.clear",
        &.{segment_id},
        empty,
        .write,
        segment_errors,
        "Remove a status segment of the caller's namespace.",
    ),
    chromeVerb("status.click", &.{
        .{ .name = "id", .summary = "Segment ID", .type = str, .required = true },
        .{
            .name = "ticket",
            .summary = "A screen ticket ({ticket}, spent): click as that screen instead of the " ++
                "caller's",
            .type = str,
        },
        .{
            .name = "from_pane",
            .summary = "Instead of a ticket: click as every screen viewing this pane (a popup " ++
                "passes its own). Needs write on it and on each of those screens",
            .type = str,
        },
        .{
            .name = "screen",
            .summary = "Instead of a ticket: click as this screen (an id or a name); needs " ++
                "write on it",
            .type = str,
        },
    }, obj(
        &.{ field("id", str, true), field("screen", str, true) },
    ), .write, status_click_errors, "Click a status segment or tray item as a screen, the " ++
        "keyboard path to a click: the ticket's screen, every screen viewing from_pane, the " ++
        "one screen names, else the caller's own. Readers of the segment get status.clicked " ++
        "with the screen. The screen runs the segment's click target; a pane's tray item " ++
        "focuses its pane there (on_click focus) or only tells its owner (on_click event). " ++
        "Needs read on the segment."),
    chromeVerb(
        "status.list",
        &.{
            .{
                .name = "scope",
                .summary = "Only segments of this scope (server or a session ID)",
                .type = str,
            },
        },
        obj(&.{field("segments", array(segment), true)}),
        .read,
        segment_errors,
        "List the status segments the caller can read.",
    ),
    chromeVerb("status.rule.set", &.{
        segment_id,
        .{
            .name = "on",
            .summary = "Event types (or type.* selectors) that fire the rule, 1-8",
            .type = array(str),
            .required = true,
        },
        .{
            .name = "match",
            .summary = "Conditions that must all hold, 0-8: [{key,op,value}] on a top-level " ++
                "data field (or type, resource); op is eq, ne or prefix",
            .type = array(rule_match),
        },
        .{
            .name = "clear_on",
            .summary = "Event types that clear the segment, for the resource that last fired it," ++
                " 0-8",
            .type = array(str),
        },
        .{
            .name = "format",
            .summary = "Status template rendered on each firing; variables event.type, " ++
                "event.resource, event.<field>, host, user, clock",
            .type = str,
            .required = true,
        },
        .{
            .name = "ttl_ms",
            .summary = "Clear the segment this long after the last firing; a rule needs ttl_ms, " ++
                "clear_on or both",
            .type = ttl,
        },
        .{ .name = "side", .summary = "Status line side", .type = side, .default = "\"right\"" },
        .{
            .name = "priority",
            .summary = "Higher stays longer when space is short",
            .type = .{ .kind = .integer, .min = 0, .max = 100 },
            .default = "50",
        },
        .{
            .name = "style",
            .summary = "Theme colour name: a role (ok, warn, danger, info, muted, accent, ...), " ++
                "a hue (orange, ...) or #rrggbb; at most 32 bytes. Empty, or a name the theme " ++
                "doesn't know, is the bar's own text",
            .type = segment_style,
            .default = "\"\"",
        },
        .{
            .name = "when",
            .summary = "Show only while the screen's focused pane has all these tags",
            .type = tag_map,
        },
        .{
            .name = "scope",
            .summary = "server, event (the session of the event's resource, else server) or a " ++
                "session ID",
            .type = str,
            .default = "\"server\"",
        },
        .{
            .name = "bind",
            .summary = "connection: the rule and its segment go when the setting connection " ++
                "closes; daemon: kept until cleared",
            .type = bind,
            .default = "\"connection\"",
        },
        group_param,
        icon_param,
        click_param,
    }, obj(
        &.{ field("id", str, true), field("revision", int, true) },
    ), .write, rule_errors, "Turn events into a status segment. The rule sees only events the " ++
        "caller can read, and its segment needs write on the scope (status:root, inside " ++
        "server:root, for server and event)."),
    chromeVerb(
        "status.rule.clear",
        &.{segment_id},
        empty,
        .write,
        rule_errors,
        "Remove a status rule of the caller's namespace and its segment.",
    ),
    chromeVerb(
        "status.rule.list",
        &.{},
        obj(&.{field("rules", array(rule), true)}),
        .read,
        rule_errors,
        "List the status rules the caller can read.",
    ),
    chromeVerb("notify.post", &.{
        .{
            .name = "summary",
            .summary = "One line, at most 128 bytes, no control characters",
            .type = str,
            .required = true,
        },
        .{
            .name = "body",
            .summary = "More text, at most 1024 bytes; line breaks allowed",
            .type = str,
        },
        .{
            .name = "urgency",
            .summary = "How much it interrupts: low (no toast), normal or critical",
            .type = notify_urgency,
            .default = "\"normal\"",
        },
        .{
            .name = "style",
            .summary = "Colour only; accent for low and normal, error for critical when absent",
            .type = notify_style,
        },
        .{ .name = "subject", .summary = "The pane it is about, to jump to", .type = str },
        .{
            .name = "ttl_ms",
            .summary = "How long it stays open and screens show it; 0 keeps it until it is closed",
            .type = .{ .kind = .integer, .min = 0, .max = 86400000 },
            .default = "8000",
        },
        .{
            .name = "tag",
            .summary = "At most 128 bytes, scoped to the caller's namespace: a later post with " ++
                "this tag is handled by repeat",
            .type = str,
        },
        .{
            .name = "repeat",
            .summary = "What a post whose tag is kept does: replace takes it over (same id), " ++
                "count does too and counts the repeat, keep posts nothing and names it",
            .type = .{ .kind = .string, .choices = &.{ "replace", "count", "keep" } },
            .default = "\"replace\"",
        },
        .{
            .name = "action",
            .summary = "Up to 4 actions as id=label (id: 1-32 bytes of [A-Za-z0-9_.-], not " ++
                "open; label: 1-32 bytes). Screens show the labels; notify.invoke emits " ++
                "notify.action_invoked to readers of the notification",
            .type = .{ .kind = .array, .items = &str, .comma_list = true },
        },
        .{
            .name = "wait",
            .summary = "Answer only once the notification closes: with the action invoked " ++
                "(action), and why it closed (closed)",
            .type = boolean,
            .default = "false",
        },
    }, obj(
        &.{
            field("id", str, true),
            field("app", str, true),
            field("source", notify_source, true),
            field("existing", boolean, false),
            field("count", int, false),
            field("folded", boolean, false),
            field("closed", notify_reason, false),
            field("action", str, false),
        },
    ), .write, notify_errors, "Post a notification to every screen. The server sets app (the " ++
        "sending pane's app tag, else what it runs, else the caller's namespace) and source. It " ++
        "keeps the newest 256, at most 32 per app. Needs write on server:root, or, from a pane, " ++
        "write on that pane: such an app posts about panes it may write (its own when subject " ++
        "is absent), at most normal urgency, its tag under its principal's name. Past " ++
        "notify.limits a post folds into one 'app sent n more' notification (folded: true)."),
    chromeVerb("notify.list", &.{
        .{
            .name = "history",
            .summary = "Include closed notifications",
            .type = boolean,
            .default = "false",
        },
    }, obj(
        &.{field("notifications", array(obj(&notification_listed)), true)},
    ), .read, notify_errors, "List open notifications, or with history=true every kept one, " ++
        "with read and, once closed, why."),
    chromeVerb("notify.dismiss", &.{
        .{ .name = "id", .summary = "Notification ID", .type = str, .required = true },
    }, obj(
        &.{ field("id", str, true), field("closed", notify_reason, true) },
    ), .write, notify_errors, "Dismiss a notification for every screen; it stays in the " ++
        "history. Needs write on notify:root (inside server:root)."),
    chromeVerb("notify.close", &.{
        .{ .name = "id", .summary = "Notification ID", .type = str, .required = true },
    }, obj(
        &.{ field("id", str, true), field("closed", notify_reason, true) },
    ), .read, notify_errors, "Withdraw a notification the caller posted; it stays in the " ++
        "history. Only its poster may, with no other right; the server's own (such as a fold) " ++
        "stay."),
    chromeVerb("notify.read", &.{
        .{ .name = "id", .summary = "Notification ID", .type = str, .required = true },
    }, obj(
        &.{ field("id", str, true), field("read", boolean, true) },
    ), .write, notify_errors, "Mark a notification read for every screen. Needs write on " ++
        "notify:root (inside server:root)."),
    chromeVerb("notify.invoke", &.{
        .{ .name = "id", .summary = "Notification ID", .type = str, .required = true },
        .{
            .name = "action",
            .summary = "A declared action's id, or open: focus the pane it is about (its " ++
                "subject, else its source) on the caller's screen",
            .type = str,
            .default = "\"open\"",
        },
        .{
            .name = "ticket",
            .summary = "A screen ticket ({ticket}, spent): open moves that screen instead of " ++
                "the caller's",
            .type = str,
        },
        .{
            .name = "from_pane",
            .summary = "Instead of a ticket: open moves every screen viewing this pane (a popup " ++
                "passes its own). Needs write on it and on each of those screens",
            .type = str,
        },
    }, obj(
        &.{ field("id", str, true), field("action", str, true), field("screen", str, false) },
    ), .write, notify_invoke_errors, "Act on an open notification: readers of it get " ++
        "notify.action_invoked with the action and the screen, and it closes with reason " ++
        "action. open also moves the screen to the pane: the ticket's, every screen viewing " ++
        "from_pane, else the caller's own. A pane on a workspace pinned to a screen of its " ++
        "session (screens.pins) moves that screen instead, which needs write on it. Needs write " ++
        "on notify:root (inside server:root)."),
    chromeVerb("notify.dnd", &.{
        .{
            .name = "set",
            .summary = "Turn do-not-disturb on, off or over; absent reports it",
            .type = .{ .kind = .string, .choices = &.{ "on", "off", "toggle" } },
        },
        .{
            .name = "for",
            .summary = "With set turning it on: end it by itself after this long, such as 90s, " ++
                "30m, 2h or 1d (at most 30 days)",
            .type = str,
        },
    }, obj(
        &.{ field("dnd", boolean, true), field("until_ms", int, false) },
    ), .read, notify_errors, "Report or set do-not-disturb, the same for every screen and kept " ++
        "across a restart: while it is on only critical notifications show as toasts or are " ++
        "forwarded. Others are still kept and counted. Setting it needs write on notify:root " ++
        "(inside server:root)."),
} ++ key_verbs;

// Key binds.
const key_reg_bind = obj(&.{
    .{
        .name = "map",
        .summary = "The map: root (always on, the default), main (what a leader opens), or " ++
            "another the user enters with map <name>",
        .type = str,
    },
    .{
        .name = "keys",
        .summary = "Key sequence: Kitty names joined with + (mod+g, ctrl+space, %), keys " ++
            "separated by spaces",
        .type = str,
        .required = true,
    },
    .{
        .name = "do",
        .summary = "An action name (a verb when it has a dot), or map <name> [once|pass]",
        .type = str,
    },
    .{
        .name = "args",
        .summary = "The action's params as JSON object text; {pane}, {workspace}, {session}, " ++
            "{ticket} replace whole string values; {pane?}, {workspace?}, {session?} drop out " ++
            "when the screen has no value",
        .type = str,
    },
    .{
        .name = "exec",
        .summary = "An argv the screen runs with no shell, no stdin/stdout and no venomx token; " ++
            "placeholders replace whole elements only",
        .type = array(str),
    },
    .{
        .name = "emit",
        .summary = "true instead of do or exec: the key emits keys.invoked for the registrant",
        .type = boolean,
    },
    .{ .name = "label", .summary = "What the menu shows, 1-40 bytes", .type = str },
    .{
        .name = "short",
        .summary = "The label's short form for narrow screens, 1-40 bytes",
        .type = str,
    },
    .{
        .name = "section",
        .summary = "The menu column, 1-40 bytes: move, panes, go, system or a new one; without " ++
            "one, its level's label",
        .type = str,
    },
    .{
        .name = "when",
        .summary = "Active only while the focused pane has all these tags",
        .type = tag_map,
    },
});

const key_reg_label = obj(
    &.{
        .{ .name = "map", .summary = "The map; root by default", .type = str },
        field("keys", str, true),
        field("label", str, true),
        field("section", str, false),
    },
);

const key_source: s.Type = .{ .kind = .string, .choices = &.{ "builtin", "registered", "config" } };
const key_state: s.Type = .{ .kind = .string, .choices = &.{ "active", "overridden", "dimmed" } };

const key_bind = obj(&.{
    field("map", str, true),
    .{
        .name = "keys",
        .summary = "The key sequence, variables substituted",
        .type = str,
        .required = true,
    },
    .{
        .name = "do",
        .summary = "An action name (a verb when it has a dot), map <name> [once|pass], or send",
        .type = str,
    },
    .{ .name = "args", .summary = "The action's params, as JSON object text", .type = str },
    field("exec", array(str), false),
    .{
        .name = "unbind",
        .summary = "A config bind of false: the keys reach the pane",
        .type = boolean,
    },
    field("label", str, false),
    field("short", str, false),
    field("section", str, false),
    field("source", key_source, true),
    .{ .name = "owner", .summary = "Who registered it", .type = str },
    .{
        .name = "when",
        .summary = "Its scope: active only while the focused pane has these tags",
        .type = tag_map,
    },
    .{
        .name = "state",
        .summary = "active; overridden (by names the bind kept); dimmed: the pane's tags rule " ++
            "it out",
        .type = key_state,
        .required = true,
    },
    field(
        "by",
        obj(
            &.{
                field("keys", str, true),
                field("source", key_source, true),
                field("owner", str, false),
            },
        ),
        false,
    ),
    .{
        .name = "reachable",
        .summary = "false when no key enters its map with the config as it is (main with no " ++
            "leader)",
        .type = boolean,
        .required = true,
    },
});

const key_level = obj(
    &.{
        field("map", str, true),
        field("keys", str, true),
        field("label", str, true),
        field("section", str, false),
        .{
            .name = "state",
            .summary = "dimmed while no active bind is under it",
            .type = key_state,
            .required = true,
        },
    },
);

const key_shadow = obj(&.{
    .{
        .name = "kind",
        .summary = "overlap: two binds of one source; override: a higher source wins",
        .type = .{ .kind = .string, .choices = &.{ "overlap", "override" } },
        .required = true,
    },
    field("map", str, true),
    .{ .name = "keys", .summary = "The bind dropped", .type = str, .required = true },
    field("source", key_source, true),
    field("owner", str, false),
    .{ .name = "by_keys", .summary = "The bind kept over it", .type = str, .required = true },
    field("by_source", key_source, true),
    field("by_owner", str, false),
});

const key_hint = obj(&.{
    .{
        .name = "key",
        .summary = "The key, as a bind writes it (shift+tab, ctrl+n, g g)",
        .type = str,
        .required = true,
    },
    .{ .name = "label", .summary = "What it does, 1-40 bytes", .type = str, .required = true },
    .{
        .name = "short",
        .summary = "The label's short form for narrow screens, 1-40 bytes",
        .type = str,
    },
});

const key_surface = obj(&.{
    .{
        .name = "surface",
        .summary = "copy, copy search, command, keys, workspaces or sessions",
        .type = str,
        .required = true,
    },
    .{ .name = "keys", .summary = "The key, as a bind writes it", .type = str, .required = true },
    .{ .name = "label", .summary = "What it does there", .type = str, .required = true },
});

const key_app = obj(&.{
    .{ .name = "app", .summary = "The app id (a pane's app tag)", .type = str, .required = true },
    .{
        .name = "pass",
        .summary = "Root keys the app gets as typed while it has focus",
        .type = array(str),
        .required = true,
    },
    .{
        .name = "hints",
        .summary = "Hints the config gives the app",
        .type = array(key_hint),
        .required = true,
    },
});

const key_name: s.Field = .{
    .name = "name",
    .summary = "Registration name: the caller's namespace; the owner principal may use any name " ++
        "but venomx",
    .type = str,
    .required = true,
};

const key_errors = chromeErrors(&.{
    .{
        .code = "invalid_params.bindings",
        .summary = "Bad name, bind or label (key syntax, not exactly one of do, exec and emit, " ++
            "unknown action, args not a JSON object, spliced placeholder, two of its binds " ++
            "overlap)",
        .data = obj(&.{ field("param", str, true), field("reason", str, true) }),
    },
    .{
        .code = "denied.namespace",
        .summary = "The name is not the caller's namespace; the owner principal may use any " ++
            "name but venomx, which is built in",
        .data = obj(&.{ field("id", str, true), field("namespace", str, true) }),
    },
    .{
        .code = "conflict.key",
        .summary = "Another registrant (holder) holds the keys in that map for a pane both " ++
            "binds can match, or 32 registrations exist",
        .data = obj(
            &.{ field("map", str, true), field("keys", str, true), field("holder", str, true) },
        ),
    },
    .{
        .code = "not_found.keys",
        .summary = "No registration has this name (keys.emit: or it has no emit bind for the keys)",
        .data = obj(&.{field("name", str, true)}),
    },
    .{ .code = "not_found.pane", .summary = "No such pane" },
    .{
        .code = "invalid_params.hints",
        .summary = "A hint's key does not parse, a label or short is not 1-40 bytes, or over 32 " ++
            "hints",
        .data = obj(&.{field("param", str, true)}),
    },
    .{
        .code = "denied.capture",
        .summary = "capture from a pane other than the caller's own, or one that is not a popup " ++
            "a key opened",
        .data = obj(&.{field("pane", str, true)}),
    },
    .{
        .code = "invalid_params.pane",
        .summary = "The caller runs in no pane and gave none",
        .data = obj(&.{field("param", str, true)}),
    },
});

const emit_errors = [_]s.ErrorDecl{
    .{ .code = "not_found.workspace", .summary = "No such workspace" },
    .{ .code = "not_found.session", .summary = "No such session" },
};

const key_verbs = [_]s.Verb{
    chromeVerb("keys.register", &.{
        key_name,
        .{
            .name = "binds",
            .summary = "Binds: {map, keys, label, one of do (+ args), exec or emit=true, when}",
            .type = array(key_reg_bind),
        },
        .{
            .name = "labels",
            .summary = "Named levels: {map, keys, label, section}; one stays listed, dimmed " ++
                "while none of its binds is active",
            .type = array(key_reg_label),
        },
        .{
            .name = "bind",
            .summary = "connection: removed when the registering connection closes; daemon: " ++
                "kept until unregistered",
            .type = bind,
            .default = "\"connection\"",
        },
    }, obj(
        &.{
            field("name", str, true),
            field("layer", str, true),
            field("shadowed", array(key_shadow), true),
        },
    ), .write, key_errors, "Register key binds and level labels under a name, replacing what " ++
        "that name registered before. A key another registrant holds is refused (conflict.key). " ++
        "A registered bind beats a built-in one; a config bind beats it, and shadowed lists " ++
        "those. A principal uses its own namespace as the name; the owner principal may use any " ++
        "name but venomx, and with bind=daemon its binds have no expiry. Another principal's " ++
        "binds go when that principal is revoked or expires. Needs write on keys:root (inside " ++
        "server:root)."),
    chromeVerb("keys.emit", &.{
        .{
            .name = "name",
            .summary = "A registration with an emit bind for keys",
            .type = str,
            .required = true,
        },
        .{
            .name = "keys",
            .summary = "The bind's keys, as registered",
            .type = str,
            .required = true,
        },
        .{ .name = "pane", .summary = "The focused pane; omitted when none", .type = str },
        .{
            .name = "workspace",
            .summary = "The shown workspace, used when no pane is given",
            .type = str,
        },
        .{
            .name = "session",
            .summary = "The shown session, used when neither pane nor workspace is given",
            .type = str,
        },
        .{
            .name = "ticket",
            .summary = "The pressing screen's {ticket}, passed on in keys.invoked for " ++
                "screen.focus or screen.switch",
            .type = str,
        },
    }, obj(
        &.{
            field("name", str, true),
            field("keys", str, true),
            field("pane", str, false),
            field("workspace", str, false),
            field("session", str, true),
            field("ticket", str, false),
        },
    ), .write, key_errors ++ screen_errors[0..1] ++ emit_errors, "Emit keys.invoked for an emit " ++
        "bind: what a screen sends when such a key is pressed. Give the focused pane, else (on " ++
        "an empty workspace) the workspace, else the session; needs write on the one given. " ++
        "keys.invoked goes out on the session and carries the pane and workspace when known. A " ++
        "ticket must be one this connection minted and still valid (without one, keys.invoked " ++
        "carries none)."),
    chromeVerb("keys.hint", &.{
        .{ .name = "pane", .summary = "The pane; by default the caller's own", .type = str },
        .{
            .name = "hints",
            .summary = "The pane's hints, replacing those set before; none clears them",
            .type = array(key_hint),
        },
        .{
            .name = "capture",
            .summary = "The app waits for the next key: the screen hands it over whatever it " ++
                "binds (one key; esc cancels; never the lock, unlock and quit keys)",
            .type = boolean,
        },
    }, obj(
        &.{ pane, field("hints", array(key_hint), true), field("capture", boolean, true) },
    ), .write, key_errors, "Name the keys an app reads itself, for its own pane: the key line " ++
        "shows them under the app's name while the pane has focus, and the every-key menu lists " ++
        "them. Display only: the keys still reach the app. With capture, a popup asks for the " ++
        "next key: the screen whose focus it has sends it the next key even when the screen " ++
        "binds it, then the wait ends; esc ends it too, and the keys that lock, unlock or quit " ++
        "still do so. Only the program of a popup a key opened may capture, for its own pane " ++
        "(denied.capture). Needs write on the pane, which a pane holds on itself."),
    chromeVerb(
        "keys.unregister",
        &.{key_name},
        empty,
        .write,
        key_errors,
        "Remove the binds and labels registered under the caller's namespace; the owner " ++
            "principal may remove any registration. Needs write on keys:root (inside server:root).",
    ),
    chromeVerb(
        "keys.list",
        &.{
            .{
                .name = "pane",
                .summary = "Resolve for this pane: binds its tags rule out are dimmed",
                .type = str,
            },
        },
        obj(&.{
            field("mod", str, true),
            field("leader", str, false),
            field("start", str, true),
            field("menu_delay_ms", int, true),
            field("timeout_ms", int, true),
            field("revision", int, true),
            field("binds", array(key_bind), true),
            field("levels", array(key_level), true),
            .{
                .name = "apps",
                .summary = "keys.app from the config: the root keys each app keeps and the " ++
                    "hints given it",
                .type = array(key_app),
                .required = true,
            },
            .{
                .name = "hints",
                .summary = "With pane: the hints its app set with keys.hint",
                .type = array(key_hint),
            },
            .{
                .name = "surfaces",
                .summary = "The keys of venomx's own surfaces (copy mode, the command prompt, " ++
                    "the pickers), fixed",
                .type = array(key_surface),
                .required = true,
            },
        }),
        .read,
        key_errors,
        "List every bind of every map in one flat list (built-in, registered, config), " ++
            "resolved: for one key in one map config beats registered beats built-in, and each " ++
            "bind says whether it is active, overridden (and by which bind) or dimmed for the " ++
            "pane.",
    ),
};

// Floating panes, popups, presets and placement intent.
pub const anchor_type: s.Type = .{
    .kind = .string,
    .choices = &.{
        "center",
        "top",
        "bottom",
        "left",
        "right",
        "top_left",
        "top_right",
        "bottom_left",
        "bottom_right",
    },
};

pub const border_type: s.Type = .{
    .kind = .string,
    .choices = &.{ "none", "single", "rounded", "heavy" },
};

const layer_type: s.Type = .{
    .kind = .string,
    .choices = &.{ "tile", "float", "popup", "drawer" },
};

const slot_type: s.Type = .{ .kind = .string, .choices = &.{ "left", "right" } };

/// A drawer pane's session and side (pane.created, pane snapshots).
const drawer_wire = obj(
    &.{
        field("session", str, true),
        field("slot", slot_type, true),
        field("min_width", cells, false),
        field("max_width", cells, false),
    },
);

const offset: s.Type = .{ .kind = .integer, .min = -4096, .max = 4096 };
const cells: s.Type = .{ .kind = .integer, .min = 1, .max = 65535 };
const cols_or_zero: s.Type = .{ .kind = .integer, .min = 0, .max = 65535 };

const geometry_fields = [_]s.Field{
    .{
        .name = "width",
        .summary = "Cells (\"80\") or percent of the workspace area (\"60%\"); overrides the " ++
            "preset",
        .type = str,
    },
    .{
        .name = "height",
        .summary = "Cells (\"24\") or percent of the workspace area (\"60%\"); overrides the " ++
            "preset",
        .type = str,
    },
    .{
        .name = "anchor",
        .summary = "Where the rectangle sits in the workspace area",
        .type = anchor_type,
    },
    .{ .name = "x", .summary = "Column offset from the anchor", .type = offset },
    .{ .name = "y", .summary = "Row offset from the anchor", .type = offset },
    .{
        .name = "min_cols",
        .summary = "Below this many columns the screen shows the float full-workspace",
        .type = cells,
    },
    .{
        .name = "min_rows",
        .summary = "Below this many rows the screen shows the float full-workspace",
        .type = cells,
    },
    .{
        .name = "full_below",
        .summary = "Under this many columns the screen shows the float full-workspace, whatever " ++
            "its own size; 0: never",
        .type = cols_or_zero,
    },
    .{ .name = "border", .summary = "Border drawn by the screen", .type = border_type },
    .{
        .name = "title",
        .summary = "Border title (at most 128 bytes); default: the pane's OSC 2 title",
        .type = str,
    },
};

const preset_param: s.Field = .{
    .name = "preset",
    .summary = "Float preset <namespace>.<name> (floats.presets in config, or floats.register); " ++
        "prefer it to raw sizes. Unknown presets fall back to floats.default",
    .type = str,
};

const placement_params = [_]s.Field{preset_param} ++ geometry_fields;

pub const float_wire = obj(&.{
    field(
        "preset",
        str,
        false,
    ),
    field("width", str, true),
    field("height", str, true),
    field(
        "anchor",
        anchor_type,
        true,
    ),
    field("x", offset, true),
    field("y", offset, true),
    field(
        "min_cols",
        cells,
        true,
    ),
    field("min_rows", cells, true),
    field(
        "border",
        border_type,
        true,
    ),
    field("title", str, false),
    field("full_below", cols_or_zero, false),
    field("z", int, true),
});

const geometry_error: s.ErrorDecl = .{
    .code = "invalid_params.geometry",
    .summary = "An unparsable size, offset, title or preset name",
    .data = obj(&.{field("param", str, true)}),
};

const layer_error: s.ErrorDecl = .{
    .code = "conflict.layer",
    .summary = "The pane's layer does not allow this (split a float, place a popup, raise a " ++
        "tiled pane)",
    .data = obj(&.{field("layer", layer_type, true)}),
};

const ticket_error: s.ErrorDecl = .{
    .code = "denied.popup_ticket",
    .summary = "No valid popup ticket: missing, unknown, spent, expired, minted for another " ++
        "screen, or held by a bind's registrant",
    .data = obj(
        &.{
            field(
                "reason",
                .{
                    .kind = .string,
                    .choices = &.{ "missing", "unknown", "expired", "screen", "holder" },
                },
                true,
            ),
        },
    ),
};

const screen_error: s.ErrorDecl = .{
    .code = "not_found.screen",
    .summary = "The ticket's screen has detached, no connected screen has the id or name, or " ++
        "none is connected",
    .data = obj(&.{field("screen", str, true)}),
};

const float_errors = tagged_spawn_errors ++ [_]s.ErrorDecl{ geometry_error, layer_error };

const popup_errors = float_errors ++
    [_]s.ErrorDecl{
        ticket_error,
        screen_error,
        .{
            .code = "not_found.viewer",
            .summary = "Without a ticket: no screen is showing the caller's pane",
            .data = obj(&.{pane}),
        },
        .{
            .code = "conflict.popup_open",
            .summary = "Without a ticket: the caller's pane already has a popup open",
            .data = obj(&.{ pane, field("popup", str, true) }),
        },
    };

const scope_param: s.Field = .{
    .name = "scope",
    .summary = "screen (default): the ticket's screen only, or without a ticket the screens " ++
        "showing the caller's pane; global: owned by no workspace or session, shown and hidden " ++
        "per screen",
    .type = .{ .kind = .string, .choices = &.{ "screen", "global" } },
    .default = "\"screen\"",
};

const near_param: s.Field = .{
    .name = "near",
    .summary = "Placement intent: split the largest live tiled pane of the session whose tags " ++
        "match all of these, falling back to the given target",
    .type = tag_map,
};

const open_errors = tagged_spawn_errors ++
    [_]s.ErrorDecl{
        geometry_error,
        .{
            .code = "invalid_params.target",
            .summary = "No session to open in: no session or workspace param, no caller pane " ++
                "and no screen",
            .data = reasoned(str, &.{"missing"}),
        },
        screen_ticket_error,
        screen_error,
    };

const number_param: s.Field = .{
    .name = "number",
    .summary = "The workspace number (1-999); default: the session's lowest free one. Without " ++
        "argv a workspace with this number is the answer when there is one; with argv the " ++
        "program fills it while it has no tiled pane",
    .type = .{ .kind = .integer, .min = 1, .max = 999 },
};

const workspace_create: s.Verb = blk: {
    var v = taggedSpawnVerb(
        "workspace.create",
        &(.{ session, name_param, number_param } ++ spawn_params ++ .{
            program_param,
            on_exit_param,
            near_param,
            restore_param,
            restore_env_param,
        }),
        "Create a workspace, numbered with the session's lowest free number unless number is " ++
            "given. With argv it runs argv directly (no shell): cwd must be absolute; env " ++
            "applies after env_unset on the server's environment; the executable is found on " ++
            "the child's final PATH; VENOMX_* is reserved; on_exit=remove removes the pane when " ++
            "its process exits. Without argv the workspace starts empty, and it is removed once " ++
            "a screen that showed it shows another workspace while it is still empty; one no " ++
            "screen has shown stays until workspace.remove.",
    );
    var params = v.params[0..v.params.len].*;
    for (&params) |*p| if (@import("std").mem.eql(u8, p.name, "argv")) {
        p.required = false;
    };
    const fixed = params;
    v.params = &fixed;
    v.result = obj(
        &.{
            workspace,
            session,
            number,
            field("name", str, false),
            field("created", boolean, false),
            field("pane", str, false),
            field("principal", str, false),
            field("pid", int, false),
        },
    );
    break :blk v;
};

const pane_open: s.Verb = .{
    .name = "pane.open",
    .summary = "Start an app and let the server place it, running argv directly (no shell) like " ++
        "pane.split. The session is the session param, the pane param's, the workspace param's, " ++
        "the caller's pane's, or the most recently active screen's. The workspace is the pane " ++
        "param's, the near match's, the workspace param (an ID, a number or a name in the " ++
        "session; a number or name is created when missing), the caller pane's, the one the " ++
        "session's most recently active screen shows, the session's lowest, or a new one. " ++
        "Without overrides the pane tiles: it splits the pane param (a live tile) or the near " ++
        "match, else the workspace's largest tiled pane, on axis, else along its longer side (a " ++
        "cell counts as twice as tall as wide), the new pane second. The first matching config " ++
        "rule (rules) sets each of layer, float, workspace, screen and stashed the call does " ++
        "not give (a workspace, screen, pane or near param drops the rule's workspace and " ++
        "screen; a rule's screen, while connected and showing the session, beats its " ++
        "workspace); layer, float and stashed override the placement. The pane and " ++
        "workspace params are alternatives: giving both fails with invalid_params, before " ++
        "anything starts, unless rules_first. With rules_first, the pane and on_exit params " ++
        "are the caller's defaults: a matching rule's workspace or screen beats pane, and its " ++
        "on_exit beats on_exit (a launchpad passes them so).",
    .params = &([_]s.Field{
        .{
            .name = "session",
            .summary = "The session to open in; default: the workspace param's, the caller " ++
                "pane's, or the most recently active screen's",
            .type = str,
        },
        .{
            .name = "workspace",
            .summary = "Workspace ID, number or name in the session (a number or name is " ++
                "created when missing); default: the caller pane's workspace, else the one the " ++
                "session's most recently active screen shows",
            .type = str,
        },
        .{
            .name = "screen",
            .summary = "A screen's name or ID: open on the workspace it shows (its session is " ++
                "the default session). Ignored when no such screen is connected, or it shows " ++
                "another session than the session param. A workspace param beats it",
            .type = str,
        },
        .{
            .name = "pane",
            .summary = "Open next to this pane: a live tiled pane is split along its longer " ++
                "side (as a near match is), else its workspace places the new pane; its session " ++
                "and workspace are the target's. Needs spawn on the pane; near is then ignored. " ++
                "Not with workspace, unless rules_first",
            .type = str,
        },
        .{
            .name = "axis",
            .summary = "How a tile splits the pane it opens next to: cols puts the new pane to " ++
                "its right, rows below it; default: along that pane's longer side. Ignored when " ++
                "the pane does not tile or splits nothing",
            .type = axis,
        },
        .{
            .name = "ticket",
            .summary = "Single-use screen ticket, valid 10 s, from a binding's {ticket}: the " ++
                "pane belongs to that screen. It is admitted on the screen's rights, gets the " ++
                "grants a pane opened from the screen's keys gets (no grants param), and " ++
                "outlives the caller's pane and process. Default session and workspace: the " ++
                "ticket's",
            .type = str,
        },
    } ++ spawn_params ++ [_]s.Field{
        program_param,
        on_exit_param,
        near_param,
        .{
            .name = "rules_first",
            .summary = "A matching config rule's workspace or screen beats the pane param, and " ++
                "its on_exit beats the on_exit param",
            .type = boolean,
        },
        .{
            .name = "layer",
            .summary = "tile (default) or float; default float when float is given",
            .type = .{ .kind = .string, .choices = &.{ "tile", "float" } },
        },
        .{
            .name = "float",
            .summary = "Float preset <namespace>.<name> for layer float; unknown presets fall " ++
                "back to floats.default",
            .type = str,
        },
        .{
            .name = "stashed",
            .summary = "Start the pane minimized (stashed: hidden, running) where it would have opened; " ++
                "pane.show shows it. Default: the first matching config rule's stashed, else false",
            .type = boolean,
        },
        restore_param,
        restore_env_param,
        tags_param,
    }),
    .result = obj(
        &.{
            pane,
            workspace,
            session,
            field("principal", str, true),
            field("pid", int, true),
            field("layer", .{ .kind = .string, .choices = &.{ "tile", "float" } }, true),
            field("stashed", boolean, false),
        },
    ),
    .grant = .spawn,
    .errors = &open_errors,
};

const stash_param: s.Field = .{
    .name = "stash",
    .summary = "Create the pane stashed: hidden from the workspace, running, shown later with " ++
        "pane.show",
    .type = boolean,
    .default = "false",
};

const stashed_error: s.ErrorDecl = .{
    .code = "conflict.stashed",
    .summary = "The pane is stashed; show it first",
};

/// Grows with every stash of the server, so every screen lists the stashed
/// panes in one order.
const stash_order: s.Field = .{
    .name = "stash_order",
    .summary = "When the pane was stashed, among all stashes: the highest was stashed last",
    .type = int,
};

const stash_result = obj(&.{ pane, workspace, field("stashed", boolean, true) });

const stash_errors = [_]s.ErrorDecl{
    .{ .code = "not_found.pane", .summary = "No such pane" },
    .{ .code = "denied.write", .summary = "The caller cannot write the pane's workspace" },
    .{ .code = "unavailable.shutdown", .summary = "The server is stopping" },
    .{ .code = "conflict.removing", .summary = "The pane or its workspace is being removed" },
    layer_error,
};

const place_errors = [_]s.ErrorDecl{
    .{ .code = "not_found.pane", .summary = "No such pane" },
    .{ .code = "denied.write", .summary = "The caller cannot write the pane's workspace" },
    .{ .code = "unavailable.shutdown", .summary = "The server is stopping" },
    .{ .code = "unsupported.result_size", .summary = "The reply exceeds max_frame" },
    .{ .code = "conflict.removing", .summary = "The pane or its workspace is being removed" },
    .{
        .code = "invalid_params.place",
        .summary = "Neither or both of float and tile, or a bad tile target or axis",
        .data = obj(&.{field("param", str, true)}),
    },
    geometry_error,
    layer_error,
};

const resize_errors = [_]s.ErrorDecl{
    .{ .code = "not_found.pane", .summary = "No such pane" },
    .{ .code = "denied.write", .summary = "The caller cannot write the pane's workspace" },
    .{ .code = "unavailable.shutdown", .summary = "The server is stopping" },
    .{ .code = "conflict.removing", .summary = "The pane or its workspace is being removed" },
    layer_error,
};

const ratio_type: s.Type = .{ .kind = .integer, .min = 1, .max = 9999 };

const ratio_param: s.Field = .{
    .name = "ratio",
    .summary = "The source pane's share of the new split, in 1/10000 (2500 leaves the new pane " ++
        "three quarters); default: equal shares",
    .type = ratio_type,
};

/// A `workspace.apply` tree node, nested `depth` more splits deep. Format 1 has
/// no recursive types, so the nesting is bounded.
fn applyNode(comptime depth: usize) s.Type {
    const leaf = [_]s.Field{
        .{
            .name = "argv",
            .summary = "Leaf: program and arguments, run directly with no shell",
            .type = array(str),
        },
        .{
            .name = "pane",
            .summary = "First leaf only, filling a workspace: the workspace's lone tiled pane, " ++
                "kept in place",
            .type = str,
        },
        program_param,
        spawn_params[4],
        spawn_params[5],
        spawn_params[6],
        tags_param,
        .{
            .name = "on_exit",
            .summary = "Leaf: keep (default), remove or keep_failed (remove only after exit " ++
                "code 0) the pane when its process exits",
            .type = .{ .kind = .string, .choices = on_exit_choices },
        },
        .{
            .name = "stash",
            .summary = "Leaf: create the pane stashed (hidden, running), its slot in this place",
            .type = boolean,
        },
        restore_param,
        restore_env_param,
    };

    if (depth == 0) return obj(&leaf);
    const split = [_]s.Field{
        .{
            .name = "axis",
            .summary = "Split: cols puts the children side by side, rows one above the other",
            .type = axis,
        },
        .{
            .name = "ratio",
            .summary = "Split: the first child's share in 1/10000; default: equal shares",
            .type = ratio_type,
        },
        .{
            .name = "children",
            .summary = "Split: exactly two nodes, first then second",
            .type = array(applyNode(depth - 1)),
        },
    };

    return obj(&(leaf ++ split));
}

const apply_errors = tagged_spawn_errors ++ [_]s.ErrorDecl{
    .{
        .code = "invalid_params.tree",
        .summary = "A tree node is malformed; data.path names it (child indexes joined by dots, " ++
            "empty for the root)",
        .data = obj(
            &.{
                field("param", str, true),
                field("path", str, true),
                field(
                    "reason",
                    .{
                        .kind = .string,
                        .choices = &.{
                            "object",
                            "exclusive",
                            "children",
                            "axis",
                            "ratio",
                            "misplaced",
                            "argv",
                            "pane",
                            "count",
                        },
                    },
                    true,
                ),
            },
        ),
    },
    .{
        .code = "invalid_params.target",
        .summary = "Neither or both of session and workspace",
        .data = reasoned(str, &.{ "missing", "exclusive" }),
    },
};

const swap_errors = resize_errors ++ [_]s.ErrorDecl{
    .{
        .code = "conflict.workspace",
        .summary = "The panes are in different workspaces",
        .data = obj(&.{workspace}),
    },
};

const move_errors = [_]s.ErrorDecl{
    .{ .code = "not_found.pane", .summary = "No such pane" },
    .{
        .code = "not_found.workspace",
        .summary = "No such workspace id, or not a workspace of session",
    },
    .{ .code = "not_found.session", .summary = "No such session" },
    .{
        .code = "denied.write",
        .summary = "The caller cannot write the pane's workspace, or the target workspace (its " ++
            "session when it is created)",
    },
    .{ .code = "unavailable.shutdown", .summary = "The server is stopping" },
    .{ .code = "unsupported.result_size", .summary = "The reply exceeds max_frame" },
    .{
        .code = "conflict.removing",
        .summary = "The pane or a workspace or session involved is being removed",
    },
    stashed_error,
    layer_error,
};

const apply_verbs = [_]s.Verb{
    .{
        .name = "workspace.apply",
        .summary = "Build a workspace from a split tree in one call. tree is a node: a split " ++
            "{axis: cols|rows, ratio?, children: [first, second]} or a leaf {argv, program?, " ++
            "cwd?, env?, env_unset?, tags?, on_exit?, stash?, restore?}; ratio is the first " ++
            "child's share in 1/10000. With session it creates a new workspace; with workspace " ++
            "it fills a workspace holding one tiled pane, which the tree names as its first " ++
            "leaf {pane: id}. Leaves run directly (no shell) like pane.split, at cols x rows " ++
            "until a screen resizes them; stash=true leaves start hidden with their slot kept " ++
            "for pane.show. The result lists every leaf's pane in leaf order with its path " ++
            "(child indexes joined by dots). A leaf that fails to start ends the call with its " ++
            "error and leaves the panes already made.",
        .params = &.{
            .{
                .name = "session",
                .summary = "Create a new workspace in this session; give exactly one of session " ++
                    "or workspace",
                .type = str,
            },
            .{
                .name = "workspace",
                .summary = "Fill this workspace, which holds one tiled pane; give exactly one " ++
                    "of session or workspace",
                .type = str,
            },
            name_param,
            spawn_params[1],
            spawn_params[2],
            .{
                .name = "tree",
                .summary = "The layout: nested splits and leaves, at most 5 splits deep and 32 " ++
                    "leaves",
                .type = applyNode(5),
                .required = true,
            },
        },
        .result = obj(
            &.{
                workspace,
                session,
                field(
                    "panes",
                    array(
                        obj(&.{ field("path", str, true), pane, field("stashed", boolean, false) }),
                    ),
                    true,
                ),
            },
        ),
        .grant = .spawn,
        .errors = &apply_errors,
    },
    .{
        .name = "pane.set_restore",
        .summary = "Change what restoring a checkpoint does with a pane: restore=relaunch " ++
            "starts its saved spawn spec again, archive shows it as an exited archive; argv " ++
            "replaces the command a relaunch runs (for example a resume command learned after " ++
            "the start; program is dropped, cwd and environment stay). restore_env replaces the " ++
            "names of the env variables a checkpoint keeps for the pane; their values come from " ++
            "the env the pane was started with (a restored archive has only those its " ++
            "checkpoint kept). Give restore, argv, restore_env or several. A pane with no saved " ++
            "spec (created without restore=relaunch) needs argv, and its relaunch runs with no " ++
            "saved cwd or environment.",
        .params = &.{
            pane,
            .{ .name = "restore", .summary = "archive or relaunch", .type = restore_type },
            .{
                .name = "argv",
                .summary = "The program and arguments a relaunch runs, directly with no shell",
                .type = array(str),
            },
            .{
                .name = "restore_env",
                .summary = "Names of env variables whose values a checkpoint keeps, on top of " ++
                    "recovery.env_keep; [] keeps only those",
                .type = array(str),
            },
        },
        .result = obj(
            &.{
                pane,
                field("restore", restore_type, true),
                field("argv", array(str), true),
                field("restore_env", array(str), true),
            },
        ),
        .grant = .write,
        .errors = &.{
            .{
                .code = "invalid_params.restore",
                .summary = "None of restore, argv and restore_env was given",
                .data = obj(&.{field("param", str, true)}),
            },
            .{
                .code = "invalid_params.env",
                .summary = "A restore_env name is invalid (syntax, count, duplicate, reserved " ++
                    "or credential-looking); data names its path",
                .data = reasoned(str, &spawn_check.env_reasons),
            },
            .{
                .code = "invalid_params.argv",
                .summary = "argv is empty, too long or holds NUL, or is missing for a pane with " ++
                    "no saved spec",
                .data = obj(&.{field("param", str, true)}),
            },
            .{ .code = "not_found.pane", .summary = "No such pane" },
            .{ .code = "denied.write", .summary = "The caller cannot write the pane" },
            .{ .code = "unsupported.result_size", .summary = "The reply exceeds max_frame" },
        },
    },
    .{
        .name = "pane.swap",
        .summary = "Exchange two tiled panes of one workspace in its split tree, for every " ++
            "screen; each takes the other's place and size.",
        .params = &.{
            pane,
            .{
                .name = "with",
                .summary = "The other pane, tiled in the same workspace",
                .type = str,
                .required = true,
            },
        },
        .result = obj(&.{ workspace, revision }),
        .grant = .write,
        .errors = &swap_errors,
    },
    .{
        .name = "pane.flip",
        .summary = "Turn the split holding a tiled pane between side by side (cols) and stacked " ++
            "(rows), for every screen; the split keeps its ratio unless a side would get fewer " ++
            "cells than its panes need. Fires workspace.layout_changed.",
        .params = &.{pane},
        .result = obj(&.{ workspace, revision }),
        .grant = .write,
        .errors = &(resize_errors ++ [_]s.ErrorDecl{
            .{
                .code = "conflict.no_split",
                .summary = "The pane is its workspace's only tiled pane",
            },
        }),
    },
    .{
        .name = "pane.move",
        .summary = "Move a pane to another workspace, of its session or of another one (the " ++
            "caller writes both). A tiled pane is tiled there by the dwindle rule, a float " ++
            "keeps its geometry. A workspace number nobody uses is created. The workspace it " ++
            "leaves goes when the move empties it and no screen shows it, unless it is the last " ++
            "of a session the pane leaves; an on_empty=remove session whose last pane leaves " ++
            "ends. Fires pane.moved.",
        .params = &.{
            pane,
            .{
                .name = "workspace",
                .summary = "The target: a workspace id, or a number (1-999) in session",
                .type = str,
                .required = true,
            },
            .{
                .name = "session",
                .summary = "The session of a workspace number; default: the pane's own",
                .type = str,
            },
        },
        .result = obj(
            &.{ pane, workspace, session, number, field("created", boolean, true) },
        ),
        .grant = .write,
        .errors = &move_errors,
    },
};

const stash_verbs = [_]s.Verb{
    .{
        .name = "pane.stash",
        .summary = "Minimize a tiled or floating pane: hide it from its workspace " ++
            "for every screen; its process keeps running at its PTY size and its attention still counts. A tiled pane " ++
            "remembers its slot for pane.show, a float its geometry. Popups don't stash. " ++
            "Stashing a stashed pane changes nothing.",
        .params = &.{pane},
        .result = stash_result,
        .grant = .write,
        .errors = &stash_errors,
    },
    .{
        .name = "pane.show",
        .summary = "Restore a stashed (minimized) pane to its old slot, or split the workspace's largest " ++
            "tiled pane when that slot is gone; a stashed float shows as a float with its " ++
            "geometry, above the others. Showing a shown pane changes nothing.",
        .params = &.{pane},
        .result = stash_result,
        .grant = .write,
        .errors = &stash_errors,
    },
};

const screen_ticket_param: s.Field = .{
    .name = "ticket",
    .summary = "Single-use screen ticket, valid 10 s, from a binding's {ticket} or a " ++
        "keys.invoked event; or give from_pane",
    .type = str,
};

const from_pane_param: s.Field = .{
    .name = "from_pane",
    .summary = "Instead of a ticket: the screens viewing this pane (e.g. $VENOMX_PANE). Needs " ++
        "write on it and on each of those screens (their session or the server)",
    .type = str,
};

/// `from_pane` of the popup and drawer toggles, which may always hide
/// themselves.
const from_pane_toggle_param: s.Field = .{
    .name = from_pane_param.name,
    .summary = from_pane_param.summary ++ "; a popup or drawer may always hide itself",
    .type = from_pane_param.type,
};

const not_screen: s.ErrorDecl = .{
    .code = "denied.screen",
    .summary = "The connection is not a screen: it has not said screen.hello",
};

const screen_ticket_error: s.ErrorDecl = .{
    .code = "denied.screen_ticket",
    .summary = "No valid screen ticket: unknown, spent, expired, minted for another screen, " ++
        "held by a bind's registrant, or already passed on",
    .data = obj(
        &.{
            field(
                "reason",
                .{
                    .kind = .string,
                    .choices = &.{ "unknown", "expired", "screen", "holder", "passed" },
                },
                true,
            ),
        },
    ),
};

const screen_errors = [_]s.ErrorDecl{
    screen_ticket_error,
    screen_error,
    .{
        .code = "not_found.viewer",
        .summary = "No screen is viewing the from_pane pane",
        .data = obj(&.{pane}),
    },
    .{
        .code = "denied.write",
        .summary = "The caller cannot write the from_pane pane or a screen viewing it",
    },
    .{ .code = "denied.read", .summary = "The caller cannot read the target" },
    .{ .code = "not_found.pane", .summary = "No such pane" },
    .{ .code = "not_found.session", .summary = "No such session" },
    stashed_error,
    layer_error,
    .{ .code = "unsupported.result_size", .summary = "The reply exceeds max_frame" },
};

/// `popup.toggle`: the target screen is named by at most one of ticket,
/// from_pane or screen.
const popup_toggle_errors = screen_errors ++ [_]s.ErrorDecl{screen_pick_error};

/// `screen.focus` and `screen.switch`: the target screen is named by
/// exactly one of screen, ticket or from_pane.
const screen_move_errors = screen_errors ++
    [_]s.ErrorDecl{
        .{
            .code = "invalid_params.screen",
            .summary = "Give exactly one of screen, ticket or from_pane",
            .data = obj(&.{field("param", str, true)}),
        },
    };

/// `screen.focus` and `screen.switch` `all`.
const move_all_param: s.Field = .{
    .name = "all",
    .summary = "Move every screen of the session the moved screens show, not only them",
    .type = boolean,
    .default = "false",
};

const screen_moved = obj(
    &.{
        field("screen", str, false),
        field("screens", array(str), false),
        session,
        field("workspace", str, false),
        field("pane", str, false),
    },
);

const size2 = obj(&.{ field("cols", int, true), field("rows", int, true) });
const screen_dim: s.Type = .{ .kind = .integer, .min = 0, .max = 65535 };

const screen_verbs = [_]s.Verb{
    .{
        .name = "screen.size",
        .summary = "Report this screen's view: the workspace it shows, its terminal size, the " ++
            "workspace area it lays panes out in (the terminal less the status and key lines), " ++
            "its focused pane, whether its host terminal has focus, its colour scheme and " ++
            "depth, the pane it zooms and the key map it is in. workspace.get lists the " ++
            "screens showing a workspace with these sizes, and its area as the smallest of " ++
            "theirs; a changed focus fires screen.focus_changed, a changed zoom " ++
            "screen.zoom_changed, a changed map screen.map_changed, a changed depth " ++
            "theme.changed with the screen. A screen that reports another workspace went " ++
            "there by itself: it swaps as screen.show does; a workspace pinned to another screen " ++
            "(screens.pins) goes to that screen instead, and this one is told to stay. A screen " ++
            "calls it whenever any of these changes. Screens only: the connection must have " ++
            "said screen.hello. Needs read on the workspace.",
        .params = &.{
            .{
                .name = "workspace",
                .summary = "The workspace the screen shows",
                .type = str,
                .required = true,
            },
            .{
                .name = "cols",
                .summary = "Terminal columns",
                .type = screen_dim,
                .required = true,
            },
            .{ .name = "rows", .summary = "Terminal rows", .type = screen_dim, .required = true },
            .{
                .name = "area_cols",
                .summary = "Workspace area columns",
                .type = screen_dim,
                .required = true,
            },
            .{
                .name = "area_rows",
                .summary = "Workspace area rows",
                .type = screen_dim,
                .required = true,
            },
            .{ .name = "pane", .summary = "The focused pane; omitted when none", .type = str },
            .{
                .name = "host_focused",
                .summary = "Whether the host terminal has focus",
                .type = boolean,
                .default = "true",
            },
            .{
                .name = "zoom",
                .summary = "The pane the screen zooms (shows alone over its workspace); omitted " ++
                    "when none",
                .type = str,
            },
            .{
                .name = "map",
                .summary = "The key map the screen is in (keys.maps: resize, lock, the leader's " ++
                    "main, ...); omitted when none",
                .type = str,
            },
            .{
                .name = "scheme",
                .summary = "The host terminal's colour scheme, as it reports it (CSI ? 996 n, " ++
                    "then CSI ? 997 ; n n on a change) or its background shows; omitted when " ++
                    "unknown. With theme.mode auto the theme is theme.dark or theme.light as " ++
                    "the latest report says",
                .type = theme_kind,
            },
            .{
                .name = "depth",
                .summary = "The colour depth the screen paints in, which theme.get reports for " ++
                    "it; the host's answers may raise it after screen.hello. Omitted: unchanged",
                .type = depth_type,
            },
            .{
                .name = "was",
                .summary = "The workspace the screen last reported or was told it shows " ++
                    "(screen.workspace_changed). When the server has since put another one on " ++
                    "it, the report was sent before the screen learnt of that: its workspace is " ++
                    "ignored",
                .type = str,
            },
        },
        .result = obj(&.{field("screen", str, true)}),
        .grant = .read,
        .errors = &.{
            not_screen,
            .{ .code = "denied.read", .summary = "The caller cannot read the workspace" },
            .{ .code = "not_found.workspace", .summary = "No such workspace" },
        },
    },
    .{
        .name = "screen.hello",
        .summary = "Name this connection's screen id (made on first use), the id screen.moved " ++
            "events carry. A screen calls it on connect so it can be moved before any ticket, " ++
            "even in a session with no workspace. popups: the global popups shown (true) or " ++
            "hidden (false) on the previous screen by popup.toggle or drawer.toggle since the " ++
            "move. Makes this connection a screen, which screen.size and screen.ticket need. " ++
            "The server remembers, per name, the session the screen showed last and its " ++
            "workspace in each session, also across restarts: the reply's workspace is the one " ++
            "the name showed last in this session. With start, the server picks the workspace " ++
            "the screen starts on and puts it there, so two screens joining at once never pick " ++
            "the same one: the one a taken-over screen showed, else its pinned default (made " ++
            "when missing), else the one its name showed last, else the lowest-numbered one no " ++
            "screen shows and not pinned to another screen, else a new empty one with the " ++
            "lowest free number. Needs the owner or a desktop (write on the server), and read " ++
            "on the session.",
        .params = &.{
            .{
                .name = "session",
                .summary = "The session the screen shows; omitted by a screen that shows one pane",
                .type = str,
            },
            .{
                .name = "name",
                .summary = "The screen's name; default: the lowest number (1, 2, ...) no " ++
                    "connected screen has. A name a connected screen has is refused unless take",
                .type = str,
            },
            .{
                .name = "take",
                .summary = "Take the name over from the connected screen that has it, which is " ++
                    "detached",
                .type = boolean,
                .default = "false",
            },
            .{
                .name = "recall",
                .summary = "Start in the session the name showed last: when that is another " ++
                    "session, the reply names it and the screen reconnects there as after " ++
                    "screen.switch",
                .type = boolean,
                .default = "false",
            },
            .{
                .name = "start",
                .summary = "Pick the workspace the screen starts on in the session and put it " ++
                    "there, named in the reply's start. Nothing is picked when the session has " ++
                    "no workspace; a new one is made only when the caller may write the session",
                .type = boolean,
                .default = "false",
            },
            .{
                .name = "previous",
                .summary = "The screen id this screen had before screen.switch or screen.focus " ++
                    "moved it to another session: the new connection keeps that id if the move " ++
                    "is under 5 s old, and starts on the workspace the move named",
                .type = str,
            },
            .{
                .name = "depth",
                .summary = "The colour depth the screen paints in, which theme.get reports for it",
                .type = depth_type,
                .default = "\"16\"",
            },
        },
        .result = obj(
            &.{
                field("screen", str, true),
                field("name", str, true),
                field("session", str, false),
                field("workspace", str, false),
                field("start", str, false),
                field(
                    "popups",
                    array(obj(&.{ field("pane", str, true), field("show", boolean, true) })),
                    true,
                ),
            },
        ),
        .grant = .write,
        .errors = &.{
            .{ .code = "denied.write", .summary = "The caller is neither the owner nor a desktop" },
            .{ .code = "denied.read", .summary = "The caller cannot read the session" },
            .{ .code = "not_found.session", .summary = "No such session" },
            .{
                .code = "invalid_params.name",
                .summary = "The name is empty, over 128 bytes, not UTF-8 or has control characters",
            },
            .{
                .code = "conflict.screen_name",
                .summary = "A connected screen has the name and take was not given",
                .data = obj(&.{ field("name", str, true), field("screen", str, true) }),
            },
        },
    },
    .{
        .name = "screen.list",
        .summary = "List the connected screens the caller may read, in screen order (the names " ++
            "config screens.order gives first, then the order they connected): each screen's id," ++
            " name, the session and workspace it shows (screen.workspace_changed reports a " ++
            "change), its terminal size, its focused pane and whether its host terminal has " ++
            "focus (screen.focus_changed reports a change), the pane it zooms " ++
            "(screen.zoom_changed reports a change) and the key map it is in " ++
            "(screen.map_changed reports a change). A screen's grants follow its session. " ++
            "Events report each screen coming and going; a screen moved by screen.switch keeps " ++
            "its id and fires screen.moved, not a detach.",
        .params = &.{},
        .result = obj(
            &.{
                field(
                    "screens",
                    array(
                        obj(
                            &.{
                                field("screen", str, true),
                                field("name", str, false),
                                field("session", str, false),
                                field("workspace", str, false),
                                field("cols", int, true),
                                field("rows", int, true),
                                field("pane", str, false),
                                field("host_focused", boolean, true),
                                field("zoom", str, false),
                                field("map", str, false),
                            },
                        ),
                    ),
                    true,
                ),
            },
        ),
        .grant = .read,
        .errors = &.{},
    },
    .{
        .name = "screen.show",
        .summary = "Put a workspace of its session on a screen in place, with no reconnect: the " ++
            "screen named by screen (an id or a name), the one that minted the ticket (spent), " ++
            "or every screen viewing from_pane. screen.workspace_changed tells each screen that " ++
            "changes. A workspace is on one screen of its session (config " ++
            "screens.same_workspace swap, the default): a screen that shows it already takes " ++
            "the workspace the target leaves, and of several screens viewing from_pane one gets " ++
            "it (one showing it already, else the one whose host terminal has focus, else the " ++
            "latest active); with mirror every target shows it. A workspace pinned to a screen " ++
            "of its session (screens.pins) goes to that screen alone, and one pinned elsewhere " ++
            "is not swapped onto another: that screen goes to a workspace nobody shows. Screens " ++
            "use it for their own workspace switches too, so the server always knows what each " ++
            "screen shows. Needs read on the workspace (write on the session for a new one), " ++
            "and write on the screen (screen), or on from_pane and every screen viewing it.",
        .params = &.{
            .{
                .name = "screen",
                .summary = "The screen's id or name; or give ticket or from_pane",
                .type = str,
            },
            screen_ticket_param,
            from_pane_param,
            .{
                .name = "workspace",
                .summary = "The workspace to show, in the screen's session: an id or a number; " ++
                    "a number nobody uses makes an empty workspace",
                .type = str,
                .required = true,
            },
        },
        .result = obj(
            &.{
                field("screens", array(str), true),
                session,
                workspace,
                number,
                field("created", boolean, true),
            },
        ),
        .grant = .read,
        .errors = &(screen_errors ++ [_]s.ErrorDecl{
            .{
                .code = "invalid_params.screen",
                .summary = "Give exactly one of screen, ticket or from_pane",
                .data = obj(&.{field("param", str, true)}),
            },
            .{
                .code = "not_found.workspace",
                .summary = "No such workspace, and not a number from 1 to 999",
            },
            .{
                .code = "conflict.session",
                .summary = "The workspace is in another session than the screen shows, or the " ++
                    "screen shows no session to number it in",
                .data = obj(&.{ field("screen", str, true), field("session", str, false) }),
            },
            .{ .code = "conflict.removing", .summary = "The session is being removed" },
        }),
    },
    .{
        .name = "screen.focus",
        .summary = "Move a screen to a pane: the screen named by screen (an id or a name), the " ++
            "one that minted the ticket (spent), or every screen viewing from_pane. It switches " ++
            "session and workspace as needed and focuses the pane. A pane on a workspace pinned " ++
            "to a screen of its session (screens.pins) moves that screen instead. With all, " ++
            "every other screen showing the session one of them shows moves to the pane's " ++
            "session too, each to the workspace its name showed there last unless another " ++
            "screen shows it or is landing on it. Needs read on the pane, and write on the " ++
            "screen (screen), or on from_pane and every screen viewing it, and with all on " ++
            "every other screen that moves.",
        .params = &.{
            .{
                .name = "screen",
                .summary = "The screen's id or name; or give ticket or from_pane",
                .type = str,
            },
            screen_ticket_param,
            from_pane_param,
            .{
                .name = "pane",
                .summary = "The pane to focus; not stashed, not a popup",
                .type = str,
                .required = true,
            },
            move_all_param,
        },
        .result = screen_moved,
        .grant = .read,
        .errors = &screen_move_errors,
    },
    .{
        .name = "screen.switch",
        .summary = "Move a screen to another session: the screen named by screen (an id or a " ++
            "name), the one that minted the ticket (spent), or every screen viewing from_pane. " ++
            "With all, every other screen showing the session one of them shows moves too, as " ++
            "the switch-session keys do. Each screen reconnects to the session and shows the " ++
            "workspace its name showed there last, unless another screen shows it; with " ++
            "workspace (an ID; its session is the one to show) the named screens land on that " ++
            "workspace, an empty one too, and the others moved by all go as before. Needs read " ++
            "on the session (and the workspace), and write on the screen (screen), on from_pane " ++
            "and every screen viewing it (from_pane), and with all on every other screen that " ++
            "moves.",
        .params = &.{
            .{
                .name = "screen",
                .summary = "The screen's id or name; or give ticket or from_pane",
                .type = str,
            },
            screen_ticket_param,
            from_pane_param,
            .{
                .name = "session",
                .summary = "The session to show; or give workspace",
                .type = str,
            },
            .{
                .name = "workspace",
                .summary = "The workspace ID the named screens land on, in another session",
                .type = str,
            },
            move_all_param,
        },
        .result = screen_moved,
        .grant = .read,
        .errors = &(screen_move_errors ++ [_]s.ErrorDecl{
            .{ .code = "invalid_params.session", .summary = "Give session or workspace" },
            .{ .code = "not_found.workspace", .summary = "No such workspace" },
            .{
                .code = "conflict.session",
                .summary = "The workspace is in another session than session names, or a " ++
                    "named screen shows its session already (screen.show moves it there)",
                .data = obj(&.{
                    field("screen", str, false),
                    field("workspace", str, false),
                    field("session", str, true),
                }),
            },
        }),
    },
    .{
        .name = "screen.run",
        .summary = "Run a screen action, named as the keys config names it (zoom, copy-mode, " ++
            "workspace-picker, pane-to-workspace), in a screen: the one named by screen (an id " ++
            "or a name), the one that minted the ticket (spent), or every screen viewing " ++
            "from_pane. The screen runs it as if its key were pressed, on its focused pane; a " ++
            "popup with the focus hands it to the pane behind. Needs write on the screen " ++
            "(screen), or on from_pane and every screen viewing it; a ticket needs no more.",
        .params = &.{
            .{
                .name = "screen",
                .summary = "The screen's id or name; or give ticket or from_pane",
                .type = str,
            },
            screen_ticket_param,
            from_pane_param,
            .{
                .name = "command",
                .summary = "The action's name, as a key bind's do names it; not a verb",
                .type = str,
                .required = true,
            },
            .{
                .name = "args",
                .summary = "The action's args as JSON object text, as a key bind's args",
                .type = str,
            },
        },
        .result = obj(&.{field("screens", array(str), true)}),
        .grant = .read,
        .errors = &(screen_move_errors ++ [_]s.ErrorDecl{
            .{
                .code = "invalid_params.command",
                .summary = "Not an action of the screen: unknown, or a verb",
                .data = obj(&.{field("command", str, true)}),
            },
            .{ .code = "invalid_params.args", .summary = "args is not JSON object text" },
        }),
    },
};

const slot_param: s.Field = .{
    .name = "slot",
    .summary = "The drawer's side",
    .type = slot_type,
    .required = true,
};

const drawer_session: s.Field = .{
    .name = "session",
    .summary = "The session the drawer belongs to",
    .type = str,
    .required = true,
};

const no_drawer: s.ErrorDecl = .{
    .code = "not_found.drawer",
    .summary = "The session has no drawer on that side",
    .data = obj(&.{ session, field("slot", slot_type, true) }),
};

const slot_error: s.ErrorDecl = .{
    .code = "invalid_params.slot",
    .summary = "slot is left or right",
    .data = obj(&.{field("param", str, true)}),
};

/// More than one way to name the target screen (popup, drawer and status.click verbs).
const screen_pick_error: s.ErrorDecl = .{
    .code = "invalid_params.screen",
    .summary = "More than one of ticket, from_pane and screen",
    .data = obj(&.{field("param", str, true)}),
};

const drawer_errors = screen_errors ++ [_]s.ErrorDecl{ no_drawer, slot_error, screen_pick_error };

const resize_drawer_errors = [_]s.ErrorDecl{ no_drawer, slot_error, geometry_error };

const set_errors = tagged_spawn_errors ++
    [_]s.ErrorDecl{
        geometry_error,
        slot_error,
        screen_errors[0],
        screen_error,
        screen_pick_error,
    };

const drawer_screen: s.Field = .{
    .name = "screen",
    .summary = "A screen's id or name, for a desktop that picks the screen; instead of ticket " ++
        "or from_pane",
    .type = str,
};

pub const depth_type: s.Type = .{
    .kind = .string,
    .choices = &.{ "none", "16", "256", "truecolor" },
};

const theme_kind: s.Type = .{ .kind = .string, .choices = &.{ "dark", "light" } };

/// A theme's public role and hue names (venom-term's `Roles` and `Hues`).
pub const role_names = [_][]const u8{
    "bg",
    "bg_pane",
    "bg_raised",
    "bg_bar",
    "selection",
    "border",
    "border_strong",
    "fg",
    "fg_dim",
    "muted",
    "faint",
    "accent",
    "on_accent",
    "ok",
    "warn",
    "danger",
    "info",
    "cursor",
};

pub const hue_names = [_][]const u8{ "red", "orange", "yellow", "green", "cyan", "blue", "purple" };

fn swatches(comptime names: []const []const u8) s.Type {
    var out: [names.len]s.Field = undefined;
    for (names, &out) |n, *f| f.* = field(n, str, true);
    const frozen = out;
    return obj(&frozen);
}

/// Bound by the server beside the product verbs: they need the theme data.
pub const theme_verbs = [_]s.Verb{
    .{
        .name = "theme.get",
        .summary = "Read the active theme as one screen paints it: its name, kind (dark or " ++
            "light), the screen's colour depth, the signal colour of the screen's session, " ++
            "transparent (the theme.transparent config key: the screen leaves the ground, " ++
            "roles.bg and roles.bg_pane, to the host terminal), every role and hue, and the 16 ANSI colours, all as #rrggbb, and the chrome " ++
            "object: the default signal (the theme.signal config key) and the theme's " ++
            "float_border (rounded or single) and focus_border (heavy or light). The screen is " ++
            "the ticket's, the most recently active one viewing from_pane, the one named by " ++
            "screen, else the caller's own, else the one whose host terminal has focus, else " ++
            "the most recently active. With no screen, also when no screen shows from_pane, it " ++
            "answers with the server's theme: no screen or depth, and source is server (screen " ++
            "otherwise). theme.changed fires when the theme or a theme setting changes, or with " ++
            "screen when that screen's depth changes, and every subscriber gets it, every pane " ++
            "included. Needs no grant; from_pane needs read on that pane.",
        .params = &.{
            .{
                .name = "ticket",
                .summary = "A screen ticket ({screen_ticket}): that screen; the ticket is not " ++
                    "spent",
                .type = str,
            },
            .{
                .name = "from_pane",
                .summary = "The screen that last acted among those viewing this pane (e.g. " ++
                    "$VENOMX_PANE); with none, the server's theme and the pane's session's signal",
                .type = str,
            },
            .{ .name = "screen", .summary = "A screen ID or name", .type = str },
        },
        .result = obj(
            &.{
                name,
                field("kind", theme_kind, true),
                field("screen", str, false),
                field("depth", depth_type, false),
                field("source", .{ .kind = .string, .choices = &.{ "screen", "server" } }, true),
                field("signal", str, true),
                field("transparent", boolean, true),
                field("roles", swatches(&role_names), true),
                field("hues", swatches(&hue_names), true),
                field("ansi", array(str), true),
                field(
                    "chrome",
                    obj(
                        &.{
                            field("signal", str, true),
                            field(
                                "float_border",
                                .{ .kind = .string, .choices = &.{ "rounded", "single" } },
                                true,
                            ),
                            field(
                                "focus_border",
                                .{ .kind = .string, .choices = &.{ "heavy", "light" } },
                                true,
                            ),
                        },
                    ),
                    true,
                ),
            },
        ),
        .grant = .none,
        .errors = &.{
            .{
                .code = "invalid_params.screen",
                .summary = "More than one of ticket, from_pane and screen",
            },
            screen_ticket_error,
            .{ .code = "not_found.pane", .summary = "No such pane" },
            .{
                .code = "not_found.screen",
                .summary = "No such screen",
                .data = obj(&.{field("screen", str, true)}),
            },
        },
    },
    .{
        .name = "theme.list",
        .summary = "List the themes there are, built-in ones first, then the user theme files " ++
            "(themes/<name>.json in the venomx config directory) by name, each with its kind, " ++
            "and name " ++
            "the active one. A user file that does not load has no kind and says why in error. " ++
            "Needs no grant.",
        .params = &.{},
        .result = obj(
            &.{
                field("current", str, true),
                field(
                    "themes",
                    array(
                        obj(
                            &.{
                                name,
                                field("kind", theme_kind, false),
                                field(
                                    "source",
                                    .{ .kind = .string, .choices = &.{ "builtin", "user" } },
                                    true,
                                ),
                                field("error", str, false),
                            },
                        ),
                    ),
                    true,
                ),
            },
        ),
        .grant = .none,
    },
};

const drawer_verbs = [_]s.Verb{
    .{
        .name = "drawer.set",
        .summary = "Start argv (no shell) in a session's left or right drawer: a pane outside " ++
            "every workspace's split tree that every screen of the session shows beside its " ++
            "tiled area at 100+ columns, or over the panes below that (taking the focus; esc " ++
            "closes it). Each screen opens and closes it on its own (drawer.toggle); a ticket " ++
            "(the pressing screen) or screen opens it on that screen at once, without either it " ++
            "starts closed. A drawer already in the slot is replaced. The pane is in no " ++
            "workspace (pane.list gives it the drawer's session), goes when its session is " ++
            "removed, and restore=relaunch brings it back in its slot. Needs spawn on the session.",
        .params = &([_]s.Field{
            drawer_session,
            slot_param,
            .{
                .name = "width",
                .summary = "Columns (64) or a percent of the workspace area (30%); without " ++
                    "it, floats.drawers.left_width or right_width (30%)",
                .type = str,
            },
            .{
                .name = "min_width",
                .summary = "Fewest columns the width resolves to (a percent on a narrow " ++
                    "workspace); never more than the workspace",
                .type = cells,
            },
            .{
                .name = "max_width",
                .summary = "Most columns the width resolves to (a percent on a wide workspace); " ++
                    "not below min_width",
                .type = cells,
            },
            .{
                .name = "ticket",
                .summary = "Optional single-use screen ticket ({ticket}): open the drawer on " ++
                    "that screen at once",
                .type = str,
            },
            .{
                .name = "screen",
                .summary = "Instead of a ticket: open the drawer at once on this screen (an id " ++
                    "or a name); needs write on it",
                .type = str,
            },
        } ++ spawn_params ++ [_]s.Field{
            program_param,
            tags_param,
            on_exit_param,
            restore_param,
            restore_env_param,
        }),
        .result = spawned,
        .grant = .spawn,
        .errors = &set_errors,
    },
    .{
        .name = "drawer.toggle",
        .summary = "Open, close or flip a session drawer on one screen (the ticket's, a " ++
            "binding's {ticket}, the pressing screen; the ticket is spent), on the one screen " ++
            "names, or on every screen viewing from_pane. With none of them: the caller's own " ++
            "screen, else the one whose host terminal has focus, else the latest active. Opened," ++
            " it takes that screen's focus. Needs read on the session, and write on a screen " ++
            "that screen or the default picks.",
        .params = &.{
            drawer_session,
            slot_param,
            screen_ticket_param,
            from_pane_toggle_param,
            drawer_screen,
            .{
                .name = "show",
                .summary = "true opens it, false closes it; absent flips it",
                .type = boolean,
            },
        },
        .result = obj(&.{ pane, field("screens", array(str), true) }),
        .grant = .read,
        .errors = &drawer_errors,
    },
    .{
        .name = "drawer.focus",
        .summary = "Open a session drawer on one screen (the ticket's, or the one screen names) " ++
            "or on every screen viewing from_pane, and focus it there; with none of them, on " ++
            "the screen drawer.toggle picks. Needs read on the session.",
        .params = &.{
            drawer_session,
            slot_param,
            screen_ticket_param,
            from_pane_param,
            drawer_screen,
        },
        .result = obj(&.{ pane, field("screens", array(str), true) }),
        .grant = .read,
        .errors = &drawer_errors,
    },
    .{
        .name = "drawer.resize",
        .summary = "Change a session drawer's width on every screen of the session, as " ++
            "dragging its edge or resize mode does on one. It stays within the drawer's " ++
            "min_width and max_width. Needs write on the session.",
        .params = &.{
            drawer_session,
            slot_param,
            .{
                .name = "width",
                .summary = "Columns (64) or a percent of the workspace area (30%)",
                .type = str,
                .required = true,
            },
        },
        .result = obj(&.{ pane, field("width", str, true) }),
        .grant = .write,
        .errors = &resize_drawer_errors,
    },
    .{
        .name = "drawer.clear",
        .summary = "Remove a session's drawer: its process is killed and the pane removed at " ++
            "once. Needs write on the session.",
        .params = &.{ drawer_session, slot_param },
        .result = obj(&.{pane}),
        .grant = .write,
        .errors = &drawer_errors,
    },
};

const float_verbs = [_]s.Verb{
    .{
        .name = "pane.float",
        .summary = "Create a floating pane in a workspace's float layer, running argv directly " ++
            "(no shell). Every screen showing the workspace draws it (unless it hid floats) at " ++
            "the preset's geometry resolved against its own workspace area; it never takes " ++
            "focus. Prefer --preset over raw sizes.",
        .params = &([_]s.Field{workspace} ++ spawn_params ++ placement_params ++ [_]s.Field{
            tags_param,
            on_exit_param,
            restore_param,
            restore_env_param,
        }),
        .result = spawned,
        .grant = .spawn,
        .errors = &float_errors,
    },
    .{
        .name = "pane.popup",
        .summary = "Open a popup on exactly one screen: the one that minted the ticket (a " ++
            "binding's {ticket}). The popup takes that screen's focus and closes when its " ++
            "process exits (on_exit=remove unless a rule says otherwise), on dismiss, or when " ++
            "the screen detaches. Without a ticket, a program in a pane opens a popup anchored " ++
            "to its own pane (never another): only while a screen shows the pane (else " ++
            "not_found.viewer), one at a time (a second fails conflict.popup_open), with spawn " ++
            "on the pane. " ++
            "Screens show it only while they show the pane, and it takes focus only on a screen " ++
            "whose focus is on the pane; pane.created names the pane as anchor. Its principal " ++
            "is the caller's child, and it is hung up when the pane is removed or its program " ++
            "exits. With scope=global the popup belongs to no workspace or session (pane.list " ++
            "gives it neither): any screen shows or hides it over whatever session it is on " ++
            "(popup.toggle), and it keeps running while hidden; a ticket opens it on that " ++
            "screen at once, without one it starts hidden. Global popups need spawn on " ++
            "popup:global (inside server:root); restore=relaunch brings them back on restore. A " ++
            "popup opened with a ticket launches for that screen while it runs: the panes its " ++
            "program opens with pane.open, pane.split or workspace.create belong to the screen " ++
            "and outlive the popup, with the screen's default pane grants and only those the " ++
            "popup holds itself. In its grants, {popup_session} and {popup_screen} stand for " ++
            "its session and screen (a global popup has no session: a grant naming " ++
            "{popup_session} is left out).",
        .params = &([_]s.Field{
            .{
                .name = "ticket",
                .summary = "Single-use popup ticket, valid 10 s, from the screen's {ticket} " ++
                    "placeholder; optional with scope=global, and for a program in a pane, " ++
                    "whose popup without one is anchored to its pane",
                .type = str,
            },
        } ++ spawn_params ++ placement_params ++ [_]s.Field{
            program_param,
            tags_param,
            .{
                .name = "on_exit",
                .summary = "What happens when the popup's process exits: remove it, keep it, " ++
                    "or keep_failed: keep it only after a non-zero exit code or a signal. " ++
                    "Default: the first matching config rule's on_exit, else remove",
                .type = .{ .kind = .string, .choices = on_exit_choices },
            },
            scope_param,
            restore_param,
            restore_env_param,
        }),
        .result = spawned,
        .grant = .spawn,
        .errors = &popup_errors,
    },
    .{
        .name = "popup.toggle",
        .summary = "Show, hide or flip a global popup on one screen: the one that minted the " ++
            "ticket (a binding's {ticket}; the ticket is spent), or the one screen names (write " ++
            "on it). With from_pane instead, every screen viewing that pane (a popup hiding " ++
            "itself on esc passes its own pane). With none of them: the caller's own screen, " ++
            "else the one whose host terminal has focus, else the latest active (write on it). " ++
            "Shown, it is drawn over the screen's session and takes its focus; hidden, its " ++
            "process keeps running. Needs read on the popup.",
        .params = &.{
            screen_ticket_param,
            from_pane_toggle_param,
            .{
                .name = "screen",
                .summary = "Instead of a ticket or from_pane: a screen's id or name; needs " ++
                    "write on it",
                .type = str,
            },
            .{ .name = "pane", .summary = "The global popup", .type = str, .required = true },
            .{
                .name = "show",
                .summary = "true shows it, false hides it; absent flips it",
                .type = boolean,
            },
        },
        .result = obj(&.{ pane, field("screens", array(str), true) }),
        .grant = .read,
        .errors = &popup_toggle_errors,
    },
    .{
        .name = "screen.ticket",
        .summary = "Screens only (the connection must have said screen.hello): mint a " ++
            "single-use popup ticket bound to this connection and session, valid 10 s. With " ++
            "table, only that key registration's registrant (and this screen) may spend it; " ++
            "with segment, only the setter of that status segment. " ++
            "Agents receive tickets through a human's key binding and never mint them.",
        .params = &.{
            session,
            .{
                .name = "workspace",
                .summary = "The workspace the screen shows (the popup's workspace for grants); " ++
                    "default: the session's lowest workspace",
                .type = str,
            },
            .{
                .name = "table",
                .summary = "The key registration whose bind the ticket is for; omitted for " ++
                    "config and built-in binds",
                .type = str,
            },
            .{
                .name = "segment",
                .summary = "The status segment whose click target the ticket is for; a " ++
                    "segment set with status.set binds the ticket to its setter. At most one " ++
                    "of table or segment",
                .type = str,
            },
        },
        .result = obj(
            &.{
                field("ticket", str, true),
                field("screen", str, true),
                session,
                workspace,
                field("ttl_ms", int, true),
            },
        ),
        .grant = .read,
        .errors = &.{
            not_screen,
            .{ .code = "not_found.session", .summary = "No such session" },
            .{
                .code = "not_found.workspace",
                .summary = "No such workspace in the session, or the session has none",
            },
            .{ .code = "denied.read", .summary = "The caller cannot read the session" },
            .{ .code = "unsupported.result_size", .summary = "The reply exceeds max_frame" },
            .{ .code = "unavailable.entropy", .summary = "No entropy for the ticket" },
            .{
                .code = "not_found.keys",
                .summary = "No key registration has the table's name",
                .data = obj(&.{field("name", str, true)}),
            },
            .{
                .code = "not_found.segment",
                .summary = "No status segment has the segment's id",
                .data = obj(&.{field("id", str, true)}),
            },
            .{
                .code = "invalid_params.segment",
                .summary = "Both table and segment were given",
                .data = obj(&.{field("param", str, true)}),
            },
        },
    },
    .{
        .name = "pane.place",
        .summary = "Move a pane between layers or change a float's geometry: float={preset or " ++
            "geometry fields} floats it (or re-geometries a float), tile={target, axis} splits " ++
            "target with it. Popups cannot be placed.",
        .params = &.{
            pane,
            .{
                .name = "float",
                .summary = "Float geometry: preset plus optional fields",
                .type = obj(&placement_params),
            },
            .{
                .name = "tile",
                .summary = "Tile it next to target (a tiled pane of the same workspace) on " ++
                    "axis; target may be omitted when the workspace has no tiled pane",
                .type = obj(&.{ field("target", str, false), field("axis", axis, false) }),
            },
        },
        .result = obj(
            &.{ pane, field("layer", layer_type, true) },
        ),
        .grant = .write,
        .errors = &place_errors,
    },
    .{
        .name = "pane.raise",
        .summary = "Put a floating pane (or popup) above the others of its workspace",
        .params = &.{pane},
        .result = obj(&.{ pane, field("z", int, true) }),
        .grant = .write,
        .errors = &(place_errors ++ .{stashed_error}),
    },
    .{
        .name = "pane.resize",
        .summary = "Move the divider of the pane's nearest split on the direction's axis by " ++
            "cells (left and right are columns, up and down rows), changing that split's shared " ++
            "ratio for every screen. The move stops at a child's minimum (one cell per pane and " ++
            "separator it holds) and never goes against the direction; moved is the cells it " ++
            "really moved, 0 with no event when there is no such split or it can't move.",
        .params = &.{
            pane,
            .{
                .name = "direction",
                .summary = "The way the divider moves",
                .type = .{ .kind = .string, .choices = &.{ "left", "down", "up", "right" } },
                .required = true,
            },
            .{
                .name = "cells",
                .summary = "How far, in cells of the panes' current size",
                .type = .{ .kind = .integer, .min = 1, .max = 65535 },
                .required = true,
            },
        },
        .result = obj(
            &.{ workspace, revision, field("moved", int, true) },
        ),
        .grant = .write,
        .errors = &resize_errors,
    },
    .{
        .name = "floats.register",
        .summary = "Ship a default float preset under the caller's namespace (registered " ++
            "layer); the owner principal may use any name outside venomx.*, with no expiry " ++
            "under bind=daemon. floats.presets in config wins field by field; bind=connection " ++
            "removes it when this connection closes. Needs write on popup:global (inside " ++
            "server:root).",
        .params = &([_]s.Field{
            .{
                .name = "name",
                .summary = "Preset name <namespace>.<name>; the namespace must be the caller's " ++
                    "(the owner principal may use any but venomx)",
                .type = str,
                .required = true,
            },
        } ++ geometry_fields ++ [_]s.Field{
            .{
                .name = "bind",
                .summary = "connection: removed when the registering connection closes; daemon: " ++
                    "kept",
                .type = bind,
                .default = "\"connection\"",
            },
        }),
        .result = obj(
            &.{
                field("name", str, true),
                field("layer", .{ .kind = .string, .choices = &.{"registered"} }, true),
            },
        ),
        .grant = .write,
        .errors = &.{
            .{ .code = "denied.write", .summary = "The caller cannot write popup:global" },
            .{
                .code = "denied.namespace",
                .summary = "The name is outside the caller's namespace; for the owner principal," ++
                    " it is in venomx.*",
                .data = obj(&.{ field("id", str, true), field("namespace", str, true) }),
            },
            .{
                .code = "conflict.preset_limit",
                .summary = "64 presets are registered",
                .data = obj(&.{field("limit", int, true)}),
            },
            .{ .code = "unavailable.shutdown", .summary = "The server is stopping" },
            .{ .code = "unsupported.result_size", .summary = "The reply exceeds max_frame" },
            geometry_error,
        },
    },
    .{
        .name = "rule.set",
        .summary = "Add or replace a placement rule named <namespace>.<name> in the caller's " ++
            "namespace (the owner principal may use any but venomx.*). It has the fields of a " ++
            "rule in config, with tag maps as [{key,value}], and is matched after the config's " ++
            "rules, so the user's rules win field by field. It lasts as long as the server and " ++
            "is written to checkpoints. Needs write on rules:root (inside server:root).",
        .params = &placement_rule_params,
        .result = obj(&.{ field("id", str, true), revision }),
        .grant = .write,
        .errors = &placement_rule_errors,
    },
    .{
        .name = "rule.clear",
        .summary = "Remove a placement rule set with rule.set, in the caller's namespace. Needs " ++
            "write on rules:root (inside server:root).",
        .params = &.{placement_rule_id},
        .result = empty,
        .grant = .write,
        .errors = &placement_rule_errors,
    },
    .{
        .name = "rule.list",
        .summary = "List the placement rules in match order: the config's (origin config, no " ++
            "id), then those set with rule.set (origin runtime).",
        .params = &.{},
        .result = obj(&.{field("rules", array(placement_rule_item), true)}),
        .grant = .read,
        .errors = &.{
            .{ .code = "denied.read", .summary = "The caller cannot read rules:root" },
            .{ .code = "unsupported.result_size", .summary = "The reply exceeds max_frame" },
        },
    },
};

const placement_rule_id: s.Field = .{
    .name = "id",
    .summary = "Rule id <namespace>.<name>; the namespace must be the caller's (the owner " ++
        "principal may use any but venomx)",
    .type = str,
    .required = true,
};

const rule_layer: s.Type = .{ .kind = .string, .choices = &.{ "tile", "float" } };

const placement_rule_when = obj(&.{
    .{
        .name = "app",
        .summary = "The pane's app tag: exact, or a prefix when it ends in *",
        .type = str,
    },
    .{
        .name = "tags",
        .summary = "Tags the pane has at spawn, each with this value",
        .type = tag_map,
    },
});

const placement_rule_fields = [_]s.Field{
    .{
        .name = "when",
        .summary = "What the rule matches; empty matches every pane",
        .type = placement_rule_when,
    },
    .{ .name = "layer", .summary = "tile or float, for pane.open", .type = rule_layer },
    .{
        .name = "float",
        .summary = "Float preset <namespace>.<name>; implies layer float, for pane.open",
        .type = str,
    },
    .{
        .name = "workspace",
        .summary = "Workspace number or name in the target session, created when missing, for " ++
            "pane.open",
        .type = str,
    },
    .{
        .name = "screen",
        .summary = "A screen's name or ID: the workspace it shows, for pane.open; beats " ++
            "workspace while that screen is connected and shows the target session, else ignored",
        .type = str,
    },
    .{ .name = "stashed", .summary = "Start stashed, for pane.open", .type = boolean },
    .{
        .name = "tags",
        .summary = "Tags added at every spawn, each unless the pane has the key; never owner",
        .type = tag_map,
    },
    .{
        .name = "on_exit",
        .summary = "The pane's on_exit when the spawn gives none",
        .type = .{ .kind = .string, .choices = on_exit_choices },
    },
};

const placement_rule_params = [_]s.Field{placement_rule_id} ++ placement_rule_fields;
/// A placement rule: in `rule.list`, and as `placement` in `rule.changed`.
const placement_rule = obj(&placement_rule_fields);

const placement_rule_item = obj(&([_]s.Field{
    field("id", str, false),
    field("origin", .{ .kind = .string, .choices = &.{ "config", "runtime" } }, true),
    field("revision", int, false),
} ++ placement_rule_fields));

const placement_rule_errors = [_]s.ErrorDecl{
    .{
        .code = "invalid_params.rule",
        .summary = "Bad id or rule field",
        .data = obj(&.{field("param", str, true)}),
    },
    .{ .code = "denied.write", .summary = "The caller cannot write rules:root" },
    .{
        .code = "denied.namespace",
        .summary = "The id is outside the caller's namespace; for the owner principal, it is in " ++
            "venomx.*",
        .data = obj(&.{ field("id", str, true), field("namespace", str, true) }),
    },
    .{
        .code = "not_found.rule",
        .summary = "No placement rule has this id",
        .data = obj(&.{field("id", str, true)}),
    },
    .{
        .code = "conflict.rule_limit",
        .summary = "128 placement rules are set",
        .data = obj(&.{ field("namespace", str, true), field("limit", int, true) }),
    },
    .{ .code = "unavailable.shutdown", .summary = "The server is stopping" },
    .{ .code = "unsupported.result_size", .summary = "The reply exceeds max_frame" },
};

/// `pane.relaunch`: the spawn errors plus the acknowledgement and
/// relaunchable-pane codes.
const relaunch_errors = blk: {
    var out: [spawn_errors.len + 2]s.ErrorDecl = undefined;
    for (spawn_errors, 0..) |e, i| out[i] = e;
    out[spawn_errors.len] = .{
        .code = "invalid_params.ack_orphans",
        .summary = "A restored archive was relaunched without ack_orphans=true",
        .data = obj(&.{field("param", .{ .kind = .string, .choices = &.{"ack_orphans"} }, true)}),
    };
    out[spawn_errors.len + 1] = .{
        .code = "conflict.not_archive",
        .summary = "The pane can't be relaunched: a run's pane or a popup",
        .data = empty,
    };
    const frozen = out;
    break :blk frozen;
};

const relaunch: s.Verb = .{
    .name = "pane.relaunch",
    .summary = "Replace an exited pane (a restored archive, or an exited pane that on_exit " ++
        "kept) with a fresh process running argv directly (no shell), under a new pane ID in " ++
        "the same layout position, layer, size and on_exit policy. A new execution, not a " ++
        "continuation: argv, cwd, environment and grants come from the call, never from the old " ++
        "pane or a checkpoint. An exited kept pane also keeps its tags (owner becomes the " ++
        "caller's) and its restore mode unless restore is given; a live pane fails " ++
        "conflict.pane_running. Needs spawn and write on the pane. For an archive, " ++
        "ack_orphans=true acknowledges that processes of the previous server may survive and " ++
        "the new run may duplicate their external work. Launches at most once: a retry names " ++
        "the removed pane and fails not_found.pane.",
    .params = &.{
        pane,
        field("argv", array(str), true),
        .{
            .name = "ack_orphans",
            .summary = "Required true for a restored archive: old processes may survive and " ++
                "work may be duplicated; this does not certify cleanup",
            .type = boolean,
        },
        field("grants", grants, false),
        spawn_params[4],
        spawn_params[5],
        spawn_params[6],
        program_param,
        restore_param,
        restore_env_param,
    },
    .result = spawned,
    .grant = .spawn,
    .errors = &relaunch_errors,
};

// Shared termination parameters.
const signal_param: s.Field = .{
    .name = "signal",
    .summary = "First signal sent to each live pane's process group",
    .type = .{ .kind = .string, .choices = &.{ "SIGHUP", "SIGTERM", "SIGINT" } },
    .default = "\"SIGHUP\"",
};

const grace_param: s.Field = .{
    .name = "grace_ms",
    .summary = "Milliseconds to wait after the first signal before sending SIGKILL",
    .type = .{ .kind = .integer, .min = 0, .max = 30000 },
    .default = "2000",
};

const recursive_param: s.Field = .{
    .name = "recursive",
    .summary = "Terminate every live pane and remove all children (destructive); signal and " ++
        "grace_ms apply only when true",
    .type = boolean,
    .default = "false",
};

const kill_params = [_]s.Field{
    .{ .name = "pane", .summary = "Pane to terminate", .type = str, .required = true },
    signal_param,
    grace_param,
    .{
        .name = "remove",
        .summary = "Also remove the pane once it has exited. A workspace left with no pane goes " ++
            "unless a screen shows it or it is its session's last (floats, popups and stashed " ++
            "panes keep it, as tiled panes do); an on_empty=remove session left without panes " ++
            "goes too",
        .type = boolean,
        .default = "false",
    },
};

const kill_result = obj(&.{
    pane,
    field("outcome", .{ .kind = .string, .choices = &.{ "terminated", "already_exited" } }, true),
    field("removed", boolean, true),
    field("escalated", boolean, true),
    field("exit_code", .{ .kind = .integer, .min = 0, .max = 255 }, false),
    field("signal", str, false),
});

const destructive = " Destructive: once the first signal is sent it cannot be undone.";

fn described(comptime v: s.Verb, comptime summary: []const u8) s.Verb {
    var out = v;
    out.summary = summary;
    return out;
}

// History-range capture.
const row_int: s.Type = .{ .kind = .integer, .min = 0, .max = 9007199254740991 };

const capture_rows_params = [_]s.Field{
    .{ .name = "pane", .summary = "Pane to read", .type = str, .required = true },
    .{
        .name = "epoch",
        .summary = "Row epoch that start and end belong to; required with start or end",
        .type = .{ .kind = .integer, .min = 0, .max = 4294967295 },
    },
    .{
        .name = "start",
        .summary = "First absolute row (inclusive); default: oldest retained row",
        .type = row_int,
    },
    .{
        .name = "end",
        .summary = "Absolute row after the last one (exclusive); default: current end",
        .type = row_int,
    },
    .{
        .name = "tail",
        .summary = "Select at most this many newest rows of the current epoch; excludes epoch, " ++
            "start and end",
        .type = .{ .kind = .integer, .min = 1, .max = 9007199254740991 },
    },
    .{
        .name = "max_rows",
        .summary = "Most rows in this reply",
        .type = .{ .kind = .integer, .min = 1, .max = 10000 },
        .default = "1000",
    },
    .{
        .name = "max_bytes",
        .summary = "Most UTF-8 bytes of line text in this reply",
        .type = .{ .kind = .integer, .min = 1, .max = 16777216 },
        .default = "262144",
    },
};

const capture_rows_result = obj(&.{
    .{ .name = "pane", .summary = "The pane read", .type = str, .required = true },
    .{
        .name = "buffer",
        .summary = "The terminal buffer that was active at the read",
        .type = .{ .kind = .string, .choices = &.{ "primary", "alternate" } },
        .required = true,
    },
    .{
        .name = "epoch",
        .summary = "Row epoch of every row number in this result",
        .type = row_int,
        .required = true,
    },
    .{
        .name = "offset",
        .summary = "Pane byte offset the read is as of: it reflects exactly PTY bytes [0, offset)",
        .type = row_int,
        .required = true,
    },
    .{ .name = "cols", .summary = "Pane columns at offset", .type = row_int, .required = true },
    .{ .name = "rows", .summary = "Pane rows at offset", .type = row_int, .required = true },
    .{
        .name = "bounds",
        .summary = "Retained rows [oldest, end), with the screen at [active, end)",
        .type = obj(&.{
            .{
                .name = "oldest",
                .summary = "Oldest retained row",
                .type = row_int,
                .required = true,
            },
            .{
                .name = "active",
                .summary = "First row of the screen",
                .type = row_int,
                .required = true,
            },
            .{
                .name = "end",
                .summary = "Row after the newest",
                .type = row_int,
                .required = true,
            },
        }),
        .required = true,
    },
    .{ .name = "start", .summary = "Absolute row of lines[0]", .type = row_int, .required = true },
    .{
        .name = "end",
        .summary = "End of the selection (exclusive), pinned by the first page",
        .type = row_int,
        .required = true,
    },
    .{
        .name = "next",
        .summary = "Present only when done is false: the start of the next page",
        .type = row_int,
    },
    .{
        .name = "done",
        .summary = "True when this page reaches end",
        .type = boolean,
        .required = true,
    },
    .{
        .name = "lines",
        .summary = "Physical rows [start, start + len(lines)), oldest first, padded to cols, " ++
            "plain UTF-8",
        .type = array(str),
        .required = true,
    },
});

const capture_rows_errors = [_]s.ErrorDecl{
    .{
        .code = "invalid_params.rows",
        .summary = "tail with epoch/start/end (exclusive), start or end without epoch " ++
            "(epoch_required), or end < start (order)",
    },
    .{
        .code = "not_found.rows",
        .summary = "Selection reaches outside the retained rows: evicted (before oldest) or " ++
            "future (at or after end)",
    },
    .{
        .code = "conflict.epoch",
        .summary = "The given epoch is not current: the pane was resized, cleared, reset or " ++
            "switched buffers",
    },
    .{
        .code = "unsupported.result_size",
        .summary = "The first selected row alone does not fit max_bytes or the connection's " ++
            "max_frame",
    },
    .{ .code = "not_found.pane", .summary = "No such pane" },
    .{ .code = "denied.read", .summary = "The caller cannot read the pane" },
};

const capture_rows: s.Verb = .{
    .name = "pane.capture_rows",
    .summary = "Read physical scrollback and screen rows of a pane as plain UTF-8, paged and " ++
        "bounded. Use --tail N for recent output; page with --epoch, --start <next> and the " ++
        "first page's --end until done.",
    .params = &capture_rows_params,
    .result = capture_rows_result,
    .grant = .read,
    .errors = &capture_rows_errors,
};

// Trusted run/wait.
const run_state: s.Type = .{
    .kind = .string,
    .choices = &.{ "running", "terminating", "completed" },
};

const run_outcome: s.Type = .{
    .kind = .string,
    .choices = &.{ "succeeded", "failed", "signaled", "terminated" },
};

const run_cause: s.Type = .{
    .kind = .string,
    .choices = &.{ "cancel", "deadline", "pane_kill", "removal", "shutdown" },
};

const byte: s.Type = .{ .kind = .integer, .min = 0, .max = 255 };

const run_output = obj(&.{
    field(
        "buffer",
        str,
        true,
    ),
    field("epoch", int, true),
    field("offset", int, true),
    field("cols", int, true),
    field("rows", int, true),
    field("oldest", int, true),
    field("start", int, true),
    field("end", int, true),
    field(
        "complete",
        boolean,
        true,
    ),
    field("lines", array(str), true),
});

fn runRecord(comptime done: bool) s.Type {
    return obj(&.{
        field("run", str, true),
        field(
            "source",
            str,
            true,
        ),
        field("key", str, true),
        field("pane", str, true),
        field(
            "workspace",
            str,
            true,
        ),
        field("session", str, true),
        field("principal", str, true),
        field("pid", int, true),
        field("shell", boolean, true),
        field("state", run_state, true),
        field(
            "outcome",
            run_outcome,
            done,
        ),
        field("exit_code", byte, false),
        field("signal", str, false),
        field(
            "cause",
            run_cause,
            false,
        ),
        field("status", byte, done),
        field("started_at", str, true),
        field("completed_at", str, done),
        field("duration_ms", int, done),
        field(
            "output",
            run_output,
            false,
        ),
    });
}

const run_started = obj(
    &.{
        field("run", str, true),
        field("source", str, true),
        field("key", str, true),
        pane,
        workspace,
        session,
        field("principal", str, true),
        field("pid", int, true),
        field("reused", boolean, true),
    },
);

const run_errors = blk: {
    const extra = [_]s.ErrorDecl{
        .{
            .code = "invalid_params.command",
            .summary = "Neither or both of argv and shell, or a bad shell",
            .data = reasoned(
                .{ .kind = .string, .choices = &.{ "argv", "shell" } },
                &.{ "missing", "exclusive", "size", "nul" },
            ),
        },
        .{
            .code = "invalid_params.target",
            .summary = "Neither or both of session and pane, or axis/name misplaced or missing",
            .data = reasoned(str, &.{ "missing", "exclusive", "misplaced" }),
        },
        .{
            .code = "invalid_params.key",
            .summary = "key is not 1-128 bytes of [A-Za-z0-9._:-]",
            .data = reasoned(.{ .kind = .string, .choices = &.{"key"} }, &.{"syntax"}),
        },
        .{
            .code = "not_found.run",
            .summary = "No such run; expired for IDs the server allocated and evicted",
            .data = obj(
                &.{
                    field(
                        "reason",
                        .{ .kind = .string, .choices = &.{ "expired", "unknown" } },
                        true,
                    ),
                },
            ),
        },
        .{
            .code = "conflict.run_key",
            .summary = "The key is bound to a run started with different parameters",
            .data = obj(&.{field("run", str, true)}),
        },
        .{
            .code = "conflict.source",
            .summary = "The server's event source differs from the given one (the server " ++
                "restarted)",
            .data = obj(&.{field("source", str, true)}),
        },
        .{
            .code = "unavailable.run_limit",
            .summary = "run.max_active runs are not yet completed",
            .data = obj(&.{field("max_active", int, true)}),
        },
        .{
            .code = "timeout.wait",
            .summary = "timeout_ms passed before the run completed; the run is unaffected",
            .data = obj(&.{ field("run", str, true), field("state", run_state, true) }),
        },
    };
    var out: [spawn_errors.len + extra.len]s.ErrorDecl = undefined;
    for (spawn_errors, 0..) |e, i| out[i] = if (@import("std").mem.eql(
        u8,
        e.code,
        "unsupported.result_size",
    ))
        .{
            .code = e.code,
            .summary = "The reply exceeds max_frame; retry with output=false and read rows with " ++
                "pane capture-rows",
            .data = obj(&.{field("bytes", int, true)}),
        }
    else
        e;
    for (extra, 0..) |e, i| out[spawn_errors.len + i] = e;
    const frozen = out;
    break :blk frozen;
};

const run_id: s.Field = .{ .name = "run", .summary = "Run ID", .type = str, .required = true };

const output_param: s.Field = .{
    .name = "output",
    .summary = "Include the output tail of a completed run",
    .type = boolean,
    .default = "true",
};

const run_params = [_]s.Field{
    .{
        .name = "key",
        .summary = "Idempotency key: a retry with the same key and parameters returns the same " ++
            "run instead of starting the command again",
        .type = str,
        .required = true,
    },
    .{
        .name = "session",
        .summary = "Run in a new workspace of this session; give exactly one of session or pane",
        .type = str,
    },
    .{
        .name = "pane",
        .summary = "Run in a new pane split from this live pane; give exactly one of session or " ++
            "pane",
        .type = str,
    },
    .{
        .name = "axis",
        .summary = "Split axis; required with pane, not allowed with session",
        .type = axis,
    },
    .{
        .name = "argv",
        .summary = "Program and arguments, executed directly with no shell; give exactly one of " ++
            "argv or shell",
        .type = array(str),
    },
    .{
        .name = "shell",
        .summary = "Command line run explicitly as /bin/sh -c; give exactly one of argv or shell",
        .type = str,
    },
    .{ .name = "name", .summary = "Workspace name; only with session", .type = str },
    .{
        .name = "cols",
        .summary = "Pane columns",
        .type = .{ .kind = .integer, .min = 1, .max = 65535 },
        .default = "80",
    },
    .{
        .name = "rows",
        .summary = "Pane rows",
        .type = .{ .kind = .integer, .min = 1, .max = 65535 },
        .default = "24",
    },
    .{
        .name = "deadline_ms",
        .summary = "Terminate the command this many milliseconds after it starts; default: no " ++
            "deadline",
        .type = .{ .kind = .integer, .min = 1, .max = 86400000 },
    },
    .{
        .name = "output_rows",
        .summary = "Most rows of output kept in the result",
        .type = .{ .kind = .integer, .min = 0, .max = 1000 },
        .default = "100",
    },
    .{
        .name = "output_bytes",
        .summary = "Most UTF-8 bytes of output lines kept in the result",
        .type = .{ .kind = .integer, .min = 0, .max = 262144 },
        .default = "65536",
    },
    .{
        .name = "source",
        .summary = "Fail unless the server's event source is this one (detects a server restart " ++
            "between retries)",
        .type = str,
    },
    field("grants", grants, false),
} ++ spawn_params[spawn_params.len - 3 ..].*;

fn runVerb(
    comptime n: []const u8,
    comptime params: []const s.Field,
    comptime result: s.Type,
    comptime grant: s.Grant,
    comptime summary: []const u8,
) s.Verb {
    return .{
        .name = n,
        .summary = summary,
        .params = params,
        .result = result,
        .grant = grant,
        .errors = &run_errors,
    };
}

pub const run_verbs = [_]s.Verb{
    runVerb(
        "run",
        &run_params,
        run_started,
        .spawn,
        "Start a process as the root of a new pane and return once it has been exec'd; its " ++
            "result comes only from the server's wait status. key makes retries safe (same key " ++
            "and parameters return the same run). argv runs directly with no shell; shell runs " ++
            "/bin/sh -c explicitly.",
    ),
    blk: {
        var v = runVerb(
            "run.wait",
            &.{
                run_id,
                .{
                    .name = "timeout_ms",
                    .summary = "Most milliseconds to wait; absent: no limit, 0: a non-blocking " ++
                        "check",
                    .type = .{ .kind = .integer, .min = 0, .max = 86400000 },
                },
                output_param,
            },
            runRecord(true),
            .read,
            "Wait for a run to complete and return its outcome, exit code or signal and output " ++
                "tail. The CLI exits with the result's status. A wait blocks the tool call: use " ++
                "timeout_ms of at most 60000 and loop on timeout.wait. A wait timeout, cancel " ++
                "or disconnect never stops the command.",
        );
        v.exit = .{ .result = "status" };
        break :blk v;
    },
    runVerb(
        "run.get",
        &.{ run_id, output_param },
        runRecord(false),
        .read,
        "Read a run record without waiting.",
    ),
    runVerb("run.list", &.{
        .{ .name = "pane", .summary = "Only runs of this pane", .type = str },
        .{ .name = "key", .summary = "Only the caller's run with this key", .type = str },
        .{
            .name = "after",
            .summary = "List runs after this run ID (the previous page's next)",
            .type = str,
        },
        .{
            .name = "limit",
            .summary = "Most runs returned",
            .type = .{ .kind = .integer, .min = 1, .max = 1024 },
            .default = "256",
        },
    }, obj(
        &.{
            field("source", str, true),
            field("runs", array(runRecord(false)), true),
            field("next", str, false),
        },
    ), .read, "List retained run records in ID order, without output."),
    runVerb(
        "run.cancel",
        &.{ run_id, signal_param, grace_param },
        runRecord(false),
        .write,
        "Terminate a run's pane process group (signal, then SIGKILL after grace_ms) and return " ++
            "the completed record." ++ destructive,
    ),
};

/// A `pane.list` entry; `pane.get` adds to it.
const pane_item = [_]s.Field{
    pane,
    pane_workspace,
    pane_session,
    field("title", str, true),
    field("argv0", argv0_type, false),
    field("process", str, false),
    field("title_current", boolean, false),
    field("exited", boolean, true),
    recovery_field,
    field("tags", tag_map, true),
    field("attention", level, true),
    field("layer", layer_type, true),
    field("float", str, false),
    field("slot", slot_type, false),
    field("stashed", boolean, false),
    field("on_exit", .{ .kind = .string, .choices = on_exit_choices }, true),
    field("pid", int, false),
    field("start", int, false),
    field("cwd", str, false),
    field("focused_by", array(str), false),
};

pub const product = [_]s.Verb{
    described(
        verb("session.create", &.{ name_param, on_empty_param }, session_item, .write),
        "Create an empty session (no workspace or shell). It stays when its last pane goes, " ++
            "unless on_empty=remove: then it is removed once its last pane goes (or, holding no " ++
            "pane, its last workspace).",
    ),
    described(
        verb(
            "session.list",
            &.{},
            obj(
                &.{
                    field(
                        "sessions",
                        array(
                            obj(
                                &.{
                                    session,
                                    name,
                                    field("tags", tag_map, true),
                                    field("attention", attention_counts, true),
                                },
                            ),
                        ),
                        true,
                    ),
                },
            ),
            .read,
        ),
        "List sessions with their tags and attention roll-up (live panes counted by level, " ++
            "floats included).",
    ),
    described(
        verb(
            "session.get",
            &.{session},
            obj(
                &.{
                    session,
                    name,
                    field("tags", tag_map, true),
                    env_names,
                    field("attention", attention_counts, true),
                    field("workspaces", array(workspace_item), true),
                },
            ),
            .read,
        ),
        "Read a session: its name, tags, the names of its variables, attention roll-up and " ++
            "workspaces.",
    ),
    session_tag,
    session_env,
    described(
        verb(
            "session.rename",
            &.{
                session,
                .{
                    .name = "name",
                    .summary = "New display name (at most 128 UTF-8 bytes)",
                    .type = str,
                    .required = true,
                },
            },
            session_item,
            .write,
        ),
        "Rename a session.",
    ),
    described(
        verb(
            "session.remove",
            &.{ session, recursive_param, signal_param, grace_param },
            empty,
            .write,
        ),
        "Remove a session; with recursive=true terminate every live pane in it and remove all " ++
            "its workspaces." ++ destructive,
    ),
    workspace_create,
    .{
        .name = "workspace.list",
        .summary = "List a session's workspaces in number order: each one's id, name, stable " ++
            "number, pane count (tiles, floats and stashed panes) and the screens showing it " ++
            "(id and name, in screen order). The session is the session param, else the caller " ++
            "pane's, the caller screen's, or the one the most recently active screen shows.",
        .params = &.{
            .{
                .name = "session",
                .summary = "The session to list; default: the caller's",
                .type = str,
            },
        },
        .result = obj(
            &.{
                session,
                field(
                    "workspaces",
                    array(
                        obj(
                            &.{
                                workspace,
                                name,
                                number,
                                field("panes", int, true),
                                field(
                                    "screens",
                                    array(
                                        obj(
                                            &.{
                                                field("screen", str, true),
                                                field("name", str, false),
                                            },
                                        ),
                                    ),
                                    true,
                                ),
                            },
                        ),
                    ),
                    true,
                ),
            },
        ),
        .grant = .read,
        .errors = &(errors ++ [_]s.ErrorDecl{
            .{
                .code = "invalid_params.session",
                .summary = "No session given and the caller has none: it runs in no pane, is no " ++
                    "screen, and no screen is connected",
            },
        }),
    },
    described(
        verb(
            "workspace.get",
            &.{workspace},
            obj(
                &(layout_fields ++ [_]s.Field{
                    field(
                        "floats",
                        array(
                            obj(
                                &.{ pane, field("layer", layer_type, true), field("z", int, true) },
                            ),
                        ),
                        true,
                    ),
                    field("stashed", array(str), true),
                    field("area", size2, false),
                    field(
                        "screens",
                        array(
                            obj(
                                &.{
                                    field("screen", str, true),
                                    field("cols", int, true),
                                    field("rows", int, true),
                                    field("area", size2, true),
                                },
                            ),
                        ),
                        true,
                    ),
                }),
            ),
            .read,
        ),
        "Read a workspace: its split tree, floats, stashed panes and the screens showing it " ++
            "with their sizes.",
    ),
    described(
        verb(
            "workspace.rename",
            &.{
                workspace,
                .{
                    .name = "name",
                    .summary = "New display name (at most 128 UTF-8 bytes; empty: unnamed)",
                    .type = str,
                    .required = true,
                },
            },
            workspace_item,
            .write,
        ),
        "Rename a workspace.",
    ),
    described(
        verb("workspace.even", &.{workspace}, obj(&.{ workspace, revision }), .write),
        "Give every split of a workspace equal shares again, for every screen.",
    ),
    described(
        verb(
            "server.get",
            &.{},
            obj(&.{
                .{
                    .name = "name",
                    .summary = "What --server calls it; absent for a socket outside the " ++
                        "runtime directory",
                    .type = str,
                },
                .{
                    .name = "socket",
                    .summary = "Absolute path of its socket",
                    .type = str,
                    .required = true,
                },
                .{
                    .name = "config",
                    .summary = "Absolute path of the config file it reads and writes",
                    .type = str,
                    .required = true,
                },
                .{
                    .name = "config_exists",
                    .summary = "False while there is no such file: the settings are the defaults",
                    .type = boolean,
                    .required = true,
                },
                .{
                    .name = "sessions",
                    .summary = "How many sessions the caller may read",
                    .type = int,
                    .required = true,
                },
            }),
            .none,
        ),
        "Say which server this is: its name, socket, config file and how many sessions it has. " ++
            "Needs no grant.",
    ),
    .{
        .name = "server.stop",
        .summary = "Stop the server: tell every screen to detach (server.stopping), end every " ++
            "pane, write a final checkpoint (with recovery.enabled) and exit 0. Answers before " ++
            "it stops. Needs admin.",
        .params = &.{},
        .result = empty,
        .grant = .admin,
        .errors = &.{
            .{
                .code = "denied.admin",
                .summary = @import("core/root.zig").error_text.summary("denied.admin"),
            },
            .{
                .code = "unavailable.shutdown",
                .summary = @import("core/root.zig").error_text.summary("unavailable.shutdown"),
            },
        },
    },
    described(
        verb(
            "workspace.remove",
            &.{ workspace, recursive_param, signal_param, grace_param },
            empty,
            .write,
        ),
        "Remove a workspace; with recursive=true terminate every live pane in it and remove " ++
            "them all. A session made with on_empty=keep keeps its last workspace: it stays, " ++
            "emptied." ++ destructive,
    ),
    described(
        verb(
            "pane.list",
            &.{field("session", str, false)},
            obj(&.{field("panes", array(obj(&pane_item)), true)}),
            .read,
        ),
        "List panes, of one session or of all, with their title, process, tags, attention, " ++
            "layer (a drawer also names its slot, left or right), exit state, the working " ++
            "directory their program last reported on this host (OSC 7) and the screens whose focused pane each is (focused_by).",
    ),
    described(
        verb(
            "pane.get",
            &.{.{ .name = "pane", .summary = "Default: the pane the caller runs in", .type = str }},
            obj(
                &(pane_item ++ [_]s.Field{
                    field("cols", int, true),
                    field("rows", int, true),
                    field("screens", array(str), true),
                }),
            ),
            .read,
        ),
        "Read one pane, by default the caller's own: its pane.list entry, its size in cells and " ++
            "the screens viewing it. Outside a pane, pane is required (invalid_params.pane).",
    ),
    taggedSpawnVerb(
        "pane.split",
        &(.{ pane, field("axis", axis, true) } ++ spawn_params ++ .{
            program_param,
            on_exit_param,
            near_param,
            stash_param,
            ratio_param,
            restore_param,
            restore_env_param,
        }),
        "Split a pane, running argv directly (no shell). cwd must be absolute and is not " ++
            "inherited from the source pane (cwd_from names a pane to start where it is); env " ++
            "applies after env_unset; VENOMX_* is reserved. on_exit=remove removes the pane " ++
            "when its process exits. stash=true creates it stashed (hidden), with its slot next " ++
            "to the source pane. ratio sets the source pane's share of the new split.",
    ),
    pane_open,
    relaunch,
    described(
        verb(
            "pane.send",
            &.{ pane, field("text", str, true) },
            obj(&.{field("bytes", int, true)}),
            .write,
        ),
        "Send text to a pane's input, as if typed; returns the bytes written.",
    ),
    described(
        verb(
            "pane.capture",
            &.{pane},
            obj(
                &.{
                    field("text", str, true),
                    field("cols", int, true),
                    field("rows", int, true),
                    field("exited", boolean, true),
                    field("exit_code", .{ .kind = .integer, .min = 0, .max = 255 }, false),
                    field("signal", str, false),
                    recovery_field,
                },
            ),
            .read,
        ),
        "Read a pane's screen as plain text, with its size and exit code or signal.",
    ),
    capture_rows,
    described(
        verb("pane.remove", &.{pane}, empty, .write),
        "Remove an exited pane from its workspace; a live pane fails conflict.pane_running (use " ++
            "pane.kill).",
    ),
    described(
        verb("pane.kill", &kill_params, kill_result, .write),
        "Terminate a pane's process group (signal, then SIGKILL after grace_ms) and answer once " ++
            "it is reaped; remove=true also removes it." ++ destructive,
    ),
} ++
    run_verbs ++
    chrome_verbs ++
    float_verbs ++
    stash_verbs ++
    apply_verbs ++
    screen_verbs ++
    drawer_verbs;

fn hasField(comptime fields: []const s.Field, comptime wanted: []const u8) bool {
    for (fields) |x| if (@import("std").mem.eql(u8, x.name, wanted)) return true;
    return false;
}

/// The OSC 133 `cmdline` for the events data union, unless the shared
/// venom-std schema already declares it.
fn shared_cmdline(
    comptime fields: []const s.Field,
) [if (hasField(fields, "cmdline")) 0 else 1]s.Field {
    return if (comptime hasField(fields, "cmdline")) .{} else .{field("cmdline", str, false)};
}

pub const events = blk: {
    const base = cli.manifest.normalize(
        .{ .format = 1, .tool = "venomx", .summary = "events", .verbs = .{proto.events.manifest} },
    ).verbs[0];
    var out = base;
    var fields = base.item.?.fields.?[0..base.item.?.fields.?.len].*;
    for (&fields) |*f| if (@import("std").mem.eql(u8, f.name, "data")) {
        const all = f.type.fields.?[0..f.type.fields.?.len].* ++
            .{
                field("workspace", str, false),
                field("name", str, false),
                field("number", int, false),
                field("revision", int, false),
                field("nodes", array(node), false),
                field("requested_signal", str, false),
                field("checkpoint", str, false),
                field("cleanup_unverified", boolean, false),
                field("run", str, false),
                field("outcome", str, false),
                field("cause", str, false),
                field("state", str, false),
                field("signal", str, false),
                field("tags", tag_map, false),
                field("env_names", array(str), false),
                field("level", str, false),
                field("id", str, false),
                field("segment", segment, false),
                field("rule", rule, false),
                field("text", str, false),
                field("ttl_ms", int, false),
                field("namespace", str, false),
                field("layer", str, false),
                field("float", float_wire, false),
                field("screen", str, false),
                field("z", int, false),
                field("kind", str, false),
                field("parent", str, false),
                field("grants", grants, false),
                field("expires", str, false),
                field("verb", str, false),
                field("right", str, false),
                field("resource", str, false),
                field("cascade", int, false),
                field("suppressed", int, false),
                field("argv0", argv0_type, false),
                field("process", str, false),
                field("urgent", int, false),
                field("warn", int, false),
                field("info", int, false),
                field("stashed", boolean, false),
                field("ticket", str, false),
                stash_order,
                field("count", int, false),
                field("scope", str, false),
                field("anchor", str, false),
                field("show", boolean, false),
                field("drawer", drawer_wire, false),
                field("app", str, false),
                field("source", notify_source, false),
                field("origin", str, false),
                field("subject", str, false),
                field("summary", str, false),
                field("body", str, false),
                field("urgency", str, false),
                field("style", str, false),
                field("tag", str, false),
                field("posted_at_ms", int, false),
                field("toast", boolean, false),
                field("muted", boolean, false),
                field("action", str, false),
                field("actions", notify_actions, false),
                field("forward", notify_forward, false),
                field("toast_screen", str, false),
                field("from_workspace", str, false),
                field("to_workspace", str, false),
                field("host_focused", boolean, false),
                field("keys", str, false),
                field("hints", array(key_hint), false),
                field("capture", boolean, false),
                field("selection", str, false),
                field("data", str, false),
                field("placement", placement_rule, false),
                field("duration_ms", int, false),
                field("map", str, false),
                field("args", str, false),
                field("dnd", boolean, false),
                field("until_ms", int, false),
            } ++
            shared_cmdline(f.type.fields.?);
        f.type.fields = &all;
    };
    const frozen_fields = fields;
    out.item.?.fields = &frozen_fields;
    break :blk out;
};

// Recovery verbs: admin on server:root, nonstreaming.
const recovery_errors = blk: {
    const codes = .{
        "invalid_params.checkpoint",
        "not_found.checkpoint",
        "denied.admin",
        "conflict.recovery_busy",
        "conflict.not_empty",
        "conflict.checkpoint_corrupt",
        "conflict.checkpoint_expired",
        "unavailable.recovery_disabled",
        "unavailable.recovery_io",
        "unavailable.shutdown",
        "unsupported.checkpoint_format",
        "unsupported.checkpoint_size",
        "unsupported.result_size",
    };
    var out: [codes.len]s.ErrorDecl = undefined;
    for (codes, 0..) |code, i| out[i] = .{
        .code = code,
        .summary = @import("core/root.zig").error_text.summary(code),
    };
    break :blk out;
};

const checkpoint_param: s.Field = .{
    .name = "checkpoint",
    .summary = "Checkpoint ID (c followed by a lowercase UUID v4)",
    .type = str,
    .required = true,
};

const mapping = array(obj(&.{ field("previous", str, true), field("current", str, true) }));

fn rverb(
    comptime n: []const u8,
    comptime params: []const s.Field,
    comptime result: s.Type,
    comptime summary: []const u8,
) s.Verb {
    return .{
        .name = n,
        .summary = summary,
        .params = params,
        .result = result,
        .grant = .admin,
        .errors = &recovery_errors,
    };
}

pub const recovery_verbs = [_]s.Verb{
    rverb(
        "recovery.checkpoint",
        &.{},
        obj(&.{ field("checkpoint", str, true), field("generation", int, true) }),
        "Durably write a checkpoint of the session/workspace/split topology and pane states now " ++
            "(requires recovery.enabled).",
    ),
    rverb(
        "recovery.list",
        &.{},
        obj(
            &.{
                field(
                    "checkpoints",
                    array(
                        obj(
                            &.{
                                field("checkpoint", str, true),
                                field(
                                    "status",
                                    .{
                                        .kind = .string,
                                        .choices = &.{
                                            "valid",
                                            "corrupt",
                                            "incompatible",
                                            "expired",
                                            "unsafe",
                                            "future",
                                        },
                                    },
                                    true,
                                ),
                                field("generation", int, false),
                            },
                        ),
                    ),
                    true,
                ),
            },
        ),
        "List this socket's checkpoints with their status; never reveals payload.",
    ),
    rverb(
        "recovery.inspect",
        &.{checkpoint_param},
        obj(
            &.{
                field("checkpoint", str, true),
                field("generation", int, true),
                field("shutdown", .{ .kind = .string, .choices = &.{ "open", "clean" } }, true),
                field("sessions", int, true),
                field("workspaces", int, true),
                field("panes", int, true),
                field("text_panes", int, true),
                field("expired_text_panes", int, true),
            },
        ),
        "Counts of a valid checkpoint; returns no terminal content.",
    ),
    rverb(
        "recovery.restore",
        &.{checkpoint_param},
        obj(
            &.{
                field("checkpoint", str, true),
                field("sessions", mapping, true),
                field("workspaces", mapping, true),
                field("panes", mapping, true),
            },
        ),
        "Restore a valid checkpoint into an empty server as exited archive panes with fresh IDs," ++
            " then start every restore=relaunch pane again from its saved spawn spec, in place " ++
            "of its archive (panes maps it to the new pane). Signals no process; cleanup of old " ++
            "processes is unverified. A relaunch that fails to start ends the call with its " ++
            "error; the restored archives stay.",
    ),
    rverb(
        "recovery.forget",
        &.{checkpoint_param},
        obj(&.{}),
        "Delete one checkpoint file (any status except unsafe), then sync the store.",
    ),
};

/// Product and events verbs only, for unit tests that bind no recovery handler.
pub const core_model: s.Schema = .{
    .tool = "venomx",
    .summary = "core",
    .verbs = &(product ++ .{events}),
};

pub const model: s.Schema = .{
    .tool = "venomx",
    .summary = tool_summary,
    .verbs = &(product ++ recovery_verbs ++ theme_verbs ++ .{events}),
    .start_here = &start_here,
    .help_hidden = &.{ "events", "floats", "popup", "keys", "screen" },
};

// `core/verb_names.zig` lists these verbs for the key bindings, which may not
// import this file: it must name each verb but `events` exactly once.
comptime {
    @setEvalBranchQuota(200_000);
    const verb_names = @import("core/root.zig").verb_names;
    var declared = 0;
    for (model.verbs) |v| {
        if (@import("std").mem.eql(u8, v.name, "events")) continue;
        declared += 1;
        if (!verb_names.known(v.name)) @compileError("add " ++ v.name ++ " to core/verb_names.zig");
    }
    if (declared != verb_names.names.len)
        @compileError("core/verb_names.zig names a verb twice or one the schema does not declare");
}

/// One line on what venomx is: the schema summary and the caption of
/// `--version`, `--help` and `doctor`.
pub const tool_summary = "Terminal multiplexer for humans and agents";

/// `--help`'s START HERE: the few commands a person starts with.
const start_here = [_]s.StartHere{
    .{ .command = "", .summary = "join the running session as another screen, else start one" },
    .{ .command = "attach", .summary = "attach this terminal to the last session" },
    .{ .command = "session list", .summary = "the sessions, their tags and what needs attention" },
    .{ .command = "pane list", .summary = "the panes of every session" },
    .{ .command = "doctor", .summary = "check the server, config, panes and recovery" },
};

/// Removals by an on_exit cascade carry `reason` (`on_exit` for
/// the pane, `empty` for its emptied workspace and session); explicit removals
/// carry none.
const removal_reason = field(
    "reason",
    .{ .kind = .string, .choices = &.{ "on_exit", "empty" } },
    false,
);

const base_events = blk: {
    var out = proto.events.catalog.entries;
    for (&out) |*e| if (@import("std").mem.eql(u8, e.name, "pane.removed")) {
        e.fields = &.{ pane, removal_reason };
    } else if (@import("std").mem.eql(u8, e.name, "pane.created")) {
        // Floats and popups carry their layer and geometry;
        // absent layer means tiled. `tags` is the pane's tag map at
        // creation (additive), so attached screens match `when` without a resync.
        e.fields = &.{
            pane,
            pane_session,
            field("layer", layer_type, false),
            field("workspace", str, false),
            field("float", float_wire, false),
            field("screen", str, false),
            field("anchor", str, false),
            field("scope", str, false),
            field("drawer", drawer_wire, false),
            field("tags", tag_map, false),
            field("argv0", argv0_type, false),
            field("stashed", boolean, false),
            stash_order,
        };
    } else if (@import("std").mem.eql(u8, e.name, "command.started") and
        !hasField(e.fields, "cmdline"))
    {
        // The shell's untrusted command line from OSC 133 C,
        // until venom-std's shared catalog carries it.
        e.fields = &.{ pane, field("command", str, true), field("cmdline", str, false) };
    } else if (@import("std").mem.eql(u8, e.name, "command.finished") and
        !hasField(e.fields, "duration_ms"))
    {
        // How long the command ran, and its command line when the shell
        // sent one.
        e.fields = &(e.fields[0..e.fields.len].* ++ .{
            field("duration_ms", int, true),
            field("cmdline", str, false),
        });
    };
    const frozen = out;
    break :blk frozen;
};

pub const catalog = base_events ++ [_]proto.events.catalog.Entry{
    .{
        .name = "session.created",
        .resource_kind = "session",
        .fields = &.{ session, name, field("tags", tag_map, false) },
    },
    .{ .name = "session.renamed", .resource_kind = "session", .fields = &.{ session, name } },
    .{
        .name = "session.tags_changed",
        .resource_kind = "session",
        .fields = &.{ session, field("tags", tag_map, true), revision },
    },
    .{
        .name = "session.env_changed",
        .resource_kind = "session",
        .fields = &.{ session, env_names, revision },
    },
    .{
        .name = "session.attention_changed",
        .resource_kind = "session",
        .fields = &.{
            session,
            field("urgent", int, true),
            field("warn", int, true),
            field("info", int, true),
            revision,
        },
    },
    .{
        .name = "session.removed",
        .resource_kind = "session",
        .fields = &.{ session, removal_reason },
    },
    .{ .name = "workspace.created", .resource_kind = "workspace", .fields = &layout_fields },
    .{
        .name = "workspace.layout_changed",
        .resource_kind = "workspace",
        .fields = &changed_fields,
    },
    .{
        .name = "workspace.renamed",
        .resource_kind = "workspace",
        .fields = &.{ workspace, session, name },
    },
    .{
        .name = "workspace.removed",
        .resource_kind = "workspace",
        .fields = &.{ workspace, session, removal_reason },
    },
    // The foreground process name changed (absent: unknown).
    .{
        .name = "pane.process_changed",
        .resource_kind = "pane",
        .fields = &.{ pane, field("process", str, false) },
    },
    .{
        .name = "pane.terminating",
        .resource_kind = "pane",
        .fields = &.{ pane, field("requested_signal", str, true) },
    },
    // server.stop was accepted: screens detach, the server exits.
    .{ .name = "server.stopping", .resource_kind = "server", .fields = &.{}, .public = true },
    .{
        .name = "recovery.restored",
        .resource_kind = "server",
        .fields = &.{ field("checkpoint", str, true), field("cleanup_unverified", boolean, true) },
    },
    // Trusted run events. Never argv, shell text, key, output, environment or cwd.
    .{
        .name = "run.started",
        .resource_kind = "run",
        .fields = &.{ field("run", str, true), pane },
    },
    .{
        .name = "run.terminating",
        .resource_kind = "run",
        .fields = &.{ field("run", str, true), field("cause", run_cause, true) },
    },
    .{
        .name = "run.completed",
        .resource_kind = "run",
        .fields = &.{
            field("run", str, true),
            pane,
            field("outcome", run_outcome, true),
            field("exit_code", byte, false),
            field("signal", str, false),
            field("cause", run_cause, false),
        },
    },
    .{ .name = "run.expired", .resource_kind = "run", .fields = &.{field("run", str, true)} },
    // Principal events, resource `principal:<id>`. Never a token, a label or request params.
    .{
        .name = "principal.created",
        .resource_kind = "principal",
        .fields = &.{
            field(
                "kind",
                .{ .kind = .string, .choices = &.{ "pane", "agent", "token", "process" } },
                true,
            ),
            field("parent", str, true),
            field("grants", grants, true),
            field("expires", str, false),
            field("pane", str, false),
        },
    },
    .{
        .name = "principal.revoked",
        .resource_kind = "principal",
        .fields = &.{
            field(
                "reason",
                .{ .kind = .string, .choices = &.{ "revoked", "expired", "exited" } },
                true,
            ),
            field("cascade", int, true),
        },
    },
    .{
        .name = "principal.denied",
        .resource_kind = "principal",
        .fields = &.{
            field("verb", str, true),
            field(
                "right",
                .{
                    .kind = .string,
                    .choices = &.{ "read", "write", "respond", "files", "spawn", "admin" },
                },
                true,
            ),
            field("resource", str, false),
            field("suppressed", int, false),
        },
    },
    // Tags, status segments, attention and notifications.
    .{
        .name = "pane.tags_changed",
        .resource_kind = "pane",
        .fields = &.{ pane, field("tags", tag_map, true), revision },
    },
    .{
        .name = "pane.attention_changed",
        .resource_kind = "pane",
        .fields = &.{ pane, field("level", level, true), field("reason", str, true), revision },
    },
    .{
        .name = "status.changed",
        .resource_kind = "status",
        .fields = &.{ field("id", str, true), revision, field("segment", segment, true) },
    },
    .{
        .name = "status.cleared",
        .resource_kind = "status",
        .fields = &.{
            field("id", str, true),
            field(
                "reason",
                .{
                    .kind = .string,
                    .choices = &.{
                        "clear",
                        "ttl",
                        "disconnect",
                        "revoked",
                        "rule",
                        "exec",
                        "pane",
                    },
                },
                true,
            ),
        },
    },
    .{
        .name = "status.clicked",
        .resource_kind = "status",
        .fields = &.{
            field("id", str, true),
            field("screen", str, true),
            field("pane", str, false),
        },
    },
    // Status rules.
    .{
        .name = "status.rule_changed",
        .resource_kind = "status",
        .fields = &.{ field("id", str, true), revision, field("rule", rule, true) },
    },
    .{
        .name = "status.rule_cleared",
        .resource_kind = "status",
        .fields = &.{
            field("id", str, true),
            field(
                "reason",
                .{ .kind = .string, .choices = &.{ "clear", "disconnect", "revoked" } },
                true,
            ),
        },
    },
    // Placement rules set with rule.set.
    .{
        .name = "rule.changed",
        .resource_kind = "rules",
        .fields = &.{ field("id", str, true), revision, field("placement", placement_rule, true) },
    },
    .{
        .name = "rule.cleared",
        .resource_kind = "rules",
        .fields = &.{
            field("id", str, true),
            field("reason", .{ .kind = .string, .choices = &.{"clear"} }, true),
        },
    },
    .{ .name = "notify.posted", .resource_kind = "notification", .fields = &notification_fields },
    .{
        .name = "notify.read",
        .resource_kind = "notification",
        .fields = &.{field("id", str, true)},
    },
    .{
        .name = "notify.closed",
        .resource_kind = "notification",
        .fields = &.{ field("id", str, true), field("reason", notify_reason, true) },
    },
    // Do-not-disturb turned on, off or over, by notify.dnd or when its `for` ran out.
    .{
        .name = "notify.dnd_changed",
        .resource_kind = "server",
        .fields = &.{ field("dnd", boolean, true), field("until_ms", int, false) },
    },
    .{
        .name = "notify.action_invoked",
        .resource_kind = "notification",
        .fields = &.{
            field("id", str, true),
            field("action", str, true),
            field("screen", str, false),
        },
    },
    // keys.changed (below): screens reload their binds on it.
    // Floats and popups.
    .{
        .name = "pane.placed",
        .resource_kind = "pane",
        .fields = &.{
            pane,
            pane_workspace,
            field("layer", layer_type, true),
            field("float", float_wire, false),
        },
    },
    .{
        .name = "pane.raised",
        .resource_kind = "pane",
        .fields = &.{ pane, workspace, field("z", int, true) },
    },
    .{
        .name = "pane.moved",
        .resource_kind = "pane",
        .fields = &.{
            pane,
            session,
            field("from_workspace", str, true),
            field("to_workspace", str, true),
        },
    },
    .{
        .name = "pane.stashed",
        .resource_kind = "pane",
        .fields = &.{ pane, workspace, field("layer", layer_type, false), stash_order },
    },
    .{
        .name = "pane.shown",
        .resource_kind = "pane",
        .fields = &.{
            pane,
            workspace,
            field("session", str, false),
            field("layer", layer_type, false),
            field("float", float_wire, false),
        },
    },
    // A pane's clipboard write, for the one screen that copies it.
    .{
        .name = "pane.clipboard",
        .resource_kind = "pane",
        .fields = &.{
            pane,
            field("screen", str, true),
            field("selection", .{ .kind = .string, .choices = &.{ "c", "p", "s" } }, true),
            .{
                .name = "data",
                .summary = "The written bytes in base64; sent only to the screen's principal, " ++
                    "other readers get the event without it",
                .type = str,
            },
        },
    },
    .{
        .name = "keys.changed",
        .resource_kind = "keys",
        .fields = &.{
            field(
                "layer",
                .{ .kind = .string, .choices = &.{ "builtin", "registered", "defaults", "user" } },
                true,
            ),
            field("name", str, true),
            revision,
        },
    },
    .{
        .name = "keys.hints_changed",
        .resource_kind = "pane",
        .fields = &.{
            pane,
            field("hints", array(key_hint), true),
            field("capture", boolean, false),
        },
    },
    .{
        .name = "keys.invoked",
        .resource_kind = "session",
        .fields = &.{
            field("name", str, true),
            field("keys", str, true),
            .{
                .name = "pane",
                .summary = "The focused pane; omitted on an empty workspace",
                .type = str,
            },
            field("workspace", str, false),
            session,
            .{
                .name = "ticket",
                .summary = "The pressing screen's ticket; sent only to the registrant, other " ++
                    "readers of the session get the event without it",
                .type = str,
            },
        },
    },
    .{
        .name = "screen.popup",
        .resource_kind = "pane",
        .fields = &.{ field("screen", str, true), pane, field("show", boolean, false) },
    },
    .{
        .name = "screen.run",
        .resource_kind = "screen",
        .fields = &.{
            field("screen", str, true),
            field("command", str, true),
            field("args", str, false),
        },
    },
    .{
        .name = "screen.attached",
        .resource_kind = "screen",
        .fields = &.{
            field("screen", str, true),
            field("name", str, false),
            field("session", str, false),
        },
    },
    .{
        .name = "screen.detached",
        .resource_kind = "screen",
        .fields = &.{field("screen", str, true)},
    },
    .{
        .name = "theme.changed",
        .resource_kind = "theme",
        .fields = &.{ name, field("kind", theme_kind, true), field("screen", str, false) },
        .public = true,
    },
    .{
        .name = "screen.workspace_changed",
        .resource_kind = "screen",
        .fields = &.{ field("screen", str, true), session, workspace },
    },
    .{
        .name = "screen.focus_changed",
        .resource_kind = "screen",
        .fields = &.{
            field("screen", str, true),
            session,
            workspace,
            field("pane", str, false),
            field("host_focused", boolean, true),
        },
    },
    .{
        .name = "screen.zoom_changed",
        .resource_kind = "screen",
        .fields = &.{ field("screen", str, true), session, workspace, field("pane", str, false) },
    },
    .{
        .name = "screen.map_changed",
        .resource_kind = "screen",
        .fields = &.{ field("screen", str, true), session, workspace, field("map", str, false) },
    },
    .{
        .name = "screen.moved",
        .resource_kind = "session",
        .fields = &.{
            field("screen", str, true),
            session,
            field("workspace", str, false),
            field("pane", str, false),
        },
    },
};

/// The key and screen summary that `attach --help` ends with.
const attach_description =
    "Every default key is a direct mod bind (mod is alt, see keys.mod): " ++
    "alt+h j k l move focus, alt+H J K L swap panes, alt+1-9 a workspace, " ++
    "alt+t a terminal, alt+q close pane, alt+z zoom (this screen only), " ++
    "alt+r resize, alt+y copy mode, alt+w workspaces, alt+s sessions " ++
    "(alt+D or alt+s d detaches), alt+; command, alt+escape lock (every key goes to " ++
    "the pane until alt+escape again, or ctrl+alt+b, see keys.maps.lock), " ++
    "alt+/ every key. After the first key of a sequence a which-key menu " ++
    "lists the next keys after a moment (keys.menu_delay_ms); Esc cancels " ++
    "and clears the selection, Backspace goes up one level. A leader (none " ++
    "by default, see keys.leader) then a key runs a bind of keys.main, which " ++
    "you write; the leader twice sends it to the pane. Every other key " ++
    "reaches the focused pane unchanged. " ++
    "Mouse wheel scrolls; " ++
    "left drag selects and copies with OSC 52. Screens use the " ++
    "owner file by default; VENOMX_TOKEN overrides it. Inside a venomx pane " ++
    "the pane's own rights apply. The server must already be running. " ++
    "With --raw=true and --pane, use host scrollback and forward host input " ++
    "unchanged (the leader then d detaches; the leader twice sends it). A size " ++
    "mismatch switches to single-pane emulation.";

/// Compiled extension: discoverable CLI commands, never server verbs.
/// It adds `new` (also the bare `venomx` command) and makes the
/// attach selector optional.
pub const local = .{ .{
    .name = "attach",
    .summary = "Attach this terminal to a session (its lowest-ID workspace) or one pane. Give " ++
        "at most one of session or pane; with neither, attach to the most recently attached " ++
        "session, else the most recently created one. Never starts a server or creates " ++
        "anything. " ++ attach_description,
    .interactive = true,
    .params = .{
        .{
            .name = "session",
            .summary = "Session ID, or the name of exactly one session",
            .type = .{ .kind = .string },
        },
        .{ .name = "pane", .summary = "Pane ID", .type = .{ .kind = .string } },
        .{
            .name = "raw",
            .summary = "Raw single-pane passthrough; requires --pane, falls back to emulation " ++
                "on size mismatch",
            .type = .{ .kind = .boolean },
            .default = false,
        },
        .{
            .name = "history",
            .summary = "Scrollback rows to backfill per pane",
            .type = .{ .kind = .integer, .min = 0 },
            .default = 10000,
        },
        .{
            .name = "name",
            .summary = "This screen's name, shown by screen list; default: $VENOMX_SCREEN, else " ++
                "the lowest free number (1, 2, ...). A name keeps the session and workspace it " ++
                "showed last: without --session it returns there",
            .type = .{ .kind = .string },
        },
        .{
            .name = "take",
            .summary = "Take the name over from the terminal that has it, which detaches",
            .type = .{ .kind = .boolean },
            .default = false,
        },
    },
    .result = .{ .kind = .object, .fields = .{} },
    .errors = .{
        .{
            .code = "invalid_params.selector",
            .summary = "Both session and pane were given, or raw without pane",
        },
        .{
            .code = "invalid_params.name",
            .summary = "The screen name is empty, over 128 bytes, not UTF-8 or has control " ++
                "characters",
        },
        .{
            .code = "conflict.screen_name",
            .summary = "Another terminal has the screen name; --take takes it over",
        },
        .{
            .code = "not_found.session",
            .summary = "No such session, or no session at all for a selector-less attach",
        },
        .{
            .code = "conflict.ambiguous_name",
            .summary = "Several sessions have the name given as session; data.sessions lists " ++
                "their IDs",
        },
        .{ .code = "not_found.pane", .summary = "No such pane" },
        .{ .code = "denied.read", .summary = "The caller cannot read the target" },
    },
}, .{
    .name = "new",
    .summary = "Start a new session with one shell and attach to it, like tmux new-session. " ++
        "Bare `venomx` is `new --join=true`: it joins a running session as another screen, and " ++
        "makes one only when there is none. Starts an on-demand server (serve --lifetime " ++
        "on-demand --origin interactive) when none runs and daemon.interactive_start allows it, " ++
        "authorizing as the owner through the owner file. The session is named after the " ++
        "working directory's basename unless --name is given. Its pane uses on_exit=remove, so " ++
        "exiting the shell leaves the session with an empty workspace; the session stays (and " ++
        "an on-demand server with it) until it is closed or the server stops. Short forms: -A " ++
        "for --attach-existing=true, -d for --detached=true, --nested for --nested=true; a " ++
        "trailing `-- program args...` sets --argv. Refused inside a venomx pane (VENOMX_PANE " ++
        "or VENOMX_PRINCIPAL set) unless --nested=true, which uses the caller's own token " ++
        "against a running server and never starts one. Agents must not use it.",
    .interactive = true,
    .params = .{
        .{
            .name = "name",
            .summary = "Session name; default: the basename of the working directory (/ gives " ++
                "root), truncated to 128 bytes",
            .type = .{ .kind = .string },
        },
        .{
            .name = "cwd",
            .summary = "Absolute working directory of the shell; default: the caller's",
            .type = .{ .kind = .string },
        },
        .{
            .name = "attach_existing",
            .summary = "If exactly one session has this name, attach to it instead of creating " ++
                "one (-A)",
            .type = .{ .kind = .boolean },
            .default = false,
        },
        .{
            .name = "join",
            .summary = "When a session exists, attach to it as another screen instead of " ++
                "creating one: the session the screen's name showed last, else the one attached " ++
                "last, else the newest (bare venomx)",
            .type = .{ .kind = .boolean },
            .default = false,
        },
        .{
            .name = "detached",
            .summary = "Create the session but do not attach (-d); prints the new IDs",
            .type = .{ .kind = .boolean },
            .default = false,
        },
        .{
            .name = "nested",
            .summary = "Allow running inside a venomx pane against a running server with the " ++
                "caller's own token; never starts a server",
            .type = .{ .kind = .boolean },
            .default = false,
        },
        .{
            .name = "config",
            .summary = "Config file of the server this starts, instead of VENOMX_CONFIG or " ++
                "$XDG_CONFIG_HOME/venomx/config.json. A file that does not exist means the " ++
                "default settings; changing a setting creates it. A running server that uses " ++
                "another file is an error",
            .type = .{ .kind = .string },
        },
        .{
            .name = "argv",
            .summary = "Program and arguments to run instead of the login shell; default: " ++
                "$SHELL (absolute and executable), else the password-database shell, else " ++
                "/bin/sh, as a login shell",
            .type = .{ .kind = .array, .items = .{ .kind = .string } },
        },
        .{
            .name = "history",
            .summary = "Scrollback rows to backfill per pane",
            .type = .{ .kind = .integer, .min = 0 },
            .default = 10000,
        },
    },
    .result = .{ .kind = .object, .fields = .{
        .{
            .name = "session",
            .summary = "Session ID (with --detached=true)",
            .type = .{ .kind = .string },
        },
        .{
            .name = "workspace",
            .summary = "Workspace ID (with --detached=true)",
            .type = .{ .kind = .string },
        },
        .{
            .name = "pane",
            .summary = "Pane ID (with --detached=true)",
            .type = .{ .kind = .string },
        },
        .{
            .name = "attached",
            .summary = "True when an existing session was reused (-A)",
            .type = .{ .kind = .boolean },
        },
    } },
    .errors = .{
        .{
            .code = "denied.startup_context",
            .summary = "Run inside a venomx pane (VENOMX_PANE or VENOMX_PRINCIPAL set) without " ++
                "--nested=true, or with no server running and a manager's marker above the caller",
        },
        .{
            .code = "conflict.ambiguous_name",
            .summary = "attach_existing matched several sessions; data.sessions lists their IDs",
        },
        .{
            .code = "conflict.config",
            .summary = "The running server uses another config file than --config; " ++
                "data.config names it",
        },
        .{
            .code = "unavailable.not_running",
            .summary = "No server runs and starting one is not allowed " ++
                "(daemon.interactive_start=false, or --nested)",
        },
        .{
            .code = "unavailable.startup_failed",
            .summary = "The server candidate failed during startup",
        },
        .{
            .code = "unavailable.startup_deadline",
            .summary = "The server did not become ready within daemon.startup_timeout_ms",
        },
        .{
            .code = "invalid_params.startup_config",
            .summary = "The startup configuration could not be read",
        },
        .{ .code = "invalid_params.name", .summary = "invalid display name" },
        .{ .code = "invalid_params.argv", .summary = "empty argv or NUL in argv" },
        .{ .code = "invalid_params.cwd", .summary = "cwd is not an absolute path" },
        .{ .code = "not_found.cwd", .summary = "cwd does not name an existing directory" },
        .{ .code = "unavailable.cwd", .summary = "cwd exists but cannot be entered" },
        .{ .code = "unavailable.spawn", .summary = "The program could not be started" },
        .{ .code = "unavailable.shutdown", .summary = "The server is shutting down" },
        .{ .code = "denied.token", .summary = "Token authentication failed" },
        .{ .code = "denied.write", .summary = "The caller cannot create sessions" },
        .{ .code = "denied.spawn", .summary = "The caller cannot start processes" },
        .{ .code = "not_found.session", .summary = "The session vanished before attach" },
    },
}, .{
    .name = "server.list",
    .summary = "List the running servers: the default one and those started with --server " ++
        "<name>. A server on a --socket outside the runtime directory is not listed.",
    .params = .{},
    .result = .{ .kind = .object, .fields = .{
        .{
            .name = "servers",
            .summary = "The default server first, then by name",
            .type = .{ .kind = .array, .items = .{ .kind = .object, .fields = .{
                .{
                    .name = "name",
                    .summary = "What --server calls it",
                    .type = .{ .kind = .string },
                    .required = true,
                },
                .{
                    .name = "socket",
                    .summary = "Absolute path of its socket",
                    .type = .{ .kind = .string },
                    .required = true,
                },
                .{
                    .name = "sessions",
                    .summary = "How many sessions it has; absent when it does not say",
                    .type = .{ .kind = .integer },
                },
                .{
                    .name = "config",
                    .summary = "Absolute path of its config file; absent when it does not say",
                    .type = .{ .kind = .string },
                },
            } } },
            .required = true,
        },
    } },
    .errors = .{},
}, .{
    .name = "shell.init",
    .summary = "Print the shell integration snippet for zsh, bash or fish: inside a venomx pane " ++
        "it sends OSC 133 marks with the command line, so the status line shows `ping " ++
        "google.com` rather than the shell. Without --json it prints only the script. Load it " ++
        "from your rc file with `eval \"$(venomx shell init --shell=zsh)\"` (or bash), or " ++
        "`venomx shell init --shell=fish | source`. Outside a venomx pane, and on a second load," ++
        " the snippet does nothing. Needs no server.",
    .params = .{
        .{
            .name = "shell",
            .summary = "Which shell's snippet",
            .type = .{ .kind = .string, .choices = .{ "zsh", "bash", "fish" } },
            .required = true,
        },
    },
    .result = .{ .kind = .object, .fields = .{
        .{
            .name = "shell",
            .summary = "The shell",
            .type = .{ .kind = .string },
            .required = true,
        },
        .{
            .name = "script",
            .summary = "The snippet to evaluate",
            .type = .{ .kind = .string },
            .required = true,
        },
    } },
    .errors = .{},
}, .{
    .name = "launchpad.list",
    .summary = "List the launchpad's apps, best first: the launchpad.entries of the config, " ++
        "the terminal apps (Terminal=true) of the installed desktop entries, from the XDG data dirs " ++
        "and the share directories next to the programs on PATH, and, " ++
        "when their program is on PATH, a small catalogue of known terminal apps " ++
        "(launchpad.sources picks them; the first launchpad-catalogue.json in " ++
        "$XDG_CONFIG_HOME/venomx, then venomx/ in $XDG_CONFIG_DIRS, replaces the built-in one). " ++
        "A query ranks them by a fuzzy match over name, keywords and program, plus a boost for " ++
        "apps launched often and lately (the history in " ++
        "$XDG_STATE_HOME/venomx/launchpad-history); with no query they come by that history, " ++
        "then in config order. Apps whose program is not on PATH come last, with " ++
        "installed=false. Reads the config from the running server. With --mode switch it " ++
        "lists the switch mode's rows instead (rows and here, not items): every session the " ++
        "caller may read, each followed by its workspaces in number order and their panes, " ++
        "best first for a query, so a replacement menu can move there with screen.show, " ++
        "screen.focus or screen.switch.",
    .params = .{
        .{
            .name = "query",
            .summary = "Fuzzy query; every space-separated term must match",
            .type = .{ .kind = .string },
        },
        .{
            .name = "mode",
            .summary = "List the apps, or the switch mode's sessions, workspaces and panes",
            .type = .{ .kind = .string, .choices = .{ "apps", "switch" } },
            .default = "apps",
        },
    },
    .result = .{ .kind = .object, .fields = .{
        .{
            .name = "rows",
            .summary = "--mode switch: sessions, workspaces and panes, best first",
            .type = .{ .kind = .array, .items = .{ .kind = .object, .fields = .{
                .{
                    .name = "kind",
                    .summary = "What the row is",
                    .type = .{ .kind = .string, .choices = .{ "session", "workspace", "pane" } },
                    .required = true,
                },
                .{
                    .name = "session",
                    .summary = "The session's ID",
                    .type = .{ .kind = .string },
                    .required = true,
                },
                .{
                    .name = "session_name",
                    .summary = "The session's name, else its ID",
                    .type = .{ .kind = .string },
                    .required = true,
                },
                .{
                    .name = "workspace",
                    .summary = "The workspace's ID (workspace and pane rows)",
                    .type = .{ .kind = .string },
                },
                .{
                    .name = "number",
                    .summary = "The workspace's number (workspace and pane rows)",
                    .type = .{ .kind = .integer },
                },
                .{
                    .name = "name",
                    .summary = "A session's or workspace's name; a pane's app",
                    .type = .{ .kind = .string },
                    .required = true,
                },
                .{
                    .name = "title",
                    .summary = "A pane's title",
                    .type = .{ .kind = .string },
                },
                .{
                    .name = "cwd",
                    .summary = "A pane's working directory",
                    .type = .{ .kind = .string },
                },
                .{
                    .name = "count",
                    .summary = "A session's workspaces, a workspace's panes",
                    .type = .{ .kind = .integer },
                },
                .{
                    .name = "shown_on",
                    .summary = "The screens showing a workspace (names, else IDs)",
                    .type = .{ .kind = .array, .items = .{ .kind = .string } },
                },
                .{
                    .name = "attention",
                    .summary = "A session's roll-up, or a pane's own level counted once",
                    .type = .{ .kind = .object, .fields = .{
                        .{
                            .name = "urgent",
                            .summary = "Urgent panes",
                            .type = .{ .kind = .integer },
                            .required = true,
                        },
                        .{
                            .name = "warn",
                            .summary = "Panes asking for attention",
                            .type = .{ .kind = .integer },
                            .required = true,
                        },
                        .{
                            .name = "info",
                            .summary = "Panes with news",
                            .type = .{ .kind = .integer },
                            .required = true,
                        },
                    } },
                    .required = true,
                },
                .{
                    .name = "stashed",
                    .summary = "A stashed pane",
                    .type = .{ .kind = .boolean },
                    .required = true,
                },
                .{
                    .name = "exited",
                    .summary = "A pane whose program exited",
                    .type = .{ .kind = .boolean },
                    .required = true,
                },
                .{
                    .name = "pane",
                    .summary = "A pane row's pane",
                    .type = .{ .kind = .string },
                },
                .{
                    .name = "focus",
                    .summary = "The pane a move focuses: the pane itself, or a workspace's " ++
                        "first tile (else float); none when there is none to focus",
                    .type = .{ .kind = .string },
                },
            } } },
        },
        .{
            .name = "here",
            .summary = "--mode switch: the screen showing the caller's pane ($VENOMX_PANE) and " ++
                "what it shows; empty outside a pane",
            .type = .{ .kind = .object, .fields = .{
                .{ .name = "screen", .summary = "The screen's ID", .type = .{ .kind = .string } },
                .{
                    .name = "session",
                    .summary = "The session it shows",
                    .type = .{ .kind = .string },
                },
                .{
                    .name = "workspace",
                    .summary = "The workspace it shows",
                    .type = .{ .kind = .string },
                },
            } },
        },
        .{
            .name = "items",
            .summary = "The apps, best first (not with --mode switch)",
            .type = .{ .kind = .array, .items = .{ .kind = .object, .fields = .{
                .{
                    .name = "id",
                    .summary = "What launchpad run takes: the entry's name",
                    .type = .{ .kind = .string },
                    .required = true,
                },
                .{
                    .name = "source",
                    .summary = "entry (config), desktop (a desktop entry) or catalogue",
                    .type = .{ .kind = .string, .choices = .{ "entry", "desktop", "catalogue" } },
                    .required = true,
                },
                .{
                    .name = "rank",
                    .summary = "Position, from 1",
                    .type = .{ .kind = .integer },
                    .required = true,
                },
                .{
                    .name = "score",
                    .summary = "Match score plus the history's boost",
                    .type = .{ .kind = .integer },
                    .required = true,
                },
                .{
                    .name = "installed",
                    .summary = "Its program is on PATH (a cmd entry always is)",
                    .type = .{ .kind = .boolean },
                    .required = true,
                },
                .{
                    .name = "argv",
                    .summary = "What runs; a cmd entry runs /bin/sh -c cmd",
                    .type = .{ .kind = .array, .items = .{ .kind = .string } },
                    .required = true,
                },
                .{
                    .name = "description",
                    .summary = "The entry's description",
                    .type = .{ .kind = .string },
                },
                .{
                    .name = "layer",
                    .summary = "The entry's layer",
                    .type = .{ .kind = .string, .choices = .{ "tile", "float" } },
                },
                .{
                    .name = "workspace",
                    .summary = "The entry's workspace",
                    .type = .{ .kind = .string },
                },
                .{
                    .name = "launches",
                    .summary = "Launches in the history",
                    .type = .{ .kind = .integer },
                },
                .{
                    .name = "last_launch",
                    .summary = "Unix seconds of the last launch",
                    .type = .{ .kind = .integer },
                },
            } } },
        },
    } },
    .errors = launchpad_errors,
}, .{
    .name = "launchpad.run",
    .summary = "Launch an app of the launchpad by id (`venomx launchpad run <id>` works too), " ++
        "record the launch in the history and move the caller's screens to it (screen.focus " ++
        "from the caller's pane, else from --near). The working directory is the entry's cwd, " ++
        "else launchpad.cwd: focused (the reference pane's reported cwd, else its session's " ++
        "root tag, else $HOME), session (the root tag, else $HOME), home, or a path; never the " ++
        "server's. The reference pane is --near, else the caller's own pane ($VENOMX_PANE). It " ++
        "opens with pane.open (a new workspace without a ticket: workspace.create) and " ++
        "rules_first: --layer, --workspace, --stashed and the entry's layer, float and " ++
        "workspace beat the server's placement rules, and a matching rule's layer, float, " ++
        "workspace, screen and on_exit beat the rest. Else the app opens next to the reference " ++
        "pane, splitting a live tile on the --split side; --split none opens in the reference " ++
        "pane's workspace. An app whose program is not on PATH starts nothing " ++
        "(unavailable.spawn, reason not_found). on_exit is a matching rule's, else the " ++
        "entry's, else launchpad.on_exit (keep_failed: the pane stays only when the app fails).",
    .params = .{
        .{
            .name = "id",
            .summary = "The app's id, from launchpad list",
            .type = .{ .kind = .string },
            .required = true,
        },
        .{
            .name = "layer",
            .summary = "tile or float; default: the entry's, else the server's rules",
            .type = .{ .kind = .string, .choices = .{ "tile", "float" } },
        },
        .{
            .name = "workspace",
            .summary = "Workspace ID, number or name; default: the entry's, else the reference " ++
                "pane's",
            .type = .{ .kind = .string },
        },
        .{
            .name = "stashed",
            .summary = "Start it stashed (hidden, running); focus does not move",
            .type = .{ .kind = .boolean },
            .default = false,
        },
        .{
            .name = "near",
            .summary = "The reference pane: open beside it and start in its working directory",
            .type = .{ .kind = .string },
        },
        .{
            .name = "split",
            .summary = "Where a tiled app opens: beside the reference pane along its longer " ++
                "side, right of it, below it, or none (the server's pick in its workspace)",
            .type = .{ .kind = .string, .choices = .{ "beside", "right", "down", "none" } },
            .default = "beside",
        },
        .{
            .name = "ticket",
            .summary = "A screen ticket (valid 10 s, from a binding's {ticket}): the pane " ++
                "belongs to that screen and outlives the caller",
            .type = .{ .kind = .string },
        },
    },
    .result = .{ .kind = .object, .fields = .{
        .{
            .name = "id",
            .summary = "The app's id",
            .type = .{ .kind = .string },
            .required = true,
        },
        .{
            .name = "pane",
            .summary = "The new pane",
            .type = .{ .kind = .string },
            .required = true,
        },
        .{ .name = "workspace", .summary = "Its workspace", .type = .{ .kind = .string } },
        .{ .name = "session", .summary = "Its session", .type = .{ .kind = .string } },
        .{ .name = "layer", .summary = "tile or float", .type = .{ .kind = .string } },
        .{
            .name = "stashed",
            .summary = "Started stashed",
            .type = .{ .kind = .boolean },
            .required = true,
        },
        .{
            .name = "cwd",
            .summary = "The working directory it started in",
            .type = .{ .kind = .string },
        },
        .{
            .name = "focused",
            .summary = "A screen moved to it",
            .type = .{ .kind = .boolean },
            .required = true,
        },
    } },
    .errors = launchpad_errors,
}, .{
    .name = "launchpad.menu",
    .summary = "The launchpad (bare `venomx launchpad` runs it too): a small full-screen " ++
        "program for a popup (the built-in mod+d bind opens it in a popup with the venomx.launchpad " ++
        "float preset). Type to filter the apps of launchpad list; up and down (or ctrl+p, " ++
        "ctrl+n) pick one. enter opens it beside the reference pane and focuses it, ctrl+v to " ++
        "its right, ctrl+s below it, ctrl+f as a float, ctrl+t in a new workspace, ctrl+g " ++
        "stashed; ctrl+o opens it and keeps the menu open. shift+delete forgets the picked " ++
        "app's launches. esc closes. A failed launch keeps the menu open with the reason. A " ++
        "query that starts with $ is the run mode: enter runs the typed command line through " ++
        "$SHELL -c beside the reference pane, in a pane that stays when it exits, and the list " ++
        "offers the programs on PATH for its first word; in the apps mode, enter on a query no " ++
        "app matches runs it the same way. tab cycles the apps, switch, run, folder and command " ++
        "modes; --mode run, folders and commands start in those, as a query that starts with $, " ++
        "/ or > does. A query that starts with > is the command mode: the screen's actions and " ++
        "the verbs, as the command prompt lists them; enter runs an action in the screen " ++
        "showing the menu (screen.run from its own pane: zoom, pane-to-workspace 3) and sends a " ++
        "verb line (--flag value; pane, workspace and session default to the reference pane's) " ++
        "with the menu's rights. A query that starts with @ (--mode switch starts there) is the switch mode: " ++
        "every session the menu may read, each followed by its workspaces in number order and " ++
        "their panes (app, title, cwd), with attention and the screens showing each workspace. " ++
        "enter moves the screen showing the menu there: screen.show or screen.focus in its own " ++
        "session; to another session every screen of its session switches too (screen.switch " ++
        "with all), and to another session's workspace or pane this screen lands there and " ++
        "the others switch too, in one call (screen.switch with workspace and all, or " ++
        "screen.focus with all). launchpad list --mode switch lists the same rows. ctrl+x " ++
        "closes the picked session, workspace (with every pane in it) or pane, after a y, " ++
        "where the menu holds write (the built-in bind: its own session). It uses public " ++
        "verbs only (as launchpad run does), so another program can replace it.",
    .interactive = true,
    .params = .{
        .{
            .name = "near",
            .summary = "The reference pane (the bind passes the focused pane, {pane?}; none on " ++
                "an empty workspace): apps open beside it and start in its working directory",
            .type = .{ .kind = .string },
        },
        .{
            .name = "mode",
            .summary = "Start in the apps mode, the switch mode (sessions, workspaces and " ++
                "panes), the run mode (a command line), the folder mode (project folders) or the " ++
                "command mode (actions and verbs)",
            .type = .{
                .kind = .string,
                .choices = .{ "apps", "switch", "run", "folders", "commands" },
            },
            .default = "apps",
        },
    },
    .result = .{ .kind = .object, .fields = .{} },
    .errors = launchpad_errors,
}, .{
    .name = "notify.center",
    .summary = "The notification centre: a small full-screen program for a popup (the built-in " ++
        "mod+n bind opens it in a global popup with the venomx.notify float preset, a shade at " ++
        "the right, and only the grants it needs: read on server:root, write on notify:root, " ++
        "its own pane and its screen). It lists the kept notifications grouped by where they " ++
        "came from (the subject pane's program and title or folder, else the app), the group " ++
        "with the newest first, newest first inside, and follows the notify events; unread ones " ++
        "are bright, read ones dim, and it marks those it shows read. Its frame's title says " ++
        "how many are unread and whether do-not-disturb is on. up and down (or j, k) pick one; " ++
        "enter goes to it (notify.invoke open, or screen.focus once it is closed: the screen " ++
        "showing the centre moves to its pane) and closes the centre; 1-4 run its actions; x " ++
        "dismisses it; X dismisses its whole group; D toggles do-not-disturb. It opens on the " ++
        "unread ones (unread or still open); tab shows all of them. / types a filter (summary, " ++
        "body, app or group); enter keeps it, esc clears it. esc closes. Under the " ++
        "notifications a TRAY section lists every tray item with its full text; enter clicks " ++
        "one (status.click as the centre's screen). It uses public verbs only, so another " ++
        "program can replace it.",
    .interactive = true,
    .params = .{},
    .result = .{ .kind = .object, .fields = .{} },
    .errors = .{
        .{ .code = "denied.read", .summary = "The caller cannot read the notifications" },
        .{
            .code = "denied.write",
            .summary = "The caller cannot manage notifications (write on notify:root)",
        },
    },
}, .{
    .name = "palette",
    .summary = "The command palette: a small full-screen program for a popup (the built-in mod+p " ++
        "bind opens it in a popup with the venomx.palette float preset). It goes to any session, " ++
        "workspace or pane and runs any action of the screen, by title, with the key each one is " ++
        "bound to. With nothing typed it lists the actions for the reference pane, what needs " ++
        "attention, the other workspaces and sessions, and venomx's own actions; typing finds the " ++
        "rest. up and down (or ctrl+p, ctrl+n, ctrl+k, ctrl+j) pick a row and enter goes there or " ++
        "runs it, on the pane the palette was opened from (screen.run from its own pane). A side " ++
        "on the right, beside the list from 96 columns and in its place below, says what the row " ++
        "is; tab or ctrl+l goes there to move the pane to a workspace or to close what is picked " ++
        "(after a y, where the palette holds write: the built-in bind, its own session). An " ++
        "action that needs a workspace asks for it in the same box. A refusal keeps the palette " ++
        "open with the reason. esc goes back, then closes. It uses public verbs only, so another " ++
        "program can replace it.",
    .interactive = true,
    .params = .{
        .{
            .name = "near",
            .summary = "The pane the actions are for (the bind passes the focused pane, {pane?}; " ++
                "none on an empty workspace)",
            .type = .{ .kind = .string },
        },
    },
    .result = .{ .kind = .object, .fields = .{} },
    .errors = .{},
}, .{
    .name = "settings",
    .summary = "Settings: a small full-screen program for a popup (the built-in mod+, bind " ++
        "opens it in a global popup with the venomx.settings float preset, admin on config:root," ++
        " which config set needs, and read on keys:root, which keys list needs). It lists every " ++
        "key of config schema, grouped in sections (tab steps through them), with its value and " ++
        "where the value comes from (user or default). space toggles a switch, h and l step " ++
        "through choices, enter edits a number or text in place (or, for a key, takes the next " ++
        "key pressed), and enter on a list or map opens its entries (enter edits one as JSON, a " ++
        "adds, x deletes); the keys maps also list the built-in and registered binds keys list " ++
        "reports, and a registered one cannot be edited there. u puts a key back to its " ++
        "default. / filters every section by name and description. Each change is written with " ++
        "config set and applied with config reload; a key that only applies when the server " ++
        "restarts says so, and a value config set refuses shows its reason under the key, with " ++
        "nothing saved. esc closes. It uses public verbs only, so another program can replace it.",
    .interactive = true,
    .params = .{},
    .result = .{ .kind = .object, .fields = .{} },
    .errors = .{
        .{
            .code = "denied.read",
            .summary = "The caller cannot read the config (read on config:root)",
        },
    },
} };

const launchpad_errors = .{
    .{ .code = "not_found.entry", .summary = "No app has this id" },
    .{ .code = "not_found.pane", .summary = "The --near pane does not exist" },
    .{ .code = "not_found.session", .summary = "The session is gone" },
    .{ .code = "not_found.workspace", .summary = "No such workspace" },
    .{ .code = "invalid_params.config", .summary = "The launchpad config section cannot be read" },
    .{
        .code = "invalid_params.target",
        .summary = "No session to open in: no reference pane, workspace, ticket or screen",
    },
    .{ .code = "denied.read", .summary = "The caller cannot read the config or panes" },
    .{
        .code = "denied.spawn",
        .summary = "The caller (or the ticket's screen) cannot start the app there",
    },
    .{ .code = "denied.screen_ticket", .summary = "The ticket is unknown, spent or expired" },
    .{
        .code = "unavailable.spawn",
        .summary = "The program could not be started (data.reason not_found: not installed)",
    },
    .{ .code = "unavailable.cwd", .summary = "The working directory cannot be entered" },
    .{ .code = "not_found.cwd", .summary = "The working directory does not exist" },
};

/// Compiled bootstrap extension: the local `serve.lifetime`
/// parameter and the startup policy keyed to `session.create`. Neither is a
/// format-1 member, a remote tool or an MCP startup path.
pub const serve_params = .{ .{
    .name = "lifetime",
    .summary = "Server lifetime policy",
    .type = .{ .kind = .string, .choices = .{ "persistent", "on-demand" } },
    .default = "persistent",
}, .{
    .name = "origin",
    .summary = "Who started the server, set by the launcher; reported by doctor only, never " ++
        "grants anything",
    .type = .{ .kind = .string, .choices = .{ "serve", "interactive", "session_create" } },
    .default = "serve",
}, .{
    .name = "config",
    .summary = "Config file to use instead of VENOMX_CONFIG or " ++
        "$XDG_CONFIG_HOME/venomx/config.json. A file that does not exist means the default " ++
        "settings; changing a setting creates it",
    .type = .{ .kind = .string },
} };

pub const startup = .{
    .verb = "session.create",
    .summary = "Startup policy (local CLI only): with daemon.startup=\"on-demand\" persisted in " ++
        "config, an ordinary CLI call with VENOMX_TOKEN=@owner outside any venomx pane and " ++
        "below no manager's marker may start a missing server as `serve --lifetime on-demand` " ++
        "on the selected socket, wait for readiness within daemon.startup_timeout_ms, then send " ++
        "this request once. MCP, wire requests and every other command never start a server. A " ++
        "lost reply is an unknown outcome (unavailable.startup_result): inspect state, never " ++
        "blindly retry.",
};

test "every catalog event's data fields pass the events item schema" {
    const std = @import("std");
    const data = for (events.item.?.fields.?) |f| {
        if (std.mem.eql(u8, f.name, "data")) break f.type.fields.?;
    } else unreachable;
    for (catalog) |e| for (e.fields) |ef| {
        const found = for (data) |df| {
            if (std.mem.eql(u8, df.name, ef.name)) break true;
        } else false;
        if (!found)
            std.debug.print(
                "event {s}: data.{s} is not in the events item schema\n",
                .{ e.name, ef.name },
            );
        try std.testing.expect(found);
    };
}
