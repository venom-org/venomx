const std = @import("std");
const zon = @import("build.zig.zon");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const shared = b.dependency("venom_std", .{ .target = target, .optimize = optimize });
    const term = b.dependency(
        "venom_term",
        .{ .target = target, .optimize = optimize, .headless = true },
    );

    // The daemon test seam is compiled only into test builds.
    const test_seams = b.option(
        bool,
        "test-seams",
        "Compile the daemon test seam (integration builds only)",
    ) orelse false;

    // Release builds pass -Dversion=<semver> (the tag without its leading v).
    // Without it the build reports the build.zig.zon version plus "-dev".
    const version = b.option(
        []const u8,
        "version",
        "Version the binary reports, a semantic version like 1.2.3 or 1.2.3-rc.1",
    ) orelse b.fmt("{s}-dev", .{zon.version});

    _ = std.SemanticVersion.parse(version) catch |err| std.process.fatal(
        "-Dversion={s} is not a semantic version ({s})",
        .{ version, @errorName(err) },
    );

    // `--version` also names the branch, commit and commit date it was built from.
    const branch = git(b, &.{ "rev-parse", "--abbrev-ref", "HEAD" });
    const commit = git(b, &.{ "rev-parse", "--short", "HEAD" });
    const date = git(b, &.{ "log", "-1", "--format=%cs" });
    const options = b.addOptions();
    const no_seams = b.addOptions();
    const with_seams = b.addOptions();
    for ([_]*std.Build.Step.Options{
        options,
        no_seams,
        with_seams,
    }, [_]bool{ test_seams, false, true }) |o, seams| {
        o.addOption(bool, "test_seams", seams);
        o.addOption([]const u8, "version", version);
        o.addOption(?[]const u8, "branch", branch);
        o.addOption(?[]const u8, "commit", commit);
        o.addOption(?[]const u8, "date", date);
    }

    // The headless module: venom-term without its renderer. `zig build`
    // compiles its tests to check it builds that way; `test` runs them in
    // the one test binary below.
    const mod = b.addModule("pane-stream", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });

    addImports(mod, shared, term, no_seams, false);
    b.default_step.dependOn(&b.addTest(.{ .root_module = mod }).step);
    // The binary also hosts the screen, which needs the renderer. Its
    // Vt and pane_stream come from the same venom-term instance, so there is
    // one ghostty and one Vt type.
    const term_full = b.dependency("venom_term", .{ .target = target, .optimize = optimize });

    const strip = b.option(
        bool,
        "strip",
        "Strip debug info from the venomx binary (release builds)",
    );

    const executable = b.addExecutable(.{ .name = "venomx", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .strip = strip,
    }) });

    addImports(executable.root_module, shared, term_full, options, true);
    b.installArtifact(executable);
    // The same binary with the seam, for the integration cases.
    const seamed = b.addExecutable(.{ .name = "venomx-seam", .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }) });

    addImports(seamed.root_module, shared, term_full, with_seams, true);
    b.installArtifact(seamed);
    // One test binary: main.zig's test block reaches every file once. The
    // screen tests drive a real Product, so it is built without the seam.
    const tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    }) });

    addImports(tests.root_module, shared, term_full, no_seams, true);
    // The checked example config, parsed by a unit test.
    tests.root_module.addAnonymousImport("example_config", .{
        .root_source_file = b.path("docs/example/config.json"),
    });

    // The leader recipe, which the screen tests key by.
    tests.root_module.addAnonymousImport("example_leader", .{
        .root_source_file = b.path("docs/example/leader.json"),
    });

    b.default_step.dependOn(&tests.step);
    const test_step = b.step("test", "Run the unit, screen, daemon and agent-contract tests");
    test_step.dependOn(&b.addRunArtifact(tests).step);
    // Test-only terminal model used by the attach end-to-end test to read
    // what each real client drew on its host terminal.
    const screen = b.addExecutable(.{ .name = "vt-screen", .root_module = b.createModule(.{
        .root_source_file = b.path("test/screen.zig"),
        .target = target,
        .optimize = optimize,
    }) });

    screen.root_module.addImport("vt", term_full.module("vt"));
    const echo = shared.artifact("venom-echo");
    const cases = [_]Case{
        .{
            .script = "attach.py",
            .args = &.{ executable, screen },
            .step = .{ "test-attach", "Run the two-client attach end-to-end test" },
        },
        .{ .script = "daemon.py", .args = &.{executable} },
        // `shell init` snippets in real zsh, bash and fish panes.
        .{ .script = "shell_init.py", .args = &.{executable} },
        .{
            .script = "terminate.py",
            .args = &.{seamed},
            .step = .{ "test-terminate", "Run the termination and recursive removal cases" },
        },
        // grants.isolation off (the default) and on.
        .{ .script = "isolation.py", .args = &.{executable} },
        // On-demand startup/shutdown matrix; the seam injects startup faults.
        .{
            .script = "lifecycle.py",
            .args = &.{seamed},
            .step = .{ "test-lifecycle", "Run the on-demand lifecycle cases" },
        },
        .{
            .script = "spawn.py",
            .args = &.{ seamed, echo },
            .step = .{ "test-spawn", "Run the pane cwd and environment cases" },
        },
        .{
            .script = "tmux.py",
            .args = &.{executable},
            .step = .{ "test-tmux", "Replay the tmux subcommands agents use against the shim" },
        },
        .{
            .script = "capture_rows.py",
            .args = &.{seamed},
            .step = .{ "test-capture-rows", "Run the history-range capture cases" },
        },
        // Durable restore matrix; the seam injects write faults and clock offsets.
        .{
            .script = "recovery.py",
            .args = &.{seamed},
            .step = .{ "test-recovery", "Run the durable restore and crash recovery cases" },
        },
        // pane.relaunch cases on real restored archives.
        .{
            .script = "relaunch.py",
            .args = &.{seamed},
            .step = .{ "test-relaunch", "Run the pane.relaunch cases" },
        },
        // The standalone entry point (bare `venomx`, `new`, `attach`) on PTYs.
        .{
            .script = "standalone.py",
            .args = &.{executable},
            .step = .{ "test-standalone", "Run the standalone entry point cases" },
        },
        .{
            .script = "run.py",
            .args = &.{seamed},
            .step = .{ "test-run", "Run the trusted run/wait cases" },
        },
        // Retired object names stay retired outside their allowlist.
        .{
            .runner = &.{"bash"},
            .script = "names_check.sh",
            .step = .{ "test-names", "Fail on retired object names outside their allowlist" },
        },
        // docs/site/reference/commands.md is `venomx docs`; `test` fails when it is stale.
        .{ .runner = &.{ "python3", "-I" }, .script = "site_docs.py", .args = &.{executable} },
    };

    for (cases) |case| addCase(b, test_step, case);
    const site_docs = b.addSystemCommand(&.{ "python3", "-I" });
    site_docs.addFileArg(b.path("test/site_docs.py"));
    site_docs.addArtifactArg(executable);
    site_docs.addArg("--write");
    site_docs.has_side_effects = true;
    b.step(
        "site-docs",
        "Regenerate docs/site/reference/commands.md from the verb schema",
    ).dependOn(&site_docs.step);

    // Key-to-echo latency through an emulating screen.
    // Timing-based, so not part of `test`; `-- --max-ms 5` gates it.
    const echo_bench = b.addSystemCommand(&.{"python3"});

    echo_bench.addFileArg(b.path("test/echo_bench.py"));
    echo_bench.addArtifactArg(executable);
    echo_bench.addPassthruArgs();
    echo_bench.has_side_effects = true;
    b.step("bench-echo", "Measure attach --session key-to-echo latency").dependOn(&echo_bench.step);
    // The built venomx against the tmux, zellij and tuios on PATH.
    // Timing-based, so not part of `test`; run it with -Doptimize=ReleaseFast.
    const mux_bench = b.addSystemCommand(&.{ "python3", "-I" });

    mux_bench.addFileArg(b.path("test/muxbench.py"));
    mux_bench.addArg("--venomx");
    mux_bench.addArtifactArg(executable);
    mux_bench.addPassthruArgs();
    mux_bench.has_side_effects = true;
    b.step(
        "bench-compare",
        "Benchmark venomx against tmux, zellij and tuios",
    ).dependOn(&mux_bench.step);

    const conformance = @import("venom_std").addConformance(
        b,
        .{
            .suite = shared.path("conformance/agent_contract.py"),
            .exe = executable,
            .profile = b.path("conformance/venomx.json"),
        },
    );

    b.step(
        "test-conformance",
        "Run packaged venom-std conformance against venomx",
    ).dependOn(&conformance.step);

    test_step.dependOn(&conformance.step);
}

/// One line of `git` output in the build root, or null outside a checkout.
fn git(b: *std.Build, args: []const []const u8) ?[]const u8 {
    // The configure step is cached; without this a rebuild keeps the first commit.
    b.graph.poisonCache();
    var code: u8 = 0;
    const argv = std.mem.concat(
        b.allocator,
        []const u8,
        &.{ &.{ "git", "-C", b.fmt("{f}", .{b.root}) }, args },
    ) catch return null;
    const out = b.runAllowFail(argv, &code, .ignore) catch return null;
    const line = std.mem.trim(u8, out, " \r\n");
    return if (line.len == 0) null else line;
}

/// Adds the venom-std modules, venom-term's `vt` and `term_chrome`, and `opts` as
/// `build_options` to `module`. With the renderer (`term` not headless), also the
/// screen's `pane_stream` and `venom-term`.
fn addImports(
    module: *std.Build.Module,
    shared: *std.Build.Dependency,
    term: *std.Build.Dependency,
    opts: *std.Build.Step.Options,
    with_renderer: bool,
) void {
    inline for (.{ "proto", "cli", "cfg", "log", "supervisor", "sys", "xdg" }) |name| {
        module.addImport(name, shared.module(name));
    }
    module.addImport("vt", term.module("vt"));
    module.addImport("term_chrome", term.module("chrome"));
    if (with_renderer) {
        module.addImport("pane_stream", term.module("pane_stream"));
        module.addImport("venom-term", term.module("venom-term"));
    }
    module.addOptions("build_options", opts);
}

/// One script under test/ that `zig build test` runs and that must exit 0.
const Case = struct {
    runner: []const []const u8 = &.{"python3"},
    script: []const u8,
    /// Passed to the script as paths, in order.
    args: []const *std.Build.Step.Compile = &.{},
    /// A step that runs this case alone: its name and description.
    step: ?[2][]const u8 = null,
};

fn addCase(b: *std.Build, test_step: *std.Build.Step, case: Case) void {
    const run = b.addSystemCommand(case.runner);
    run.addFileArg(b.path(b.fmt("test/{s}", .{case.script})));
    for (case.args) |artifact| run.addArtifactArg(artifact);
    run.has_side_effects = true;
    run.expectExitCode(0);
    test_step.dependOn(&run.step);
    if (case.step) |s| b.step(s[0], s[1]).dependOn(&run.step);
}
