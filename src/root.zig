// TODO 支持生成 makefile, ninja 并选定工具链
// 此时要求必须为纯的 C/C++ 项目

const std = @import("std");
const CompileDatabase = @import("CompileDatabase.zig");
pub const addCompileDatabase = CompileDatabase.addCompileDatabase;
pub const Options = CompileDatabase.Options;
