const std = @import("std");

// zig build [-Doptimize=ReleaseFast] -> zig-out/bin/zap-zig.exe
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const exe = b.addExecutable(.{
        .name = "zap",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .link_libcpp = true, // replxx is C++
        }),
    });

    const replxxSources = [_][]const u8{
        "vendor/replxx/src/replxx.cxx",
        "vendor/replxx/src/replxx_impl.cxx",
        "vendor/replxx/src/conversion.cxx",
        "vendor/replxx/src/escape.cxx",
        "vendor/replxx/src/history.cxx",
        "vendor/replxx/src/prompt.cxx",
        "vendor/replxx/src/terminal.cxx",
        "vendor/replxx/src/util.cxx",
        "vendor/replxx/src/windows.cxx",
        "vendor/replxx/src/ConvertUTF.cpp",
        "vendor/replxx/src/wcwidth.cpp",
    };
    exe.root_module.addCSourceFiles(.{
        .files = &replxxSources,
        // replxx keeps bold and underline as extra bits in a ReplxxColor, which
        // the sanitizer's enum check takes for a bad value and stops on
        .flags = &.{ "-std=c++20", "-O2", "-DREPLXX_STATIC", "-fno-sanitize=enum" },
    });
    exe.root_module.addIncludePath(b.path("vendor/replxx/include"));

    const run_step = b.step("run", "Run zap-zig");
    const run_cmd = b.addRunArtifact(exe);
    run_step.dependOn(&run_cmd.step);

    b.installArtifact(exe);

    // zig build test: unit tests, on any host (see src/tests.zig)
    const unit = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/tests.zig"),
            .target = target,
            .optimize = optimize,
            .link_libc = true,
        }),
    });
    const test_step = b.step("test", "Run the unit tests");
    test_step.dependOn(&b.addRunArtifact(unit).step);

    // zig build e2e: end-to-end tests that drive the built zap.exe (Windows
    // only; see test/e2e/run.zig)
    const e2e_target = b.resolveTargetQuery(.{ .cpu_arch = target.result.cpu.arch, .os_tag = .windows });
    const probe = b.addExecutable(.{
        .name = "probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/e2e/probe.zig"),
            .target = e2e_target,
            .optimize = .ReleaseSafe,
        }),
    });
    const e2e = b.addExecutable(.{
        .name = "e2e",
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/e2e/run.zig"),
            .target = e2e_target,
            .optimize = .ReleaseSafe,
            .link_libc = true,
        }),
    });
    const e2e_run = b.addRunArtifact(e2e);
    e2e_run.addArtifactArg(exe);
    e2e_run.addArtifactArg(probe);
    const e2e_step = b.step("e2e", "Run the end-to-end tests against the built zap.exe (Windows only)");
    e2e_step.dependOn(&e2e_run.step);

    // zig build check [-Dtarget=x86_64-windows]: compile everything, run
    // nothing. From another OS this is how to see that the Windows-only
    // tests still compile.
    const check_step = b.step("check", "Compile zap and its tests without running them");
    check_step.dependOn(&exe.step);
    check_step.dependOn(&unit.step);
    check_step.dependOn(&probe.step);
    check_step.dependOn(&e2e.step);
}
