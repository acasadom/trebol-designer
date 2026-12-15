//! The part of webview/webview's C API the host uses (vendor/webview).

pub const Handle = *anyopaque;
pub const Callback = *const fn (id: [*:0]const u8, req: [*:0]const u8, arg: ?*anyopaque) callconv(.c) void;
pub const hint_none: c_int = 0;
/// WEBVIEW_NATIVE_HANDLE_KIND_BROWSER_CONTROLLER: WebKitWebView, WKWebView, ICoreWebView2Controller
pub const handle_browser_controller: c_int = 2;

pub extern fn webview_create(debug: c_int, window: ?*anyopaque) ?Handle;
pub extern fn webview_get_native_handle(w: Handle, kind: c_int) ?*anyopaque;
pub extern fn webview_destroy(w: Handle) c_int;
pub extern fn webview_run(w: Handle) c_int;
pub extern fn webview_terminate(w: Handle) c_int;
pub extern fn webview_set_title(w: Handle, title: [*:0]const u8) c_int;
pub extern fn webview_set_size(w: Handle, width: c_int, height: c_int, hints: c_int) c_int;
pub extern fn webview_navigate(w: Handle, url: [*:0]const u8) c_int;
pub extern fn webview_init(w: Handle, js: [*:0]const u8) c_int;
pub extern fn webview_eval(w: Handle, js: [*:0]const u8) c_int;
pub extern fn webview_dispatch(w: Handle, f: *const fn (w: Handle, arg: ?*anyopaque) callconv(.c) void, arg: ?*anyopaque) c_int;
pub extern fn webview_bind(w: Handle, name: [*:0]const u8, f: Callback, arg: ?*anyopaque) c_int;
pub extern fn webview_return(w: Handle, id: [*:0]const u8, status: c_int, result: [*:0]const u8) c_int;
