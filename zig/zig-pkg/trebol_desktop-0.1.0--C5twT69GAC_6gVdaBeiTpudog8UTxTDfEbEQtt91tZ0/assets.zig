//! Files the host serves from inside its own binary: the page that boots
//! Trebol, the Trebol runtime (copied from a Trebol build by
//! tools/sync-runtime.sh), its fonts and the bridge module apps import.

pub const File = struct { path: []const u8, body: []const u8 };

pub const files = [_]File{
    .{ .path = "index.html", .body = @embedFile("web/index.html") },
    .{ .path = "desktop.js", .body = @embedFile("web/desktop.js") },
    .{ .path = "trebol.js", .body = @embedFile("runtime/trebol.js") },
    .{ .path = "fonts/inter-latin.woff2", .body = @embedFile("runtime/fonts/inter-latin.woff2") },
    .{ .path = "fonts/inter-latin-ext.woff2", .body = @embedFile("runtime/fonts/inter-latin-ext.woff2") },
    .{ .path = "fonts/inter-cyrillic.woff2", .body = @embedFile("runtime/fonts/inter-cyrillic.woff2") },
    .{ .path = "fonts/inter-cyrillic-ext.woff2", .body = @embedFile("runtime/fonts/inter-cyrillic-ext.woff2") },
    .{ .path = "fonts/inter-greek.woff2", .body = @embedFile("runtime/fonts/inter-greek.woff2") },
    .{ .path = "fonts/inter-greek-ext.woff2", .body = @embedFile("runtime/fonts/inter-greek-ext.woff2") },
    .{ .path = "fonts/inter-vietnamese.woff2", .body = @embedFile("runtime/fonts/inter-vietnamese.woff2") },
};

/// The shim that sends the page's network to a remote server (--server).
pub const server_shim = @embedFile("python/trebol_desktop/server.js");

/// The shim that turns the page's requests to its own origin into host calls
/// (`--stdio` with {"fetch":true}; Python's asgi= reads the same file).
pub const fetch_shim = @embedFile("python/trebol_desktop/shim.js");

pub fn find(path: []const u8) ?[]const u8 {
    for (files) |f| if (std.mem.eql(u8, f.path, path)) return f.body;
    return null;
}

const std = @import("std");
