// Hidden pages (HiddenPage.h): windowless browsers that are never shown, each in a request context of its own, held
// in memory, so it shares no cookies, storage or cache with the editor or another page, and gets a renderer process
// of its own that can be killed alone. Included at the end of Bridge.mm.
//
// The page runs code from whoever made the book, so it gets nothing by default. Every request is put to the
// delegate and answered by it or cancelled, Chromium's own loading is switched off behind that, and the context's
// proxy goes nowhere, for what no request handler sees (a socket, a preconnect, WebRTC over TCP). Only for the
// network origins the delegate names (a trusted template's, ADR 0006) does Chromium load for itself, without
// cookies, and does the proxy let it. Navigation away, popups, downloads, dialogs and permissions are refused, and
// so is printing in a page not opened for it.
//
// Threads: CEF calls life span, load, context, dialog, DevTools and print callbacks on its UI thread, which is the
// app's main thread; request and resource handling comes on its IO thread, and response bodies in files are read on
// a queue of the app's. What those two read (the delegate's blocks) is set before the page exists and never changes.
// Every object CEF passes to a callback carries a reference for the callee, which `IFHPRef` gives back.

#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <mutex>
#include <string>
#include <vector>

#include "include/capi/cef_devtools_message_observer_capi.h"
#include "include/capi/cef_dialog_handler_capi.h"
#include "include/capi/cef_download_handler_capi.h"
#include "include/capi/cef_jsdialog_handler_capi.h"
#include "include/capi/cef_load_handler_capi.h"
#include "include/capi/cef_permission_handler_capi.h"
#include "include/capi/cef_request_context_capi.h"
#include "include/capi/cef_request_context_handler_capi.h"
#include "include/capi/cef_request_handler_capi.h"
#include "include/capi/cef_resource_handler_capi.h"
#include "include/capi/cef_resource_request_handler_capi.h"

@implementation IFHiddenPageDelegate
@end

@interface IFHiddenPage () {
 @public
  IFHiddenPageDelegate *_delegate;
  NSString *_url;
  cef_browser_t *_browser;
  cef_request_context_t *_context;
  cef_registration_t *_registration;
  NSMutableDictionary<NSNumber *, IFHiddenPageResult> *_pending;
  NSMutableDictionary<NSNumber *, NSNumber *> *_limits;
  int _lastMessage;
  BOOL _contextReady;  // the context has its proxy, and takes another
  BOOL _creating;  // the browser was asked for and has not arrived
  BOOL _closing;
  BOOL _closeSent;  // CEF was told to close the browser
  BOOL _closed;
  BOOL _committed;
  void (^_printed)(BOOL);  // the print in flight
  CGSize _viewport;
  CGSize _partSize;  // of the frame, in points, while the page paints a part of itself; or zero
}
- (void)finishClose;
- (CGSize)frameSize;
@end

namespace {

// Pages from their start until CEF has closed their browser. The set is what keeps a page alive.
NSMutableSet<IFHiddenPage *> *gHiddenPages = nil;

// Chromium calls the handlers below from the middle of its own work on a browser. Closing that browser, or letting go
// of the last reference to its request context, from inside such a call pulls the browser out from under Chromium and
// crashes the app: with an unserved document, a killed renderer, and a browser closed while
// it is created. Both wait for the call to
// return: they run in a later turn of the main queue.
void IFHPAfterCallback(dispatch_block_t work) {
  dispatch_async(dispatch_get_main_queue(), work);
}

template <class T> void IFHPRelease(T *object) {
  if (object) object->base.release(&object->base);
}
void IFHPRelease(cef_request_context_t *context) {
  if (context) context->base.base.release(&context->base.base);
}

/// Gives back a reference CEF handed to a callback, when the callback returns.
template <class T> struct IFHPRef {
  T *object;
  explicit IFHPRef(T *object) : object(object) {}
  ~IFHPRef() { IFHPRelease(object); }
  IFHPRef(const IFHPRef &) = delete;
};

/// A reference-counted C API struct: the CEF struct is the first member, so a pointer to it is one to the object.
template <class Self, class T> struct IFHPObject {
  T cef{};
  std::atomic<int> refs{1};
  IFHPObject() {
    cef.base.size = sizeof(T);
    cef.base.add_ref = [](cef_base_ref_counted_t *base) { reinterpret_cast<Self *>(base)->refs++; };
    cef.base.release = [](cef_base_ref_counted_t *base) -> int {
      auto *self = reinterpret_cast<Self *>(base);
      if (--self->refs > 0) return 0;
      delete self;
      return 1;
    };
    cef.base.has_one_ref = [](cef_base_ref_counted_t *base) -> int {
      return reinterpret_cast<Self *>(base)->refs == 1;
    };
    cef.base.has_at_least_one_ref = [](cef_base_ref_counted_t *base) -> int {
      return reinterpret_cast<Self *>(base)->refs >= 1;
    };
  }
  T *retained() {
    refs++;
    return &cef;
  }
  static Self *of(void *self) { return reinterpret_cast<Self *>(self); }
};

NSString *IFHPString(const cef_string_t *string) {
  if (!string || !string->str) return @"";
  return [NSString stringWithCharacters:reinterpret_cast<const unichar *>(string->str) length:string->length];
}

NSString *IFHPTake(cef_string_userfree_t string) {
  NSString *result = IFHPString(string);
  if (string) cef_string_userfree_free(string);
  return result;
}

/// Calls `use` with `string` as a CEF string.
template <class Use> void IFHPWith(NSString *string, Use use) {
  cef_string_t value{};
  IFSetCefString(&value, string.UTF8String);
  use(&value);
  cef_string_clear(&value);
}

bool IFHPIsInPage(NSString *url) {
  return [url hasPrefix:@"data:"] || [url hasPrefix:@"blob:"];
}

// --- Answering requests (IO thread) -----------------------------------------

// Where bodies in files are opened and read: neither the main thread nor CEF's IO thread waits for a disk.
dispatch_queue_t IFHPFiles() {
  return dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
}

// The most a page may send with one request: the picture cache takes no larger picture (desktop/preview-picture-cache.ts).
constexpr size_t kIFHPMaxUpload = 64 * 1024 * 1024;

// The most all pages' requests may hold in the app at one time. A page can send one buffer any number of times at
// no cost to itself, while the app holds a copy per request until it is answered: without this
// a template could take the app down, the editor with it. Two of the largest pictures fit; a request over what is
// left is refused, which to the page is a picture that was not kept.
constexpr size_t kIFHPMaxUploading = 2 * kIFHPMaxUpload;
std::atomic<size_t> gIFHPUploading{0};

/// Gives back what a request's body held, once the request is answered.
void IFHPUploaded(NSData *upload) {
  if (upload.length) gIFHPUploading -= upload.length;
}

/// The body of a request a page sends, or nil if it is over a limit or CEF cannot read all of it. IFHPUploaded takes
/// what it returns once the request is answered.
NSData *IFHPUpload(cef_request_t *request) {
  cef_post_data_t *post = request->get_post_data(request);
  if (!post) return nil;
  IFHPRef<cef_post_data_t> owned(post);
  if (post->has_excluded_elements(post)) return nil;
  size_t count = post->get_element_count(post);
  if (!count) return [NSData data];
  std::vector<cef_post_data_element_t *> elements(count, nullptr);
  post->get_elements(post, &count, elements.data());
  // Sized before anything is copied.
  size_t total = 0;
  bool whole = true;
  for (size_t index = 0; index < count; index++) {
    cef_post_data_element_t *element = elements[index];
    if (!element) continue;
    const size_t size = element->get_type(element) == PDE_TYPE_BYTES ? element->get_bytes_count(element) : SIZE_MAX;
    if (size > kIFHPMaxUpload - total) whole = false;
    else total += size;
  }
  if (whole && total) {
    size_t held = gIFHPUploading.load();
    do {
      if (total > kIFHPMaxUploading - std::min(held, kIFHPMaxUploading)) { whole = false; break; }
    } while (!gIFHPUploading.compare_exchange_weak(held, held + total));
  }
  NSMutableData *body = whole ? [NSMutableData dataWithCapacity:total] : nil;
  for (size_t index = 0; index < count; index++) {
    cef_post_data_element_t *element = elements[index];
    if (!element) continue;
    IFHPRef<cef_post_data_element_t> ownedElement(element);
    if (!whole) continue;
    const size_t size = element->get_bytes_count(element);
    const NSUInteger at = body.length;
    body.length = at + size;
    element->get_bytes(element, size, static_cast<uint8_t *>(body.mutableBytes) + at);
  }
  return body;
}

/// One response, which arrives after CEF asked for it: `open` puts the request to the delegate on the main thread,
/// and the handler continues the load once that has answered.
struct IFHPResponse : IFHPObject<IFHPResponse, cef_resource_handler_t> {
  IFHiddenPageDelegate *delegate;
  std::mutex lock;  // the answer comes from another thread than CEF's
  cef_callback_t *waiting = nullptr;
  bool cancelled = false;
  int status = 0;
  NSDictionary<NSString *, NSString *> *headers = nil;
  NSData *body = nil;
  int file = -1;  // the body's, when it is not `body`
  int64_t length = 0;
  int64_t offset = 0;

  explicit IFHPResponse(IFHiddenPageDelegate *delegate) : delegate(delegate) {
    cef.open = [](cef_resource_handler_t *self, cef_request_t *request, int *handle_request,
                  cef_callback_t *callback) -> int {
      auto *response = of(self);
      IFHPRef<cef_request_t> owned(request);
      NSString *url = IFHPTake(request->get_url(request));
      NSString *cookie = @"";
      cef_string_t name{};
      IFSetCefString(&name, "Cookie");
      cookie = IFHPTake(request->get_header_by_name(request, &name));
      cef_string_clear(&name);
      if (cookie.length) response->delegate.sentCookie([NSString stringWithFormat:@"%@ %@", url, cookie]);
      NSData *upload = nil;
      NSString *type = nil;
      if ([IFHPTake(request->get_method(request)) isEqualToString:@"PUT"]) {
        upload = IFHPUpload(request);
        cef_string_t header{};
        IFSetCefString(&header, "Content-Type");
        type = IFHPTake(request->get_header_by_name(request, &header));
        cef_string_clear(&header);
        if (!upload) {
          response->delegate.refused(@"upload", url);
          IFHPRelease(callback);
          *handle_request = 1;  // and no: cancelled at once
          return 0;
        }
      }
      {
        std::lock_guard<std::mutex> guard(response->lock);
        response->waiting = callback;  // the callback's reference is kept until it is used
      }
      *handle_request = 0;
      response->refs++;  // until answered
      auto anywhere = response->delegate.loadAnywhere;
      dispatch_async(anywhere ? IFHPFiles() : dispatch_get_main_queue(), ^{
        auto load = anywhere ?: response->delegate.load;
        load(url, upload, type, ^(int status, NSDictionary<NSString *, NSString *> *headers, NSData *body, NSString *path) {
          IFHPUploaded(upload);
          response->answer(status, headers, body, path);
          response->cef.base.release(&response->cef.base);
        });
      });
      return 1;
    };
    cef.get_response_headers = [](cef_resource_handler_t *self, cef_response_t *response, int64_t *length,
                                  cef_string_t *) {
      auto *handler = of(self);
      IFHPRef<cef_response_t> owned(response);
      std::lock_guard<std::mutex> guard(handler->lock);
      response->set_status(response, handler->status);
      for (NSString *name in handler->headers) {
        NSString *value = handler->headers[name];
        IFHPWith(name, [&](cef_string_t *n) {
          IFHPWith(value, [&](cef_string_t *v) { response->set_header_by_name(response, n, v, 1); });
        });
        if ([name caseInsensitiveCompare:@"content-type"] != NSOrderedSame) continue;
        NSArray<NSString *> *parts = [value componentsSeparatedByString:@";"];
        NSCharacterSet *spaces = NSCharacterSet.whitespaceCharacterSet;
        IFHPWith([parts[0] stringByTrimmingCharactersInSet:spaces],
                 [&](cef_string_t *mime) { response->set_mime_type(response, mime); });
        for (NSString *part in parts) {
          NSString *attribute = [part stringByTrimmingCharactersInSet:spaces].lowercaseString;
          if (![attribute hasPrefix:@"charset="]) continue;
          IFHPWith([attribute substringFromIndex:8],
                   [&](cef_string_t *charset) { response->set_charset(response, charset); });
        }
      }
      *length = handler->length;
    };
    cef.read = [](cef_resource_handler_t *self, void *out, int want, int *read,
                  cef_resource_read_callback_t *callback) -> int {
      auto *handler = of(self);
      std::lock_guard<std::mutex> guard(handler->lock);
      const int64_t count = std::min(handler->length - handler->offset, static_cast<int64_t>(std::max(want, 0)));
      *read = 0;
      if (count <= 0) {
        IFHPRelease(callback);
        return 0;
      }
      if (handler->file < 0) {
        [handler->body getBytes:out range:NSMakeRange(static_cast<size_t>(handler->offset), static_cast<size_t>(count))];
        handler->offset += count;
        *read = static_cast<int>(count);
        IFHPRelease(callback);
        return 1;
      }
      // Read off this thread: `out` stays valid until the callback is used, whose reference is kept until then. CEF
      // asks for the next piece only after that, so one read of a response runs at a time.
      handler->refs++;
      const int file = handler->file;
      const int64_t offset = handler->offset;
      dispatch_async(IFHPFiles(), ^{
        const ssize_t got = pread(file, out, static_cast<size_t>(count), static_cast<off_t>(offset));
        {
          std::lock_guard<std::mutex> done(handler->lock);
          if (got > 0) handler->offset += got;
        }
        callback->cont(callback, got > 0 ? static_cast<int>(got) : -2);  // ERR_FAILED: shorter than it was
        IFHPRelease(callback);
        handler->cef.base.release(&handler->cef.base);
      });
      return 1;
    };
    cef.cancel = [](cef_resource_handler_t *self) {
      auto *handler = of(self);
      std::lock_guard<std::mutex> guard(handler->lock);
      handler->cancelled = true;
      IFHPRelease(handler->waiting);
      handler->waiting = nullptr;
    };
  }

  ~IFHPResponse() {
    if (file >= 0) close(file);
  }

  void answer(int answeredStatus, NSDictionary<NSString *, NSString *> *answeredHeaders, NSData *answeredBody,
              NSString *path) {
    if (!path) return proceed(answeredStatus, answeredHeaders, answeredBody, -1, answeredBody.length);
    refs++;  // until opened
    dispatch_async(IFHPFiles(), ^{
      struct stat found {};
      int opened = ::open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
      if (opened >= 0 && (fstat(opened, &found) != 0 || !S_ISREG(found.st_mode))) {
        close(opened);
        opened = -1;
      }
      this->proceed(answeredStatus, answeredHeaders, nil, opened, opened < 0 ? 0 : found.st_size);
      this->cef.base.release(&this->cef.base);
    });
  }

  /// Continues the load with what it is answered with, or cancels it where there is nothing.
  void proceed(int answeredStatus, NSDictionary<NSString *, NSString *> *answeredHeaders, NSData *answeredBody,
               int opened, int64_t size) {
    cef_callback_t *callback = nullptr;
    {
      std::lock_guard<std::mutex> guard(lock);
      if (cancelled) {
        if (opened >= 0) close(opened);
        return;
      }
      status = answeredStatus;
      headers = answeredHeaders;
      body = answeredBody;
      file = opened;
      length = size;
      callback = waiting;
      waiting = nullptr;
    }
    if (!callback) return;
    if (answeredBody || opened >= 0) callback->cont(callback);
    else callback->cancel(callback);
    IFHPRelease(callback);
  }
};

/// No cookie is sent or kept for what Chromium loads from the network.
struct IFHPNoCookies : IFHPObject<IFHPNoCookies, cef_cookie_access_filter_t> {
  IFHPNoCookies() {
    cef.can_send_cookie = [](cef_cookie_access_filter_t *, cef_browser_t *browser, cef_frame_t *frame,
                             cef_request_t *request, const cef_cookie_t *) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      return 0;
    };
    cef.can_save_cookie = [](cef_cookie_access_filter_t *, cef_browser_t *browser, cef_frame_t *frame,
                             cef_request_t *request, cef_response_t *response, const cef_cookie_t *) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      IFHPRef<cef_response_t> ownedResponse(response);
      return 0;
    };
  }
};

IFHiddenPageAccess IFHPAccess(IFHiddenPageDelegate *delegate, cef_request_t *request) {
  if (!delegate) return IFHiddenPageAccessRefused;
  return delegate.access(IFHPTake(request->get_url(request)), IFHPTake(request->get_method(request)));
}

/// What happens to each request of a page. Without a delegate it cancels everything.
struct IFHPRequests : IFHPObject<IFHPRequests, cef_resource_request_handler_t> {
  IFHiddenPageDelegate *delegate;

  explicit IFHPRequests(IFHiddenPageDelegate *delegate) : delegate(delegate) {
    cef.on_before_resource_load = [](cef_resource_request_handler_t *self, cef_browser_t *browser,
                                     cef_frame_t *frame, cef_request_t *request,
                                     cef_callback_t *callback) -> cef_return_value_t {
      auto *handler = of(self);
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      IFHPRef<cef_callback_t> ownedCallback(callback);
      if (IFHPAccess(handler->delegate, request) != IFHiddenPageAccessRefused) return RV_CONTINUE;
      if (handler->delegate) handler->delegate.refused(@"request", IFHPTake(request->get_url(request)));
      return RV_CANCEL;
    };
    cef.get_cookie_access_filter = [](cef_resource_request_handler_t *self, cef_browser_t *browser,
                                      cef_frame_t *frame, cef_request_t *request) -> cef_cookie_access_filter_t * {
      auto *handler = of(self);
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      if (IFHPAccess(handler->delegate, request) != IFHiddenPageAccessNetwork) return nullptr;
      return &(new IFHPNoCookies())->cef;
    };
    // A redirect is a request of its own; this also stops it where Chromium does not ask again.
    cef.on_resource_redirect = [](cef_resource_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                  cef_request_t *request, cef_response_t *response, cef_string_t *new_url) {
      auto *handler = of(self);
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      IFHPRef<cef_response_t> ownedResponse(response);
      NSString *url = IFHPString(new_url);
      if (handler->delegate && handler->delegate.access(url, @"GET") != IFHiddenPageAccessRefused) return;
      if (handler->delegate) handler->delegate.refused(@"redirect", url);
      IFSetCefString(new_url, "about:blank");
    };
    cef.get_resource_handler = [](cef_resource_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                  cef_request_t *request) -> cef_resource_handler_t * {
      auto *handler = of(self);
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      // data: and blob: hold what the page made itself; Chromium reads them without a network. An allowed origin it
      // loads itself.
      if (IFHPIsInPage(IFHPTake(request->get_url(request))) ||
          IFHPAccess(handler->delegate, request) != IFHiddenPageAccessOwn) {
        return nullptr;
      }
      return &(new IFHPResponse(handler->delegate))->cef;
    };
    cef.on_protocol_execution = [](cef_resource_request_handler_t *, cef_browser_t *browser, cef_frame_t *frame,
                                   cef_request_t *request, int *allow_os_execution) {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      *allow_os_execution = 0;
    };
  }
};

struct IFHPRequestHandler : IFHPObject<IFHPRequestHandler, cef_request_handler_t> {
  IFHiddenPageDelegate *delegate;
  __weak IFHiddenPage *page;
  IFHPRequests *requests;

  explicit IFHPRequestHandler(IFHiddenPage *page) : delegate(page->_delegate), page(page),
                                                    requests(new IFHPRequests(page->_delegate)) {
    cef.on_before_browse = [](cef_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                              cef_request_t *request, int, int) -> int {
      auto *handler = of(self);
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      NSString *url = IFHPTake(request->get_url(request));
      if (handler->delegate.mayNavigate(url, frame->is_main(frame) != 0)) return 0;
      handler->delegate.refused(@"navigation", url);
      return 1;
    };
    cef.on_open_urlfrom_tab = [](cef_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                 const cef_string_t *url, cef_window_open_disposition_t, int) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      of(self)->delegate.refused(@"popup", IFHPString(url));
      return 1;
    };
    cef.get_resource_request_handler = [](cef_request_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                                          cef_request_t *request, int, int, const cef_string_t *,
                                          int *disable_default_handling) -> cef_resource_request_handler_t * {
      auto *handler = of(self);
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      // Whatever has no handler of ours is cancelled by CEF and never loaded by itself, but for an allowed origin.
      if (!IFHPIsInPage(IFHPTake(request->get_url(request))) &&
          IFHPAccess(handler->delegate, request) != IFHiddenPageAccessNetwork) {
        *disable_default_handling = 1;
      }
      return handler->requests->retained();
    };
    // A server that asks for a client certificate gets none, and no prompt is shown.
    cef.on_select_client_certificate = [](cef_request_handler_t *, cef_browser_t *browser, int,
                                          const cef_string_t *, int, size_t certificates_count,
                                          cef_x509_certificate_t *const *certificates,
                                          cef_select_client_certificate_callback_t *callback) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      for (size_t index = 0; index < certificates_count; index++) IFHPRelease(certificates[index]);
      IFHPRef<cef_select_client_certificate_callback_t> ownedCallback(callback);
      callback->select(callback, nullptr);
      return 1;
    };
    cef.on_render_process_terminated = [](cef_request_handler_t *self, cef_browser_t *browser,
                                          cef_termination_status_t status, int code, const cef_string_t *) {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHiddenPage *page = of(self)->page;
      if (!page) return;
      NSString *message = [NSString stringWithFormat:@"The page's renderer ended (status %d, code %d).",
                                                     static_cast<int>(status), code];
      // The delegate closes the page.
      IFHPAfterCallback(^{ page->_delegate.gone(@"crashed", message); });
    };
  }
  ~IFHPRequestHandler() { requests->cef.base.release(&requests->cef.base); }
};

struct IFHPLifeSpan : IFHPObject<IFHPLifeSpan, cef_life_span_handler_t> {
  __weak IFHiddenPage *page;
  IFHiddenPageDelegate *delegate;

  explicit IFHPLifeSpan(IFHiddenPage *page) : page(page), delegate(page->_delegate) {
    cef.on_before_popup = [](cef_life_span_handler_t *self, cef_browser_t *browser, cef_frame_t *frame, int,
                             const cef_string_t *url, const cef_string_t *, cef_window_open_disposition_t, int,
                             const cef_popup_features_t *, cef_window_info_t *, cef_client_t **,
                             cef_browser_settings_t *, cef_dictionary_value_t **, int *) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      of(self)->delegate.refused(@"popup", IFHPString(url));
      return 1;
    };
    cef.on_after_created = [](cef_life_span_handler_t *self, cef_browser_t *browser) {
      IFHiddenPage *page = of(self)->page;
      if (!page) {
        IFHPRelease(browser);
        return;
      }
      page->_browser = browser;  // the callback's reference
      page->_creating = NO;
      // Closed while it was being created. CEF is not done with that until this returns.
      if (page->_closing) return IFHPAfterCallback(^{ [page close]; });
      cef_browser_host_t *host = browser->get_host(browser);
      host->set_audio_muted(host, 1);
      IFHPRelease(host);
    };
    cef.do_close = [](cef_life_span_handler_t *, cef_browser_t *browser) -> int {
      IFHPRelease(browser);
      return 0;  // there is no window: CEF destroys the browser itself
    };
    cef.on_before_close = [](cef_life_span_handler_t *self, cef_browser_t *browser) {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      [of(self)->page finishClose];
    };
  }
};

struct IFHPLoad : IFHPObject<IFHPLoad, cef_load_handler_t> {
  __weak IFHiddenPage *page;

  explicit IFHPLoad(IFHiddenPage *page) : page(page) {
    cef.on_load_start = [](cef_load_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                           cef_transition_type_t) {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHiddenPage *page = of(self)->page;
      if (!page || page->_committed || !frame->is_main(frame)) return;
      if (![IFHPTake(frame->get_url(frame)) isEqualToString:page->_url]) return;
      page->_committed = YES;
      page->_delegate.committed();
    };
    cef.on_load_error = [](cef_load_handler_t *self, cef_browser_t *browser, cef_frame_t *frame,
                           cef_errorcode_t code, const cef_string_t *text, const cef_string_t *url) {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHiddenPage *page = of(self)->page;
      // After the document arrived, an error is a navigation that was refused: the page stays.
      if (!page || page->_committed || !frame->is_main(frame) || ![IFHPString(url) isEqualToString:page->_url]) return;
      NSString *message = [NSString stringWithFormat:@"The page did not load (%d %@).",
                                                     static_cast<int>(code), IFHPString(text)];
      // The delegate closes the page.
      IFHPAfterCallback(^{ page->_delegate.gone(@"failed", message); });
    };
  }
};

/// An off-screen page has to be given a size and a scale. What it paints is read only while `painted` is set: a capture asks for its own frame.
struct IFHPRender : IFHPObject<IFHPRender, cef_render_handler_t> {
  __weak IFHiddenPage *page;

  explicit IFHPRender(IFHiddenPage *page) : page(page) {
    cef.get_view_rect = [](cef_render_handler_t *self, cef_browser_t *browser, cef_rect_t *rect) {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHiddenPage *page = of(self)->page;
      const CGSize size = page ? page.frameSize : CGSizeMake(1, 1);
      *rect = {0, 0, static_cast<int>(size.width), static_cast<int>(size.height)};
    };
    cef.get_screen_info = [](cef_render_handler_t *self, cef_browser_t *browser, cef_screen_info_t *info) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHiddenPage *page = of(self)->page;
      const CGSize size = page ? page.frameSize : CGSizeMake(1, 1);
      info->device_scale_factor = page ? page->_delegate.deviceScale : 1;
      info->depth = 24;
      info->depth_per_component = 8;
      info->rect = {0, 0, static_cast<int>(size.width), static_cast<int>(size.height)};
      info->available_rect = info->rect;
      return 1;
    };
    cef.on_paint = [](cef_render_handler_t *self, cef_browser_t *browser, cef_paint_element_type_t type, size_t,
                      const cef_rect_t *, const void *pixels, int width, int height) {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHiddenPage *page = of(self)->page;
      if (void (^painted)(const uint8_t *, NSInteger, NSInteger) = page.painted; painted && type == PET_VIEW)
        painted(static_cast<const uint8_t *>(pixels), width, height);
    };
  }
};

struct IFHPJSDialogs : IFHPObject<IFHPJSDialogs, cef_jsdialog_handler_t> {
  IFHiddenPageDelegate *delegate;

  explicit IFHPJSDialogs(IFHiddenPageDelegate *delegate) : delegate(delegate) {
    cef.on_jsdialog = [](cef_jsdialog_handler_t *self, cef_browser_t *browser, const cef_string_t *origin,
                         cef_jsdialog_type_t, const cef_string_t *, const cef_string_t *,
                         cef_jsdialog_callback_t *callback, int *suppress_message) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_jsdialog_callback_t> ownedCallback(callback);
      of(self)->delegate.refused(@"dialog", IFHPString(origin));
      *suppress_message = 1;
      return 0;
    };
    cef.on_before_unload_dialog = [](cef_jsdialog_handler_t *, cef_browser_t *browser, const cef_string_t *, int,
                                     cef_jsdialog_callback_t *callback) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_jsdialog_callback_t> ownedCallback(callback);
      callback->cont(callback, 1, nullptr);
      return 1;
    };
  }
};

struct IFHPFileDialogs : IFHPObject<IFHPFileDialogs, cef_dialog_handler_t> {
  IFHPFileDialogs() {
    cef.on_file_dialog = [](cef_dialog_handler_t *, cef_browser_t *browser, cef_file_dialog_mode_t,
                            const cef_string_t *, const cef_string_t *, cef_string_list_t, cef_string_list_t,
                            cef_string_list_t, cef_file_dialog_callback_t *callback) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_file_dialog_callback_t> ownedCallback(callback);
      callback->cancel(callback);
      return 1;
    };
  }
};

struct IFHPDownloads : IFHPObject<IFHPDownloads, cef_download_handler_t> {
  IFHiddenPageDelegate *delegate;

  explicit IFHPDownloads(IFHiddenPageDelegate *delegate) : delegate(delegate) {
    cef.can_download = [](cef_download_handler_t *self, cef_browser_t *browser, const cef_string_t *url,
                          const cef_string_t *) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      of(self)->delegate.refused(@"download", IFHPString(url));
      return 0;
    };
  }
};

/// Camera, microphone, location and the like: always no, without a prompt.
struct IFHPPermissions : IFHPObject<IFHPPermissions, cef_permission_handler_t> {
  IFHPPermissions() {
    cef.on_request_media_access_permission = [](cef_permission_handler_t *, cef_browser_t *browser,
                                                cef_frame_t *frame, const cef_string_t *, uint32_t,
                                                cef_media_access_callback_t *callback) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_media_access_callback_t> ownedCallback(callback);
      callback->cancel(callback);
      return 1;
    };
    cef.on_show_permission_prompt = [](cef_permission_handler_t *, cef_browser_t *browser, uint64_t,
                                       const cef_string_t *, uint32_t,
                                       cef_permission_prompt_callback_t *callback) -> int {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_permission_prompt_callback_t> ownedCallback(callback);
      callback->cont(callback, CEF_PERMISSION_RESULT_DENY);
      return 1;
    };
  }
};

struct IFHPClient : IFHPObject<IFHPClient, cef_client_t> {
  IFHPLifeSpan *lifeSpan;
  IFHPRequestHandler *requests;
  IFHPLoad *load;
  IFHPRender *render;
  IFHPJSDialogs *scriptDialogs;
  IFHPFileDialogs *fileDialogs;
  IFHPDownloads *downloads;
  IFHPPermissions *permissions;

  explicit IFHPClient(IFHiddenPage *page)
      : lifeSpan(new IFHPLifeSpan(page)), requests(new IFHPRequestHandler(page)), load(new IFHPLoad(page)),
        render(new IFHPRender(page)), scriptDialogs(new IFHPJSDialogs(page->_delegate)),
        fileDialogs(new IFHPFileDialogs()), downloads(new IFHPDownloads(page->_delegate)),
        permissions(new IFHPPermissions()) {
    cef.get_life_span_handler = [](cef_client_t *self) { return of(self)->lifeSpan->retained(); };
    cef.get_request_handler = [](cef_client_t *self) { return of(self)->requests->retained(); };
    cef.get_load_handler = [](cef_client_t *self) { return of(self)->load->retained(); };
    cef.get_render_handler = [](cef_client_t *self) { return of(self)->render->retained(); };
    cef.get_jsdialog_handler = [](cef_client_t *self) { return of(self)->scriptDialogs->retained(); };
    cef.get_dialog_handler = [](cef_client_t *self) { return of(self)->fileDialogs->retained(); };
    cef.get_download_handler = [](cef_client_t *self) { return of(self)->downloads->retained(); };
    cef.get_permission_handler = [](cef_client_t *self) { return of(self)->permissions->retained(); };
  }
  ~IFHPClient() {
    lifeSpan->cef.base.release(&lifeSpan->cef.base);
    requests->cef.base.release(&requests->cef.base);
    load->cef.base.release(&load->cef.base);
    render->cef.base.release(&render->cef.base);
    scriptDialogs->cef.base.release(&scriptDialogs->cef.base);
    fileDialogs->cef.base.release(&fileDialogs->cef.base);
    downloads->cef.base.release(&downloads->cef.base);
    permissions->cef.base.release(&permissions->cef.base);
  }
};

/// Sets a preference of the page's context. False if Chromium refused it.
bool IFHPPrefer(cef_request_context_t *context, NSString *name, id value) {
  NSData *json = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingFragmentsAllowed error:nil];
  cef_value_t *parsed = cef_parse_json_buffer(json.bytes, json.length, JSON_PARSER_RFC);
  if (!parsed) return false;
  cef_string_t key{}, error{};
  IFSetCefString(&key, name.UTF8String);
  const int set = context->base.set_preference(&context->base, &key, parsed, &error);
  cef_string_clear(&key);
  cef_string_clear(&error);
  return set != 0;
}

/// Lets the page at `url` reach this machine and the local network, where its proxy and its rule let it.
void IFHPAllowLocalNetwork(cef_request_context_t *context, NSString *url) {
  cef_string_t page{};
  IFSetCefString(&page, url.UTF8String);
  for (auto type : {CEF_CONTENT_SETTING_TYPE_LOCAL_NETWORK_ACCESS, CEF_CONTENT_SETTING_TYPE_LOCAL_NETWORK,
                    CEF_CONTENT_SETTING_TYPE_LOOPBACK_NETWORK}) {
    context->set_content_setting(context, &page, &page, type, CEF_CONTENT_SETTING_VALUE_ALLOW);
  }
  cef_string_clear(&page);
}

/// Starts the browser once the context is ready, which is when it takes preferences.
struct IFHPContext : IFHPObject<IFHPContext, cef_request_context_handler_t> {
  __weak IFHiddenPage *page;
  IFHPRequests *others;  // for requests no page's handler sees, such as a service worker's: all cancelled

  explicit IFHPContext(IFHiddenPage *page) : page(page), others(new IFHPRequests(nil)) {
    cef.get_resource_request_handler = [](cef_request_context_handler_t *self, cef_browser_t *browser,
                                          cef_frame_t *frame, cef_request_t *request, int, int, const cef_string_t *,
                                          int *disable_default_handling) -> cef_resource_request_handler_t * {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHPRef<cef_frame_t> ownedFrame(frame);
      IFHPRef<cef_request_t> ownedRequest(request);
      *disable_default_handling = 1;
      return of(self)->others->retained();
    };
    cef.on_request_context_initialized = [](cef_request_context_handler_t *self, cef_request_context_t *context) {
      IFHPRef<cef_request_context_t> owned(context);
      IFHiddenPage *page = of(self)->page;
      if (!page || page->_closing) return;
      // A proxy that is not there but for the allowed origins; WebRTC only through it; nothing printed, unless the
      // page is there for that, so that window.print() opens no dialog over the app (a page to be printed is
      // sandboxed against it by what it is answered with, CEFHiddenPages.swift).
      if (!gOutsideClosed || !IFHPPrefer(context, @"proxy", page->_delegate.proxy) ||
          !IFHPPrefer(context, @"webrtc.ip_handling_policy", @"disable_non_proxied_udp") ||
          !IFHPPrefer(context, @"printing.enabled", page->_delegate.printing ? @YES : @NO)) {
        page->_delegate.gone(@"failed", @"The page's restrictions could not be set.");
        return;
      }
      page->_contextReady = YES;
      // The page's context is its own and in memory, so this is for this page alone.
      if (page->_delegate.localNetwork) IFHPAllowLocalNetwork(context, page->_url);
      cef_window_info_t window{};
      window.size = sizeof(window);
      window.windowless_rendering_enabled = 1;
      window.hidden = 1;
      window.bounds = {0, 0, static_cast<int>(page->_viewport.width), static_cast<int>(page->_viewport.height)};
      window.runtime_style = CEF_RUNTIME_STYLE_ALLOY;
      cef_browser_settings_t settings{};
      settings.size = sizeof(settings);
      settings.background_color = 0xFFFFFFFFu;
      // A preview is pictured after two animation frames, so it draws as often as the editor does. A page that is
      // only read from or printed keeps CEF's own rate: at twice that, a template that animates would cost twice as
      // much there for nothing.
      if (page->_delegate.isView) settings.windowless_frame_rate = 60;
      auto *client = new IFHPClient(page);
      cef_string_t url{};
      IFSetCefString(&url, page->_url.UTF8String);
      context->base.base.add_ref(&context->base.base);  // the browser's
      page->_creating = YES;
      if (!cef_browser_host_create_browser(&window, &client->cef, &url, &settings, nullptr, context)) {
        page->_creating = NO;
        page->_delegate.gone(@"failed", @"The page's browser could not be created.");
      }
      cef_string_clear(&url);
    };
  }
  ~IFHPContext() { others->cef.base.release(&others->cef.base); }
};

// --- Results (main thread) --------------------------------------------------

/// The end of a print, which may come after the page was closed: its file is then removed.
struct IFHPPrint : IFHPObject<IFHPPrint, cef_pdf_print_callback_t> {
  __weak IFHiddenPage *page;
  NSString *path;

  IFHPPrint(IFHiddenPage *page, NSString *path) : page(page), path(path) {
    cef.on_pdf_print_finished = [](cef_pdf_print_callback_t *self, const cef_string_t *, int ok) {
      auto *print = of(self);
      IFHiddenPage *page = print->page;
      void (^done)(BOOL) = nil;
      if (page) {
        done = page->_printed;
        page->_printed = nil;
      }
      if (!done || !ok) unlink(print->path.fileSystemRepresentation);
      // Whoever hears of it may close the page.
      if (done) IFHPAfterCallback(^{ done(ok != 0); });
    };
  }
};

struct IFHPObserver : IFHPObject<IFHPObserver, cef_dev_tools_message_observer_t> {
  __weak IFHiddenPage *page;

  explicit IFHPObserver(IFHiddenPage *page) : page(page) {
    cef.on_dev_tools_method_result = [](cef_dev_tools_message_observer_t *self, cef_browser_t *browser, int message,
                                        int success, const void *result, size_t size) {
      IFHPRef<cef_browser_t> ownedBrowser(browser);
      IFHiddenPage *page = of(self)->page;
      if (!page) return;
      IFHiddenPageResult completion = page->_pending[@(message)];
      if (!completion) return;
      const NSUInteger limit = page->_limits[@(message)].unsignedIntegerValue;
      [page->_pending removeObjectForKey:@(message)];
      [page->_limits removeObjectForKey:@(message)];
      if (size > limit) return completion(nil, nil, YES);  // left unread
      NSData *json = result ? [NSData dataWithBytes:result length:size] : [NSData data];
      if (success) return completion(json, nil, NO);
      NSDictionary *error = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
      NSString *reason = [error isKindOfClass:NSDictionary.class] ? error[@"message"] : nil;
      completion(nil, reason ?: @"The page could not be asked.", NO);
    };
  }
};

struct IFHPCookies : IFHPObject<IFHPCookies, cef_cookie_visitor_t> {
  NSMutableArray<NSString *> *names = [NSMutableArray array];
  void (^completion)(NSArray<NSString *> *);

  explicit IFHPCookies(void (^completion)(NSArray<NSString *> *)) : completion(completion) {
    cef.visit = [](cef_cookie_visitor_t *self, const cef_cookie_t *cookie, int, int, int *) -> int {
      [of(self)->names addObject:IFHPString(&cookie->name)];
      return 1;
    };
  }
  // CEF drops the visitor once it has seen every cookie, and also when there are none to visit.
  ~IFHPCookies() {
    void (^done)(NSArray<NSString *> *) = completion;
    NSArray<NSString *> *found = names;
    dispatch_async(dispatch_get_main_queue(), ^{ done(found); });
  }
};

void IFHPVisit(cef_cookie_manager_t *manager, void (^completion)(NSArray<NSString *> *)) {
  if (!manager) return completion(@[]);
  auto *visitor = new IFHPCookies(completion);
  manager->visit_all_cookies(manager, &visitor->cef);
  IFHPRelease(manager);
}

/// Closing CEF closes the pages with the other browsers, without waiting for what they were doing. Called until none is
/// left: one whose browser was still being created can be closed only when that has arrived.
void IFCloseHiddenPages() {
  for (IFHiddenPage *page in [gHiddenPages copy]) [page close];
}

bool IFHiddenPagesLeft() {
  return gHiddenPages.count > 0;
}

}  // namespace

@implementation IFHiddenPage

+ (IFHiddenPage *)pageWithURL:(NSString *)url delegate:(IFHiddenPageDelegate *)delegate {
  if (!NSThread.isMainThread || !gCEFInitialized || gCEFStopping) return nil;
  IFHiddenPage *page = [IFHiddenPage new];
  page->_url = [url copy];
  page->_delegate = delegate;
  page->_viewport = delegate.viewport;
  page->_pending = [NSMutableDictionary dictionary];
  page->_limits = [NSMutableDictionary dictionary];
  if (!gHiddenPages) gHiddenPages = [NSMutableSet set];
  [gHiddenPages addObject:page];
  cef_request_context_settings_t settings{};
  settings.size = sizeof(settings);  // no cache_path: in memory, shared with nothing
  auto *handler = new IFHPContext(page);
  page->_context = cef_request_context_create_context(&settings, &handler->cef);
  if (!page->_context) {
    [page finishClose];
    return nil;
  }
  return page;
}

/// One DevTools method of the page, whose result is handed over unread.
- (void)send:(NSString *)name
      params:(NSDictionary *)dictionary
    maxBytes:(NSUInteger)maxBytes
  completion:(IFHiddenPageResult)completion {
  if (_closing || _closed || !_browser) return completion(nil, @"The page is closed.", NO);
  cef_browser_host_t *host = _browser->get_host(_browser);
  IFPumpExpectWork();
  if (!_registration) {
    auto *observer = new IFHPObserver(self);
    _registration = host->add_dev_tools_message_observer(host, &observer->cef);
  }
  NSData *json = [NSJSONSerialization dataWithJSONObject:dictionary options:0 error:nil];
  cef_value_t *parsed = json ? cef_parse_json_buffer(json.bytes, json.length, JSON_PARSER_RFC) : nullptr;
  cef_dictionary_value_t *params = parsed ? parsed->get_dictionary(parsed) : nullptr;
  IFHPRelease(parsed);
  const int message = ++_lastMessage;
  _pending[@(message)] = completion;
  _limits[@(message)] = @(maxBytes);
  cef_string_t method{};
  IFSetCefString(&method, name.UTF8String);
  const int sent = params ? host->execute_dev_tools_method(host, message, &method, params) : 0;
  cef_string_clear(&method);
  IFHPRelease(host);
  if (!sent) {
    [_pending removeObjectForKey:@(message)];
    [_limits removeObjectForKey:@(message)];
    completion(nil, @"The page could not be asked.", NO);
  }
}

- (void)evaluate:(NSString *)expression maxBytes:(NSUInteger)maxBytes completion:(IFHiddenPageResult)completion {
  [self send:@"Runtime.evaluate"
        params:@{@"expression": expression, @"returnByValue": @YES, @"awaitPromise": @YES}
      maxBytes:maxBytes
    completion:completion];
}

- (void)captureX:(double)x
               y:(double)y
           width:(double)width
          height:(double)height
           scale:(double)scale
     jpegQuality:(int)jpegQuality
      completion:(IFHiddenPageResult)completion {
  // The image is no larger than the pixels asked for; a clip far beyond any sheet is refused rather than allocated.
  const double pixels = width * height * scale * scale * _delegate.deviceScale * _delegate.deviceScale;
  if (!(width > 0 && height > 0 && scale > 0 && pixels <= 64e6)) return completion(nil, @"Invalid snapshot bounds.", NO);
  const bool isJPEG = jpegQuality >= 1 && jpegQuality <= 100;
  NSDictionary *params = isJPEG
      ? @{@"format": @"jpeg", @"quality": @(jpegQuality), @"fromSurface": @YES, @"captureBeyondViewport": @NO,
          @"clip": @{@"x": @(x), @"y": @(y), @"width": @(width), @"height": @(height), @"scale": @(scale)}}
      : @{@"format": @"png", @"optimizeForSpeed": @YES, @"fromSurface": @YES, @"captureBeyondViewport": @NO,
          @"clip": @{@"x": @(x), @"y": @(y), @"width": @(width), @"height": @(height), @"scale": @(scale)}};
  [self send:@"Page.captureScreenshot"
        params:params
      maxBytes:static_cast<NSUInteger>(pixels * 6) + 65536
    completion:completion];
}

- (void)load:(NSString *)url {
  if (_closing || _closed || !_browser) return;
  _url = [url copy];
  _committed = NO;
  IFLoadURLInBrowser(_browser, url);
}

- (void)setProxy:(NSDictionary<NSString *, NSString *> *)proxy {
  if (_closed || !gCEFInitialized || gCEFStopping) return;
  _delegate.proxy = proxy;  // what a context that is not ready yet begins with
  if (_contextReady && !IFHPPrefer(_context, @"proxy", proxy)) _delegate.gone(@"failed", @"The page's restrictions could not be set.");
}

- (void)resize:(CGSize)size {
  if (_closing || _closed || (CGSizeEqualToSize(size, _viewport) && CGSizeEqualToSize(_partSize, CGSizeZero))) return;
  _viewport = size;
  if (!CGSizeEqualToSize(_partSize, CGSizeZero)) {
    _partSize = CGSizeZero;
    [self send:@"Emulation.clearDeviceMetricsOverride" params:@{} maxBytes:65536 completion:^(NSData *, NSString *, BOOL) {}];
  }
  [self frameResized];
}

- (CGSize)frameSize {
  return CGSizeEqualToSize(_partSize, CGSizeZero) ? _viewport : _partSize;
}

- (void)showPartX:(double)x y:(double)y scale:(double)scale pixels:(CGSize)pixels {
  if (_closing || _closed || !_browser) return;
  const double device = _delegate.deviceScale;
  const CGSize size = CGSizeMake(pixels.width / device, pixels.height / device);
  if (!CGSizeEqualToSize(size, _partSize)) {
    _partSize = size;
    [self frameResized];
  }
  // Chromium takes the place of the part in device pixels, unlike its size.
  [self send:@"Emulation.setDeviceMetricsOverride"
        params:@{@"width": @((int)_viewport.width), @"height": @((int)_viewport.height), @"deviceScaleFactor": @0, @"mobile": @NO,
                 @"viewport": @{@"x": @(x * device), @"y": @(y * device), @"width": @(size.width / scale), @"height": @(size.height / scale), @"scale": @(scale)}}
      maxBytes:65536
    completion:^(NSData *, NSString *, BOOL) {}];
}

- (void)paintAgain {
  if (_closing || _closed || !_browser) return;
  cef_browser_host_t *host = _browser->get_host(_browser);
  IFPumpExpectWork();
  host->invalidate(host, PET_VIEW);
  IFHPRelease(host);
}

- (void)frameResized {
  if (!_browser) return;
  cef_browser_host_t *host = _browser->get_host(_browser);
  IFPumpExpectWork();
  host->was_resized(host);
  IFHPRelease(host);
}

- (void)printToPDF:(NSString *)path
        paperWidth:(double)inchesWide
       paperHeight:(double)inchesHigh
             scale:(double)scale
preferCSSPageSize:(BOOL)preferCSSPageSize
   printBackground:(BOOL)printBackground
        completion:(void (^)(BOOL))completion {
  if (_closing || _closed || !_browser || !_delegate.printing || _printed) return completion(NO);
  _printed = [completion copy];
  cef_pdf_print_settings_t settings{};
  settings.size = sizeof(settings);
  settings.paper_width = inchesWide;
  settings.paper_height = inchesHigh;
  settings.scale = scale;
  settings.prefer_css_page_size = preferCSSPageSize ? 1 : 0;
  settings.print_background = printBackground ? 1 : 0;
  settings.margin_type = PDF_PRINT_MARGIN_NONE;
  auto *callback = new IFHPPrint(self, [path copy]);
  cef_string_t target{};
  IFSetCefString(&target, path.UTF8String);
  cef_browser_host_t *host = _browser->get_host(_browser);
  IFPumpExpectWork();
  host->print_to_pdf(host, &target, &settings, &callback->cef);
  cef_string_clear(&target);
  IFHPRelease(host);
}

/// Ends the print in flight, whose file its callback then removes: closing the browser stops the rest of it.
- (void)abandonPrint {
  void (^done)(BOOL) = _printed;
  _printed = nil;
  if (done) done(NO);
}

/// Called again for a page that was closed while its browser was being created, once that has arrived.
- (void)close {
  if (_closed || _closeSent) return;
  if (!_closing) {
    _closing = YES;
    [self abandonPrint];
  }
  if (_browser) {
    if (!gCEFInitialized) return;
    _closeSent = YES;
    cef_browser_host_t *host = _browser->get_host(_browser);
    host->close_browser(host, 1);
    IFHPRelease(host);
  } else if (!_creating) {
    [self finishClose];
  }
}

- (void)finishClose {
  if (_closed) return;
  _closing = _closed = YES;
  IFHPRelease(_registration);
  _registration = nullptr;
  IFHPRelease(_browser);
  _browser = nullptr;
  if (cef_request_context_t *context = _context) {
    _context = nullptr;
    // This runs inside on_before_close. Not released once CEF is shutting down, which takes every context with it.
    IFHPAfterCallback(^{
      if (gCEFInitialized && !gCEFStopping) IFHPRelease(context);
    });
  }
  NSArray<IFHiddenPageResult> *pending = _pending.allValues;
  [_pending removeAllObjects];
  [_limits removeAllObjects];
  for (IFHiddenPageResult completion in pending) completion(nil, @"The page is closed.", NO);
  [self abandonPrint];
  _delegate.gone(@"closed", @"The page is closed.");
  [gHiddenPages removeObject:self];
}

- (void)cookieNames:(void (^)(NSArray<NSString *> *))completion {
  if (!_context || _closed) return completion(@[]);
  IFHPVisit(_context->get_cookie_manager(_context, nullptr), completion);
}

@end

// Fast table-driven ASCII Base64 decoder directly from the raw UTF-8 DevTools JSON (`{"data":"..."}`), avoiding
// NSJSONSerialization's multi-megabyte UTF-16 NSString allocation and Foundation's slower Base64 scanner. Falls back
// to NSJSONSerialization if the JSON has unexpected structure or escape sequences.
static NSData *IFDecodeBase64ASCII(const uint8_t *src, size_t len) {
  static const int8_t kTable[256] = {
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1, -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,62,-1,-1,-1,63, 52,53,54,55,56,57,58,59,60,61,-1,-1,-1,-2,-1,-1,
    -1, 0, 1, 2, 3, 4, 5, 6, 7, 8, 9,10,11,12,13,14, 15,16,17,18,19,20,21,22,23,24,25,-1,-1,-1,-1,-1,
    -1,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40, 41,42,43,44,45,46,47,48,49,50,51,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1, -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1, -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1, -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
    -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1, -1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,-1,
  };
  if (len == 0 || (len & 3) != 0) return nil;
  size_t pad = 0;
  if (src[len - 1] == '=') pad++;
  if (len >= 2 && src[len - 2] == '=') pad++;
  const size_t outLen = (len / 4) * 3 - pad;
  NSMutableData *out = [NSMutableData dataWithLength:outLen];
  uint8_t *dst = static_cast<uint8_t *>(out.mutableBytes);
  size_t i = 0, o = 0;
  const size_t mainEnd = pad ? len - 4 : len;
  while (i < mainEnd) {
    const int8_t a = kTable[src[i]], b = kTable[src[i + 1]], c = kTable[src[i + 2]], d = kTable[src[i + 3]];
    if ((a | b | c | d) < 0) return nil;
    const uint32_t v = (static_cast<uint32_t>(a) << 18) | (static_cast<uint32_t>(b) << 12) |
                       (static_cast<uint32_t>(c) << 6) | static_cast<uint32_t>(d);
    dst[o] = static_cast<uint8_t>(v >> 16);
    dst[o + 1] = static_cast<uint8_t>(v >> 8);
    dst[o + 2] = static_cast<uint8_t>(v);
    i += 4;
    o += 3;
  }
  if (pad) {
    const int8_t a = kTable[src[i]], b = kTable[src[i + 1]];
    if (a < 0 || b < 0) return nil;
    dst[o++] = static_cast<uint8_t>((a << 2) | (b >> 4));
    if (pad == 1) {
      const int8_t c = kTable[src[i + 2]];
      if (c < 0) return nil;
      dst[o++] = static_cast<uint8_t>((b << 4) | (c >> 2));
    }
  }
  return out;
}

NSData *IFHiddenPageImage(NSData *json) {
  const uint8_t *bytes = static_cast<const uint8_t *>(json.bytes);
  const size_t length = json.length;
  // Fast path: DevTools `Page.captureScreenshot` returns `{"data":"<base64>"}`.
  static const char kKey[] = "\"data\"";
  constexpr size_t kKeyLen = sizeof(kKey) - 1;
  if (bytes && length > kKeyLen + 4) {
    const uint8_t *end = bytes + length;
    const uint8_t *p = bytes;
    while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) p++;
    if (p < end && *p == '{') {
      p++;
      while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) p++;
      if (static_cast<size_t>(end - p) > kKeyLen + 2 && memcmp(p, kKey, kKeyLen) == 0) {
        p += kKeyLen;
        while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) p++;
        if (p < end && *p == ':') {
          p++;
          while (p < end && (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n')) p++;
          if (p < end && *p == '"') {
            const uint8_t *start = ++p;
            const uint8_t *quote = static_cast<const uint8_t *>(memchr(start, '"', static_cast<size_t>(end - start)));
            if (quote && !memchr(start, '\\', static_cast<size_t>(quote - start))) {
              if (NSData *decoded = IFDecodeBase64ASCII(start, static_cast<size_t>(quote - start))) {
                return decoded;
              }
            }
          }
        }
      }
    }
  }
  id result = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
  id data = [result isKindOfClass:NSDictionary.class] ? result[@"data"] : nil;
  return [data isKindOfClass:NSString.class] ? [[NSData alloc] initWithBase64EncodedString:data options:0] : nil;
}
