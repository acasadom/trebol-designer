// The app's origin on Windows. WebView2 (at the SDK version vendored) lets a
// host answer requests only for http and https, so the origin is
// https://<name>.trebol/: a host name no DNS knows, whose requests a filter
// sends here before any network. The page sees an ordinary https origin.

#include <windows.h>
#include <shlwapi.h>
#include <string>
#include "WebView2.h"
#include "scheme.h"

namespace {

std::wstring widen(const char *text, int len = -1) {
  int n = MultiByteToWideChar(CP_UTF8, 0, text, len, nullptr, 0);
  std::wstring out(n > 0 ? n : 0, L'\0');
  if (n > 0) MultiByteToWideChar(CP_UTF8, 0, text, len, &out[0], n);
  if (len < 0 && !out.empty()) out.pop_back(); // the terminating zero
  return out;
}

std::string narrow(const wchar_t *text) {
  int n = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
  std::string out(n > 0 ? n : 0, '\0');
  if (n > 0) WideCharToMultiByte(CP_UTF8, 0, text, -1, &out[0], n, nullptr, nullptr);
  if (!out.empty()) out.pop_back();
  return out;
}

class Handler : public ICoreWebView2WebResourceRequestedEventHandler {
public:
  explicit Handler(void *files) : m_files(files) {}

  ULONG STDMETHODCALLTYPE AddRef() override { return InterlockedIncrement(&m_refs); }
  ULONG STDMETHODCALLTYPE Release() override {
    ULONG refs = InterlockedDecrement(&m_refs);
    if (refs == 0) delete this;
    return refs;
  }
  HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void **out) override {
    if (riid == IID_IUnknown || riid == IID_ICoreWebView2WebResourceRequestedEventHandler) {
      *out = this;
      AddRef();
      return S_OK;
    }
    *out = nullptr;
    return E_NOINTERFACE;
  }

  HRESULT STDMETHODCALLTYPE Invoke(ICoreWebView2 *sender, ICoreWebView2WebResourceRequestedEventArgs *args) override {
    ICoreWebView2WebResourceRequest *request = nullptr;
    if (FAILED(args->get_Request(&request))) return S_OK;
    LPWSTR uri = nullptr;
    request->get_Uri(&uri);
    request->Release();
    if (!uri) return S_OK;
    std::string url = narrow(uri);
    CoTaskMemFree(uri);

    trebol_reply reply = {reinterpret_cast<const uint8_t *>(""), 0, "text/plain; charset=utf-8", false};
    int status = trebol_files_get(m_files, url.data(), url.size(), &reply);
    IStream *stream = SHCreateMemStream(reply.body, static_cast<UINT>(reply.len));
    std::wstring headers = L"Content-Type: " + widen(reply.mime) + L"\r\nCache-Control: no-store";
    trebol_files_release(m_files, &reply);

    ICoreWebView2_2 *view2 = nullptr;
    ICoreWebView2Environment *environment = nullptr;
    ICoreWebView2WebResourceResponse *response = nullptr;
    if (stream && SUCCEEDED(sender->QueryInterface(IID_ICoreWebView2_2, reinterpret_cast<void **>(&view2))) &&
        SUCCEEDED(view2->get_Environment(&environment)) &&
        SUCCEEDED(environment->CreateWebResourceResponse(stream, status, status == 200 ? L"OK" : L"Not Found",
                                                         headers.c_str(), &response))) {
      args->put_Response(response);
    }
    if (response) response->Release();
    if (environment) environment->Release();
    if (view2) view2->Release();
    if (stream) stream->Release();
    return S_OK;
  }

private:
  void *m_files;
  ULONG m_refs = 1;
};

} // namespace

extern "C" int trebol_scheme_attach(void *view, void *files, const char *origin) {
  auto *controller = static_cast<ICoreWebView2Controller *>(view);
  if (!controller) return 1;
  ICoreWebView2 *webview = nullptr;
  if (FAILED(controller->get_CoreWebView2(&webview)) || !webview) return 1;
  std::wstring filter = widen(origin) + L"*";
  HRESULT hr = webview->AddWebResourceRequestedFilter(filter.c_str(), COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
  Handler *handler = new Handler(files);
  EventRegistrationToken token;
  if (SUCCEEDED(hr)) hr = webview->add_WebResourceRequested(handler, &token);
  handler->Release(); // the webview holds it now
  webview->Release();
  return SUCCEEDED(hr) ? 0 : 1;
}
