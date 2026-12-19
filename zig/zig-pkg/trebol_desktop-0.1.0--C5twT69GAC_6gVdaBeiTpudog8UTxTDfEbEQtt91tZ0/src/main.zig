//! trebol-desktop: shows a Trebol app in a native window.
//!
//!   trebol-desktop <app-folder | app.pack> [title] [--server <url>] [--stdio]
//!                  [--width <px>] [--height <px>]
//!   trebol-desktop pack <app-folder> <output> [title] [--from <executable>]
//!
//! The folder holds app.trb and whatever it loads. `pack` makes the app one
//! file (pack.zig), by the output's name:
//!
//!   Name.app   a macOS application bundle: this executable in Contents/MacOS,
//!              the pack in Contents/Resources (a bundle can be signed)
//!   name.pack  the pack alone, for `trebol-desktop name.pack` or Python
//!   anything   a copy of this executable with the pack at its end: a single
//!              file that shows the app (Linux and Windows; on macOS it runs
//!              but cannot be signed, so make a .app there)
//!
//! --server <url> makes the app a client of a remote server: the page's
//! requests to its own origin (fetch, XMLHttpRequest, WebSocket) go to that
//! address unless they ask for a file of the app. The server must allow the
//! app's origin (CORS). A packed app takes it too.
//!
//! --stdio lets a parent process answer the app's calls through this
//! process's standard input and output (stdio.zig): how Node.js shows an app.
//!
//! --width and --height give the window's size (960 by 680 unless said).
//!
//! --from takes another build of trebol-desktop instead of this one, such as
//! the Windows one to make a Windows app on a Mac. An executable that carries
//! a pack (or sits in a bundle with one) shows its app whatever its arguments.
//! With TREBOL_DEBUG set, the webview's developer tools are on and the
//! app's origin (files.zig) goes to stderr.

const std = @import("std");
const builtin = @import("builtin");
const host = @import("host.zig");
const assets = @import("assets");
const pack = @import("pack.zig");
const stdio = @import("stdio.zig");
const Io = std.Io;

const usage =
    \\usage: trebol-desktop <app-folder | app.pack> [title] [--server <url>] [--stdio]
    \\                      [--width <px>] [--height <px>]
    \\       trebol-desktop pack <app-folder> <output> [title] [--from <executable>]
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const all = try init.minimal.args.toSlice(arena);
    if (all.len > 1 and std.mem.eql(u8, all[1], "pack")) return packCommand(init.io, arena, all[2..]);
    // --server <url> can stand anywhere; the rest is the app and its title
    var rest: std.ArrayList([:0]const u8) = .empty;
    var server: ?[]const u8 = null;
    var piped = false;
    var width: c_int = 960;
    var height: c_int = 680;
    var i: usize = 0;
    while (i < all.len) : (i += 1) {
        if (i > 0 and std.mem.eql(u8, all[i], "--stdio")) {
            piped = true;
        } else if (i > 0 and (std.mem.eql(u8, all[i], "--width") or std.mem.eql(u8, all[i], "--height"))) {
            const n = if (i + 1 < all.len) std.fmt.parseInt(c_int, all[i + 1], 10) catch 0 else 0;
            if (n < 100 or n > 16384) {
                std.debug.print("trebol-desktop: {s} takes a size in pixels, 100 to 16384\n", .{all[i]});
                return 2;
            }
            if (all[i][2] == 'w') width = n else height = n;
            i += 1;
        } else if (i > 0 and std.mem.eql(u8, all[i], "--server")) {
            if (i + 1 >= all.len) {
                std.debug.print("trebol-desktop: --server needs an address\n", .{});
                return 2;
            }
            i += 1;
            server = all[i];
        } else try rest.append(arena, all[i]);
    }
    const args = rest.items;
    var remote: ?[:0]const u8 = null;
    if (server) |url| {
        remote = serverInit(arena, url) catch {
            std.debug.print("trebol-desktop: --server takes an http:// or https:// address, got {s}\n", .{url});
            return 2;
        };
    }
    const debug: c_int = if (init.environ_map.get("TREBOL_DEBUG") != null) 1 else 0;
    const h = carried(init.io, arena, debug) orelse open: {
        if (args.len < 2) {
            std.debug.print(usage, .{});
            return 2;
        }
        const title: [:0]const u8 = if (args.len > 2) args[2] else "";
        break :open host.trebol_desktop_open(args[1], title, width, height, debug) orelse {
            std.debug.print("trebol-desktop: cannot open {s}\n", .{args[1]});
            return 1;
        };
    };
    if (remote) |js| _ = host.trebol_desktop_init(h, js);
    if (piped) return stdio.serve(init.io, h);
    if (debug != 0) std.debug.print("{s}\n", .{host.trebol_desktop_url(h)});
    _ = host.trebol_desktop_run(h);
    host.trebol_desktop_close(h);
    return 0;
}

/// The script that sends the page's network to `url`: its address as a
/// string, then the shim. Only a plain http(s) address passes, so nothing in
/// it can leave the string.
fn serverInit(arena: std.mem.Allocator, url: []const u8) ![:0]const u8 {
    if (!std.mem.startsWith(u8, url, "http://") and !std.mem.startsWith(u8, url, "https://")) return error.BadAddress;
    for (url) |c| if (c <= ' ' or c == '"' or c == '\\' or c == '<' or c == '>' or c == 0x7f) return error.BadAddress;
    const joined = try std.mem.concat(arena, u8, &.{ "window.__trebol_server = \"", url, "\";\n", assets.server_shim, "\x00" });
    return joined[0 .. joined.len - 1 :0];
}

/// The app this executable carries: a pack at its own end, or in the bundle's
/// Contents/Resources/app.pack when it runs from a macOS .app.
fn carried(io: Io, arena: std.mem.Allocator, debug: c_int) ?*host.Host {
    const self = std.process.executablePathAlloc(io, arena) catch return null;
    if (host.trebol_desktop_open(self, "", 960, 680, debug)) |h| return h;
    if (builtin.os.tag != .macos) return null;
    const dir = std.fs.path.dirname(self) orelse return null;
    if (!std.mem.eql(u8, std.fs.path.basename(dir), "MacOS")) return null;
    // Contents/Resources/app.pack, spelled so: the app's origin takes its
    // name from the bundle around that path (files.zig).
    const contents = std.fs.path.dirname(dir) orelse return null;
    const bundled = std.fs.path.joinZ(arena, &.{ contents, "Resources", "app.pack" }) catch return null;
    return host.trebol_desktop_open(bundled, "", 960, 680, debug);
}

fn packCommand(io: Io, arena: std.mem.Allocator, args: []const [:0]const u8) !u8 {
    var positional: std.ArrayList([]const u8) = .empty;
    var from: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--from") and i + 1 < args.len) {
            i += 1;
            from = args[i];
        } else try positional.append(arena, args[i]);
    }
    if (positional.items.len < 2 or positional.items.len > 3) {
        std.debug.print(usage, .{});
        return 2;
    }
    const p = positional.items;
    packApp(io, arena, p[0], p[1], if (p.len == 3) p[2] else "", from) catch |e| {
        if (e != error.Reported) std.debug.print("trebol-desktop pack: {s}\n", .{@errorName(e)});
        return 1;
    };
    return 0;
}

/// Everything allocated here goes to the arena, freed when the process ends.
fn packApp(io: Io, arena: std.mem.Allocator, folder: []const u8, output: []const u8, title: []const u8, from: ?[]const u8) !void {
    const cwd = Io.Dir.cwd();
    var app = cwd.openDir(io, folder, .{ .iterate = true }) catch |e| {
        std.debug.print("trebol-desktop pack: cannot open folder {s}: {s}\n", .{ folder, @errorName(e) });
        return error.Reported;
    };
    defer app.close(io);
    app.access(io, "app.trb", .{}) catch {
        std.debug.print("trebol-desktop pack: {s} has no app.trb\n", .{folder});
        return error.Reported;
    };

    if (std.mem.endsWith(u8, output, ".pack")) return writeFile(io, arena, output, "", app, title, false);

    // The executable, without the app it may already carry.
    const exe_path = from orelse try std.process.executablePathAlloc(io, arena);
    const exe = try cwd.readFileAlloc(io, exe_path, arena, .limited(1 << 31));
    const bare = if (try pack.find(arena, exe)) |p| exe[0..p.start] else exe;

    if (!std.mem.endsWith(u8, output, ".app")) return writeFile(io, arena, output, bare, app, title, true);

    const name = std.fs.path.stem(output);
    const contents = try std.fs.path.join(arena, &.{ output, "Contents" });
    const macos_dir = try std.fs.path.join(arena, &.{ contents, "MacOS" });
    const resources = try std.fs.path.join(arena, &.{ contents, "Resources" });
    try cwd.createDirPath(io, macos_dir);
    try cwd.createDirPath(io, resources);
    try writeFile(io, arena, try std.fs.path.join(arena, &.{ macos_dir, name }), bare, null, title, true);
    try writeFile(io, arena, try std.fs.path.join(arena, &.{ resources, "app.pack" }), "", app, title, false);
    const plist = try std.fmt.allocPrint(arena, info_plist, .{
        try xml(arena, name),
        try xml(arena, if (title.len > 0) title else name),
        try bundleId(arena, name),
    });
    try cwd.writeFile(io, .{ .sub_path = try std.fs.path.join(arena, &.{ contents, "Info.plist" }), .data = plist });
}

/// Writes `head`, then the app's pack when `app` is given.
fn writeFile(io: Io, gpa: std.mem.Allocator, path: []const u8, head: []const u8, app: ?Io.Dir, title: []const u8, executable: bool) !void {
    var file = try Io.Dir.cwd().createFile(io, path, .{ .permissions = if (executable) .executable_file else .default_file });
    defer file.close(io);
    var buf: [64 << 10]u8 = undefined;
    var w = file.writer(io, &buf);
    try w.interface.writeAll(head);
    if (app) |dir| try pack.write(io, gpa, dir, title, &w.interface);
    try w.interface.flush();
}

fn xml(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (text) |c| try out.appendSlice(arena, switch (c) {
        '<' => "&lt;",
        '>' => "&gt;",
        '&' => "&amp;",
        else => &.{c},
    });
    return out.items;
}

/// A bundle identifier holds only letters, digits, - and .
fn bundleId(arena: std.mem.Allocator, name: []const u8) ![]const u8 {
    const id = try arena.dupe(u8, name);
    for (id) |*c| if (!std.ascii.isAlphanumeric(c.*) and c.* != '.') {
        c.* = '-';
    };
    return id;
}

const info_plist =
    \\<?xml version="1.0" encoding="UTF-8"?>
    \\<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    \\<plist version="1.0">
    \\<dict>
    \\  <key>CFBundleExecutable</key><string>{s}</string>
    \\  <key>CFBundleName</key><string>{s}</string>
    \\  <key>CFBundleIdentifier</key><string>app.trebol.{s}</string>
    \\  <key>CFBundlePackageType</key><string>APPL</string>
    \\  <key>CFBundleVersion</key><string>1</string>
    \\  <key>NSHighResolutionCapable</key><true/>
    \\</dict>
    \\</plist>
    \\
;
