//! The files the webview asks for, answered without a server.
//!
//! Trebol loads app.trb with fetch, imports JavaScript modules and fonts by
//! URL, so the page needs a real origin: file:// blocks all of that. Each
//! system's webview lets the host answer the requests of one origin itself
//! (src/scheme/), and every answer comes from here:
//!
//!   <origin>/            the page that boots Trebol (embedded)
//!   <origin>/trebol.js   the runtime, its fonts, desktop.js (embedded)
//!   <origin>/<path>      anything else, from the app: its folder, or a
//!                        pack (pack.zig) read whole at the start
//!
//! The origin is trebol://<name>/ on macOS and Linux, and
//! https://<name>.trebol/ on Windows, where WebView2 only lets a host answer
//! for http and https. <name> comes from the app's file name, so it is the
//! same every run: what the page stores (localStorage, IndexedDB) is there
//! the next time, and two apps opened from one program do not share it.
//! No port is opened, so nothing outside the window can read the app.

const std = @import("std");
const builtin = @import("builtin");
const assets = @import("assets");
const pack = @import("pack.zig");
const Io = std.Io;

pub const Files = struct {
    io: Io,
    gpa: std.mem.Allocator,
    app: union(enum) {
        dir: Io.Dir,
        /// The pack, and the file's bytes it points into.
        pack: struct { pack: pack.Pack, bytes: []u8 },
    },
    /// The origin with a final slash, zero-terminated for the webview.
    url: [:0]u8,
};

/// The app is the folder at app_path, or the pack in the file there (a .pack
/// file, or an executable with a pack at its end); error.NoPack when that
/// file holds none.
pub fn open(io: Io, gpa: std.mem.Allocator, app_path: []const u8) !*Files {
    const f = try gpa.create(Files);
    errdefer gpa.destroy(f);
    f.io = io;
    f.gpa = gpa;
    f.app = if (Io.Dir.cwd().openDir(io, app_path, .{})) |dir| .{ .dir = dir } else |e| switch (e) {
        error.NotDir => app: {
            const bytes = try Io.Dir.cwd().readFileAlloc(io, app_path, gpa, .limited(1 << 31));
            errdefer gpa.free(bytes);
            const p = try pack.find(gpa, bytes) orelse return error.NoPack;
            break :app .{ .pack = .{ .pack = p, .bytes = bytes } };
        },
        else => return e,
    };
    errdefer switch (f.app) {
        .dir => |d| d.close(io),
        .pack => |p| {
            p.pack.deinit(gpa);
            gpa.free(p.bytes);
        },
    };
    var name_buf: [63]u8 = undefined;
    f.url = try origin(gpa, originName(&name_buf, app_path));
    return f;
}

fn origin(gpa: std.mem.Allocator, name: []const u8) ![:0]u8 {
    return if (builtin.os.tag == .windows)
        std.fmt.allocPrintSentinel(gpa, "https://{s}.trebol/", .{name}, 0)
    else
        std.fmt.allocPrintSentinel(gpa, "trebol://{s}/", .{name}, 0);
}

/// The title the pack carries, or "" (a folder carries none).
pub fn title(f: *Files) []const u8 {
    return switch (f.app) {
        .dir => "",
        .pack => |p| p.pack.title,
    };
}

/// The name in the origin: the app's file name without its extension, as a
/// host name (lower case letters, digits and -), or "app". A bundle's pack,
/// Name.app/Contents/Resources/app.pack, takes the bundle's name.
pub fn originName(buf: *[63]u8, app_path: []const u8) []const u8 {
    var p = std.mem.trimEnd(u8, app_path, "/\\");
    const sep = std.fs.path.sep_str;
    const bundled = "Contents" ++ sep ++ "Resources" ++ sep ++ "app.pack";
    if (std.mem.endsWith(u8, p, bundled)) p = std.mem.trimEnd(u8, p[0 .. p.len - bundled.len], "/\\");
    const base = std.fs.path.basename(p);
    const stem = base[0 .. std.mem.findScalarLast(u8, base, '.') orelse base.len];
    var n: usize = 0;
    for (stem) |c| {
        if (n == buf.len) break;
        if (std.ascii.isAlphanumeric(c)) {
            buf[n] = std.ascii.toLower(c);
            n += 1;
        } else if (n > 0 and buf[n - 1] != '-') {
            buf[n] = '-';
            n += 1;
        }
    }
    while (n > 0 and buf[n - 1] == '-') n -= 1;
    return if (n == 0) "app" else buf[0..n];
}

/// An answer for the webview. `owned` is set when `body` must be given back
/// with trebol_files_release.
pub const Reply = extern struct {
    body: [*]const u8 = "",
    len: usize = 0,
    mime: [*:0]const u8 = "text/plain; charset=utf-8",
    owned: bool = false,
};

/// Fills `out` with the file `url` names and returns 200, or 404 when the
/// URL is not the app's or names no file. Runs on the window's thread.
pub export fn trebol_files_get(f: *Files, url: [*]const u8, len: usize, out: *Reply) c_int {
    out.* = .{};
    var buf: [1024]u8 = undefined;
    const name = path(f.url, url[0..len], &buf) orelse return 404;
    out.mime = contentType(name);
    if (assets.find(name)) |body| {
        out.body = body.ptr;
        out.len = body.len;
        return 200;
    }
    if (!safe(name)) return 404;
    switch (f.app) {
        .pack => |p| {
            const body = p.pack.file(name) orelse return 404;
            out.body = body.ptr;
            out.len = body.len;
        },
        .dir => |dir| {
            const body = dir.readFileAlloc(f.io, name, f.gpa, .limited(64 << 20)) catch return 404;
            out.body = body.ptr;
            out.len = body.len;
            out.owned = true;
        },
    }
    return 200;
}

pub export fn trebol_files_release(f: *Files, reply: *Reply) void {
    if (reply.owned) f.gpa.free(reply.body[0..reply.len]);
    reply.* = .{};
}

/// The file a URL of the origin names, percent escapes decoded, with
/// index.html for the origin itself; null when the URL is not the origin's.
fn path(base: []const u8, url: []const u8, buf: []u8) ?[]const u8 {
    if (!std.ascii.startsWithIgnoreCase(url, base)) return null;
    const rest = url[base.len..];
    const raw = rest[0 .. std.mem.findAny(u8, rest, "?#") orelse rest.len];
    if (raw.len == 0) return "index.html";
    if (raw.len > buf.len) return null;
    var n: usize = 0;
    var i: usize = 0;
    while (i < raw.len) : (n += 1) {
        if (raw[i] == '%') {
            if (i + 2 >= raw.len) return null;
            buf[n] = std.fmt.parseInt(u8, raw[i + 1 .. i + 3], 16) catch return null;
            i += 3;
        } else {
            buf[n] = raw[i];
            i += 1;
        }
    }
    return buf[0..n];
}

/// No way out of the app's folder: no absolute paths, no "..", no backslashes.
fn safe(name: []const u8) bool {
    if (name.len == 0 or name[0] == '/' or std.mem.findAny(u8, name, "\\\x00") != null) return false;
    var parts = std.mem.splitScalar(u8, name, '/');
    while (parts.next()) |p| if (std.mem.eql(u8, p, "..") or p.len == 0) return false;
    return true;
}

fn contentType(name: []const u8) [*:0]const u8 {
    const ext = std.fs.path.extension(name);
    const table = [_]struct { []const u8, [*:0]const u8 }{
        .{ ".html", "text/html; charset=utf-8" },
        .{ ".js", "text/javascript; charset=utf-8" },
        .{ ".mjs", "text/javascript; charset=utf-8" },
        .{ ".css", "text/css; charset=utf-8" },
        .{ ".json", "application/json" },
        .{ ".svg", "image/svg+xml" },
        .{ ".png", "image/png" },
        .{ ".jpg", "image/jpeg" },
        .{ ".jpeg", "image/jpeg" },
        .{ ".gif", "image/gif" },
        .{ ".webp", "image/webp" },
        .{ ".ico", "image/x-icon" },
        .{ ".wasm", "application/wasm" },
        .{ ".woff2", "font/woff2" },
    };
    for (table) |row| if (std.ascii.eqlIgnoreCase(ext, row[0])) return row[1];
    return "text/plain; charset=utf-8";
}

test originName {
    var buf: [63]u8 = undefined;
    const sep = std.fs.path.sep_str;
    try std.testing.expectEqualStrings("hello", originName(&buf, "examples" ++ sep ++ "hello"));
    try std.testing.expectEqualStrings("hello", originName(&buf, "examples" ++ sep ++ "hello" ++ sep));
    try std.testing.expectEqualStrings("hello", originName(&buf, sep ++ "tmp" ++ sep ++ "hello.pack"));
    try std.testing.expectEqualStrings("my-notes", originName(&buf, "My Notes.exe"));
    try std.testing.expectEqualStrings("app", originName(&buf, "__"));
    try std.testing.expectEqualStrings("hello-world", originName(&buf, "x" ++ sep ++ "Hello World.app" ++ sep ++
        "Contents" ++ sep ++ "Resources" ++ sep ++ "app.pack"));
    const long: [100]u8 = @splat('a');
    try std.testing.expectEqual(63, originName(&buf, &long).len);
}

test path {
    var buf: [1024]u8 = undefined;
    const base = "trebol://hello/";
    try std.testing.expectEqualStrings("index.html", path(base, "trebol://hello/", &buf).?);
    try std.testing.expectEqualStrings("index.html", path(base, "trebol://hello/?x=1", &buf).?);
    try std.testing.expectEqualStrings("a b/c.trb", path(base, "trebol://hello/a%20b/c.trb?v=2#top", &buf).?);
    try std.testing.expectEqualStrings("app.trb", path(base, "TREBOL://Hello/app.trb", &buf).?);
    try std.testing.expectEqual(null, path(base, "trebol://other/app.trb", &buf));
    try std.testing.expectEqual(null, path(base, "trebol://hello/bad%2", &buf));
    try std.testing.expectEqual(null, path(base, "trebol://hello/bad%zz", &buf));
}

test safe {
    try std.testing.expect(safe("app.trb"));
    try std.testing.expect(safe("img/a.png"));
    try std.testing.expect(!safe("../secret"));
    try std.testing.expect(!safe("a/../../b"));
    try std.testing.expect(!safe("/etc/passwd"));
    try std.testing.expect(!safe("a\\b"));
    try std.testing.expect(!safe("a//b"));
    try std.testing.expect(!safe("a\x00b"));
}
