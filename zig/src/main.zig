//! trebol-designer: the designer for the Trebol project in a folder, in a native window, one file with
//! nothing else to install (no Node.js, no Python).
//!
//!   trebol-designer [folder] [--version]
//!
//! The folder is the current one unless given. The designer's app travels inside this executable, as a
//! pack at its end (build.zig puts it there); the window is trebol-desktop's host, and the page's
//! requests for the project's files are answered here (bridge.zig, api.zig), with no port open.
//! With TREBOL_DEBUG set, the webview's developer tools are on.

const std = @import("std");
const host = @import("host");
const assets = @import("assets");
const bridge = @import("bridge.zig");
const version = @import("version").version;
const Io = std.Io;

const usage = "usage: trebol-designer [folder] [--version]\n";

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    var folder: ?[]const u8 = null;
    for (args[1..]) |a| {
        if (std.mem.eql(u8, a, "--version") or std.mem.eql(u8, a, "-v")) {
            try Io.File.stdout().writeStreamingAll(io, version ++ "\n");
            return 0;
        }
        if (folder != null or (a.len > 0 and a[0] == '-')) {
            std.debug.print(usage, .{});
            return 2;
        }
        folder = a;
    }
    const given = folder orelse ".";
    const root = Io.Dir.cwd().realPathFileAlloc(io, given, arena) catch {
        std.debug.print("trebol-designer: no folder {s}\n", .{given});
        return 1;
    };
    const stat = Io.Dir.cwd().statFile(io, root, .{}) catch null;
    if (stat == null or stat.?.kind != .directory) {
        std.debug.print("trebol-designer: {s} is not a folder\n", .{root});
        return 1;
    }

    const self = try std.process.executablePathAlloc(io, arena);
    const self_z = try arena.dupeSentinel(u8, self, 0);
    const title = try std.fmt.allocPrintSentinel(arena, "Trebol designer - {s}", .{std.fs.path.basename(root)}, 0);
    const debug: c_int = if (init.environ_map.get("TREBOL_DEBUG") != null) 1 else 0;
    const h = host.trebol_desktop_open(self_z, title, 1400, 900, debug) orelse {
        std.debug.print("trebol-designer: this executable carries no designer (build it with zig build)\n", .{});
        return 1;
    };
    _ = host.trebol_desktop_init(h, assets.fetch_shim);
    const ctx = try arena.create(bridge.Context);
    ctx.* = .{ .io = io, .host = h, .root = root };
    _ = host.trebol_desktop_bind(h, bridge.onCall, ctx);
    std.debug.print("trebol-designer: designing {s}\n", .{root});
    _ = host.trebol_desktop_run(h);
    host.trebol_desktop_close(h);
    return 0;
}
