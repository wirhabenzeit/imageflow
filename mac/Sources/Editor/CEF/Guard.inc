// Included by Bridge.mm after Popups.inc. What the book's template code may not do in a browser: navigate anywhere
// the app did not allow (IFNavigationRule), open a popup or a new window, or start a download. Also what becomes of the page (IFPageNotices),
// which the same handlers hear.

namespace {

// The latest refusals, newest last, for the window checks (mac/checks/sandbox.mjs).
NSMutableArray<NSDictionary *> *gRefusals = nil;

void IFRecordRefusal(NSString *kind, NSString *url, bool mainFrame) {
  if (!gRefusals) gRefusals = [NSMutableArray array];
  [gRefusals addObject:@{@"kind": kind, @"url": url, @"main": @(mainFrame)}];
  if (gRefusals.count > 100) [gRefusals removeObjectAtIndex:0];
  // Only where it pointed: a refused URL can carry anything the template put in it, or the editor's secret path.
  NSURLComponents *parts = [NSURLComponents componentsWithString:url];
  NSString *target = parts.host ? [NSString stringWithFormat:@"%@://%@", parts.scheme, parts.host] : parts.scheme;
  fprintf(stderr, "ImageFlow: refused a %s to %s\n", kind.UTF8String, (target ?: @"an unreadable URL").UTF8String);
}

template <typename T>
struct IFGuardHandler {
  T api{};
  std::atomic<int> refs{1};
  IFNavigationRule rule = nil;
  IFRequestRule access = nil;
  IFPageNotices *notices = nil;
  IFHiddenPageDelegate *server = nil;
  void (^loaded)(void) = nil;
};

template <typename T>
IFGuardHandler<T> *IFGuardOf(void *self) { return reinterpret_cast<IFGuardHandler<T> *>(self); }

template <typename T>
T *IFMakeGuardHandler(IFNavigationRule rule, IFPageNotices *notices = nil) {
  auto *handler = new IFGuardHandler<T>;
  handler->rule = rule;
  handler->notices = notices;
  auto &base = handler->api.base;
  base.size = sizeof(T);
  base.add_ref = [](cef_base_ref_counted_t *self) { ++IFGuardOf<T>(self)->refs; };
  base.release = [](cef_base_ref_counted_t *self) -> int {
    auto *handler = IFGuardOf<T>(self);
    if (--handler->refs) return 0;
    delete handler;
    return 1;
  };
  base.has_one_ref = [](cef_base_ref_counted_t *self) -> int { return IFGuardOf<T>(self)->refs == 1; };
  base.has_at_least_one_ref = [](cef_base_ref_counted_t *self) -> int { return IFGuardOf<T>(self)->refs > 0; };
  return &handler->api;
}

/// What the app answers itself (EditorContext.inc).
bool IFIsServed(NSString *url);
cef_resource_handler_t *IFMakeServedResponse(IFHiddenPageDelegate *server);

/// Cancels every request, and every redirect, that the rule does not allow. Called on CEF's IO thread.
cef_resource_request_handler_t *IFMakeResourceFilter(IFRequestRule access, IFHiddenPageDelegate *server = nil) {
  auto *filter = IFMakeGuardHandler<cef_resource_request_handler_t>(nil);
  IFGuardOf<cef_resource_request_handler_t>(filter)->access = access;
  filter->on_before_resource_load = [](cef_resource_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                       cef_request_t *request, cef_callback_t *callback) -> cef_return_value_t {
    NSString *url = IFStringFromUserFree(request->get_url(request));
    const bool allowed = IFGuardOf<cef_resource_request_handler_t>(self)->access(url);
    if (!allowed) dispatch_async(dispatch_get_main_queue(), ^{ IFRecordRefusal(@"request", url, false); });
    IFRelease(callback);
    IFRelease(request);
    IFRelease(frame);
    IFRelease(browser);
    return allowed ? RV_CONTINUE : RV_CANCEL;
  };
  if (server) {
    IFGuardOf<cef_resource_request_handler_t>(filter)->server = server;
    filter->get_resource_handler = [](cef_resource_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                      cef_request_t *request) -> cef_resource_handler_t * {
      NSString *url = IFStringFromUserFree(request->get_url(request));
      IFRelease(request);
      IFRelease(frame);
      IFRelease(browser);
      return IFIsServed(url) ? IFMakeServedResponse(IFGuardOf<cef_resource_request_handler_t>(self)->server) : nullptr;
    };
  }
  // A redirect is a request of its own; this also stops it where Chromium does not ask again.
  filter->on_resource_redirect = [](cef_resource_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                    cef_request_t *request, cef_response_t *response, cef_string_t *target) {
    NSString *url = target ? [NSString stringWithCharacters:(const unichar *)target->str length:target->length] : @"";
    if (!IFGuardOf<cef_resource_request_handler_t>(self)->access(url)) {
      dispatch_async(dispatch_get_main_queue(), ^{ IFRecordRefusal(@"redirect", url, false); });
      IFSetCefString(target, "about:blank");
    }
    IFRelease(response);
    IFRelease(request);
    IFRelease(frame);
    IFRelease(browser);
  };
  return filter;
}

/// `access` may be nil: then the pages' own security policies alone say what they load.
cef_request_handler_t *IFMakeRequestHandler(IFNavigationRule rule, IFRequestRule access, IFPageNotices *notices, IFHiddenPageDelegate *server) {
  auto *request = IFMakeGuardHandler<cef_request_handler_t>(rule, notices);
  IFGuardOf<cef_request_handler_t>(request)->access = access;
  IFGuardOf<cef_request_handler_t>(request)->server = server;
  if (access) {
    request->get_resource_request_handler = [](cef_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                               cef_request_t *request, int navigation, int, const cef_string_t *initiator,
                                               int *) -> cef_resource_request_handler_t * {
      auto *handler = IFGuardOf<cef_request_handler_t>(self);
      NSString *url = IFStringFromUserFree(request->get_url(request));
      NSString *from = initiator && initiator->str ? [NSString stringWithCharacters:(const unichar *)initiator->str length:initiator->length] : @"";
      IFRelease(request);
      IFRelease(frame);
      IFRelease(browser);
      // The frames of the template have no business with what is around them.
      if (handler->server && !navigation && [url hasPrefix:@"https://editor/"] && ![from isEqualToString:@"https://editor"]) {
        return IFMakeResourceFilter(^BOOL(NSString *) { return NO; });
      }
      return IFMakeResourceFilter(handler->access, handler->server);
    };
  }
  request->on_render_process_terminated = [](cef_request_handler_t *self, cef_browser_t *browser,
                                             cef_termination_status_t status, int code, const cef_string_t *) {
    IFPageNotices *notices = IFGuardOf<cef_request_handler_t>(self)->notices;
    IFRelease(browser);
    fprintf(stderr, "ImageFlow: the editor page's renderer ended (status %d, code %d)\n", static_cast<int>(status), code);
    dispatch_async(dispatch_get_main_queue(), ^{ if (notices.ended) notices.ended(); });
  };
  // Every navigation of every frame, whoever started it, redirects included.
  request->on_before_browse = [](cef_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                 cef_request_t *request, int, int) -> int {
    auto *handler = IFGuardOf<cef_request_handler_t>(self);
    NSString *url = IFStringFromUserFree(request->get_url(request));
    const bool mainFrame = frame->is_main(frame) != 0;
    const bool allowed = handler->rule && handler->rule(url, mainFrame);
    if (!allowed) IFRecordRefusal(@"navigation", url, mainFrame);
    IFRelease(request);
    IFRelease(frame);
    IFRelease(browser);
    return allowed ? 0 : 1;
  };
  // Command-click and middle-click ask for a new tab here rather than through on_before_popup.
  request->on_open_urlfrom_tab = [](cef_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                    const cef_string_t *target, cef_window_open_disposition_t, int) -> int {
    NSString *url = target ? [NSString stringWithCharacters:(const unichar *)target->str length:target->length] : @"";
    IFRecordRefusal(@"popup", url, frame->is_main(frame) != 0);
    IFRelease(frame);
    IFRelease(browser);
    return 1;
  };
  return request;
}

/// `loaded` is called on the main queue for every document of the main frame.
cef_load_handler_t *IFMakeLoadHandler(void (^loaded)(void)) {
  auto *load = IFMakeGuardHandler<cef_load_handler_t>(nil);
  IFGuardOf<cef_load_handler_t>(load)->loaded = loaded;
  load->on_load_start = [](cef_load_handler_t *self, cef_browser_t *browser, cef_frame_t *frame, cef_transition_type_t) {
    void (^loaded)(void) = IFGuardOf<cef_load_handler_t>(self)->loaded;
    const bool mainFrame = frame->is_main(frame) != 0;
    IFRelease(frame);
    IFRelease(browser);
    if (mainFrame) dispatch_async(dispatch_get_main_queue(), loaded);
  };
  return load;
}

cef_download_handler_t *IFMakeDownloadHandler() {
  auto *download = IFMakeGuardHandler<cef_download_handler_t>(nil);
  download->can_download = [](cef_download_handler_t *self, cef_browser_t *browser, const cef_string_t *target,
                              const cef_string_t *) -> int {
    NSString *url = target ? [NSString stringWithCharacters:(const unichar *)target->str length:target->length] : @"";
    IFRecordRefusal(@"download", url, true);
    IFRelease(browser);
    return 0;
  };
  // For a download that did not ask can_download: claiming it and dropping the callback cancels it.
  download->on_before_download = [](cef_download_handler_t *self, cef_browser_t *browser, cef_download_item_t *item,
                                    const cef_string_t *, cef_before_download_callback_t *callback) -> int {
    IFRecordRefusal(@"download", IFStringFromUserFree(item->get_url(item)), true);
    IFRelease(callback);
    IFRelease(item);
    IFRelease(browser);
    return 1;
  };
  return download;
}

}  // namespace

extern "C" NSString *IFCEFRefusals(void) {
  NSData *data = [NSJSONSerialization dataWithJSONObject:gRefusals ?: @[] options:0 error:nil];
  return [[NSString alloc] initWithData:data ?: NSData.data encoding:NSUTF8StringEncoding];
}
