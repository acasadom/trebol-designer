# Vendored code

- `webview/` — [webview/webview](https://github.com/webview/webview) 0.12.0 (MIT), compiled
  into the host from `core/src/webview.cc`.
- `webview2/` — the WebView2 SDK header, 1.0.1150.38 (BSD), for the Windows build.

## Changes to webview/webview

One, in `webview/core/include/webview/webview.h`, marked `trebol-desktop patch`:

- macOS: before `set_up_web_view` makes the WKWebView, it calls
  `webview_cocoa_configure(config)` with the WKWebViewConfiguration, when the
  program defines that function (it is declared weak). WebKit takes a URL scheme
  handler only on the configuration a view is made from, and webview/webview
  builds that inside `webview_create`; `src/scheme/macos.m` uses it to answer the
  app's `trebol:` origin.

Linux and Windows need no change: the scheme is registered on WebKitGTK's
default web context, and WebView2's requests are filtered on the controller
that `webview_get_native_handle` gives.

When updating webview/webview, apply the change again and check that
`tests/origin.py` passes on macOS.
