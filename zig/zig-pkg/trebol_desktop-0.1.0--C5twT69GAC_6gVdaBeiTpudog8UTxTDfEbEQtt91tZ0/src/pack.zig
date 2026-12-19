//! App packs: an app's folder in one file, so an app ships as one file.
//!
//! A pack is the folder's files one after another, an index, and a trailer:
//!
//!   file bodies | index | trailer (24 bytes)
//!   index   = u32 title length, title, u32 count,
//!             count x (u32 name length, name, u64 offset, u64 size)
//!   trailer = u64 index offset, u64 pack size, "TRBPACK1"
//!
//! Numbers are little endian; offsets count from the start of the pack;
//! names are paths inside the folder with / between parts. The trailer is
//! at the end, so a pack can follow other bytes: `trebol-desktop pack` puts
//! one after a copy of its own executable, and that copy shows the app it
//! carries. A Windows executable signed afterwards has its certificates after
//! the pack, and find() looks before them.

const std = @import("std");
const Io = std.Io;

pub const magic = "TRBPACK1";
const trailer_len = 24;

pub const Pack = struct {
    /// Where the pack starts in the bytes it was found in (0 for a .pack file).
    start: usize,
    title: []const u8,
    names: []const []const u8,
    bodies: []const []const u8,

    pub fn file(p: Pack, name: []const u8) ?[]const u8 {
        for (p.names, p.bodies) |n, b| if (std.mem.eql(u8, n, name)) return b;
        return null;
    }

    pub fn deinit(p: Pack, gpa: std.mem.Allocator) void {
        gpa.free(p.names);
        gpa.free(p.bodies);
    }
};

/// The pack at the end of `bytes`, or null when there is none. Names, title
/// and bodies are slices of `bytes`.
pub fn find(gpa: std.mem.Allocator, bytes: []const u8) error{ OutOfMemory, BadPack }!?Pack {
    var end = certificatesStart(bytes) orelse bytes.len;
    // signing pads what comes before the certificates to 8 bytes
    var pad: usize = 0;
    while (pad < 8 and end > 0 and bytes[end - 1] == 0) : (pad += 1) end -= 1;
    if (end < trailer_len or !std.mem.eql(u8, bytes[end - 8 .. end], magic)) {
        end += pad;
        if (end < trailer_len or !std.mem.eql(u8, bytes[end - 8 .. end], magic)) return null;
    }
    const index_at = readInt(u64, bytes[end - 24 ..][0..8]);
    const size = readInt(u64, bytes[end - 16 ..][0..8]);
    if (size > end or size < trailer_len or index_at > size - trailer_len) return error.BadPack;
    const start = end - @as(usize, @intCast(size));
    const pack = bytes[start .. end - trailer_len];
    var r: Reader = .{ .bytes = pack, .at = @intCast(index_at) };
    const title = try r.slice(try r.int(u32));
    const count = try r.int(u32);
    if (count > pack.len) return error.BadPack;
    const names = try gpa.alloc([]const u8, count);
    errdefer gpa.free(names);
    const bodies = try gpa.alloc([]const u8, count);
    errdefer gpa.free(bodies);
    for (names, bodies) |*n, *b| {
        n.* = try r.slice(try r.int(u32));
        const offset = try r.int(u64);
        const len = try r.int(u64);
        if (offset > index_at or len > index_at - offset) return error.BadPack;
        b.* = pack[@intCast(offset)..][0..@intCast(len)];
    }
    return .{ .start = start, .title = title, .names = names, .bodies = bodies };
}

const Reader = struct {
    bytes: []const u8,
    at: usize,

    fn int(r: *Reader, comptime T: type) error{BadPack}!T {
        const s = try r.slice(@sizeOf(T));
        return readInt(T, s[0..@sizeOf(T)]);
    }

    fn slice(r: *Reader, len: u64) error{BadPack}![]const u8 {
        if (len > r.bytes.len - r.at) return error.BadPack;
        const s = r.bytes[r.at..][0..@intCast(len)];
        r.at += @intCast(len);
        return s;
    }
};

fn readInt(comptime T: type, b: *const [@sizeOf(T)]u8) T {
    return std.mem.readInt(T, b, .little);
}

/// Where a signed Windows executable's certificate table starts, when it
/// ends the file: what comes before it is the executable and its pack.
fn certificatesStart(bytes: []const u8) ?usize {
    if (bytes.len < 0x40 or !std.mem.eql(u8, bytes[0..2], "MZ")) return null;
    const pe: usize = readInt(u32, bytes[0x3c..][0..4]);
    if (pe > bytes.len - 24 or !std.mem.eql(u8, bytes[pe..][0..4], "PE\x00\x00")) return null;
    const optional = pe + 24;
    if (optional + 2 > bytes.len) return null;
    const dirs = optional + switch (readInt(u16, bytes[optional..][0..2])) {
        0x10b => @as(usize, 96),
        0x20b => @as(usize, 112),
        else => return null,
    };
    const security = dirs + 4 * 8;
    if (security + 8 > bytes.len) return null;
    const at: usize = readInt(u32, bytes[security..][0..4]);
    const size: usize = readInt(u32, bytes[security + 4 ..][0..4]);
    if (at == 0 or size == 0 or at > bytes.len or at + size != bytes.len) return null;
    return at;
}

/// Writes a pack of every file under `dir` (opened with .iterate), in name
/// order, so the same folder always gives the same pack. Hidden files and
/// folders (a name starting with ".", such as .git or .DS_Store) stay out.
pub fn write(io: Io, gpa: std.mem.Allocator, dir: Io.Dir, title: []const u8, out: *Io.Writer) !void {
    var names: std.ArrayList([]u8) = .empty;
    defer {
        for (names.items) |n| gpa.free(n);
        names.deinit(gpa);
    }
    var walker = try dir.walkSelectively(gpa);
    defer walker.deinit();
    while (try walker.next(io)) |entry| {
        if (entry.basename[0] == '.') continue;
        if (entry.kind == .directory) try walker.enter(io, entry);
        if (entry.kind != .file) continue;
        const name = try gpa.dupe(u8, entry.path);
        std.mem.replaceScalar(u8, name, '\\', '/');
        try names.append(gpa, name);
    }
    std.mem.sort([]u8, names.items, {}, struct {
        fn less(_: void, a: []u8, b: []u8) bool {
            return std.mem.order(u8, a, b) == .lt;
        }
    }.less);

    const spans = try gpa.alloc([2]u64, names.items.len);
    defer gpa.free(spans);
    var at: u64 = 0;
    for (names.items, spans) |name, *span| {
        const body = try dir.readFileAlloc(io, name, gpa, .limited(1 << 30));
        defer gpa.free(body);
        try out.writeAll(body);
        span.* = .{ at, body.len };
        at += body.len;
    }
    const index_at = at;
    try out.writeInt(u32, @intCast(title.len), .little);
    try out.writeAll(title);
    try out.writeInt(u32, @intCast(names.items.len), .little);
    at += 8 + title.len;
    for (names.items, spans) |name, span| {
        try out.writeInt(u32, @intCast(name.len), .little);
        try out.writeAll(name);
        try out.writeInt(u64, span[0], .little);
        try out.writeInt(u64, span[1], .little);
        at += 4 + name.len + 16;
    }
    try out.writeInt(u64, index_at, .little);
    try out.writeInt(u64, at + trailer_len, .little);
    try out.writeAll(magic);
}

test "a pack round trip, alone and after other bytes" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "app.trb", .data = "Trebol []\nview [text \"hi\"]\n" });
    try tmp.dir.createDirPath(io, "img");
    try tmp.dir.writeFile(io, .{ .sub_path = "img/a.svg", .data = "<svg/>" });
    try tmp.dir.writeFile(io, .{ .sub_path = "empty", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = ".DS_Store", .data = "hidden" });
    try tmp.dir.createDirPath(io, ".git");
    try tmp.dir.writeFile(io, .{ .sub_path = ".git/HEAD", .data = "hidden" });
    try tmp.dir.writeFile(io, .{ .sub_path = "img/.hidden", .data = "hidden" });
    var buf: Io.Writer.Allocating = .init(gpa);
    defer buf.deinit();
    try buf.writer.writeAll("an executable");
    try write(io, gpa, tmp.dir, "Hi", &buf.writer);
    const bytes = buf.written();
    for ([_][]const u8{ bytes, bytes["an executable".len..] }, [_]usize{ 13, 0 }) |b, start| {
        const p = (try find(gpa, b)).?;
        defer p.deinit(gpa);
        try std.testing.expectEqual(start, p.start);
        try std.testing.expectEqualStrings("Hi", p.title);
        try std.testing.expectEqual(3, p.names.len);
        try std.testing.expectEqualStrings("app.trb", p.names[0]);
        try std.testing.expectEqualStrings("Trebol []\nview [text \"hi\"]\n", p.file("app.trb").?);
        try std.testing.expectEqualStrings("<svg/>", p.file("img/a.svg").?);
        try std.testing.expectEqualStrings("", p.file("empty").?);
        try std.testing.expect(p.file("missing") == null);
    }
    try std.testing.expect((try find(gpa, "no pack here, just bytes")) == null);
    var broken = try gpa.dupe(u8, bytes);
    defer gpa.free(broken);
    broken[broken.len - 20] = 0xff; // the pack's size, now larger than the file
    try std.testing.expectError(error.BadPack, find(gpa, broken));
}
