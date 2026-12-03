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
    const bridge_c = b.addTranslateC(.{
        .root_source_file = b.path("src/bridge_c.h"),
        .target = target,
        .optimize = optimize,
    });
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
    probe.root_module.addImport("bridge_c", bridge_c.createModule());
    probe.root_module.addCSourceFile(.{ .file = b.path("src/bridge_fixture.c"), .flags = &.{"-std=c11"} });
    probe.root_module.addLibraryPath(.{ .cwd_relative = lib_dir });
    probe.root_module.addRPath(.{ .cwd_relative = lib_dir });
    probe.root_module.linkSystemLibrary("LLVM-22", .{ .use_pkg_config = .no });
    b.installArtifact(probe);
    if (b.option([]const u8, "frontend-library-dir", "Optional pinned upstream C++ adapter directory")) |frontend_dir| {
        const frontend_probe = b.addExecutable(.{
            .name = "zdaslang-frontend-probe",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/frontend_probe.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        frontend_probe.root_module.addImport("llvm_c", bindings.createModule());
        frontend_probe.root_module.addImport("bridge_c", bridge_c.createModule());
        frontend_probe.root_module.addLibraryPath(.{ .cwd_relative = lib_dir });
        frontend_probe.root_module.addRPath(.{ .cwd_relative = lib_dir });
        frontend_probe.root_module.linkSystemLibrary("LLVM-22", .{ .use_pkg_config = .no });
        frontend_probe.root_module.addLibraryPath(.{ .cwd_relative = frontend_dir });
        frontend_probe.root_module.addRPath(.{ .cwd_relative = frontend_dir });
        frontend_probe.root_module.linkSystemLibrary("zdaslang_frontend", .{ .use_pkg_config = .no });
        b.installArtifact(frontend_probe);
    }

    const bridge_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bridge.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    bridge_tests.root_module.addImport("bridge_c", bridge_c.createModule());
    bridge_tests.root_module.addCSourceFile(.{ .file = b.path("src/bridge_fixture.c"), .flags = &.{"-std=c11"} });
    const test_step = b.step("test", "Run the bridge validation tests");
    test_step.dependOn(&b.addRunArtifact(bridge_tests).step);
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}
