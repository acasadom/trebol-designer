//! Run by build.zig on the machine that builds: pack_app <executable> <app-folder> <output> <title>
//! writes the executable with the app's pack at its end (trebol-desktop's pack.zig), the one file that
//! shows the designer.

const std = @import("std");
const pack = @import("pack");
const Io = std.Io;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 5) {
        std.debug.print("usage: pack_app <executable> <app-folder> <output> <title>\n", .{});
        return 2;
    }
    const cwd = Io.Dir.cwd();
    const exe = try cwd.readFileAlloc(io, args[1], arena, .limited(1 << 31));
    var app = try cwd.openDir(io, args[2], .{ .iterate = true });
    defer app.close(io);
    var file = try cwd.createFile(io, args[3], .{ .permissions = .executable_file });
    defer file.close(io);
    var buf: [64 << 10]u8 = undefined;
    var w = file.writer(io, &buf);
    try w.interface.writeAll(exe);
    try pack.write(io, arena, app, args[4], &w.interface);
    try w.interface.flush();
    return 0;
}
