//! The page's requests answered in this process, with no port and no socket. The window's shim
//! (trebol-desktop's assets.fetch_shim) sends each fetch and XMLHttpRequest aimed at the app's own
//! origin as a host call, and this answers it with api.zig. The protocol is trebol-desktop's (its
//! Python asgi.py and Node lib/bridge.js speak it too):
//!
//!   call  __asgi [{id, method, path, query, headers, body (base64)}]
//!         answered with {status, headers}; the body follows as the event __asgi {id, data (base64), end}
//!   call  __asgi-cancel [id]          the page dropped the request (each one is answered whole at once)
//!   call  __ws-open [...]             answered {accepted: false, code: 1006}: the designer has no sockets
//!   call  __ws-send, __ws-close       answered null
//!
//! Each call runs on a thread of its own (trebol-desktop's host), so this keeps no state between calls.

const std = @import("std");
const host = @import("host");
const api = @import("api.zig");
const Io = std.Io;
const Value = std.json.Value;

const gpa = std.heap.smp_allocator;

pub const Context = struct {
    io: Io,
    host: *host.Host,
    /// The project's folder: absolute, no links in it.
    root: []const u8,
};

/// trebol_desktop_bind's callback: one host call from the page.
pub fn onCall(id: [*:0]const u8, request: [*:0]const u8, arg: ?*anyopaque) callconv(.c) void {
    const ctx: *Context = @ptrCast(@alignCast(arg.?));
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    call(arena, ctx, id, std.mem.span(request)) catch {
        _ = host.trebol_desktop_answer(ctx.host, id, 1, "\"the designer could not answer\"");
    };
}

fn call(arena: std.mem.Allocator, ctx: *Context, id: [*:0]const u8, request: []const u8) !void {
    const parsed = try std.json.parseFromSliceLeaky(Value, arena, request, .{});
    const name = parsed.array.items[0].string;
    const args = parsed.array.items[1].array.items;
    if (std.mem.eql(u8, name, "__asgi")) return asgi(arena, ctx, id, args[0].object);
    if (std.mem.eql(u8, name, "__ws-open")) return answer(ctx, id, 0, "{\"accepted\":false,\"code\":1006}");
    if (std.mem.eql(u8, name, "__asgi-cancel") or std.mem.eql(u8, name, "__ws-send") or std.mem.eql(u8, name, "__ws-close"))
        return answer(ctx, id, 0, "null");
    const message = try std.fmt.allocPrint(arena, "no host function named {s}", .{name});
    return answer(ctx, id, 1, try json(arena, message));
}

fn asgi(arena: std.mem.Allocator, ctx: *Context, id: [*:0]const u8, r: std.json.ObjectMap) !void {
    const rid = r.get("id").?;
    var headers: std.ArrayList([2][]const u8) = .empty;
    if (r.get("headers")) |hs| for (hs.array.items) |h| {
        const name = try std.ascii.allocLowerString(arena, h.array.items[0].string);
        try headers.append(arena, .{ name, h.array.items[1].string });
    };
    const b64 = if (r.get("body")) |b| (if (b == .string) b.string else "") else "";
    const body = try arena.alloc(u8, try std.base64.standard.Decoder.calcSizeForSlice(b64));
    try std.base64.standard.Decoder.decode(body, b64);
    const got = api.answer(arena, ctx.io, ctx.root, .{
        .method = r.get("method").?.string,
        .path = r.get("path").?.string,
        .query = if (r.get("query")) |q| (if (q == .string) q.string else "") else "",
        .headers = headers.items,
        .body = body,
    }) catch api.Response{ .status = 500, .body = "Internal Server Error" };
    const res = got orelse api.Response{ .status = 404, .body = "Not Found" };

    var out: std.ArrayList([2][]const u8) = .empty;
    try out.append(arena, .{ "content-type", res.contentType() });
    try out.append(arena, .{ "cache-control", "no-store" });
    if (res.etag) |e| try out.append(arena, .{ "etag", try std.fmt.allocPrint(arena, "\"{s}\"", .{e}) });
    try answer(ctx, id, 0, try json(arena, .{ .status = res.status, .headers = out.items }));

    const data = try arena.alloc(u8, std.base64.standard.Encoder.calcSize(res.body.len));
    _ = std.base64.standard.Encoder.encode(data, res.body);
    const event = try json(arena, .{ .id = rid, .data = data, .end = true });
    _ = host.trebol_desktop_emit(ctx.host, "\"__asgi\"", event);
}

fn answer(ctx: *Context, id: [*:0]const u8, status: c_int, value: [:0]const u8) !void {
    if (host.trebol_desktop_answer(ctx.host, id, status, value) == 2) return error.OutOfMemory;
}

fn json(arena: std.mem.Allocator, value: anytype) ![:0]const u8 {
    return std.fmt.allocPrintSentinel(arena, "{f}", .{std.json.fmt(value, .{})}, 0);
}
