// The trebol: URL scheme on Linux: WebKitGTK hands the requests of a scheme
// to one function per web context, and every window of webview/webview uses
// the default context, so the function finds the files by the view that
// asked (a process may have several windows, each with its app).

#include <string.h>
#include <webkit2/webkit2.h>
#include "scheme.h"

static GHashTable *views; // WebKitWebView * -> files

static void answer(WebKitURISchemeRequest *request, gpointer unused) {
  (void)unused;
  void *files = g_hash_table_lookup(views, webkit_uri_scheme_request_get_web_view(request));
  const char *url = webkit_uri_scheme_request_get_uri(request);
  struct trebol_reply reply = {(const uint8_t *)"", 0, "text/plain; charset=utf-8", false};
  int status = files ? trebol_files_get(files, url, strlen(url), &reply) : 404;
  GBytes *bytes = g_bytes_new(reply.body, reply.len);
  // WebKit wants the MIME type bare; the charset goes in the header.
  const char *semicolon = strchr(reply.mime, ';');
  char *mime = g_strndup(reply.mime, semicolon ? (gsize)(semicolon - reply.mime) : strlen(reply.mime));
  SoupMessageHeaders *headers = soup_message_headers_new(SOUP_MESSAGE_HEADERS_RESPONSE);
  soup_message_headers_append(headers, "Content-Type", reply.mime);
  soup_message_headers_append(headers, "Cache-Control", "no-store");
  if (files) trebol_files_release(files, &reply);

  GInputStream *stream = g_memory_input_stream_new_from_bytes(bytes);
  WebKitURISchemeResponse *response = webkit_uri_scheme_response_new(stream, (gint64)g_bytes_get_size(bytes));
  webkit_uri_scheme_response_set_status(response, (guint)status, status == 200 ? "OK" : "Not Found");
  webkit_uri_scheme_response_set_content_type(response, mime);
  webkit_uri_scheme_response_set_http_headers(response, headers); // takes the headers
  webkit_uri_scheme_request_finish_with_response(request, response);
  g_object_unref(response);
  g_object_unref(stream);
  g_bytes_unref(bytes);
  g_free(mime);
}

static void forget(gpointer view, GObject *gone) {
  (void)gone;
  g_hash_table_remove(views, view);
}

int trebol_scheme_attach(void *view, void *files, const char *origin) {
  (void)origin;
  if (!WEBKIT_IS_WEB_VIEW(view)) return 1;
  if (!views) {
    views = g_hash_table_new(g_direct_hash, g_direct_equal);
    WebKitWebContext *context = webkit_web_context_get_default();
    webkit_web_context_register_uri_scheme(context, "trebol", answer, NULL, NULL);
    // A secure context, so crypto.subtle and the like work; and the page may
    // fetch from servers that allow it (CORS).
    WebKitSecurityManager *security = webkit_web_context_get_security_manager(context);
    webkit_security_manager_register_uri_scheme_as_secure(security, "trebol");
    webkit_security_manager_register_uri_scheme_as_cors_enabled(security, "trebol");
  }
  g_hash_table_insert(views, view, files);
  g_object_weak_ref(G_OBJECT(view), forget, view);
  return 0;
}
