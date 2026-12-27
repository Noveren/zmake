# zmake

A Zig build utility for automatically generating `compile_commands.json` for C/C++ projects built with Zig's build system. It inspects the C/C++ compilation information declared in `build.zig` and exports it in the JSON Compilation Database format, which is widely supported by tools like clangd, ccls, and other language servers.

Requires Zig 0.17.x (verified with Zig 0.17.1).

## Quick Start

1. **Add zmake as a dependency** to your project using Zig's package manager:

   ```bash
   $ zig fetch --save git+https://github.com/Noveren/zmake.git
   ```

2. **Import and use zmake** in your `build.zig`:

   ```zig
   const std = @import("std");
   const zmake = @import("zmake");

   pub fn build(b: *std.Build) void {
       // ... create your `exe` with C/C++ sources ...

       // UpdateSourceFiles writes compile_commands.json to the project root.
       const compdb = b.addUpdateSourceFiles();
       zmake.addCompileDatabase(b, compdb, exe, null, .{
           .debug = true,
       });
       const step_compdb = b.step("compdb", "export compile_commands.json");
       step_compdb.dependOn(&compdb.step);
   }
   ```

3. **Run the compdb step** to generate `compile_commands.json`:

   ```bash
   zig build compdb
   ```

The file will be written to the project root directory (or the relative path passed as `dest_rel_path`). You can now point your IDE or language server to this file for accurate code analysis, autocompletion, and navigation.

## Options

```zig
zmake.addCompileDatabase(b, compdb_step, exe, null, .{
    .cc = "clang", // compiler name used in arguments[0]
    .zig_lib_path = null, // defaults to `<dir of zig executable>/lib`
    .include_deps = &.{"dep_name"}, // include C/C++ sources from these dependencies
    .exclude_deps = null, // takes precedence over include_deps
    .debug = false, // print generated info/JSON and warnings when true
});
```

`addCompileDatabase` writes into an existing `std.Build.Step.UpdateSourceFiles` step. Create one with `b.addUpdateSourceFiles()` and depend on its `.step` from your own top-level step.

## Limitations & Future Plans

- **Generated Paths**: Generated source files, generated header directories, and other paths that cannot be resolved while `build.zig` is being evaluated are skipped. Use `.debug = true` to see warnings. Generated headers are not automatically added to the database.
- **C/C++ Only**: The generated database covers C/C++ source files declared in the build graph. Makefile and Ninja output are not implemented.
- **Platform Support**: Standard library include paths are provided for Linux, Windows, and macOS. macOS system SDK paths are currently hard-coded for the common Command Line Tools layout.
- **Zig Version Compatibility**: Built for Zig 0.17.x (tested with 0.17.1). Future updates to Zig's build API may require adaptations.
- **Future Enhancements**: Planned features include better support for generated headers and extended platform testing. Contributions and feedback are welcome!

For issues, suggestions, or contributions, visit the [GitHub repository](https://github.com/Noveren/zmake).
