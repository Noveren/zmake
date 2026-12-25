const std = @import("std");
const Step = std.Build.Step;
const Allocator = std.mem.Allocator;
const CompileInfo = @import("CompileInfo.zig");
const CompileCommandsJson = @import("CompileCommandsJson.zig");

/// Adds the compilation database content for `artifact` to `usf`, so that the
/// `UpdateSourceFiles` step writes `compile_commands.json` relative to the
/// project root when it is run.
pub fn addCompileDatabase(
    b: *std.Build,
    usf: *Step.UpdateSourceFiles,
    artifact: *Step.Compile,
    dest_rel_path: ?[]const u8,
    options: Options,
) void {
    const dest = dest_rel_path orelse "compile_commands.json";
    const content = generate(b, artifact, options) catch |err| {
        std.debug.panic("zmake: failed to generate {s}: {t}", .{ dest, err });
    };
    usf.addBytesToSource(content, dest);
}

pub const Options = struct {
    cc: []const u8 = "clang",
    // or ZIG_LIB_PATH
    zig_lib_path: ?[]const u8 = null,
    // exclude_deps > include_deps; Include all deps.
    exclude_deps: ?[]const []const u8 = null,
    include_deps: ?[]const []const u8 = null,
    debug: bool = false,
};

fn generate(
    b: *std.Build,
    artifact: *Step.Compile,
    options: Options,
) ![]const u8 {
    const allocator = b.allocator;
    const cwd = try std.process.currentPathAlloc(b.graph.io, allocator);
    const zig_lib_path = try resolveZigLibPath(allocator, cwd, b.graph.zig_exe, options.zig_lib_path);

    const info = try CompileInfo.inspect(allocator, b, artifact, cwd, zig_lib_path, options.debug);
    defer info.deinit(allocator);
    if (options.debug) {
        const s_info = try info.stringify(allocator);
        std.debug.print("\n{s}\n", .{s_info});
    }

    var set = try makeDepsSet(allocator, options);
    defer if (set) |*_set| _set.deinit();

    var json = try convert(b, allocator, info, set, options, zig_lib_path);
    defer json.deinit(allocator);
    const content = try json.stringify(allocator);

    if (options.debug) {
        std.debug.print("\n{s}\n", .{content});
    }
    return content;
}

pub fn resolveZigLibPath(
    allocator: Allocator,
    cwd: []const u8,
    zig_exe: []const u8,
    zig_lib_path: ?[]const u8,
) Allocator.Error![]const u8 {
    if (zig_lib_path) |v| {
        return std.fs.path.resolveAlloc(allocator, &.{ cwd, v });
    }
    const exe_dir = std.fs.path.dirname(zig_exe) orelse cwd;
    return std.fs.path.resolveAlloc(allocator, &.{ cwd, exe_dir, "lib" });
}

fn makeDepsSet(allocator: Allocator, options: Options) !?std.BufSet {
    const names = options.exclude_deps orelse options.include_deps orelse return null;
    var set = std.BufSet.init(allocator);
    errdefer set.deinit();
    for (names) |name| {
        try set.insert(name);
    }
    return set;
}

fn convert(
    b: *std.Build,
    allocator: Allocator,
    info: CompileInfo,
    deps: ?std.BufSet,
    options: Options,
    zig_lib_path: []const u8,
) !CompileCommandsJson {
    var json: CompileCommandsJson = .{};
    errdefer json.deinit(allocator);

    var arguments: std.ArrayList([]const u8) = .empty;
    defer freeOwnedArguments(allocator, &arguments);

    try appendOwned(&arguments, allocator, options.cc);
    try appendOwned(&arguments, allocator, "-D__GNUC__");
    try appendOwned(&arguments, allocator, "-target");
    if (info.triple) |triple| {
        try appendOwned(&arguments, allocator, triple);
    }
    if (!info.native) {
        try appendOwned(&arguments, allocator, "-U__STDC_HOSTED__");
    }

    try appendToolchainArgs(&arguments, allocator, info, zig_lib_path, options.debug);

    if (info.debug) {
        try appendOwned(&arguments, allocator, "-DDEBUG");
    }
    try appendStringSlice(&arguments, allocator, info.c_macros);

    for (info.include.normal) |path| {
        try appendFmt(&arguments, allocator, "-I{s}", .{path});
    }
    for (info.include.system) |path| {
        try appendTwoArgs(&arguments, allocator, "-isystem", path);
    }
    for (info.include.after) |path| {
        try appendTwoArgs(&arguments, allocator, "-idirafter", path);
    }
    for (info.include.framework) |path| {
        try appendTwoArgs(&arguments, allocator, "-F", path);
    }
    for (info.include.framework_system) |path| {
        try appendTwoArgs(&arguments, allocator, "-iframework", path);
    }

    for (info.source.dependencies) |dep_info| {
        for (dep_info.include.installed) |path| {
            try appendFmt(&arguments, allocator, "-I{s}", .{path});
        }

        const include_current_dependency = blk: {
            if (options.exclude_deps != null) {
                break :blk !deps.?.contains(dep_info.name);
            }
            if (options.include_deps != null) {
                break :blk deps.?.contains(dep_info.name);
            }
            break :blk false;
        };
        if (include_current_dependency) {
            var dep_json = try convert(b, allocator, dep_info, deps, options, zig_lib_path);
            defer dep_json.deinit(allocator);
            try json.mergeMove(allocator, &dep_json);
        }
    }

    const end_of_common = arguments.items.len;
    for (info.source.c_source_files) |source_file| {
        arguments.shrinkRetainingCapacity(end_of_common);
        try appendStringSlice(&arguments, allocator, source_file.flags);

        var file_arguments: std.ArrayList([]const u8) = .empty;
        errdefer freeOwnedArguments(allocator, &file_arguments);
        for (arguments.items) |arg| {
            try appendOwned(&file_arguments, allocator, arg);
        }

        try json.appendOwned(allocator, source_file.file, try file_arguments.toOwnedSlice(allocator));
    }

    return json;
}

fn appendToolchainArgs(
    arguments: *std.ArrayList([]const u8),
    allocator: Allocator,
    info: CompileInfo,
    zig_lib_path: []const u8,
    debug_warning: bool,
) !void {
    switch (info.os) {
        .windows => {
            if (info.link_libcpp) {
                try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "libcxx", "include" });
                try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "libcxxabi", "include" });
            }
            if (info.link_libc or info.link_libcpp) {
                try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "include" });
                try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "libc", "include", "any-windows-any" });
            }
            if (info.link_libcpp) {
                try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "libunwind", "include" });
                try appendLibCxxMacros(arguments, allocator);
            }
        },
        .macos => {
            if (info.link_libc) {
                try appendSystemIncludePath(arguments, allocator, &.{ "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/usr/include" });
                try appendSystemIncludePath(arguments, allocator, &.{ "/opt/homebrew/include" });
                try appendSystemIncludePath(arguments, allocator, &.{ "/Library/Developer/CommandLineTools/SDKs/MacOSX.sdk/System/Library/Frameworks" });
            }
        },
        .linux => {
            if (info.link_libcpp) {
                try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "libcxx", "include" });
                try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "libcxxabi", "include" });
            }
            if (info.link_libc or info.link_libcpp) {
                try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "include" });
                if (info.target) |target| {
                    const libc_dirs = try std.zig.LibCDirs.detectFromBuilding(
                        allocator,
                        zigLibPath(zig_lib_path),
                        &target,
                    );
                    for (libc_dirs.libc_include_dir_list) |dir| {
                        try appendSystemIncludePathValue(arguments, allocator, dir);
                    }
                }
            }
            if (info.link_libcpp) {
                try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "libunwind", "include" });
                try appendLibCxxMacros(arguments, allocator);
            }
        },
        .freestanding => {},
        else => {
            if (debug_warning) {
                std.log.warn("Not adapted os.tag: '{t}'", .{info.os});
            }
        },
    }

    if (!(info.link_libc or info.link_libcpp)) {
        try appendSystemIncludePath(arguments, allocator, &.{ zig_lib_path, "include" });
    }
}

fn zigLibPath(zig_lib_path: []const u8) std.Build.Cache.Path {
    return .{
        .root_dir = .{
            .path = zig_lib_path,
            .handle = .cwd(),
        },
    };
}

fn appendLibCxxMacros(arguments: *std.ArrayList([]const u8), allocator: Allocator) !void {
    const macros = [_][]const u8{
        "_LIBCPP_ABI_VERSION=1",
        "_LIBCPP_ABI_NAMESPACE=__1",
        "_LIBCPP_HAS_THREADS=1",
        "_LIBCPP_HAS_MONOTONIC_CLOCK",
        "_LIBCPP_HAS_TERMINAL",
        "_LIBCPP_HAS_MUSL_LIBC=0",
        "_LIBCXXABI_DISABLE_VISIBILITY_ANNOTATIONS",
        "_LIBCPP_DISABLE_VISIBILITY_ANNOTATIONS",
        "_LIBCPP_HAS_VENDOR_AVAILABILITY_ANNOTATIONS=0",
        "_LIBCPP_HAS_FILESYSTEM=1",
        "_LIBCPP_HAS_RANDOM_DEVICE",
        "_LIBCPP_HAS_LOCALIZATION",
        "_LIBCPP_HAS_UNICODE",
        "_LIBCPP_HAS_WIDE_CHARACTERS",
        "_LIBCPP_HAS_NO_STD_MODULES",
        "_LIBCPP_HAS_TIME_ZONE_DATABASE",
        "_LIBCPP_PSTL_BACKEND_SERIAL",
        "_LIBCPP_HARDENING_MODE=_LIBCPP_HARDENING_MODE_NONE",
        "_LIBCPP_ASSERTION_SEMANTIC_DEFAULT=_LIBCPP_ASSERTION_SEMANTIC_IGNORE",
    };
    for (macros) |macro| {
        try appendFmt(arguments, allocator, "-D{s}", .{macro});
    }
}

fn appendSystemIncludePath(
    arguments: *std.ArrayList([]const u8),
    allocator: Allocator,
    parts: []const []const u8,
) !void {
    const joined = try std.fs.path.join(allocator, parts);
    defer allocator.free(joined);
    try appendSystemIncludePathValue(arguments, allocator, joined);
}

fn appendSystemIncludePathValue(
    arguments: *std.ArrayList([]const u8),
    allocator: Allocator,
    path: []const u8,
) !void {
    try appendTwoArgs(arguments, allocator, "-isystem", path);
}

fn appendTwoArgs(
    arguments: *std.ArrayList([]const u8),
    allocator: Allocator,
    first: []const u8,
    second: []const u8,
) !void {
    try appendOwned(arguments, allocator, first);
    try appendOwned(arguments, allocator, second);
}

fn appendStringSlice(
    arguments: *std.ArrayList([]const u8),
    allocator: Allocator,
    items: []const []const u8,
) !void {
    for (items) |item| {
        try appendOwned(arguments, allocator, item);
    }
}

fn appendOwned(
    arguments: *std.ArrayList([]const u8),
    allocator: Allocator,
    value: []const u8,
) !void {
    try arguments.append(allocator, try allocator.dupe(u8, value));
}

fn appendFmt(
    arguments: *std.ArrayList([]const u8),
    allocator: Allocator,
    comptime fmt: []const u8,
    args: anytype,
) !void {
    try arguments.append(allocator, try std.fmt.allocPrint(allocator, fmt, args));
}

fn freeOwnedArguments(allocator: Allocator, arguments: *std.ArrayList([]const u8)) void {
    for (arguments.items) |arg| {
        allocator.free(arg);
    }
    arguments.deinit(allocator);
}
