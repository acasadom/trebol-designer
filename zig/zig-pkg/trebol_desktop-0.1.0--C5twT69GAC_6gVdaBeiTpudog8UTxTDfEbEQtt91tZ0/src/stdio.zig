//! `trebol-desktop <app> --stdio`: the window driven by a parent process
//! through its standard input and output, one JSON object per line. This is
//! how a program in a language without the host in its own process (Node.js:
//! its event loop and the window's both need the main thread) shows an app
//! and answers its calls: the window lives in this process, the program's
//! code in the parent.
//!
//! This process writes:
//!
//!   {"ready":"<origin>"}                  first, once the window exists
//!   {"call":"<id>","request":["name",[args...]]}   a host/call from the app
//!
//! The parent writes, before the window shows (any number, in order):
//!
//!   {"init":"<js>"}     runs js first in every page the window loads
//!   {"fetch":true}      the page's requests to its own origin become calls
//!                       (fetch.js, the protocol of python/trebol_desktop/shim.js)
//!   {"run":true}        shows the window; the lines below are read from now on
//!
//! and then, from any moment:
//!
//!   {"answer":"<id>","status":0,"json":"<json>"}   ends a call: status 0
//!                       resolves it with the JSON value, else a Trebol error
//!   {"emit":"<name>","data":"<json>"}             sends the app an event
//!   {"eval":"<js>"}     runs js in the page
//!   {"quit":true}       closes the window
//!
//! Each call runs on a thread of its own (host.zig), so its line may come
//! before that of an earlier call. When the parent's output ends (it exited),
//! the window closes. A line that is not one of these is reported on stderr
//! and skipped.

const std = @import("std");
const host = @import("host.zig");
const assets = @import("assets");
const Io = std.Io;

const gpa = std.heap.smp_allocator;

const Message = struct {
    init: ?[]const u8 = null,
    fetch: ?bool = null,
    run: ?bool = null,
    answer: ?[]const u8 = null,
    status: i32 = 0,
    json: ?[]const u8 = null,
    emit: ?[]const u8 = null,
    data: ?[]const u8 = null,
    eval: ?[]const u8 = null,
    quit: ?bool = null,
};

const Link = struct {
    io: Io,
    host: *host.Host,
    /// Guards stdout: calls write from many threads.
    lock: Io.Mutex = .init,
    out_buf: [4096]u8 = undefined,
    out: Io.File.Writer = undefined,
};

/// Runs the protocol until the window closes. Returns the process's exit code.
pub fn serve(io: Io, h: *host.Host) u8 {
    const link = gpa.create(Link) catch return 1;
    link.* = .{ .io = io, .host = h };
    link.out = Io.File.stdout().writerStreaming(io, &link.out_buf);
    const reader = gpa.create(Lines) catch return 1;
    reader.* = .{ .link = link };
    reader.in = Io.File.stdin().readerStreaming(io, &reader.in_buf);

    write(link, &.{ "{\"ready\":", quoted(std.mem.span(host.trebol_desktop_url(h))) orelse return 1, "}\n" });
    while (true) {
        const line = reader.next() orelse return 0; // the parent left before showing the window
        const parsed = parse(line) orelse continue;
        defer parsed.deinit();
        const m = parsed.value;
        if (m.init) |js| {
            const z = gpa.dupeSentinel(u8, js, 0) catch return 1;
            _ = host.trebol_desktop_init(h, z);
        } else if (m.fetch == true) {
            _ = host.trebol_desktop_init(h, assets.fetch_shim);
        } else if (m.run == true) {
            break;
        } else complain(line);
    }
    _ = host.trebol_desktop_bind(h, onCall, link);
    const thread = std.Thread.spawn(.{}, follow, .{reader}) catch return 1;
    thread.detach();
    _ = host.trebol_desktop_run(h);
    host.trebol_desktop_close(h);
    return 0;
}

/// The lines of standard input, each in memory whole however long.
const Lines = struct {
    link: *Link,
    in_buf: [64 << 10]u8 = undefined,
    in: Io.File.Reader = undefined,
    line: Io.Writer.Allocating = .init(gpa),

    /// The next line, valid until the next call; null at the end.
    fn next(r: *Lines) ?[]const u8 {
        r.line.clearRetainingCapacity();
        const n = r.in.interface.streamDelimiterEnding(&r.line.writer, '\n') catch return null;
        const ended = r.in.interface.bufferedLen() == 0;
        if (!ended) r.in.interface.toss(1); // the '\n'
        if (n == 0 and ended) return null;
        return r.line.written();
    }
};

/// After the window shows: the parent's answers, events, scripts.
fn follow(r: *Lines) void {
    const h = r.link.host;
    while (r.next()) |line| {
        const parsed = parse(line) orelse continue;
        defer parsed.deinit();
        const m = parsed.value;
        if (m.answer) |id| {
            const idz = gpa.dupeSentinel(u8, id, 0) catch continue;
            defer gpa.free(idz);
            const json = gpa.dupeSentinel(u8, m.json orelse "null", 0) catch continue;
            defer gpa.free(json);
            _ = host.trebol_desktop_answer(h, idz, m.status, json);
        } else if (m.emit) |name| {
            const namez = quotedZ(name) orelse continue;
            defer gpa.free(namez);
            const data = gpa.dupeSentinel(u8, m.data orelse "null", 0) catch continue;
            defer gpa.free(data);
            _ = host.trebol_desktop_emit(h, namez, data);
        } else if (m.eval) |js| {
            const z = gpa.dupeSentinel(u8, js, 0) catch continue;
            defer gpa.free(z);
            _ = host.trebol_desktop_post(h, z);
        } else if (m.quit == true) {
            _ = host.trebol_desktop_terminate(h);
        } else complain(line);
    }
    // The parent is gone: nobody would answer the app any more.
    _ = host.trebol_desktop_terminate(h);
}

fn parse(line: []const u8) ?std.json.Parsed(Message) {
    if (std.mem.trim(u8, line, " \t\r").len == 0) return null;
    return std.json.parseFromSlice(Message, gpa, line, .{ .ignore_unknown_fields = true }) catch {
        complain(line);
        return null;
    };
}

fn complain(line: []const u8) void {
    std.debug.print("trebol-desktop --stdio: skipped a line it does not know: {s}\n", .{line[0..@min(line.len, 200)]});
}

/// On a thread of the call's own: hands the call to the parent.
fn onCall(id: [*:0]const u8, request: [*:0]const u8, arg: ?*anyopaque) callconv(.c) void {
    const link: *Link = @ptrCast(@alignCast(arg.?));
    const q = quoted(std.mem.span(id)) orelse {
        _ = host.trebol_desktop_answer(link.host, id, 1, "\"out of memory\"");
        return;
    };
    defer gpa.free(q);
    write(link, &.{ "{\"call\":", q, ",\"request\":", std.mem.span(request), "}\n" });
}

fn write(link: *Link, parts: []const []const u8) void {
    link.lock.lockUncancelable(link.io);
    defer link.lock.unlock(link.io);
    for (parts) |p| link.out.interface.writeAll(p) catch return;
    link.out.interface.flush() catch {};
}

/// text as a JSON string, allocated in gpa.
fn quoted(text: []const u8) ?[]u8 {
    return std.fmt.allocPrint(gpa, "{f}", .{std.json.fmt(text, .{})}) catch null;
}

fn quotedZ(text: []const u8) ?[:0]u8 {
    return std.fmt.allocPrintSentinel(gpa, "{f}", .{std.json.fmt(text, .{})}, 0) catch null;
}
