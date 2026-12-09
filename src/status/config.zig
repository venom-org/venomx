//! The server's half of the status line's configuration (`status`): the
//! checks of `.segments` and the rule and exec sources it runs. The layout
//! every screen draws is `core/status_layout.zig`.

const std = @import("std");
const g = @import("proto").grants;
const eq = std.mem.eql;
const ct = @import("term_chrome");
const product_mod = @import("../server/root.zig").product;
const Product = product_mod.Product;
const namespaced_id = @import("../core/root.zig").namespaced_id;
const validClick = @import("segments.zig").validClick;
const configClick = @import("../core/root.zig").keys.configClick;
const rules_mod = @import("rules.zig");
const exec_mod = @import("exec.zig");
const StatusConfig = @import("../core/root.zig").status_layout.StatusConfig;

/// The server's checks of `.segments`: rule and
/// exec sources only in `user.*`, valid rules, exec argv and intervals,
/// click targets, at most 16 exec sources and 32 config rules. The
/// screen-side checks are venom-term's `chrome.status.Config.check`.
pub fn segmentsFailure(config: StatusConfig) ?[]const u8 {
    var execs: usize = 0;
    var rules: usize = 0;
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    for (config.segments) |e| {
        if (e.rule == null and e.exec == null and e.click == null) continue;
        if (!namespaced_id.valid(e.id)) return "invalid_params.segment";
        const user = eq(u8, namespaced_id.of(e.id), g.default_namespace);
        if (!user and (e.rule != null or e.exec != null)) return "invalid_params.segment";
        if (e.click) |x| {
            const click = configClick(arena.allocator(), x) catch return "invalid_params.segment";
            if (click) |y| if (!validClick(y)) return "invalid_params.segment";
        }
        if (e.exec) |x| {
            if (e.rule != null or !exec_mod.validExec(x)) return "invalid_params.segment";
            execs += 1;
        }
        if (rules_mod.configDef(arena.allocator(), e) catch
            return "invalid_params.segment") |def|
        {
            if (e.scope) |x| if (!eq(u8, x, "server") and
                !eq(u8, x, "event") and
                !validScopeId(x)) return "invalid_params.segment";
            const failure = rules_mod.check(
                arena.allocator(),
                def,
            ) catch return "invalid_params.segment";
            if (failure) |f|
                return if (eq(u8, f.code, "invalid_params.template"))
                    f.code
                else
                    "invalid_params.segment";
            rules += 1;
        }
    }

    if (execs > exec_mod.max_sources or rules > rules_mod.max_rules_per_namespace)
        return "invalid_params.segment";
    return null;
}

pub const SegmentEntry = ct.status.Segment;

pub const config_errors = [_]@import("cfg").ErrorCode{
    .{
        .code = "invalid_params.status_layout",
        .summary = "A status segment id is listed twice, or on two of status.left, " ++
            "status.center and status.right",
    },
    .{
        .code = "invalid_params.segment",
        .summary = "A status.segments entry is invalid: a user.* entry without exactly one " ++
            "source, more than one source, a source outside user.*, a bad group, icon or " ++
            "priority, or a repeated id",
    },
    .{
        .code = "invalid_params.template",
        .summary = "A status.segments format has an unknown variable, a bad spec or unbalanced " ++
            "brackets",
    },
};

fn validScopeId(x: []const u8) bool {
    if (x.len == 0 or x.len > 64) return false;
    for (x) |ch| if (!(std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_')) return false;
    return true;
}

/// Applies `.status.segments`' rule and exec sources to the server, at
/// start and on every reload.
pub fn configure(p: *Product, config: StatusConfig) !void {
    const entries = if (segmentsFailure(config) == null) config.segments else &.{};
    try rules_mod.configure(p, entries);
    try exec_mod.configure(p, entries);
}
