// Hidden pages: browsers of the app's CEF that are never shown, for running template code where it reaches nothing
// (HiddenPage.inc). Each has a request context and renderer process of its own. What a page may do, and what answers
// its requests, is its delegate's to say (CEFHiddenPages.swift).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Answers one request of a page; call it once, on any thread. A nil body refuses the request.
typedef void (^IFHiddenPageRespond)(int status, NSDictionary<NSString *, NSString *> *_Nullable headers,
                                    NSData *_Nullable body);
/// What `evaluate` got back: the DevTools result of Runtime.evaluate as JSON, or why there is none. `tooLarge` says
/// the result was over the limit and was left unread.
typedef void (^IFHiddenPageResult)(NSData *_Nullable json, NSString *_Nullable error, BOOL tooLarge);

/// The page's owner. Set every block before the page is made; they are not changed afterwards.
@interface IFHiddenPageDelegate : NSObject
/// Whether the page may make this request at all. Called on CEF's IO thread.
@property(nonatomic, copy) BOOL (^mayRequest)(NSString *url, NSString *method);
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
/// Closes the page without asking it: the only thing that stops a page that loops.
- (void)close;
/// The names of the cookies in the page's own store, which should be none. For the window checks.
- (void)cookieNames:(void (^)(NSArray<NSString *> *names))completion;
@end

/// The names of the cookies in the editor's store. For the window checks.
FOUNDATION_EXTERN void IFGlobalCookieNames(void (^completion)(NSArray<NSString *> *names));

NS_ASSUME_NONNULL_END
