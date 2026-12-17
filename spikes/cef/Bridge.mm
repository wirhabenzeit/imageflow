#import "Bridge.h"

#import <AppKit/AppKit.h>
#import <objc/runtime.h>

#include <dispatch/dispatch.h>
#include <crt_externs.h>

#include <algorithm>
#include <atomic>
#include <climits>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <new>

#include "include/base/cef_build.h"
#include "include/cef_api_hash.h"
#include "include/cef_application_mac.h"
#include "include/capi/cef_app_capi.h"
#include "include/capi/cef_browser_capi.h"
#include "include/capi/cef_browser_process_handler_capi.h"
#include "include/capi/cef_client_capi.h"
#include "include/capi/cef_frame_capi.h"
#include "include/capi/cef_life_span_handler_capi.h"
#include "include/capi/cef_values_capi.h"
#include "include/internal/cef_types_mac.h"

@class IFCefBrowserBox;

namespace {

// --- NSApplication / CEF event handling ------------------------------------

std::atomic<bool> gHandlingSendEvent{false};
void (*gOriginalSendEvent)(id, SEL, NSEvent *) = nullptr;

// --- CEF process state ------------------------------------------------------

bool gCEFAttempted = false;
bool gCEFInitialized = false;
bool gCEFStopping = false;
bool gCEFInShutdown = false;
bool gCEFShutDown = false;
NSString *gTempCachePath = nil;

NSMutableArray<IFCefBrowserBox *> *gBoxes = nil;
char kIFBoxAssociationKey;

// External timer message pump state (main thread only).
NSTimer *gPumpTimer = nil;
bool gPumpActive = false;
bool gReentrancyDetected = false;
const int32_t kIFTimerDelayPlaceholder = INT_MAX;
const int64_t kIFMaxTimerDelay = 1000 / 30;  // 30 fps

// --- CEF C API client / app structures -------------------------------------

struct IFLifeSpanHandler;

struct IFClient {
  cef_client_t client;
  std::atomic<int> refs;
  IFLifeSpanHandler *lifeSpan;
  void *box;
};

struct IFLifeSpanHandler {
  cef_life_span_handler_t handler;
  std::atomic<int> refs;
  IFClient *client;
};

struct IFBrowserProcessHandler {
  cef_browser_process_handler_t handler;
  std::atomic<int> refs;
};

struct IFApp {
  cef_app_t app;
  std::atomic<int> refs;
  IFBrowserProcessHandler *browserProcessHandler;
};

void CEF_CALLBACK IFClientAddRef(cef_base_ref_counted_t *base) {
  auto *client = reinterpret_cast<IFClient *>(base);
  client->refs.fetch_add(1, std::memory_order_relaxed);
}

int CEF_CALLBACK IFClientRelease(cef_base_ref_counted_t *base) {
  auto *client = reinterpret_cast<IFClient *>(base);
  if (client->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) {
    IFLifeSpanHandler *lifeSpan = client->lifeSpan;
    client->lifeSpan = nullptr;
    if (lifeSpan) {
      lifeSpan->handler.base.release(&lifeSpan->handler.base);
    }
    delete client;
    return 1;
  }
  return 0;
}

int CEF_CALLBACK IFClientHasOneRef(cef_base_ref_counted_t *base) {
  auto *client = reinterpret_cast<IFClient *>(base);
  return client->refs.load(std::memory_order_acquire) == 1 ? 1 : 0;
}

int CEF_CALLBACK IFClientHasAtLeastOneRef(cef_base_ref_counted_t *base) {
  auto *client = reinterpret_cast<IFClient *>(base);
  return client->refs.load(std::memory_order_acquire) >= 1 ? 1 : 0;
}

void CEF_CALLBACK IFLifeSpanAddRef(cef_base_ref_counted_t *base) {
  auto *handler = reinterpret_cast<IFLifeSpanHandler *>(base);
  handler->refs.fetch_add(1, std::memory_order_relaxed);
}

int CEF_CALLBACK IFLifeSpanRelease(cef_base_ref_counted_t *base) {
  auto *handler = reinterpret_cast<IFLifeSpanHandler *>(base);
  if (handler->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) {
    delete handler;
    return 1;
  }
  return 0;
}

int CEF_CALLBACK IFLifeSpanHasOneRef(cef_base_ref_counted_t *base) {
  auto *handler = reinterpret_cast<IFLifeSpanHandler *>(base);
  return handler->refs.load(std::memory_order_acquire) == 1 ? 1 : 0;
}

int CEF_CALLBACK IFLifeSpanHasAtLeastOneRef(cef_base_ref_counted_t *base) {
  auto *handler = reinterpret_cast<IFLifeSpanHandler *>(base);
  return handler->refs.load(std::memory_order_acquire) >= 1 ? 1 : 0;
}

void CEF_CALLBACK IFBrowserProcessHandlerAddRef(cef_base_ref_counted_t *base) {
  auto *handler = reinterpret_cast<IFBrowserProcessHandler *>(base);
  handler->refs.fetch_add(1, std::memory_order_relaxed);
}

int CEF_CALLBACK IFBrowserProcessHandlerRelease(cef_base_ref_counted_t *base) {
  auto *handler = reinterpret_cast<IFBrowserProcessHandler *>(base);
  if (handler->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) {
    delete handler;
    return 1;
  }
  return 0;
}

int CEF_CALLBACK IFBrowserProcessHandlerHasOneRef(
    cef_base_ref_counted_t *base) {
  auto *handler = reinterpret_cast<IFBrowserProcessHandler *>(base);
  return handler->refs.load(std::memory_order_acquire) == 1 ? 1 : 0;
}

int CEF_CALLBACK IFBrowserProcessHandlerHasAtLeastOneRef(
    cef_base_ref_counted_t *base) {
  auto *handler = reinterpret_cast<IFBrowserProcessHandler *>(base);
  return handler->refs.load(std::memory_order_acquire) >= 1 ? 1 : 0;
}

void CEF_CALLBACK IFAppAddRef(cef_base_ref_counted_t *base) {
  auto *app = reinterpret_cast<IFApp *>(base);
  app->refs.fetch_add(1, std::memory_order_relaxed);
}

int CEF_CALLBACK IFAppRelease(cef_base_ref_counted_t *base) {
  auto *app = reinterpret_cast<IFApp *>(base);
  if (app->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) {
    IFBrowserProcessHandler *handler = app->browserProcessHandler;
    app->browserProcessHandler = nullptr;
    if (handler) {
      handler->handler.base.release(&handler->handler.base);
    }
    delete app;
    return 1;
  }
  return 0;
}

int CEF_CALLBACK IFAppHasOneRef(cef_base_ref_counted_t *base) {
  auto *app = reinterpret_cast<IFApp *>(base);
  return app->refs.load(std::memory_order_acquire) == 1 ? 1 : 0;
}

int CEF_CALLBACK IFAppHasAtLeastOneRef(cef_base_ref_counted_t *base) {
  auto *app = reinterpret_cast<IFApp *>(base);
  return app->refs.load(std::memory_order_acquire) >= 1 ? 1 : 0;
}

// --- Objective-C bridge objects --------------------------------------------

}  // namespace

@interface IFCefBrowserBox : NSObject
// Strong so CEF's raw parent_view handle stays valid until browser creation
// completes. The association/global registry cycle is broken on close.
@property(nonatomic, strong) NSView *container;
@property(nonatomic, assign) cef_browser_t *browser;
@property(nonatomic, copy) NSString *pendingURL;
@property(nonatomic, assign) BOOL closeRequested;
@property(nonatomic, assign) BOOL closed;
@end

@implementation IFCefBrowserBox
@end

@interface IFCefBrowserContainerView : NSView
@end

@implementation IFCefBrowserContainerView

- (instancetype)initWithFrame:(NSRect)frameRect {
  self = [super initWithFrame:frameRect];
  if (self) {
    self.wantsLayer = YES;
    self.autoresizesSubviews = YES;
  }
  return self;
}

- (NSView *)hitTest:(NSPoint)point {
  // During a sheet switch the browser is kept drawable but must not accept
  // clicks meant for the cached native sheet underneath.
  return self.alphaValue < 0.5 ? nil : [super hitTest:point];
}

- (void)didAddSubview:(NSView *)subview {
  [super didAddSubview:subview];
  // CEF creates its browser view for the initial bounds. Keep it filling the
  // container even if the container was resized before creation completed.
  [subview setFrame:self.bounds];
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
  [super resizeSubviewsWithOldSize:oldSize];
  const NSRect bounds = self.bounds;
  for (NSView *subview in self.subviews) {
    [subview setFrame:bounds];
  }
}

@end

namespace {

// --- Helpers ----------------------------------------------------------------

void IFSendEvent(id self, SEL _cmd, NSEvent *event) {
  const bool wasHandling =
      gHandlingSendEvent.load(std::memory_order_relaxed);
  gHandlingSendEvent.store(true, std::memory_order_relaxed);
  if (gOriginalSendEvent) {
    gOriginalSendEvent(self, _cmd, event);
  }
  gHandlingSendEvent.store(wasHandling, std::memory_order_relaxed);
}

bool IFSetCefString(cef_string_t *out, const char *utf8) {
  if (!out) {
    return false;
  }
  if (!utf8) {
    utf8 = "";
  }
  return cef_string_from_utf8(utf8, std::strlen(utf8), out) != 0;
}

void IFRemoveTempCache(void) {
  if (gTempCachePath.length > 0) {
    [[NSFileManager defaultManager] removeItemAtPath:gTempCachePath
                                               error:nil];
  }
  gTempCachePath = nil;
}

void IFRegisterBox(IFCefBrowserBox *box) {
  if (!gBoxes) {
    gBoxes = [NSMutableArray array];
  }
  [gBoxes addObject:box];
}

void IFUnregisterBox(IFCefBrowserBox *box) {
  if (!box || !gBoxes) {
    return;
  }
  const NSUInteger index = [gBoxes indexOfObjectIdenticalTo:box];
  if (index != NSNotFound) {
    [gBoxes removeObjectAtIndex:index];
  }
}

IFCefBrowserBox *IFBoxForView(NSView *view) {
  if (!view) {
    return nil;
  }
  id object = objc_getAssociatedObject(view, &kIFBoxAssociationKey);
  if ([object isKindOfClass:[IFCefBrowserBox class]]) {
    return (IFCefBrowserBox *)object;
  }
  return nil;
}

void IFLoadURLInBrowser(cef_browser_t *browser, NSString *urlString) {
  if (!browser || urlString.length == 0) {
    return;
  }
  const char *utf8 = urlString.UTF8String;
  if (!utf8 || !*utf8) {
    return;
  }
  cef_frame_t *frame = browser->get_main_frame(browser);
  if (!frame) {
    return;
  }
  cef_string_t cefURL{};
  if (IFSetCefString(&cefURL, utf8)) {
    frame->load_url(frame, &cefURL);
  }
  cef_string_clear(&cefURL);
  frame->base.release(&frame->base);
}

// --- External timer message pump -------------------------------------------

void IFScheduleWorkOnMain(int64_t delay_ms);
void IFPumpDoWork(void);

void IFKillPumpTimer(void) {
  if (gPumpTimer) {
    [gPumpTimer invalidate];
    gPumpTimer = nil;
  }
}

void IFPumpTimerFired(void) {
  gPumpTimer = nil;
  IFPumpDoWork();
}

bool IFPumpPerformWork(void) {
  if (gPumpActive) {
    // Re-entrant call while cef_do_message_loop_work() is on the stack.
    gReentrancyDetected = true;
    return false;
  }
  gReentrancyDetected = false;
  gPumpActive = true;
  cef_do_message_loop_work();
  gPumpActive = false;
  return gReentrancyDetected;
}

void IFPumpDoWork(void) {
  if (!gCEFInitialized || gCEFInShutdown) {
    return;
  }
  const bool wasReentrant = IFPumpPerformWork();
  if (!gCEFInitialized || gCEFInShutdown) {
    return;
  }
  if (wasReentrant) {
    // Finish discarded work as soon as possible.
    IFScheduleWorkOnMain(0);
  } else if (gPumpTimer == nil) {
    // Keep processing at a bounded frame rate even if CEF stops requesting
    // work explicitly.
    IFScheduleWorkOnMain(kIFTimerDelayPlaceholder);
  }
}

void IFHandleScheduleWork(int64_t delay_ms) {
  if (!gCEFInitialized || gCEFInShutdown) {
    return;
  }
  if (delay_ms == kIFTimerDelayPlaceholder && gPumpTimer != nil) {
    return;
  }

  IFKillPumpTimer();

  if (delay_ms <= 0) {
    IFPumpDoWork();
    return;
  }

  if (delay_ms > kIFMaxTimerDelay) {
    delay_ms = kIFMaxTimerDelay;
  }

  const NSTimeInterval interval =
      static_cast<NSTimeInterval>(delay_ms) / 1000.0;
  NSTimer *timer = [NSTimer timerWithTimeInterval:interval
                                          repeats:NO
                                            block:^(NSTimer *t) {
                                              (void)t;
                                              IFPumpTimerFired();
                                            }];
  gPumpTimer = timer;
  NSRunLoop *runLoop = [NSRunLoop currentRunLoop];
  [runLoop addTimer:timer forMode:NSRunLoopCommonModes];
  [runLoop addTimer:timer forMode:NSEventTrackingRunLoopMode];
}

void IFScheduleWorkOnMain(int64_t delay_ms) {
  // This may be called from any thread by CEF.
  dispatch_async(dispatch_get_main_queue(), ^{
    IFHandleScheduleWork(delay_ms);
  });
}

// --- CEF callbacks ----------------------------------------------------------

cef_life_span_handler_t *CEF_CALLBACK
IFClientGetLifeSpanHandler(cef_client_t *self) {
  auto *client = reinterpret_cast<IFClient *>(self);
  if (!client || !client->lifeSpan) {
    return nullptr;
  }
  IFLifeSpanHandler *handler = client->lifeSpan;
  handler->handler.base.add_ref(&handler->handler.base);
  return &handler->handler;
}

void CEF_CALLBACK IFOnAfterCreated(cef_life_span_handler_t *self,
                                   cef_browser_t *browser) {
  auto *handler = reinterpret_cast<IFLifeSpanHandler *>(self);
  IFClient *client = handler ? handler->client : nullptr;
  if (!client || !browser) {
    if (browser) {
      browser->base.release(&browser->base);
    }
    return;
  }
  IFCefBrowserBox *box =
      (__bridge IFCefBrowserBox *)(client->box);
  if (!box) {
    browser->base.release(&browser->base);
    return;
  }

  // Keep the callback's reference as our stored browser reference.
  box.browser = browser;

  if (!box.closeRequested && box.pendingURL.length > 0) {
    NSString *pending = box.pendingURL;
    box.pendingURL = nil;
    IFLoadURLInBrowser(browser, pending);
  }
}

int CEF_CALLBACK IFOnBeforePopup(
    cef_life_span_handler_t *self,
    cef_browser_t *browser,
    cef_frame_t *frame,
    int popup_id,
    const cef_string_t *target_url,
    const cef_string_t *target_frame_name,
    cef_window_open_disposition_t target_disposition,
    int user_gesture,
    const cef_popup_features_t *popupFeatures,
    cef_window_info_t *windowInfo,
    cef_client_t **client,
    cef_browser_settings_t *settings,
    cef_dictionary_value_t **extra_info,
    int *no_javascript_access) {
  (void)self;
  (void)popup_id;
  (void)target_url;
  (void)target_frame_name;
  (void)target_disposition;
  (void)user_gesture;
  (void)popupFeatures;
  (void)windowInfo;
  (void)client;
  (void)settings;
  (void)extra_info;
  (void)no_javascript_access;

  if (frame) {
    frame->base.release(&frame->base);
  }
  if (browser) {
    browser->base.release(&browser->base);
  }
  // Never create top-level CEF windows; cancel all popups.
  return 1;
}

int CEF_CALLBACK IFDoClose(cef_life_span_handler_t *self,
                           cef_browser_t *browser) {
  auto *handler = reinterpret_cast<IFLifeSpanHandler *>(self);
  IFClient *client = handler ? handler->client : nullptr;
  IFCefBrowserBox *box = nil;
  if (client && client->box) {
    box = (__bridge IFCefBrowserBox *)(client->box);
  }

  if (browser) {
    browser->base.release(&browser->base);
  }

  if (box) {
    IFCefBrowserBox *strongBox = box;
    // Returning true below prevents CEF from sending performClose: to our
    // host NSWindow. Tear down only CEF's child browser view asynchronously;
    // CefBrowserHostView::dealloc then finishes the browser close.
    dispatch_async(dispatch_get_main_queue(), ^{
      NSView *container = strongBox.container;
      if (!container) {
        return;
      }
      NSArray<NSView *> *subviews = [container.subviews copy];
      for (NSView *subview in subviews) {
        [subview removeFromSuperview];
      }
    });
  }

  return 1;  // Handled by us; do not close the enclosing application window.
}

void CEF_CALLBACK IFOnBeforeClose(cef_life_span_handler_t *self,
                                  cef_browser_t *browser) {
  auto *handler = reinterpret_cast<IFLifeSpanHandler *>(self);
  IFClient *client = handler ? handler->client : nullptr;
  IFCefBrowserBox *box = nil;
  if (client && client->box) {
    box = (__bridge IFCefBrowserBox *)(client->box);
  }

  if (box) {
    if (box.browser) {
      cef_browser_t *stored = box.browser;
      box.browser = nullptr;
      stored->base.release(&stored->base);
    }
  }
  if (browser) {
    browser->base.release(&browser->base);
  }

  if (box) {
    box.closed = YES;
    box.pendingURL = nil;
    NSView *container = box.container;
    if (container) {
      id associated = objc_getAssociatedObject(container, &kIFBoxAssociationKey);
      if (associated == box) {
        objc_setAssociatedObject(container, &kIFBoxAssociationKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      }
    }
    box.container = nil;
    IFUnregisterBox(box);
  }
}

cef_browser_process_handler_t *CEF_CALLBACK
IFAppGetBrowserProcessHandler(cef_app_t *self) {
  auto *app = reinterpret_cast<IFApp *>(self);
  if (!app || !app->browserProcessHandler) {
    return nullptr;
  }
  IFBrowserProcessHandler *handler = app->browserProcessHandler;
  handler->handler.base.add_ref(&handler->handler.base);
  return &handler->handler;
}

void CEF_CALLBACK IFOnScheduleMessagePumpWork(
    cef_browser_process_handler_t *self,
    int64_t delay_ms) {
  (void)self;
  IFScheduleWorkOnMain(delay_ms);
}

bool IFStartBrowserCreation(IFCefBrowserBox *box, NSString *urlString) {
  if (!box || box.closed || box.closeRequested || box.browser) {
    return false;
  }
  NSView *container = box.container;
  if (!container) {
    return false;
  }

  IFClient *client = new (std::nothrow) IFClient{};
  if (!client) {
    return false;
  }
  IFLifeSpanHandler *lifeSpan = new (std::nothrow) IFLifeSpanHandler{};
  if (!lifeSpan) {
    delete client;
    return false;
  }

  client->client.base.size = sizeof(cef_client_t);
  client->client.base.add_ref = IFClientAddRef;
  client->client.base.release = IFClientRelease;
  client->client.base.has_one_ref = IFClientHasOneRef;
  client->client.base.has_at_least_one_ref = IFClientHasAtLeastOneRef;
  client->client.get_life_span_handler = IFClientGetLifeSpanHandler;
  client->refs.store(1, std::memory_order_relaxed);
  client->lifeSpan = lifeSpan;
  client->box = (__bridge void *)box;

  lifeSpan->handler.base.size = sizeof(cef_life_span_handler_t);
  lifeSpan->handler.base.add_ref = IFLifeSpanAddRef;
  lifeSpan->handler.base.release = IFLifeSpanRelease;
  lifeSpan->handler.base.has_one_ref = IFLifeSpanHasOneRef;
  lifeSpan->handler.base.has_at_least_one_ref = IFLifeSpanHasAtLeastOneRef;
  lifeSpan->handler.on_after_created = IFOnAfterCreated;
  lifeSpan->handler.on_before_popup = IFOnBeforePopup;
  lifeSpan->handler.do_close = IFDoClose;
  lifeSpan->handler.on_before_close = IFOnBeforeClose;
  lifeSpan->refs.store(1, std::memory_order_relaxed);
  lifeSpan->client = client;

  cef_window_info_t windowInfo{};
  windowInfo.size = sizeof(cef_window_info_t);
  const NSRect bounds = container.bounds;
  const int width =
      std::max(1, static_cast<int>(std::lround(bounds.size.width)));
  const int height =
      std::max(1, static_cast<int>(std::lround(bounds.size.height)));
  windowInfo.bounds.x = 0;
  windowInfo.bounds.y = 0;
  windowInfo.bounds.width = width;
  windowInfo.bounds.height = height;
  windowInfo.hidden = 0;
  windowInfo.parent_view = (__bridge void *)container;
  windowInfo.windowless_rendering_enabled = 0;
  windowInfo.runtime_style = CEF_RUNTIME_STYLE_ALLOY;

  cef_browser_settings_t browserSettings{};
  browserSettings.size = sizeof(cef_browser_settings_t);
  browserSettings.background_color = 0xFFFFFFFFu;

  NSString *url = urlString.length > 0 ? urlString : @"about:blank";
  const char *urlCString = url.UTF8String;
  if (!urlCString || !*urlCString) {
    urlCString = "about:blank";
  }
  cef_string_t cefURL{};
  if (!IFSetCefString(&cefURL, urlCString)) {
    cef_string_clear(&cefURL);
    delete lifeSpan;
    // Not given to CEF yet; release our local client reference.
    client->lifeSpan = nullptr;
    client->client.base.release(&client->client.base);
    return false;
  }

  // Transfer the initial client reference (refs == 1) to CEF.
  const int created = cef_browser_host_create_browser(
      &windowInfo, &client->client, &cefURL, &browserSettings, nullptr,
      nullptr);
  cef_string_clear(&cefURL);
  return created != 0;
}

void IFRequestCloseForBox(IFCefBrowserBox *box) {
  if (!box || box.closed || box.closeRequested || !box.browser) {
    return;
  }
  box.closeRequested = YES;
  cef_browser_host_t *host = box.browser->get_host(box.browser);
  if (host) {
    host->close_browser(host, 1);
    host->base.release(&host->base);
  }
}

}  // namespace

// --- CefAppProtocol implementation on NSApplication -------------------------

@interface NSApplication (IFCEFApplication) <CefAppProtocol>
@end

@implementation NSApplication (IFCEFApplication)

- (BOOL)isHandlingSendEvent {
  return gHandlingSendEvent.load(std::memory_order_relaxed) ? YES : NO;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
  gHandlingSendEvent.store(handlingSendEvent != NO,
                           std::memory_order_relaxed);
}

@end

// --- Public C API -----------------------------------------------------------

extern "C" {

void IFPrepareApplication(void) {
  static dispatch_once_t onceToken;
  dispatch_once(&onceToken, ^{
    Class appClass = [NSApplication class];

    // All CEF Mac applications must expose CefAppProtocol on NSApplication.
    if (!class_conformsToProtocol(appClass, @protocol(CefAppProtocol))) {
      class_addProtocol(appClass, @protocol(CefAppProtocol));
    }
    if (!class_conformsToProtocol(appClass, @protocol(CrAppProtocol))) {
      class_addProtocol(appClass, @protocol(CrAppProtocol));
    }
    if (!class_conformsToProtocol(appClass, @protocol(CrAppControlProtocol))) {
      class_addProtocol(appClass, @protocol(CrAppControlProtocol));
    }

    // Wrap -[NSApplication sendEvent:] so CEF/Chromium can detect when a send
    // event is on the stack, without requiring an NSPrincipalClass subclass.
    Method method =
        class_getInstanceMethod(appClass, @selector(sendEvent:));
    if (method) {
      gOriginalSendEvent =
          reinterpret_cast<decltype(gOriginalSendEvent)>(
              method_getImplementation(method));
      method_setImplementation(method, reinterpret_cast<IMP>(IFSendEvent));
    }
  });
}

bool IFStartCEF(void) {
  if (![NSThread isMainThread]) {
    return false;
  }
  @autoreleasepool {
    if (gCEFInitialized) {
      return true;
    }
    if (gCEFAttempted || gCEFShutDown) {
      return false;
    }

    IFPrepareApplication();
    gCEFAttempted = true;

    // Required by the C API before any other CEF API call.
    cef_api_hash(CEF_API_VERSION, 0);

    NSString *tempDir = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[NSString
            stringWithFormat:@"imageflow-cef-%@", NSUUID.UUID.UUIDString]];
    NSError *error = nil;
    if (![[NSFileManager defaultManager]
            createDirectoryAtPath:tempDir
      withIntermediateDirectories:YES
                       attributes:nil
                            error:&error]) {
      return false;
    }
    gTempCachePath = tempDir;

    cef_settings_t settings{};
    settings.size = sizeof(cef_settings_t);
    settings.no_sandbox = 1;
    settings.multi_threaded_message_loop = 0;
    settings.external_message_pump = 1;
    settings.windowless_rendering_enabled = 0;
    const char *probePort = getenv("CEF_PROBE_PORT");
    settings.remote_debugging_port = getenv("CEF_SMOKE") && probePort ? atoi(probePort) : 0;
    settings.log_severity = LOGSEVERITY_WARNING;
    settings.background_color = 0xFFFFFFFFu;

    const char *cachePath = tempDir.UTF8String;
    if (!cachePath || !*cachePath ||
        !IFSetCefString(&settings.cache_path, cachePath) ||
        !IFSetCefString(&settings.root_cache_path, cachePath)) {
      cef_string_clear(&settings.cache_path);
      cef_string_clear(&settings.root_cache_path);
      IFRemoveTempCache();
      return false;
    }

    IFApp *app = new (std::nothrow) IFApp{};
    IFBrowserProcessHandler *browserProcessHandler =
        new (std::nothrow) IFBrowserProcessHandler{};
    if (!app || !browserProcessHandler) {
      delete app;
      delete browserProcessHandler;
      cef_string_clear(&settings.cache_path);
      cef_string_clear(&settings.root_cache_path);
      IFRemoveTempCache();
      return false;
    }

    browserProcessHandler->handler.base.size =
        sizeof(cef_browser_process_handler_t);
    browserProcessHandler->handler.base.add_ref =
        IFBrowserProcessHandlerAddRef;
    browserProcessHandler->handler.base.release =
        IFBrowserProcessHandlerRelease;
    browserProcessHandler->handler.base.has_one_ref =
        IFBrowserProcessHandlerHasOneRef;
    browserProcessHandler->handler.base.has_at_least_one_ref =
        IFBrowserProcessHandlerHasAtLeastOneRef;
    browserProcessHandler->handler.on_schedule_message_pump_work =
        IFOnScheduleMessagePumpWork;
    browserProcessHandler->refs.store(1, std::memory_order_relaxed);

    app->app.base.size = sizeof(cef_app_t);
    app->app.base.add_ref = IFAppAddRef;
    app->app.base.release = IFAppRelease;
    app->app.base.has_one_ref = IFAppHasOneRef;
    app->app.base.has_at_least_one_ref = IFAppHasAtLeastOneRef;
    app->app.get_browser_process_handler = IFAppGetBrowserProcessHandler;
    app->refs.store(1, std::memory_order_relaxed);
    app->browserProcessHandler = browserProcessHandler;

    cef_main_args_t mainArgs{};
    mainArgs.argc = *_NSGetArgc();
    mainArgs.argv = *_NSGetArgv();

    // cef_initialize takes ownership of the application reference.
    const bool initialized =
        cef_initialize(&mainArgs, &settings, &app->app, nullptr) != 0;
    cef_string_clear(&settings.cache_path);
    cef_string_clear(&settings.root_cache_path);

    if (!initialized) {
      IFRemoveTempCache();
      return false;
    }

    gCEFInitialized = true;
    gCEFStopping = false;
    gCEFInShutdown = false;
    gCEFShutDown = false;

    // Kick the external pump so initialization work starts promptly.
    IFScheduleWorkOnMain(0);
    return true;
  }
}

NSView *IFCreateBrowser(NSRect frame, const char *url) {
  if (![NSThread isMainThread] || !gCEFInitialized || gCEFStopping) {
    return nil;
  }
  @autoreleasepool {
    IFCefBrowserContainerView *container =
        [[IFCefBrowserContainerView alloc] initWithFrame:frame];
    IFCefBrowserBox *box = [[IFCefBrowserBox alloc] init];
    box.container = container;

    IFRegisterBox(box);
    objc_setAssociatedObject(container, &kIFBoxAssociationKey, box,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSString *urlString = nil;
    if (url && *url) {
      urlString = [NSString stringWithUTF8String:url];
    }
    if (urlString.length == 0) {
      urlString = @"about:blank";
    }

    if (!IFStartBrowserCreation(box, urlString)) {
      IFUnregisterBox(box);
      objc_setAssociatedObject(container, &kIFBoxAssociationKey, nil,
                               OBJC_ASSOCIATION_RETAIN_NONATOMIC);
      return nil;
    }
    return container;
  }
}

void IFNavigate(NSView *view, const char *url) {
  if (!view || !url) {
    return;
  }
  if (![NSThread isMainThread]) {
    NSString *urlString = [NSString stringWithUTF8String:url];
    if (urlString.length == 0) {
      return;
    }
    __weak NSView *weakView = view;
    dispatch_async(dispatch_get_main_queue(), ^{
      NSView *strongView = weakView;
      if (strongView) {
        IFNavigate(strongView, urlString.UTF8String);
      }
    });
    return;
  }
  if (!gCEFInitialized || gCEFStopping) {
    return;
  }

  IFCefBrowserBox *box = IFBoxForView(view);
  if (!box || box.closed) {
    return;
  }
  NSString *urlString = [NSString stringWithUTF8String:url];
  if (urlString.length == 0) {
    return;
  }

  if (!box.browser) {
    box.pendingURL = urlString;
    return;
  }

  cef_frame_t *frame = box.browser->get_main_frame(box.browser);
  if (!frame) {
    box.pendingURL = urlString;
    return;
  }
  const char *utf8 = urlString.UTF8String;
  cef_string_t cefURL{};
  if (IFSetCefString(&cefURL, utf8)) {
    frame->load_url(frame, &cefURL);
  }
  cef_string_clear(&cefURL);
  frame->base.release(&frame->base);
}

void IFStopCEF(void) {
  if (![NSThread isMainThread]) {
    dispatch_sync(dispatch_get_main_queue(), ^{
      IFStopCEF();
    });
    return;
  }
  if (!gCEFInitialized || gCEFStopping) {
    return;
  }

  @autoreleasepool {
    gCEFStopping = true;
    // Drain AppKit views and Objective-C browser references while CEF is still alive.
    @autoreleasepool {
    for (IFCefBrowserBox *box in [gBoxes copy]) {
      IFRequestCloseForBox(box);
    }

    // Pump CEF and the AppKit run loop until every embedded browser has
    // reported on_before_close (or the safety timeout expires).
    const NSTimeInterval deadline =
        [NSDate timeIntervalSinceReferenceDate] + 5.0;
    while (gBoxes.count > 0 &&
           [NSDate timeIntervalSinceReferenceDate] < deadline) {
      for (IFCefBrowserBox *box in [gBoxes copy]) {
        IFRequestCloseForBox(box);
      }
      if (gCEFInitialized && !gCEFInShutdown && !gPumpActive) {
        IFPumpPerformWork();
      }
      [[NSRunLoop currentRunLoop]
          runMode:NSDefaultRunLoopMode
       beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }

    if (gBoxes.count > 0) {
      // Fallback: remove CEF's browser host views so CefBrowserHostView's
      // dealloc can force destruction without touching our host NSWindow.
      for (IFCefBrowserBox *box in [gBoxes copy]) {
        NSView *container = box.container;
        if (!container) {
          continue;
        }
        NSArray<NSView *> *subviews = [container.subviews copy];
        for (NSView *subview in subviews) {
          [subview removeFromSuperview];
        }
      }
      const NSTimeInterval fallbackDeadline =
          [NSDate timeIntervalSinceReferenceDate] + 1.0;
      while (gBoxes.count > 0 &&
             [NSDate timeIntervalSinceReferenceDate] < fallbackDeadline) {
        if (gCEFInitialized && !gCEFInShutdown && !gPumpActive) {
          IFPumpPerformWork();
        }
        [[NSRunLoop currentRunLoop]
            runMode:NSDefaultRunLoopMode
         beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
      }
    }

    }
    IFKillPumpTimer();
    gCEFInShutdown = true;
    gCEFInitialized = false;
    cef_shutdown();

    // Do not call any CEF functions after cef_shutdown().
    for (IFCefBrowserBox *box in gBoxes) {
      NSView *container = box.container;
      if (container) {
        id associated =
            objc_getAssociatedObject(container, &kIFBoxAssociationKey);
        if (associated == box) {
          objc_setAssociatedObject(container, &kIFBoxAssociationKey, nil,
                                   OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
      }
      box.browser = nullptr;
      box.container = nil;
    }
    [gBoxes removeAllObjects];

    gCEFStopping = false;
    gCEFShutDown = true;
    IFRemoveTempCache();
  }
}

}  // extern "C"
