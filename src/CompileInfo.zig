const std = @import("std");
const Allocator = std.mem.Allocator;
const CompileInfo = @This();
const LazyPath = std.Build.LazyPath;

name: []const u8,
triple: ?[]const u8,
target: ?std.Target,
os: Os,
native: bool,
link_libc: bool,
link_libcpp: bool,
debug: bool,
c_macros: []const []const u8,
include: Include,
source: Source,

pub const Os = enum {
    windows,
    macos,
    linux,
    freestanding,
    other,
};

pub const Include = struct {
    normal: []const []const u8 = &.{},
    system: []const []const u8 = &.{},
    after: []const []const u8 = &.{},
    framework: []const []const u8 = &.{},
    framework_system: []const []const u8 = &.{},
    installed: []const []const u8 = &.{},

    fn deinit(self: @This(), allocator: Allocator) void {
        freeStringList(allocator, self.normal);
        freeStringList(allocator, self.system);
        freeStringList(allocator, self.after);
        freeStringList(allocator, self.framework);
        freeStringList(allocator, self.framework_system);
        freeStringList(allocator, self.installed);
    }
};

pub const Source = struct {
    c_source_files: []const CSourceFile = &.{},
    dependencies: []const CompileInfo = &.{},

    fn deinit(self: @This(), allocator: Allocator) void {
        for (self.c_source_files) |i| {
            i.deinit(allocator);
        }
        allocator.free(self.c_source_files);
        for (self.dependencies) |i| {
            i.deinit(allocator);
        }
        allocator.free(self.dependencies);
    }

    pub const CSourceFile = struct {
        file: []const u8,
        flags: []const []const u8,

        fn deinit(self: @This(), allocator: Allocator) void {
            allocator.free(self.file);
            freeStringList(allocator, self.flags);
        }
    };
};

pub fn deinit(self: CompileInfo, allocator: Allocator) void {
    allocator.free(self.name);
    if (self.triple) |triple| {
        allocator.free(triple);
    }
    freeStringList(allocator, self.c_macros);
    self.include.deinit(allocator);
    self.source.deinit(allocator);
}

pub fn stringify(self: *const CompileInfo, allocator: std.mem.Allocator) ![]const u8 {
    return std.json.Stringify.valueAlloc(allocator, self.*, .{
        .whitespace = .indent_2,
    });
}

/// Custom serialization to keep debug output readable and avoid dumping the whole `std.Target`.
pub fn jsonStringify(self: @This(), jw: anytype) !void {
    try jw.beginObject();

    try jw.objectField("name");
    try jw.write(self.name);

    try jw.objectField("triple");
    try jw.write(self.triple);

    try jw.objectField("os");
    try jw.write(self.os);

    try jw.objectField("native");
    try jw.write(self.native);

    try jw.objectField("link_libc");
    try jw.write(self.link_libc);

    try jw.objectField("link_libcpp");
    try jw.write(self.link_libcpp);

    try jw.objectField("debug");
    try jw.write(self.debug);

    try jw.objectField("c_macros");
    try jw.write(self.c_macros);

    try jw.objectField("include");
    try jw.write(self.include);

    try jw.objectField("source");
    try jw.write(self.source);

    try jw.endObject();
}

pub fn inspect(
    allocator: Allocator,
    b: *std.Build,
    compile: *const std.Build.Step.Compile,
    cwd: []const u8,
    zig_lib_path: []const u8,
    enable_warning: bool,
) Allocator.Error!CompileInfo {
    const root_module = compile.root_module;
    const resolved_target = root_module.resolved_target;

    const triple: ?[]const u8 = if (resolved_target) |rt|
        try std.fmt.allocPrint(allocator, "{t}-{t}-{t}", .{
            rt.result.cpu.arch,
            rt.result.os.tag,
            rt.result.abi,
        })
    else
        null;
    errdefer if (triple) |t| allocator.free(t);

    const target: ?std.Target = if (resolved_target) |rt| rt.result else null;

    return .{
        .name = try allocator.dupe(u8, compile.name),
        .triple = triple,
        .target = target,
        .os = if (target) |t| switch (t.os.tag) {
            .windows => .windows,
            .macos => .macos,
            .linux => .linux,
            .freestanding => .freestanding,
            else => .other,
        } else .other,
        .native = if (resolved_target) |rt| rt.query.isNative() else false,
        .link_libc = root_module.link_libc orelse false,
        .link_libcpp = root_module.link_libcpp orelse false,
        .debug = if (root_module.optimize) |v| (v == .debug) else false,
        .c_macros = try dupeStringList(allocator, root_module.c_macros.items),
        .include = try filterInclude(allocator, b, compile, cwd, zig_lib_path, enable_warning),
        .source = try filterSource(allocator, b, compile, cwd, zig_lib_path, enable_warning),
    };
}

fn filterSource(
    allocator: Allocator,
    b: *std.Build,
    compile: *const std.Build.Step.Compile,
    cwd: []const u8,
    zig_lib_path: []const u8,
    enable_warning: bool,
) Allocator.Error!Source {
    var c_source_files: std.ArrayList(Source.CSourceFile) = .empty;
    errdefer {
        for (c_source_files.items) |i| i.deinit(allocator);
        c_source_files.deinit(allocator);
    }
    var dependencies: std.ArrayList(CompileInfo) = .empty;
    errdefer {
        for (dependencies.items) |i| i.deinit(allocator);
        dependencies.deinit(allocator);
    }

    for (compile.root_module.link_objects.items) |link_object| {
        switch (link_object) {
            .other_step => |other| {
                const info = try inspect(allocator, b, other, cwd, zig_lib_path, enable_warning);
                try dependencies.append(allocator, info);
            },
            .c_source_file => |source| {
                const file = try resolveLazyPath(allocator, b, source.file, cwd, zig_lib_path, enable_warning) orelse continue;
                errdefer allocator.free(file);
                try c_source_files.append(allocator, .{
                    .file = file,
                    .flags = try dupeStringList(allocator, source.flags),
                });
            },
            .c_source_files => |sources| {
                const root = try resolveLazyPath(allocator, b, sources.root, cwd, zig_lib_path, enable_warning) orelse continue;
                defer allocator.free(root);

                for (sources.files) |relative_file| {
                    const file = try std.fs.path.resolveAlloc(allocator, &.{ root, relative_file });
                    errdefer allocator.free(file);
                    try c_source_files.append(allocator, .{
                        .file = file,
                        .flags = try dupeStringList(allocator, sources.flags),
                    });
                }
            },
            inline else => |_, tag| {
                if (enable_warning) {
                    std.log.warn("Unhandled LinkObject type: '{t}'.", .{tag});
                }
            },
        }
    }

    return .{
        .c_source_files = try c_source_files.toOwnedSlice(allocator),
        .dependencies = try dependencies.toOwnedSlice(allocator),
    };
}

fn filterInclude(
    allocator: Allocator,
    b: *std.Build,
    compile: *const std.Build.Step.Compile,
    cwd: []const u8,
    zig_lib_path: []const u8,
    enable_warning: bool,
) Allocator.Error!Include {
    var normal: std.ArrayList([]const u8) = .empty;
    errdefer freeOwnedStringList(allocator, &normal);
    var system: std.ArrayList([]const u8) = .empty;
    errdefer freeOwnedStringList(allocator, &system);
    var after: std.ArrayList([]const u8) = .empty;
    errdefer freeOwnedStringList(allocator, &after);
    var framework: std.ArrayList([]const u8) = .empty;
    errdefer freeOwnedStringList(allocator, &framework);
    var framework_system: std.ArrayList([]const u8) = .empty;
    errdefer freeOwnedStringList(allocator, &framework_system);

    for (compile.root_module.include_dirs.items) |include_dir| {
        switch (include_dir) {
            .path => |lp| {
                if (try resolveLazyPath(allocator, b, lp, cwd, zig_lib_path, enable_warning)) |p|
                    try normal.append(allocator, p);
            },
            .path_system => |lp| {
                if (try resolveLazyPath(allocator, b, lp, cwd, zig_lib_path, enable_warning)) |p|
                    try system.append(allocator, p);
            },
            .path_after => |lp| {
                if (try resolveLazyPath(allocator, b, lp, cwd, zig_lib_path, enable_warning)) |p|
                    try after.append(allocator, p);
            },
            .framework_path => |lp| {
                if (try resolveLazyPath(allocator, b, lp, cwd, zig_lib_path, enable_warning)) |p|
                    try framework.append(allocator, p);
            },
            .framework_path_system => |lp| {
                if (try resolveLazyPath(allocator, b, lp, cwd, zig_lib_path, enable_warning)) |p|
                    try framework_system.append(allocator, p);
            },
            .other_step => {},
            inline else => |_, tag| {
                if (enable_warning) {
                    std.log.warn("Unhandled IncludeDir type: '{t}', skipping it.", .{tag});
                }
            },
        }
    }

    var installed: std.ArrayList([]const u8) = .empty;
    errdefer freeOwnedStringList(allocator, &installed);
    for (compile.installed_headers.items) |installed_header| {
        switch (installed_header) {
            .directory => |v| {
                const resolved = try resolveLazyPath(allocator, b, v.source, cwd, zig_lib_path, enable_warning) orelse {
                    if (enable_warning) {
                        std.log.warn("'{f}' is a generated installed header directory and it isn't added into compile_commands.json.", .{v.source});
                    }
                    continue;
                };
                defer allocator.free(resolved);

                var path = resolved;
                if (std.mem.endsWith(u8, path, v.dest_rel_path)) {
                    path = path[0 .. path.len - v.dest_rel_path.len];
                }
                if (path.len == 0) path = resolved;

                try installed.append(allocator, try allocator.dupe(u8, path));
            },
            .file => |v| {
                if (enable_warning) {
                    std.log.warn("'{f}' is an installed header file and it isn't added into compile_commands.json.", .{v.source});
                }
            },
        }
    }

    return .{
        .normal = try normal.toOwnedSlice(allocator),
        .system = try system.toOwnedSlice(allocator),
        .after = try after.toOwnedSlice(allocator),
        .framework = try framework.toOwnedSlice(allocator),
        .framework_system = try framework_system.toOwnedSlice(allocator),
        .installed = try installed.toOwnedSlice(allocator),
    };
}

fn resolveLazyPath(
    allocator: Allocator,
    b: *std.Build,
    lazy_path: LazyPath,
    cwd: []const u8,
    zig_lib_path: []const u8,
    enable_warning: bool,
) Allocator.Error!?[]const u8 {
    switch (lazy_path) {
        .src_path => |sp| {
            const root = try resolveBuildRoot(allocator, sp.owner, cwd);
            defer allocator.free(root);
            return try std.fs.path.resolveAlloc(allocator, &.{ root, sp.sub_path });
        },
        .cwd_relative => |p| {
            return try std.fs.path.resolveAlloc(allocator, &.{ cwd, p });
        },
        .dependency => |dep| {
            const root = try resolveBuildRoot(allocator, dep.dependency.builder, cwd);
            defer allocator.free(root);
            return try std.fs.path.resolveAlloc(allocator, &.{ root, dep.sub_path });
        },
        .relative => |r| switch (r.base) {
            .cwd => return try std.fs.path.resolveAlloc(allocator, &.{ cwd, r.sub_path }),
            .zig_lib => return try std.fs.path.resolveAlloc(allocator, &.{ zig_lib_path, r.sub_path }),
            .zig_exe => {
                if (r.sub_path.len == 0) return try allocator.dupe(u8, b.graph.zig_exe);
                const exe_dir = std.fs.path.dirname(b.graph.zig_exe) orelse cwd;
                return try std.fs.path.resolveAlloc(allocator, &.{ exe_dir, r.sub_path });
            },
            else => {
                if (enable_warning) {
                    std.log.warn("Unresolvable LazyPath base '{t}' at configure time, skipping it.", .{r.base});
                }
                return null;
            },
        },
        .generated => {
            if (enable_warning) {
                std.log.warn("Generated LazyPath is not resolvable at configure time, skipping it.", .{});
            }
            return null;
        },
    }
}

fn resolveBuildRoot(allocator: Allocator, owner: *std.Build, cwd: []const u8) Allocator.Error![]const u8 {
    if (owner.root.root_dir.path) |root_dir| {
        return try std.fs.path.resolveAlloc(allocator, &.{ cwd, root_dir, owner.root.sub_path });
    }
    return try std.fs.path.resolveAlloc(allocator, &.{ cwd, owner.root.sub_path });
}

fn dupeStringList(allocator: Allocator, items: []const []const u8) Allocator.Error![]const []const u8 {
    const result = try allocator.alloc([]const u8, items.len);
    var filled: usize = 0;
    errdefer {
        for (result[0..filled]) |item| allocator.free(item);
        allocator.free(result);
    }
    for (items, 0..) |item, i| {
        result[i] = try allocator.dupe(u8, item);
        filled += 1;
    }
    return result;
}

fn freeStringList(allocator: Allocator, items: []const []const u8) void {
    for (items) |item| {
        allocator.free(item);
    }
    allocator.free(items);
}

fn freeOwnedStringList(allocator: Allocator, list: *std.ArrayList([]const u8)) void {
    for (list.items) |item| {
        allocator.free(item);
    }
    list.deinit(allocator);
}
