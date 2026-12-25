const std = @import("std");

const root = @import("./src/root.zig");
pub const addCompileDatabase = root.addCompileDatabase;
pub const Options = root.Options;

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.createModule(.{
        .root_source_file = b.path("./src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const check_lib = b.addLibrary(.{
        .name = "zmake",
        .root_module = mod,
    });
    const check_step = b.step("check", "type-check zmake");
    check_step.dependOn(&check_lib.step);

    const options = b.addOptions();
    options.addOption([]const u8, "zig_exe", b.graph.zig_exe);

    const test_mod = b.createModule(.{
        .root_source_file = b.path("src/tests.zig"),
        .target = b.graph.host,
        .optimize = optimize,
    });
    test_mod.addOptions("build_options", options);
    const tests = b.addTest(.{
        .root_module = test_mod,
    });
    const run_tests = b.addRunArtifact(tests);
    const test_step = b.step("test", "run unit and integration tests");
    test_step.dependOn(&run_tests.step);
}
