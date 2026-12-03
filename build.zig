const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const llvm_config = b.option([]const u8, "llvm-config", "Installed LLVM 22 llvm-config path") orelse "llvm-config";
    const version = trim(b.run(&.{ llvm_config, "--version" }));
    if (!std.mem.startsWith(u8, version, "22.")) @panic("LLVM 22 development package required");
    const include_dir = trim(b.run(&.{ llvm_config, "--includedir" }));
    const lib_dir = trim(b.run(&.{ llvm_config, "--libdir" }));
    const bindings = b.addTranslateC(.{
        .root_source_file = b.path("src/llvm_c.h"),
        .target = target,
        .optimize = optimize,
    });
    bindings.addSystemIncludePath(.{ .cwd_relative = include_dir });
    const probe = b.addExecutable(.{
        .name = "zdaslang-probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/probe.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    probe.root_module.addImport("llvm_c", bindings.createModule());
    probe.root_module.addLibraryPath(.{ .cwd_relative = lib_dir });
    probe.root_module.addRPath(.{ .cwd_relative = lib_dir });
    probe.root_module.linkSystemLibrary("LLVM-22", .{ .use_pkg_config = .no });
    b.installArtifact(probe);
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}
