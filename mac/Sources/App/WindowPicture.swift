#if !IMAGEFLOW_RELEASE
import AppKit

/// What the window server shows of a window of this app, for checks. Apps may take that of their own windows without the permission for screen recording,
/// which ScreenCaptureKit asks for in any case. The function is still in macOS, but Swift does not offer it to apps for macOS 15.
enum WindowPicture {
    private typealias Take = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?
    private static let take = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage").map { unsafeBitCast($0, to: Take.self) }

    /// `bounds`: a part of the screen, from its top left; `.null` for the window.
    @MainActor
    static func of(_ window: NSWindow, bounds: CGRect = .null, _ options: CGWindowImageOption) -> CGImage? {
        take?(bounds, CGWindowListOption.optionIncludingWindow.rawValue, CGWindowID(window.windowNumber), options.rawValue)?.takeRetainedValue()
    }
}
#endif
