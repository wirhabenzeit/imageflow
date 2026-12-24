// The sizes of a print format in millimetres (`resolveFormat` of src/format.ts).

public struct Rectangle: Equatable, Sendable {
    public let x: Double, y: Double, width: Double, height: Double
    public var aspectRatio: Double { width / height }
}

/// A sheet is a spread where pages face each other, else one page.
public struct FormatGeometry: Equatable, Sendable {
    /// The page as it is cut.
    public let trimWidth: Double, trimHeight: Double
    /// Of the left page, or of the page of a format without facing pages (`PrintFormat.Measures`).
    public let bleed: Edges<Double>, safe: Edges<Double>
    /// With bleed. The PDF pages are `outputWidth` wide.
    public let pageWidth: Double, sheetWidth: Double, outputWidth: Double, height: Double
    public var pageAspectRatio: Double { pageWidth / height }
    public var sheetAspectRatio: Double { sheetWidth / height }
}

extension PrintFormat {
    /// nil for a format that cannot be printed, which `Template(reported:)` refuses.
    public var geometry: FormatGeometry? {
        measured.flatMap { $0.problem == nil ? $0.geometry : nil }
    }
    /// The sizes, and what is wrong with them.
    var measured: (geometry: FormatGeometry, problem: String?)? {
        guard let measures else { return nil }
        let width = measures.width.millimetres, height = measures.height.millimetres
        let bleed = measures.bleed.map(\.millimetres), safe = measures.safe.map(\.millimetres)
        let pageWidth = width + bleed.left + bleed.right, sheetWidth = hasFacingPages ? (width + bleed.left) * 2 : pageWidth
        let outputWidth = !hasFacingPages || structure.delivery == .pages ? pageWidth : sheetWidth
        let geometry = FormatGeometry(trimWidth: width, trimHeight: height, bleed: bleed, safe: safe,
                                      pageWidth: pageWidth, sheetWidth: sheetWidth, outputWidth: outputWidth, height: height + bleed.top + bleed.bottom)
        var problem = pdfSizeProblem(outputWidth, geometry.height)
        if problem == nil, hasFacingPages, bleed.right > width + bleed.left { problem = "Binding bleed exceeds the facing page." }
        if problem == nil, safe.left + safe.right >= width || safe.top + safe.bottom >= height { problem = "Template safe insets leave no space inside the trim." }
        return (geometry, problem)
    }
}

/// `pdfSizeProblem`
private func pdfSizeProblem(_ width: Double, _ height: Double) -> String? {
    [width, height].allSatisfy { $0 >= 10 && $0 <= 1000 } ? nil : "PDF dimensions must be between 10 and 1000 mm on each edge."
}
