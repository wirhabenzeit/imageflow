#ifndef IMAGEFLOW_SPIKES_CEF_BRIDGE_H
#define IMAGEFLOW_SPIKES_CEF_BRIDGE_H

#import <AppKit/AppKit.h>
#include <stdbool.h>

NS_ASSUME_NONNULL_BEGIN

#ifdef __cplusplus
extern "C" {
#endif

/// Installs CEF's required NSApplication sendEvent:/CefAppProtocol handling.
/// Call before NSApplication.shared / NSApp is first touched.
void IFPrepareApplication(void);

/// Initializes CEF for the browser process with an external main-thread timer
/// pump and a unique temporary cache directory. Safe to call once; returns
/// true when CEF is initialized.
bool IFStartCEF(void);

/// Creates a child NSView container that hosts a windowed CEF browser. The
/// caller keeps the returned view alive while it is on screen. Returns nil if
/// CEF is not initialized or browser creation fails.
NSView * _Nullable IFCreateBrowser(NSRect frame, const char * _Nullable url);

/// Navigates the browser hosted by a view returned from IFCreateBrowser().
void IFNavigate(NSView *view, const char *url);

/// Closes all embedded browsers, pumps until they are gone, shuts CEF down and
/// removes the temporary cache directory. Call from the main thread.
void IFStopCEF(void);

#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END

#endif  // IMAGEFLOW_SPIKES_CEF_BRIDGE_H
