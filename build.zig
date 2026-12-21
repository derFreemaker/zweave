const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const build_simple_example = b.option(bool, "simple", "builds simple example") orelse true;
    const build_worst_case = b.option(bool, "worst_case", "builds worst_case usage") orelse true;

    const zttio_mod = b.dependency("zttio", .{
        .target = target,
        .optimize = optimize,
    }).module("zttio");

    const uucode_mod = b.dependency("uucode", .{
        .target = target,
        .optimize = optimize,
        .fields = @as([]const []const u8, &.{
            // NOTE(freemaker): building with this field causes a compile issue
            // "wcwidth_standalone",
            "east_asian_width",
            "grapheme_break",
            "general_category",
            "is_emoji_presentation",
            "uppercase_mapping",
        }),
    }).module("uucode");

    const tracy = b.dependency("tracy", .{
        .target = target,
        .optimize = optimize,

        .enabled = b.option(
            bool,
            "tracy",
            "Build with Tracy support.",
        ) orelse false,
    });
    const tracy_mod = tracy.module("tracy");

    const zweave_mod = b.addModule("zweave", .{
        .target = target,
        .optimize = optimize,

        .root_source_file = b.path("src/root.zig"),
        .imports = &.{
            .{ .name = "tracy", .module = tracy_mod },

            .{ .name = "zttio", .module = zttio_mod },
            .{ .name = "uucode", .module = uucode_mod },
        },
    });

    const zweave_mod_tests = b.addTest(.{
        .root_module = zweave_mod,
    });

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&b.addRunArtifact(zweave_mod_tests).step);

    if (build_simple_example) {
        const simple_example_mod = b.createModule(.{
            .target = target,
            .optimize = optimize,

            .root_source_file = b.path("examples/simple_example.zig"),
            .imports = &.{
                .{ .name = "tracy", .module = tracy_mod },

                .{ .name = "zttio", .module = zttio_mod },
                .{ .name = "zweave", .module = zweave_mod },
            },
        });

        const simple_example = b.addExecutable(.{
            .name = "simple_example",
            .root_module = simple_example_mod,
        });
        b.installArtifact(simple_example);
        // const simple_example_asm = b.addInstallBinFile(simple_example.getEmittedAsm(), "simple_example_asm.s");
        // b.getInstallStep().dependOn(&simple_example_asm.step);
    }

    if (build_worst_case) {
        const worst_case_mod = b.createModule(.{
            .target = target,
            .optimize = optimize,

            .root_source_file = b.path("examples/worst_case.zig"),
            .imports = &.{
                .{ .name = "tracy", .module = tracy_mod },

                .{ .name = "zttio", .module = zttio_mod },
                .{ .name = "zweave", .module = zweave_mod },
            },
        });

        const worst_case = b.addExecutable(.{
            .name = "worst_case",
            .root_module = worst_case_mod,
        });
        b.installArtifact(worst_case);
        // const worst_case_asm = b.addInstallBinFile(worst_case.getEmittedAsm(), "worst_case_asm.s");
        // b.getInstallStep().dependOn(&worst_case_asm.step);
    }
}
