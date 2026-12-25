//! https://clang.llvm.org/docs/JSONCompilationDatabase.html
//!
//! The convention is to name the file `compile_commands.json` and put it at the top of the build directory.
//! Clang tools are pointed to the top of the build directory to detect the file
//! and use the compilation database to parse C++ code in the source tree.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A compilation database is a JSON file,
/// which consists of an array of "command objects",
/// where each command object specifies one way a translation unit is compiled in the project.
objects: std.ArrayList(CommandObject) = .empty,

pub const CommandObject = struct {
    /// The working directory of the compilation.
    /// All paths specified in the command or file fields
    /// must be either absolute or relative to this directory.
    directory: []const u8,
    /// The main translation unit source processed by this compilation step.
    /// This is used by tools as the key into the compilation database.
    /// There can be multiple command objects for the same file,
    /// for example if the same source file is compiled with different configurations.
    file: []const u8,
    /// The compile command argv as list of strings.
    /// This should run the compilation step for the translation unit file.
    /// arguments[0] should be the executable name, such as clang++.
    /// Arguments should not be escaped, but ready to pass to execvp().
    arguments: []const []const u8,

    fn deinit(self: @This(), allocator: Allocator) void {
        allocator.free(self.directory);
        allocator.free(self.file);
        for (self.arguments) |argument| {
            allocator.free(argument);
        }
        allocator.free(self.arguments);
    }
};

pub fn deinit(self: *@This(), allocator: Allocator) void {
    for (self.objects.items) |object| {
        object.deinit(allocator);
    }
    self.objects.deinit(allocator);
    self.* = .{};
}

pub fn stringify(self: @This(), allocator: Allocator) ![]const u8 {
    return std.json.Stringify.valueAlloc(allocator, self.objects.items, .{
        .whitespace = .indent_2,
        .emit_null_optional_fields = false,
    });
}

/// Appends a command object taking ownership of `arguments` and all of its strings.
/// The file path is split into `directory` (dirname) and `file` (basename).
pub fn appendOwned(
    self: *@This(),
    allocator: Allocator,
    file: []const u8,
    arguments: []const []const u8,
) !void {
    errdefer freeOwnedArguments(allocator, arguments);

    const directory = try allocator.dupe(u8, std.fs.path.dirname(file) orelse "");
    errdefer allocator.free(directory);

    const basename = try allocator.dupe(u8, std.fs.path.basename(file));
    errdefer allocator.free(basename);

    try self.objects.append(allocator, .{
        .directory = directory,
        .file = basename,
        .arguments = arguments,
    });
}

pub fn freeOwnedArguments(allocator: Allocator, arguments: []const []const u8) void {
    for (arguments) |argument| {
        allocator.free(argument);
    }
    allocator.free(arguments);
}

/// Moves all command objects from `other` into `self`.
/// `other` is left empty and can still be deinitialized safely.
pub fn mergeMove(self: *@This(), allocator: Allocator, other: *@This()) !void {
    try self.objects.appendSlice(allocator, other.objects.items);
    other.objects = .empty;
}
