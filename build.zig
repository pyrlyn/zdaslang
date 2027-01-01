const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    // A fresh lazy dependency causes the configurer to return and run again.
    // Register every CLI option before either lazyDependency, including those
    // used only by optional later targets, so that the first pass accepts them.
    const want_zjit = b.option(bool, "zjit-provider", "Build the optional strict native ZJIT provider") orelse false;
    const want_zgc = b.option(bool, "zgc-managed-probe", "Opt-in ZGC managed POD, never stock heap replacement") orelse false;
    const frontend_dir_option = b.option([]const u8, "frontend-library-dir", "Optional pinned upstream C++ adapter directory");
    const want_dispatch = b.option(bool, "context-dispatch", "Build static pinned Context instrumentation probe") orelse false;
    const benchmark_adapter = b.option([]const u8, "benchmark-adapter-dir", "Prebuilt Release frontend adapter directory");
    const context_benchmark_adapter = b.option([]const u8, "context-benchmark-adapter-dir", "Complete static Release Context adapter library directory");
    const llvm_config = b.option([]const u8, "llvm-config", "Installed LLVM 22 llvm-config path") orelse "llvm-config";
    const llvm_library_name = b.option([]const u8, "llvm-library-name", "Shared LLVM C library name as reported by llvm-config (default LLVM-22)") orelse "LLVM-22";
    if (want_dispatch and frontend_dir_option == null) @panic("context-dispatch requires -Dfrontend-library-dir");
    const provider_options = b.addOptions();
    provider_options.addOption(bool, "zjit_enabled", want_zjit);
    const zjit_module: ?*std.Build.Module = if (want_zjit) blk: {
        if (target.result.cpu.arch != b.graph.host.result.cpu.arch or target.result.os.tag != b.graph.host.result.os.tag) @panic("ZJIT provider probe is host-only");
        const targets = switch (target.result.cpu.arch) {
            .aarch64 => "aarch64",
            .x86_64 => "x86_64",
            else => @panic("ZJIT provider needs AArch64 or x86-64 host"),
        };
        const dep = b.lazyDependency("zjit", .{
            .target = target,
            .optimize = optimize,
            .targets = @as([]const u8, targets),
            .bc2jit = false,
            .validate = true,
        }) orelse return;
        break :blk dep.module("pyrlyn_jit");
    } else null;
    const zgc_step = b.step("test-zgc-managed", "Run isolated pinned ZGC RC managed-POD lifetime proof");
    const executor_step = b.step("test-zgc-executor", "Run isolated V5 verified executor and real controlled allocator refusal");
    const executor_build = b.step("managed-executor-probe", "Build dedicated opt-in V5 managed source probe");
    var executor_dep: ?*std.Build.Dependency = null;
    if (want_zgc) {
        if (target.result.ptrBitWidth() != 64 or target.result.cpu.arch != b.graph.host.result.cpu.arch or target.result.os.tag != b.graph.host.result.os.tag) @panic("managed ZGC proof is 64-bit host-only");
        const dep = b.lazyDependency("zgc", .{ .target = target, .optimize = optimize, .gc = @as([]const u8, "rc"), .leakcheck = true, .pool = false, .@"plain-malloc" = false }) orelse return;
        executor_dep = dep;
        const probe = b.addExecutable(.{
            .name = "zdaslang-zgc-managed-probe",
            .root_module = b.createModule(.{ .root_source_file = b.path("src/zgc_probe.zig"), .target = target, .optimize = optimize, .link_libc = true }),
        });
        probe.root_module.addImport("zgc", dep.module("zgc"));
        probe.root_module.addIncludePath(dep.path("."));
        probe.root_module.addCSourceFile(.{ .file = b.path("src/zgc_runtime_hooks.c"), .flags = &.{ "-std=c11", "-DRT_LEAKCHECK=1" } });
        probe.root_module.linkLibrary(dep.artifact("gc-rc"));
        const run = b.addRunArtifact(probe);
        run.has_side_effects = true;
        zgc_step.dependOn(&run.step);
    } else zgc_step.dependOn(&b.addFail("test-zgc-managed requires -Dzgc-managed-probe=true").step);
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
    if (executor_dep != null and frontend_dir_option != null and target.result.os.tag == .macos) {
        const dep = executor_dep.?;
        const fault = b.addLibrary(.{
            .name = "zdas-managed-fault",
            .linkage = .dynamic,
            .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libc = true }),
        });
        fault.root_module.addCSourceFile(.{ .file = b.path("src/managed_fault_darwin.c"), .flags = &.{"-std=c11"} });
        const exe = b.addExecutable(.{
            .name = "zdaslang-managed-executor-probe",
            .root_module = b.createModule(.{ .root_source_file = b.path("src/managed_executor_probe.zig"), .target = target, .optimize = optimize, .link_libc = true }),
        });
        exe.root_module.addImport("bridge_c", bridge_c.createModule());
        exe.root_module.addImport("zgc", dep.module("zgc"));
        exe.root_module.addIncludePath(dep.path("."));
        exe.root_module.addCSourceFile(.{ .file = b.path("src/zgc_runtime_hooks.c"), .flags = &.{ "-std=c11", "-DRT_LEAKCHECK=1" } });
        exe.root_module.linkLibrary(dep.artifact("gc-rc"));
        exe.root_module.linkLibrary(fault);
        exe.root_module.addRPathSpecial("@loader_path/../lib");
        const front = frontend_dir_option.?;
        exe.root_module.addLibraryPath(.{ .cwd_relative = front });
        exe.root_module.addRPath(.{ .cwd_relative = front });
        exe.root_module.linkSystemLibrary("zdaslang_frontend", .{ .use_pkg_config = .no });
        executor_build.dependOn(&b.addInstallArtifact(exe, .{}).step);
        executor_build.dependOn(&b.addInstallArtifact(fault, .{}).step);
        const run = b.addRunArtifact(exe);
        run.addArg("synthetic");
        run.has_side_effects = true;
        executor_step.dependOn(&run.step);
    } else {
        const err = b.addFail("managed executor probe requires -Dzgc-managed-probe=true, pinned -Dfrontend-library-dir, and Darwin controlled malloc edge");
        executor_step.dependOn(&err.step);
        executor_build.dependOn(&err.step);
    }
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
    probe.root_module.linkSystemLibrary(llvm_library_name, .{ .use_pkg_config = .no });
    b.installArtifact(probe);
    if (frontend_dir_option) |frontend_dir| {
        for ([_]struct { name: []const u8, path: []const u8 }{
            .{ .name = "zdaslang-frontend-probe", .path = "src/frontend_probe.zig" },
            .{ .name = "zdaslang-loop-probe", .path = "src/loop_probe.zig" },
            .{ .name = "zdaslang-dispatch-probe", .path = "src/dispatch_probe.zig" },
            .{ .name = "zdaslang", .path = "src/runner.zig" },
            .{ .name = "zdaslang-signed-probe", .path = "src/signed_probe.zig" },
            .{ .name = "zdaslang-integer-probe", .path = "src/integer_probe.zig" },
            .{ .name = "zdaslang-float-probe", .path = "src/float_probe.zig" },
            .{ .name = "zdaslang-double-probe", .path = "src/float_probe.zig" },
        }) |spec| {
            if ((std.mem.eql(u8, spec.name, "zdaslang-dispatch-probe") or std.mem.eql(u8, spec.name, "zdaslang")) and !want_dispatch) continue;
            const frontend_probe = b.addExecutable(.{
                .name = spec.name,
                .root_module = b.createModule(.{
                    .root_source_file = b.path(spec.path),
                    .target = target,
                    .optimize = optimize,
                    .link_libc = true,
                }),
            });
            frontend_probe.root_module.addImport("llvm_c", bindings.createModule());
            frontend_probe.root_module.addImport("bridge_c", bridge_c.createModule());
            frontend_probe.root_module.addOptions("provider_options", provider_options);
            if (std.mem.eql(u8, spec.path, "src/float_probe.zig")) {
                const fp_config = b.addOptions();
                fp_config.addOption(bool, "double", std.mem.eql(u8, spec.name, "zdaslang-double-probe"));
                frontend_probe.root_module.addOptions("float_options", fp_config);
            }

            if (zjit_module) |native| frontend_probe.root_module.addImport("pyrlyn_jit", native);
            frontend_probe.root_module.addLibraryPath(.{ .cwd_relative = lib_dir });
            frontend_probe.root_module.addRPath(.{ .cwd_relative = lib_dir });
            frontend_probe.root_module.linkSystemLibrary(llvm_library_name, .{ .use_pkg_config = .no });
            frontend_probe.root_module.addLibraryPath(.{ .cwd_relative = frontend_dir });
            frontend_probe.root_module.addRPath(.{ .cwd_relative = frontend_dir });
            frontend_probe.root_module.linkSystemLibrary("zdaslang_frontend", .{ .use_pkg_config = .no });
            b.installArtifact(frontend_probe);
            if (std.mem.eql(u8, spec.name, "zdaslang")) b.step("runner", "Build only the experimental selected-export CLI").dependOn(&b.addInstallArtifact(frontend_probe, .{}).step);
            if (std.mem.eql(u8, spec.name, "zdaslang-double-probe")) b.step("double-probe", "Build typed F64 source differential probe").dependOn(&b.addInstallArtifact(frontend_probe, .{}).step);
            if (std.mem.eql(u8, spec.name, "zdaslang-float-probe")) b.step("float-probe", "Build typed F32 source differential probe").dependOn(&b.addInstallArtifact(frontend_probe, .{}).step);
            if (std.mem.eql(u8, spec.name, "zdaslang-integer-probe")) b.step("integer-probe", "Build only the V9 integer source differential probe").dependOn(&b.addInstallArtifact(frontend_probe, .{}).step);
            if (std.mem.eql(u8, spec.name, "zdaslang-signed-probe")) b.step("signed-probe", "Build only signed source differential probe").dependOn(&b.addInstallArtifact(frontend_probe, .{}).step);
        }
    }

    const bench_step = b.step("benchmark-providers", "Build only the Release loop benchmark hosts");
    if (benchmark_adapter) |adapter_dir| {
        if (optimize != .fast) @panic("benchmark hosts require -Doptimize=fast");
        for ([_]bool{ true, false }) |use_llvm| {
            if (!use_llvm and zjit_module == null) continue;
            const config = b.addOptions();
            config.addOption(bool, "use_llvm", use_llvm);
            const host = b.addExecutable(.{
                .name = if (use_llvm) "zdaslang-loop-bench-llvm" else "zdaslang-loop-bench-zjit",
                .root_module = b.createModule(.{ .root_source_file = b.path("src/loop_bench.zig"), .target = target, .optimize = optimize, .link_libc = true }),
            });
            host.root_module.addImport("bridge_c", bridge_c.createModule());
            host.root_module.addOptions("benchmark_options", config);
            host.root_module.addLibraryPath(.{ .cwd_relative = adapter_dir });
            host.root_module.addRPath(.{ .cwd_relative = adapter_dir });
            host.root_module.linkSystemLibrary("zdaslang_frontend", .{ .use_pkg_config = .no });
            if (use_llvm) {
                host.root_module.addImport("llvm_c", bindings.createModule());
                host.root_module.addLibraryPath(.{ .cwd_relative = lib_dir });
                host.root_module.addRPath(.{ .cwd_relative = lib_dir });
                host.root_module.linkSystemLibrary(llvm_library_name, .{ .use_pkg_config = .no });
            } else host.root_module.addImport("pyrlyn_jit", zjit_module.?);
            bench_step.dependOn(&b.addInstallArtifact(host, .{}).step);
        }
    } else {
        bench_step.dependOn(&b.addFail("benchmark-providers requires -Dbenchmark-adapter-dir=<prebuilt Release adapter>").step);
    }

    const ctx_bench_step = b.step("benchmark-context", "Build matching Release Context-installed benchmark hosts");
    if (context_benchmark_adapter) |adapter_dir| {
        if (optimize != .fast) @panic("Context benchmark hosts require -Doptimize=fast");
        for ([_]bool{ true, false }) |use_llvm| {
            if (!use_llvm and zjit_module == null) continue;
            const config = b.addOptions();
            config.addOption(bool, "use_llvm", use_llvm);
            const host = b.addExecutable(.{
                .name = if (use_llvm) "zdaslang-context-bench-llvm" else "zdaslang-context-bench-zjit",
                .root_module = b.createModule(.{ .root_source_file = b.path("src/context_bench.zig"), .target = target, .optimize = optimize, .link_libc = true }),
            });
            host.root_module.addImport("bridge_c", bridge_c.createModule());
            host.root_module.addOptions("benchmark_options", config);
            host.root_module.addLibraryPath(.{ .cwd_relative = adapter_dir });
            host.root_module.addRPath(.{ .cwd_relative = adapter_dir });
            host.root_module.linkSystemLibrary("zdaslang_frontend", .{ .use_pkg_config = .no });
            if (use_llvm) {
                host.root_module.addImport("llvm_c", bindings.createModule());
                host.root_module.addLibraryPath(.{ .cwd_relative = lib_dir });
                host.root_module.addRPath(.{ .cwd_relative = lib_dir });
                host.root_module.linkSystemLibrary(llvm_library_name, .{ .use_pkg_config = .no });
            } else host.root_module.addImport("pyrlyn_jit", zjit_module.?);
            ctx_bench_step.dependOn(&b.addInstallArtifact(host, .{}).step);
        }
    } else ctx_bench_step.dependOn(&b.addFail("benchmark-context requires -Dcontext-benchmark-adapter-dir=<static Release adapter>").step);

    if (zjit_module) |native| {
        const fp = b.addExecutable(.{
            .name = "zdaslang-float-provider-probe",
            .root_module = b.createModule(.{ .root_source_file = b.path("src/float_provider_probe.zig"), .target = target, .optimize = optimize, .link_libc = true }),
        });
        fp.root_module.addImport("llvm_c", bindings.createModule());
        fp.root_module.addImport("pyrlyn_jit", native);
        fp.root_module.addLibraryPath(.{ .cwd_relative = lib_dir });
        fp.root_module.addRPath(.{ .cwd_relative = lib_dir });
        fp.root_module.linkSystemLibrary(llvm_library_name, .{ .use_pkg_config = .no });
        b.step("float-provider-probe", "Build isolated F32 provider feasibility probe").dependOn(&b.addInstallArtifact(fp, .{}).step);
    }

    if (zjit_module) |native| {
        const zjit_probe = b.addExecutable(.{
            .name = "zdaslang-zjit-probe",
            .root_module = b.createModule(.{
                .root_source_file = b.path("src/zjit_probe.zig"),
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        zjit_probe.root_module.addImport("bridge_c", bridge_c.createModule());
        zjit_probe.root_module.addImport("pyrlyn_jit", native);
        zjit_probe.root_module.addCSourceFile(.{ .file = b.path("src/bridge_fixture.c"), .flags = &.{"-std=c11"} });
        b.installArtifact(zjit_probe);
        const native_test = b.step("test-zjit-provider", "Run the strict standalone ZJIT provider proof");
        native_test.dependOn(&b.addRunArtifact(zjit_probe).step);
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
    const managed_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bridge_managed.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    const managed_test_step = b.step("test-managed-v5", "Run allocation-free synthetic V5 ownership validation");
    const managed_run = b.addRunArtifact(managed_tests);
    managed_test_step.dependOn(&managed_run.step);
    test_step.dependOn(&managed_run.step);
}

fn trim(s: []const u8) []const u8 {
    return std.mem.trim(u8, s, " \t\r\n");
}
