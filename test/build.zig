const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("brace_expansion", .{ .target = target, .optimize = optimize });
    const consumer = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("consumer.zig"),
        .target = target,
        .optimize = optimize,
    }) });
    consumer.root_module.addImport("brace_expansion", dep.module("brace_expansion"));
    b.step("test", "Run the consumer test").dependOn(&b.addRunArtifact(consumer).step);
}
