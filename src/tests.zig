const std = @import("std");
const builtin = @import("builtin");
const build_options = @import("build_options");
const zmake = @import("root.zig");
const CompileDatabase = @import("CompileDatabase.zig");
const CompileCommandsJson = @import("CompileCommandsJson.zig");

test "CompileCommandsJson renders a command object" {
    const allocator = std.testing.allocator;

    var db: CompileCommandsJson = .{};
    defer db.deinit(allocator);

    var args: std.ArrayList([]const u8) = .empty;
    try args.append(allocator, try allocator.dupe(u8, "clang"));
    try args.append(allocator, try allocator.dupe(u8, "-I/tmp/include"));
    try db.appendOwned(allocator, "/tmp/src/main.c", try args.toOwnedSlice(allocator));

    const content = try db.stringify(allocator);
    defer allocator.free(content);

    try std.testing.expect(std.mem.find(u8, content, "\"directory\": \"/tmp/src\"") != null);
    try std.testing.expect(std.mem.find(u8, content, "\"file\": \"main.c\"") != null);
    try std.testing.expect(std.mem.find(u8, content, "\"-I/tmp/include\"") != null);
}

test "resolveZigLibPath infers lib next to zig executable" {
    const allocator = std.testing.allocator;

    const zig_exe = if (builtin.os.tag == .windows) "C:\\tools\\zig\\zig.exe" else "/opt/zig/zig";
    const cwd = if (builtin.os.tag == .windows) "C:\\work\\project" else "/work/project";

    const inferred = try CompileDatabase.resolveZigLibPath(allocator, cwd, zig_exe, null);
    defer allocator.free(inferred);
    const expected_inferred = if (builtin.os.tag == .windows) "C:\\tools\\zig\\lib" else "/opt/zig/lib";
    try std.testing.expectEqualStrings(expected_inferred, inferred);

    const overridden = try CompileDatabase.resolveZigLibPath(allocator, cwd, zig_exe, "custom/lib");
    defer allocator.free(overridden);
    const expected_overridden = if (builtin.os.tag == .windows) "C:\\work\\project\\custom\\lib" else "/work/project/custom/lib";
    try std.testing.expectEqualStrings(expected_overridden, overridden);
}

test "addCompileDatabase is exported from the package root" {
    _ = zmake.addCompileDatabase;
    _ = zmake.Options;
}

test "examples generate compile_commands.json" {
    const allocator = std.testing.allocator;

    const Case = struct {
        dir: []const u8,
        expected_files: []const []const u8,
        expected_args: []const []const u8,
    };

    const cases = [_]Case{
        .{
            .dir = "example/c",
            .expected_files = &.{ "main.c", "foo1.c", "foo2.c", "add.c" },
            .expected_args = &.{ "-DaddCMacro=1", "-DFOO", "-D__GNUC__" },
        },
        .{
            .dir = "example/cpp",
            .expected_files = &.{"main.cc"},
            .expected_args = &.{ "-D__GNUC__", "-D_LIBCPP_ABI_VERSION=1" },
        },
        .{
            .dir = "example/lib",
            .expected_files = &.{"add.c"},
            .expected_args = &.{"-D__GNUC__"},
        },
    };

    for (cases) |case| {
        const result = try std.process.run(allocator, std.testing.io, .{
            .argv = &.{ build_options.zig_exe, "build", "compdb" },
            .cwd = .{ .path = case.dir },
            .expand_arg0 = .no_expand,
        });
        defer allocator.free(result.stdout);
        defer allocator.free(result.stderr);

        if (!result.term.success()) {
            std.debug.print("zig build compdb failed in {s}\nstdout:\n{s}\nstderr:\n{s}\n", .{
                case.dir, result.stdout, result.stderr,
            });
            return error.ExampleBuildFailed;
        }

        const db_path = try std.fs.path.join(allocator, &.{ case.dir, "compile_commands.json" });
        defer allocator.free(db_path);

        const content = try std.Io.Dir.cwd().readFileAlloc(
            std.testing.io,
            db_path,
            allocator,
            .limited(1 << 20),
        );
        defer allocator.free(content);

        var parsed = try std.json.parseFromSlice(std.json.Value, allocator, content, .{});
        defer parsed.deinit();

        const objects = parsed.value.array.items;
        try std.testing.expect(objects.len >= case.expected_files.len);

        for (case.expected_files) |expected_file| {
            var found = false;
            for (objects) |object| {
                const file = object.object.get("file").?.string;
                if (std.mem.eql(u8, file, expected_file)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                std.debug.print("missing source file '{s}' in {s}\n", .{ expected_file, db_path });
                return error.ExampleMissingSource;
            }
        }

        for (case.expected_args) |expected_arg| {
            var found = false;
            for (objects) |object| {
                const args = object.object.get("arguments").?.array.items;
                for (args) |arg| {
                    if (std.mem.eql(u8, arg.string, expected_arg)) {
                        found = true;
                        break;
                    }
                }
                if (found) break;
            }
            if (!found) {
                std.debug.print("missing argument '{s}' in {s}\n", .{ expected_arg, db_path });
                return error.ExampleMissingArgument;
            }
        }
    }
}
