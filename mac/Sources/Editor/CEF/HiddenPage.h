// Hidden pages: browsers of the app's CEF that are never shown, for running template code where it reaches nothing
// (HiddenPage.inc). Each has a request context and renderer process of its own. What a page may do, and what answers
// its requests, is its delegate's to say (CEFHiddenPages.swift).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Answers one request of a page; call it once, on any thread. The body is bytes or a file, which is read in pieces on
/// a queue of its own as the page takes it; without either, the request is refused.
typedef void (^IFHiddenPageRespond)(int status, NSDictionary<NSString *, NSString *> *_Nullable headers,
                                    NSData *_Nullable body, NSString *_Nullable file);
/// What becomes of a request.
typedef NS_ENUM(NSInteger, IFHiddenPageAccess) {
  IFHiddenPageAccessRefused,
  /// Answered by `load`, or what the page made itself (data:, blob:).
  IFHiddenPageAccessOwn,
  /// Loaded by Chromium from an origin the page may reach, without cookies.
  IFHiddenPageAccessNetwork,
};
/// What `evaluate` got back: the DevTools result of Runtime.evaluate as JSON, or why there is none. `tooLarge` says
/// the result was over the limit and was left unread.
typedef void (^IFHiddenPageResult)(NSData *_Nullable json, NSString *_Nullable error, BOOL tooLarge);

/// The page's owner. Set every block before the page is made; they are not changed afterwards.
@interface IFHiddenPageDelegate : NSObject
/// What becomes of a request of the page. Called on CEF's IO thread.
@property(nonatomic, copy) IFHiddenPageAccess (^access)(NSString *url, NSString *method);
/// The value of the page context's `proxy` preference: nothing gets out but to the origins the page may reach.
@property(nonatomic, copy) NSDictionary<NSString *, NSString *> *proxy;
/// Whether an origin the page may reach is on this machine or the local network: without this permission Chromium
/// keeps a page from there, whatever its proxy and policy allow.
@property(nonatomic) BOOL localNetwork;
/// Whether the page is to be printed; printing is off in every other one.
@property(nonatomic) BOOL printing;
/// Whether a frame may navigate. Called on the main thread.
@property(nonatomic, copy) BOOL (^mayNavigate)(NSString *url, BOOL mainFrame);
/// Fetches what an allowed request is answered with. Called on the main thread.
@property(nonatomic, copy) void (^load)(NSString *url, IFHiddenPageRespond respond);
/// Something was refused: "request", "navigation", "popup", "download", "dialog". Called on any thread.
@property(nonatomic, copy) void (^refused)(NSString *kind, NSString *url);
/// A request carried a Cookie header, which none of a hidden page's should. Called on CEF's IO thread.
@property(nonatomic, copy) void (^sentCookie)(NSString *url);
/// The page's document arrived: script can be evaluated in it. Called on the main thread.
@property(nonatomic, copy) void (^committed)(void);
/// The page is of no more use: "crashed" (its renderer ended), "failed" (it did not load) or "closed". Called on the
/// main thread, possibly more than once.
@property(nonatomic, copy) void (^gone)(NSString *kind, NSString *message);
@end

/// Use on the main thread only.
@interface IFHiddenPage : NSObject
/// Starts a page at `url`, which `delegate` must answer. Nil if CEF is not running.
+ (nullable IFHiddenPage *)pageWithURL:(NSString *)url delegate:(IFHiddenPageDelegate *)delegate;
/// Evaluates an expression in the page and awaits its promise, returning it by value.
- (void)evaluate:(NSString *)expression maxBytes:(NSUInteger)maxBytes completion:(IFHiddenPageResult)completion;
/// Prints a page whose delegate says `printing` to a PDF file at `path`, with no margins, header, footer, outline or
/// tags. `completion` is called once, with NO also when the page is closed first; no file is left then, or after a
/// failure. One print at a time.
- (void)printToPDF:(NSString *)path
        paperWidth:(double)inchesWide
       paperHeight:(double)inchesHigh
             scale:(double)scale
preferCSSPageSize:(BOOL)preferCSSPageSize
   printBackground:(BOOL)printBackground
        completion:(void (^)(BOOL printed))completion;
/// Closes the page without asking it: the only thing that stops a page that loops.
- (void)close;
/// The names of the cookies in the page's own store, which should be none. For the window checks.
- (void)cookieNames:(void (^)(NSArray<NSString *> *names))completion;
@end

/// The names of the cookies in the editor's store. For the window checks.
FOUNDATION_EXTERN void IFGlobalCookieNames(void (^completion)(NSArray<NSString *> *names));

NS_ASSUME_NONNULL_END
