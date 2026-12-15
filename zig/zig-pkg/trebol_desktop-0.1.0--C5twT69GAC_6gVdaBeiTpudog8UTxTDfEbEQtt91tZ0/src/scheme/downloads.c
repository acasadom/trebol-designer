// Saving files on Linux. WebKitGTK starts a download for a link with
// `download` (Trebol's `download` clicks one, with a blob behind it) and then
// waits to be told where the file goes: without an answer it is dropped. Every
// download of the default web context is answered with a save dialog.

#include <stdlib.h>
#include <webkit2/webkit2.h>
#include "scheme.h"

static gboolean destination(WebKitDownload *download, gchar *suggested, gpointer unused) {
  (void)unused;
  // Checks and unattended runs: no dialog, the file goes to this folder.
  const char *folder = getenv("TREBOL_DOWNLOAD_DIR");
  char *path = NULL;
  if (folder && folder[0]) {
    char *name = g_path_get_basename(suggested && suggested[0] ? suggested : "download");
    path = g_build_filename(folder, name, NULL);
    g_free(name);
  } else {
    WebKitWebView *view = webkit_download_get_web_view(download);
    GtkWidget *top = view ? gtk_widget_get_toplevel(GTK_WIDGET(view)) : NULL;
    GtkFileChooserNative *dialog = gtk_file_chooser_native_new(
        "Save", GTK_IS_WINDOW(top) ? GTK_WINDOW(top) : NULL, GTK_FILE_CHOOSER_ACTION_SAVE, "_Save", "_Cancel");
    gtk_file_chooser_set_do_overwrite_confirmation(GTK_FILE_CHOOSER(dialog), TRUE);
    gtk_file_chooser_set_current_name(GTK_FILE_CHOOSER(dialog), suggested && suggested[0] ? suggested : "download");
    if (gtk_native_dialog_run(GTK_NATIVE_DIALOG(dialog)) == GTK_RESPONSE_ACCEPT)
      path = gtk_file_chooser_get_filename(GTK_FILE_CHOOSER(dialog));
    g_object_unref(dialog);
  }
  if (!path) {
    webkit_download_cancel(download);
    return TRUE;
  }
  char *uri = g_filename_to_uri(path, NULL, NULL);
  g_free(path);
  if (uri) webkit_download_set_destination(download, uri);
  g_free(uri);
  return TRUE;
}

static void started(WebKitWebContext *context, WebKitDownload *download, gpointer unused) {
  (void)context;
  (void)unused;
  g_signal_connect(download, "decide-destination", G_CALLBACK(destination), NULL);
}

void trebol_downloads_attach(void *view) {
  (void)view;
  static gboolean once;
  if (once) return;
  once = TRUE;
  g_signal_connect(webkit_web_context_get_default(), "download-started", G_CALLBACK(started), NULL);
}
