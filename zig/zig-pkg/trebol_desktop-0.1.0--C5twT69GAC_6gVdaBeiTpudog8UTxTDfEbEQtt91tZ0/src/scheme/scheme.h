// What the per-system URL scheme handlers (macos.m, linux.c, windows.cc)
// share with the Zig host: files.zig answers, host.zig attaches.

#ifndef TREBOL_SCHEME_H
#define TREBOL_SCHEME_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// files.zig: Reply
struct trebol_reply {
  const uint8_t *body;
  size_t len;
  const char *mime;
  bool owned;
};

// The file a URL names: 200 and the reply, or 404. Give the reply back with
// trebol_files_release.
int trebol_files_get(void *files, const char *url, size_t len, struct trebol_reply *out);
void trebol_files_release(void *files, struct trebol_reply *reply);

// macOS: the next window made answers from these files.
void trebol_scheme_prepare(void *files);
// Linux and Windows: the window whose view (WebKitWebView, or WebView2's
// ICoreWebView2Controller) is given answers from these files; origin is
// files.zig's url. Returns 0, or 1 when it cannot.
int trebol_scheme_attach(void *view, void *files, const char *origin);

// macOS and Linux: lets the window's view save files (a link with `download`, an attachment).
// Windows: WebView2 saves with its own dialog.
void trebol_downloads_attach(void *view);

#ifdef __cplusplus
}
#endif

#endif
