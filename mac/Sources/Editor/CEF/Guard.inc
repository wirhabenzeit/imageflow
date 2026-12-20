// Included by Bridge.mm after Popups.inc. What the book's template code may not do in a browser: navigate anywhere
// the app did not allow (IFNavigationRule), open a popup or a new window, or start a download.

namespace {

// The latest refusals, newest last, for the window checks (mac/checks/sandbox.mjs).
NSMutableArray<NSDictionary *> *gRefusals = nil;

void IFRecordRefusal(NSString *kind, NSString *url, bool mainFrame, bool offscreen) {
  if (!gRefusals) gRefusals = [NSMutableArray array];
  [gRefusals addObject:@{@"kind": kind, @"url": url, @"main": @(mainFrame), @"editor": @(offscreen)}];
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
  bool offscreen = false;
};

template <typename T>
IFGuardHandler<T> *IFGuardOf(void *self) { return reinterpret_cast<IFGuardHandler<T> *>(self); }

template <typename T>
T *IFMakeGuardHandler(IFNavigationRule rule, bool offscreen) {
  auto *handler = new IFGuardHandler<T>;
  handler->rule = rule;
  handler->offscreen = offscreen;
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

cef_request_handler_t *IFMakeRequestHandler(IFNavigationRule rule, bool offscreen) {
  auto *request = IFMakeGuardHandler<cef_request_handler_t>(rule, offscreen);
  // Every navigation of every frame, whoever started it, redirects included.
  request->on_before_browse = [](cef_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                 cef_request_t *request, int, int) -> int {
    auto *handler = IFGuardOf<cef_request_handler_t>(self);
    NSString *url = IFStringFromUserFree(request->get_url(request));
    const bool mainFrame = frame->is_main(frame) != 0;
    const bool allowed = handler->rule && handler->rule(url, mainFrame);
    if (!allowed) IFRecordRefusal(@"navigation", url, mainFrame, handler->offscreen);
    IFRelease(request);
    IFRelease(frame);
    IFRelease(browser);
    return allowed ? 0 : 1;
  };
  // Command-click and middle-click ask for a new tab here rather than through on_before_popup.
  request->on_open_urlfrom_tab = [](cef_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                    const cef_string_t *target, cef_window_open_disposition_t, int) -> int {
    NSString *url = target ? [NSString stringWithCharacters:(const unichar *)target->str length:target->length] : @"";
    IFRecordRefusal(@"popup", url, frame->is_main(frame) != 0, IFGuardOf<cef_request_handler_t>(self)->offscreen);
    IFRelease(frame);
    IFRelease(browser);
    return 1;
  };
  return request;
}

cef_download_handler_t *IFMakeDownloadHandler(bool offscreen) {
  auto *download = IFMakeGuardHandler<cef_download_handler_t>(nil, offscreen);
  download->can_download = [](cef_download_handler_t *self, cef_browser_t *browser, const cef_string_t *target,
                              const cef_string_t *) -> int {
    NSString *url = target ? [NSString stringWithCharacters:(const unichar *)target->str length:target->length] : @"";
    IFRecordRefusal(@"download", url, true, IFGuardOf<cef_download_handler_t>(self)->offscreen);
    IFRelease(browser);
    return 0;
  };
  // For a download that did not ask can_download: claiming it and dropping the callback cancels it.
  download->on_before_download = [](cef_download_handler_t *self, cef_browser_t *browser, cef_download_item_t *item,
                                    const cef_string_t *, cef_before_download_callback_t *callback) -> int {
    IFRecordRefusal(@"download", IFStringFromUserFree(item->get_url(item)), true,
                    IFGuardOf<cef_download_handler_t>(self)->offscreen);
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
