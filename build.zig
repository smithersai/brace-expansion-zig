const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const lib = b.addModule("brace_expansion", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    const matcher = b.dependency("balanced_match", .{ .target = target, .optimize = optimize });
    lib.addImport("balanced_match", matcher.module("balanced_match"));
    const tests = b.addTest(.{ .root_module = lib });
    b.step("test", "Run expansion and ownership tests").dependOn(&b.addRunArtifact(tests).step);
    const differential = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("test/differential.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    differential.root_module.addImport("brace_expansion", lib);
    b.step("differential", "Compare the generated npm corpus").dependOn(&b.addRunArtifact(differential).step);
}
