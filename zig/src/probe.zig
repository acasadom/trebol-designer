//! `zig build probe`: the designer in a real window, on a small project, with this file's bridge.zig
//! and api.zig answering the page. The page lists the project's files, opens the first and shows its
//! screen; then a script in the page saves a file and asks once without the designer's header. Exits 0
//! when the screen showed, the save went through, the header-less request was refused and the file on
//! disk is the one saved; 1 otherwise.

const std = @import("std");
const host = @import("host");
const assets = @import("assets");
const bridge = @import("bridge.zig");
const app_path = @import("probe_options").app;
const Io = std.Io;

const probe_js =
    \\addEventListener('load', async () => {
    \\  const want = ['designer-probe', 'Hello from the probe'];
    \\  const t0 = Date.now();
    \\  while (Date.now() - t0 < 30000) {
    \\    const text = document.body.innerText;
    \\    if (want.every(w => text.includes(w))) {
    \\      const put = await fetch('/api/file?path=screen.trb', { method: 'PUT', headers: { 'x-trebol-dev': '1' }, body: 'saved é' });
    \\      const refused = await fetch('/api/files.json');
    \\      window.__trebol_host('done', [true, put.status, refused.status]);
    \\      return;
    \\    }
    \\    await new Promise(r => setTimeout(r, 200));
    \\  }
    \\  window.__trebol_host('done', [false, document.body.innerText.slice(0, 600)]);
    \\});
;

var ctx: bridge.Context = undefined;
var result: ?[]u8 = null;

/// The page's report comes here; every other call goes to the bridge, as in the designer.
fn onCall(id: [*:0]const u8, request: [*:0]const u8, arg: ?*anyopaque) callconv(.c) void {
    const r = std.mem.span(request);
    if (std.mem.startsWith(u8, r, "[\"done\"")) {
        result = std.heap.smp_allocator.dupe(u8, r) catch null;
        _ = host.trebol_desktop_answer(ctx.host, id, 0, "null");
        _ = host.trebol_desktop_terminate(ctx.host);
        return;
    }
    bridge.onCall(id, request, arg);
}

fn giveUp(io: Io, h: *host.Host) void {
    io.sleep(.fromSeconds(60), .awake) catch {};
    _ = host.trebol_desktop_terminate(h);
}

pub fn main(init: std.process.Init) !u8 {
    const arena = init.arena.allocator();
    const io = init.io;
    const tmp_root = init.environ_map.get("TMPDIR") orelse init.environ_map.get("TEMP") orelse "/tmp";
    var random: [6]u8 = undefined;
    io.random(&random);
    const project = try std.fmt.allocPrint(arena, "{s}{c}designer-probe-{x}", .{ std.mem.trimEnd(u8, tmp_root, "/\\"), std.fs.path.sep, random });
    try Io.Dir.cwd().createDirPath(io, project);
    defer Io.Dir.cwd().deleteTree(io, project) catch {};
    const root = try Io.Dir.cwd().realPathFileAlloc(io, project, arena);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fs.path.join(arena, &.{ root, "screen.trb" }), .data = "Trebol [title: \"probe\"]\n\nview [text \"Hello from the probe\"]\n" });

    const h = host.trebol_desktop_open(try arena.dupeSentinel(u8, app_path, 0), "probe", 1200, 800, 0) orelse return error.CannotOpen;
    _ = host.trebol_desktop_init(h, assets.fetch_shim);
    _ = host.trebol_desktop_init(h, probe_js);
    ctx = .{ .io = io, .host = h, .root = root };
    _ = host.trebol_desktop_bind(h, onCall, &ctx);
    (try std.Thread.spawn(.{}, giveUp, .{ io, h })).detach();
    _ = host.trebol_desktop_run(h);
    host.trebol_desktop_close(h);

    const got = result orelse "(no answer in 60 s)";
    const saved = Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ root, "screen.trb" }), arena, .limited(1 << 20)) catch "";
    const ok = std.mem.eql(u8, got, "[\"done\",[true,200,403]]") and std.mem.eql(u8, saved, "saved \u{e9}");
    std.debug.print("probe: {s}, file: {s}\n{s}\n", .{ got, saved, if (ok) "ok" else "FAIL" });
    return if (ok) 0 else 1;
}
