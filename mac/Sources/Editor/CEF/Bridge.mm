// The Chromium Embedded Framework (C API) behind CEFEngine: an external message pump on the main thread,
// the windowless editor and its cookie, and DevTools-protocol evaluation and capture.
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
#include "include/capi/cef_load_handler_capi.h"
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
// Chromium itself sends nothing (Outside.inc). Without its proxy there are no pages.
bool gOutsideClosed = false;
/// It could not be done, which is known before `cef_initialize` returns: the app says that Chromium could not start.
bool gOutsideFailed = false;
void IFKeepInside(cef_app_t *app, cef_browser_process_handler_t *browser);
bool IFSeedProxy(NSString *folder);
char kIFBoxAssociationKey;

// External timer message pump state (main thread only).
NSTimer *gPumpTimer = nil;
bool gPumpActive = false;
bool gReentrancyDetected = false;
const int32_t kIFTimerDelayPlaceholder = INT_MAX;
const int64_t kIFMaxTimerDelay = 8;  // 120 fps while active; drops to kIFIdleTimerDelay when quiet
// CEF does not ask for all work: a frame that is due, for example, is only found by looking. But what leads to such work
// asks, or comes from the app (IFPumpExpectWork). So the pump looks at 30 fps until it has been quiet for a moment, then seldom.
const int64_t kIFIdleTimerDelay = 250;
const CFTimeInterval kIFQuietTime = 0.25;
CFTimeInterval gPumpLastAsked = 0;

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
  cef_load_handler_t *load;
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
    if (client->load) client->load->base.release(&client->load->base);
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
@property(nonatomic, copy) IFRequestRule access;
@property(nonatomic, strong) IFPageNotices *notices;
@property(nonatomic, strong) IFHiddenPageDelegate *server;
// The browser's own request context (EditorContext.inc), whether it takes settings yet, and its proxy (nil: the system's).
@property(nonatomic, assign) cef_request_context_t *context;
@property(nonatomic, assign) BOOL contextReady;
@property(nonatomic, copy) NSDictionary<NSString *, NSString *> *proxy;
@property(nonatomic, assign) BOOL creating;  // the browser was asked for and has not arrived
@property(nonatomic, assign) BOOL closeRequested;
@property(nonatomic, assign) BOOL closeSent;  // CEF was told to close the browser
@property(nonatomic, assign) BOOL closed;
// Lazily attached DevTools observer for evaluations and snapshot captures.
@property(nonatomic, strong) IFCefDevToolsState *devTools;
@end

@implementation IFCefBrowserBox
@end

@implementation IFPageNotices
@end

@interface IFCefDevToolsPending : NSObject
@property(nonatomic, copy) void (^scriptCompletion)(NSString *, NSString *);
@property(nonatomic, copy) void (^captureCompletion)(NSData *, NSString *);
@property(nonatomic, copy) void (^doneCompletion)(NSString *);
/// How many seconds the browser has for the answer. One that comes later is nobody's.
@property(nonatomic) NSTimeInterval patience;
- (void)failWithError:(NSString *)error;
@end

@implementation IFCefDevToolsPending
- (instancetype)init {
  self = [super init];
  if (self) _patience = 60;
  return self;
}
- (void)failWithError:(NSString *)error {
  if (self.scriptCompletion) self.scriptCompletion(nil, error);
  if (self.captureCompletion) self.captureCompletion(nil, error);
  if (self.doneCompletion) self.doneCompletion(error);
}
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
- (void)installPageFunction;
- (NSString *)sendMethod:(NSString *)method params:(NSDictionary *)params pending:(IFCefDevToolsPending *)pending;
- (void)postText:(NSString *)text context:(int)context completion:(void (^)(NSString *))completion;
- (void)handleResult:(int)messageID success:(BOOL)success data:(NSData *)data;
- (void)handlePageCall:(NSData *)params;
- (void)failPendingWithError:(NSString *)error;
- (void)invalidateWithError:(NSString *)error;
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

// The app gives Chromium something to do.
void IFPumpExpectWork(void) {
  gPumpLastAsked = CACurrentMediaTime();
  if (gPumpTimer && gPumpTimer.fireDate.timeIntervalSinceNow * 1000 > kIFMaxTimerDelay) {
    gPumpTimer.fireDate = [NSDate dateWithTimeIntervalSinceNow:kIFMaxTimerDelay / 1000.0];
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

  if (delay_ms != kIFTimerDelayPlaceholder) {
    gPumpLastAsked = CACurrentMediaTime();
  }
  IFKillPumpTimer();

  if (delay_ms <= 0) {
    IFPumpDoWork();
    return;
  }

  const bool isQuiet = CACurrentMediaTime() - gPumpLastAsked > kIFQuietTime;
  delay_ms = std::min(delay_ms, isQuiet ? kIFIdleTimerDelay : kIFMaxTimerDelay);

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

void IFRequestCloseForBox(IFCefBrowserBox *box);
bool IFCreateContext(IFCefBrowserBox *box, NSString *url);
void IFReleaseContext(cef_request_context_t *context);

/// The box has no browser, and gets none any more.
void IFFinishBox(IFCefBrowserBox *box) {
  if (!box || box.closed) return;
  box.closed = YES;
  IFReleaseContext(box.context);
  box.context = nullptr;
  box.contextReady = NO;
  if (NSView *container = box.container) {
    if (objc_getAssociatedObject(container, &kIFBoxAssociationKey) == box) {
      objc_setAssociatedObject(container, &kIFBoxAssociationKey, nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
  }
  box.container = nil;
  IFUnregisterBox(box);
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
  box.creating = NO;

  if (box.closeRequested) {
    // Close requested while creation was still pending. Not from in here: a windowless browser is destroyed within
    // close_browser(), and CEF, which goes on creating it when this returns, then crashes.
    dispatch_async(dispatch_get_main_queue(), ^{
      IFRequestCloseForBox(box);
    });
  }
}

void IFRecordRefusal(NSString *kind, NSString *url, bool mainFrame);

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

  IFRecordRefusal(@"popup", target_url ? [NSString stringWithCharacters:(const unichar *)target_url->str
                                                                 length:target_url->length] : @"",
                  frame && frame->is_main(frame));
  if (frame) {
    frame->base.release(&frame->base);
  }
  if (browser) {
    browser->base.release(&browser->base);
  }
  // Never create top-level CEF windows; cancel all popups.
  return 1;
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
    IFFinishBox(box);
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

/// Called once `context` has its settings.
bool IFStartBrowserCreation(IFCefBrowserBox *box, NSString *urlString, cef_request_context_t *context) {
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
  windowInfo.windowless_rendering_enabled = 1;
#ifdef IMAGEFLOW_RELEASE
  windowInfo.shared_texture_enabled = 1;
#else
  windowInfo.shared_texture_enabled = !getenv("IMAGEFLOW_OSR_SOFTWARE");
#endif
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
  windowInfo.runtime_style = CEF_RUNTIME_STYLE_ALLOY;

  client->request = IFMakeRequestHandler(box.rule, box.access, box.notices, box.server);
  client->client.get_request_handler = [](cef_client_t *self) {
    auto *request = reinterpret_cast<IFClient *>(self)->request;
    request->base.add_ref(&request->base);
    return request;
  };
  client->download = IFMakeDownloadHandler();
  client->client.get_download_handler = [](cef_client_t *self) {
    auto *download = reinterpret_cast<IFClient *>(self)->download;
    download->base.add_ref(&download->base);
    return download;
  };
  __weak IFCefBrowserBox *loadedBox = box;
  client->load = IFMakeLoadHandler(^{
    IFCefBrowserBox *box = loadedBox;
    if (!box || box.closed || box.closeRequested || !box.browser) return;
    if (!box.devTools) box.devTools = [[IFCefDevToolsState alloc] initWithBox:box];
    IFSurfaceLoaded(box.container);
    [box.devTools installPageFunction];
  });
  client->client.get_load_handler = [](cef_client_t *self) {
    auto *load = reinterpret_cast<IFClient *>(self)->load;
    load->base.add_ref(&load->base);
    return load;
  };

  cef_browser_settings_t browserSettings{};
  browserSettings.size = sizeof(cef_browser_settings_t);
  browserSettings.windowless_frame_rate = 60;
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
  context->base.base.add_ref(&context->base.base);  // the browser's
  box.creating = YES;
  const int created = cef_browser_host_create_browser(
      &windowInfo, &client->client, &cefURL, &browserSettings, nullptr,
      context);
  if (!created) box.creating = NO;
  cef_string_clear(&cefURL);
  return created != 0;
}

void IFRequestCloseForBox(IFCefBrowserBox *box) {
  if (!box || box.closed) {
    return;
  }
  box.closeRequested = YES;
  // While creation is pending there is nothing to close yet: this is called again once the browser has arrived.
  if (!box.browser || box.closeSent || !gCEFInitialized) {
    // The context was not ready yet, so no browser was asked for, and none will be.
    if (!box.browser && !box.creating) IFFinishBox(box);
    return;
  }
  box.closeSent = YES;
  if ([box.container isKindOfClass:IFSurface.class]) IFResetSurfaceInput(box.container);
  IFSendBrowserClose(box);
}

// --- DevTools protocol observer --------------------------------------------

// The function a script of the page calls to send the app a text (mac/web/page-base.ts).
NSString *const kIFPageFunction = @"__imageflowToApp";
// Six bytes for each of the 2 Mi characters of the longest message (`maxPageMessage`, src/page-channel.ts), and the rest
// of the event.
const size_t kIFMaxPageCall = 6 * 2 * 1024 * 1024 + 4096;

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
  auto *observer = reinterpret_cast<IFDevToolsObserver *>(self);
  // We own |browser| for the scope of the callback.
  if (browser) {
    browser->base.release(&browser->base);
  }
  if (!observer || !observer->owner || !method || !params) return;
  static const char16_t bindingCalled[] = u"Runtime.bindingCalled";
  const size_t length = sizeof(bindingCalled) / sizeof(char16_t) - 1;
  if (method->length != length || memcmp(method->str, bindingCalled, length * sizeof(char16_t)) != 0) return;
  // Any script of the page's process can call the function with a text of any length: one that no message of ours can
  // have (each of its characters takes at most six as JSON) is dropped here, before it is copied.
  if (params_size > kIFMaxPageCall) return;
  IFCefDevToolsState *state = (__bridge IFCefDevToolsState *)observer->owner;
  NSData *data = [NSData dataWithBytes:params length:params_size];
  dispatch_async(dispatch_get_main_queue(), ^{ [state handlePageCall:data]; });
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

// The browser answers nothing of what it was asked until now. It attaches again with the next request.
void CEF_CALLBACK IFDevToolsObserverOnAgentDetached(
    cef_dev_tools_message_observer_t *self,
    cef_browser_t *browser) {
  auto *observer = reinterpret_cast<IFDevToolsObserver *>(self);
  // We own |browser| for the scope of the callback.
  if (browser) {
    browser->base.release(&browser->base);
  }
  if (!observer || !observer->owner) return;
  IFCefDevToolsState *state = (__bridge IFCefDevToolsState *)observer->owner;
  [state failPendingWithError:@"The embedded browser lost the page."];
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
  IFPumpExpectWork();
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
  [self limit:pending];
  if (assigned != messageID) {
    // CEF replaced our suggestion (it was not increasing and unique); track
    // the result under the ID actually assigned to the call.
    _pending[@(assigned)] = pending;
    [_pending removeObjectForKey:@(messageID)];
  }
  return nil;
}

/// A page that hangs, or a graphics process that is gone, answers nothing, and no callback says so.
- (void)limit:(IFCefDevToolsPending *)pending {
  __weak IFCefDevToolsState *weakSelf = self;
  __weak IFCefDevToolsPending *weakPending = pending;
  dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(pending.patience * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
    [weakSelf giveUp:weakPending];
  });
}
- (void)giveUp:(IFCefDevToolsPending *)pending {
  // It is known only as long as it waits.
  NSNumber *key = pending ? [_pending allKeysForObject:pending].firstObject : nil;
  if (!key) return;
  [_pending removeObjectForKey:key];
  [pending failWithError:@"The embedded browser did not answer in time."];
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

/// Called for every document of the main frame, as it starts to load. The protocol's Runtime domain is not enabled, so the
/// function goes into the JavaScript contexts there are at this moment and into none that comes later: the new document
/// has it, the frames it opens (the template's among them) do not. Should one have it after all, the app does not listen
/// to it (PageChannel.swift).
- (void)installPageFunction {
  __weak IFCefDevToolsState *weakSelf = self;
  IFCefDevToolsPending *pending = [[IFCefDevToolsPending alloc] init];
  pending.doneCompletion = ^(NSString *error) {
    if (error) {
      fprintf(stderr, "ImageFlow: the editor page cannot send messages: %s\n", error.UTF8String);
      return;
    }
    // The page's scripts may have run before it had the function.
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf pageLoaded]; });
  };
  NSString *error = [self sendMethod:@"Runtime.addBinding" params:@{@"name": kIFPageFunction} pending:pending];
  if (error) pending.doneCompletion(error);
}

- (void)pageLoaded {
  if (_invalidated || !_box.notices.loaded) return;
  _box.notices.loaded();
}

- (void)handlePageCall:(NSData *)params {
  void (^message)(NSData *, NSInteger, int) = _box.notices.message;
  if (_invalidated || !message) return;
  NSDictionary *call = [NSJSONSerialization JSONObjectWithData:params options:0 error:nil];
  if (![call isKindOfClass:[NSDictionary class]] || ![call[@"name"] isEqual:kIFPageFunction]) return;
  NSString *text = call[@"payload"];
  NSNumber *context = call[@"executionContextId"];
  if (![text isKindOfClass:[NSString class]] || ![context isKindOfClass:[NSNumber class]]) return;
  NSData *bytes = [text dataUsingEncoding:NSUTF8StringEncoding];
  // Nothing for a text with half a surrogate pair, which JSON.stringify never writes.
  if (bytes) message(bytes, static_cast<NSInteger>(text.length), context.intValue);
}

- (void)postText:(NSString *)text context:(int)context completion:(void (^)(NSString *))completion {
  NSString *error = [self attachObserverIfNeeded];
  if (error || !_box.browser) {
    completion(error ?: @"The embedded browser is not ready.");
    return;
  }
  const int messageID = gDevToolsNextMessageID.fetch_add(1, std::memory_order_relaxed) + 1;
  // Sent as the JSON it is: execute_dev_tools_method would have the parameters parsed and written out once more.
  NSData *json = [NSJSONSerialization dataWithJSONObject:@{
    @"id": @(messageID),
    @"method": @"Runtime.callFunctionOn",
    @"params": @{
      @"functionDeclaration": @"function (text) { globalThis.__imageflowChannel.receive(text); }",
      @"executionContextId": @(context),
      @"arguments": @[@{@"value": text}],
      @"returnByValue": @YES,
    },
  } options:NSJSONWritingWithoutEscapingSlashes error:nil];
  cef_browser_host_t *host = json ? _box.browser->get_host(_box.browser) : nullptr;
  if (!host) {
    completion(@"The message could not be sent.");
    return;
  }
  IFCefDevToolsPending *pending = [[IFCefDevToolsPending alloc] init];
  pending.doneCompletion = completion;
  _pending[@(messageID)] = pending;
  IFPumpExpectWork();
  const int sent = host->send_dev_tools_message(host, json.bytes, json.length);
  host->base.release(&host->base);
  // The result may have come from inside the call.
  if (!sent && _pending[@(messageID)]) {
    [_pending removeObjectForKey:@(messageID)];
    completion(@"The message could not be sent.");
    return;
  }
  [self limit:pending];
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
  pending.patience = 10;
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
  if (pending.captureCompletion) {
    void (^completion)(NSData *, NSString *) = pending.captureCompletion;
    if (!success) {
      id parsed = data.length > 0 ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
      completion(nil, IFDevToolsErrorText(parsed, @"DevTools Page.captureScreenshot failed."));
      return;
    }
    // Decode the multi-megabyte Base64 screenshot off the main thread so sheet handoffs never stall UI.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
      NSData *png = IFHiddenPageImage(data);
      dispatch_async(dispatch_get_main_queue(), ^{
        if (!png) {
          completion(nil, @"DevTools returned an unreadable screenshot.");
          return;
        }
        completion(png, nil);
      });
    });
    return;
  }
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
  if (pending.doneCompletion) {
    const bool failed = !success || object[@"exceptionDetails"];
    pending.doneCompletion(failed ? IFDevToolsErrorText(object, @"The DevTools method failed.") : nil);
    return;
  }
}

- (void)failPendingWithError:(NSString *)error {
  if (![NSThread isMainThread]) {
    dispatch_async(dispatch_get_main_queue(), ^{ [self failPendingWithError:error]; });
    return;
  }
  // Whoever hears of it may ask for something else at once.
  NSArray<IFCefDevToolsPending *> *pending = _pending.allValues;
  [_pending removeAllObjects];
  for (IFCefDevToolsPending *item in pending) [item failWithError:error];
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
  [self failPendingWithError:error ?: @"The embedded browser closed."];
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
    if (!IFSeedProxy(tempDir)) {
      IFRemoveTempCache();
      return failed;
    }

    cef_settings_t settings{};
    settings.size = sizeof(cef_settings_t);
    // Renderers run the book's template code, so Chromium's sandbox is always on (Helper.mm enters it).
    settings.no_sandbox = 0;
    settings.multi_threaded_message_loop = 0;
    settings.external_message_pump = 1;
    settings.windowless_rendering_enabled = 1;
    settings.remote_debugging_port = 0;
#ifdef IMAGEFLOW_RELEASE
    // Chromium's switches are for checks and development. What the app itself switches off (Outside.inc) holds all the same.
    settings.command_line_args_disabled = 1;
#endif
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
    IFKeepInside(&app->app, &browserProcessHandler->handler);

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
    return gOutsideFailed ? failed : nil;
  }
}

NSView *IFCreateBrowser(NSRect frame, const char *url, IFNavigationRule rule, IFRequestRule access, NSDictionary<NSString *, NSString *> *proxy,
                        IFPageNotices *notices, IFHiddenPageDelegate *server) {
  if (![NSThread isMainThread] || !gCEFInitialized || gCEFStopping) {
    return nil;
  }
  @autoreleasepool {
    NSView *container = [[IFSurface alloc] initWithFrame:frame];
    IFCefBrowserBox *box = [[IFCefBrowserBox alloc] init];
    box.container = container;
    box.rule = rule;
    box.access = access;
    box.proxy = proxy;
    box.notices = notices;
    box.server = server;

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

    if (!IFCreateContext(box, urlString)) {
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
  // Close only this browser's box, leaving the window and the other browsers alive.
  if ([view isKindOfClass:IFSurface.class]) {
    IFSurface *surface = (IFSurface *)view;
    [surface.buffers removeAllObjects];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    surface.layer.contents = nil;
    surface.part.contents = nil;
    [CATransaction commit];
  }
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
  IFPumpExpectWork();
  cef_mouse_event_t event = IFMouseAt(view, x, y, 0);
  host->set_focus(host, 1);
  event.modifiers = EVENTFLAG_LEFT_MOUSE_BUTTON;
  host->send_mouse_click_event(host, &event, MBT_LEFT, 0, 1);
  event.modifiers = 0;
  host->send_mouse_click_event(host, &event, MBT_LEFT, 1, 1);
  host->base.release(&host->base);
}

/// For the surface: a method whose result nobody waits for.
static void IFDevTools(NSView *view, NSString *method, NSDictionary *params) {
  if (!gCEFInitialized || gCEFStopping) return;
  IFCefBrowserBox *box = IFBoxForView(view);
  if (!box || box.closed || box.closeRequested || !box.browser) return;
  if (!box.devTools) box.devTools = [[IFCefDevToolsState alloc] initWithBox:box];
  IFCefDevToolsPending *pending = [[IFCefDevToolsPending alloc] init];
  pending.doneCompletion = ^(NSString *error) {
    if (error) fprintf(stderr, "ImageFlow: %s: %s\n", method.UTF8String, error.UTF8String);
  };
  NSString *error = [box.devTools sendMethod:method params:params pending:pending];
  if (error) pending.doneCompletion(error);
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

void IFCEFPageEnded(NSView *view) { [IFBoxForView(view).devTools failPendingWithError:@"The page's renderer ended."]; }

void IFCEFInstallPageFunction(NSView *view) {
  IFCefBrowserBox *box = IFBoxForView(view);
  if (box && !box.closed && !box.closeRequested) [box.devTools installPageFunction];
}

void IFCEFPostToPage(NSView *view, NSString *text, int context, void (^completion)(NSString *)) {
  IFCefBrowserBox *box = gCEFInitialized && !gCEFStopping ? IFBoxForView(view) : nil;
  if (!box || box.closed || !box.devTools) {
    completion(@"The embedded browser is not available.");
    return;
  }
  [box.devTools postText:text context:context completion:completion];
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
      // Again each time, for browsers that were still being created: what they left on the main queue for this does not
      // run in here if the app was quit from a block on that queue.
      for (IFCefBrowserBox *box in [gBoxes copy]) {
        IFRequestCloseForBox(box);
      }
      IFCloseHiddenPages();
      if (gCEFInitialized && !gCEFInShutdown && !gPumpActive) {
        IFPumpPerformWork();
      }
      [[NSRunLoop currentRunLoop]
          runMode:NSDefaultRunLoopMode
       beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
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
#include "Outside.inc"
#include "EditorContext.inc"
