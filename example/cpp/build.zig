const std = @import("std");
const zmake = @import("zmake");

pub fn build(b: *std.Build) !void {
    const optimize = b.standardOptimizeOption(.{});
    const target = b.standardTargetOptions(.{});

    const dep = b.dependency("lib", .{
        .target = target,
        .optimize = optimize,
    });
    const lib_add = dep.artifact("add");

    const mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
    });
    mod.addCSourceFile(.{
        .file = b.path("src/main.cc"),
        .flags = &.{},
    });
    mod.link_libcpp = true;
    mod.linkLibrary(lib_add);

    const exe = b.addExecutable(.{
        .name = "exe",
        .root_module = mod,
    });
    b.installArtifact(exe);

    const compdb = b.addUpdateSourceFiles();
    zmake.addCompileDatabase(b, compdb, exe, null, .{
        .debug = true,
    });
    const step_compdb = b.step("compdb", "export compile_commands.json");
    step_compdb.dependOn(&compdb.step);
}
