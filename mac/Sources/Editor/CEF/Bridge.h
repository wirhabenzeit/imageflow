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

/// Whether a frame of the browser may navigate to `url`. Asked on the main thread for every navigation.
typedef BOOL (^IFNavigationRule)(NSString *url, BOOL mainFrame);

/// The navigations, popups and downloads refused so far, the latest hundred as a JSON array of
/// {kind, url, main, editor}. For the window checks.
NSString *IFCEFRefusals(void);

/// Creates a child NSView container that hosts a windowed or off-screen CEF browser. The
/// caller keeps the returned view alive while it is on screen. Returns nil if
/// CEF is not initialized or browser creation fails. The browser navigates only
/// where `rule` allows, and opens no popups or downloads.
NSView * _Nullable IFCreateBrowser(NSRect frame, const char * _Nullable url, bool offscreen, IFNavigationRule rule);
void IFSetSurfaceActive(NSView *view, bool active);
void IFUpdateSurface(NSView *view, double scale);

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

/// Same as IFSurfaceHandleWheel with a synthetic delta at `point` in the view's own (layout) coordinates.
bool IFSurfaceWheelAt(NSView *view, NSPoint point, double dx, double dy, bool precise, uint32_t modifiers);

/// Closes the single embedded browser hosted by `view` without shutting down
/// CEF or affecting any other embedded browser or app window. Safe to call
/// from any thread.
void IFCloseBrowser(NSView *view);

/// Sends one completed left click in top-left browser coordinates (points).
void IFClickBrowser(NSView *view, int x, int y);

/// Navigates the browser hosted by a view returned from IFCreateBrowser().
void IFNavigate(NSView *view, const char *url);

/// Sets an HTTP cookie in CEF's global cookie store. Used to give the
/// standalone render URLs the editor session cookie when previews are
/// snapshotted in the embedded browser. Pumps CEF until the cookie manager
/// confirms (or a short timeout expires). Call from the main thread.
bool IFSetSessionCookie(const char *url, const char *name, const char *value);

/// Deletes the cookie `name` for `url` from the global cookie store, without
/// waiting for CEF to do it. Call from the main thread.
void IFDeleteSessionCookie(const char *url, const char *name);

/// Evaluates JavaScript in the main frame of the browser hosted by `view`
/// via the DevTools protocol (Runtime.evaluate with awaitPromise and
/// returnByValue). The completion is called on the main thread. `result` is
/// the string value returned by the expression, or JSON for other values.
typedef void (^IFCEFScriptCompletion)(NSString * _Nullable result, NSString * _Nullable error);
void IFCEFEvaluateJavaScript(NSView *view, const char *expression, IFCEFScriptCompletion completion);

/// Captures a CSS-pixel clip of the browser hosted by `view` as PNG via the
/// DevTools protocol (Page.captureScreenshot). The completion is called on
/// the main thread. Pass an empty rect at the origin and scale 1 to capture
/// the existing viewport without changing its size.
typedef void (^IFCEFCaptureCompletion)(NSData * _Nullable png, NSString * _Nullable error);
void IFCEFCapturePNG(NSView *view, double x, double y, double width, double height, double scale, IFCEFCaptureCompletion completion);

/// Closes all embedded browsers, pumps until they are gone, shuts CEF down and
/// removes the temporary cache directory. Call from the main thread.
void IFStopCEF(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END

#endif  // IMAGEFLOW_MAC_CEF_BRIDGE_H
