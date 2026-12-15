# WebView2 SDK header

`include/WebView2.h` from the Microsoft.Web.WebView2 NuGet package, version
1.0.1150.38 (the version webview/webview 0.12.0 builds against), under the
BSD-style licence in `LICENSE.txt`. Only the header is needed: webview/webview
loads the WebView2 runtime itself (WEBVIEW_MSWEBVIEW2_BUILTIN_IMPL), so no
WebView2Loader.dll ships with the host.
