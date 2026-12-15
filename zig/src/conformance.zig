//! The cases of test/conformance/ (cases.json, described in its README.md) against api.zig.

const std = @import("std");
const api = @import("api.zig");
const Io = std.Io;
const Value = std.json.Value;

const cases_path = @import("cases").path;

const t = std.testing;

/// The bytes a content of the file stands for: a string, {base64}, or {repeat, times}.
fn bytesOf(arena: std.mem.Allocator, v: Value) ![]const u8 {
    if (v == .string) return v.string;
    const o = v.object;
    if (o.get("base64")) |b| {
        const out = try arena.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(b.string));
        try std.base64.standard.Decoder.decode(out, b.string);
        return out;
    }
    const unit = o.get("repeat").?.string;
    const times: usize = @intCast(o.get("times").?.integer);
    const out = try arena.alloc(u8, unit.len * times);
    for (0..times) |i| @memcpy(out[i * unit.len ..][0..unit.len], unit);
    return out;
}

fn plant(arena: std.mem.Allocator, io: Io, dir: Io.Dir, files: Value) !void {
    var it = files.object.iterator();
    while (it.next()) |e| {
        if (std.fs.path.dirnamePosix(e.key_ptr.*)) |parent| try dir.createDirPath(io, parent);
        try dir.writeFile(io, .{ .sub_path = e.key_ptr.*, .data = try bytesOf(arena, e.value_ptr.*) });
    }
}

fn hasTmp(io: Io, arena: std.mem.Allocator, dir: Io.Dir) !bool {
    var walker = try dir.walk(arena);
    defer walker.deinit();
    while (try walker.next(io)) |e| if (std.mem.endsWith(u8, e.basename, ".tmp")) return true;
    return false;
}

const Outcome = enum { pass, skip };

fn run(arena: std.mem.Allocator, io: Io, spec: std.json.ObjectMap, c: std.json.ObjectMap) !Outcome {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const folder = spec.get("folder").?.string;
    try tmp.dir.createDirPath(io, folder);
    try tmp.dir.createDirPath(io, "outside");
    var root_dir = try tmp.dir.openDir(io, folder, .{ .iterate = true }); // walked by hasTmp: Windows needs it
    defer root_dir.close(io);
    var outside = try tmp.dir.openDir(io, "outside", .{});
    defer outside.close(io);
    try plant(arena, io, root_dir, spec.get("project").?);
    try plant(arena, io, outside, spec.get("outside").?);
    if (c.get("setup")) |s| try plant(arena, io, root_dir, s);

    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const base = buf[0..try tmp.dir.realPath(io, &buf)];
    const root = try std.fs.path.join(arena, &.{ base, folder });
    const outside_path = try std.fs.path.join(arena, &.{ base, "outside" });

    var links = spec.get("links").?.object.iterator();
    while (links.next()) |l| {
        const to = l.value_ptr.*.string;
        const target = if (to.len == 0) outside_path else try std.fs.path.join(arena, &.{ outside_path, to });
        root_dir.symLink(io, target, l.key_ptr.*, .{ .is_directory = to.len == 0 }) catch {
            if (c.get("links") != null) return .skip;
        };
    }

    const r = c.get("request").?.object;
    var headers: std.ArrayList([2][]const u8) = .empty;
    var hs = (r.get("headers") orelse spec.get("headers").?).object.iterator();
    while (hs.next()) |h| try headers.append(arena, .{ h.key_ptr.*, h.value_ptr.*.string });
    const request: api.Request = .{
        .method = r.get("method").?.string,
        .path = r.get("path").?.string,
        .query = if (r.get("query")) |q| q.string else "",
        .headers = headers.items,
        .body = if (r.get("body")) |b| try bytesOf(arena, b) else "",
    };
    const got = try api.answer(arena, io, root, request) orelse api.Response{ .status = 404, .body = "Not found." };

    try t.expectEqual(@as(u16, @intCast(c.get("status").?.integer)), got.status);
    if (c.get("headers")) |want| {
        var it = want.object.iterator();
        while (it.next()) |h| {
            const name = h.key_ptr.*;
            const value = if (std.mem.eql(u8, name, "content-type"))
                got.contentType()
            else if (std.mem.eql(u8, name, "cache-control"))
                "no-store"
            else if (std.mem.eql(u8, name, "etag"))
                (if (got.etag) |e| try std.fmt.allocPrint(arena, "\"{s}\"", .{e}) else "")
            else
                "";
            try t.expectEqualStrings(h.value_ptr.*.string, value);
        }
    }
    if (c.get("body")) |b| try t.expectEqualStrings(b.string, got.body);
    if (c.get("json")) |want| {
        const parsed = try std.json.parseFromSliceLeaky(Value, arena, got.body, .{});
        const a = try std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(want, .{})});
        const b = try std.fmt.allocPrint(arena, "{f}", .{std.json.fmt(parsed, .{})});
        try t.expectEqualStrings(a, b);
    }
    if (c.get("files")) |files| {
        var it = files.object.iterator();
        while (it.next()) |f| {
            const now = root_dir.readFileAlloc(io, f.key_ptr.*, arena, .limited(1 << 30)) catch null;
            if (f.value_ptr.* == .null) {
                try t.expect(now == null);
            } else {
                try t.expect(now != null);
                try t.expectEqualSlices(u8, try bytesOf(arena, f.value_ptr.*), now.?);
            }
        }
    }
    try t.expect(!try hasTmp(io, arena, root_dir));
    return .pass;
}

test "every case of test/conformance" {
    const io = t.io;
    var arena_state = std.heap.ArenaAllocator.init(t.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = try Io.Dir.cwd().readFileAlloc(io, cases_path, arena, .limited(1 << 24));
    const spec = (try std.json.parseFromSliceLeaky(Value, arena, text, .{})).object;
    var failed: usize = 0;
    var skipped: usize = 0;
    const cases = spec.get("cases").?.array.items;
    for (cases) |c| {
        var case_arena = std.heap.ArenaAllocator.init(t.allocator);
        defer case_arena.deinit();
        const name = c.object.get("name").?.string;
        const outcome = run(case_arena.allocator(), io, spec, c.object) catch |e| {
            std.debug.print("FAIL {s}: {s}\n", .{ name, @errorName(e) });
            if (@errorReturnTrace()) |trace| std.debug.dumpErrorReturnTrace(trace);
            failed += 1;
            continue;
        };
        if (outcome == .skip) skipped += 1;
    }
    if (skipped > 0) std.debug.print("{d} cases skipped: this system cannot make links\n", .{skipped});
    try t.expectEqual(0, failed);
    try t.expect(cases.len > 40);
}
