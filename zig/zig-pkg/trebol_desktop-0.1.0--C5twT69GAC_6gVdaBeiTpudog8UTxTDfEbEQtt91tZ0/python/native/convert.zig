//! Values between the app and Python, converted here with no Python json:
//! the JSON text a call from the app carries becomes Python objects, and a
//! Python value becomes the JSON text the app gets back.
//!
//!   JSON      Python
//!   null      None
//!   true      True           (and false, False)
//!   number    int or float   (an integer of any size stays an int)
//!   string    str
//!   array     list           (a tuple goes as an array too)
//!   object    dict           (keys must be str)
//!
//! Anything else raises TypeError, and a float that is not finite ValueError:
//! JSON has neither.

const std = @import("std");
const py = @import("python");

pub const Buffer = std.ArrayList(u8);

/// The deepest nesting either way: deeper (or a list that holds itself)
/// raises ValueError instead of running out of stack.
const max_depth = 256;

// --- JSON -> Python ----------------------------------------------------------------

/// The Python value of a JSON text; null with a Python exception set.
pub fn parse(json: []const u8, allocator: std.mem.Allocator) ?*py.PyObject {
    var arena = std.heap.ArenaAllocator.init(allocator);
    defer arena.deinit();
    const value = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), json, .{ .parse_numbers = false }) catch
        return raise(py.PyExc_ValueError, "the app sent text that is not JSON", .{});
    return objectOf(value, 0);
}

fn objectOf(value: std.json.Value, depth: usize) ?*py.PyObject {
    if (depth > max_depth) return raise(py.PyExc_ValueError, "the app sent a value nested too deep", .{});
    return switch (value) {
        .null => none(),
        .bool => |b| py.PyBool_FromLong(@intFromBool(b)),
        .integer => |n| py.PyLong_FromLongLong(n),
        .float => |x| py.PyFloat_FromDouble(x),
        .number_string => |s| number(s),
        .string => |s| py.PyUnicode_FromStringAndSize(s.ptr, @intCast(s.len)),
        .array => |items| list: {
            const result = py.PyList_New(@intCast(items.items.len)) orelse break :list null;
            for (items.items, 0..) |item, i| {
                const element = objectOf(item, depth + 1) orelse {
                    py.Py_DecRef(result);
                    break :list null;
                };
                _ = py.PyList_SetItem(result, @intCast(i), element); // steals `element`
            }
            break :list result;
        },
        .object => |map| dict: {
            const result = py.PyDict_New() orelse break :dict null;
            var it = map.iterator();
            while (it.next()) |entry| {
                const item = objectOf(entry.value_ptr.*, depth + 1) orelse {
                    py.Py_DecRef(result);
                    break :dict null;
                };
                defer py.Py_DecRef(item);
                const key = entry.key_ptr.*;
                const key_object = py.PyUnicode_FromStringAndSize(key.ptr, @intCast(key.len)) orelse {
                    py.Py_DecRef(result);
                    break :dict null;
                };
                defer py.Py_DecRef(key_object);
                if (py.PyDict_SetItem(result, key_object, item) != 0) {
                    py.Py_DecRef(result);
                    break :dict null;
                }
            }
            break :dict result;
        },
    };
}

/// A JSON number as written: an int of any size when it has no fraction or
/// exponent, a float otherwise.
fn number(text: []const u8) ?*py.PyObject {
    var buffer: [512]u8 = undefined;
    if (text.len >= buffer.len) return raise(py.PyExc_ValueError, "the app sent a number too long", .{});
    @memcpy(buffer[0..text.len], text);
    buffer[text.len] = 0;
    const integral = std.mem.indexOfAny(u8, text, ".eE") == null;
    if (integral) return py.PyLong_FromString(@ptrCast(&buffer), null, 10);
    const x = std.fmt.parseFloat(f64, text) catch return raise(py.PyExc_ValueError, "the app sent a bad number", .{});
    return py.PyFloat_FromDouble(x);
}

// --- Python -> JSON ----------------------------------------------------------------

/// Appends the JSON text of `object` to `out`; false with a Python exception set.
pub fn write(out: *Buffer, allocator: std.mem.Allocator, object: *py.PyObject) bool {
    return writeValue(out, allocator, object, 0) catch {
        _ = py.PyErr_NoMemory();
        return false;
    };
}

fn writeValue(out: *Buffer, allocator: std.mem.Allocator, object: *py.PyObject, depth: usize) error{OutOfMemory}!bool {
    if (depth > max_depth) {
        _ = raise(py.PyExc_ValueError, "a value nested too deep (or holding itself) cannot go to the app", .{});
        return false;
    }
    if (object == @as(*py.PyObject, @ptrCast(&py._Py_NoneStruct))) {
        try out.appendSlice(allocator, "null");
        return true;
    }
    if (typeOf(object) == &py.PyBool_Type) {
        try out.appendSlice(allocator, if (py.PyObject_IsTrue(object) == 1) "true" else "false");
        return true;
    }
    if (hasTypeFlag(object, py.Py_TPFLAGS_LONG_SUBCLASS)) {
        var overflow: c_int = 0;
        const n = py.PyLong_AsLongLongAndOverflow(object, &overflow);
        if (overflow == 0) {
            if (n == -1 and py.PyErr_Occurred() != null) return false;
            try out.print(allocator, "{d}", .{n});
            return true;
        }
        // Wider than 64 bits: its digits, which the page reads as a float.
        const text = py.PyObject_Str(object) orelse return false;
        defer py.Py_DecRef(text);
        return appendUtf8(out, allocator, text, false);
    }
    if (isSubtype(object, &py.PyFloat_Type)) {
        const x = py.PyFloat_AsDouble(object);
        if (!std.math.isFinite(x)) {
            _ = raise(py.PyExc_ValueError, "{d} cannot go to the app: JSON has no such number", .{x});
            return false;
        }
        try out.print(allocator, "{d}", .{x});
        return true;
    }
    if (hasTypeFlag(object, py.Py_TPFLAGS_UNICODE_SUBCLASS)) return appendUtf8(out, allocator, object, true);
    const is_list = hasTypeFlag(object, py.Py_TPFLAGS_LIST_SUBCLASS);
    if (is_list or hasTypeFlag(object, py.Py_TPFLAGS_TUPLE_SUBCLASS)) {
        const size = if (is_list) py.PyList_Size(object) else py.PyTuple_Size(object);
        if (size < 0) return false;
        try out.append(allocator, '[');
        var i: py.Py_ssize_t = 0;
        while (i < size) : (i += 1) {
            // Borrowed, and read afresh each time: the list may change length.
            const item = (if (is_list) py.PyList_GetItem(object, i) else py.PyTuple_GetItem(object, i)) orelse return false;
            if (i > 0) try out.append(allocator, ',');
            if (!try writeValue(out, allocator, item, depth + 1)) return false;
        }
        try out.append(allocator, ']');
        return true;
    }
    if (hasTypeFlag(object, py.Py_TPFLAGS_DICT_SUBCLASS)) {
        try out.append(allocator, '{');
        var position: py.Py_ssize_t = 0;
        var key: ?*py.PyObject = null;
        var item: ?*py.PyObject = null;
        var first = true;
        while (py.PyDict_Next(object, &position, &key, &item) != 0) {
            if (!hasTypeFlag(key.?, py.Py_TPFLAGS_UNICODE_SUBCLASS)) {
                _ = raise(py.PyExc_TypeError, "a dict going to the app must have str keys", .{});
                return false;
            }
            if (!first) try out.append(allocator, ',');
            first = false;
            if (!try appendUtf8(out, allocator, key.?, true)) return false;
            try out.append(allocator, ':');
            if (!try writeValue(out, allocator, item.?, depth + 1)) return false;
        }
        try out.append(allocator, '}');
        return true;
    }
    const type_name = typeName(object) orelse return false;
    defer py.Py_DecRef(type_name);
    _ = py.PyErr_Format(py.PyExc_TypeError, "a %U cannot go to the app: only None, bool, int, float, str, list, tuple and dict can", type_name);
    return false;
}

/// Appends a str's text, as a JSON string when `quoted`.
fn appendUtf8(out: *Buffer, allocator: std.mem.Allocator, object: *py.PyObject, quoted: bool) error{OutOfMemory}!bool {
    var length: py.Py_ssize_t = 0;
    const pointer = py.PyUnicode_AsUTF8AndSize(object, &length) orelse return false;
    const text = pointer[0..@intCast(length)];
    if (!quoted) {
        try out.appendSlice(allocator, text);
        return true;
    }
    try out.append(allocator, '"');
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        const c = text[i];
        switch (c) {
            '"' => try out.appendSlice(allocator, "\\\""),
            '\\' => try out.appendSlice(allocator, "\\\\"),
            '\n' => try out.appendSlice(allocator, "\\n"),
            '\r' => try out.appendSlice(allocator, "\\r"),
            '\t' => try out.appendSlice(allocator, "\\t"),
            0...8, 11, 12, 14...0x1f, 0x7f => try out.print(allocator, "\\u{x:0>4}", .{c}),
            // U+2028 and U+2029 end a line in older JavaScript, and the text
            // of an event runs as a script.
            0xe2 => if (i + 2 < text.len and text[i + 1] == 0x80 and (text[i + 2] == 0xa8 or text[i + 2] == 0xa9)) {
                try out.appendSlice(allocator, if (text[i + 2] == 0xa8) "\\u2028" else "\\u2029");
                i += 2;
            } else try out.append(allocator, c),
            // "</script" never matters here, but "<" escaped keeps any text inert in a page.
            '<' => try out.appendSlice(allocator, "\\u003c"),
            else => try out.append(allocator, c),
        }
    }
    try out.append(allocator, '"');
    return true;
}

// --- Small helpers --------------------------------------------------------------

pub fn none() *py.PyObject {
    const object: *py.PyObject = @ptrCast(&py._Py_NoneStruct);
    py.Py_IncRef(object);
    return object;
}

/// Raises `class(message)`; gives null to return.
pub fn raise(class: ?*py.PyObject, comptime fmt: []const u8, args: anytype) ?*py.PyObject {
    var buffer: [512]u8 = undefined;
    const message = std.fmt.bufPrint(buffer[0 .. buffer.len - 1], fmt, args) catch buffer[0 .. buffer.len - 1];
    buffer[message.len] = 0;
    py.PyErr_SetString(class, &buffer);
    return null;
}

/// The object's type. (`Py_TYPE` is a function only from Python 3.14 on; the
/// `ob_type` field is part of the stable ABI.)
fn typeOf(object: *py.PyObject) ?*py.PyTypeObject {
    return object.ob_type;
}

/// True if the type of `object` has `flag`: how CPython's own `PyLong_Check`
/// and friends test.
fn hasTypeFlag(object: *py.PyObject, flag: c_ulong) bool {
    return py.PyType_GetFlags(typeOf(object)) & flag != 0;
}

fn isSubtype(object: *py.PyObject, type_object: *py.PyTypeObject) bool {
    const actual = typeOf(object);
    return actual == type_object or py.PyType_IsSubtype(actual, type_object) != 0;
}

/// The name of the object's type, a new reference. (`PyType_GetName` is in
/// the limited API only from 3.11.)
pub fn typeName(object: *py.PyObject) ?*py.PyObject {
    return py.PyObject_GetAttrString(@ptrCast(@alignCast(typeOf(object))), "__name__");
}
