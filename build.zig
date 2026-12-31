const std = @import("std");

/// 构建 FreeHand-Custom 的 Zig sidecar 运行时与单元测试。
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    //  lifetime 核心模块，供可执行文件与测试共用。
    const runtime = b.createModule(.{
        .root_source_file = b.path("src/runtime.zig"),
        .target = target,
        .optimize = optimize,
    });

    // sidecar 可执行文件：由 Electron 主进程按需拉起。
    const exe = b.addExecutable(.{
        .name = "freehand-plugin-sidecar",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{.{ .name = "runtime", .module = runtime }},
        }),
    });
    b.installArtifact(exe);

    const run_step = b.step("run", "启动 Zig sidecar 运行时");
    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_step.dependOn(&run_cmd.step);

    // 核心模块单元测试。
    const unit_tests = b.addTest(.{
        .root_module = runtime,
    });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "运行 sidecar 单元测试");
    test_step.dependOn(&run_unit_tests.step);
}
