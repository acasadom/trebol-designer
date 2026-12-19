//! The one AppKit call webview/webview leaves out: a window opened from a
//! process without an app bundle (python3, a terminal) stays behind the
//! frontmost app, and WebKit does not paint a window that is covered.

extern fn objc_getClass(name: [*:0]const u8) ?*anyopaque;
extern fn sel_registerName(name: [*:0]const u8) ?*anyopaque;
extern fn objc_msgSend() void;

/// [[NSApplication sharedApplication] activateIgnoringOtherApps:YES]
pub fn activate() void {
    const send: *const fn (?*anyopaque, ?*anyopaque) callconv(.c) ?*anyopaque = @ptrCast(&objc_msgSend);
    const sendBool: *const fn (?*anyopaque, ?*anyopaque, bool) callconv(.c) void = @ptrCast(&objc_msgSend);
    const app = send(objc_getClass("NSApplication"), sel_registerName("sharedApplication"));
    sendBool(app, sel_registerName("activateIgnoringOtherApps:"), true);
}
