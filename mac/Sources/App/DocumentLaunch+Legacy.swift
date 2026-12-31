import Foundation
import ImageFlowBook
import ImageFlowBookDocument
import ImageFlowLegacyImport

extension DocumentLaunch {
    /// Where the Mac app keeps the state of a book, with what the Electron app left of it, which the store takes over when it opens the book. All of the app asks here, and nothing below it
    /// knows of that app. When the import goes (ADR 0018), this hands over `BookLocations(books:)`.
    func locations(for folder: URL) -> BookLocations { locations(for: folder, inPlace: LegacyImport.locations(books:userData:)) }
}
