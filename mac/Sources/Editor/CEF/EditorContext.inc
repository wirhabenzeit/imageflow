// The request context of an editor browser: its own, held in memory. Included at the end of Bridge.mm, after HiddenPage.inc, whose helpers it uses.
//
// The editor's request filter (Guard.inc) is asked only for what a page or a dedicated worker of it loads. The rest of what template code can send is stopped here:
// - What no page asks for, as a service worker or a shared worker does, comes to the context's handler, and is cancelled.
// - Sockets, preconnects, WebTransport and WebRTC over TCP go through the proxy, which is not there, but to what the app serves and to the sites the template may reach.
// - Chromium looks up no name and opens no connection ahead of time, and WebRTC sends nothing but through the proxy.
// A browser is asked for once its context is ready, as only then it takes these settings. One that is closed before that never had a browser, and is done at once.

namespace {

/// Lets go of a context. Never from inside a call of Chromium's, and not once CEF is shutting down, which takes every context with it (HiddenPage.inc).
void IFReleaseContext(cef_request_context_t *context) {
  if (!context) return;
  IFHPAfterCallback(^{
    if (gCEFInitialized && !gCEFStopping) IFHPRelease(context);
  });
}

bool IFRestrictContext(cef_request_context_t *context, NSDictionary *proxy) {
  // 2: never (chrome/browser/preloading/preloading_prefs.h).
  return IFHPPrefer(context, @"net.network_prediction_options", @2) &&
         IFHPPrefer(context, @"webrtc.ip_handling_policy", @"disable_non_proxied_udp") &&
         (!proxy || IFHPPrefer(context, @"proxy", proxy));
}

bool IFIsServed(NSString *url) {
  return [url hasPrefix:@"https://editor/"] || [url hasPrefix:@"https://render/"];
}
cef_resource_handler_t *IFMakeServedResponse(IFHiddenPageDelegate *server) {
  return &(new IFHPResponse(server))->cef;
}

struct IFEditorContext : IFHPObject<IFEditorContext, cef_request_context_handler_t> {
  __weak IFCefBrowserBox *box;
  NSString *url;

  IFEditorContext(IFCefBrowserBox *box, NSString *url) : box(box), url(url) {
    cef.get_resource_request_handler = [](cef_request_context_handler_t *, cef_browser_t *browser, cef_frame_t *frame,
                                          cef_request_t *request, int, int, const cef_string_t *,
                                          int *disable_default_handling) -> cef_resource_request_handler_t * {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      // A page's own, where the app leaves its requests to the page's security policy.
      if (browser) return nullptr;
      *disable_default_handling = 1;
      return IFMakeResourceFilter(^BOOL(NSString *) { return NO; });
    };
    cef.on_request_context_initialized = [](cef_request_context_handler_t *self, cef_request_context_t *context) {
      IFHPRef<cef_request_context_t> owned(context);
      IFCefBrowserBox *box = of(self)->box;
      if (!box || box.closed || box.closeRequested || gCEFStopping) return;
      box.contextReady = YES;
      if (!IFRestrictContext(context, box.proxy) || !IFStartBrowserCreation(box, of(self)->url, context)) {
        fprintf(stderr, "ImageFlow: the editor's browser could not be created with its restrictions\n");
        IFPageNotices *notices = box.notices;
        IFHPAfterCallback(^{
          IFFinishBox(box);
          if (notices.ended) notices.ended();
        });
      }
    };
  }
};

bool IFCreateContext(IFCefBrowserBox *box, NSString *url) {
  cef_request_context_settings_t settings{};
  settings.size = sizeof(settings);  // no cache_path: in memory, shared with nothing
  auto *handler = new IFEditorContext(box, url);
  cef_request_context_t *context = cef_request_context_create_context(&settings, &handler->cef);
  if (!context) return false;
  box.context = context;
  return true;
}

}  // namespace

extern "C" {

void IFSetBrowserProxy(NSView *view, NSDictionary<NSString *, NSString *> *proxy) {
  IFCefBrowserBox *box = gCEFInitialized && !gCEFStopping ? IFBoxForView(view) : nil;
  if (!box || box.closed) return;
  box.proxy = proxy;
  // One that refuses the setting would keep what it could reach before.
  if (box.contextReady && !IFHPPrefer(box.context, @"proxy", proxy)) {
    fprintf(stderr, "ImageFlow: the editor's proxy could not be set\n");
    IFCloseBrowser(view);
  }
}

void IFDeleteSessionCookie(const char *url, const char *name) {
  if (!NSThread.isMainThread || !gCEFInitialized || gCEFStopping || !url || !*url || !name || !*name) return;
  @autoreleasepool {
    cef_string_t cefURL{}, cefName{};
    IFSetCefString(&cefURL, url);
    IFSetCefString(&cefName, name);
    for (IFCefBrowserBox *box in gBoxes) {
      if (!box.contextReady || !box.context) continue;
      cef_cookie_manager_t *manager = box.context->get_cookie_manager(box.context, nullptr);
      if (!manager) continue;
      // Nothing waits for the deletion, so no callback.
      manager->delete_cookies(manager, &cefURL, &cefName, nullptr);
      IFHPRelease(manager);
    }
    cef_string_clear(&cefURL);
    cef_string_clear(&cefName);
  }
}

void IFEditorCookieNames(void (^completion)(NSArray<NSString *> *)) {
  if (!gCEFInitialized || gCEFStopping) return completion(@[]);
  NSMutableArray<NSString *> *found = [NSMutableArray array];
  dispatch_group_t group = dispatch_group_create();
  for (IFCefBrowserBox *box in gBoxes) {
    if (!box.contextReady || !box.context) continue;
    dispatch_group_enter(group);
    IFHPVisit(box.context->get_cookie_manager(box.context, nullptr), ^(NSArray<NSString *> *names) {
      [found addObjectsFromArray:names];
      dispatch_group_leave(group);
    });
  }
  dispatch_group_notify(group, dispatch_get_main_queue(), ^{ completion(found); });
}

}  // extern "C"
