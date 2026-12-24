---
title: Command reference
description: Every venomx verb, its flags, result and errors, generated from the verb schema.
order: 200
section: Run and look up
generated: by `zig build site-docs` from `venomx docs`; do not edit
---
# venomx

Terminal multiplexer for humans and agents

## Conventions

- Subcommands are space-separated (`venomx grant issue`); the exact dotted wire name is also accepted (`venomx grant.issue`).
- Every parameter is a named flag: `--name value` or `--name=value`. Values starting with `-` must use `=`. A boolean flag alone means true; otherwise give `=true` or `=false`; arrays and objects take one JSON value. Flags cannot repeat and there are no positional arguments.
- Global options: `--json`, `--server <name>`, `--socket <path>`, `--help`. With `--json`, stdout holds only the result or `{"error":...}`; diagnostics go to stderr.
- Streaming commands with `--json` print one JSON item per line; the final success summary is validated (and sets the exit status) but not printed.
- Match `error.code` and the exit status, never English messages.

| Error class | Exit |
|---|---|
| success | 0 |
| failed (and unknown classes) | 1 |
| invalid_params (and CLI usage) | 2 |
| not_found | 3 |
| denied | 4 |
| conflict | 5 |
| unavailable | 6 |
| timeout | 7 |
| cancelled | 8 |
| protocol | 9 |
| unsupported | 10 |
| internal | 11 |

## Commands

### `venomx attach`

Attach this terminal to a session (its lowest-ID workspace) or one pane. Give at most one of session or pane; with neither, attach to the most recently attached session, else the most recently created one. Never starts a server or creates anything. Every default key is a direct mod bind (mod is alt, see keys.mod): alt+h j k l move focus, alt+H J K L swap panes, alt+1-9 a workspace, alt+t a terminal, alt+q close pane, alt+z zoom (this screen only), alt+r resize, alt+y copy mode, alt+w workspaces, alt+s sessions (alt+D or alt+s d detaches), alt+; command, alt+escape lock (every key goes to the pane until alt+escape again, or ctrl+alt+b, see keys.maps.lock), alt+/ every key. After the first key of a sequence a which-key menu lists the next keys after a moment (keys.menu\_delay\_ms); Esc cancels and clears the selection, Backspace goes up one level. A leader (none by default, see keys.leader) then a key runs a bind of keys.main, which you write; the leader twice sends it to the pane. Every other key reaches the focused pane unchanged. Mouse wheel scrolls; left drag selects and copies with OSC 52. Screens use the owner file by default; VENOMX\_TOKEN overrides it. Inside a venomx pane the pane's own rights apply. The server must already be running. With --raw=true and --pane, use host scrollback and forward host input unchanged (the leader then d detaches; the leader twice sends it). A size mismatch switches to single-pane emulation.

- Wire name: `attach`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping
- Interactive: needs a terminal on stdin and stdout

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | no |  | Session ID, or the name of exactly one session |
| `--pane` | string | no |  | Pane ID |
| `--raw` | boolean | no | false | Raw single-pane passthrough; requires --pane, falls back to emulation on size mismatch |
| `--history` | integer [0..] | no | 10000 | Scrollback rows to backfill per pane |
| `--name` | string | no |  | This screen's name, shown by screen list; default: $VENOMX\_SCREEN, else the lowest free number (1, 2, ...). A name keeps the session and workspace it showed last: without --session it returns there |
| `--take` | boolean | no | false | Take the name over from the terminal that has it, which detaches |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.selector` | 2 | Both session and pane were given, or raw without pane |
| `invalid_params.name` | 2 | The screen name is empty, over 128 bytes, not UTF-8 or has control characters |
| `conflict.screen_name` | 5 | Another terminal has the screen name; --take takes it over |
| `not_found.session` | 3 | No such session, or no session at all for a selector-less attach |
| `conflict.ambiguous_name` | 5 | Several sessions have the name given as session; data.sessions lists their IDs |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |

### `venomx audit`

Read recent audit records

- Wire name: `audit`
- MCP tool: `audit`
- Grant: `admin`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--limit` | integer [1..1000] | no | 100 | Maximum records |

Result: object { records: array of object { ts: string (required), source: string (required), event: string (required), principal: string (required), peer: object { pid: integer (required), exe: string, start: integer } (required), verb: string (required), right: string (required), resource: string, code: string, target: string, cascade: integer } (required) }

### `venomx completions`

Print shell completions generated from the verb schema

- Wire name: `completions`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--shell` | string (one of: bash, zsh, fish) | yes |  | Target shell |

Result: object { content: string (required) }

### `venomx config check`

Validate defaults.json, config.json and overlays without changing active state

- Wire name: `config.check`
- MCP tool: `config_dcheck`
- Grant: `read`
- Exit status: standard error mapping

No parameters.

Result: object { valid: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.config_json` | 2 | Malformed JSON, or a value of the wrong type or an unknown key |
| `invalid_params.config_key` | 2 | Unknown or invalid dotted object key |
| `invalid_params.config_value` | 2 | Whole configuration validation failed |
| `invalid_params.config_secret` | 2 | Secret fields in config files must be references |
| `failed.config_activation` | 1 | Pre-activation cleanup failed; active config preserved |
| `failed.config_io` | 1 | Cannot read or atomically replace config, or the file is read-only |
| `failed.config_secret_store` | 1 | Secret store unavailable or failed |
| `invalid_params.key_conflict` | 2 | Two binds of one map in one config file clash: the same key, or one key beginning another (g and g g); data.key names both, data.source the file |
| `invalid_params.status_layout` | 2 | A status segment id is listed twice, or on two of status.left, status.center and status.right |
| `invalid_params.segment` | 2 | A status.segments entry is invalid: a user.\* entry without exactly one source, more than one source, a source outside user.\*, a bad group, icon or priority, or a repeated id |
| `invalid_params.template` | 2 | A status.segments format has an unknown variable, a bad spec or unbalanced brackets |
| `invalid_params.theme_file` | 2 | theme.dark or theme.light names no built-in theme and no readable theme file, or the theme file (path) is invalid at key |

### `venomx config get`

Read redacted effective JSON (builtin \< defaults.json \< config.json \< overlays) and each value's source

- Wire name: `config.get`
- MCP tool: `config_dget`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--key` | string | no | "" | Dotted field path; empty reads all |

Result: object { content: string (required), source: string (required), path: string, sources: array of object { key: string (required), source: string (required), path: string } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.config_json` | 2 | Malformed JSON, or a value of the wrong type or an unknown key |
| `invalid_params.config_key` | 2 | Unknown or invalid dotted object key |
| `invalid_params.config_value` | 2 | Whole configuration validation failed |
| `invalid_params.config_secret` | 2 | Secret fields in config files must be references |
| `failed.config_activation` | 1 | Pre-activation cleanup failed; active config preserved |
| `failed.config_io` | 1 | Cannot read or atomically replace config, or the file is read-only |
| `failed.config_secret_store` | 1 | Secret store unavailable or failed |
| `invalid_params.key_conflict` | 2 | Two binds of one map in one config file clash: the same key, or one key beginning another (g and g g); data.key names both, data.source the file |
| `invalid_params.status_layout` | 2 | A status segment id is listed twice, or on two of status.left, status.center and status.right |
| `invalid_params.segment` | 2 | A status.segments entry is invalid: a user.\* entry without exactly one source, more than one source, a source outside user.\*, a bad group, icon or priority, or a repeated id |
| `invalid_params.template` | 2 | A status.segments format has an unknown variable, a bad spec or unbalanced brackets |
| `invalid_params.theme_file` | 2 | theme.dark or theme.light names no built-in theme and no readable theme file, or the theme file (path) is invalid at key |

### `venomx config reload`

Apply validated hot settings; preserve restart-only values

- Wire name: `config.reload`
- MCP tool: `config_dreload`
- Grant: `admin` on `config:root`
- Exit status: standard error mapping

No parameters.

Result: object { changed: boolean (required), restart_required: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.config_json` | 2 | Malformed JSON, or a value of the wrong type or an unknown key |
| `invalid_params.config_key` | 2 | Unknown or invalid dotted object key |
| `invalid_params.config_value` | 2 | Whole configuration validation failed |
| `invalid_params.config_secret` | 2 | Secret fields in config files must be references |
| `failed.config_activation` | 1 | Pre-activation cleanup failed; active config preserved |
| `failed.config_io` | 1 | Cannot read or atomically replace config, or the file is read-only |
| `failed.config_secret_store` | 1 | Secret store unavailable or failed |
| `invalid_params.key_conflict` | 2 | Two binds of one map in one config file clash: the same key, or one key beginning another (g and g g); data.key names both, data.source the file |
| `invalid_params.status_layout` | 2 | A status segment id is listed twice, or on two of status.left, status.center and status.right |
| `invalid_params.segment` | 2 | A status.segments entry is invalid: a user.\* entry without exactly one source, more than one source, a source outside user.\*, a bad group, icon or priority, or a repeated id |
| `invalid_params.template` | 2 | A status.segments format has an unknown variable, a bad spec or unbalanced brackets |
| `invalid_params.theme_file` | 2 | theme.dark or theme.light names no built-in theme and no readable theme file, or the theme file (path) is invalid at key |

### `venomx config schema`

Describe the config file as JSON Schema, with field policies

- Wire name: `config.schema`
- MCP tool: `config_dschema`
- Grant: `read`
- Exit status: standard error mapping

No parameters.

Result: object { content: string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.config_json` | 2 | Malformed JSON, or a value of the wrong type or an unknown key |
| `invalid_params.config_key` | 2 | Unknown or invalid dotted object key |
| `invalid_params.config_value` | 2 | Whole configuration validation failed |
| `invalid_params.config_secret` | 2 | Secret fields in config files must be references |
| `failed.config_activation` | 1 | Pre-activation cleanup failed; active config preserved |
| `failed.config_io` | 1 | Cannot read or atomically replace config, or the file is read-only |
| `failed.config_secret_store` | 1 | Secret store unavailable or failed |

### `venomx config set`

Validate a JSON value and atomically rewrite the product's config file with it (the user file unless it picks an overlay) without reloading

- Wire name: `config.set`
- MCP tool: `config_dset`
- Grant: `admin` on `config:root`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--key` | string | yes |  | Dotted object field path; map entry names may be quoted (a."b.c".d) |
| `--value` | string | yes |  | One JSON value; for a string or enum key, text without a leading quote is the string itself |

Result: object { changed: boolean (required), restart_required: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.config_json` | 2 | Malformed JSON, or a value of the wrong type or an unknown key |
| `invalid_params.config_key` | 2 | Unknown or invalid dotted object key |
| `invalid_params.config_value` | 2 | Whole configuration validation failed |
| `invalid_params.config_secret` | 2 | Secret fields in config files must be references |
| `failed.config_activation` | 1 | Pre-activation cleanup failed; active config preserved |
| `failed.config_io` | 1 | Cannot read or atomically replace config, or the file is read-only |
| `failed.config_secret_store` | 1 | Secret store unavailable or failed |
| `invalid_params.key_conflict` | 2 | Two binds of one map in one config file clash: the same key, or one key beginning another (g and g g); data.key names both, data.source the file |
| `invalid_params.status_layout` | 2 | A status segment id is listed twice, or on two of status.left, status.center and status.right |
| `invalid_params.segment` | 2 | A status.segments entry is invalid: a user.\* entry without exactly one source, more than one source, a source outside user.\*, a bad group, icon or priority, or a repeated id |
| `invalid_params.template` | 2 | A status.segments format has an unknown variable, a bad spec or unbalanced brackets |
| `invalid_params.theme_file` | 2 | theme.dark or theme.light names no built-in theme and no readable theme file, or the theme file (path) is invalid at key |

### `venomx config unset`

Remove a key from the product's config file (the user file unless it picks an overlay) so its value falls back to the layers below; an object left empty goes too. Atomic, without reloading

- Wire name: `config.unset`
- MCP tool: `config_dunset`
- Grant: `admin` on `config:root`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--key` | string | yes |  | Dotted object field path; map entry names may be quoted (a."b.c".d) |

Result: object { removed: boolean (required), changed: boolean (required), restart_required: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.config_json` | 2 | Malformed JSON, or a value of the wrong type or an unknown key |
| `invalid_params.config_key` | 2 | Unknown or invalid dotted object key |
| `invalid_params.config_value` | 2 | Whole configuration validation failed |
| `invalid_params.config_secret` | 2 | Secret fields in config files must be references |
| `failed.config_activation` | 1 | Pre-activation cleanup failed; active config preserved |
| `failed.config_io` | 1 | Cannot read or atomically replace config, or the file is read-only |
| `failed.config_secret_store` | 1 | Secret store unavailable or failed |
| `invalid_params.key_conflict` | 2 | Two binds of one map in one config file clash: the same key, or one key beginning another (g and g g); data.key names both, data.source the file |
| `invalid_params.status_layout` | 2 | A status segment id is listed twice, or on two of status.left, status.center and status.right |
| `invalid_params.segment` | 2 | A status.segments entry is invalid: a user.\* entry without exactly one source, more than one source, a source outside user.\*, a bad group, icon or priority, or a repeated id |
| `invalid_params.template` | 2 | A status.segments format has an unknown variable, a bad spec or unbalanced brackets |
| `invalid_params.theme_file` | 2 | theme.dark or theme.light names no built-in theme and no readable theme file, or the theme file (path) is invalid at key |

### `venomx docs`

Print Markdown or man documentation, or write it to a directory

- Wire name: `docs`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--format` | string (one of: markdown, man) | no | "markdown" | Output format |
| `--directory` | string | no |  | Write one file per page into this existing directory instead of printing |

Result: object { content: string, files: array of string }

### `venomx doctor`

Run read-only diagnostic checks; exits 1 if any check fails

- Wire name: `doctor`
- MCP tool: `doctor`
- Grant: `read`
- Exit status: on success, `result.status`; errors use the standard mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--client-schema` | string | no |  | Schema digest the caller was built against; a mismatch is reported as a warning |

Result: object { status: integer [0..255] (required), checks: array of object { id: string (required), status: string (one of: ok, warn, fail, skip) (required), message: string (required), fix: string (required), why: string } (required) }

### `venomx drawer clear`

Remove a session's drawer: its process is killed and the pane removed at once. Needs write on the session.

- Wire name: `drawer.clear`
- MCP tool: `drawer_dclear`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | The session the drawer belongs to |
| `--slot` | string (one of: left, right) | yes |  | The drawer's side |

Result: object { pane: string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `not_found.viewer` | 3 | No screen is viewing the from\_pane pane |
| `denied.write` | 4 | The caller cannot write the from\_pane pane or a screen viewing it |
| `denied.read` | 4 | The caller cannot read the target |
| `not_found.pane` | 3 | No such pane |
| `not_found.session` | 3 | No such session |
| `conflict.stashed` | 5 | The pane is stashed; show it first |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `not_found.drawer` | 3 | The session has no drawer on that side |
| `invalid_params.slot` | 2 | slot is left or right |
| `invalid_params.screen` | 2 | More than one of ticket, from\_pane and screen |

### `venomx drawer focus`

Open a session drawer on one screen (the ticket's, or the one screen names) or on every screen viewing from\_pane, and focus it there; with none of them, on the screen drawer.toggle picks. Needs read on the session.

- Wire name: `drawer.focus`
- MCP tool: `drawer_dfocus`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | The session the drawer belongs to |
| `--slot` | string (one of: left, right) | yes |  | The drawer's side |
| `--ticket` | string | no |  | Single-use screen ticket, valid 10 s, from a binding's {ticket} or a keys.invoked event; or give from\_pane |
| `--from-pane` | string | no |  | Instead of a ticket: the screens viewing this pane (e.g. $VENOMX\_PANE). Needs write on it and on each of those screens (their session or the server) |
| `--screen` | string | no |  | A screen's id or name, for a desktop that picks the screen; instead of ticket or from\_pane |

Result: object { pane: string (required), screens: array of string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `not_found.viewer` | 3 | No screen is viewing the from\_pane pane |
| `denied.write` | 4 | The caller cannot write the from\_pane pane or a screen viewing it |
| `denied.read` | 4 | The caller cannot read the target |
| `not_found.pane` | 3 | No such pane |
| `not_found.session` | 3 | No such session |
| `conflict.stashed` | 5 | The pane is stashed; show it first |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `not_found.drawer` | 3 | The session has no drawer on that side |
| `invalid_params.slot` | 2 | slot is left or right |
| `invalid_params.screen` | 2 | More than one of ticket, from\_pane and screen |

### `venomx drawer resize`

Change a session drawer's width on every screen of the session, as dragging its edge or resize mode does on one. It stays within the drawer's min\_width and max\_width. Needs write on the session.

- Wire name: `drawer.resize`
- MCP tool: `drawer_dresize`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | The session the drawer belongs to |
| `--slot` | string (one of: left, right) | yes |  | The drawer's side |
| `--width` | string | yes |  | Columns (64) or a percent of the workspace area (30%) |

Result: object { pane: string (required), width: string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.drawer` | 3 | The session has no drawer on that side |
| `invalid_params.slot` | 2 | slot is left or right |
| `invalid_params.geometry` | 2 | An unparsable size, offset, title or preset name |

### `venomx drawer set`

Start argv (no shell) in a session's left or right drawer: a pane outside every workspace's split tree that every screen of the session shows beside its tiled area at 100+ columns, or over the panes below that (taking the focus; esc closes it). Each screen opens and closes it on its own (drawer.toggle); a ticket (the pressing screen) or screen opens it on that screen at once, without either it starts closed. A drawer already in the slot is replaced. The pane is in no workspace (pane.list gives it the drawer's session), goes when its session is removed, and restore=relaunch brings it back in its slot. Needs spawn on the session.

- Wire name: `drawer.set`
- MCP tool: `drawer_dset`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | The session the drawer belongs to |
| `--slot` | string (one of: left, right) | yes |  | The drawer's side |
| `--width` | string | no |  | Columns (64) or a percent of the workspace area (30%); without it, floats.drawers.left\_width or right\_width (30%) |
| `--min-width` | integer [1..65535] | no |  | Fewest columns the width resolves to (a percent on a narrow workspace); never more than the workspace |
| `--max-width` | integer [1..65535] | no |  | Most columns the width resolves to (a percent on a wide workspace); not below min\_width |
| `--ticket` | string | no |  | Optional single-use screen ticket ({ticket}): open the drawer on that screen at once |
| `--screen` | string | no |  | Instead of a ticket: open the drawer at once on this screen (an id or a name); needs write on it |
| `--argv` | array of string | yes |  | argv |
| `--cols` | integer | no | 80 | Initial columns |
| `--rows` | integer | no | 24 | Initial rows |
| `--grants` | array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } | no |  | grants |
| `--cwd` | string | no |  | Absolute working directory for the new process; default: the session's root tag when it names an existing directory, else the server's working directory |
| `--env` | array of object { name: string (required), value: string (required) } | no |  | Environment variables to set or replace in the new process, applied after env\_unset |
| `--env-unset` | array of string | no |  | Environment variable names to remove from the inherited environment |
| `--cwd-from` | string | no |  | Start in the working directory this pane's program reports (OSC 7, this host only), else, for a shell, its process's working directory, else the directory the pane started in, else the session's root tag, else the server's working directory; needs read on the pane; not with cwd |
| `--program` | string | no |  | File to execute, resolved like argv\[0\] would be; argv is then passed as given, so argv\[0\] may be any name, such as -sh for a login shell; {venomx}: the server's own executable, whatever PATH holds (the built-in popups use it); default: argv\[0\] |
| `--tags` | array of object { key: string (required), value: string (required) } | no |  | Pane tags as \[{key,value}\]; the server adds the read-only owner tag (the creator's namespace) and, when none is given, an app tag: the basename of argv\[0\] without a leading -, at most 128 bytes |
| `--on-exit` | string (one of: keep, remove, keep\_failed) | no |  | What happens when the pane's process exits: keep the exited pane (default), remove it, or keep\_failed: remove it after exit code 0 and keep it after any other code or a signal. A removal cascades to an emptied workspace and an on\_empty=remove session. Default: the first matching config rule's on\_exit, else keep |
| `--restore` | string (one of: archive, relaunch) | no |  | What restoring a checkpoint does with this pane: archive (default) shows it as an exited archive; relaunch starts argv again with its tags and the env variables named in restore\_env or recovery.env\_keep, in the directory its program last reported (else the cwd it started in) (argv, cwd and those values are written to the checkpoint) |
| `--restore-env` | array of string | no |  | With restore=relaunch: names of env variables whose values (from env) are written to the checkpoint and set again on relaunch, on top of recovery.env\_keep. At most 64; names follow env syntax; VENOMX\_\*, \*\_TOKEN and \*\_PRINCIPAL are refused |

Result: object { pane: string (required), workspace: string, session: string, principal: string (required), pid: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |
| `invalid_params.geometry` | 2 | An unparsable size, offset, title or preset name |
| `invalid_params.slot` | 2 | slot is left or right |
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `invalid_params.screen` | 2 | More than one of ticket, from\_pane and screen |

### `venomx drawer toggle`

Open, close or flip a session drawer on one screen (the ticket's, a binding's {ticket}, the pressing screen; the ticket is spent), on the one screen names, or on every screen viewing from\_pane. With none of them: the caller's own screen, else the one whose host terminal has focus, else the latest active. Opened, it takes that screen's focus. Needs read on the session, and write on a screen that screen or the default picks.

- Wire name: `drawer.toggle`
- MCP tool: `drawer_dtoggle`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | The session the drawer belongs to |
| `--slot` | string (one of: left, right) | yes |  | The drawer's side |
| `--ticket` | string | no |  | Single-use screen ticket, valid 10 s, from a binding's {ticket} or a keys.invoked event; or give from\_pane |
| `--from-pane` | string | no |  | Instead of a ticket: the screens viewing this pane (e.g. $VENOMX\_PANE). Needs write on it and on each of those screens (their session or the server); a popup or drawer may always hide itself |
| `--screen` | string | no |  | A screen's id or name, for a desktop that picks the screen; instead of ticket or from\_pane |
| `--show` | boolean | no |  | true opens it, false closes it; absent flips it |

Result: object { pane: string (required), screens: array of string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `not_found.viewer` | 3 | No screen is viewing the from\_pane pane |
| `denied.write` | 4 | The caller cannot write the from\_pane pane or a screen viewing it |
| `denied.read` | 4 | The caller cannot read the target |
| `not_found.pane` | 3 | No such pane |
| `not_found.session` | 3 | No such session |
| `conflict.stashed` | 5 | The pane is stashed; show it first |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `not_found.drawer` | 3 | The session has no drawer on that side |
| `invalid_params.slot` | 2 | slot is left or right |
| `invalid_params.screen` | 2 | More than one of ticket, from\_pane and screen |

### `venomx events`

Replay events and follow changes

- Wire name: `events`
- MCP tool: `events`
- Grant: `read`
- Exit status: standard error mapping
- Streams: `--json` prints one item per line and suppresses the final success summary; MCP buffers at most 1024 items and 1 MiB per call (else `unsupported.stream_limit`)

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--after` | string | no | "" | after |
| `--types` | array of string | no | \[\] | types |
| `--resources` | array of string | no | \[\] | resources |
| `--follow` | boolean | no | true | follow |

Result: object {}

Stream item: object { seq: integer [0..9007199254740991] (required), ts: string (required), source: string (required), type: string (required), data: object { pane: string, session: string, title: string, command: string, cmdline: string, reason: string, restart_required: boolean, exit_code: integer [0..255], records: array of object { id: string (required), state: string (required), kind: string, app: string, title: string, msg: string, progress: integer [0..100] }, entities: array of object { resource: string (required), entity_type: string (required), content: string (required) }, complete: boolean, workspace: string, name: string, number: integer [0..9007199254740991], revision: integer [0..9007199254740991], nodes: array of object { kind: string (one of: pane, split) (required), pane: string, axis: string (one of: cols, rows), first: integer [0..9007199254740991], second: integer [0..9007199254740991], ratio: integer [1..9999] }, requested_signal: string, checkpoint: string, cleanup_unverified: boolean, run: string, outcome: string, cause: string, state: string, signal: string, tags: array of object { key: string (required), value: string (required) }, env_names: array of string, level: string, id: string, segment: object { id: string (required), text: string (required), side: string (one of: left, center, right) (required), priority: integer [0..100] (required), style: string (required), when: array of object { key: string (required), value: string (required) } (required), scope: string (required), ttl_ms: integer [1000..86400000], bind: string (one of: connection, daemon) (required), revision: integer [0..9007199254740991] (required), group: string, icon: string, click: object { do: string, args: string, exec: array of string, label: string }, pane: string, on_click: string (one of: focus, event) }, rule: object { id: string (required), on: array of string (required), match: array of object { key: string (required), op: string (one of: eq, ne, prefix) (required), value: string (required) } (required), clear_on: array of string (required), format: string (required), ttl_ms: integer [1000..86400000], side: string (one of: left, center, right) (required), priority: integer [0..100] (required), style: string (required), when: array of object { key: string (required), value: string (required) } (required), scope: string (required), bind: string (one of: connection, daemon) (required), group: string, icon: string, click: object { do: string, args: string, exec: array of string, label: string }, revision: integer [0..9007199254740991] (required), origin: string (one of: config, runtime) (required) }, text: string, ttl_ms: integer [0..9007199254740991], namespace: string, layer: string, float: object { preset: string, width: string (required), height: string (required), anchor: string (one of: center, top, bottom, left, right, top\_left, top\_right, bottom\_left, bottom\_right) (required), x: integer [-4096..4096] (required), y: integer [-4096..4096] (required), min_cols: integer [1..65535] (required), min_rows: integer [1..65535] (required), border: string (one of: none, single, rounded, heavy) (required), title: string, full_below: integer [0..65535], z: integer [0..9007199254740991] (required) }, screen: string, z: integer [0..9007199254740991], kind: string, parent: string, grants: array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) }, expires: string, verb: string, right: string, resource: string, cascade: integer [0..9007199254740991], suppressed: integer [0..9007199254740991], argv0: string, process: string, urgent: integer [0..9007199254740991], warn: integer [0..9007199254740991], info: integer [0..9007199254740991], stashed: boolean, ticket: string, stash_order: integer [0..9007199254740991], count: integer [0..9007199254740991], scope: string, anchor: string, show: boolean, drawer: object { session: string (required), slot: string (one of: left, right) (required), min_width: integer [1..65535], max_width: integer [1..65535] }, app: string, source: object { pane: string, principal: string (required) }, origin: string, subject: string, summary: string, body: string, urgency: string, style: string, tag: string, posted_at_ms: integer [0..9007199254740991], toast: boolean, muted: boolean, action: string, actions: array of object { id: string (required), label: string (required) }, forward: object { screen: string (required), via: string (one of: auto, osc9, osc777, osc99, bell) (required) }, toast_screen: string, from_workspace: string, to_workspace: string, host_focused: boolean, keys: string, hints: array of object { key: string (required), label: string (required), short: string }, capture: boolean, selection: string, data: string, placement: object { when: object { app: string, tags: array of object { key: string (required), value: string (required) } }, layer: string (one of: tile, float), float: string, workspace: string, screen: string, stashed: boolean, tags: array of object { key: string (required), value: string (required) }, on_exit: string (one of: keep, remove, keep\_failed) }, duration_ms: integer [0..9007199254740991], map: string, args: string, dnd: boolean, until_ms: integer [0..9007199254740991] } (required) }

### `venomx floats register`

Ship a default float preset under the caller's namespace (registered layer); the owner principal may use any name outside venomx.\*, with no expiry under bind=daemon. floats.presets in config wins field by field; bind=connection removes it when this connection closes. Needs write on popup:global (inside server:root).

- Wire name: `floats.register`
- MCP tool: `floats_dregister`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--name` | string | yes |  | Preset name \<namespace\>.\<name\>; the namespace must be the caller's (the owner principal may use any but venomx) |
| `--width` | string | no |  | Cells ("80") or percent of the workspace area ("60%"); overrides the preset |
| `--height` | string | no |  | Cells ("24") or percent of the workspace area ("60%"); overrides the preset |
| `--anchor` | string (one of: center, top, bottom, left, right, top\_left, top\_right, bottom\_left, bottom\_right) | no |  | Where the rectangle sits in the workspace area |
| `--x` | integer [-4096..4096] | no |  | Column offset from the anchor |
| `--y` | integer [-4096..4096] | no |  | Row offset from the anchor |
| `--min-cols` | integer [1..65535] | no |  | Below this many columns the screen shows the float full-workspace |
| `--min-rows` | integer [1..65535] | no |  | Below this many rows the screen shows the float full-workspace |
| `--full-below` | integer [0..65535] | no |  | Under this many columns the screen shows the float full-workspace, whatever its own size; 0: never |
| `--border` | string (one of: none, single, rounded, heavy) | no |  | Border drawn by the screen |
| `--title` | string | no |  | Border title (at most 128 bytes); default: the pane's OSC 2 title |
| `--bind` | string (one of: connection, daemon) | no | "connection" | connection: removed when the registering connection closes; daemon: kept |

Result: object { name: string (required), layer: string (one of: registered) (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.write` | 4 | The caller cannot write popup:global |
| `denied.namespace` | 4 | The name is outside the caller's namespace; for the owner principal, it is in venomx.\* |
| `conflict.preset_limit` | 5 | 64 presets are registered |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.geometry` | 2 | An unparsable size, offset, title or preset name |

### `venomx grant issue`

Issue an attenuated token, returned once; with pid, bind a principal to that process instead, with no token

- Wire name: `grant.issue`
- MCP tool: `grant_dissue`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--grants` | array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } | yes |  | Requested grants |
| `--ttl` | integer [1..4294967295] | no |  | Lifetime in seconds |
| `--label` | string | no |  | Human label |
| `--namespace` | string | no |  | Tool namespace (\[a-z\]\[a-z0-9-\]{0,31}); defaults to the issuer's. Owner and admin may pass any but the daemon's tool name (venomx), others only their own |
| `--pid` | integer [2..2147483647] | no |  | Bind to this process alone, not those below it: no token, no expiry unless ttl is given, and kept across a restart of this daemon while the process lives. Only the owner, an admin or a process principal may |

Result: object { principal: string (required), token: string, expires: string or null (required) }

### `venomx grant list`

List visible principals

- Wire name: `grant.list`
- MCP tool: `grant_dlist`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--principal` | string | no |  | Principal to list |

Result: object { principals: array of object { principal: string (required), kind: string (required), parent: string or null, grants: array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } (required), expires: string or null, pane: string, label: string, namespace: string (required), capped_by: array of string, restored: boolean } (required) }

### `venomx grant revoke`

Revoke a principal and its descendants

- Wire name: `grant.revoke`
- MCP tool: `grant_drevoke`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--principal` | string | yes |  | Principal to revoke |

Result: object { revoked: array of string (required) }

### `venomx keys emit`

Emit keys.invoked for an emit bind: what a screen sends when such a key is pressed. Give the focused pane, else (on an empty workspace) the workspace, else the session; needs write on the one given. keys.invoked goes out on the session and carries the pane and workspace when known. A ticket must be one this connection minted and still valid (without one, keys.invoked carries none).

- Wire name: `keys.emit`
- MCP tool: `keys_demit`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--name` | string | yes |  | A registration with an emit bind for keys |
| `--keys` | string | yes |  | The bind's keys, as registered |
| `--pane` | string | no |  | The focused pane; omitted when none |
| `--workspace` | string | no |  | The shown workspace, used when no pane is given |
| `--session` | string | no |  | The shown session, used when neither pane nor workspace is given |
| `--ticket` | string | no |  | The pressing screen's {ticket}, passed on in keys.invoked for screen.focus or screen.switch |

Result: object { name: string (required), keys: string (required), pane: string, workspace: string, session: string (required), ticket: string }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.bindings` | 2 | Bad name, bind or label (key syntax, not exactly one of do, exec and emit, unknown action, args not a JSON object, spliced placeholder, two of its binds overlap) |
| `denied.namespace` | 4 | The name is not the caller's namespace; the owner principal may use any name but venomx, which is built in |
| `conflict.key` | 5 | Another registrant (holder) holds the keys in that map for a pane both binds can match, or 32 registrations exist |
| `not_found.keys` | 3 | No registration has this name (keys.emit: or it has no emit bind for the keys) |
| `not_found.pane` | 3 | No such pane |
| `invalid_params.hints` | 2 | A hint's key does not parse, a label or short is not 1-40 bytes, or over 32 hints |
| `denied.capture` | 4 | capture from a pane other than the caller's own, or one that is not a popup a key opened |
| `invalid_params.pane` | 2 | The caller runs in no pane and gave none |
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.session` | 3 | No such session |

### `venomx keys hint`

Name the keys an app reads itself, for its own pane: the key line shows them under the app's name while the pane has focus, and the every-key menu lists them. Display only: the keys still reach the app. With capture, a popup asks for the next key: the screen whose focus it has sends it the next key even when the screen binds it, then the wait ends; esc ends it too, and the keys that lock, unlock or quit still do so. Only the program of a popup a key opened may capture, for its own pane (denied.capture). Needs write on the pane, which a pane holds on itself.

- Wire name: `keys.hint`
- MCP tool: `keys_dhint`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | no |  | The pane; by default the caller's own |
| `--hints` | array of object { key: string (required), label: string (required), short: string } | no |  | The pane's hints, replacing those set before; none clears them |
| `--capture` | boolean | no |  | The app waits for the next key: the screen hands it over whatever it binds (one key; esc cancels; never the lock, unlock and quit keys) |

Result: object { pane: string (required), hints: array of object { key: string (required), label: string (required), short: string } (required), capture: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.bindings` | 2 | Bad name, bind or label (key syntax, not exactly one of do, exec and emit, unknown action, args not a JSON object, spliced placeholder, two of its binds overlap) |
| `denied.namespace` | 4 | The name is not the caller's namespace; the owner principal may use any name but venomx, which is built in |
| `conflict.key` | 5 | Another registrant (holder) holds the keys in that map for a pane both binds can match, or 32 registrations exist |
| `not_found.keys` | 3 | No registration has this name (keys.emit: or it has no emit bind for the keys) |
| `not_found.pane` | 3 | No such pane |
| `invalid_params.hints` | 2 | A hint's key does not parse, a label or short is not 1-40 bytes, or over 32 hints |
| `denied.capture` | 4 | capture from a pane other than the caller's own, or one that is not a popup a key opened |
| `invalid_params.pane` | 2 | The caller runs in no pane and gave none |

### `venomx keys list`

List every bind of every map in one flat list (built-in, registered, config), resolved: for one key in one map config beats registered beats built-in, and each bind says whether it is active, overridden (and by which bind) or dimmed for the pane.

- Wire name: `keys.list`
- MCP tool: `keys_dlist`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | no |  | Resolve for this pane: binds its tags rule out are dimmed |

Result: object { mod: string (required), leader: string, start: string (required), menu_delay_ms: integer [0..9007199254740991] (required), timeout_ms: integer [0..9007199254740991] (required), revision: integer [0..9007199254740991] (required), binds: array of object { map: string (required), keys: string (required), do: string, args: string, exec: array of string, unbind: boolean, label: string, short: string, section: string, source: string (one of: builtin, registered, config) (required), owner: string, when: array of object { key: string (required), value: string (required) }, state: string (one of: active, overridden, dimmed) (required), by: object { keys: string (required), source: string (one of: builtin, registered, config) (required), owner: string }, reachable: boolean (required) } (required), levels: array of object { map: string (required), keys: string (required), label: string (required), section: string, state: string (one of: active, overridden, dimmed) (required) } (required), apps: array of object { app: string (required), pass: array of string (required), hints: array of object { key: string (required), label: string (required), short: string } (required) } (required), hints: array of object { key: string (required), label: string (required), short: string }, surfaces: array of object { surface: string (required), keys: string (required), label: string (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.bindings` | 2 | Bad name, bind or label (key syntax, not exactly one of do, exec and emit, unknown action, args not a JSON object, spliced placeholder, two of its binds overlap) |
| `denied.namespace` | 4 | The name is not the caller's namespace; the owner principal may use any name but venomx, which is built in |
| `conflict.key` | 5 | Another registrant (holder) holds the keys in that map for a pane both binds can match, or 32 registrations exist |
| `not_found.keys` | 3 | No registration has this name (keys.emit: or it has no emit bind for the keys) |
| `not_found.pane` | 3 | No such pane |
| `invalid_params.hints` | 2 | A hint's key does not parse, a label or short is not 1-40 bytes, or over 32 hints |
| `denied.capture` | 4 | capture from a pane other than the caller's own, or one that is not a popup a key opened |
| `invalid_params.pane` | 2 | The caller runs in no pane and gave none |

### `venomx keys register`

Register key binds and level labels under a name, replacing what that name registered before. A key another registrant holds is refused (conflict.key). A registered bind beats a built-in one; a config bind beats it, and shadowed lists those. A principal uses its own namespace as the name; the owner principal may use any name but venomx, and with bind=daemon its binds have no expiry. Another principal's binds go when that principal is revoked or expires. Needs write on keys:root (inside server:root).

- Wire name: `keys.register`
- MCP tool: `keys_dregister`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--name` | string | yes |  | Registration name: the caller's namespace; the owner principal may use any name but venomx |
| `--binds` | array of object { map: string, keys: string (required), do: string, args: string, exec: array of string, emit: boolean, label: string, short: string, section: string, when: array of object { key: string (required), value: string (required) } } | no |  | Binds: {map, keys, label, one of do (+ args), exec or emit=true, when} |
| `--labels` | array of object { map: string, keys: string (required), label: string (required), section: string } | no |  | Named levels: {map, keys, label, section}; one stays listed, dimmed while none of its binds is active |
| `--bind` | string (one of: connection, daemon) | no | "connection" | connection: removed when the registering connection closes; daemon: kept until unregistered |

Result: object { name: string (required), layer: string (required), shadowed: array of object { kind: string (one of: overlap, override) (required), map: string (required), keys: string (required), source: string (one of: builtin, registered, config) (required), owner: string, by_keys: string (required), by_source: string (one of: builtin, registered, config) (required), by_owner: string } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.bindings` | 2 | Bad name, bind or label (key syntax, not exactly one of do, exec and emit, unknown action, args not a JSON object, spliced placeholder, two of its binds overlap) |
| `denied.namespace` | 4 | The name is not the caller's namespace; the owner principal may use any name but venomx, which is built in |
| `conflict.key` | 5 | Another registrant (holder) holds the keys in that map for a pane both binds can match, or 32 registrations exist |
| `not_found.keys` | 3 | No registration has this name (keys.emit: or it has no emit bind for the keys) |
| `not_found.pane` | 3 | No such pane |
| `invalid_params.hints` | 2 | A hint's key does not parse, a label or short is not 1-40 bytes, or over 32 hints |
| `denied.capture` | 4 | capture from a pane other than the caller's own, or one that is not a popup a key opened |
| `invalid_params.pane` | 2 | The caller runs in no pane and gave none |

### `venomx keys unregister`

Remove the binds and labels registered under the caller's namespace; the owner principal may remove any registration. Needs write on keys:root (inside server:root).

- Wire name: `keys.unregister`
- MCP tool: `keys_dunregister`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--name` | string | yes |  | Registration name: the caller's namespace; the owner principal may use any name but venomx |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.bindings` | 2 | Bad name, bind or label (key syntax, not exactly one of do, exec and emit, unknown action, args not a JSON object, spliced placeholder, two of its binds overlap) |
| `denied.namespace` | 4 | The name is not the caller's namespace; the owner principal may use any name but venomx, which is built in |
| `conflict.key` | 5 | Another registrant (holder) holds the keys in that map for a pane both binds can match, or 32 registrations exist |
| `not_found.keys` | 3 | No registration has this name (keys.emit: or it has no emit bind for the keys) |
| `not_found.pane` | 3 | No such pane |
| `invalid_params.hints` | 2 | A hint's key does not parse, a label or short is not 1-40 bytes, or over 32 hints |
| `denied.capture` | 4 | capture from a pane other than the caller's own, or one that is not a popup a key opened |
| `invalid_params.pane` | 2 | The caller runs in no pane and gave none |

### `venomx launchpad list`

List the launchpad's apps, best first: the launchpad.entries of the config, the terminal apps (Terminal=true) of the installed desktop entries, from the XDG data dirs and the share directories next to the programs on PATH, and, when their program is on PATH, a small catalogue of known terminal apps (launchpad.sources picks them; the first launchpad-catalogue.json in $XDG\_CONFIG\_HOME/venomx, then venomx/ in $XDG\_CONFIG\_DIRS, replaces the built-in one). A query ranks them by a fuzzy match over name, keywords and program, plus a boost for apps launched often and lately (the history in $XDG\_STATE\_HOME/venomx/launchpad-history); with no query they come by that history, then in config order. Apps whose program is not on PATH come last, with installed=false. Reads the config from the running server. With --mode switch it lists the switch mode's rows instead (rows and here, not items): every session the caller may read, each followed by its workspaces in number order and their panes, best first for a query, so a replacement menu can move there with screen.show, screen.focus or screen.switch.

- Wire name: `launchpad.list`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--query` | string | no |  | Fuzzy query; every space-separated term must match |
| `--mode` | string (one of: apps, switch) | no | "apps" | List the apps, or the switch mode's sessions, workspaces and panes |

Result: object { rows: array of object { kind: string (one of: session, workspace, pane) (required), session: string (required), session_name: string (required), workspace: string, number: integer, name: string (required), title: string, cwd: string, count: integer, shown_on: array of string, attention: object { urgent: integer (required), warn: integer (required), info: integer (required) } (required), stashed: boolean (required), exited: boolean (required), pane: string, focus: string }, here: object { screen: string, session: string, workspace: string }, items: array of object { id: string (required), source: string (one of: entry, desktop, catalogue) (required), rank: integer (required), score: integer (required), installed: boolean (required), argv: array of string (required), description: string, layer: string (one of: tile, float), workspace: string, launches: integer, last_launch: integer } }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.entry` | 3 | No app has this id |
| `not_found.pane` | 3 | The --near pane does not exist |
| `not_found.session` | 3 | The session is gone |
| `not_found.workspace` | 3 | No such workspace |
| `invalid_params.config` | 2 | The launchpad config section cannot be read |
| `invalid_params.target` | 2 | No session to open in: no reference pane, workspace, ticket or screen |
| `denied.read` | 4 | The caller cannot read the config or panes |
| `denied.spawn` | 4 | The caller (or the ticket's screen) cannot start the app there |
| `denied.screen_ticket` | 4 | The ticket is unknown, spent or expired |
| `unavailable.spawn` | 6 | The program could not be started (data.reason not\_found: not installed) |
| `unavailable.cwd` | 6 | The working directory cannot be entered |
| `not_found.cwd` | 3 | The working directory does not exist |

### `venomx launchpad menu`

The launchpad (bare \`venomx launchpad\` runs it too): a small full-screen program for a popup (the built-in mod+d bind opens it in a popup with the venomx.launchpad float preset). Type to filter the apps of launchpad list; up and down (or ctrl+p, ctrl+n) pick one. enter opens it beside the reference pane and focuses it, ctrl+v to its right, ctrl+s below it, ctrl+f as a float, ctrl+t in a new workspace, ctrl+g stashed; ctrl+o opens it and keeps the menu open. shift+delete forgets the picked app's launches. esc closes. A failed launch keeps the menu open with the reason. A query that starts with $ is the run mode: enter runs the typed command line through $SHELL -c beside the reference pane, in a pane that stays when it exits, and the list offers the programs on PATH for its first word; in the apps mode, enter on a query no app matches runs it the same way. tab cycles the apps, switch, run, folder and command modes; --mode run, folders and commands start in those, as a query that starts with $, / or \> does. A query that starts with \> is the command mode: the screen's actions and the verbs, as the command prompt lists them; enter runs an action in the screen showing the menu (screen.run from its own pane: zoom, pane-to-workspace 3) and sends a verb line (--flag value; pane, workspace and session default to the reference pane's) with the menu's rights. A query that starts with @ (--mode switch starts there) is the switch mode: every session the menu may read, each followed by its workspaces in number order and their panes (app, title, cwd), with attention and the screens showing each workspace. enter moves the screen showing the menu there: screen.show or screen.focus in its own session; to another session every screen of its session switches too (screen.switch with all), and to another session's workspace or pane this screen lands there and the others switch too, in one call (screen.switch with workspace and all, or screen.focus with all). launchpad list --mode switch lists the same rows. ctrl+x closes the picked session, workspace (with every pane in it) or pane, after a y, where the menu holds write (the built-in bind: its own session). It uses public verbs only (as launchpad run does), so another program can replace it.

- Wire name: `launchpad.menu`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping
- Interactive: needs a terminal on stdin and stdout

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--near` | string | no |  | The reference pane (the bind passes the focused pane, {pane?}; none on an empty workspace): apps open beside it and start in its working directory |
| `--mode` | string (one of: apps, switch, run, folders, commands) | no | "apps" | Start in the apps mode, the switch mode (sessions, workspaces and panes), the run mode (a command line), the folder mode (project folders) or the command mode (actions and verbs) |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `not_found.entry` | 3 | No app has this id |
| `not_found.pane` | 3 | The --near pane does not exist |
| `not_found.session` | 3 | The session is gone |
| `not_found.workspace` | 3 | No such workspace |
| `invalid_params.config` | 2 | The launchpad config section cannot be read |
| `invalid_params.target` | 2 | No session to open in: no reference pane, workspace, ticket or screen |
| `denied.read` | 4 | The caller cannot read the config or panes |
| `denied.spawn` | 4 | The caller (or the ticket's screen) cannot start the app there |
| `denied.screen_ticket` | 4 | The ticket is unknown, spent or expired |
| `unavailable.spawn` | 6 | The program could not be started (data.reason not\_found: not installed) |
| `unavailable.cwd` | 6 | The working directory cannot be entered |
| `not_found.cwd` | 3 | The working directory does not exist |

### `venomx launchpad run`

Launch an app of the launchpad by id (\`venomx launchpad run \<id\>\` works too), record the launch in the history and move the caller's screens to it (screen.focus from the caller's pane, else from --near). The working directory is the entry's cwd, else launchpad.cwd: focused (the reference pane's reported cwd, else its session's root tag, else $HOME), session (the root tag, else $HOME), home, or a path; never the server's. The reference pane is --near, else the caller's own pane ($VENOMX\_PANE). It opens with pane.open (a new workspace without a ticket: workspace.create) and rules\_first: --layer, --workspace, --stashed and the entry's layer, float and workspace beat the server's placement rules, and a matching rule's layer, float, workspace, screen and on\_exit beat the rest. Else the app opens next to the reference pane, splitting a live tile on the --split side; --split none opens in the reference pane's workspace. An app whose program is not on PATH starts nothing (unavailable.spawn, reason not\_found). on\_exit is a matching rule's, else the entry's, else launchpad.on\_exit (keep\_failed: the pane stays only when the app fails).

- Wire name: `launchpad.run`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | The app's id, from launchpad list |
| `--layer` | string (one of: tile, float) | no |  | tile or float; default: the entry's, else the server's rules |
| `--workspace` | string | no |  | Workspace ID, number or name; default: the entry's, else the reference pane's |
| `--stashed` | boolean | no | false | Start it stashed (hidden, running); focus does not move |
| `--near` | string | no |  | The reference pane: open beside it and start in its working directory |
| `--split` | string (one of: beside, right, down, none) | no | "beside" | Where a tiled app opens: beside the reference pane along its longer side, right of it, below it, or none (the server's pick in its workspace) |
| `--ticket` | string | no |  | A screen ticket (valid 10 s, from a binding's {ticket}): the pane belongs to that screen and outlives the caller |

Result: object { id: string (required), pane: string (required), workspace: string, session: string, layer: string, stashed: boolean (required), cwd: string, focused: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.entry` | 3 | No app has this id |
| `not_found.pane` | 3 | The --near pane does not exist |
| `not_found.session` | 3 | The session is gone |
| `not_found.workspace` | 3 | No such workspace |
| `invalid_params.config` | 2 | The launchpad config section cannot be read |
| `invalid_params.target` | 2 | No session to open in: no reference pane, workspace, ticket or screen |
| `denied.read` | 4 | The caller cannot read the config or panes |
| `denied.spawn` | 4 | The caller (or the ticket's screen) cannot start the app there |
| `denied.screen_ticket` | 4 | The ticket is unknown, spent or expired |
| `unavailable.spawn` | 6 | The program could not be started (data.reason not\_found: not installed) |
| `unavailable.cwd` | 6 | The working directory cannot be entered |
| `not_found.cwd` | 3 | The working directory does not exist |

### `venomx mcp`

Serve the verbs as an MCP stdio server (JSON-RPC on stdin/stdout)

- Wire name: `mcp`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping

No parameters.

Result: object {}

### `venomx new`

Start a new session with one shell and attach to it, like tmux new-session. Bare \`venomx\` is \`new --join=true\`: it joins a running session as another screen, and makes one only when there is none. Starts an on-demand server (serve --lifetime on-demand --origin interactive) when none runs and daemon.interactive\_start allows it, authorizing as the owner through the owner file. The session is named after the working directory's basename unless --name is given. Its pane uses on\_exit=remove, so exiting the shell leaves the session with an empty workspace; the session stays (and an on-demand server with it) until it is closed or the server stops. Short forms: -A for --attach-existing=true, -d for --detached=true, --nested for --nested=true; a trailing \`-- program args...\` sets --argv. Refused inside a venomx pane (VENOMX\_PANE or VENOMX\_PRINCIPAL set) unless --nested=true, which uses the caller's own token against a running server and never starts one. Agents must not use it.

- Wire name: `new`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping
- Interactive: needs a terminal on stdin and stdout

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--name` | string | no |  | Session name; default: the basename of the working directory (/ gives root), truncated to 128 bytes |
| `--cwd` | string | no |  | Absolute working directory of the shell; default: the caller's |
| `--attach-existing` | boolean | no | false | If exactly one session has this name, attach to it instead of creating one (-A) |
| `--join` | boolean | no | false | When a session exists, attach to it as another screen instead of creating one: the session the screen's name showed last, else the one attached last, else the newest (bare venomx) |
| `--detached` | boolean | no | false | Create the session but do not attach (-d); prints the new IDs |
| `--nested` | boolean | no | false | Allow running inside a venomx pane against a running server with the caller's own token; never starts a server |
| `--config` | string | no |  | Config file of the server this starts, instead of VENOMX\_CONFIG or $XDG\_CONFIG\_HOME/venomx/config.json. A file that does not exist means the default settings; changing a setting creates it. A running server that uses another file is an error |
| `--argv` | array of string | no |  | Program and arguments to run instead of the login shell; default: $SHELL (absolute and executable), else the password-database shell, else /bin/sh, as a login shell |
| `--history` | integer [0..] | no | 10000 | Scrollback rows to backfill per pane |

Result: object { session: string, workspace: string, pane: string, attached: boolean }

| Error | Exit | Meaning |
|---|---|---|
| `denied.startup_context` | 4 | Run inside a venomx pane (VENOMX\_PANE or VENOMX\_PRINCIPAL set) without --nested=true, or with no server running and a manager's marker above the caller |
| `conflict.ambiguous_name` | 5 | attach\_existing matched several sessions; data.sessions lists their IDs |
| `conflict.config` | 5 | The running server uses another config file than --config; data.config names it |
| `unavailable.not_running` | 6 | No server runs and starting one is not allowed (daemon.interactive\_start=false, or --nested) |
| `unavailable.startup_failed` | 6 | The server candidate failed during startup |
| `unavailable.startup_deadline` | 6 | The server did not become ready within daemon.startup\_timeout\_ms |
| `invalid_params.startup_config` | 2 | The startup configuration could not be read |
| `invalid_params.name` | 2 | invalid display name |
| `invalid_params.argv` | 2 | empty argv or NUL in argv |
| `invalid_params.cwd` | 2 | cwd is not an absolute path |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be entered |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.shutdown` | 6 | The server is shutting down |
| `denied.token` | 4 | Token authentication failed |
| `denied.write` | 4 | The caller cannot create sessions |
| `denied.spawn` | 4 | The caller cannot start processes |
| `not_found.session` | 3 | The session vanished before attach |

### `venomx notify center`

The notification centre: a small full-screen program for a popup (the built-in mod+n bind opens it in a global popup with the venomx.notify float preset, a shade at the right, and only the grants it needs: read on server:root, write on notify:root, its own pane and its screen). It lists the kept notifications grouped by where they came from (the subject pane's program and title or folder, else the app), the group with the newest first, newest first inside, and follows the notify events; unread ones are bright, read ones dim, and it marks those it shows read. Its frame's title says how many are unread and whether do-not-disturb is on. up and down (or j, k) pick one; enter goes to it (notify.invoke open, or screen.focus once it is closed: the screen showing the centre moves to its pane) and closes the centre; 1-4 run its actions; x dismisses it; X dismisses its whole group; D toggles do-not-disturb. It opens on the unread ones (unread or still open); tab shows all of them. / types a filter (summary, body, app or group); enter keeps it, esc clears it. esc closes. Under the notifications a TRAY section lists every tray item with its full text; enter clicks one (status.click as the centre's screen). It uses public verbs only, so another program can replace it.

- Wire name: `notify.center`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping
- Interactive: needs a terminal on stdin and stdout

No parameters.

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the notifications |
| `denied.write` | 4 | The caller cannot manage notifications (write on notify:root) |

### `venomx notify close`

Withdraw a notification the caller posted; it stays in the history. Only its poster may, with no other right; the server's own (such as a fold) stay.

- Wire name: `notify.close`
- MCP tool: `notify_dclose`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Notification ID |

Result: object { id: string (required), closed: string (one of: expired, dismissed, withdrawn, action, replaced, evicted) (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.notification` | 2 | summary is not one line of 1-128 bytes, body is over 1024 bytes or has control characters other than line breaks, tag is over 128 bytes, for is not a duration of at most 30 days (or is given without set, or with set off), an action is malformed, repeated, one too many or not declared, or both ticket and from\_pane are given |
| `not_found.pane` | 3 | No such pane |
| `not_found.notification` | 3 | No such notification (evicted from the history) |
| `conflict.notification_closed` | 5 | The notification is already closed |

### `venomx notify dismiss`

Dismiss a notification for every screen; it stays in the history. Needs write on notify:root (inside server:root).

- Wire name: `notify.dismiss`
- MCP tool: `notify_ddismiss`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Notification ID |

Result: object { id: string (required), closed: string (one of: expired, dismissed, withdrawn, action, replaced, evicted) (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.notification` | 2 | summary is not one line of 1-128 bytes, body is over 1024 bytes or has control characters other than line breaks, tag is over 128 bytes, for is not a duration of at most 30 days (or is given without set, or with set off), an action is malformed, repeated, one too many or not declared, or both ticket and from\_pane are given |
| `not_found.pane` | 3 | No such pane |
| `not_found.notification` | 3 | No such notification (evicted from the history) |
| `conflict.notification_closed` | 5 | The notification is already closed |

### `venomx notify dnd`

Report or set do-not-disturb, the same for every screen and kept across a restart: while it is on only critical notifications show as toasts or are forwarded. Others are still kept and counted. Setting it needs write on notify:root (inside server:root).

- Wire name: `notify.dnd`
- MCP tool: `notify_ddnd`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--set` | string (one of: on, off, toggle) | no |  | Turn do-not-disturb on, off or over; absent reports it |
| `--for` | string | no |  | With set turning it on: end it by itself after this long, such as 90s, 30m, 2h or 1d (at most 30 days) |

Result: object { dnd: boolean (required), until_ms: integer [0..9007199254740991] }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.notification` | 2 | summary is not one line of 1-128 bytes, body is over 1024 bytes or has control characters other than line breaks, tag is over 128 bytes, for is not a duration of at most 30 days (or is given without set, or with set off), an action is malformed, repeated, one too many or not declared, or both ticket and from\_pane are given |
| `not_found.pane` | 3 | No such pane |
| `not_found.notification` | 3 | No such notification (evicted from the history) |
| `conflict.notification_closed` | 5 | The notification is already closed |

### `venomx notify invoke`

Act on an open notification: readers of it get notify.action\_invoked with the action and the screen, and it closes with reason action. open also moves the screen to the pane: the ticket's, every screen viewing from\_pane, else the caller's own. A pane on a workspace pinned to a screen of its session (screens.pins) moves that screen instead, which needs write on it. Needs write on notify:root (inside server:root).

- Wire name: `notify.invoke`
- MCP tool: `notify_dinvoke`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Notification ID |
| `--action` | string | no | "open" | A declared action's id, or open: focus the pane it is about (its subject, else its source) on the caller's screen |
| `--ticket` | string | no |  | A screen ticket ({ticket}, spent): open moves that screen instead of the caller's |
| `--from-pane` | string | no |  | Instead of a ticket: open moves every screen viewing this pane (a popup passes its own). Needs write on it and on each of those screens |

Result: object { id: string (required), action: string (required), screen: string }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.notification` | 2 | summary is not one line of 1-128 bytes, body is over 1024 bytes or has control characters other than line breaks, tag is over 128 bytes, for is not a duration of at most 30 days (or is given without set, or with set off), an action is malformed, repeated, one too many or not declared, or both ticket and from\_pane are given |
| `not_found.pane` | 3 | No such pane |
| `not_found.notification` | 3 | No such notification (evicted from the history) |
| `conflict.notification_closed` | 5 | The notification is already closed |
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached |

### `venomx notify list`

List open notifications, or with history=true every kept one, with read and, once closed, why.

- Wire name: `notify.list`
- MCP tool: `notify_dlist`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--history` | boolean | no | false | Include closed notifications |

Result: object { notifications: array of object { id: string (required), app: string (required), source: object { pane: string, principal: string (required) } (required), origin: string (one of: verb, osc, bell, rule, server) (required), subject: string, summary: string (required), body: string, urgency: string (one of: low, normal, critical) (required), style: string (one of: accent, ok, warn, error) (required), ttl_ms: integer [0..9007199254740991] (required), namespace: string (required), tag: string, count: integer [0..9007199254740991], posted_at_ms: integer [0..9007199254740991] (required), toast: boolean (required), muted: boolean, actions: array of object { id: string (required), label: string (required) }, toast_screen: string, forward: object { screen: string (required), via: string (one of: auto, osc9, osc777, osc99, bell) (required) }, read: boolean (required), closed: string (one of: expired, dismissed, withdrawn, action, replaced, evicted) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.notification` | 2 | summary is not one line of 1-128 bytes, body is over 1024 bytes or has control characters other than line breaks, tag is over 128 bytes, for is not a duration of at most 30 days (or is given without set, or with set off), an action is malformed, repeated, one too many or not declared, or both ticket and from\_pane are given |
| `not_found.pane` | 3 | No such pane |
| `not_found.notification` | 3 | No such notification (evicted from the history) |
| `conflict.notification_closed` | 5 | The notification is already closed |

### `venomx notify post`

Post a notification to every screen. The server sets app (the sending pane's app tag, else what it runs, else the caller's namespace) and source. It keeps the newest 256, at most 32 per app. Needs write on server:root, or, from a pane, write on that pane: such an app posts about panes it may write (its own when subject is absent), at most normal urgency, its tag under its principal's name. Past notify.limits a post folds into one 'app sent n more' notification (folded: true).

- Wire name: `notify.post`
- MCP tool: `notify_dpost`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--summary` | string | yes |  | One line, at most 128 bytes, no control characters |
| `--body` | string | no |  | More text, at most 1024 bytes; line breaks allowed |
| `--urgency` | string (one of: low, normal, critical) | no | "normal" | How much it interrupts: low (no toast), normal or critical |
| `--style` | string (one of: accent, ok, warn, error) | no |  | Colour only; accent for low and normal, error for critical when absent |
| `--subject` | string | no |  | The pane it is about, to jump to |
| `--ttl-ms` | integer [0..86400000] | no | 8000 | How long it stays open and screens show it; 0 keeps it until it is closed |
| `--tag` | string | no |  | At most 128 bytes, scoped to the caller's namespace: a later post with this tag is handled by repeat |
| `--repeat` | string (one of: replace, count, keep) | no | "replace" | What a post whose tag is kept does: replace takes it over (same id), count does too and counts the repeat, keep posts nothing and names it |
| `--action` | array of string (JSON, or comma-separated: a,b) | no |  | Up to 4 actions as id=label (id: 1-32 bytes of \[A-Za-z0-9\_.-\], not open; label: 1-32 bytes). Screens show the labels; notify.invoke emits notify.action\_invoked to readers of the notification |
| `--wait` | boolean | no | false | Answer only once the notification closes: with the action invoked (action), and why it closed (closed) |

Result: object { id: string (required), app: string (required), source: object { pane: string, principal: string (required) } (required), existing: boolean, count: integer [0..9007199254740991], folded: boolean, closed: string (one of: expired, dismissed, withdrawn, action, replaced, evicted), action: string }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.notification` | 2 | summary is not one line of 1-128 bytes, body is over 1024 bytes or has control characters other than line breaks, tag is over 128 bytes, for is not a duration of at most 30 days (or is given without set, or with set off), an action is malformed, repeated, one too many or not declared, or both ticket and from\_pane are given |
| `not_found.pane` | 3 | No such pane |
| `not_found.notification` | 3 | No such notification (evicted from the history) |
| `conflict.notification_closed` | 5 | The notification is already closed |

### `venomx notify read`

Mark a notification read for every screen. Needs write on notify:root (inside server:root).

- Wire name: `notify.read`
- MCP tool: `notify_dread`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Notification ID |

Result: object { id: string (required), read: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.notification` | 2 | summary is not one line of 1-128 bytes, body is over 1024 bytes or has control characters other than line breaks, tag is over 128 bytes, for is not a duration of at most 30 days (or is given without set, or with set off), an action is malformed, repeated, one too many or not declared, or both ticket and from\_pane are given |
| `not_found.pane` | 3 | No such pane |
| `not_found.notification` | 3 | No such notification (evicted from the history) |
| `conflict.notification_closed` | 5 | The notification is already closed |

### `venomx palette`

The command palette: a small full-screen program for a popup (the built-in mod+p bind opens it in a popup with the venomx.palette float preset). It goes to any session, workspace or pane and runs any action of the screen, by title, with the key each one is bound to. With nothing typed it lists the actions for the reference pane, what needs attention, the other workspaces and sessions, and venomx's own actions; typing finds the rest. up and down (or ctrl+p, ctrl+n, ctrl+k, ctrl+j) pick a row and enter goes there or runs it, on the pane the palette was opened from (screen.run from its own pane). A side on the right, beside the list from 96 columns and in its place below, says what the row is; tab or ctrl+l goes there to move the pane to a workspace or to close what is picked (after a y, where the palette holds write: the built-in bind, its own session). An action that needs a workspace asks for it in the same box. A refusal keeps the palette open with the reason. esc goes back, then closes. It uses public verbs only, so another program can replace it.

- Wire name: `palette`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping
- Interactive: needs a terminal on stdin and stdout

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--near` | string | no |  | The pane the actions are for (the bind passes the focused pane, {pane?}; none on an empty workspace) |

Result: object {}

### `venomx pane attention`

Mark a pane as needing the human's attention, or clear it. Every screen marks the pane and counts it; nothing moves anyone's focus. Needs write on the pane.

- Wire name: `pane.attention`
- MCP tool: `pane_dattention`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--level` | string (one of: none, info, warn, urgent) | no |  | Attention level; give exactly one of level or clear=true |
| `--reason` | string | no | "" | Why the pane needs attention (at most 256 bytes) |
| `--clear` | boolean | no | false | Clear attention (level none) |

Result: object { pane: string (required), level: string (one of: none, info, warn, urgent) (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `not_found.pane` | 3 | No such pane |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |
| `invalid_params.attention` | 2 | Neither or both of level and clear=true, or a reason over 256 bytes |

### `venomx pane capture`

Read a pane's screen as plain text, with its size and exit code or signal.

- Wire name: `pane.capture`
- MCP tool: `pane_dcapture`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |

Result: object { text: string (required), cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required), exited: boolean (required), exit_code: integer [0..255], signal: string, recovery: object { checkpoint: string (required), previous_pane: string (required), process_state: string (one of: exited, interrupted) (required), text_state: string (one of: omitted, expired, plain) (required), cut_rows: integer [0..9007199254740991] (required), captured_at_ms: integer [0..9007199254740991] } }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx pane capture-rows`

Read physical scrollback and screen rows of a pane as plain UTF-8, paged and bounded. Use --tail N for recent output; page with --epoch, --start \<next\> and the first page's --end until done.

- Wire name: `pane.capture_rows`
- MCP tool: `pane_dcapture__rows`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | Pane to read |
| `--epoch` | integer [0..4294967295] | no |  | Row epoch that start and end belong to; required with start or end |
| `--start` | integer [0..9007199254740991] | no |  | First absolute row (inclusive); default: oldest retained row |
| `--end` | integer [0..9007199254740991] | no |  | Absolute row after the last one (exclusive); default: current end |
| `--tail` | integer [1..9007199254740991] | no |  | Select at most this many newest rows of the current epoch; excludes epoch, start and end |
| `--max-rows` | integer [1..10000] | no | 1000 | Most rows in this reply |
| `--max-bytes` | integer [1..16777216] | no | 262144 | Most UTF-8 bytes of line text in this reply |

Result: object { pane: string (required), buffer: string (one of: primary, alternate) (required), epoch: integer [0..9007199254740991] (required), offset: integer [0..9007199254740991] (required), cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required), bounds: object { oldest: integer [0..9007199254740991] (required), active: integer [0..9007199254740991] (required), end: integer [0..9007199254740991] (required) } (required), start: integer [0..9007199254740991] (required), end: integer [0..9007199254740991] (required), next: integer [0..9007199254740991], done: boolean (required), lines: array of string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.rows` | 2 | tail with epoch/start/end (exclusive), start or end without epoch (epoch\_required), or end \< start (order) |
| `not_found.rows` | 3 | Selection reaches outside the retained rows: evicted (before oldest) or future (at or after end) |
| `conflict.epoch` | 5 | The given epoch is not current: the pane was resized, cleared, reset or switched buffers |
| `unsupported.result_size` | 10 | The first selected row alone does not fit max\_bytes or the connection's max\_frame |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the pane |

### `venomx pane flip`

Turn the split holding a tiled pane between side by side (cols) and stacked (rows), for every screen; the split keeps its ratio unless a side would get fewer cells than its panes need. Fires workspace.layout\_changed.

- Wire name: `pane.flip`
- MCP tool: `pane_dflip`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |

Result: object { workspace: string (required), revision: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.pane` | 3 | No such pane |
| `denied.write` | 4 | The caller cannot write the pane's workspace |
| `unavailable.shutdown` | 6 | The server is stopping |
| `conflict.removing` | 5 | The pane or its workspace is being removed |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `conflict.no_split` | 5 | The pane is its workspace's only tiled pane |

### `venomx pane float`

Create a floating pane in a workspace's float layer, running argv directly (no shell). Every screen showing the workspace draws it (unless it hid floats) at the preset's geometry resolved against its own workspace area; it never takes focus. Prefer --preset over raw sizes.

- Wire name: `pane.float`
- MCP tool: `pane_dfloat`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--workspace` | string | yes |  | workspace |
| `--argv` | array of string | yes |  | argv |
| `--cols` | integer | no | 80 | Initial columns |
| `--rows` | integer | no | 24 | Initial rows |
| `--grants` | array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } | no |  | grants |
| `--cwd` | string | no |  | Absolute working directory for the new process; default: the session's root tag when it names an existing directory, else the server's working directory |
| `--env` | array of object { name: string (required), value: string (required) } | no |  | Environment variables to set or replace in the new process, applied after env\_unset |
| `--env-unset` | array of string | no |  | Environment variable names to remove from the inherited environment |
| `--cwd-from` | string | no |  | Start in the working directory this pane's program reports (OSC 7, this host only), else, for a shell, its process's working directory, else the directory the pane started in, else the session's root tag, else the server's working directory; needs read on the pane; not with cwd |
| `--preset` | string | no |  | Float preset \<namespace\>.\<name\> (floats.presets in config, or floats.register); prefer it to raw sizes. Unknown presets fall back to floats.default |
| `--width` | string | no |  | Cells ("80") or percent of the workspace area ("60%"); overrides the preset |
| `--height` | string | no |  | Cells ("24") or percent of the workspace area ("60%"); overrides the preset |
| `--anchor` | string (one of: center, top, bottom, left, right, top\_left, top\_right, bottom\_left, bottom\_right) | no |  | Where the rectangle sits in the workspace area |
| `--x` | integer [-4096..4096] | no |  | Column offset from the anchor |
| `--y` | integer [-4096..4096] | no |  | Row offset from the anchor |
| `--min-cols` | integer [1..65535] | no |  | Below this many columns the screen shows the float full-workspace |
| `--min-rows` | integer [1..65535] | no |  | Below this many rows the screen shows the float full-workspace |
| `--full-below` | integer [0..65535] | no |  | Under this many columns the screen shows the float full-workspace, whatever its own size; 0: never |
| `--border` | string (one of: none, single, rounded, heavy) | no |  | Border drawn by the screen |
| `--title` | string | no |  | Border title (at most 128 bytes); default: the pane's OSC 2 title |
| `--tags` | array of object { key: string (required), value: string (required) } | no |  | Pane tags as \[{key,value}\]; the server adds the read-only owner tag (the creator's namespace) and, when none is given, an app tag: the basename of argv\[0\] without a leading -, at most 128 bytes |
| `--on-exit` | string (one of: keep, remove, keep\_failed) | no |  | What happens when the pane's process exits: keep the exited pane (default), remove it, or keep\_failed: remove it after exit code 0 and keep it after any other code or a signal. A removal cascades to an emptied workspace and an on\_empty=remove session. Default: the first matching config rule's on\_exit, else keep |
| `--restore` | string (one of: archive, relaunch) | no |  | What restoring a checkpoint does with this pane: archive (default) shows it as an exited archive; relaunch starts argv again with its tags and the env variables named in restore\_env or recovery.env\_keep, in the directory its program last reported (else the cwd it started in) (argv, cwd and those values are written to the checkpoint) |
| `--restore-env` | array of string | no |  | With restore=relaunch: names of env variables whose values (from env) are written to the checkpoint and set again on relaunch, on top of recovery.env\_keep. At most 64; names follow env syntax; VENOMX\_\*, \*\_TOKEN and \*\_PRINCIPAL are refused |

Result: object { pane: string (required), workspace: string, session: string, principal: string (required), pid: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |
| `invalid_params.geometry` | 2 | An unparsable size, offset, title or preset name |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |

### `venomx pane get`

Read one pane, by default the caller's own: its pane.list entry, its size in cells and the screens viewing it. Outside a pane, pane is required (invalid\_params.pane).

- Wire name: `pane.get`
- MCP tool: `pane_dget`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | no |  | Default: the pane the caller runs in |

Result: object { pane: string (required), workspace: string, session: string, title: string (required), argv0: string, process: string, title_current: boolean, exited: boolean (required), recovery: object { checkpoint: string (required), previous_pane: string (required), process_state: string (one of: exited, interrupted) (required), text_state: string (one of: omitted, expired, plain) (required), cut_rows: integer [0..9007199254740991] (required), captured_at_ms: integer [0..9007199254740991] }, tags: array of object { key: string (required), value: string (required) } (required), attention: string (one of: none, info, warn, urgent) (required), layer: string (one of: tile, float, popup, drawer) (required), float: string, slot: string (one of: left, right), stashed: boolean, on_exit: string (one of: keep, remove, keep\_failed) (required), pid: integer [0..9007199254740991], start: integer [0..9007199254740991], cwd: string, focused_by: array of string, cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required), screens: array of string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx pane kill`

Terminate a pane's process group (signal, then SIGKILL after grace\_ms) and answer once it is reaped; remove=true also removes it. Destructive: once the first signal is sent it cannot be undone.

- Wire name: `pane.kill`
- MCP tool: `pane_dkill`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | Pane to terminate |
| `--signal` | string (one of: SIGHUP, SIGTERM, SIGINT) | no | "SIGHUP" | First signal sent to each live pane's process group |
| `--grace-ms` | integer [0..30000] | no | 2000 | Milliseconds to wait after the first signal before sending SIGKILL |
| `--remove` | boolean | no | false | Also remove the pane once it has exited. A workspace left with no pane goes unless a screen shows it or it is its session's last (floats, popups and stashed panes keep it, as tiled panes do); an on\_empty=remove session left without panes goes too |

Result: object { pane: string (required), outcome: string (one of: terminated, already\_exited) (required), removed: boolean (required), escalated: boolean (required), exit_code: integer [0..255], signal: string }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx pane list`

List panes, of one session or of all, with their title, process, tags, attention, layer (a drawer also names its slot, left or right), exit state, the working directory their program last reported on this host (OSC 7) and the screens whose focused pane each is (focused\_by).

- Wire name: `pane.list`
- MCP tool: `pane_dlist`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | no |  | session |

Result: object { panes: array of object { pane: string (required), workspace: string, session: string, title: string (required), argv0: string, process: string, title_current: boolean, exited: boolean (required), recovery: object { checkpoint: string (required), previous_pane: string (required), process_state: string (one of: exited, interrupted) (required), text_state: string (one of: omitted, expired, plain) (required), cut_rows: integer [0..9007199254740991] (required), captured_at_ms: integer [0..9007199254740991] }, tags: array of object { key: string (required), value: string (required) } (required), attention: string (one of: none, info, warn, urgent) (required), layer: string (one of: tile, float, popup, drawer) (required), float: string, slot: string (one of: left, right), stashed: boolean, on_exit: string (one of: keep, remove, keep\_failed) (required), pid: integer [0..9007199254740991], start: integer [0..9007199254740991], cwd: string, focused_by: array of string } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx pane move`

Move a pane to another workspace, of its session or of another one (the caller writes both). A tiled pane is tiled there by the dwindle rule, a float keeps its geometry. A workspace number nobody uses is created. The workspace it leaves goes when the move empties it and no screen shows it, unless it is the last of a session the pane leaves; an on\_empty=remove session whose last pane leaves ends. Fires pane.moved.

- Wire name: `pane.move`
- MCP tool: `pane_dmove`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--workspace` | string | yes |  | The target: a workspace id, or a number (1-999) in session |
| `--session` | string | no |  | The session of a workspace number; default: the pane's own |

Result: object { pane: string (required), workspace: string (required), session: string (required), number: integer [1..999] (required), created: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.pane` | 3 | No such pane |
| `not_found.workspace` | 3 | No such workspace id, or not a workspace of session |
| `not_found.session` | 3 | No such session |
| `denied.write` | 4 | The caller cannot write the pane's workspace, or the target workspace (its session when it is created) |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `conflict.removing` | 5 | The pane or a workspace or session involved is being removed |
| `conflict.stashed` | 5 | The pane is stashed; show it first |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |

### `venomx pane open`

Start an app and let the server place it, running argv directly (no shell) like pane.split. The session is the session param, the pane param's, the workspace param's, the caller's pane's, or the most recently active screen's. The workspace is the pane param's, the near match's, the workspace param (an ID, a number or a name in the session; a number or name is created when missing), the caller pane's, the one the session's most recently active screen shows, the session's lowest, or a new one. Without overrides the pane tiles: it splits the pane param (a live tile) or the near match, else the workspace's largest tiled pane, on axis, else along its longer side (a cell counts as twice as tall as wide), the new pane second. The first matching config rule (rules) sets each of layer, float, workspace, screen and stashed the call does not give (a workspace, screen, pane or near param drops the rule's workspace and screen; a rule's screen, while connected and showing the session, beats its workspace); layer, float and stashed override the placement. The pane and workspace params are alternatives: giving both fails with invalid\_params, before anything starts, unless rules\_first. With rules\_first, the pane and on\_exit params are the caller's defaults: a matching rule's workspace or screen beats pane, and its on\_exit beats on\_exit (a launchpad passes them so).

- Wire name: `pane.open`
- MCP tool: `pane_dopen`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | no |  | The session to open in; default: the workspace param's, the caller pane's, or the most recently active screen's |
| `--workspace` | string | no |  | Workspace ID, number or name in the session (a number or name is created when missing); default: the caller pane's workspace, else the one the session's most recently active screen shows |
| `--screen` | string | no |  | A screen's name or ID: open on the workspace it shows (its session is the default session). Ignored when no such screen is connected, or it shows another session than the session param. A workspace param beats it |
| `--pane` | string | no |  | Open next to this pane: a live tiled pane is split along its longer side (as a near match is), else its workspace places the new pane; its session and workspace are the target's. Needs spawn on the pane; near is then ignored. Not with workspace, unless rules\_first |
| `--axis` | string (one of: cols, rows) | no |  | How a tile splits the pane it opens next to: cols puts the new pane to its right, rows below it; default: along that pane's longer side. Ignored when the pane does not tile or splits nothing |
| `--ticket` | string | no |  | Single-use screen ticket, valid 10 s, from a binding's {ticket}: the pane belongs to that screen. It is admitted on the screen's rights, gets the grants a pane opened from the screen's keys gets (no grants param), and outlives the caller's pane and process. Default session and workspace: the ticket's |
| `--argv` | array of string | yes |  | argv |
| `--cols` | integer | no | 80 | Initial columns |
| `--rows` | integer | no | 24 | Initial rows |
| `--grants` | array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } | no |  | grants |
| `--cwd` | string | no |  | Absolute working directory for the new process; default: the session's root tag when it names an existing directory, else the server's working directory |
| `--env` | array of object { name: string (required), value: string (required) } | no |  | Environment variables to set or replace in the new process, applied after env\_unset |
| `--env-unset` | array of string | no |  | Environment variable names to remove from the inherited environment |
| `--cwd-from` | string | no |  | Start in the working directory this pane's program reports (OSC 7, this host only), else, for a shell, its process's working directory, else the directory the pane started in, else the session's root tag, else the server's working directory; needs read on the pane; not with cwd |
| `--program` | string | no |  | File to execute, resolved like argv\[0\] would be; argv is then passed as given, so argv\[0\] may be any name, such as -sh for a login shell; {venomx}: the server's own executable, whatever PATH holds (the built-in popups use it); default: argv\[0\] |
| `--on-exit` | string (one of: keep, remove, keep\_failed) | no |  | What happens when the pane's process exits: keep the exited pane (default), remove it, or keep\_failed: remove it after exit code 0 and keep it after any other code or a signal. A removal cascades to an emptied workspace and an on\_empty=remove session. Default: the first matching config rule's on\_exit, else keep |
| `--near` | array of object { key: string (required), value: string (required) } | no |  | Placement intent: split the largest live tiled pane of the session whose tags match all of these, falling back to the given target |
| `--rules-first` | boolean | no |  | A matching config rule's workspace or screen beats the pane param, and its on\_exit beats the on\_exit param |
| `--layer` | string (one of: tile, float) | no |  | tile (default) or float; default float when float is given |
| `--float` | string | no |  | Float preset \<namespace\>.\<name\> for layer float; unknown presets fall back to floats.default |
| `--stashed` | boolean | no |  | Start the pane minimized (stashed: hidden, running) where it would have opened; pane.show shows it. Default: the first matching config rule's stashed, else false |
| `--restore` | string (one of: archive, relaunch) | no |  | What restoring a checkpoint does with this pane: archive (default) shows it as an exited archive; relaunch starts argv again with its tags and the env variables named in restore\_env or recovery.env\_keep, in the directory its program last reported (else the cwd it started in) (argv, cwd and those values are written to the checkpoint) |
| `--restore-env` | array of string | no |  | With restore=relaunch: names of env variables whose values (from env) are written to the checkpoint and set again on relaunch, on top of recovery.env\_keep. At most 64; names follow env syntax; VENOMX\_\*, \*\_TOKEN and \*\_PRINCIPAL are refused |
| `--tags` | array of object { key: string (required), value: string (required) } | no |  | Pane tags as \[{key,value}\]; the server adds the read-only owner tag (the creator's namespace) and, when none is given, an app tag: the basename of argv\[0\] without a leading -, at most 128 bytes |

Result: object { pane: string (required), workspace: string (required), session: string (required), principal: string (required), pid: integer [0..9007199254740991] (required), layer: string (one of: tile, float) (required), stashed: boolean }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |
| `invalid_params.geometry` | 2 | An unparsable size, offset, title or preset name |
| `invalid_params.target` | 2 | No session to open in: no session or workspace param, no caller pane and no screen |
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |

### `venomx pane place`

Move a pane between layers or change a float's geometry: float={preset or geometry fields} floats it (or re-geometries a float), tile={target, axis} splits target with it. Popups cannot be placed.

- Wire name: `pane.place`
- MCP tool: `pane_dplace`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--float` | object { preset: string, width: string, height: string, anchor: string (one of: center, top, bottom, left, right, top\_left, top\_right, bottom\_left, bottom\_right), x: integer [-4096..4096], y: integer [-4096..4096], min_cols: integer [1..65535], min_rows: integer [1..65535], full_below: integer [0..65535], border: string (one of: none, single, rounded, heavy), title: string } | no |  | Float geometry: preset plus optional fields |
| `--tile` | object { target: string, axis: string (one of: cols, rows) } | no |  | Tile it next to target (a tiled pane of the same workspace) on axis; target may be omitted when the workspace has no tiled pane |

Result: object { pane: string (required), layer: string (one of: tile, float, popup, drawer) (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.pane` | 3 | No such pane |
| `denied.write` | 4 | The caller cannot write the pane's workspace |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `conflict.removing` | 5 | The pane or its workspace is being removed |
| `invalid_params.place` | 2 | Neither or both of float and tile, or a bad tile target or axis |
| `invalid_params.geometry` | 2 | An unparsable size, offset, title or preset name |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |

### `venomx pane popup`

Open a popup on exactly one screen: the one that minted the ticket (a binding's {ticket}). The popup takes that screen's focus and closes when its process exits (on\_exit=remove unless a rule says otherwise), on dismiss, or when the screen detaches. Without a ticket, a program in a pane opens a popup anchored to its own pane (never another): only while a screen shows the pane (else not\_found.viewer), one at a time (a second fails conflict.popup\_open), with spawn on the pane. Screens show it only while they show the pane, and it takes focus only on a screen whose focus is on the pane; pane.created names the pane as anchor. Its principal is the caller's child, and it is hung up when the pane is removed or its program exits. With scope=global the popup belongs to no workspace or session (pane.list gives it neither): any screen shows or hides it over whatever session it is on (popup.toggle), and it keeps running while hidden; a ticket opens it on that screen at once, without one it starts hidden. Global popups need spawn on popup:global (inside server:root); restore=relaunch brings them back on restore. A popup opened with a ticket launches for that screen while it runs: the panes its program opens with pane.open, pane.split or workspace.create belong to the screen and outlive the popup, with the screen's default pane grants and only those the popup holds itself. In its grants, {popup\_session} and {popup\_screen} stand for its session and screen (a global popup has no session: a grant naming {popup\_session} is left out).

- Wire name: `pane.popup`
- MCP tool: `pane_dpopup`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--ticket` | string | no |  | Single-use popup ticket, valid 10 s, from the screen's {ticket} placeholder; optional with scope=global, and for a program in a pane, whose popup without one is anchored to its pane |
| `--argv` | array of string | yes |  | argv |
| `--cols` | integer | no | 80 | Initial columns |
| `--rows` | integer | no | 24 | Initial rows |
| `--grants` | array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } | no |  | grants |
| `--cwd` | string | no |  | Absolute working directory for the new process; default: the session's root tag when it names an existing directory, else the server's working directory |
| `--env` | array of object { name: string (required), value: string (required) } | no |  | Environment variables to set or replace in the new process, applied after env\_unset |
| `--env-unset` | array of string | no |  | Environment variable names to remove from the inherited environment |
| `--cwd-from` | string | no |  | Start in the working directory this pane's program reports (OSC 7, this host only), else, for a shell, its process's working directory, else the directory the pane started in, else the session's root tag, else the server's working directory; needs read on the pane; not with cwd |
| `--preset` | string | no |  | Float preset \<namespace\>.\<name\> (floats.presets in config, or floats.register); prefer it to raw sizes. Unknown presets fall back to floats.default |
| `--width` | string | no |  | Cells ("80") or percent of the workspace area ("60%"); overrides the preset |
| `--height` | string | no |  | Cells ("24") or percent of the workspace area ("60%"); overrides the preset |
| `--anchor` | string (one of: center, top, bottom, left, right, top\_left, top\_right, bottom\_left, bottom\_right) | no |  | Where the rectangle sits in the workspace area |
| `--x` | integer [-4096..4096] | no |  | Column offset from the anchor |
| `--y` | integer [-4096..4096] | no |  | Row offset from the anchor |
| `--min-cols` | integer [1..65535] | no |  | Below this many columns the screen shows the float full-workspace |
| `--min-rows` | integer [1..65535] | no |  | Below this many rows the screen shows the float full-workspace |
| `--full-below` | integer [0..65535] | no |  | Under this many columns the screen shows the float full-workspace, whatever its own size; 0: never |
| `--border` | string (one of: none, single, rounded, heavy) | no |  | Border drawn by the screen |
| `--title` | string | no |  | Border title (at most 128 bytes); default: the pane's OSC 2 title |
| `--program` | string | no |  | File to execute, resolved like argv\[0\] would be; argv is then passed as given, so argv\[0\] may be any name, such as -sh for a login shell; {venomx}: the server's own executable, whatever PATH holds (the built-in popups use it); default: argv\[0\] |
| `--tags` | array of object { key: string (required), value: string (required) } | no |  | Pane tags as \[{key,value}\]; the server adds the read-only owner tag (the creator's namespace) and, when none is given, an app tag: the basename of argv\[0\] without a leading -, at most 128 bytes |
| `--on-exit` | string (one of: keep, remove, keep\_failed) | no |  | What happens when the popup's process exits: remove it, keep it, or keep\_failed: keep it only after a non-zero exit code or a signal. Default: the first matching config rule's on\_exit, else remove |
| `--scope` | string (one of: screen, global) | no | "screen" | screen (default): the ticket's screen only, or without a ticket the screens showing the caller's pane; global: owned by no workspace or session, shown and hidden per screen |
| `--restore` | string (one of: archive, relaunch) | no |  | What restoring a checkpoint does with this pane: archive (default) shows it as an exited archive; relaunch starts argv again with its tags and the env variables named in restore\_env or recovery.env\_keep, in the directory its program last reported (else the cwd it started in) (argv, cwd and those values are written to the checkpoint) |
| `--restore-env` | array of string | no |  | With restore=relaunch: names of env variables whose values (from env) are written to the checkpoint and set again on relaunch, on top of recovery.env\_keep. At most 64; names follow env syntax; VENOMX\_\*, \*\_TOKEN and \*\_PRINCIPAL are refused |

Result: object { pane: string (required), workspace: string, session: string, principal: string (required), pid: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |
| `invalid_params.geometry` | 2 | An unparsable size, offset, title or preset name |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `denied.popup_ticket` | 4 | No valid popup ticket: missing, unknown, spent, expired, minted for another screen, or held by a bind's registrant |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `not_found.viewer` | 3 | Without a ticket: no screen is showing the caller's pane |
| `conflict.popup_open` | 5 | Without a ticket: the caller's pane already has a popup open |

### `venomx pane raise`

Put a floating pane (or popup) above the others of its workspace

- Wire name: `pane.raise`
- MCP tool: `pane_draise`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |

Result: object { pane: string (required), z: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.pane` | 3 | No such pane |
| `denied.write` | 4 | The caller cannot write the pane's workspace |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `conflict.removing` | 5 | The pane or its workspace is being removed |
| `invalid_params.place` | 2 | Neither or both of float and tile, or a bad tile target or axis |
| `invalid_params.geometry` | 2 | An unparsable size, offset, title or preset name |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `conflict.stashed` | 5 | The pane is stashed; show it first |

### `venomx pane relaunch`

Replace an exited pane (a restored archive, or an exited pane that on\_exit kept) with a fresh process running argv directly (no shell), under a new pane ID in the same layout position, layer, size and on\_exit policy. A new execution, not a continuation: argv, cwd, environment and grants come from the call, never from the old pane or a checkpoint. An exited kept pane also keeps its tags (owner becomes the caller's) and its restore mode unless restore is given; a live pane fails conflict.pane\_running. Needs spawn and write on the pane. For an archive, ack\_orphans=true acknowledges that processes of the previous server may survive and the new run may duplicate their external work. Launches at most once: a retry names the removed pane and fails not\_found.pane.

- Wire name: `pane.relaunch`
- MCP tool: `pane_drelaunch`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--argv` | array of string | yes |  | argv |
| `--ack-orphans` | boolean | no |  | Required true for a restored archive: old processes may survive and work may be duplicated; this does not certify cleanup |
| `--grants` | array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } | no |  | grants |
| `--cwd` | string | no |  | Absolute working directory for the new process; default: the session's root tag when it names an existing directory, else the server's working directory |
| `--env` | array of object { name: string (required), value: string (required) } | no |  | Environment variables to set or replace in the new process, applied after env\_unset |
| `--env-unset` | array of string | no |  | Environment variable names to remove from the inherited environment |
| `--program` | string | no |  | File to execute, resolved like argv\[0\] would be; argv is then passed as given, so argv\[0\] may be any name, such as -sh for a login shell; {venomx}: the server's own executable, whatever PATH holds (the built-in popups use it); default: argv\[0\] |
| `--restore` | string (one of: archive, relaunch) | no |  | What restoring a checkpoint does with this pane: archive (default) shows it as an exited archive; relaunch starts argv again with its tags and the env variables named in restore\_env or recovery.env\_keep, in the directory its program last reported (else the cwd it started in) (argv, cwd and those values are written to the checkpoint) |
| `--restore-env` | array of string | no |  | With restore=relaunch: names of env variables whose values (from env) are written to the checkpoint and set again on relaunch, on top of recovery.env\_keep. At most 64; names follow env syntax; VENOMX\_\*, \*\_TOKEN and \*\_PRINCIPAL are refused |

Result: object { pane: string (required), workspace: string, session: string, principal: string (required), pid: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.ack_orphans` | 2 | A restored archive was relaunched without ack\_orphans=true |
| `conflict.not_archive` | 5 | The pane can't be relaunched: a run's pane or a popup |

### `venomx pane remove`

Remove an exited pane from its workspace; a live pane fails conflict.pane\_running (use pane.kill).

- Wire name: `pane.remove`
- MCP tool: `pane_dremove`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx pane resize`

Move the divider of the pane's nearest split on the direction's axis by cells (left and right are columns, up and down rows), changing that split's shared ratio for every screen. The move stops at a child's minimum (one cell per pane and separator it holds) and never goes against the direction; moved is the cells it really moved, 0 with no event when there is no such split or it can't move.

- Wire name: `pane.resize`
- MCP tool: `pane_dresize`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--direction` | string (one of: left, down, up, right) | yes |  | The way the divider moves |
| `--cells` | integer [1..65535] | yes |  | How far, in cells of the panes' current size |

Result: object { workspace: string (required), revision: integer [0..9007199254740991] (required), moved: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.pane` | 3 | No such pane |
| `denied.write` | 4 | The caller cannot write the pane's workspace |
| `unavailable.shutdown` | 6 | The server is stopping |
| `conflict.removing` | 5 | The pane or its workspace is being removed |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |

### `venomx pane send`

Send text to a pane's input, as if typed; returns the bytes written.

- Wire name: `pane.send`
- MCP tool: `pane_dsend`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--text` | string | yes |  | text |

Result: object { bytes: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx pane set-restore`

Change what restoring a checkpoint does with a pane: restore=relaunch starts its saved spawn spec again, archive shows it as an exited archive; argv replaces the command a relaunch runs (for example a resume command learned after the start; program is dropped, cwd and environment stay). restore\_env replaces the names of the env variables a checkpoint keeps for the pane; their values come from the env the pane was started with (a restored archive has only those its checkpoint kept). Give restore, argv, restore\_env or several. A pane with no saved spec (created without restore=relaunch) needs argv, and its relaunch runs with no saved cwd or environment.

- Wire name: `pane.set_restore`
- MCP tool: `pane_dset__restore`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--restore` | string (one of: archive, relaunch) | no |  | archive or relaunch |
| `--argv` | array of string | no |  | The program and arguments a relaunch runs, directly with no shell |
| `--restore-env` | array of string | no |  | Names of env variables whose values a checkpoint keeps, on top of recovery.env\_keep; \[\] keeps only those |

Result: object { pane: string (required), restore: string (one of: archive, relaunch) (required), argv: array of string (required), restore_env: array of string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.restore` | 2 | None of restore, argv and restore\_env was given |
| `invalid_params.env` | 2 | A restore\_env name is invalid (syntax, count, duplicate, reserved or credential-looking); data names its path |
| `invalid_params.argv` | 2 | argv is empty, too long or holds NUL, or is missing for a pane with no saved spec |
| `not_found.pane` | 3 | No such pane |
| `denied.write` | 4 | The caller cannot write the pane |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |

### `venomx pane show`

Restore a stashed (minimized) pane to its old slot, or split the workspace's largest tiled pane when that slot is gone; a stashed float shows as a float with its geometry, above the others. Showing a shown pane changes nothing.

- Wire name: `pane.show`
- MCP tool: `pane_dshow`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |

Result: object { pane: string (required), workspace: string (required), stashed: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.pane` | 3 | No such pane |
| `denied.write` | 4 | The caller cannot write the pane's workspace |
| `unavailable.shutdown` | 6 | The server is stopping |
| `conflict.removing` | 5 | The pane or its workspace is being removed |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |

### `venomx pane split`

Split a pane, running argv directly (no shell). cwd must be absolute and is not inherited from the source pane (cwd\_from names a pane to start where it is); env applies after env\_unset; VENOMX\_\* is reserved. on\_exit=remove removes the pane when its process exits. stash=true creates it stashed (hidden), with its slot next to the source pane. ratio sets the source pane's share of the new split.

- Wire name: `pane.split`
- MCP tool: `pane_dsplit`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--axis` | string (one of: cols, rows) | yes |  | axis |
| `--argv` | array of string | yes |  | argv |
| `--cols` | integer | no | 80 | Initial columns |
| `--rows` | integer | no | 24 | Initial rows |
| `--grants` | array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } | no |  | grants |
| `--cwd` | string | no |  | Absolute working directory for the new process; default: the session's root tag when it names an existing directory, else the server's working directory |
| `--env` | array of object { name: string (required), value: string (required) } | no |  | Environment variables to set or replace in the new process, applied after env\_unset |
| `--env-unset` | array of string | no |  | Environment variable names to remove from the inherited environment |
| `--cwd-from` | string | no |  | Start in the working directory this pane's program reports (OSC 7, this host only), else, for a shell, its process's working directory, else the directory the pane started in, else the session's root tag, else the server's working directory; needs read on the pane; not with cwd |
| `--program` | string | no |  | File to execute, resolved like argv\[0\] would be; argv is then passed as given, so argv\[0\] may be any name, such as -sh for a login shell; {venomx}: the server's own executable, whatever PATH holds (the built-in popups use it); default: argv\[0\] |
| `--on-exit` | string (one of: keep, remove, keep\_failed) | no |  | What happens when the pane's process exits: keep the exited pane (default), remove it, or keep\_failed: remove it after exit code 0 and keep it after any other code or a signal. A removal cascades to an emptied workspace and an on\_empty=remove session. Default: the first matching config rule's on\_exit, else keep |
| `--near` | array of object { key: string (required), value: string (required) } | no |  | Placement intent: split the largest live tiled pane of the session whose tags match all of these, falling back to the given target |
| `--stash` | boolean | no | false | Create the pane stashed: hidden from the workspace, running, shown later with pane.show |
| `--ratio` | integer [1..9999] | no |  | The source pane's share of the new split, in 1/10000 (2500 leaves the new pane three quarters); default: equal shares |
| `--restore` | string (one of: archive, relaunch) | no |  | What restoring a checkpoint does with this pane: archive (default) shows it as an exited archive; relaunch starts argv again with its tags and the env variables named in restore\_env or recovery.env\_keep, in the directory its program last reported (else the cwd it started in) (argv, cwd and those values are written to the checkpoint) |
| `--restore-env` | array of string | no |  | With restore=relaunch: names of env variables whose values (from env) are written to the checkpoint and set again on relaunch, on top of recovery.env\_keep. At most 64; names follow env syntax; VENOMX\_\*, \*\_TOKEN and \*\_PRINCIPAL are refused |
| `--tags` | array of object { key: string (required), value: string (required) } | no |  | Pane tags as \[{key,value}\]; the server adds the read-only owner tag (the creator's namespace) and, when none is given, an app tag: the basename of argv\[0\] without a leading -, at most 128 bytes |

Result: object { pane: string (required), workspace: string, session: string, principal: string (required), pid: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |

### `venomx pane stash`

Minimize a tiled or floating pane: hide it from its workspace for every screen; its process keeps running at its PTY size and its attention still counts. A tiled pane remembers its slot for pane.show, a float its geometry. Popups don't stash. Stashing a stashed pane changes nothing.

- Wire name: `pane.stash`
- MCP tool: `pane_dstash`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |

Result: object { pane: string (required), workspace: string (required), stashed: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.pane` | 3 | No such pane |
| `denied.write` | 4 | The caller cannot write the pane's workspace |
| `unavailable.shutdown` | 6 | The server is stopping |
| `conflict.removing` | 5 | The pane or its workspace is being removed |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |

### `venomx pane swap`

Exchange two tiled panes of one workspace in its split tree, for every screen; each takes the other's place and size.

- Wire name: `pane.swap`
- MCP tool: `pane_dswap`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--with` | string | yes |  | The other pane, tiled in the same workspace |

Result: object { workspace: string (required), revision: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `not_found.pane` | 3 | No such pane |
| `denied.write` | 4 | The caller cannot write the pane's workspace |
| `unavailable.shutdown` | 6 | The server is stopping |
| `conflict.removing` | 5 | The pane or its workspace is being removed |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `conflict.workspace` | 5 | The panes are in different workspaces |

### `venomx pane tag`

Set or remove a pane's tags. Tags describe panes for status segments and key binds; owner is set by the server and is read-only. Needs write on the pane.

- Wire name: `pane.tag`
- MCP tool: `pane_dtag`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | yes |  | pane |
| `--set` | array of object { key: string (required), value: string (required) } | no |  | Tags to add or replace, as \[{key,value}\] |
| `--unset` | array of string | no |  | Tag keys to remove (applied before set) |

Result: object { pane: string (required), tags: array of object { key: string (required), value: string (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `not_found.pane` | 3 | No such pane |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |
| `invalid_params.attention` | 2 | Neither or both of level and clear=true, or a reason over 256 bytes |

### `venomx ping`

Check daemon connectivity

- Wire name: `ping`
- MCP tool: `ping`
- Grant: `none`
- Exit status: standard error mapping

No parameters.

Result: object {}

### `venomx popup toggle`

Show, hide or flip a global popup on one screen: the one that minted the ticket (a binding's {ticket}; the ticket is spent), or the one screen names (write on it). With from\_pane instead, every screen viewing that pane (a popup hiding itself on esc passes its own pane). With none of them: the caller's own screen, else the one whose host terminal has focus, else the latest active (write on it). Shown, it is drawn over the screen's session and takes its focus; hidden, its process keeps running. Needs read on the popup.

- Wire name: `popup.toggle`
- MCP tool: `popup_dtoggle`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--ticket` | string | no |  | Single-use screen ticket, valid 10 s, from a binding's {ticket} or a keys.invoked event; or give from\_pane |
| `--from-pane` | string | no |  | Instead of a ticket: the screens viewing this pane (e.g. $VENOMX\_PANE). Needs write on it and on each of those screens (their session or the server); a popup or drawer may always hide itself |
| `--screen` | string | no |  | Instead of a ticket or from\_pane: a screen's id or name; needs write on it |
| `--pane` | string | yes |  | The global popup |
| `--show` | boolean | no |  | true shows it, false hides it; absent flips it |

Result: object { pane: string (required), screens: array of string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `not_found.viewer` | 3 | No screen is viewing the from\_pane pane |
| `denied.write` | 4 | The caller cannot write the from\_pane pane or a screen viewing it |
| `denied.read` | 4 | The caller cannot read the target |
| `not_found.pane` | 3 | No such pane |
| `not_found.session` | 3 | No such session |
| `conflict.stashed` | 5 | The pane is stashed; show it first |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.screen` | 2 | More than one of ticket, from\_pane and screen |

### `venomx protocol`

List this build's verbs, events and capabilities by group, without a daemon; \`protocol get\` asks the running server

- Wire name: `protocol`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping

No parameters.

Result: object { tool: string (required), version: string (required), digest: string, caps: array of string (required), groups: array of object { name: string (required), verbs: array of string (required), events: array of string (required), public: array of string } (required) }

### `venomx protocol get`

List the server's verbs, events and capabilities by group, to feature-test by name

- Wire name: `protocol.get`
- MCP tool: `protocol_dget`
- Grant: `none`
- Exit status: standard error mapping

No parameters.

Result: object { tool: string (required), version: string (required), digest: string, caps: array of string (required), groups: array of object { name: string (required), verbs: array of string (required), events: array of string (required), public: array of string } (required) }

### `venomx recovery checkpoint`

Durably write a checkpoint of the session/workspace/split topology and pane states now (requires recovery.enabled).

- Wire name: `recovery.checkpoint`
- MCP tool: `recovery_dcheckpoint`
- Grant: `admin`
- Exit status: standard error mapping

No parameters.

Result: object { checkpoint: string (required), generation: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.checkpoint` | 2 | The checkpoint id is not valid |
| `not_found.checkpoint` | 3 | No such checkpoint |
| `denied.admin` | 4 | The caller is not an administrator of the server |
| `conflict.recovery_busy` | 5 | Another recovery operation is running; retry shortly |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.checkpoint_corrupt` | 5 | The checkpoint is damaged and cannot be read |
| `conflict.checkpoint_expired` | 5 | The checkpoint has expired |
| `unavailable.recovery_disabled` | 6 | Recovery is turned off (recovery.enabled) |
| `unavailable.recovery_io` | 6 | The recovery store could not be read or written |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.checkpoint_format` | 10 | The checkpoint was written in a format this server cannot read |
| `unsupported.checkpoint_size` | 10 | The checkpoint is larger than this server accepts |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |

### `venomx recovery forget`

Delete one checkpoint file (any status except unsafe), then sync the store.

- Wire name: `recovery.forget`
- MCP tool: `recovery_dforget`
- Grant: `admin`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--checkpoint` | string | yes |  | Checkpoint ID (c followed by a lowercase UUID v4) |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.checkpoint` | 2 | The checkpoint id is not valid |
| `not_found.checkpoint` | 3 | No such checkpoint |
| `denied.admin` | 4 | The caller is not an administrator of the server |
| `conflict.recovery_busy` | 5 | Another recovery operation is running; retry shortly |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.checkpoint_corrupt` | 5 | The checkpoint is damaged and cannot be read |
| `conflict.checkpoint_expired` | 5 | The checkpoint has expired |
| `unavailable.recovery_disabled` | 6 | Recovery is turned off (recovery.enabled) |
| `unavailable.recovery_io` | 6 | The recovery store could not be read or written |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.checkpoint_format` | 10 | The checkpoint was written in a format this server cannot read |
| `unsupported.checkpoint_size` | 10 | The checkpoint is larger than this server accepts |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |

### `venomx recovery inspect`

Counts of a valid checkpoint; returns no terminal content.

- Wire name: `recovery.inspect`
- MCP tool: `recovery_dinspect`
- Grant: `admin`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--checkpoint` | string | yes |  | Checkpoint ID (c followed by a lowercase UUID v4) |

Result: object { checkpoint: string (required), generation: integer [0..9007199254740991] (required), shutdown: string (one of: open, clean) (required), sessions: integer [0..9007199254740991] (required), workspaces: integer [0..9007199254740991] (required), panes: integer [0..9007199254740991] (required), text_panes: integer [0..9007199254740991] (required), expired_text_panes: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.checkpoint` | 2 | The checkpoint id is not valid |
| `not_found.checkpoint` | 3 | No such checkpoint |
| `denied.admin` | 4 | The caller is not an administrator of the server |
| `conflict.recovery_busy` | 5 | Another recovery operation is running; retry shortly |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.checkpoint_corrupt` | 5 | The checkpoint is damaged and cannot be read |
| `conflict.checkpoint_expired` | 5 | The checkpoint has expired |
| `unavailable.recovery_disabled` | 6 | Recovery is turned off (recovery.enabled) |
| `unavailable.recovery_io` | 6 | The recovery store could not be read or written |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.checkpoint_format` | 10 | The checkpoint was written in a format this server cannot read |
| `unsupported.checkpoint_size` | 10 | The checkpoint is larger than this server accepts |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |

### `venomx recovery list`

List this socket's checkpoints with their status; never reveals payload.

- Wire name: `recovery.list`
- MCP tool: `recovery_dlist`
- Grant: `admin`
- Exit status: standard error mapping

No parameters.

Result: object { checkpoints: array of object { checkpoint: string (required), status: string (one of: valid, corrupt, incompatible, expired, unsafe, future) (required), generation: integer [0..9007199254740991] } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.checkpoint` | 2 | The checkpoint id is not valid |
| `not_found.checkpoint` | 3 | No such checkpoint |
| `denied.admin` | 4 | The caller is not an administrator of the server |
| `conflict.recovery_busy` | 5 | Another recovery operation is running; retry shortly |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.checkpoint_corrupt` | 5 | The checkpoint is damaged and cannot be read |
| `conflict.checkpoint_expired` | 5 | The checkpoint has expired |
| `unavailable.recovery_disabled` | 6 | Recovery is turned off (recovery.enabled) |
| `unavailable.recovery_io` | 6 | The recovery store could not be read or written |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.checkpoint_format` | 10 | The checkpoint was written in a format this server cannot read |
| `unsupported.checkpoint_size` | 10 | The checkpoint is larger than this server accepts |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |

### `venomx recovery restore`

Restore a valid checkpoint into an empty server as exited archive panes with fresh IDs, then start every restore=relaunch pane again from its saved spawn spec, in place of its archive (panes maps it to the new pane). Signals no process; cleanup of old processes is unverified. A relaunch that fails to start ends the call with its error; the restored archives stay.

- Wire name: `recovery.restore`
- MCP tool: `recovery_drestore`
- Grant: `admin`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--checkpoint` | string | yes |  | Checkpoint ID (c followed by a lowercase UUID v4) |

Result: object { checkpoint: string (required), sessions: array of object { previous: string (required), current: string (required) } (required), workspaces: array of object { previous: string (required), current: string (required) } (required), panes: array of object { previous: string (required), current: string (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.checkpoint` | 2 | The checkpoint id is not valid |
| `not_found.checkpoint` | 3 | No such checkpoint |
| `denied.admin` | 4 | The caller is not an administrator of the server |
| `conflict.recovery_busy` | 5 | Another recovery operation is running; retry shortly |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.checkpoint_corrupt` | 5 | The checkpoint is damaged and cannot be read |
| `conflict.checkpoint_expired` | 5 | The checkpoint has expired |
| `unavailable.recovery_disabled` | 6 | Recovery is turned off (recovery.enabled) |
| `unavailable.recovery_io` | 6 | The recovery store could not be read or written |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.checkpoint_format` | 10 | The checkpoint was written in a format this server cannot read |
| `unsupported.checkpoint_size` | 10 | The checkpoint is larger than this server accepts |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |

### `venomx rule clear`

Remove a placement rule set with rule.set, in the caller's namespace. Needs write on rules:root (inside server:root).

- Wire name: `rule.clear`
- MCP tool: `rule_dclear`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Rule id \<namespace\>.\<name\>; the namespace must be the caller's (the owner principal may use any but venomx) |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.rule` | 2 | Bad id or rule field |
| `denied.write` | 4 | The caller cannot write rules:root |
| `denied.namespace` | 4 | The id is outside the caller's namespace; for the owner principal, it is in venomx.\* |
| `not_found.rule` | 3 | No placement rule has this id |
| `conflict.rule_limit` | 5 | 128 placement rules are set |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |

### `venomx rule list`

List the placement rules in match order: the config's (origin config, no id), then those set with rule.set (origin runtime).

- Wire name: `rule.list`
- MCP tool: `rule_dlist`
- Grant: `read`
- Exit status: standard error mapping

No parameters.

Result: object { rules: array of object { id: string, origin: string (one of: config, runtime) (required), revision: integer [0..9007199254740991], when: object { app: string, tags: array of object { key: string (required), value: string (required) } }, layer: string (one of: tile, float), float: string, workspace: string, screen: string, stashed: boolean, tags: array of object { key: string (required), value: string (required) }, on_exit: string (one of: keep, remove, keep\_failed) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read rules:root |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |

### `venomx rule set`

Add or replace a placement rule named \<namespace\>.\<name\> in the caller's namespace (the owner principal may use any but venomx.\*). It has the fields of a rule in config, with tag maps as \[{key,value}\], and is matched after the config's rules, so the user's rules win field by field. It lasts as long as the server and is written to checkpoints. Needs write on rules:root (inside server:root).

- Wire name: `rule.set`
- MCP tool: `rule_dset`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Rule id \<namespace\>.\<name\>; the namespace must be the caller's (the owner principal may use any but venomx) |
| `--when` | object { app: string, tags: array of object { key: string (required), value: string (required) } } | no |  | What the rule matches; empty matches every pane |
| `--layer` | string (one of: tile, float) | no |  | tile or float, for pane.open |
| `--float` | string | no |  | Float preset \<namespace\>.\<name\>; implies layer float, for pane.open |
| `--workspace` | string | no |  | Workspace number or name in the target session, created when missing, for pane.open |
| `--screen` | string | no |  | A screen's name or ID: the workspace it shows, for pane.open; beats workspace while that screen is connected and shows the target session, else ignored |
| `--stashed` | boolean | no |  | Start stashed, for pane.open |
| `--tags` | array of object { key: string (required), value: string (required) } | no |  | Tags added at every spawn, each unless the pane has the key; never owner |
| `--on-exit` | string (one of: keep, remove, keep\_failed) | no |  | The pane's on\_exit when the spawn gives none |

Result: object { id: string (required), revision: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.rule` | 2 | Bad id or rule field |
| `denied.write` | 4 | The caller cannot write rules:root |
| `denied.namespace` | 4 | The id is outside the caller's namespace; for the owner principal, it is in venomx.\* |
| `not_found.rule` | 3 | No placement rule has this id |
| `conflict.rule_limit` | 5 | 128 placement rules are set |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |

### `venomx run`

Start a process as the root of a new pane and return once it has been exec'd; its result comes only from the server's wait status. key makes retries safe (same key and parameters return the same run). argv runs directly with no shell; shell runs /bin/sh -c explicitly.

- Wire name: `run`
- MCP tool: `run`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--key` | string | yes |  | Idempotency key: a retry with the same key and parameters returns the same run instead of starting the command again |
| `--session` | string | no |  | Run in a new workspace of this session; give exactly one of session or pane |
| `--pane` | string | no |  | Run in a new pane split from this live pane; give exactly one of session or pane |
| `--axis` | string (one of: cols, rows) | no |  | Split axis; required with pane, not allowed with session |
| `--argv` | array of string | no |  | Program and arguments, executed directly with no shell; give exactly one of argv or shell |
| `--shell` | string | no |  | Command line run explicitly as /bin/sh -c; give exactly one of argv or shell |
| `--name` | string | no |  | Workspace name; only with session |
| `--cols` | integer [1..65535] | no | 80 | Pane columns |
| `--rows` | integer [1..65535] | no | 24 | Pane rows |
| `--deadline-ms` | integer [1..86400000] | no |  | Terminate the command this many milliseconds after it starts; default: no deadline |
| `--output-rows` | integer [0..1000] | no | 100 | Most rows of output kept in the result |
| `--output-bytes` | integer [0..262144] | no | 65536 | Most UTF-8 bytes of output lines kept in the result |
| `--source` | string | no |  | Fail unless the server's event source is this one (detects a server restart between retries) |
| `--grants` | array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } | no |  | grants |
| `--env` | array of object { name: string (required), value: string (required) } | no |  | Environment variables to set or replace in the new process, applied after env\_unset |
| `--env-unset` | array of string | no |  | Environment variable names to remove from the inherited environment |
| `--cwd-from` | string | no |  | Start in the working directory this pane's program reports (OSC 7, this host only), else, for a shell, its process's working directory, else the directory the pane started in, else the session's root tag, else the server's working directory; needs read on the pane; not with cwd |

Result: object { run: string (required), source: string (required), key: string (required), pane: string (required), workspace: string (required), session: string (required), principal: string (required), pid: integer [0..9007199254740991] (required), reused: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame; retry with output=false and read rows with pane capture-rows |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.command` | 2 | Neither or both of argv and shell, or a bad shell |
| `invalid_params.target` | 2 | Neither or both of session and pane, or axis/name misplaced or missing |
| `invalid_params.key` | 2 | key is not 1-128 bytes of \[A-Za-z0-9.\_:-\] |
| `not_found.run` | 3 | No such run; expired for IDs the server allocated and evicted |
| `conflict.run_key` | 5 | The key is bound to a run started with different parameters |
| `conflict.source` | 5 | The server's event source differs from the given one (the server restarted) |
| `unavailable.run_limit` | 6 | run.max\_active runs are not yet completed |
| `timeout.wait` | 7 | timeout\_ms passed before the run completed; the run is unaffected |

### `venomx run cancel`

Terminate a run's pane process group (signal, then SIGKILL after grace\_ms) and return the completed record. Destructive: once the first signal is sent it cannot be undone.

- Wire name: `run.cancel`
- MCP tool: `run_dcancel`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--run` | string | yes |  | Run ID |
| `--signal` | string (one of: SIGHUP, SIGTERM, SIGINT) | no | "SIGHUP" | First signal sent to each live pane's process group |
| `--grace-ms` | integer [0..30000] | no | 2000 | Milliseconds to wait after the first signal before sending SIGKILL |

Result: object { run: string (required), source: string (required), key: string (required), pane: string (required), workspace: string (required), session: string (required), principal: string (required), pid: integer [0..9007199254740991] (required), shell: boolean (required), state: string (one of: running, terminating, completed) (required), outcome: string (one of: succeeded, failed, signaled, terminated), exit_code: integer [0..255], signal: string, cause: string (one of: cancel, deadline, pane\_kill, removal, shutdown), status: integer [0..255], started_at: string (required), completed_at: string, duration_ms: integer [0..9007199254740991], output: object { buffer: string (required), epoch: integer [0..9007199254740991] (required), offset: integer [0..9007199254740991] (required), cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required), oldest: integer [0..9007199254740991] (required), start: integer [0..9007199254740991] (required), end: integer [0..9007199254740991] (required), complete: boolean (required), lines: array of string (required) } }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame; retry with output=false and read rows with pane capture-rows |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.command` | 2 | Neither or both of argv and shell, or a bad shell |
| `invalid_params.target` | 2 | Neither or both of session and pane, or axis/name misplaced or missing |
| `invalid_params.key` | 2 | key is not 1-128 bytes of \[A-Za-z0-9.\_:-\] |
| `not_found.run` | 3 | No such run; expired for IDs the server allocated and evicted |
| `conflict.run_key` | 5 | The key is bound to a run started with different parameters |
| `conflict.source` | 5 | The server's event source differs from the given one (the server restarted) |
| `unavailable.run_limit` | 6 | run.max\_active runs are not yet completed |
| `timeout.wait` | 7 | timeout\_ms passed before the run completed; the run is unaffected |

### `venomx run get`

Read a run record without waiting.

- Wire name: `run.get`
- MCP tool: `run_dget`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--run` | string | yes |  | Run ID |
| `--output` | boolean | no | true | Include the output tail of a completed run |

Result: object { run: string (required), source: string (required), key: string (required), pane: string (required), workspace: string (required), session: string (required), principal: string (required), pid: integer [0..9007199254740991] (required), shell: boolean (required), state: string (one of: running, terminating, completed) (required), outcome: string (one of: succeeded, failed, signaled, terminated), exit_code: integer [0..255], signal: string, cause: string (one of: cancel, deadline, pane\_kill, removal, shutdown), status: integer [0..255], started_at: string (required), completed_at: string, duration_ms: integer [0..9007199254740991], output: object { buffer: string (required), epoch: integer [0..9007199254740991] (required), offset: integer [0..9007199254740991] (required), cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required), oldest: integer [0..9007199254740991] (required), start: integer [0..9007199254740991] (required), end: integer [0..9007199254740991] (required), complete: boolean (required), lines: array of string (required) } }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame; retry with output=false and read rows with pane capture-rows |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.command` | 2 | Neither or both of argv and shell, or a bad shell |
| `invalid_params.target` | 2 | Neither or both of session and pane, or axis/name misplaced or missing |
| `invalid_params.key` | 2 | key is not 1-128 bytes of \[A-Za-z0-9.\_:-\] |
| `not_found.run` | 3 | No such run; expired for IDs the server allocated and evicted |
| `conflict.run_key` | 5 | The key is bound to a run started with different parameters |
| `conflict.source` | 5 | The server's event source differs from the given one (the server restarted) |
| `unavailable.run_limit` | 6 | run.max\_active runs are not yet completed |
| `timeout.wait` | 7 | timeout\_ms passed before the run completed; the run is unaffected |

### `venomx run list`

List retained run records in ID order, without output.

- Wire name: `run.list`
- MCP tool: `run_dlist`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--pane` | string | no |  | Only runs of this pane |
| `--key` | string | no |  | Only the caller's run with this key |
| `--after` | string | no |  | List runs after this run ID (the previous page's next) |
| `--limit` | integer [1..1024] | no | 256 | Most runs returned |

Result: object { source: string (required), runs: array of object { run: string (required), source: string (required), key: string (required), pane: string (required), workspace: string (required), session: string (required), principal: string (required), pid: integer [0..9007199254740991] (required), shell: boolean (required), state: string (one of: running, terminating, completed) (required), outcome: string (one of: succeeded, failed, signaled, terminated), exit_code: integer [0..255], signal: string, cause: string (one of: cancel, deadline, pane\_kill, removal, shutdown), status: integer [0..255], started_at: string (required), completed_at: string, duration_ms: integer [0..9007199254740991], output: object { buffer: string (required), epoch: integer [0..9007199254740991] (required), offset: integer [0..9007199254740991] (required), cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required), oldest: integer [0..9007199254740991] (required), start: integer [0..9007199254740991] (required), end: integer [0..9007199254740991] (required), complete: boolean (required), lines: array of string (required) } } (required), next: string }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame; retry with output=false and read rows with pane capture-rows |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.command` | 2 | Neither or both of argv and shell, or a bad shell |
| `invalid_params.target` | 2 | Neither or both of session and pane, or axis/name misplaced or missing |
| `invalid_params.key` | 2 | key is not 1-128 bytes of \[A-Za-z0-9.\_:-\] |
| `not_found.run` | 3 | No such run; expired for IDs the server allocated and evicted |
| `conflict.run_key` | 5 | The key is bound to a run started with different parameters |
| `conflict.source` | 5 | The server's event source differs from the given one (the server restarted) |
| `unavailable.run_limit` | 6 | run.max\_active runs are not yet completed |
| `timeout.wait` | 7 | timeout\_ms passed before the run completed; the run is unaffected |

### `venomx run wait`

Wait for a run to complete and return its outcome, exit code or signal and output tail. The CLI exits with the result's status. A wait blocks the tool call: use timeout\_ms of at most 60000 and loop on timeout.wait. A wait timeout, cancel or disconnect never stops the command.

- Wire name: `run.wait`
- MCP tool: `run_dwait`
- Grant: `read`
- Exit status: on success, `result.status`; errors use the standard mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--run` | string | yes |  | Run ID |
| `--timeout-ms` | integer [0..86400000] | no |  | Most milliseconds to wait; absent: no limit, 0: a non-blocking check |
| `--output` | boolean | no | true | Include the output tail of a completed run |

Result: object { run: string (required), source: string (required), key: string (required), pane: string (required), workspace: string (required), session: string (required), principal: string (required), pid: integer [0..9007199254740991] (required), shell: boolean (required), state: string (one of: running, terminating, completed) (required), outcome: string (one of: succeeded, failed, signaled, terminated) (required), exit_code: integer [0..255], signal: string, cause: string (one of: cancel, deadline, pane\_kill, removal, shutdown), status: integer [0..255] (required), started_at: string (required), completed_at: string (required), duration_ms: integer [0..9007199254740991] (required), output: object { buffer: string (required), epoch: integer [0..9007199254740991] (required), offset: integer [0..9007199254740991] (required), cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required), oldest: integer [0..9007199254740991] (required), start: integer [0..9007199254740991] (required), end: integer [0..9007199254740991] (required), complete: boolean (required), lines: array of string (required) } }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame; retry with output=false and read rows with pane capture-rows |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.command` | 2 | Neither or both of argv and shell, or a bad shell |
| `invalid_params.target` | 2 | Neither or both of session and pane, or axis/name misplaced or missing |
| `invalid_params.key` | 2 | key is not 1-128 bytes of \[A-Za-z0-9.\_:-\] |
| `not_found.run` | 3 | No such run; expired for IDs the server allocated and evicted |
| `conflict.run_key` | 5 | The key is bound to a run started with different parameters |
| `conflict.source` | 5 | The server's event source differs from the given one (the server restarted) |
| `unavailable.run_limit` | 6 | run.max\_active runs are not yet completed |
| `timeout.wait` | 7 | timeout\_ms passed before the run completed; the run is unaffected |

### `venomx screen focus`

Move a screen to a pane: the screen named by screen (an id or a name), the one that minted the ticket (spent), or every screen viewing from\_pane. It switches session and workspace as needed and focuses the pane. A pane on a workspace pinned to a screen of its session (screens.pins) moves that screen instead. With all, every other screen showing the session one of them shows moves to the pane's session too, each to the workspace its name showed there last unless another screen shows it or is landing on it. Needs read on the pane, and write on the screen (screen), or on from\_pane and every screen viewing it, and with all on every other screen that moves.

- Wire name: `screen.focus`
- MCP tool: `screen_dfocus`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--screen` | string | no |  | The screen's id or name; or give ticket or from\_pane |
| `--ticket` | string | no |  | Single-use screen ticket, valid 10 s, from a binding's {ticket} or a keys.invoked event; or give from\_pane |
| `--from-pane` | string | no |  | Instead of a ticket: the screens viewing this pane (e.g. $VENOMX\_PANE). Needs write on it and on each of those screens (their session or the server) |
| `--pane` | string | yes |  | The pane to focus; not stashed, not a popup |
| `--all` | boolean | no | false | Move every screen of the session the moved screens show, not only them |

Result: object { screen: string, screens: array of string, session: string (required), workspace: string, pane: string }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `not_found.viewer` | 3 | No screen is viewing the from\_pane pane |
| `denied.write` | 4 | The caller cannot write the from\_pane pane or a screen viewing it |
| `denied.read` | 4 | The caller cannot read the target |
| `not_found.pane` | 3 | No such pane |
| `not_found.session` | 3 | No such session |
| `conflict.stashed` | 5 | The pane is stashed; show it first |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.screen` | 2 | Give exactly one of screen, ticket or from\_pane |

### `venomx screen hello`

Name this connection's screen id (made on first use), the id screen.moved events carry. A screen calls it on connect so it can be moved before any ticket, even in a session with no workspace. popups: the global popups shown (true) or hidden (false) on the previous screen by popup.toggle or drawer.toggle since the move. Makes this connection a screen, which screen.size and screen.ticket need. The server remembers, per name, the session the screen showed last and its workspace in each session, also across restarts: the reply's workspace is the one the name showed last in this session. With start, the server picks the workspace the screen starts on and puts it there, so two screens joining at once never pick the same one: the one a taken-over screen showed, else its pinned default (made when missing), else the one its name showed last, else the lowest-numbered one no screen shows and not pinned to another screen, else a new empty one with the lowest free number. Needs the owner or a desktop (write on the server), and read on the session.

- Wire name: `screen.hello`
- MCP tool: `screen_dhello`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | no |  | The session the screen shows; omitted by a screen that shows one pane |
| `--name` | string | no |  | The screen's name; default: the lowest number (1, 2, ...) no connected screen has. A name a connected screen has is refused unless take |
| `--take` | boolean | no | false | Take the name over from the connected screen that has it, which is detached |
| `--recall` | boolean | no | false | Start in the session the name showed last: when that is another session, the reply names it and the screen reconnects there as after screen.switch |
| `--start` | boolean | no | false | Pick the workspace the screen starts on in the session and put it there, named in the reply's start. Nothing is picked when the session has no workspace; a new one is made only when the caller may write the session |
| `--previous` | string | no |  | The screen id this screen had before screen.switch or screen.focus moved it to another session: the new connection keeps that id if the move is under 5 s old, and starts on the workspace the move named |
| `--depth` | string (one of: none, 16, 256, truecolor) | no | "16" | The colour depth the screen paints in, which theme.get reports for it |

Result: object { screen: string (required), name: string (required), session: string, workspace: string, start: string, popups: array of object { pane: string (required), show: boolean (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.write` | 4 | The caller is neither the owner nor a desktop |
| `denied.read` | 4 | The caller cannot read the session |
| `not_found.session` | 3 | No such session |
| `invalid_params.name` | 2 | The name is empty, over 128 bytes, not UTF-8 or has control characters |
| `conflict.screen_name` | 5 | A connected screen has the name and take was not given |

### `venomx screen list`

List the connected screens the caller may read, in screen order (the names config screens.order gives first, then the order they connected): each screen's id, name, the session and workspace it shows (screen.workspace\_changed reports a change), its terminal size, its focused pane and whether its host terminal has focus (screen.focus\_changed reports a change), the pane it zooms (screen.zoom\_changed reports a change) and the key map it is in (screen.map\_changed reports a change). A screen's grants follow its session. Events report each screen coming and going; a screen moved by screen.switch keeps its id and fires screen.moved, not a detach.

- Wire name: `screen.list`
- MCP tool: `screen_dlist`
- Grant: `read`
- Exit status: standard error mapping

No parameters.

Result: object { screens: array of object { screen: string (required), name: string, session: string, workspace: string, cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required), pane: string, host_focused: boolean (required), zoom: string, map: string } (required) }

### `venomx screen run`

Run a screen action, named as the keys config names it (zoom, copy-mode, workspace-picker, pane-to-workspace), in a screen: the one named by screen (an id or a name), the one that minted the ticket (spent), or every screen viewing from\_pane. The screen runs it as if its key were pressed, on its focused pane; a popup with the focus hands it to the pane behind. Needs write on the screen (screen), or on from\_pane and every screen viewing it; a ticket needs no more.

- Wire name: `screen.run`
- MCP tool: `screen_drun`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--screen` | string | no |  | The screen's id or name; or give ticket or from\_pane |
| `--ticket` | string | no |  | Single-use screen ticket, valid 10 s, from a binding's {ticket} or a keys.invoked event; or give from\_pane |
| `--from-pane` | string | no |  | Instead of a ticket: the screens viewing this pane (e.g. $VENOMX\_PANE). Needs write on it and on each of those screens (their session or the server) |
| `--command` | string | yes |  | The action's name, as a key bind's do names it; not a verb |
| `--args` | string | no |  | The action's args as JSON object text, as a key bind's args |

Result: object { screens: array of string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `not_found.viewer` | 3 | No screen is viewing the from\_pane pane |
| `denied.write` | 4 | The caller cannot write the from\_pane pane or a screen viewing it |
| `denied.read` | 4 | The caller cannot read the target |
| `not_found.pane` | 3 | No such pane |
| `not_found.session` | 3 | No such session |
| `conflict.stashed` | 5 | The pane is stashed; show it first |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.screen` | 2 | Give exactly one of screen, ticket or from\_pane |
| `invalid_params.command` | 2 | Not an action of the screen: unknown, or a verb |
| `invalid_params.args` | 2 | args is not JSON object text |

### `venomx screen show`

Put a workspace of its session on a screen in place, with no reconnect: the screen named by screen (an id or a name), the one that minted the ticket (spent), or every screen viewing from\_pane. screen.workspace\_changed tells each screen that changes. A workspace is on one screen of its session (config screens.same\_workspace swap, the default): a screen that shows it already takes the workspace the target leaves, and of several screens viewing from\_pane one gets it (one showing it already, else the one whose host terminal has focus, else the latest active); with mirror every target shows it. A workspace pinned to a screen of its session (screens.pins) goes to that screen alone, and one pinned elsewhere is not swapped onto another: that screen goes to a workspace nobody shows. Screens use it for their own workspace switches too, so the server always knows what each screen shows. Needs read on the workspace (write on the session for a new one), and write on the screen (screen), or on from\_pane and every screen viewing it.

- Wire name: `screen.show`
- MCP tool: `screen_dshow`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--screen` | string | no |  | The screen's id or name; or give ticket or from\_pane |
| `--ticket` | string | no |  | Single-use screen ticket, valid 10 s, from a binding's {ticket} or a keys.invoked event; or give from\_pane |
| `--from-pane` | string | no |  | Instead of a ticket: the screens viewing this pane (e.g. $VENOMX\_PANE). Needs write on it and on each of those screens (their session or the server) |
| `--workspace` | string | yes |  | The workspace to show, in the screen's session: an id or a number; a number nobody uses makes an empty workspace |

Result: object { screens: array of string (required), session: string (required), workspace: string (required), number: integer [1..999] (required), created: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `not_found.viewer` | 3 | No screen is viewing the from\_pane pane |
| `denied.write` | 4 | The caller cannot write the from\_pane pane or a screen viewing it |
| `denied.read` | 4 | The caller cannot read the target |
| `not_found.pane` | 3 | No such pane |
| `not_found.session` | 3 | No such session |
| `conflict.stashed` | 5 | The pane is stashed; show it first |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.screen` | 2 | Give exactly one of screen, ticket or from\_pane |
| `not_found.workspace` | 3 | No such workspace, and not a number from 1 to 999 |
| `conflict.session` | 5 | The workspace is in another session than the screen shows, or the screen shows no session to number it in |
| `conflict.removing` | 5 | The session is being removed |

### `venomx screen size`

Report this screen's view: the workspace it shows, its terminal size, the workspace area it lays panes out in (the terminal less the status and key lines), its focused pane, whether its host terminal has focus, its colour scheme and depth, the pane it zooms and the key map it is in. workspace.get lists the screens showing a workspace with these sizes, and its area as the smallest of theirs; a changed focus fires screen.focus\_changed, a changed zoom screen.zoom\_changed, a changed map screen.map\_changed, a changed depth theme.changed with the screen. A screen that reports another workspace went there by itself: it swaps as screen.show does; a workspace pinned to another screen (screens.pins) goes to that screen instead, and this one is told to stay. A screen calls it whenever any of these changes. Screens only: the connection must have said screen.hello. Needs read on the workspace.

- Wire name: `screen.size`
- MCP tool: `screen_dsize`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--workspace` | string | yes |  | The workspace the screen shows |
| `--cols` | integer [0..65535] | yes |  | Terminal columns |
| `--rows` | integer [0..65535] | yes |  | Terminal rows |
| `--area-cols` | integer [0..65535] | yes |  | Workspace area columns |
| `--area-rows` | integer [0..65535] | yes |  | Workspace area rows |
| `--pane` | string | no |  | The focused pane; omitted when none |
| `--host-focused` | boolean | no | true | Whether the host terminal has focus |
| `--zoom` | string | no |  | The pane the screen zooms (shows alone over its workspace); omitted when none |
| `--map` | string | no |  | The key map the screen is in (keys.maps: resize, lock, the leader's main, ...); omitted when none |
| `--scheme` | string (one of: dark, light) | no |  | The host terminal's colour scheme, as it reports it (CSI ? 996 n, then CSI ? 997 ; n n on a change) or its background shows; omitted when unknown. With theme.mode auto the theme is theme.dark or theme.light as the latest report says |
| `--depth` | string (one of: none, 16, 256, truecolor) | no |  | The colour depth the screen paints in, which theme.get reports for it; the host's answers may raise it after screen.hello. Omitted: unchanged |
| `--was` | string | no |  | The workspace the screen last reported or was told it shows (screen.workspace\_changed). When the server has since put another one on it, the report was sent before the screen learnt of that: its workspace is ignored |

Result: object { screen: string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen` | 4 | The connection is not a screen: it has not said screen.hello |
| `denied.read` | 4 | The caller cannot read the workspace |
| `not_found.workspace` | 3 | No such workspace |

### `venomx screen switch`

Move a screen to another session: the screen named by screen (an id or a name), the one that minted the ticket (spent), or every screen viewing from\_pane. With all, every other screen showing the session one of them shows moves too, as the switch-session keys do. Each screen reconnects to the session and shows the workspace its name showed there last, unless another screen shows it; with workspace (an ID; its session is the one to show) the named screens land on that workspace, an empty one too, and the others moved by all go as before. Needs read on the session (and the workspace), and write on the screen (screen), on from\_pane and every screen viewing it (from\_pane), and with all on every other screen that moves.

- Wire name: `screen.switch`
- MCP tool: `screen_dswitch`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--screen` | string | no |  | The screen's id or name; or give ticket or from\_pane |
| `--ticket` | string | no |  | Single-use screen ticket, valid 10 s, from a binding's {ticket} or a keys.invoked event; or give from\_pane |
| `--from-pane` | string | no |  | Instead of a ticket: the screens viewing this pane (e.g. $VENOMX\_PANE). Needs write on it and on each of those screens (their session or the server) |
| `--session` | string | no |  | The session to show; or give workspace |
| `--workspace` | string | no |  | The workspace ID the named screens land on, in another session |
| `--all` | boolean | no | false | Move every screen of the session the moved screens show, not only them |

Result: object { screen: string, screens: array of string, session: string (required), workspace: string, pane: string }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.screen` | 3 | The ticket's screen has detached, no connected screen has the id or name, or none is connected |
| `not_found.viewer` | 3 | No screen is viewing the from\_pane pane |
| `denied.write` | 4 | The caller cannot write the from\_pane pane or a screen viewing it |
| `denied.read` | 4 | The caller cannot read the target |
| `not_found.pane` | 3 | No such pane |
| `not_found.session` | 3 | No such session |
| `conflict.stashed` | 5 | The pane is stashed; show it first |
| `conflict.layer` | 5 | The pane's layer does not allow this (split a float, place a popup, raise a tiled pane) |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.screen` | 2 | Give exactly one of screen, ticket or from\_pane |
| `invalid_params.session` | 2 | Give session or workspace |
| `not_found.workspace` | 3 | No such workspace |
| `conflict.session` | 5 | The workspace is in another session than session names, or a named screen shows its session already (screen.show moves it there) |

### `venomx screen ticket`

Screens only (the connection must have said screen.hello): mint a single-use popup ticket bound to this connection and session, valid 10 s. With table, only that key registration's registrant (and this screen) may spend it; with segment, only the setter of that status segment. Agents receive tickets through a human's key binding and never mint them.

- Wire name: `screen.ticket`
- MCP tool: `screen_dticket`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | session |
| `--workspace` | string | no |  | The workspace the screen shows (the popup's workspace for grants); default: the session's lowest workspace |
| `--table` | string | no |  | The key registration whose bind the ticket is for; omitted for config and built-in binds |
| `--segment` | string | no |  | The status segment whose click target the ticket is for; a segment set with status.set binds the ticket to its setter. At most one of table or segment |

Result: object { ticket: string (required), screen: string (required), session: string (required), workspace: string (required), ttl_ms: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.screen` | 4 | The connection is not a screen: it has not said screen.hello |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace in the session, or the session has none |
| `denied.read` | 4 | The caller cannot read the session |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `unavailable.entropy` | 6 | No entropy for the ticket |
| `not_found.keys` | 3 | No key registration has the table's name |
| `not_found.segment` | 3 | No status segment has the segment's id |
| `invalid_params.segment` | 2 | Both table and segment were given |

### `venomx serve`

Start the daemon

- Wire name: `serve`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--lifetime` | string (one of: persistent, on-demand) | no | "persistent" | Server lifetime policy |
| `--origin` | string (one of: serve, interactive, session\_create) | no | "serve" | Who started the server, set by the launcher; reported by doctor only, never grants anything |
| `--config` | string | no |  | Config file to use instead of VENOMX\_CONFIG or $XDG\_CONFIG\_HOME/venomx/config.json. A file that does not exist means the default settings; changing a setting creates it |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.startup_config` | 2 | Invalid startup configuration |
| `denied.startup_context` | 4 | Managed context cannot bootstrap owner authority |
| `unavailable.startup_failed` | 6 | Daemon launch or initialization failed |
| `unavailable.startup_deadline` | 6 | Daemon did not become ready within the startup budget |
| `unavailable.startup_result` | 6 | Mutation outcome is unknown; inspect state before retrying |

### `venomx server get`

Say which server this is: its name, socket, config file and how many sessions it has. Needs no grant.

- Wire name: `server.get`
- MCP tool: `server_dget`
- Grant: `none`
- Exit status: standard error mapping

No parameters.

Result: object { name: string, socket: string (required), config: string (required), config_exists: boolean (required), sessions: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx server list`

List the running servers: the default one and those started with --server \<name\>. A server on a --socket outside the runtime directory is not listed.

- Wire name: `server.list`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping

No parameters.

Result: object { servers: array of object { name: string (required), socket: string (required), sessions: integer, config: string } (required) }

### `venomx server stop`

Stop the server: tell every screen to detach (server.stopping), end every pane, write a final checkpoint (with recovery.enabled) and exit 0. Answers before it stops. Needs admin.

- Wire name: `server.stop`
- MCP tool: `server_dstop`
- Grant: `admin`
- Exit status: standard error mapping

No parameters.

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `denied.admin` | 4 | The caller is not an administrator of the server |
| `unavailable.shutdown` | 6 | The server is stopping |

### `venomx session create`

Create an empty session (no workspace or shell). It stays when its last pane goes, unless on\_empty=remove: then it is removed once its last pane goes (or, holding no pane, its last workspace). Startup policy (local CLI only): with daemon.startup="on-demand" persisted in config, an ordinary CLI call with VENOMX\_TOKEN=@owner outside any venomx pane and below no manager's marker may start a missing server as \`serve --lifetime on-demand\` on the selected socket, wait for readiness within daemon.startup\_timeout\_ms, then send this request once. MCP, wire requests and every other command never start a server. A lost reply is an unknown outcome (unavailable.startup\_result): inspect state, never blindly retry.

- Wire name: `session.create`
- MCP tool: `session_dcreate`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--name` | string | no | "" | Display name (at most 128 UTF-8 bytes) |
| `--on-empty` | string (one of: keep, remove) | no | "keep" | What happens when its last pane goes (an on\_exit cascade or removing it) or, holding no pane, its last workspace (workspace.remove): keep the session with one empty workspace (default) or remove it, as tmux does |

Result: object { session: string (required), name: string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.startup_config` | 2 | Invalid startup configuration |
| `denied.startup_context` | 4 | Managed context cannot bootstrap owner authority |
| `unavailable.startup_failed` | 6 | Daemon launch or initialization failed |
| `unavailable.startup_deadline` | 6 | Daemon did not become ready within the startup budget |
| `unavailable.startup_result` | 6 | Mutation outcome is unknown; inspect state before retrying |

### `venomx session env`

Set or remove a session's variables: environment variables every pane started in the session later gets, on top of the server's environment and before the start call's own env\_unset and env, which win. Panes already running keep their environment. The values are written to disk in checkpoints (mode 0600) with the session and come back on restore, so secrets don't belong here: names ending in \_TOKEN or \_PRINCIPAL and token-shaped values are refused. Names that load or run code (LD\_\*, DYLD\_\*, PATH, BASH\_ENV, ENV, PROMPT\_COMMAND, SHELLOPTS, BASHOPTS, ZDOTDIR, BASH\_FUNC\_\*, NODE\_OPTIONS, PYTHONPATH, PYTHONSTARTUP, PYTHONHOME, PERL5OPT, PERL5LIB, RUBYOPT, RUBYLIB, GIT\_SSH, GIT\_SSH\_COMMAND, GIT\_CONFIG\*, GIT\_EXEC\_PATH, GIT\_DIR, GIT\_ASKPASS, SSH\_ASKPASS, SUDO\_ASKPASS) are refused as reserved; unsetting them is allowed. Only names are ever shown. Needs write and spawn on the session.

- Wire name: `session.env`
- MCP tool: `session_denv`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | session |
| `--env` | array of object { name: string (required), value: string (required) } | no |  | Variables to set or replace, as \[{name,value}\]; a session holds at most 64, of at most 262144 bytes in all (name + value + 2 each) |
| `--env-unset` | array of string | no |  | Variable names to remove (applied before env) |

Result: object { session: string (required), env_names: array of string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.env` | 2 | An env or env\_unset entry is invalid (syntax, size, NUL, count, duplicate, reserved, a name a session may not set, or credential-looking), or the session would hold too many variables or bytes; data names its path, never its value |

### `venomx session get`

Read a session: its name, tags, the names of its variables, attention roll-up and workspaces.

- Wire name: `session.get`
- MCP tool: `session_dget`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | session |

Result: object { session: string (required), name: string (required), tags: array of object { key: string (required), value: string (required) } (required), env_names: array of string (required), attention: object { urgent: integer [0..9007199254740991] (required), warn: integer [0..9007199254740991] (required), info: integer [0..9007199254740991] (required) } (required), workspaces: array of object { workspace: string (required), name: string (required), number: integer [1..999] (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx session list`

List sessions with their tags and attention roll-up (live panes counted by level, floats included).

- Wire name: `session.list`
- MCP tool: `session_dlist`
- Grant: `read`
- Exit status: standard error mapping

No parameters.

Result: object { sessions: array of object { session: string (required), name: string (required), tags: array of object { key: string (required), value: string (required) } (required), attention: object { urgent: integer [0..9007199254740991] (required), warn: integer [0..9007199254740991] (required), info: integer [0..9007199254740991] (required) } (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx session remove`

Remove a session; with recursive=true terminate every live pane in it and remove all its workspaces. Destructive: once the first signal is sent it cannot be undone.

- Wire name: `session.remove`
- MCP tool: `session_dremove`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | session |
| `--recursive` | boolean | no | false | Terminate every live pane and remove all children (destructive); signal and grace\_ms apply only when true |
| `--signal` | string (one of: SIGHUP, SIGTERM, SIGINT) | no | "SIGHUP" | First signal sent to each live pane's process group |
| `--grace-ms` | integer [0..30000] | no | 2000 | Milliseconds to wait after the first signal before sending SIGKILL |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx session rename`

Rename a session.

- Wire name: `session.rename`
- MCP tool: `session_drename`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | session |
| `--name` | string | yes |  | New display name (at most 128 UTF-8 bytes) |

Result: object { session: string (required), name: string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx session tag`

Set or remove a session's tags, by the pane tag rules (owner is reserved). Needs write on the session.

- Wire name: `session.tag`
- MCP tool: `session_dtag`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | session |
| `--set` | array of object { key: string (required), value: string (required) } | no |  | Tags to add or replace, as \[{key,value}\] |
| `--unset` | array of string | no |  | Tag keys to remove (applied before set) |

Result: object { session: string (required), tags: array of object { key: string (required), value: string (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |

### `venomx settings`

Settings: a small full-screen program for a popup (the built-in mod+, bind opens it in a global popup with the venomx.settings float preset, admin on config:root, which config set needs, and read on keys:root, which keys list needs). It lists every key of config schema, grouped in sections (tab steps through them), with its value and where the value comes from (user or default). space toggles a switch, h and l step through choices, enter edits a number or text in place (or, for a key, takes the next key pressed), and enter on a list or map opens its entries (enter edits one as JSON, a adds, x deletes); the keys maps also list the built-in and registered binds keys list reports, and a registered one cannot be edited there. u puts a key back to its default. / filters every section by name and description. Each change is written with config set and applied with config reload; a key that only applies when the server restarts says so, and a value config set refuses shows its reason under the key, with nothing saved. esc closes. It uses public verbs only, so another program can replace it.

- Wire name: `settings`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping
- Interactive: needs a terminal on stdin and stdout

No parameters.

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the config (read on config:root) |

### `venomx shell init`

Print the shell integration snippet for zsh, bash or fish: inside a venomx pane it sends OSC 133 marks with the command line, so the status line shows \`ping google.com\` rather than the shell. Without --json it prints only the script. Load it from your rc file with \`eval "$(venomx shell init --shell=zsh)"\` (or bash), or \`venomx shell init --shell=fish \| source\`. Outside a venomx pane, and on a second load, the snippet does nothing. Needs no server.

- Wire name: `shell.init`
- MCP tool: none (local command)
- Grant: `none`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--shell` | string (one of: zsh, bash, fish) | yes |  | Which shell's snippet |

Result: object { shell: string (required), script: string (required) }

### `venomx skill`

Print the generated SKILL.md for agents

- Wire name: `skill`
- MCP tool: `skill`
- Grant: `read`
- Exit status: standard error mapping

No parameters.

Result: object { content: string (required) }

### `venomx skill install`

Install the generated SKILL.md for an agent on the daemon's host

- Wire name: `skill.install`
- MCP tool: `skill_dinstall`
- Grant: `files`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--target` | string (one of: claude-code, codex, opencode) | yes |  | Skill consumer |
| `--directory` | string | no |  | Absolute skill root overriding the target's default |
| `--replace` | boolean | no | false | Atomically replace a different existing SKILL.md |

Result: object { target: string (required), path: string (required), changed: boolean (required) }

| Error | Exit | Meaning |
|---|---|---|
| `conflict.skill_exists` | 5 | A different SKILL.md exists and replace is false |
| `failed.skill_write` | 1 | The skill file could not be written |
| `invalid_params.skill_directory` | 2 | No usable skill root: HOME is unavailable, the path is not absolute, or it traverses a symlink |

### `venomx status clear`

Remove a status segment of the caller's namespace.

- Wire name: `status.clear`
- MCP tool: `status_dclear`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Segment ID \<namespace\>.\<name\>; the namespace must be the caller's (venomx.\* is reserved) |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.segment` | 2 | Bad id, text (at most 256 bytes, no control characters; at most 8 cells for a pane's tray item), style, when, group (only tray with pane), icon, click or on\_click (only with pane) |
| `denied.namespace` | 4 | The id is outside the caller's namespace, or venomx.\* |
| `denied.tray_item` | 4 | A pane owns one tray item (reason count, id the one it has) and its click focuses the pane or tells the owner (reason click); more needs a session or server scope |
| `conflict.segment_limit` | 5 | More than 32 segments for one namespace, or 128 in total |
| `not_found.session` | 3 | The scope names no session |
| `not_found.pane` | 3 | pane names no pane, or one whose program has exited |
| `not_found.segment` | 3 | No segment has this id |

### `venomx status click`

Click a status segment or tray item as a screen, the keyboard path to a click: the ticket's screen, every screen viewing from\_pane, the one screen names, else the caller's own. Readers of the segment get status.clicked with the screen. The screen runs the segment's click target; a pane's tray item focuses its pane there (on\_click focus) or only tells its owner (on\_click event). Needs read on the segment.

- Wire name: `status.click`
- MCP tool: `status_dclick`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Segment ID |
| `--ticket` | string | no |  | A screen ticket ({ticket}, spent): click as that screen instead of the caller's |
| `--from-pane` | string | no |  | Instead of a ticket: click as every screen viewing this pane (a popup passes its own). Needs write on it and on each of those screens |
| `--screen` | string | no |  | Instead of a ticket: click as this screen (an id or a name); needs write on it |

Result: object { id: string (required), screen: string (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `not_found.segment` | 3 | No segment has this id |
| `not_found.pane` | 3 | from\_pane, or the item's pane, names no pane |
| `not_found.screen` | 3 | The caller is no screen and named none, screen names no connected screen, or the ticket's screen has detached |
| `not_found.viewer` | 3 | No screen is viewing the from\_pane pane |
| `invalid_params.screen` | 2 | More than one of ticket, from\_pane and screen |
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |

### `venomx status list`

List the status segments the caller can read.

- Wire name: `status.list`
- MCP tool: `status_dlist`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--scope` | string | no |  | Only segments of this scope (server or a session ID) |

Result: object { segments: array of object { id: string (required), text: string (required), side: string (one of: left, center, right) (required), priority: integer [0..100] (required), style: string (required), when: array of object { key: string (required), value: string (required) } (required), scope: string (required), ttl_ms: integer [1000..86400000], bind: string (one of: connection, daemon) (required), revision: integer [0..9007199254740991] (required), group: string, icon: string, click: object { do: string, args: string, exec: array of string, label: string }, pane: string, on_click: string (one of: focus, event) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.segment` | 2 | Bad id, text (at most 256 bytes, no control characters; at most 8 cells for a pane's tray item), style, when, group (only tray with pane), icon, click or on\_click (only with pane) |
| `denied.namespace` | 4 | The id is outside the caller's namespace, or venomx.\* |
| `denied.tray_item` | 4 | A pane owns one tray item (reason count, id the one it has) and its click focuses the pane or tells the owner (reason click); more needs a session or server scope |
| `conflict.segment_limit` | 5 | More than 32 segments for one namespace, or 128 in total |
| `not_found.session` | 3 | The scope names no session |
| `not_found.pane` | 3 | pane names no pane, or one whose program has exited |
| `not_found.segment` | 3 | No segment has this id |

### `venomx status rule clear`

Remove a status rule of the caller's namespace and its segment.

- Wire name: `status.rule.clear`
- MCP tool: `status_drule_dclear`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Segment ID \<namespace\>.\<name\>; the namespace must be the caller's (venomx.\* is reserved) |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.segment` | 2 | Bad id, style, when, group, icon or click |
| `invalid_params.rule` | 2 | Bad on, match or clear\_on, or neither ttl\_ms nor clear\_on |
| `invalid_params.template` | 2 | The format has an unknown variable, a bad spec or unbalanced brackets |
| `denied.namespace` | 4 | The id is outside the caller's namespace, or venomx.\* |
| `conflict.rule_limit` | 5 | More than 32 rules for one namespace, or 128 in total |
| `conflict.config_rule` | 5 | The id is a rule from the config files, which only config changes |
| `not_found.session` | 3 | The scope names no session |
| `not_found.rule` | 3 | No rule has this id |

### `venomx status rule list`

List the status rules the caller can read.

- Wire name: `status.rule.list`
- MCP tool: `status_drule_dlist`
- Grant: `read`
- Exit status: standard error mapping

No parameters.

Result: object { rules: array of object { id: string (required), on: array of string (required), match: array of object { key: string (required), op: string (one of: eq, ne, prefix) (required), value: string (required) } (required), clear_on: array of string (required), format: string (required), ttl_ms: integer [1000..86400000], side: string (one of: left, center, right) (required), priority: integer [0..100] (required), style: string (required), when: array of object { key: string (required), value: string (required) } (required), scope: string (required), bind: string (one of: connection, daemon) (required), group: string, icon: string, click: object { do: string, args: string, exec: array of string, label: string }, revision: integer [0..9007199254740991] (required), origin: string (one of: config, runtime) (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.segment` | 2 | Bad id, style, when, group, icon or click |
| `invalid_params.rule` | 2 | Bad on, match or clear\_on, or neither ttl\_ms nor clear\_on |
| `invalid_params.template` | 2 | The format has an unknown variable, a bad spec or unbalanced brackets |
| `denied.namespace` | 4 | The id is outside the caller's namespace, or venomx.\* |
| `conflict.rule_limit` | 5 | More than 32 rules for one namespace, or 128 in total |
| `conflict.config_rule` | 5 | The id is a rule from the config files, which only config changes |
| `not_found.session` | 3 | The scope names no session |
| `not_found.rule` | 3 | No rule has this id |

### `venomx status rule set`

Turn events into a status segment. The rule sees only events the caller can read, and its segment needs write on the scope (status:root, inside server:root, for server and event).

- Wire name: `status.rule.set`
- MCP tool: `status_drule_dset`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Segment ID \<namespace\>.\<name\>; the namespace must be the caller's (venomx.\* is reserved) |
| `--on` | array of string | yes |  | Event types (or type.\* selectors) that fire the rule, 1-8 |
| `--match` | array of object { key: string (required), op: string (one of: eq, ne, prefix) (required), value: string (required) } | no |  | Conditions that must all hold, 0-8: \[{key,op,value}\] on a top-level data field (or type, resource); op is eq, ne or prefix |
| `--clear-on` | array of string | no |  | Event types that clear the segment, for the resource that last fired it, 0-8 |
| `--format` | string | yes |  | Status template rendered on each firing; variables event.type, event.resource, event.\<field\>, host, user, clock |
| `--ttl-ms` | integer [1000..86400000] | no |  | Clear the segment this long after the last firing; a rule needs ttl\_ms, clear\_on or both |
| `--side` | string (one of: left, center, right) | no | "right" | Status line side |
| `--priority` | integer [0..100] | no | 50 | Higher stays longer when space is short |
| `--style` | string | no | "" | Theme colour name: a role (ok, warn, danger, info, muted, accent, ...), a hue (orange, ...) or #rrggbb; at most 32 bytes. Empty, or a name the theme doesn't know, is the bar's own text |
| `--when` | array of object { key: string (required), value: string (required) } | no |  | Show only while the screen's focused pane has all these tags |
| `--scope` | string | no | "server" | server, event (the session of the event's resource, else server) or a session ID |
| `--bind` | string (one of: connection, daemon) | no | "connection" | connection: the rule and its segment go when the setting connection closes; daemon: kept until cleared |
| `--group` | string | no |  | Draw inside this group's segment (the tray is tray) instead of on its own |
| `--icon` | string | no |  | What a group draws for it, at most 2 cells; the text when absent |
| `--click` | object { do: string, args: string, exec: array of string, label: string } | no |  | Key bind target a left click runs as the clicking screen: do (with args) or exec, and a label |

Result: object { id: string (required), revision: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.segment` | 2 | Bad id, style, when, group, icon or click |
| `invalid_params.rule` | 2 | Bad on, match or clear\_on, or neither ttl\_ms nor clear\_on |
| `invalid_params.template` | 2 | The format has an unknown variable, a bad spec or unbalanced brackets |
| `denied.namespace` | 4 | The id is outside the caller's namespace, or venomx.\* |
| `conflict.rule_limit` | 5 | More than 32 rules for one namespace, or 128 in total |
| `conflict.config_rule` | 5 | The id is a rule from the config files, which only config changes |
| `not_found.session` | 3 | The scope names no session |
| `not_found.rule` | 3 | No rule has this id |

### `venomx status set`

Publish or replace a status segment shown in every screen's status line. Needs write on the scope (status:root, inside server:root, for server). With pane it is that pane's one tray item, and needs write on the pane alone.

- Wire name: `status.set`
- MCP tool: `status_dset`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--id` | string | yes |  | Segment ID \<namespace\>.\<name\>; the namespace must be the caller's (venomx.\* is reserved) |
| `--text` | string | yes |  | Text shown verbatim (at most 256 bytes, no control characters); screens truncate |
| `--side` | string (one of: left, center, right) | no | "right" | Status line side |
| `--priority` | integer [0..100] | no | 50 | Higher stays longer when space is short |
| `--style` | string | no | "" | Theme colour name: a role (ok, warn, danger, info, muted, accent, ...), a hue (orange, ...) or #rrggbb; at most 32 bytes. Empty, or a name the theme doesn't know, is the bar's own text |
| `--when` | array of object { key: string (required), value: string (required) } | no |  | Show only while the screen's focused pane has all these tags |
| `--scope` | string | no | "server" | server, or a session ID to show only on screens of that session; ignored with pane |
| `--ttl-ms` | integer [1000..86400000] | no |  | Remove the segment after this many milliseconds |
| `--bind` | string (one of: connection, daemon) | no |  | connection: removed when the setting connection closes; daemon: kept until cleared or ttl\_ms. Default: daemon with ttl\_ms or pane, else connection |
| `--group` | string | no |  | Draw inside this group's segment (the tray is tray) instead of on its own |
| `--icon` | string | no |  | What a group draws for it, at most 2 cells; the text when absent |
| `--click` | object { do: string, args: string, exec: array of string, label: string } | no |  | Key bind target a left click runs as the clicking screen: do (with args) or exec, and a label |
| `--pane` | string | no |  | Make it this pane's tray item: in the tray on screens of the pane's session, removed with the pane, and needing write on the pane only. One per pane, text of at most 8 cells, no click target |
| `--on-click` | string (one of: focus, event) | no |  | With pane: a click focuses the pane on the clicking screen (focus, the default) or only sends the owner status.clicked (event) |

Result: object { id: string (required), revision: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply exceeds max\_frame |
| `invalid_params.segment` | 2 | Bad id, text (at most 256 bytes, no control characters; at most 8 cells for a pane's tray item), style, when, group (only tray with pane), icon, click or on\_click (only with pane) |
| `denied.namespace` | 4 | The id is outside the caller's namespace, or venomx.\* |
| `denied.tray_item` | 4 | A pane owns one tray item (reason count, id the one it has) and its click focuses the pane or tells the owner (reason click); more needs a session or server scope |
| `conflict.segment_limit` | 5 | More than 32 segments for one namespace, or 128 in total |
| `not_found.session` | 3 | The scope names no session |
| `not_found.pane` | 3 | pane names no pane, or one whose program has exited |
| `not_found.segment` | 3 | No segment has this id |

### `venomx theme get`

Read the active theme as one screen paints it: its name, kind (dark or light), the screen's colour depth, the signal colour of the screen's session, transparent (the theme.transparent config key: the screen leaves the ground, roles.bg and roles.bg\_pane, to the host terminal), every role and hue, and the 16 ANSI colours, all as #rrggbb, and the chrome object: the default signal (the theme.signal config key) and the theme's float\_border (rounded or single) and focus\_border (heavy or light). The screen is the ticket's, the most recently active one viewing from\_pane, the one named by screen, else the caller's own, else the one whose host terminal has focus, else the most recently active. With no screen, also when no screen shows from\_pane, it answers with the server's theme: no screen or depth, and source is server (screen otherwise). theme.changed fires when the theme or a theme setting changes, or with screen when that screen's depth changes, and every subscriber gets it, every pane included. Needs no grant; from\_pane needs read on that pane.

- Wire name: `theme.get`
- MCP tool: `theme_dget`
- Grant: `none`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--ticket` | string | no |  | A screen ticket ({screen\_ticket}): that screen; the ticket is not spent |
| `--from-pane` | string | no |  | The screen that last acted among those viewing this pane (e.g. $VENOMX\_PANE); with none, the server's theme and the pane's session's signal |
| `--screen` | string | no |  | A screen ID or name |

Result: object { name: string (required), kind: string (one of: dark, light) (required), screen: string, depth: string (one of: none, 16, 256, truecolor), source: string (one of: screen, server) (required), signal: string (required), transparent: boolean (required), roles: object { bg: string (required), bg_pane: string (required), bg_raised: string (required), bg_bar: string (required), selection: string (required), border: string (required), border_strong: string (required), fg: string (required), fg_dim: string (required), muted: string (required), faint: string (required), accent: string (required), on_accent: string (required), ok: string (required), warn: string (required), danger: string (required), info: string (required), cursor: string (required) } (required), hues: object { red: string (required), orange: string (required), yellow: string (required), green: string (required), cyan: string (required), blue: string (required), purple: string (required) } (required), ansi: array of string (required), chrome: object { signal: string (required), float_border: string (one of: rounded, single) (required), focus_border: string (one of: heavy, light) (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.screen` | 2 | More than one of ticket, from\_pane and screen |
| `denied.screen_ticket` | 4 | No valid screen ticket: unknown, spent, expired, minted for another screen, held by a bind's registrant, or already passed on |
| `not_found.pane` | 3 | No such pane |
| `not_found.screen` | 3 | No such screen |

### `venomx theme list`

List the themes there are, built-in ones first, then the user theme files (themes/\<name\>.json in the venomx config directory) by name, each with its kind, and name the active one. A user file that does not load has no kind and says why in error. Needs no grant.

- Wire name: `theme.list`
- MCP tool: `theme_dlist`
- Grant: `none`
- Exit status: standard error mapping

No parameters.

Result: object { current: string (required), themes: array of object { name: string (required), kind: string (one of: dark, light), source: string (one of: builtin, user) (required), error: string } (required) }

### `venomx whoami`

Show the caller and its issued grants (what an unknown caller may do depends on the server's grant policy; denied.\* exits 4)

- Wire name: `whoami`
- MCP tool: `whoami`
- Grant: `none`
- Exit status: standard error mapping

No parameters.

Result: object { principal: string (required), kind: string (required), parent: string or null, grants: array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } (required), expires: string or null, pane: string, label: string, namespace: string (required), capped_by: array of string, restored: boolean }

### `venomx workspace apply`

Build a workspace from a split tree in one call. tree is a node: a split {axis: cols\|rows, ratio?, children: \[first, second\]} or a leaf {argv, program?, cwd?, env?, env\_unset?, tags?, on\_exit?, stash?, restore?}; ratio is the first child's share in 1/10000. With session it creates a new workspace; with workspace it fills a workspace holding one tiled pane, which the tree names as its first leaf {pane: id}. Leaves run directly (no shell) like pane.split, at cols x rows until a screen resizes them; stash=true leaves start hidden with their slot kept for pane.show. The result lists every leaf's pane in leaf order with its path (child indexes joined by dots). A leaf that fails to start ends the call with its error and leaves the panes already made.

- Wire name: `workspace.apply`
- MCP tool: `workspace_dapply`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | no |  | Create a new workspace in this session; give exactly one of session or workspace |
| `--workspace` | string | no |  | Fill this workspace, which holds one tiled pane; give exactly one of session or workspace |
| `--name` | string | no | "" | Display name (at most 128 UTF-8 bytes) |
| `--cols` | integer | no | 80 | Initial columns |
| `--rows` | integer | no | 24 | Initial rows |
| `--tree` | object { argv: array of string, pane: string, program: string, cwd: string, env: array of object { name: string (required), value: string (required) }, env_unset: array of string, tags: array of object { key: string (required), value: string (required) }, on_exit: string (one of: keep, remove, keep\_failed), stash: boolean, restore: string (one of: archive, relaunch), restore_env: array of string, axis: string (one of: cols, rows), ratio: integer [1..9999], children: array of object { argv: array of string, pane: string, program: string, cwd: string, env: array of object { name: string (required), value: string (required) }, env_unset: array of string, tags: array of object { key: string (required), value: string (required) }, on_exit: string (one of: keep, remove, keep\_failed), stash: boolean, restore: string (one of: archive, relaunch), restore_env: array of string, axis: string (one of: cols, rows), ratio: integer [1..9999], children: array of object { argv: array of string, pane: string, program: string, cwd: string, env: array of object { name: string (required), value: string (required) }, env_unset: array of string, tags: array of object { key: string (required), value: string (required) }, on_exit: string (one of: keep, remove, keep\_failed), stash: boolean, restore: string (one of: archive, relaunch), restore_env: array of string, axis: string (one of: cols, rows), ratio: integer [1..9999], children: array of object { argv: array of string, pane: string, program: string, cwd: string, env: array of object { name: string (required), value: string (required) }, env_unset: array of string, tags: array of object { key: string (required), value: string (required) }, on_exit: string (one of: keep, remove, keep\_failed), stash: boolean, restore: string (one of: archive, relaunch), restore_env: array of string, axis: string (one of: cols, rows), ratio: integer [1..9999], children: array of object { argv: array of string, pane: string, program: string, cwd: string, env: array of object { name: string (required), value: string (required) }, env_unset: array of string, tags: array of object { key: string (required), value: string (required) }, on_exit: string (one of: keep, remove, keep\_failed), stash: boolean, restore: string (one of: archive, relaunch), restore_env: array of string, axis: string (one of: cols, rows), ratio: integer [1..9999], children: array of object { argv: array of string, pane: string, program: string, cwd: string, env: array of object { name: string (required), value: string (required) }, env_unset: array of string, tags: array of object { key: string (required), value: string (required) }, on_exit: string (one of: keep, remove, keep\_failed), stash: boolean, restore: string (one of: archive, relaunch), restore_env: array of string } } } } } } | yes |  | The layout: nested splits and leaves, at most 5 splits deep and 32 leaves |

Result: object { workspace: string (required), session: string (required), panes: array of object { path: string (required), pane: string (required), stashed: boolean } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |
| `invalid_params.tree` | 2 | A tree node is malformed; data.path names it (child indexes joined by dots, empty for the root) |
| `invalid_params.target` | 2 | Neither or both of session and workspace |

### `venomx workspace create`

Create a workspace, numbered with the session's lowest free number unless number is given. With argv it runs argv directly (no shell): cwd must be absolute; env applies after env\_unset on the server's environment; the executable is found on the child's final PATH; VENOMX\_\* is reserved; on\_exit=remove removes the pane when its process exits. Without argv the workspace starts empty, and it is removed once a screen that showed it shows another workspace while it is still empty; one no screen has shown stays until workspace.remove.

- Wire name: `workspace.create`
- MCP tool: `workspace_dcreate`
- Grant: `spawn`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | yes |  | session |
| `--name` | string | no | "" | Display name (at most 128 UTF-8 bytes) |
| `--number` | integer [1..999] | no |  | The workspace number (1-999); default: the session's lowest free one. Without argv a workspace with this number is the answer when there is one; with argv the program fills it while it has no tiled pane |
| `--argv` | array of string | no |  | argv |
| `--cols` | integer | no | 80 | Initial columns |
| `--rows` | integer | no | 24 | Initial rows |
| `--grants` | array of object { right: string (one of: none, read, write, respond, files, spawn, admin) (required), scope: string (required) } | no |  | grants |
| `--cwd` | string | no |  | Absolute working directory for the new process; default: the session's root tag when it names an existing directory, else the server's working directory |
| `--env` | array of object { name: string (required), value: string (required) } | no |  | Environment variables to set or replace in the new process, applied after env\_unset |
| `--env-unset` | array of string | no |  | Environment variable names to remove from the inherited environment |
| `--cwd-from` | string | no |  | Start in the working directory this pane's program reports (OSC 7, this host only), else, for a shell, its process's working directory, else the directory the pane started in, else the session's root tag, else the server's working directory; needs read on the pane; not with cwd |
| `--program` | string | no |  | File to execute, resolved like argv\[0\] would be; argv is then passed as given, so argv\[0\] may be any name, such as -sh for a login shell; {venomx}: the server's own executable, whatever PATH holds (the built-in popups use it); default: argv\[0\] |
| `--on-exit` | string (one of: keep, remove, keep\_failed) | no |  | What happens when the pane's process exits: keep the exited pane (default), remove it, or keep\_failed: remove it after exit code 0 and keep it after any other code or a signal. A removal cascades to an emptied workspace and an on\_empty=remove session. Default: the first matching config rule's on\_exit, else keep |
| `--near` | array of object { key: string (required), value: string (required) } | no |  | Placement intent: split the largest live tiled pane of the session whose tags match all of these, falling back to the given target |
| `--restore` | string (one of: archive, relaunch) | no |  | What restoring a checkpoint does with this pane: archive (default) shows it as an exited archive; relaunch starts argv again with its tags and the env variables named in restore\_env or recovery.env\_keep, in the directory its program last reported (else the cwd it started in) (argv, cwd and those values are written to the checkpoint) |
| `--restore-env` | array of string | no |  | With restore=relaunch: names of env variables whose values (from env) are written to the checkpoint and set again on relaunch, on top of recovery.env\_keep. At most 64; names follow env syntax; VENOMX\_\*, \*\_TOKEN and \*\_PRINCIPAL are refused |
| `--tags` | array of object { key: string (required), value: string (required) } | no |  | Pane tags as \[{key,value}\]; the server adds the read-only owner tag (the creator's namespace) and, when none is given, an app tag: the basename of argv\[0\] without a leading -, at most 128 bytes |

Result: object { workspace: string (required), session: string (required), number: integer [1..999] (required), name: string, created: boolean, pane: string, principal: string, pid: integer [0..9007199254740991] }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started; data.reason says why |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.cwd` | 2 | cwd is not an absolute path of 1-4095 bytes without NUL, or both cwd and cwd\_from are given |
| `invalid_params.env` | 2 | An env, env\_unset or restore\_env entry is invalid (syntax, size, NUL, count, duplicate, reserved or credential-looking); data names its path, never its value |
| `not_found.cwd` | 3 | cwd does not name an existing directory |
| `unavailable.cwd` | 6 | cwd exists but cannot be resolved or entered |
| `invalid_params.tags` | 2 | A tag breaks a tag rule (key or value syntax, duplicate, the read-only owner, or more than 16 tags) |

### `venomx workspace even`

Give every split of a workspace equal shares again, for every screen.

- Wire name: `workspace.even`
- MCP tool: `workspace_deven`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--workspace` | string | yes |  | workspace |

Result: object { workspace: string (required), revision: integer [0..9007199254740991] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx workspace get`

Read a workspace: its split tree, floats, stashed panes and the screens showing it with their sizes.

- Wire name: `workspace.get`
- MCP tool: `workspace_dget`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--workspace` | string | yes |  | workspace |

Result: object { workspace: string (required), session: string (required), name: string (required), number: integer [1..999] (required), revision: integer [0..9007199254740991] (required), nodes: array of object { kind: string (one of: pane, split) (required), pane: string, axis: string (one of: cols, rows), first: integer [0..9007199254740991], second: integer [0..9007199254740991], ratio: integer [1..9999] } (required), floats: array of object { pane: string (required), layer: string (one of: tile, float, popup, drawer) (required), z: integer [0..9007199254740991] (required) } (required), stashed: array of string (required), area: object { cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required) }, screens: array of object { screen: string (required), cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required), area: object { cols: integer [0..9007199254740991] (required), rows: integer [0..9007199254740991] (required) } (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx workspace list`

List a session's workspaces in number order: each one's id, name, stable number, pane count (tiles, floats and stashed panes) and the screens showing it (id and name, in screen order). The session is the session param, else the caller pane's, the caller screen's, or the one the most recently active screen shows.

- Wire name: `workspace.list`
- MCP tool: `workspace_dlist`
- Grant: `read`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--session` | string | no |  | The session to list; default: the caller's |

Result: object { session: string (required), workspaces: array of object { workspace: string (required), name: string (required), number: integer [1..999] (required), panes: integer [0..9007199254740991] (required), screens: array of object { screen: string (required), name: string } (required) } (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |
| `invalid_params.session` | 2 | No session given and the caller has none: it runs in no pane, is no screen, and no screen is connected |

### `venomx workspace remove`

Remove a workspace; with recursive=true terminate every live pane in it and remove them all. A session made with on\_empty=keep keeps its last workspace: it stays, emptied. Destructive: once the first signal is sent it cannot be undone.

- Wire name: `workspace.remove`
- MCP tool: `workspace_dremove`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--workspace` | string | yes |  | workspace |
| `--recursive` | boolean | no | false | Terminate every live pane and remove all children (destructive); signal and grace\_ms apply only when true |
| `--signal` | string (one of: SIGHUP, SIGTERM, SIGINT) | no | "SIGHUP" | First signal sent to each live pane's process group |
| `--grace-ms` | integer [0..30000] | no | 2000 | Milliseconds to wait after the first signal before sending SIGKILL |

Result: object {}

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

### `venomx workspace rename`

Rename a workspace.

- Wire name: `workspace.rename`
- MCP tool: `workspace_drename`
- Grant: `write`
- Exit status: standard error mapping

| Flag | Type | Required | Default | Description |
|---|---|---|---|---|
| `--workspace` | string | yes |  | workspace |
| `--name` | string | yes |  | New display name (at most 128 UTF-8 bytes; empty: unnamed) |

Result: object { workspace: string (required), name: string (required), number: integer [1..999] (required) }

| Error | Exit | Meaning |
|---|---|---|
| `invalid_params.name` | 2 | The name is not valid |
| `invalid_params.argv` | 2 | Argv is empty or not valid |
| `invalid_params.size` | 2 | The size is out of range |
| `not_found.session` | 3 | No such session |
| `not_found.workspace` | 3 | No such workspace |
| `not_found.pane` | 3 | No such pane |
| `denied.read` | 4 | The caller cannot read the target |
| `denied.write` | 4 | The caller cannot write the target |
| `denied.spawn` | 4 | The caller cannot start processes here |
| `denied.delegation` | 4 | The caller cannot hand out rights it does not hold |
| `conflict.not_empty` | 5 | It still holds sessions, workspaces or panes |
| `conflict.pane_running` | 5 | The pane's process is still running; kill it first |
| `conflict.pane_exited` | 5 | The pane's process has exited |
| `unavailable.spawn` | 6 | The program could not be started |
| `unavailable.input` | 6 | The pane does not accept input right now |
| `unavailable.shutdown` | 6 | The server is stopping |
| `unsupported.result_size` | 10 | The reply is larger than the connection's max\_frame |
| `conflict.pane_terminating` | 5 | The pane's process is being terminated |
| `conflict.removing` | 5 | The pane, workspace or session is being removed |
| `timeout.terminate` | 7 | The pane's process did not exit in time |

