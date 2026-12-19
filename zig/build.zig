const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const macos_sdk = b.option([]const u8, "macos-sdk", "macOS SDK path, needed with an explicit macOS -Dtarget");
    // The Trebol runtime the window boots: the one of the trebol package the designer depends on.
    const runtime = b.option(std.Build.LazyPath, "runtime", "Folder with trebol.js and fonts/") orelse
        b.path("../node_modules/trebol/dist");

    const desktop = b.dependency("trebol_desktop", .{
        .target = target,
        .optimize = optimize,
        .runtime = runtime,
        .@"macos-sdk" = macos_sdk,
    });
    const version = b.addOptions();
    version.addOption([]const u8, "version", @import("build.zig.zon").version);

    // The window and the file API, without the app.
    const bare = b.addExecutable(.{
        .name = "trebol-designer-bare",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "host", .module = desktop.module("host") },
                .{ .name = "assets", .module = desktop.module("assets") },
            },
        }),
    });
    bare.root_module.addOptions("version", version);

    // The designer's app, without its tests, put at the end of the executable as a pack.
    const app = b.addWriteFiles().addCopyDirectory(b.path("../app"), "app", .{ .exclude_extensions = &.{".test.trb"} });
    const packer = b.addExecutable(.{
        .name = "pack_app",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/pack_app.zig"),
            .target = b.graph.host,
            .imports = &.{.{ .name = "pack", .module = b.dependency("trebol_desktop", .{}).module("pack") }},
        }),
    });
    const run = b.addRunArtifact(packer);
    run.addArtifactArg(bare);
    run.addDirectoryArg(app);
    const name = if (target.result.os.tag == .windows) "trebol-designer.exe" else "trebol-designer";
    const packed_exe = run.addOutputFileArg(name);
    run.addArg("Trebol designer");
    b.getInstallStep().dependOn(&b.addInstallBinFile(packed_exe, name).step);

    // `zig build probe`: the designer in a real window on a small project (src/probe.zig).
    const probe_options = b.addOptions();
    // the pack the designer carries, read from the end of the built executable
    probe_options.addOptionPath("app", packed_exe);
    const probe = b.addExecutable(.{
        .name = "probe",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/probe.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "host", .module = desktop.module("host") },
                .{ .name = "assets", .module = desktop.module("assets") },
            },
        }),
    });
    probe.root_module.addOptions("probe_options", probe_options);
    b.step("probe", "Show the designer in a window on a small project and check it").dependOn(&b.addRunArtifact(probe).step);

    // `zig build test`: the file API, with the cases of test/conformance/; no window.
    const cases = b.addOptions();
    cases.addOptionPath("path", b.path("../test/conformance/cases.json"));
    const test_step = b.step("test", "Run the unit tests and the conformance cases");
    for ([_][]const u8{ "src/api.zig", "src/conformance.zig" }) |root| {
        const m = b.createModule(.{ .root_source_file = b.path(root), .target = target, .optimize = optimize });
        m.addOptions("cases", cases);
        test_step.dependOn(&b.addRunArtifact(b.addTest(.{ .root_module = m })).step);
    }
}
