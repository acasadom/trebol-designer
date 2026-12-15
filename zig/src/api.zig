//! The three requests the designer's page makes, answered for the project folder:
//!
//!   GET /api/files.json        the project's .trb files: {name, files}
//!   GET /api/file?path=        one file, its version as the ETag; PUT writes it back (?base= the version read)
//!   GET /api/package?name=     where a package's Trebol module is: {path}
//!
//! The same answers as server/api.js (Node.js) and python/trebol_designer/files.py, held to the cases of
//! test/conformance/. answer() is free of any window: a request as plain data in, a response out.
//!
//! Only a page of the designer may ask: requests carry the X-Trebol-Dev header, which a page of another
//! site cannot send without the server agreeing, and an Origin, when there is one, must be the page's own.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const sep = std.fs.path.sep;

/// The largest file the designer writes, in bytes.
pub const most = 4 * 1024 * 1024;

/// Folders never listed nor read: tools' output and other people's code.
const skip = [_][]const u8{ "node_modules", "dist", "_site", "_build" };

pub const Request = struct {
    method: []const u8,
    path: []const u8,
    /// The text after '?', as the page sent it.
    query: []const u8 = "",
    /// Lowercase names.
    headers: []const [2][]const u8 = &.{},
    body: []const u8 = "",

    fn header(r: Request, name: []const u8) ?[]const u8 {
        for (r.headers) |h| if (std.mem.eql(u8, h[0], name)) return h[1];
        return null;
    }
};

pub const Response = struct {
    status: u16,
    /// application/json when true, else text/plain; charset=utf-8.
    json: bool = false,
    /// The version of the text, without quotes.
    etag: ?[64]u8 = null,
    body: []const u8,

    pub fn contentType(r: Response) []const u8 {
        return if (r.json) "application/json" else "text/plain; charset=utf-8";
    }
};

fn text(status: u16, body: []const u8) Response {
    return .{ .status = status, .body = body };
}

/// Whether a request comes from a page of the designer, in a window whose page is at <scheme>://<host>.
pub fn trusted(r: Request) bool {
    const dev = r.header("x-trebol-dev") orelse return false;
    if (!std.mem.eql(u8, dev, "1")) return false;
    const origin = r.header("origin") orelse return true;
    const host = r.header("host") orelse "";
    return origin.len >= host.len + 3 and
        std.mem.endsWith(u8, origin, host) and
        std.mem.endsWith(u8, origin[0 .. origin.len - host.len], "://");
}

/// The answer to one request of the designer, or null when it is not one (another path). root: the
/// project's folder, an absolute path with no links in it. Everything is allocated in `arena`.
pub fn answer(arena: Allocator, io: Io, root: []const u8, r: Request) !?Response {
    const files_json = std.mem.eql(u8, r.path, "/api/files.json");
    const package = std.mem.eql(u8, r.path, "/api/package");
    const file = std.mem.eql(u8, r.path, "/api/file");
    if (!files_json and !package and !file) return null;
    if (!trusted(r)) return text(403, "Only the designer may ask for the files of the project.");
    const get = std.mem.eql(u8, r.method, "GET");
    if (files_json) {
        if (!get) return text(405, "GET only");
        const list = try listFiles(arena, io, root);
        const body = try std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(.{ .name = std.fs.path.basename(root), .files = list }, .{})});
        return .{ .status = 200, .json = true, .body = body };
    }
    if (package) {
        if (!get) return text(405, "GET only");
        const found = try packageOf(arena, io, root, try param(arena, r.query, "name"));
        const body = try std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(.{ .path = found orelse "" }, .{})});
        return .{ .status = 200, .json = true, .body = body };
    }
    // a package's files are read, never written
    const name = try param(arena, r.query, "path");
    const target = (if (get) try moduleOf(arena, io, root, name) else try fileOf(arena, io, root, name)) orelse
        return text(400, "Not a .trb file of the project.");
    if (get) return switch (try readText(arena, io, target)) {
        .missing => text(404, "No such file."),
        .not_text => text(400, "Not UTF-8 text."),
        .text => |t| .{ .status = 200, .etag = versionOf(t), .body = t },
    };
    if (!std.mem.eql(u8, r.method, "PUT")) return text(405, "GET or PUT only");
    if (r.body.len > most) return text(413, "Too big.");
    if (!std.unicode.utf8ValidateSlice(r.body)) return text(400, "Not UTF-8 text.");
    const body = noBom(r.body);
    // base names the version the designer read: when the file changed since, the edit made
    // outside is not lost, the designer is told and asks the person
    if (try param(arena, r.query, "base")) |given| {
        const base = std.ascii.lowerString(try arena.alloc(u8, given.len), std.mem.trim(u8, given, &std.ascii.whitespace));
        if (base.len > 0) switch (try readText(arena, io, target)) {
            .missing => return text(412, "The file is gone."),
            .not_text => return text(412, "The file changed since it was read."),
            .text => |now| {
                const v = versionOf(now);
                if (!std.mem.eql(u8, &v, base)) return .{ .status = 412, .etag = v, .body = "The file changed since it was read." };
            },
        };
    }
    // a folder or file it may not write (or a full disk) is said, the window goes on
    writeWhole(io, target, body) catch |e|
        return text(500, try std.fmt.allocPrint(arena, "Cannot write the file: {s}.", .{@errorName(e)}));
    return .{ .status = 200, .etag = versionOf(body), .body = "Saved." };
}

/// The first value of `key` in a query string (application/x-www-form-urlencoded), decoded.
pub fn param(arena: Allocator, query: []const u8, key: []const u8) !?[]const u8 {
    var pairs = std.mem.splitScalar(u8, query, '&');
    while (pairs.next()) |pair| {
        if (pair.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, pair, '=') orelse pair.len;
        const k = try decode(arena, pair[0..eq]);
        if (std.mem.eql(u8, k, key)) return try decode(arena, if (eq < pair.len) pair[eq + 1 ..] else "");
    }
    return null;
}

/// '+' is a space, %XX a byte; a '%' not followed by two hex digits stays as it is.
fn decode(arena: Allocator, s: []const u8) ![]const u8 {
    const out = try arena.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        out[n] = s[i];
        if (s[i] == '+') {
            out[n] = ' ';
        } else if (s[i] == '%' and i + 2 < s.len and std.ascii.isHex(s[i + 1]) and std.ascii.isHex(s[i + 2])) {
            out[n] = std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16) catch unreachable;
            i += 2;
        }
        n += 1;
    }
    return out[0..n];
}

fn hidden(part: []const u8) bool {
    if (part.len > 0 and part[0] == '.') return true;
    for (skip) |s| if (std.mem.eql(u8, part, s)) return true;
    return false;
}

fn isTrb(name: []const u8) bool {
    const base = std.fs.path.basename(name);
    return base.len > 4 and base[0] != '.' and std.mem.endsWith(u8, base, ".trb");
}

/// The path from the root of names with '/', with the system's separator.
fn under(arena: Allocator, root: []const u8, name: []const u8) ![]u8 {
    const joined = try std.fs.path.join(arena, &.{ root, name });
    if (sep != '/') std.mem.replaceScalar(u8, joined, '/', sep);
    return joined;
}

/// The real path of `path` (links resolved), or null when there is nothing there.
fn real(arena: Allocator, io: Io, path: []const u8) ?[]const u8 {
    return Io.Dir.cwd().realPathFileAlloc(io, path, arena) catch null;
}

fn inside(path: []const u8, root: []const u8) bool {
    return path.len > root.len and std.mem.startsWith(u8, path, root) and path[root.len] == sep;
}

/// The path of the project file `name` names, or null when it is not a .trb file inside the project,
/// outside hidden and skipped folders, links included. `name` uses / between folders.
pub fn fileOf(arena: Allocator, io: Io, root: []const u8, name: ?[]const u8) !?[]const u8 {
    const n = name orelse return null;
    if (!isTrb(n)) return null;
    var parts = std.mem.splitScalar(u8, n, '/');
    while (parts.next()) |p| {
        if (p.len == 0 or std.mem.eql(u8, p, "..") or hidden(p)) return null;
        if (std.mem.indexOfAny(u8, p, "\\:\x00") != null) return null;
    }
    const path = try under(arena, root, n);
    const dir = real(arena, io, std.fs.path.dirname(path).?) orelse return null;
    if (!std.mem.eql(u8, dir, root) and !inside(dir, root)) return null;
    // the folder must be one: a file is never written where a folder would have to be made
    const stat = Io.Dir.cwd().statFile(io, dir, .{}) catch return null;
    if (stat.kind != .directory) return null;
    if (real(arena, io, path)) |file| if (!inside(file, root)) return null;
    return path;
}

/// The path of a module file the designer may read, not write: a project file, or a .trb file of a
/// package under the project's node_modules (a linked package may live outside the project).
pub fn moduleOf(arena: Allocator, io: Io, root: []const u8, name: ?[]const u8) !?[]const u8 {
    if (try fileOf(arena, io, root, name)) |own| return own;
    const n = name orelse return null;
    if (!isTrb(n)) return null;
    var parts = std.mem.splitScalar(u8, n, '/');
    if (!std.mem.eql(u8, parts.first(), "node_modules")) return null;
    var count: usize = 1;
    while (parts.next()) |p| : (count += 1) {
        if (p.len == 0 or p[0] == '.' or std.mem.eql(u8, p, "node_modules")) return null;
        if (std.mem.indexOfAny(u8, p, "\\:\x00") != null) return null;
    }
    if (count < 3) return null;
    return try under(arena, root, n);
}

/// A part of a package's name: a letter or digit, then letters, digits, _ . or -.
fn packagePart(s: []const u8) bool {
    if (s.len == 0 or !std.ascii.isAlphanumeric(s[0])) return false;
    for (s) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.' and c != '-') return false;
    return true;
}

/// The path from the project's folder of a package's Trebol module (the "trebol" of its
/// package.json), or null.
pub fn packageOf(arena: Allocator, io: Io, root: []const u8, name: ?[]const u8) !?[]const u8 {
    const n = name orelse return null;
    if (n.len > 0 and n[0] == '@') {
        const slash = std.mem.indexOfScalar(u8, n, '/') orelse return null;
        if (!packagePart(n[1..slash]) or !packagePart(n[slash + 1 ..])) return null;
    } else if (!packagePart(n)) return null;
    const manifest = try under(arena, root, try std.mem.concat(arena, u8, &.{ "node_modules/", n, "/package.json" }));
    const bytes = Io.Dir.cwd().readFileAlloc(io, manifest, arena, .limited(1 << 20)) catch return null;
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, bytes, .{}) catch return null;
    if (parsed != .object) return null;
    const main = parsed.object.get("trebol") orelse return null;
    if (main != .string) return null;
    var path: std.ArrayList(u8) = .empty;
    try path.appendSlice(arena, "node_modules/");
    try path.appendSlice(arena, n);
    var parts = std.mem.splitScalar(u8, main.string, '/');
    while (parts.next()) |p| {
        if (p.len == 0 or std.mem.eql(u8, p, ".")) continue;
        try path.append(arena, '/');
        try path.appendSlice(arena, p);
    }
    return if (try moduleOf(arena, io, root, path.items) == null) null else path.items;
}

/// Every .trb file of the project, as paths with / from its folder, in order. Links are not
/// followed: a link may lead out of the project.
pub fn listFiles(arena: Allocator, io: Io, root: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var dir = Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch return out.items;
    defer dir.close(io);
    var walker = try dir.walkSelectively(arena);
    defer walker.deinit();
    while (walker.next(io) catch null) |entry| {
        if (hidden(entry.basename)) continue;
        switch (entry.kind) {
            .directory => walker.enter(io, entry) catch {},
            .file => if (isTrb(entry.basename)) {
                const name = try arena.dupe(u8, entry.path);
                std.mem.replaceScalar(u8, name, '\\', '/');
                try out.append(arena, name);
            },
            else => {},
        }
    }
    std.mem.sort([]const u8, out.items, {}, struct {
        fn less(_: void, a: []const u8, b: []const u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);
    return out.items;
}

/// The version of a file's text: the SHA-256 of its bytes, in lowercase hex.
pub fn versionOf(bytes: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    return std.fmt.bytesToHex(digest, .lower);
}

const Read = union(enum) { missing, not_text, text: []const u8 };

fn readText(arena: Allocator, io: Io, path: []const u8) !Read {
    const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(1 << 30)) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => return .missing,
    };
    return if (std.unicode.utf8ValidateSlice(bytes)) .{ .text = noBom(bytes) } else .not_text;
}

/// Text without a leading byte order mark: the page never sees one (fetch text() drops it).
fn noBom(bytes: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, bytes, "\xEF\xBB\xBF")) bytes[3..] else bytes;
}

/// Writes bytes to path all at once: into a file beside it, then renamed over it, so a reader
/// never sees half of it and a failed write leaves the old file whole.
fn writeWhole(io: Io, path: []const u8, bytes: []const u8) !void {
    var atomic = try Io.Dir.cwd().createFileAtomic(io, path, .{ .replace = true });
    defer atomic.deinit(io);
    try atomic.file.writeStreamingAll(io, bytes);
    try atomic.replace(io);
}

test "the query is decoded as a page encodes it" {
    var a = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer a.deinit();
    const q = "path=a%2Fb+c.trb&x=%zz&empty=&path=second&bare";
    try std.testing.expectEqualStrings("a/b c.trb", (try param(a.allocator(), q, "path")).?);
    try std.testing.expectEqualStrings("%zz", (try param(a.allocator(), q, "x")).?);
    try std.testing.expectEqualStrings("", (try param(a.allocator(), q, "empty")).?);
    try std.testing.expectEqualStrings("", (try param(a.allocator(), q, "bare")).?);
    try std.testing.expect((try param(a.allocator(), q, "none")) == null);
    try std.testing.expectEqualStrings("a%", (try param(a.allocator(), "p=a%", "p")).?);
    try std.testing.expectEqualStrings("a%4", (try param(a.allocator(), "p=a%4", "p")).?);
}

test "only a page of the designer is trusted" {
    const ok = [_][2][]const u8{ .{ "host", "designer" }, .{ "x-trebol-dev", "1" } };
    try std.testing.expect(trusted(.{ .method = "GET", .path = "/", .headers = &ok }));
    const own = ok ++ [_][2][]const u8{.{ "origin", "trebol://designer" }};
    try std.testing.expect(trusted(.{ .method = "GET", .path = "/", .headers = &own }));
    const other = ok ++ [_][2][]const u8{.{ "origin", "https://evil.example" }};
    try std.testing.expect(!trusted(.{ .method = "GET", .path = "/", .headers = &other }));
    const suffix = ok ++ [_][2][]const u8{.{ "origin", "https://notdesigner" }};
    try std.testing.expect(!trusted(.{ .method = "GET", .path = "/", .headers = &suffix }));
    try std.testing.expect(!trusted(.{ .method = "GET", .path = "/", .headers = ok[0..1] }));
}
