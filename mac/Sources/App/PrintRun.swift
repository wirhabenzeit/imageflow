import AppKit
import PDFKit

/// A print operation until AppKit says how it ended. It keeps itself until then, as AppKit does not keep whom it tells.
@MainActor
final class PrintRun: NSObject {
    private let ended: @MainActor (AppPorts.Printed) -> Void
    private var own: PrintRun?

    init(_ ended: @escaping @MainActor (AppPorts.Printed) -> Void) { self.ended = ended }

    /// Each page whole on the paper, turned as the paper lies: a proof has A4 pages, and the printer margins that it cannot print on.
    static func operation(for asked: AppPorts.Printing) -> NSPrintOperation? {
        // Not the settings that all printing of the app has in common: what is chosen for this one is for this one.
        guard let info = NSPrintInfo.shared.copy() as? NSPrintInfo else { return nil }
        (info.isHorizontallyCentered, info.isVerticallyCentered) = (true, true)
        guard let operation = asked.document.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else { return nil }
        operation.jobTitle = asked.title
        operation.printPanel.options.formUnion([.showsCopies, .showsPageRange, .showsPaperSize, .showsOrientation, .showsScaling, .showsPreview])
        return operation
    }

    func start(_ operation: NSPrintOperation, on window: NSWindow) {
        own = self
        operation.runModal(for: window, delegate: self, didRun: #selector(didRun(_:success:contextInfo:)), contextInfo: nil)
    }
    @objc private func didRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        own = nil
        // AppKit says of both that there was no success.
        ended(success ? .printed : operation.printInfo.jobDisposition == .cancel ? .cancelled : .failed)
    }
}
