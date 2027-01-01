// Hidden pages: browsers of the app's CEF that are never shown, for running template code where it reaches nothing
// (HiddenPage.inc). Each has a request context and renderer process of its own. What a page may do, and what answers
// its requests, is its delegate's to say (CEFHiddenPages.swift).
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Answers one request of a page; call it once, on any thread. The body is bytes or a file, which is read in pieces on
/// a queue of its own as the page takes it; without either, the request is refused.
typedef void (NS_SWIFT_SENDABLE ^IFHiddenPageRespond)(int status, NSDictionary<NSString *, NSString *> *_Nullable headers,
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
/// the result was over the limit and was left unread. Called on the main thread.
typedef void (NS_SWIFT_UI_ACTOR ^IFHiddenPageResult)(NSData *_Nullable json, NSString *_Nullable error, BOOL tooLarge);

/// The page's owner. Set every block before the page is made; they are not changed afterwards, but for `proxy` by `setProxy`.
/// `NS_SWIFT_UI_ACTOR` marks those that are called on the main thread, and `NS_SWIFT_SENDABLE` those that are called on others: Swift would take a block that is written on the main
/// actor to belong there, and stop the app when it is called elsewhere.
@interface IFHiddenPageDelegate : NSObject
/// What becomes of a request of the page. Called on CEF's IO thread.
@property(nonatomic, copy) IFHiddenPageAccess (NS_SWIFT_SENDABLE ^access)(NSString *url, NSString *method);
/// The value of the page context's `proxy` preference: nothing gets out but to the origins the page may reach.
@property(nonatomic, copy) NSDictionary<NSString *, NSString *> *proxy;
/// Whether an origin the page may reach is on this machine or the local network: without this permission Chromium
/// keeps a page from there, whatever its proxy and policy allow.
@property(nonatomic) BOOL localNetwork;
/// Whether the page is to be printed; printing is off in every other one.
@property(nonatomic) BOOL printing;
/// Whether the page is one of the app's previews, which are pictured as they draw.
@property(nonatomic) BOOL isView;
/// The page's viewport in points, and how many device pixels a point is, as of when the page is made. `resize` changes
/// the viewport later.
@property(nonatomic) CGSize viewport;
@property(nonatomic) double deviceScale;
/// Whether a frame may navigate. Called on the main thread.
@property(nonatomic, copy) BOOL (NS_SWIFT_UI_ACTOR ^mayNavigate)(NSString *url, BOOL mainFrame);
/// Fetches what an allowed request is answered with. `upload` and `type` are the body of a `PUT` the delegate allows,
/// which is only a page that stores pictures; nil otherwise. Called on the main thread.
@property(nonatomic, copy, nullable) void (NS_SWIFT_UI_ACTOR ^load)(NSString *url, NSData *_Nullable upload, NSString *_Nullable type,
                                                                    IFHiddenPageRespond respond);
/// Set instead of `load`, it is called on any thread: an editor's many pictures do not wait for the main thread.
@property(nonatomic, copy, nullable) void (NS_SWIFT_SENDABLE ^loadAnywhere)(NSString *url, NSData *_Nullable upload, NSString *_Nullable type,
                                                                            IFHiddenPageRespond respond);
/// Something was refused: "request", "navigation", "popup", "download", "dialog". Called on any thread.
@property(nonatomic, copy) void (NS_SWIFT_SENDABLE ^refused)(NSString *kind, NSString *url);
/// A request carried a Cookie header, which none of a hidden page's should. Called on CEF's IO thread.
@property(nonatomic, copy) void (NS_SWIFT_SENDABLE ^sentCookie)(NSString *url);
/// The page's document arrived: script can be evaluated in it. Called on the main thread.
@property(nonatomic, copy) void (NS_SWIFT_UI_ACTOR ^committed)(void);
/// The page is of no more use: "crashed" (its renderer ended), "failed" (it did not load) or "closed". Called on the
/// main thread, possibly more than once.
@property(nonatomic, copy) void (NS_SWIFT_UI_ACTOR ^gone)(NSString *kind, NSString *message);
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
        completion:(void (NS_SWIFT_UI_ACTOR ^)(BOOL printed))completion;
/// Loads another document in the page, which the delegate's `mayNavigate` must allow. `committed` is called again
/// once it has arrived.
- (void)load:(NSString *)url;
/// Gives the page's context another `proxy`. A page that refuses it is closed.
- (void)setProxy:(NSDictionary<NSString *, NSString *> *)proxy;
/// Gives the page's viewport another size, in points.
- (void)resize:(CGSize)size;
/// A PNG (or JPEG when `jpegQuality` is in 1…100) of a rectangle of the page, in CSS pixels, at `scale` times the
/// device scale. `completion` is called once, also when the page is closed first. The image is handed over as the
/// DevTools result it arrives in, which `IFHiddenPageImage` reads off the main thread.
- (void)captureX:(double)x
               y:(double)y
           width:(double)width
          height:(double)height
           scale:(double)scale
     jpegQuality:(int)jpegQuality
      completion:(IFHiddenPageResult)completion;
/// Has the page paint only a part of itself, `scale` times the device scale, in a frame of `pixels` device pixels. The part's place is in CSS pixels; its
/// layout stays that of the viewport. `resize` ends it.
- (void)showPartX:(double)x y:(double)y scale:(double)scale pixels:(CGSize)pixels;
/// What the page paints, as BGRA, while somebody wants it. Called on the main thread from within Chromium: the pixels are gone afterwards.
@property(nonatomic, copy, nullable) void (NS_SWIFT_UI_ACTOR ^painted)(const uint8_t *pixels, NSInteger width, NSInteger height);
/// Has the page hand over what it shows once more.
- (void)paintAgain;
/// Closes the page without asking it: the only thing that stops a page that loops.
- (void)close;
/// The names of the cookies in the page's own store, which should be none. For the window checks.
- (void)cookieNames:(void (NS_SWIFT_UI_ACTOR ^)(NSArray<NSString *> *names))completion;
@end

/// The PNG in the result of `captureX:y:width:height:scale:completion:`, or nil. Safe on any thread.
FOUNDATION_EXTERN NSData *_Nullable IFHiddenPageImage(NSData *json);

/// The names of the cookies in the editor's store. For the window checks.
FOUNDATION_EXTERN void IFEditorCookieNames(void (NS_SWIFT_UI_ACTOR ^completion)(NSArray<NSString *> *names));

NS_ASSUME_NONNULL_END
