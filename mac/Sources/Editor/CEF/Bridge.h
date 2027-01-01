#ifndef IMAGEFLOW_MAC_CEF_BRIDGE_H
#define IMAGEFLOW_MAC_CEF_BRIDGE_H

#import <AppKit/AppKit.h>
#include <stdbool.h>
#import "HiddenPage.h"

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// Installs CEF's required NSApplication sendEvent:/CefAppProtocol handling.
/// Call before NSApplication.shared / NSApp is first touched.
void IFPrepareApplication(void);

/// Initializes CEF for the browser process with an external main-thread timer
/// pump and a unique temporary cache directory, with Chromium's sandbox on. Safe
/// to call once; returns nil when CEF is initialized, else why it could not be
/// (a sandbox library that cannot be loaded included: CEF is then not started).
NSString * _Nullable IFStartCEF(void);

// `NS_SWIFT_UI_ACTOR` marks the blocks that are called on the main thread, and `NS_SWIFT_SENDABLE` those that are called on others: the compiler then holds what is written in Swift to it.

/// Whether a frame of the browser may navigate to `url`. Asked on the main thread for every navigation.
typedef BOOL (NS_SWIFT_UI_ACTOR ^IFNavigationRule)(NSString *url, BOOL mainFrame);
/// Whether a page of the browser may load `url`. Called on a thread of Chromium's.
typedef BOOL (NS_SWIFT_SENDABLE ^IFRequestRule)(NSString *url);

/// The navigations, popups and downloads refused so far, the latest hundred as a JSON array of
/// {kind, url, main, editor}. For the window checks.
NSString *IFCEFRefusals(void);

/// What the page of a browser sends the app, and what becomes of that page. Every block is called on the main thread, in
/// the order things happened and never from inside a CEF callback.
@interface IFPageNotices : NSObject
/// A script called `__imageflowToApp(text)`: the text as UTF-8, and how many UTF-16 units it has. `context` names the JavaScript context the call came
/// from, which V8 says and the caller cannot choose. Only the page's own context is given the function, but nothing
/// here checks that no other has it. Who may be listened to is the receiver's to decide (PageChannel.swift).
@property(nonatomic, copy) void (NS_SWIFT_UI_ACTOR ^message)(NSData *text, NSInteger length, int context);
/// The main frame shows a document, which has the function above now.
@property(nonatomic, copy) void (NS_SWIFT_UI_ACTOR ^loaded)(void);
/// A key, a command of the Edit menu or a text input service is about to change what the page has. Called before the page gets it.
@property(nonatomic, copy) void (NS_SWIFT_UI_ACTOR ^input)(void);
/// The page's renderer process ended.
@property(nonatomic, copy) void (NS_SWIFT_UI_ACTOR ^ended)(void);
@end

/// Creates the view of an off-screen CEF browser. The caller keeps the returned
/// view alive while it is on screen. Returns nil if CEF is not initialized or
/// browser creation fails. The browser navigates only where `rule` allows, and
/// opens no popups or downloads.
/// It has a request context of its own (EditorContext.inc), where whatever no page asks for is refused, nothing is connected or looked up ahead of time, and WebRTC
/// goes through the proxy only. `proxy` is the value of Chromium's preference for what no request handler sees, as a socket; nil leaves the system's.
/// `server` answers what the page and its frames load from https://editor and https://render, which are nowhere else: its `load`, `refused` and `sentCookie` are used.
NSView * _Nullable IFCreateBrowser(NSRect frame, const char * _Nullable url, IFNavigationRule rule,
                                   IFRequestRule _Nullable access, NSDictionary<NSString *, NSString *> * _Nullable proxy, IFPageNotices *notices,
                                   IFHiddenPageDelegate * _Nullable server);
/// Another proxy for an open browser.
void IFSetBrowserProxy(NSView *view, NSDictionary<NSString *, NSString *> *proxy);
void IFSetSurfaceActive(NSView *view, bool active);
void IFUpdateSurface(NSView *view, double scale);
/// For a view that is a page by itself, not a sheet on the canvas: the page is laid out at the size the view has on the screen, and gets the wheel and the
/// pinch (as a wheel with Control, as in every browser). Call before the first IFUpdateSurface.
void IFSurfaceFillsWindow(NSView *view);

/// Has the page painted whole, however far the canvas is zoomed in, and nothing presented until the matching
/// IFSurfaceReleaseWhole: for a picture of the sheet. `ready` is called on the main thread, after 3 s at the latest.
void IFSurfaceHoldWhole(NSView *view, void (NS_SWIFT_UI_ACTOR ^ready)(void));
void IFSurfaceReleaseWhole(NSView *view);

/// What an input method has under way stays in the page as it is, and the page hears of it as of typing. Nothing without it.
void IFSurfaceFinishComposing(NSView *view);
/// The page's renderer is gone: whatever was asked of the page or its picture fails now, and not when its time is up.
void IFCEFPageEnded(NSView *view);

/// Closes an open <select> dropdown (or any other popup widget) of an off-screen editor. Safe when none is open.
/// The surface already does this itself on a click elsewhere, a resolution change and window deactivation; call it
/// for anything else that moves the page away from its dropdown, such as a pinch zoom of the canvas.
void IFDismissPopup(NSView *view);

/// Delivers a scroll wheel event to an open popup widget when the pointer is over it, and returns true. Otherwise
/// returns false and the event is the caller's to handle; a wheel elsewhere closes the dropdown first.
bool IFSurfaceHandleWheel(NSView *view, NSEvent *event);

/// UI test hooks (the pointer and popup state as JSON, and a choice in the context menu, which is not modal while
/// IMAGEFLOW_TEST_CONTROL is set). Pass command -1 to cancel the menu. Return nil / false when there is nothing.
NSString * _Nullable IFSurfaceDebugState(NSView *view);
bool IFSurfaceChooseMenuItem(NSView *view, int command);
/// Notes from now on the colors every presented frame has at a point of the layout and in the 8 pixels on either side of it,
/// for IFSurfaceDebugState.
void IFSurfaceWatch(NSView *view, double x, double y);

/// Same as IFSurfaceHandleWheel with a synthetic delta at `point` in the view's own (layout) coordinates.
bool IFSurfaceWheelAt(NSView *view, NSPoint point, double dx, double dy, bool precise, uint32_t modifiers);

/// Closes the single embedded browser hosted by `view` without shutting down
/// CEF or affecting any other embedded browser or app window. Safe to call
/// from any thread.
void IFCloseBrowser(NSView *view);

/// Sends one completed left click in top-left browser coordinates (points).
void IFClickBrowser(NSView *view, int x, int y);

/// Evaluates JavaScript in the main frame of the browser hosted by `view`
/// via the DevTools protocol (Runtime.evaluate with awaitPromise and
/// returnByValue). The completion is called on the main thread. `result` is
/// the string value returned by the expression, or JSON for other values. An
/// error after a minute without an answer.
typedef void (NS_SWIFT_UI_ACTOR ^IFCEFScriptCompletion)(NSString * _Nullable result, NSString * _Nullable error);
void IFCEFEvaluateJavaScript(NSView *view, const char *expression, IFCEFScriptCompletion completion);

/// Hands `text` to `__imageflowChannel.receive` in the JavaScript context `context`, and in no other: a context that is
/// gone is an error. `completion` is called on the main thread, with nil once the page took it.
void IFCEFPostToPage(NSView *view, NSString *text, int context, void (NS_SWIFT_UI_ACTOR ^completion)(NSString * _Nullable error));

/// Puts the page's function into the frames the page has now too. For checks: that a frame can call it must not matter.
void IFCEFInstallPageFunction(NSView *view);

/// Captures a CSS-pixel clip of the browser hosted by `view` as PNG via the
/// DevTools protocol (Page.captureScreenshot). The completion is called on
/// the main thread. Pass an empty rect at the origin and scale 1 to capture
/// the existing viewport without changing its size. An error after 10 s.
typedef void (NS_SWIFT_UI_ACTOR ^IFCEFCaptureCompletion)(NSData * _Nullable png, NSString * _Nullable error);
void IFCEFCapturePNG(NSView *view, double x, double y, double width, double height, double scale, IFCEFCaptureCompletion completion);

/// Closes all embedded browsers, pumps until they are gone, shuts CEF down and
/// removes the temporary cache directory. Call from the main thread.
void IFStopCEF(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END

#endif  // IMAGEFLOW_MAC_CEF_BRIDGE_H
