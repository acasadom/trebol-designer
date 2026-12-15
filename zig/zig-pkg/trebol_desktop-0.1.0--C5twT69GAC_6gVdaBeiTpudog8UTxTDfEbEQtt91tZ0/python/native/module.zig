//! `trebol_desktop._native`: the Python extension module, written in Zig on
//! the Python limited C API (abi3, Python 3.10 and later), so one build works
//! with every Python version of a platform.
//!
//! The window lives inside the Python process: no network carries data, only
//! function calls. The Python package (`trebol_desktop/__init__.py`) wraps
//! these functions in the `App` class (`app` is the capsule `open` returns):
//!
//!     open(path, title, width, height, debug, handler) -> app   (folder or .pack; title "" = the pack's)
//!     run(app)      shows the window until it closes; the GIL is released
//!     close(app)    destroys the window
//!     init(app, js) runs js first in every page the window loads
//!     post(app, js) runs js in the page, from any thread
//!     emit(app, name, data) -> bool   sends the app an event, from any thread
//!     quit(app)     ends run, from any thread
//!     url(app) -> str                 the app's origin, which the window shows
//!     answer(app, id, ok, value) -> bool  ends a pending call, from any thread
//!     pending       what a handler returns to answer later
//!
//! A host/call "name" [args] from the app calls handler(id, name, args) on
//! a thread of its own (the host gives each call one), holding the GIL while
//! it runs, so the window never waits for it; what it returns goes back to the
//! app, and an exception it raises (or a value that cannot go) becomes a
//! Trebol error, its traceback printed to stderr. Values convert in
//! convert.zig. A handler that returns `pending` leaves the call open: some
//! thread ends it later with answer(app, id, True, value),
//! or answer(app, id, False, exception) to make it a Trebol error.

const std = @import("std");
const py = @import("python"); // python.h, translated by the build
const host = @import("host");
const convert = @import("convert.zig");

// PyArg_ParseTuple with Py_ssize_t lengths for `#` formats. Before Python 3.13 C code
// gets this variant through the PY_SSIZE_T_CLEAN macro, which Zig code does not see;
// it is part of the stable ABI in every version, even where headers no longer declare it.
extern fn _PyArg_ParseTuple_SizeT(args: ?*py.PyObject, format: [*:0]const u8, ...) c_int;
const parseTuple = _PyArg_ParseTuple_SizeT;

const allocator = std.heap.c_allocator;
const capsule_name = "trebol_desktop.App";

/// The `pending` object: a handler returns it to answer the call later.
var pending: ?*py.PyObject = null;
var pending_marker: u8 = 0;

/// What the capsule holds.
const App = struct {
    host: *host.Host,
    /// handler(name, args), a strong reference.
    handler: *py.PyObject,
    closed: bool = false,
};

fn appOf(args: ?*py.PyObject, comptime format: [:0]const u8, rest: anytype) ?*App {
    const app = anyAppOf(args, format, rest) orelse return null;
    if (app.closed) {
        _ = convert.raise(py.PyExc_RuntimeError, "the window is closed", .{});
        return null;
    }
    return app;
}

/// Also a closed one: posting to it gives False. (The Host outlives the
/// window, so a thread may post to it at any time.)
fn anyAppOf(args: ?*py.PyObject, comptime format: [:0]const u8, rest: anytype) ?*App {
    var capsule: ?*py.PyObject = null;
    if (@call(.auto, parseTuple, .{ args, "O" ++ format, &capsule } ++ rest) == 0) return null;
    const pointer = py.PyCapsule_GetPointer(capsule, capsule_name) orelse return null;
    return @ptrCast(@alignCast(pointer));
}

fn destroyCapsule(capsule: ?*py.PyObject) callconv(.c) void {
    const pointer = py.PyCapsule_GetPointer(capsule, capsule_name) orelse return;
    const app: *App = @ptrCast(@alignCast(pointer));
    if (!app.closed) host.trebol_desktop_close(app.host);
    py.Py_DecRef(app.handler);
    allocator.destroy(app);
}

fn open(_: ?*py.PyObject, args: ?*py.PyObject) callconv(.c) ?*py.PyObject {
    var folder: [*:0]const u8 = undefined;
    var title: [*:0]const u8 = undefined;
    var width: c_int = 0;
    var height: c_int = 0;
    var debug: c_int = 0;
    var handler: ?*py.PyObject = null;
    if (parseTuple(args, "ssiipO", &folder, &title, &width, &height, &debug, &handler) == 0) return null;
    if (py.PyCallable_Check(handler) == 0) return convert.raise(py.PyExc_TypeError, "the handler must be callable", .{});
    const h = host.trebol_desktop_open(folder, title, width, height, debug) orelse
        return convert.raise(py.PyExc_RuntimeError, "cannot open the app {s}", .{std.mem.span(folder)});
    const app = allocator.create(App) catch {
        host.trebol_desktop_close(h);
        return py.PyErr_NoMemory();
    };
    py.Py_IncRef(handler);
    app.* = .{ .host = h, .handler = handler.? };
    _ = host.trebol_desktop_bind(h, onCall, app);
    return py.PyCapsule_New(app, capsule_name, destroyCapsule) orelse {
        host.trebol_desktop_close(h);
        py.Py_DecRef(app.handler);
        allocator.destroy(app);
        return null;
    };
}

fn run(_: ?*py.PyObject, args: ?*py.PyObject) callconv(.c) ?*py.PyObject {
    const app = appOf(args, "", .{}) orelse return null;
    // Other Python threads run while the window is up; calls from the app
    // take the GIL back for as long as their handler runs.
    const state = py.PyEval_SaveThread();
    _ = host.trebol_desktop_run(app.host);
    py.PyEval_RestoreThread(state);
    return convert.none();
}

fn close(_: ?*py.PyObject, args: ?*py.PyObject) callconv(.c) ?*py.PyObject {
    var capsule: ?*py.PyObject = null;
    if (parseTuple(args, "O", &capsule) == 0) return null;
    const pointer = py.PyCapsule_GetPointer(capsule, capsule_name) orelse return null;
    const app: *App = @ptrCast(@alignCast(pointer));
    if (!app.closed) {
        app.closed = true;
        host.trebol_desktop_close(app.host);
    }
    return convert.none();
}

fn init(_: ?*py.PyObject, args: ?*py.PyObject) callconv(.c) ?*py.PyObject {
    var js: [*:0]const u8 = undefined;
    const app = appOf(args, "s", .{&js}) orelse return null;
    _ = host.trebol_desktop_init(app.host, js);
    return convert.none();
}

fn post(_: ?*py.PyObject, args: ?*py.PyObject) callconv(.c) ?*py.PyObject {
    var js: [*:0]const u8 = undefined;
    const app = anyAppOf(args, "s", .{&js}) orelse return null;
    return sent(host.trebol_desktop_post(app.host, js));
}

fn emit(_: ?*py.PyObject, args: ?*py.PyObject) callconv(.c) ?*py.PyObject {
    var name: ?*py.PyObject = null;
    var data: ?*py.PyObject = null;
    const app = anyAppOf(args, "UO", .{ &name, &data }) orelse return null;
    var name_json: convert.Buffer = .empty;
    defer name_json.deinit(allocator);
    var data_json: convert.Buffer = .empty;
    defer data_json.deinit(allocator);
    if (!convert.write(&name_json, allocator, name.?)) return null;
    if (!convert.write(&data_json, allocator, data.?)) return null;
    name_json.append(allocator, 0) catch return py.PyErr_NoMemory();
    data_json.append(allocator, 0) catch return py.PyErr_NoMemory();
    return sent(host.trebol_desktop_emit(app.host, @ptrCast(name_json.items.ptr), @ptrCast(data_json.items.ptr)));
}

/// True when posted, False when the window is gone.
fn sent(status: c_int) ?*py.PyObject {
    if (status == 2) return py.PyErr_NoMemory();
    return py.PyBool_FromLong(@intFromBool(status == 0));
}

fn quit(_: ?*py.PyObject, args: ?*py.PyObject) callconv(.c) ?*py.PyObject {
    const app = appOf(args, "", .{}) orelse return null;
    _ = host.trebol_desktop_terminate(app.host);
    return convert.none();
}

/// answer(app, id, ok, value): ends the call `id` that its handler left
/// pending, from any thread. With ok, value goes to the app; else value is
/// the exception that makes the call a Trebol error. False when the window
/// is gone.
fn answer(_: ?*py.PyObject, args: ?*py.PyObject) callconv(.c) ?*py.PyObject {
    var id: [*:0]const u8 = undefined;
    var ok: c_int = 0;
    var value: ?*py.PyObject = null;
    const app = anyAppOf(args, "spO", .{ &id, &ok, &value }) orelse return null;
    var text: convert.Buffer = .empty;
    defer text.deinit(allocator);
    var status: c_int = 0;
    if (ok == 0 or !convert.write(&text, allocator, value.?)) {
        if (ok == 0) {
            if (py.PyExceptionInstance_Check(value) == 0)
                return convert.raise(py.PyExc_TypeError, "a failed call needs an exception", .{});
            const kind = py.PyObject_Type(value);
            py.Py_IncRef(value);
            py.PyErr_Restore(kind, value, py.PyException_GetTraceback(value));
        }
        text.clearRetainingCapacity();
        errorText(&text);
        status = 1;
    }
    text.append(allocator, 0) catch return py.PyErr_NoMemory();
    return sent(host.trebol_desktop_answer(app.host, id, status, @ptrCast(text.items.ptr)));
}

fn url(_: ?*py.PyObject, args: ?*py.PyObject) callconv(.c) ?*py.PyObject {
    const app = appOf(args, "", .{}) orelse return null;
    return py.PyUnicode_FromString(host.trebol_desktop_url(app.host));
}

// --- Calls from the app ------------------------------------------------------------

/// A host/call from the app, on a thread of its own: request is the JSON
/// text ["name", [args...]].
fn onCall(id: [*:0]const u8, request: [*:0]const u8, arg: ?*anyopaque) callconv(.c) void {
    const app: *App = @ptrCast(@alignCast(arg.?));
    const gil = py.PyGILState_Ensure();
    defer py.PyGILState_Release(gil);
    var text: convert.Buffer = .empty;
    defer text.deinit(allocator);
    const status: c_int = switch (callHandler(app, id, std.mem.span(request), &text)) {
        .answered => 0,
        .pending => return,
        .failed => failed: {
            text.clearRetainingCapacity();
            errorText(&text);
            break :failed 1;
        },
    };
    text.append(allocator, 0) catch {
        _ = host.trebol_desktop_answer(app.host, id, 1, "\"out of memory\"");
        return;
    };
    _ = host.trebol_desktop_answer(app.host, id, status, @ptrCast(text.items.ptr));
}

/// Calls the handler and writes its answer; failed with a Python exception set.
fn callHandler(app: *App, id: [*:0]const u8, request: []const u8, text: *convert.Buffer) enum { answered, pending, failed } {
    const parsed = convert.parse(request, allocator) orelse return .failed;
    defer py.Py_DecRef(parsed);
    if (py.PyList_Size(parsed) != 2) {
        _ = convert.raise(py.PyExc_ValueError, "a call from the app must be [name, args]", .{});
        return .failed;
    }
    const call_id = py.PyUnicode_FromString(id) orelse return .failed;
    defer py.Py_DecRef(call_id);
    const result = py.PyObject_CallFunctionObjArgs(app.handler, call_id, py.PyList_GetItem(parsed, 0), py.PyList_GetItem(parsed, 1), @as(?*py.PyObject, null)) orelse return .failed;
    defer py.Py_DecRef(result);
    if (result == pending) return .pending;
    return if (convert.write(text, allocator, result)) .answered else .failed;
}

/// Writes the pending exception as a JSON string "Type: message", prints its
/// traceback to stderr, and clears it.
fn errorText(out: *convert.Buffer) void {
    var kind: ?*py.PyObject = null;
    var value: ?*py.PyObject = null;
    var traceback: ?*py.PyObject = null;
    py.PyErr_Fetch(&kind, &value, &traceback);
    py.PyErr_NormalizeException(&kind, &value, &traceback);
    const text: ?*py.PyObject = if (value) |v| text: {
        const name = convert.typeName(v) orelse break :text null;
        defer py.Py_DecRef(name);
        const message = py.PyObject_Str(v) orelse break :text null;
        defer py.Py_DecRef(message);
        break :text if (py.PyUnicode_GetLength(message) == 0) py.PyUnicode_FromObject(name) else py.PyUnicode_FromFormat("%U: %U", name, message);
    } else null;
    py.PyErr_Clear();
    py.PyErr_Restore(kind, value, traceback);
    py.PyErr_Print();
    if (text) |t| {
        defer py.Py_DecRef(t);
        if (convert.write(out, allocator, t)) return;
        py.PyErr_Clear();
        out.clearRetainingCapacity();
    }
    out.appendSlice(allocator, "\"the host function failed\"") catch {};
}

// --- The module --------------------------------------------------------------------

fn method(comptime name: [:0]const u8, comptime function: anytype) py.PyMethodDef {
    return .{ .ml_name = name.ptr, .ml_meth = @ptrCast(&function), .ml_flags = py.METH_VARARGS, .ml_doc = null };
}

var methods = [_]py.PyMethodDef{
    method("open", open),
    method("run", run),
    method("close", close),
    method("init", init),
    method("post", post),
    method("emit", emit),
    method("quit", quit),
    method("url", url),
    method("answer", answer),
    .{ .ml_name = null, .ml_meth = null, .ml_flags = 0, .ml_doc = null },
};

var module_definition = py.PyModuleDef{
    .m_base = std.mem.zeroes(py.PyModuleDef_Base),
    .m_name = "trebol_desktop._native",
    .m_doc = "The native window for the trebol_desktop package.",
    .m_size = -1,
    .m_methods = &methods,
    .m_slots = null,
    .m_traverse = null,
    .m_clear = null,
    .m_free = null,
};

export fn PyInit__native() ?*py.PyObject {
    const module = py.PyModule_Create2(&module_definition, py.PYTHON_ABI_VERSION) orelse return null;
    if (pending == null) pending = py.PyCapsule_New(&pending_marker, "trebol_desktop.pending", null);
    const marker = pending orelse {
        py.Py_DecRef(module);
        return null;
    };
    py.Py_IncRef(marker);
    if (py.PyModule_AddObject(module, "pending", marker) < 0) {
        py.Py_DecRef(marker);
        py.Py_DecRef(module);
        return null;
    }
    return module;
}
