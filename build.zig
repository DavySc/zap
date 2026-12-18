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
        .flags = &.{ "-std=c++20", "-O2", "-DREPLXX_STATIC" },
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

    // zig build check [-Dtarget=x86_64-windows]: compile everything, run
    // nothing. From another OS this is how to see that the Windows-only
    // tests still compile.
    const check_step = b.step("check", "Compile zap and its tests without running them");
    check_step.dependOn(&exe.step);
    check_step.dependOn(&unit.step);
}
