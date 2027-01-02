import CoreGraphics
import Foundation

/// The view that shows an editor's page, as far as the app's rules for it need one. Which engine draws the page, and how its view gets its keys and its place in a window, is the business of
/// whoever makes the view (`EditorEngine` of the Mac app). `PageTransport` is the same of its messages.
@MainActor
public protocol EditorPageView: AnyObject {
    /// An input method has a word under way in the page: it stands as it is, and the page hears of it as of any other typing. Nothing else happens, and nothing at all without such a word.
    func finishComposing()
    /// A PNG of a part of the page, in its own pixels. Ends at some time in every case, also when the page's renderer is gone.
    func picture(of rect: CGRect) async throws -> Data
}
