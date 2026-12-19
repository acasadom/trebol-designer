// The trebol: URL scheme on macOS: a WKURLSchemeHandler answers the window's
// requests from files.zig. WebKit only takes a handler on the configuration
// the view is made from, which webview/webview builds inside webview_create;
// its patched header calls webview_cocoa_configure with it (vendor/README.md).

#import <WebKit/WebKit.h>
#include "scheme.h"

@interface TrebolSchemeHandler : NSObject <WKURLSchemeHandler> {
@public
  void *files;
}
@end

@implementation TrebolSchemeHandler
- (void)webView:(WKWebView *)view startURLSchemeTask:(id<WKURLSchemeTask>)task {
  NSURL *url = task.request.URL;
  const char *text = url.absoluteString.UTF8String;
  struct trebol_reply reply;
  int status = trebol_files_get(files, text, strlen(text), &reply);
  NSData *body = [NSData dataWithBytes:reply.body length:reply.len];
  NSDictionary *headers = @{
    @"Content-Type" : [NSString stringWithUTF8String:reply.mime],
    @"Content-Length" : [NSString stringWithFormat:@"%zu", reply.len],
    @"Cache-Control" : @"no-store",
  };
  trebol_files_release(files, &reply);
  NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url
                                                            statusCode:status
                                                           HTTPVersion:@"HTTP/1.1"
                                                          headerFields:headers];
  [task didReceiveResponse:response];
  [task didReceiveData:body];
  [task didFinish];
  [response release];
}

// Answers go out whole and at once, so there is nothing to stop.
- (void)webView:(WKWebView *)view stopURLSchemeTask:(id<WKURLSchemeTask>)task {
}
@end

static void *next_files;

void trebol_scheme_prepare(void *files) { next_files = files; }

// Called by webview/webview on the thread that creates the window, inside
// webview_create, right after trebol_scheme_prepare.
void webview_cocoa_configure(id config) {
  if (!next_files) return;
  TrebolSchemeHandler *handler = [[TrebolSchemeHandler alloc] init];
  handler->files = next_files;
  next_files = NULL;
  // The configuration keeps the handler for the view's life; the one
  // reference made here is never released, as the files it reads are not.
  [(WKWebViewConfiguration *)config setURLSchemeHandler:handler forURLScheme:@"trebol"];
}
