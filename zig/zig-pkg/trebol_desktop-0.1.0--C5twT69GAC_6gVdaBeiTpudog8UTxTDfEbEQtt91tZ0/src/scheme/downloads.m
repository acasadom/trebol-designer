// Saving files on macOS. A WKWebView does nothing with a link that says
// `download` (Trebol's `download` clicks one, with a blob behind it) unless its
// navigation delegate turns the navigation into a WKDownload and the download's
// delegate says where the file goes. webview/webview sets no navigation
// delegate, so this one is put on the view after it is made.

#import <WebKit/WebKit.h>
#include "scheme.h"

API_AVAILABLE(macos(11.3))
@interface TrebolDownloads : NSObject <WKNavigationDelegate, WKDownloadDelegate>
@end

@implementation TrebolDownloads
- (void)webView:(WKWebView *)view
    decidePolicyForNavigationAction:(WKNavigationAction *)action
                    decisionHandler:(void (^)(WKNavigationActionPolicy))decide {
  decide(action.shouldPerformDownload ? WKNavigationActionPolicyDownload : WKNavigationActionPolicyAllow);
}

// A response the page cannot show (a zip, a PDF the view has no plugin for) or that the
// server marks as an attachment is saved, not shown.
- (void)webView:(WKWebView *)view
    decidePolicyForNavigationResponse:(WKNavigationResponse *)response
                      decisionHandler:(void (^)(WKNavigationResponsePolicy))decide {
  BOOL save = !response.canShowMIMEType;
  if ([response.response isKindOfClass:[NSHTTPURLResponse class]]) {
    NSString *disposition = [((NSHTTPURLResponse *)response.response) valueForHTTPHeaderField:@"Content-Disposition"];
    if (disposition && [disposition.lowercaseString hasPrefix:@"attachment"]) save = YES;
  }
  decide(save ? WKNavigationResponsePolicyDownload : WKNavigationResponsePolicyAllow);
}

- (void)webView:(WKWebView *)view navigationAction:(WKNavigationAction *)action didBecomeDownload:(WKDownload *)download {
  download.delegate = self;
}

- (void)webView:(WKWebView *)view navigationResponse:(WKNavigationResponse *)response didBecomeDownload:(WKDownload *)download {
  download.delegate = self;
}

- (void)download:(WKDownload *)download
    decideDestinationUsingResponse:(NSURLResponse *)response
                 suggestedFilename:(NSString *)name
                 completionHandler:(void (^)(NSURL *))done {
  // Checks and unattended runs: no panel, the file goes to this folder.
  const char *folder = getenv("TREBOL_DOWNLOAD_DIR");
  if (folder && folder[0]) {
    done([NSURL fileURLWithPath:[[NSString stringWithUTF8String:folder] stringByAppendingPathComponent:name]]);
    return;
  }
  NSSavePanel *panel = [NSSavePanel savePanel];
  panel.nameFieldStringValue = name;
  panel.canCreateDirectories = YES;
  // The answer to the page's own window, when there is one.
  NSWindow *window = download.webView.window;
  void (^finish)(NSModalResponse) = ^(NSModalResponse result) {
    done(result == NSModalResponseOK ? panel.URL : nil);
  };
  if (window) [panel beginSheetModalForWindow:window completionHandler:finish];
  else finish([panel runModal]);
}

- (void)download:(WKDownload *)download didFailWithError:(NSError *)error resumeData:(NSData *)data {
  fprintf(stderr, "[download] %s\n", error.localizedDescription.UTF8String);
}
@end

static id delegate; // a view keeps its navigation delegate weakly

void trebol_downloads_attach(void *view) {
  if (@available(macOS 11.3, *)) {
    if (!delegate) delegate = [[TrebolDownloads alloc] init];
    [(WKWebView *)view setNavigationDelegate:delegate];
  }
}
