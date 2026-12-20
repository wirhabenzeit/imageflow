// The Chromium Embedded Framework (C API) behind CEFEngine: an external message pump on the main thread,
// a windowless editor and windowed previews, cookies, and DevTools-protocol evaluation and capture.
#import "Bridge.h"

#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <QuartzCore/QuartzCore.h>
#import <IOSurface/IOSurface.h>
#include "include/capi/cef_render_handler_capi.h"

#include <dispatch/dispatch.h>
#include <crt_externs.h>
#include <dlfcn.h>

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
#include "include/capi/cef_context_menu_handler_capi.h"
#include "include/capi/cef_cookie_capi.h"
#include "include/capi/cef_display_handler_capi.h"
#include "include/capi/cef_download_handler_capi.h"
#include "include/capi/cef_frame_capi.h"
#include "include/capi/cef_life_span_handler_capi.h"
#include "include/capi/cef_menu_model_capi.h"
#include "include/capi/cef_parser_capi.h"
#include "include/capi/cef_request_handler_capi.h"
#include "include/capi/cef_values_capi.h"
#include "include/internal/cef_types_mac.h"

@class IFCefBrowserBox;
@class IFCefDevToolsState;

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
// Hidden pages are browsers too and have to be gone before CEF shuts down (HiddenPage.inc).
void IFCloseHiddenPages();
bool IFHiddenPagesLeft();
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
  cef_render_handler_t *render;
  cef_display_handler_t *display;
  cef_context_menu_handler_t *contextMenu;
  cef_keyboard_handler_t *keyboard;
  cef_request_handler_t *request;
  cef_download_handler_t *download;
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
      // The handler may outlive the client; drop its back-pointer before it is
      // released and this client is deleted, so its callbacks see a null
      // client instead of a dangling one.
      lifeSpan->client = nullptr;
      lifeSpan->handler.base.release(&lifeSpan->handler.base);
    }
    if (client->render) client->render->base.release(&client->render->base);
    if (client->display) client->display->base.release(&client->display->base);
    if (client->contextMenu) client->contextMenu->base.release(&client->contextMenu->base);
    if (client->keyboard) client->keyboard->base.release(&client->keyboard->base);
    if (client->request) client->request->base.release(&client->request->base);
    if (client->download) client->download->base.release(&client->download->base);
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
@property(nonatomic, copy) IFNavigationRule rule;
@property(nonatomic, copy) NSString *pendingURL;
@property(nonatomic, assign) BOOL closeRequested;
@property(nonatomic, assign) BOOL closed;
// Lazily attached DevTools observer for evaluations and snapshot captures.
@property(nonatomic, strong) IFCefDevToolsState *devTools;
@end

@implementation IFCefBrowserBox
@end

@interface IFCefDevToolsPending : NSObject
@property(nonatomic, copy) void (^scriptCompletion)(NSString *, NSString *);
@property(nonatomic, copy) void (^captureCompletion)(NSData *, NSString *);
@end

@implementation IFCefDevToolsPending
@end

@interface IFCefDevToolsState : NSObject {
  __weak IFCefBrowserBox *_box;
  void *_observer;
  void *_registration;
  NSMutableDictionary<NSNumber *, IFCefDevToolsPending *> *_pending;
  BOOL _invalidated;
}
- (instancetype)initWithBox:(IFCefBrowserBox *)box;
- (void)evaluateJavaScript:(NSString *)expression completion:(void (^)(NSString *, NSString *))completion;
- (void)captureX:(double)x y:(double)y width:(double)width height:(double)height scale:(double)scale completion:(void (^)(NSData *, NSString *))completion;
- (void)handleResult:(int)messageID success:(BOOL)success data:(NSData *)data;
- (void)invalidateWithError:(NSString *)error;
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
  @try {
    if (gOriginalSendEvent) {
      gOriginalSendEvent(self, _cmd, event);
    }
  } @finally {
    // An exception escaping -[NSApplication sendEvent:] must not leave the
    // flag stuck at true, or Chromium would misdetect every later event.
    gHandlingSendEvent.store(wasHandling, std::memory_order_relaxed);
  }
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

void IFSendBrowserClose(IFCefBrowserBox *box) {
  if (!box || !box.browser) {
    return;
  }
  cef_browser_host_t *host = box.browser->get_host(box.browser);
  if (!host) {
    return;
  }
  host->close_browser(host, 1);
  host->base.release(&host->base);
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

  if (box.closeRequested) {
    // Close requested while creation was still pending.
    IFSendBrowserClose(box);
    return;
  }

  if (box.pendingURL.length > 0) {
    NSString *pending = box.pendingURL;
    box.pendingURL = nil;
    IFLoadURLInBrowser(browser, pending);
  }
}

void IFRecordRefusal(NSString *kind, NSString *url, bool mainFrame, bool offscreen);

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
  (void)popup_id;
  (void)target_frame_name;
  (void)target_disposition;
  (void)user_gesture;
  (void)popupFeatures;
  (void)windowInfo;
  (void)client;
  (void)settings;
  (void)extra_info;
  (void)no_javascript_access;

  auto *handler = reinterpret_cast<IFLifeSpanHandler *>(self);
  IFClient *owner = handler ? handler->client : nullptr;
  IFRecordRefusal(@"popup", target_url ? [NSString stringWithCharacters:(const unichar *)target_url->str
                                                                 length:target_url->length] : @"",
                  frame && frame->is_main(frame), owner && owner->render);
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

  if (client && client->render) return 0;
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
    if (box.devTools) {
      [box.devTools invalidateWithError:@"The embedded browser closed."];
      box.devTools = nil;
    }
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
    // The box is going away and no longer retains itself through the client's
    // raw pointer; drop it so any later life-span callback cannot bridge a
    // deallocated object.
    if (client) {
      client->box = nullptr;
    }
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

}  // namespace

// Pointer input of the windowless editor (Popups.inc) is used by the surface's mouse handling.
extern "C" {
int IFSurfaceMouseButton(NSView *view, NSEvent *event, uint32_t *flags);
void IFResetSurfaceInput(NSView *view);
}

#include "Surface.inc"
#include "Popups.inc"
#include "Guard.inc"

namespace {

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
  if ([container isKindOfClass:IFSurface.class]) {
    windowInfo.windowless_rendering_enabled = 1;
    windowInfo.shared_texture_enabled = !getenv("IMAGEFLOW_OSR_SOFTWARE");
    client->render = IFMakeRenderHandler((IFSurface *)container);
    client->client.get_render_handler = [](cef_client_t *self) {
      auto *render = reinterpret_cast<IFClient *>(self)->render;
      render->base.add_ref(&render->base);
      return render;
    };
    IFInstallPopupSupport(client->render);
    auto *surface = (IFSurface *)container;
    client->display = IFMakeDisplayHandler(surface);
    client->client.get_display_handler = [](cef_client_t *self) {
      auto *display = reinterpret_cast<IFClient *>(self)->display;
      display->base.add_ref(&display->base);
      return display;
    };
    client->contextMenu = IFMakeContextMenuHandler(surface);
    client->client.get_context_menu_handler = [](cef_client_t *self) {
      auto *menu = reinterpret_cast<IFClient *>(self)->contextMenu;
      menu->base.add_ref(&menu->base);
      return menu;
    };
    client->keyboard = IFMakeKeyboardHandler(surface);
    client->client.get_keyboard_handler = [](cef_client_t *self) {
      auto *keyboard = reinterpret_cast<IFClient *>(self)->keyboard;
      keyboard->base.add_ref(&keyboard->base);
      return keyboard;
    };
  }
  windowInfo.runtime_style = CEF_RUNTIME_STYLE_ALLOY;

  client->request = IFMakeRequestHandler(box.rule, client->render != nullptr);
  client->client.get_request_handler = [](cef_client_t *self) {
    auto *request = reinterpret_cast<IFClient *>(self)->request;
    request->base.add_ref(&request->base);
    return request;
  };
  client->download = IFMakeDownloadHandler(client->render != nullptr);
  client->client.get_download_handler = [](cef_client_t *self) {
    auto *download = reinterpret_cast<IFClient *>(self)->download;
    download->base.add_ref(&download->base);
    return download;
  };

  cef_browser_settings_t browserSettings{};
  browserSettings.size = sizeof(cef_browser_settings_t);
  if (client->render) browserSettings.windowless_frame_rate = 60;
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
  if (!box || box.closed) {
    return;
  }
  if (!box.browser) {
    // Creation may still be pending; on_after_created will finish closing.
    box.closeRequested = YES;
    box.pendingURL = nil;
    return;
  }
  if (box.closeRequested) {
    return;
  }
  box.closeRequested = YES;
  if ([box.container isKindOfClass:IFSurface.class]) IFResetSurfaceInput(box.container);
  IFSendBrowserClose(box);
}

// --- Cookie manager callback ------------------------------------------------

struct IFCookieWait {
  std::atomic<int> refs;
  std::atomic<bool> done;
  std::atomic<bool> success;
};

void IFCookieWaitUnref(IFCookieWait *wait) {
  if (wait && wait->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) {
    delete wait;
  }
}

struct IFCookieCallback {
  cef_set_cookie_callback_t handler;
  std::atomic<int> refs;
  IFCookieWait *wait;
};

void CEF_CALLBACK IFCookieCallbackAddRef(cef_base_ref_counted_t *base) {
  auto *callback = reinterpret_cast<IFCookieCallback *>(base);
  callback->refs.fetch_add(1, std::memory_order_relaxed);
}

int CEF_CALLBACK IFCookieCallbackRelease(cef_base_ref_counted_t *base) {
  auto *callback = reinterpret_cast<IFCookieCallback *>(base);
  if (callback->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) {
    if (callback->wait) {
      IFCookieWaitUnref(callback->wait);
      callback->wait = nullptr;
    }
    delete callback;
    return 1;
  }
  return 0;
}

int CEF_CALLBACK IFCookieCallbackHasOneRef(cef_base_ref_counted_t *base) {
  auto *callback = reinterpret_cast<IFCookieCallback *>(base);
  return callback->refs.load(std::memory_order_acquire) == 1 ? 1 : 0;
}

int CEF_CALLBACK IFCookieCallbackHasAtLeastOneRef(cef_base_ref_counted_t *base) {
  auto *callback = reinterpret_cast<IFCookieCallback *>(base);
  return callback->refs.load(std::memory_order_acquire) >= 1 ? 1 : 0;
}

void CEF_CALLBACK IFCookieCallbackOnComplete(cef_set_cookie_callback_t *self,
                                             int success) {
  auto *callback = reinterpret_cast<IFCookieCallback *>(self);
  if (!callback || !callback->wait) {
    return;
  }
  IFCookieWait *wait = callback->wait;
  callback->wait = nullptr;
  wait->success.store(success != 0, std::memory_order_release);
  wait->done.store(true, std::memory_order_release);
  IFCookieWaitUnref(wait);
}

// --- DevTools protocol observer --------------------------------------------

struct IFDevToolsObserver {
  cef_dev_tools_message_observer_t handler;
  std::atomic<int> refs;
  void *owner;
};

void CEF_CALLBACK IFDevToolsObserverAddRef(cef_base_ref_counted_t *base) {
  auto *observer = reinterpret_cast<IFDevToolsObserver *>(base);
  observer->refs.fetch_add(1, std::memory_order_relaxed);
}

int CEF_CALLBACK IFDevToolsObserverRelease(cef_base_ref_counted_t *base) {
  auto *observer = reinterpret_cast<IFDevToolsObserver *>(base);
  if (observer->refs.fetch_sub(1, std::memory_order_acq_rel) == 1) {
    delete observer;
    return 1;
  }
  return 0;
}

int CEF_CALLBACK IFDevToolsObserverHasOneRef(cef_base_ref_counted_t *base) {
  auto *observer = reinterpret_cast<IFDevToolsObserver *>(base);
  return observer->refs.load(std::memory_order_acquire) == 1 ? 1 : 0;
}

int CEF_CALLBACK IFDevToolsObserverHasAtLeastOneRef(
    cef_base_ref_counted_t *base) {
  auto *observer = reinterpret_cast<IFDevToolsObserver *>(base);
  return observer->refs.load(std::memory_order_acquire) >= 1 ? 1 : 0;
}

int CEF_CALLBACK IFDevToolsObserverOnMessage(
    cef_dev_tools_message_observer_t *self,
    cef_browser_t *browser,
    const void *message,
    size_t message_size) {
  (void)self;
  (void)message;
  (void)message_size;
  // We own |browser| for the scope of the callback.
  if (browser) {
    browser->base.release(&browser->base);
  }
  // Return false so method results and events reach the callbacks below.
  return 0;
}

void CEF_CALLBACK IFDevToolsObserverOnMethodResult(
    cef_dev_tools_message_observer_t *self,
    cef_browser_t *browser,
    int message_id,
    int success,
    const void *result,
    size_t result_size) {
  auto *observer = reinterpret_cast<IFDevToolsObserver *>(self);
  // We own |browser| for the scope of the callback; release it on every path.
  if (browser) {
    browser->base.release(&browser->base);
  }
  if (!observer || !observer->owner) {
    return;
  }
  IFCefDevToolsState *state =
      (__bridge IFCefDevToolsState *)observer->owner;
  NSData *data = result && result_size > 0
                     ? [NSData dataWithBytes:result length:result_size]
                     : [NSData data];
  [state handleResult:message_id success:success != 0 data:data];
}

void CEF_CALLBACK IFDevToolsObserverOnEvent(
    cef_dev_tools_message_observer_t *self,
    cef_browser_t *browser,
    const cef_string_t *method,
    const void *params,
    size_t params_size) {
  (void)self;
  (void)method;
  (void)params;
  (void)params_size;
  // We own |browser| for the scope of the callback.
  if (browser) {
    browser->base.release(&browser->base);
  }
}

void CEF_CALLBACK IFDevToolsObserverOnAgentAttached(
    cef_dev_tools_message_observer_t *self,
    cef_browser_t *browser) {
  (void)self;
  // We own |browser| for the scope of the callback.
  if (browser) {
    browser->base.release(&browser->base);
  }
}

void CEF_CALLBACK IFDevToolsObserverOnAgentDetached(
    cef_dev_tools_message_observer_t *self,
    cef_browser_t *browser) {
  (void)self;
  // We own |browser| for the scope of the callback.
  if (browser) {
    browser->base.release(&browser->base);
  }
}

}  // namespace

// --- DevTools protocol state ------------------------------------------------

static NSString *IFDevToolsErrorText(id object, NSString *fallback) {
  if ([object isKindOfClass:[NSDictionary class]]) {
    NSDictionary *dictionary = (NSDictionary *)object;
    id message = dictionary[@"message"];
    if ([message isKindOfClass:[NSString class]] &&
        [(NSString *)message length] > 0) {
      return (NSString *)message;
    }
    id exception = dictionary[@"exceptionDetails"];
    if ([exception isKindOfClass:[NSDictionary class]]) {
      NSDictionary *details = (NSDictionary *)exception;
      id inner = details[@"exception"];
      if ([inner isKindOfClass:[NSDictionary class]]) {
        id description = ((NSDictionary *)inner)[@"description"];
        if ([description isKindOfClass:[NSString class]] &&
            [(NSString *)description length] > 0) {
          return (NSString *)description;
        }
      }
      id text = details[@"text"];
      if ([text isKindOfClass:[NSString class]] &&
          [(NSString *)text length] > 0) {
        return (NSString *)text;
      }
    }
  }
  return fallback ?: @"DevTools protocol request failed.";
}

static void IFDevToolsReleaseResources(void **observerSlot,
                                       void **registrationSlot) {
  if (registrationSlot && *registrationSlot) {
    auto *registration = static_cast<cef_registration_t *>(*registrationSlot);
    *registrationSlot = nullptr;
    if (registration->base.release) {
      registration->base.release(&registration->base);
    }
  }
  if (observerSlot && *observerSlot) {
    auto *observer = static_cast<IFDevToolsObserver *>(*observerSlot);
    *observerSlot = nullptr;
    observer->owner = nullptr;
    if (observer->handler.base.release) {
      observer->handler.base.release(&observer->handler.base);
    }
  }
}

// DevTools message IDs must be unique and increasing per browser. A single
// process-wide counter stays ahead of every browser controller's internal
// counter, so the ID we pass to execute_dev_tools_method is always used
// as-is and is known before the call.
static std::atomic<int> gDevToolsNextMessageID{0};

@implementation IFCefDevToolsState

- (instancetype)initWithBox:(IFCefBrowserBox *)box {
  self = [super init];
  if (self) {
    _box = box;
    _pending = [NSMutableDictionary dictionary];
  }
  return self;
}

- (void)dealloc {
  IFDevToolsReleaseResources(&_observer, &_registration);
}

- (NSString *)attachObserverIfNeeded {
  if (_invalidated) {
    return @"The embedded browser is closing.";
  }
  if (_registration) {
    return nil;
  }
  if (!_box || !_box.browser) {
    return @"The embedded browser is not ready.";
  }
  cef_browser_host_t *host = _box.browser->get_host(_box.browser);
  if (!host) {
    return @"The embedded browser is not ready.";
  }
  auto *observer = new (std::nothrow) IFDevToolsObserver{};
  if (!observer) {
    host->base.release(&host->base);
    return @"Out of memory.";
  }
  observer->handler.base.size = sizeof(cef_dev_tools_message_observer_t);
  observer->handler.base.add_ref = IFDevToolsObserverAddRef;
  observer->handler.base.release = IFDevToolsObserverRelease;
  observer->handler.base.has_one_ref = IFDevToolsObserverHasOneRef;
  observer->handler.base.has_at_least_one_ref =
      IFDevToolsObserverHasAtLeastOneRef;
  observer->handler.on_dev_tools_message = IFDevToolsObserverOnMessage;
  observer->handler.on_dev_tools_method_result =
      IFDevToolsObserverOnMethodResult;
  observer->handler.on_dev_tools_event = IFDevToolsObserverOnEvent;
  observer->handler.on_dev_tools_agent_attached =
      IFDevToolsObserverOnAgentAttached;
  observer->handler.on_dev_tools_agent_detached =
      IFDevToolsObserverOnAgentDetached;
  observer->refs.store(2, std::memory_order_relaxed);
  observer->owner = (__bridge void *)self;
  cef_registration_t *registration =
      host->add_dev_tools_message_observer(host, &observer->handler);
  host->base.release(&host->base);
  if (!registration) {
    observer->owner = nullptr;
    observer->handler.base.release(&observer->handler.base);
    return @"Could not attach to the DevTools protocol.";
  }
  _observer = observer;
  _registration = registration;
  return nil;
}

- (NSString *)sendMethod:(NSString *)method
                  params:(NSDictionary *)params
                 pending:(IFCefDevToolsPending *)pending {
  if (_invalidated) {
    return @"The embedded browser is closing.";
  }
  NSString *attachError = [self attachObserverIfNeeded];
  if (attachError) {
    return attachError;
  }
  if (!_box || !_box.browser) {
    return @"The embedded browser is not ready.";
  }
  cef_browser_host_t *host = _box.browser->get_host(_box.browser);
  if (!host) {
    return @"The embedded browser is not ready.";
  }
  NSError *jsonError = nil;
  NSData *json = [NSJSONSerialization dataWithJSONObject:(params ?: @{})
                                                 options:0
                                                   error:&jsonError];
  if (!json) {
    host->base.release(&host->base);
    return jsonError.localizedDescription ?: @"Could not encode DevTools parameters.";
  }
  cef_value_t *parsed = cef_parse_json_buffer(json.bytes, json.length,
                                              JSON_PARSER_RFC);
  if (!parsed) {
    host->base.release(&host->base);
    return @"Could not parse DevTools parameters.";
  }
  cef_dictionary_value_t *dictionary = parsed->get_dictionary(parsed);
  if (!dictionary) {
    parsed->base.release(&parsed->base);
    host->base.release(&host->base);
    return @"DevTools parameters must be a JSON object.";
  }
  cef_string_t cefMethod{};
  if (!IFSetCefString(&cefMethod, method.UTF8String)) {
    dictionary->base.release(&dictionary->base);
    parsed->base.release(&parsed->base);
    host->base.release(&host->base);
    return @"Could not encode the DevTools method name.";
  }
  // Choose the message ID ourselves so the pending entry exists before the
  // call: CEF may deliver a method result synchronously from inside
  // execute_dev_tools_method, and an entry stored afterwards would miss it.
  const int messageID =
      gDevToolsNextMessageID.fetch_add(1, std::memory_order_relaxed) + 1;
  _pending[@(messageID)] = pending;
  const int assigned = host->execute_dev_tools_method(host, messageID,
                                                      &cefMethod, dictionary);
  cef_string_clear(&cefMethod);
  // execute_dev_tools_method takes ownership of |dictionary| per CEF C API rules.
  parsed->base.release(&parsed->base);
  host->base.release(&host->base);
  if (assigned <= 0) {
    [_pending removeObjectForKey:@(messageID)];
    return @"Could not send the DevTools method.";
  }
  if (assigned != messageID) {
    // CEF replaced our suggestion (it was not increasing and unique); track
    // the result under the ID actually assigned to the call.
    _pending[@(assigned)] = pending;
    [_pending removeObjectForKey:@(messageID)];
  }
  return nil;
}

- (void)evaluateJavaScript:(NSString *)expression
                completion:(void (^)(NSString *, NSString *))completion {
  if (!completion) {
    return;
  }
  IFCefDevToolsPending *pending = [[IFCefDevToolsPending alloc] init];
  pending.scriptCompletion = completion;
  NSDictionary *params = @{
    @"expression": expression ?: @"",
    @"returnByValue": @YES,
    @"awaitPromise": @YES,
  };
  NSString *error = [self sendMethod:@"Runtime.evaluate"
                              params:params
                             pending:pending];
  if (error) {
    completion(nil, error);
  }
}

- (void)captureX:(double)x
               y:(double)y
           width:(double)width
          height:(double)height
           scale:(double)scale
      completion:(void (^)(NSData *, NSString *))completion {
  if (!completion) {
    return;
  }
  const bool viewport = width == 0 && height == 0 && x == 0 && y == 0 && scale == 1;
  if (!viewport && !(width > 0 && height > 0 && scale > 0)) {
    completion(nil, @"Invalid snapshot bounds.");
    return;
  }
  IFCefDevToolsPending *pending = [[IFCefDevToolsPending alloc] init];
  pending.captureCompletion = completion;
  NSMutableDictionary *params = [@{
    @"format": @"png",
    @"optimizeForSpeed": @YES,
    @"fromSurface": @YES,
    @"captureBeyondViewport": @NO,
  } mutableCopy];
  // A scaled clip temporarily changes Chromium's visible compositor surface.
  // Only use it for the hidden startup renderer.
  if (!viewport) {
    params[@"clip"] = @{@"x": @(x), @"y": @(y), @"width": @(width),
                        @"height": @(height), @"scale": @(scale)};
  }
  NSString *error = [self sendMethod:@"Page.captureScreenshot"
                              params:params
                             pending:pending];
  if (error) {
    completion(nil, error);
  }
}

- (void)handleResult:(int)messageID
             success:(BOOL)success
                data:(NSData *)data {
  if (![NSThread isMainThread]) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [self handleResult:messageID success:success data:data];
    });
    return;
  }
  NSNumber *key = @(messageID);
  IFCefDevToolsPending *pending = _pending[key];
  if (!pending) {
    return;
  }
  [_pending removeObjectForKey:key];
  NSDictionary *object = nil;
  if (data.length > 0) {
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
    if ([parsed isKindOfClass:[NSDictionary class]]) {
      object = (NSDictionary *)parsed;
    }
  }
  if (pending.scriptCompletion) {
    void (^completion)(NSString *, NSString *) = pending.scriptCompletion;
    if (!success) {
      completion(nil, IFDevToolsErrorText(object, @"DevTools Runtime.evaluate failed."));
      return;
    }
    if (object[@"exceptionDetails"]) {
      completion(nil, IFDevToolsErrorText(object, @"JavaScript evaluation failed."));
      return;
    }
    id result = object[@"result"];
    id value = [result isKindOfClass:[NSDictionary class]]
                   ? ((NSDictionary *)result)[@"value"]
                   : nil;
    NSString *text = nil;
    if ([value isKindOfClass:[NSString class]]) {
      text = (NSString *)value;
    } else if (value == nil || value == [NSNull null]) {
      text = nil;
    } else if ([value isKindOfClass:[NSDictionary class]] ||
               [value isKindOfClass:[NSArray class]]) {
      NSData *encoded = [NSJSONSerialization dataWithJSONObject:value
                                                         options:0
                                                           error:nil];
      text = encoded ? [[NSString alloc] initWithData:encoded
                                             encoding:NSUTF8StringEncoding]
                     : [value description];
    } else {
      text = [value description];
    }
    completion(text, nil);
    return;
  }
  if (pending.captureCompletion) {
    void (^completion)(NSData *, NSString *) = pending.captureCompletion;
    if (!success) {
      completion(nil, IFDevToolsErrorText(object, @"DevTools Page.captureScreenshot failed."));
      return;
    }
    id base64 = object[@"data"];
    if (![base64 isKindOfClass:[NSString class]]) {
      completion(nil, @"DevTools returned no screenshot data.");
      return;
    }
    NSData *png = [[NSData alloc] initWithBase64EncodedString:(NSString *)base64
                                                       options:0];
    if (!png) {
      completion(nil, @"DevTools returned an unreadable screenshot.");
      return;
    }
    completion(png, nil);
  }
}

- (void)invalidateWithError:(NSString *)error {
  if (![NSThread isMainThread]) {
    dispatch_async(dispatch_get_main_queue(), ^{
      [self invalidateWithError:error];
    });
    return;
  }
  if (_invalidated) {
    return;
  }
  _invalidated = YES;
  IFDevToolsReleaseResources(&_observer, &_registration);
  NSDictionary<NSNumber *, IFCefDevToolsPending *> *pending = [_pending copy];
  [_pending removeAllObjects];
  NSString *message = error ?: @"The embedded browser closed.";
  for (IFCefDevToolsPending *item in pending.allValues) {
    if (item.scriptCompletion) {
      item.scriptCompletion(nil, message);
    }
    if (item.captureCompletion) {
      item.captureCompletion(nil, message);
    }
  }
}

@end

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

// Why the helpers could not enter the sandbox, or nil. Asked before Chromium starts: a helper that cannot enter it
// exits (Helper.mm), which would leave a blank editor with no reason given.
static NSString *IFSandboxProblem(void) {
  // Chromium reads the app's own launch arguments, and some of them run the template code outside the sandbox: in
  // the app's process itself, or in helpers that never enter it. No template can pass one, but the app does not
  // start with one either, so "always on" holds for whoever launches it too.
  for (NSString *argument in NSProcessInfo.processInfo.arguments) {
    NSString *name = [argument componentsSeparatedByString:@"="].firstObject;
    if ([@[@"--no-sandbox", @"--single-process", @"--in-process-gpu", @"--disable-gpu-sandbox",
           @"--renderer-cmd-prefix", @"--utility-cmd-prefix", @"--gpu-launcher"] containsObject:name]) {
      return [NSString stringWithFormat:@"The launch argument %@ would turn Chromium’s sandbox off.", name];
    }
  }
  NSString *library = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:
      @"Chromium Embedded Framework.framework/Libraries/libcef_sandbox.dylib"];
  void *handle = dlopen(library.fileSystemRepresentation, RTLD_LAZY | RTLD_LOCAL | RTLD_FIRST);
  if (!handle) {
    return [NSString stringWithFormat:@"Chromium’s sandbox library cannot be loaded: %s", dlerror()];
  }
  const bool usable = dlsym(handle, "cef_sandbox_initialize") != nullptr;
  dlclose(handle);
  return usable ? nil : @"Chromium’s sandbox library has no cef_sandbox_initialize.";
}

NSString *IFStartCEF(void) {
  if (![NSThread isMainThread]) {
    return @"Chromium must be started on the main thread.";
  }
  NSString *const failed = @"Chromium could not start.";
  @autoreleasepool {
    if (gCEFInitialized) {
      return nil;
    }
    if (gCEFAttempted || gCEFShutDown) {
      return failed;
    }
    if (NSString *problem = IFSandboxProblem()) {
      return problem;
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
      return failed;
    }
    gTempCachePath = tempDir;

    cef_settings_t settings{};
    settings.size = sizeof(cef_settings_t);
    // Renderers run the book's template code, so Chromium's sandbox is always on (Helper.mm enters it).
    settings.no_sandbox = 0;
    settings.multi_threaded_message_loop = 0;
    settings.external_message_pump = 1;
    settings.windowless_rendering_enabled = 1;
    settings.remote_debugging_port = 0;
    settings.log_severity = LOGSEVERITY_WARNING;
    settings.background_color = 0xFFFFFFFFu;

    const char *cachePath = tempDir.UTF8String;
    if (!cachePath || !*cachePath ||
        !IFSetCefString(&settings.cache_path, cachePath) ||
        !IFSetCefString(&settings.root_cache_path, cachePath)) {
      cef_string_clear(&settings.cache_path);
      cef_string_clear(&settings.root_cache_path);
      IFRemoveTempCache();
      return failed;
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
      return failed;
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
      return failed;
    }

    gCEFInitialized = true;
    gCEFStopping = false;
    gCEFInShutdown = false;
    gCEFShutDown = false;

    // Kick the external pump so initialization work starts promptly.
    IFScheduleWorkOnMain(0);
    return nil;
  }
}

NSView *IFCreateBrowser(NSRect frame, const char *url, bool offscreen, IFNavigationRule rule) {
  if (![NSThread isMainThread] || !gCEFInitialized || gCEFStopping) {
    return nil;
  }
  @autoreleasepool {
    NSView *container = offscreen ? [[IFSurface alloc] initWithFrame:frame]
                                  : [[IFCefBrowserContainerView alloc] initWithFrame:frame];
    IFCefBrowserBox *box = [[IFCefBrowserBox alloc] init];
    box.container = container;
    box.rule = rule;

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

void IFCloseBrowser(NSView *view) {
  if (!view) {
    return;
  }
  if (![NSThread isMainThread]) {
    NSView *strongView = view;
    dispatch_async(dispatch_get_main_queue(), ^{
      IFCloseBrowser(strongView);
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
  if (box.devTools) {
    [box.devTools invalidateWithError:@"The embedded browser is closing."];
    box.devTools = nil;
  }
  // Close only this browser's box. do_close returns true so CEF does not
  // performClose: on the host window, leaving the editor alive.
  IFRequestCloseForBox(box);
  if (view.superview) {
    [view removeFromSuperview];
  }
}

void IFClickBrowser(NSView *view, int x, int y) {
  if (!view) {
    return;
  }
  if (![NSThread isMainThread]) {
    NSView *strongView = view;
    dispatch_async(dispatch_get_main_queue(), ^{
      IFClickBrowser(strongView, x, y);
    });
    return;
  }
  if (!gCEFInitialized || gCEFStopping) {
    return;
  }
  IFCefBrowserBox *box = IFBoxForView(view);
  if (!box || box.closed || !box.browser) return;
  cef_browser_host_t *host = box.browser->get_host(box.browser);
  if (!host) return;
  cef_mouse_event_t event{};
  event.x = x;
  event.y = y;
  host->set_focus(host, 1);
  event.modifiers = EVENTFLAG_LEFT_MOUSE_BUTTON;
  host->send_mouse_click_event(host, &event, MBT_LEFT, 0, 1);
  event.modifiers = 0;
  host->send_mouse_click_event(host, &event, MBT_LEFT, 1, 1);
  host->base.release(&host->base);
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

bool IFSetSessionCookie(const char *url, const char *name, const char *value) {
  if (![NSThread isMainThread] || !gCEFInitialized || gCEFStopping) {
    return false;
  }
  if (!url || !*url || !name || !*name || !value) {
    return false;
  }
  @autoreleasepool {
    cef_cookie_manager_t *manager = cef_cookie_manager_get_global_manager(nullptr);
    if (!manager) {
      return false;
    }
    cef_cookie_t cookie{};
    cookie.size = sizeof(cef_cookie_t);
    cef_string_t cefURL{};
    bool stringsOK = IFSetCefString(&cookie.name, name) &&
                     IFSetCefString(&cookie.value, value) &&
                     IFSetCefString(&cookie.path, "/") &&
                     IFSetCefString(&cefURL, url);
    if (!stringsOK) {
      cef_string_clear(&cookie.name);
      cef_string_clear(&cookie.value);
      cef_string_clear(&cookie.path);
      cef_string_clear(&cefURL);
      manager->base.release(&manager->base);
      return false;
    }
    cookie.httponly = 1;
    cookie.secure = 0;
    cookie.same_site = CEF_COOKIE_SAME_SITE_STRICT_MODE;

    IFCookieWait *wait = new (std::nothrow) IFCookieWait{};
    IFCookieCallback *callback = new (std::nothrow) IFCookieCallback{};
    if (!wait || !callback) {
      delete wait;
      delete callback;
      cef_string_clear(&cookie.name);
      cef_string_clear(&cookie.value);
      cef_string_clear(&cookie.path);
      cef_string_clear(&cefURL);
      manager->base.release(&manager->base);
      return false;
    }
    wait->refs.store(2, std::memory_order_relaxed);  // caller + callback
    wait->done.store(false, std::memory_order_relaxed);
    wait->success.store(false, std::memory_order_relaxed);
    callback->handler.base.size = sizeof(cef_set_cookie_callback_t);
    callback->handler.base.add_ref = IFCookieCallbackAddRef;
    callback->handler.base.release = IFCookieCallbackRelease;
    callback->handler.base.has_one_ref = IFCookieCallbackHasOneRef;
    callback->handler.base.has_at_least_one_ref = IFCookieCallbackHasAtLeastOneRef;
    callback->handler.on_complete = IFCookieCallbackOnComplete;
    callback->refs.store(2, std::memory_order_relaxed);  // local + CEF
    callback->wait = wait;

    const int accepted = manager->set_cookie(manager, &cefURL, &cookie,
                                             &callback->handler);
    manager->base.release(&manager->base);
    cef_string_clear(&cookie.name);
    cef_string_clear(&cookie.value);
    cef_string_clear(&cookie.path);
    cef_string_clear(&cefURL);
    if (!accepted) {
      callback->wait = nullptr;
      IFCookieWaitUnref(wait);
      IFCookieWaitUnref(wait);
      callback->handler.base.release(&callback->handler.base);
      return false;
    }

    const NSTimeInterval deadline =
        [NSDate timeIntervalSinceReferenceDate] + 2.0;
    while (!wait->done.load(std::memory_order_acquire) &&
           [NSDate timeIntervalSinceReferenceDate] < deadline) {
      if (gCEFInitialized && !gCEFInShutdown && !gPumpActive) {
        IFPumpPerformWork();
      }
      [[NSRunLoop currentRunLoop]
          runMode:NSDefaultRunLoopMode
       beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    }
    const bool ok = wait->done.load(std::memory_order_acquire) &&
                    wait->success.load(std::memory_order_acquire);
    IFCookieWaitUnref(wait);
    callback->handler.base.release(&callback->handler.base);
    return ok;
  }
}

void IFDeleteSessionCookie(const char *url, const char *name) {
  if (![NSThread isMainThread] || !gCEFInitialized || gCEFStopping) {
    return;
  }
  if (!url || !*url || !name || !*name) {
    return;
  }
  @autoreleasepool {
    cef_cookie_manager_t *manager = cef_cookie_manager_get_global_manager(nullptr);
    if (!manager) {
      return;
    }
    cef_string_t cefURL{};
    cef_string_t cefName{};
    if (IFSetCefString(&cefURL, url) && IFSetCefString(&cefName, name)) {
      // Nothing waits for the deletion, so no callback.
      manager->delete_cookies(manager, &cefURL, &cefName, nullptr);
    }
    cef_string_clear(&cefURL);
    cef_string_clear(&cefName);
    manager->base.release(&manager->base);
  }
}

void IFCEFEvaluateJavaScript(NSView *view, const char *expression,
                             IFCEFScriptCompletion completion) {
  if (!completion) {
    return;
  }
  if (![NSThread isMainThread]) {
    NSString *copied = expression ? [NSString stringWithUTF8String:expression] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
      IFCEFEvaluateJavaScript(view, copied.UTF8String, completion);
    });
    return;
  }
  if (!view || !expression || !*expression) {
    completion(nil, @"Invalid JavaScript request.");
    return;
  }
  if (!gCEFInitialized || gCEFStopping) {
    completion(nil, @"CEF is not running.");
    return;
  }
  IFCefBrowserBox *box = IFBoxForView(view);
  if (box.closed) {
    // Permanent: further retries cannot succeed.
    completion(nil, @"The embedded browser closed.");
    return;
  }
  if (!box) {
    completion(nil, @"The embedded browser is not ready.");
    return;
  }
  if (!box.devTools) {
    box.devTools = [[IFCefDevToolsState alloc] initWithBox:box];
  }
  NSString *script = [NSString stringWithUTF8String:expression];
  if (!script) {
    completion(nil, @"The JavaScript expression is not valid UTF-8.");
    return;
  }
  [box.devTools evaluateJavaScript:script completion:completion];
}

void IFCEFCapturePNG(NSView *view, double x, double y, double width,
                     double height, double scale,
                     IFCEFCaptureCompletion completion) {
  if (!completion) {
    return;
  }
  if (![NSThread isMainThread]) {
    dispatch_async(dispatch_get_main_queue(), ^{
      IFCEFCapturePNG(view, x, y, width, height, scale, completion);
    });
    return;
  }
  if (!view) {
    completion(nil, @"The embedded browser is not available.");
    return;
  }
  if (!gCEFInitialized || gCEFStopping) {
    completion(nil, @"CEF is not running.");
    return;
  }
  IFCefBrowserBox *box = IFBoxForView(view);
  if (box.closed) {
    // Permanent: further retries cannot succeed.
    completion(nil, @"The embedded browser closed.");
    return;
  }
  if (!box) {
    completion(nil, @"The embedded browser is not ready.");
    return;
  }
  if (!box.devTools) {
    box.devTools = [[IFCefDevToolsState alloc] initWithBox:box];
  }
  [box.devTools captureX:x
                      y:y
                  width:width
                 height:height
                  scale:scale
             completion:completion];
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
  if (gPumpActive) {
    // A cef_do_message_loop_work() call is on the stack (stop requested from
    // inside a CEF or AppKit callback). Running cef_shutdown() re-entrantly
    // would tear CEF down under that frame; defer to a later main-queue turn
    // where the pump has unwound.
    dispatch_async(dispatch_get_main_queue(), ^{
      IFStopCEF();
    });
    return;
  }

  @autoreleasepool {
    gCEFStopping = true;
    // Drain AppKit views and Objective-C browser references while CEF is still alive.
    @autoreleasepool {
    for (IFCefBrowserBox *box in [gBoxes copy]) {
      if (box.devTools) {
        [box.devTools invalidateWithError:@"CEF is stopping."];
        box.devTools = nil;
      }
      IFRequestCloseForBox(box);
    }
    IFCloseHiddenPages();

    // Pump CEF and the AppKit run loop until every embedded browser has
    // reported on_before_close (or the safety timeout expires).
    const NSTimeInterval deadline =
        [NSDate timeIntervalSinceReferenceDate] + 5.0;
    while ((gBoxes.count > 0 || IFHiddenPagesLeft()) &&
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

#include "HiddenPage.inc"
