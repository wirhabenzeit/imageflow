import AppKit
import ImageFlowMacViews
import ImageIO
import Observation
import SwiftUI

@MainActor @Observable
final class Pictures {
    private var images: [String: CGImage] = [:]
    subscript(id: String) -> CGImage? { images[id] }
    func set(_ image: CGImage?, for id: String) { images[id] = image }
    func swap(_ id: String) {
        guard let old = images[id], let context = CGContext(data: nil, width: old.width, height: old.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        let half = old.width / 2, size = CGSize(width: old.width, height: old.height)
        for x in [-half, old.width - half] { context.draw(old, in: CGRect(origin: CGPoint(x: x, y: 0), size: size)) }
        images[id] = context.makeImage()
    }
    nonisolated static func read(_ file: URL) async -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 600] as CFDictionary)
    }
}

/// One book, which both lists show and change.
@MainActor @Observable
final class Book {
    private(set) var sheets: [Sheet] = []
    private(set) var log: [String] = []
    @ObservationIgnored private(set) var items: [String: SheetItem] = [:]
    let pictures = Pictures(), list = SheetListModel()
    let appKit = ThumbnailSidebar(frame: .zero)
    private let files: [URL]

    /// `folder`: pictures of the sheets in the order of their names. They are copied, as the app's list writes beside them.
    init(folder: URL?) throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("sidebar-drag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        if let folder {
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "png" {
                try FileManager.default.copyItem(at: file, to: copy.appendingPathComponent(file.lastPathComponent))
            }
        } else { try Self.draw(into: copy) }
        files = try FileManager.default.contentsOfDirectory(at: copy, includingPropertiesForKeys: nil).sorted { $0.lastPathComponent < $1.lastPathComponent }
        list.onMove = { [weak self] from, to in self?.move(from, to, "SwiftUI") }
        list.onSwap = { [weak self] in self?.swap($0, "SwiftUI") }
        appKit.onMove = { [weak self] from, to in self?.move(from, to, "AppKit") }
        appKit.onSwap = { [weak self] in self?.swap($0, "AppKit") }
        appKit.onSelect = { [weak self] index in self.map { $0.list.selection = $0.sheets[index].id; $0.show() } }
        open(times: 1)
    }

    func open(times: Int) {
        let all = (0..<times).flatMap { time in files.map { ("\(time)/" + $0.lastPathComponent, $0) } }
        items = Dictionary(uniqueKeysWithValues: all.map { ($0.0, SheetItem(url: $0.1)) })
        // The first is the cover, which neither moves nor has pages to swap.
        sheets = all.enumerated().map { index, one in
            Sheet(id: one.0, title: index == 0 ? "Cover" : "\(2 * index)–\(2 * index + 1)", aspect: items[one.0]!.aspectRatio, movable: index > 0, swappable: index > 0)
        }
        list.selection = sheets.first?.id
        show()
        Task {
            for (id, file) in all where pictures[id] == nil { pictures.set(await Pictures.read(file), for: id) }
        }
    }
    func move(_ from: Int, _ to: Int, _ who: String) {
        var next = sheets
        next.insert(next.remove(at: from), at: to)
        for index in next.indices.dropFirst() { next[index].title = "\(2 * index)–\(2 * index + 1)" }
        list.selection = next[to].id
        log.append("\(who): sheet \(from + 1) moved to \(to + 1)")
        withAnimation(.snappy(duration: 0.25)) { sheets = next; list.show(next) }
        show()
    }
    func swap(_ index: Int, _ who: String) {
        let id = sheets[index].id
        pictures.swap(id)
        if let item = items[id], let other = SheetItem(swappingPagesOf: item) { items[id] = other }
        log.append("\(who): pages of sheet \(index + 1) swapped")
        show()
    }
    private func show() {
        list.show(sheets)
        appKit.update(items: sheets.compactMap { items[$0.id] }, state: SidebarState(ids: sheets.map(\.id), movable: sheets.map(\.movable), swappable: sheets.map(\.swappable), canUndo: false, canRedo: false,
                                                                                  labels: sheets.map { SidebarSheetLabel(pages: $0.title, name: "") }), selection: list.index(of: list.selection) ?? -1)
    }

    /// 43 numbered sheets, for a Mac without the pictures of a book.
    private static func draw(into folder: URL) throws {
        for number in 0..<43 {
            let size = CGSize(width: number % 7 == 3 ? 500 : 900, height: 450), context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                                                                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            for half in 0...1 {
                context.setFillColor(NSColor(hue: CGFloat(number) / 43, saturation: half == 0 ? 0.35 : 0.7, brightness: 0.9, alpha: 1).cgColor)
                context.fill(CGRect(x: CGFloat(half) * size.width / 2, y: 0, width: size.width / 2, height: size.height))
            }
            try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(String(format: "sheet-%03d.png", number)))
        }
    }
}
