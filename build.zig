const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const Linkage = enum { static, dynamic, both };
    const linkage = b.option(Linkage, "linkage", "Library linkage: static, dynamic, or both") orelse .static;

    const zfetch_mod = b.addModule("zfetch", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    // C-ABI static & dynamic library targets
    const lib_step = b.step("lib", "Build libzfetch C-ABI library");

    const build_static = linkage == .static or linkage == .both;
    const build_dynamic = linkage == .dynamic or linkage == .both;

    var static_lib_for_test: ?*std.Build.Step.Compile = null;

    if (build_static) {
        const mod = b.createModule(.{
            .root_source_file = b.path("src/c_api.zig"),
            .target = target,
            .optimize = optimize,
            .pic = true,
        });
        const lib = b.addLibrary(.{
            .name = "zfetch",
            .linkage = .static,
            .root_module = mod,
        });
        lib.installHeader(b.path("include/zfetch.h"), "zfetch.h");
        const inst = b.addInstallArtifact(lib, .{});
        lib_step.dependOn(&inst.step);
        b.getInstallStep().dependOn(&inst.step);
        static_lib_for_test = lib;
    }

    if (build_dynamic) {
        const mod = b.createModule(.{
            .root_source_file = b.path("src/c_api.zig"),
            .target = target,
            .optimize = optimize,
            .pic = true,
            .link_libc = true,
        });
        const lib = b.addLibrary(.{
            .name = "zfetch",
            .linkage = .dynamic,
            .root_module = mod,
        });
        lib.installHeader(b.path("include/zfetch.h"), "zfetch.h");
        const inst = b.addInstallArtifact(lib, .{});
        lib_step.dependOn(&inst.step);
        b.getInstallStep().dependOn(&inst.step);
    }

    // 5-layer test suite
    const test_step = b.step("test", "Run all 5 layers of the WHATWG Fetch conformance suite");

    const test_files = [_][]const u8{
        "tests/headers_test.zig",
        "tests/spec_units_test.zig",
        "tests/http_conformance_test.zig",
        "tests/security_test.zig",
    };

    for (test_files) |tf| {
        const t_mod = b.createModule(.{
            .root_source_file = b.path(tf),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "zfetch", .module = zfetch_mod }},
        });
        const t = b.addTest(.{ .root_module = t_mod });
        const run_t = b.addRunArtifact(t);
        test_step.dependOn(&run_t.step);
    }

    // Layer 5: C-ABI integration test
    const c_test_step = b.step("test-c", "Run C-ABI integration test");
    const c_static = static_lib_for_test orelse blk: {
        const mod = b.createModule(.{
            .root_source_file = b.path("src/c_api.zig"),
            .target = target,
            .optimize = optimize,
            .pic = true,
        });
        break :blk b.addLibrary(.{
            .name = "zfetch",
            .linkage = .static,
            .root_module = mod,
        });
    };

    const c_exe_mod = b.createModule(.{
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    c_exe_mod.addCSourceFile(.{
        .file = b.path("tests/c_abi_test.c"),
        .flags = &.{ "-std=c11", "-Wall", "-Wextra", "-Werror" },
    });
    c_exe_mod.addIncludePath(b.path("include"));
    c_exe_mod.linkLibrary(c_static);

    const c_exe = b.addExecutable(.{
        .name = "zfetch_c_abi_test",
        .root_module = c_exe_mod,
    });
    const run_c = b.addRunArtifact(c_exe);
    c_test_step.dependOn(&run_c.step);
    test_step.dependOn(&run_c.step);
}
