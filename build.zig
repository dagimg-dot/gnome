const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const gnome = b.addModule("gnome", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });

    const tests = b.addTest(.{ .root_module = gnome });
    b.step("test", "Run the tests").dependOn(&b.addRunArtifact(tests).step);

    // What this desktop is set to, followed until Ctrl+C.
    const show = b.addExecutable(.{ .name = "gnome-settings", .root_module = b.createModule(.{
        .root_source_file = b.path("src/show.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{.{ .name = "gnome", .module = gnome }},
    }) });
    const run = b.addRunArtifact(show);
    b.step("show", "Print this desktop's settings, and each change").dependOn(&run.step);
    b.step("check", "Compile everything").dependOn(&show.step);
}
