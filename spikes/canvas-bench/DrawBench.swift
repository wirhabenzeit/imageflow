// Offscreen, repeatable CPU draw benchmark for the native AppKit canvas.
//
// Compile this same file with any Canvas.swift implementation, for example the baseline and the optimized one:
//
//   swiftc -O -parse-as-library spikes/canvas-bench/DrawBench.swift .build/baseline/Canvas.swift \
//     -o .build/canvas-bench/draw-bench-baseline
//   swiftc -O -parse-as-library spikes/canvas-bench/DrawBench.swift spikes/native-canvas/Sources/Canvas.swift \
//     -o .build/canvas-bench/draw-bench-optimized
//   .build/canvas-bench/draw-bench-baseline --label baseline
//   .build/canvas-bench/draw-bench-optimized --label optimized
//
// It creates the real CanvasScrollView/document view and SheetImageCache from the linked Canvas.swift, then drives
// real scroll steps and real magnify(by:atWindowPoint:) pinch steps. Each frame is drawn into a reusable CPU bitmap
// (CGContext) with the document view's own draw(_:), without a window, NSApplication run loop, display link, screen
// capture or GPU. The measured value is thread CPU time around document.draw, so it works while the Mac is locked.
//
// Images are real decoded PNGs loaded through SheetImageCache: .build/fixture's captured sheets when present,
// optionally --sheets DIR, or deterministic synthetic 2400x1212 sheets in a temporary directory. Decoding happens
// outside the timed region; every measured frame is checked for cache hits (no placeholders).
//
// Build with `--json PATH` for machine-readable results; `--json -` writes only JSON to stdout.
// Run with --help for all options.

import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO

struct BenchFailure: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

struct Options {
    var scenario = "all"
    var reps = 5
    var frames = 120
    var warmup = 1
    var viewport = CGSize(width: 1100, height: 840)
    var scaleOverride: CGFloat?
    var sheetCount: Int?
    var sheetsPath: String?
    var forceSynthetic = false
    var jsonPath: String?
    var label: String?
    var pngPath: String?
    var noChecksum = false

    static func usage() -> String {
        """
        Usage: draw-bench [options]

        Offscreen CPU draw benchmark for the native canvas (no window, no GUI; safe while locked).

        Options:
          --scenario NAME     all, scroll, pinch (also scroll,pinch)         default: all
          --reps N            measured repetitions per scenario              default: 5
          --frames N          frames per pass (>= 8)                         default: 120
          --warmup N          untimed warm-up passes per repetition          default: 1
          --viewport WxH      viewport in points                            default: 1100x840
          --scale N           bitmap scale override (draw bucket still uses screen scale)
          --sheets DIR        directory of PNG sheets to decode              default: .build/fixture if present
          --sheet-count N     use at most N sheets
          --synthetic         ignore .build/fixture and generate deterministic 2400x1212 PNGs
          --label NAME        label recorded in output/JSON
          --json PATH         write JSON results to PATH ('-' prints only JSON to stdout)
          --png PATH          write the last measured bitmap as a PNG for visual inspection
          --no-checksum       skip the final bitmap checksum
        """
    }

    static func parse(_ args: [String]) throws -> Options {
        var options = Options()
        var iterator = args.dropFirst().makeIterator()
        func value(_ flag: String, _ next: () -> String?) throws -> String {
            guard let value = next() else { throw BenchFailure("missing value for \(flag)") }
            return value
        }
        while let arg = iterator.next() {
            switch arg {
            case "-h", "--help":
                print(usage())
                exit(0)
            case "--scenario":
                let value = try value(arg) { iterator.next() }.lowercased()
                let names = value.split(separator: ",").map(String.init)
                guard !names.isEmpty, names.allSatisfy({ ["all", "scroll", "pinch"].contains($0) }) else {
                    throw BenchFailure("unknown scenario '\(value)' (expected all, scroll or pinch)")
                }
                options.scenario = value
            case "--reps":
                let value = try value(arg) { iterator.next() }
                guard let n = Int(value), n >= 1, n <= 1000 else { throw BenchFailure("--reps expects 1...1000") }
                options.reps = n
            case "--frames":
                let value = try value(arg) { iterator.next() }
                guard let n = Int(value), n >= 8, n <= 100000 else { throw BenchFailure("--frames expects 8...100000") }
                options.frames = n
            case "--warmup":
                let value = try value(arg) { iterator.next() }
                guard let n = Int(value), n >= 0, n <= 100 else { throw BenchFailure("--warmup expects 0...100") }
                options.warmup = n
            case "--viewport":
                let value = try value(arg) { iterator.next() }
                let parts = value.lowercased().split(separator: "x")
                guard parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]),
                      w >= 200, h >= 200, w <= 8000, h <= 8000 else {
                    throw BenchFailure("--viewport expects WxH, e.g. 1100x840")
                }
                options.viewport = CGSize(width: w, height: h)
            case "--scale":
                let value = try value(arg) { iterator.next() }
                guard let s = Double(value), s >= 0.5, s <= 4 else { throw BenchFailure("--scale expects 0.5...4") }
                options.scaleOverride = CGFloat(s)
            case "--sheets":
                options.sheetsPath = try value(arg) { iterator.next() }
            case "--sheet-count":
                let value = try value(arg) { iterator.next() }
                guard let n = Int(value), n >= 2, n <= 10000 else { throw BenchFailure("--sheet-count expects 2...10000") }
                options.sheetCount = n
            case "--synthetic":
                options.forceSynthetic = true
            case "--label":
                options.label = try value(arg) { iterator.next() }
            case "--json":
                options.jsonPath = try value(arg) { iterator.next() }
            case "--png":
                options.pngPath = try value(arg) { iterator.next() }
            case "--no-checksum":
                options.noChecksum = true
            default:
                throw BenchFailure("unknown argument '\(arg)' (try --help)")
            }
        }
        return options
    }
}

enum ScenarioKind: String, CaseIterable {
    case scroll
    case pinch
}

// MARK: - Images

func pngURLs(in directory: URL) -> [URL] {
    let keys: [URLResourceKey] = [.isRegularFileKey]
    let urls = (try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
    )) ?? []
    return urls.filter { $0.pathExtension.lowercased() == "png" }
        .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
}

private struct DeterministicRandom {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// Fallback sheets when no captured fixture exists: real PNG files at the same 2400x1212 size as the starter
/// previews, filled with gradients, photo-like blobs and fine detail so filtering/rasterization is representative.
func generateSyntheticSheets(directory: URL, count: Int, width: Int, height: Int) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    for index in 0..<count {
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { throw BenchFailure("could not create synthetic image context") }

        var random = DeterministicRandom(state: 0x9e3779b97f4a7c15 &+ UInt64(index) &* 0x100000001b3)
        let hue = (Double(index) * 0.173 + 0.08).truncatingRemainder(dividingBy: 1)
        let top = NSColor(calibratedHue: hue, saturation: 0.55, brightness: 0.92, alpha: 1).cgColor
        let bottom = NSColor(calibratedHue: (hue + 0.42).truncatingRemainder(dividingBy: 1),
                             saturation: 0.45, brightness: 0.35, alpha: 1).cgColor
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: [top, bottom] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: CGFloat(height)),
                                       end: CGPoint(x: CGFloat(width), y: 0), options: [])
        }

        // Large overlapping shapes, a horizon-like band and many small details.
        for _ in 0..<70 {
            let x = CGFloat(random.unit()) * CGFloat(width)
            let y = CGFloat(random.unit()) * CGFloat(height)
            let rx = 40 + CGFloat(random.unit()) * 360
            let ry = 25 + CGFloat(random.unit()) * 220
            let alpha = 0.04 + CGFloat(random.unit()) * 0.16
            context.setFillColor(red: CGFloat(random.unit()), green: CGFloat(random.unit()),
                                 blue: CGFloat(random.unit()), alpha: alpha)
            context.fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
        }
        for band in 0..<14 {
            let y = CGFloat(band) * CGFloat(height) / 14
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 0.035)
            context.fill(CGRect(x: 40, y: y + 6, width: CGFloat(width - 80), height: 2 + CGFloat(band % 4)))
        }
        for _ in 0..<1200 {
            let x = CGFloat(random.unit()) * CGFloat(width)
            let y = CGFloat(random.unit()) * CGFloat(height)
            let size = 1 + CGFloat(random.unit()) * 5
            let value = CGFloat(random.unit())
            context.setFillColor(red: value, green: value, blue: value, alpha: 0.25)
            context.fill(CGRect(x: x, y: y, width: size, height: size))
        }

        guard let image = context.makeImage() else { throw BenchFailure("could not create synthetic CGImage") }
        let url = directory.appendingPathComponent(String(format: "sheet-%03d.png", index + 1))
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw BenchFailure("could not create PNG destination at \(url.path)")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw BenchFailure("could not write synthetic PNG at \(url.path)")
        }
    }
}

struct LoadedSheets {
    let items: [SheetItem]
    let description: String
    let temporaryDirectory: URL?
}

func loadSheets(options: Options) throws -> LoadedSheets {
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    var directory: URL?
    var temporary: URL?

    if !options.forceSynthetic {
        if let explicit = options.sheetsPath {
            let url = URL(fileURLWithPath: explicit, isDirectory: true)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw BenchFailure("sheets directory does not exist: \(url.path)")
            }
            directory = url
        } else {
            let candidate = cwd.appendingPathComponent(".build/fixture", isDirectory: true)
            if pngURLs(in: candidate).count >= 2 { directory = candidate }
        }
    }

    if directory == nil {
        let count = options.sheetCount ?? 10
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("imageflow-draw-bench-\(getpid())-\(UUID().uuidString)", isDirectory: true)
        try generateSyntheticSheets(directory: temp, count: count, width: 2400, height: 1212)
        directory = temp
        temporary = temp
    }

    guard let directory else { throw BenchFailure("no sheet directory") }
    var urls = pngURLs(in: directory)
    guard urls.count >= 2 else {
        throw BenchFailure("need at least 2 PNG sheets in \(directory.path), found \(urls.count)")
    }
    if let limit = options.sheetCount { urls = Array(urls.prefix(limit)) }
    let items = urls.map { SheetItem(url: $0) }
    guard items.allSatisfy({ $0.isReadable }) else {
        throw BenchFailure("not all sheets in \(directory.path) could be read as images")
    }
    let description = temporary != nil ? "synthetic \(items.count) PNGs in \(directory.path)" : directory.path
    return LoadedSheets(items: items, description: description, temporaryDirectory: temporary)
}

// MARK: - Offscreen CPU bitmap

final class OffscreenBitmap {
    let pointSize: CGSize
    let scale: CGFloat
    let pixelWidth: Int
    let pixelHeight: Int
    let context: CGContext
    let graphicsContext: NSGraphicsContext

    init(pointSize: CGSize, scale: CGFloat) throws {
        self.pointSize = pointSize
        self.scale = scale
        self.pixelWidth = max(1, Int((pointSize.width * scale).rounded()))
        self.pixelHeight = max(1, Int((pointSize.height * scale).rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8,
            bytesPerRow: pixelWidth * 4, space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw BenchFailure("could not create \(pixelWidth)x\(pixelHeight) offscreen bitmap")
        }
        self.context = context
        self.graphicsContext = NSGraphicsContext(cgContext: context, flipped: true)
    }

    /// Clears the bitmap, applies the view's flipped document-to-bitmap transform and makes this the current
    /// NSGraphicsContext. Everything here is outside the timed draw.
    func beginFrame(documentOrigin: CGPoint) {
        context.saveGState()
        context.concatenate(context.ctm.inverted())
        context.clear(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.translateBy(x: 0, y: CGFloat(pixelHeight))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -documentOrigin.x, y: -documentOrigin.y)
        NSGraphicsContext.current = graphicsContext
    }

    func endFrame() {
        context.restoreGState()
    }

    func checksum() -> String {
        guard let raw = context.data else { return "" }
        let words = pixelWidth * pixelHeight * 4 / MemoryLayout<UInt64>.size
        let pointer = raw.assumingMemoryBound(to: UInt64.self)
        var hash: UInt64 = 14695981039346656037
        for index in 0..<words {
            hash = (hash ^ pointer[index]) &* 1099511628211
        }
        return String(format: "%016llx", hash)
    }

    func writePNG(to path: String) throws {
        guard let image = context.makeImage() else { throw BenchFailure("could not snapshot offscreen bitmap") }
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw BenchFailure("could not create PNG destination at \(url.path)")
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw BenchFailure("could not write PNG at \(url.path)")
        }
    }
}

// MARK: - Timing

@inline(__always)
func threadCPUSeconds() -> Double {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000
}

@inline(__always)
func wallSeconds() -> Double {
    Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000
}

// MARK: - Canvas setup and cache warming

func visibleSheetIndices(in view: CanvasScrollView) -> [Int] {
    let document = view.document
    let visible = document.visibleRect
    var indices: [Int] = []
    for (index, frame) in document.sheetFrames.enumerated()
        where index < document.sheets.count && frame.intersects(visible) {
        indices.append(index)
    }
    return indices
}

/// The document view's draw prefetches the visible sheets and one neighbour on each side. Wait for those exact
/// buckets to be decoded and stored in SheetImageCache before the timed draw, so a measured frame is a cache-hit
/// draw over realistic CGImages rather than a placeholder or a decode.
@MainActor
func prewarmVisibleImages(in view: CanvasScrollView, drawScale: CGFloat, cache: SheetImageCache) throws {
    let document = view.document
    let frames = document.sheetFrames
    guard !frames.isEmpty else { return }
    let visible = document.visibleRect
    var visibleIndices: [Int] = []
    for (index, frame) in frames.enumerated() where index < document.sheets.count {
        // A 4 pt margin covers the selection highlight frame, which optimized drawing includes in its visible set.
        if frame.insetBy(dx: -4, dy: -4).intersects(visible) { visibleIndices.append(index) }
    }
    guard let first = visibleIndices.first, let last = visibleIndices.last else { return }
    let lower = max(0, first - 1)
    let upper = min(document.sheets.count - 1, last + 1)
    guard lower <= upper else { return }
    let keep = Array(lower...upper)
    var keepIDs = Set<UUID>()
    for index in keep where index < document.sheets.count { keepIDs.insert(document.sheets[index].id) }
    cache.retain(itemIDs: keepIDs)

    let pixelScale = drawScale * view.magnification
    for index in keep where index < document.sheets.count && index < frames.count {
        let frame = frames[index]
        guard frame.width > 0 else { continue }
        let bucket = SheetImageCache.bucket(forPixelWidth: frame.width * pixelScale)
        let item = document.sheets[index]
        let key = SheetImageCache.Key(itemID: item.id, bucket: bucket)
        if cache.image(for: key) != nil { continue }

        var completed = false
        let started = wallSeconds()
        let returned = cache.request(item: item, bucket: bucket) { completed = true }
        if returned != nil || cache.image(for: key) != nil { continue }
        while !completed && wallSeconds() - started < 15 {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.002))
        }
        if cache.image(for: key) == nil {
            throw BenchFailure("timed out decoding sheet \(index) bucket \(bucket) from \(item.url.path)")
        }
    }
}

func makeScrollView(viewport: CGSize, sheets: [SheetItem], selection: Int) -> CanvasScrollView {
    let view = CanvasScrollView(frame: NSRect(origin: .zero, size: viewport))
    view.document.sheets = sheets
    view.document.selection = min(max(selection, 0), max(sheets.count - 1, 0))
    view.updateDocumentLayout(preservingViewport: false)
    return view
}

func scrollDocument(toY y: CGFloat, view: CanvasScrollView, viewport: CGSize) {
    let clip = view.contentView
    let proposed = CGRect(x: 0, y: y, width: viewport.width, height: viewport.height)
    let constrained = clip.constrainBoundsRect(proposed)
    clip.scroll(to: constrained.origin)
    view.reflectScrolledClipView(clip)
}

func resetScene(_ view: CanvasScrollView, scenario: ScenarioKind, viewport: CGSize, anchorSheet: Int) {
    view.magnification = 1.0
    view.updateDocumentLayout(preservingViewport: false)
    let document = view.document
    switch scenario {
    case .scroll:
        scrollDocument(toY: 0, view: view, viewport: viewport)
    case .pinch:
        if document.sheetFrames.indices.contains(anchorSheet) {
            let frame = document.sheetFrames[anchorSheet]
            scrollDocument(toY: frame.midY - viewport.height / 2, view: view, viewport: viewport)
        } else {
            scrollDocument(toY: 0, view: view, viewport: viewport)
        }
    }
}

/// Pinch schedule over the pass: 1x -> 2x, 2x -> 1x, 1x -> 0.5x, 0.5x -> 1x, with geometric steps.
func pinchTargets(frames: Int) -> [Double] {
    let states: [Double] = [1, 2, 1, 0.5, 1]
    let baseLength = frames / 4
    var targets: [Double] = []
    targets.reserveCapacity(frames)
    for segment in 0..<4 {
        let length = segment == 3 ? frames - baseLength * 3 : baseLength
        guard length > 0 else { continue }
        let start = states[segment]
        let end = states[segment + 1]
        for local in 0..<length {
            let t = Double(local + 1) / Double(length)
            targets.append(start * pow(end / start, t))
        }
    }
    return targets
}

func scrollProgress(frames: Int) -> [Double] {
    (0..<frames).map { index in
        let t = frames > 1 ? Double(index) / Double(frames - 1) : 0
        return 1 - abs(2 * t - 1)
    }
}

// MARK: - Results

struct ScenarioResult: Codable {
    let scenario: String
    let frames: Int
    let reps: Int
    let meanMs: Double
    let medianMs: Double
    let p90Ms: Double
    let p95Ms: Double
    let maxMs: Double
    let totalCPUms: Double
    let meanWallMs: Double
    let medianWallMs: Double
    let repMediansMs: [Double]
    let placeholderFrames: Int
    let checksum: String
}

struct BenchReport: Codable {
    let label: String
    let sheets: String
    let sheetCount: Int
    let viewport: String
    let bitmapScale: Double
    let drawBucketScale: Double
    let bitmapPixels: String
    let frames: Int
    let warmup: Int
    let reps: Int
    let scenarios: [ScenarioResult]
}

func median(_ sorted: [Double]) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let mid = sorted.count / 2
    return sorted.count % 2 == 1 ? sorted[mid] : (sorted[mid - 1] + sorted[mid]) / 2
}

func percentile(_ sorted: [Double], _ fraction: Double) -> Double {
    guard !sorted.isEmpty else { return 0 }
    let position = min(max(Int(ceil(fraction * Double(sorted.count))) - 1, 0), sorted.count - 1)
    return sorted[position]
}

@MainActor
func measureScenario(
    _ scenario: ScenarioKind,
    options: Options,
    sheets: [SheetItem],
    drawScale: CGFloat,
    bitmap: OffscreenBitmap,
    progress: (String) -> Void
) throws -> ScenarioResult {
    let viewport = options.viewport
    let frames = options.frames
    let anchorSheet = min(3, sheets.count - 1)
    let pinchPoint = CGPoint(x: viewport.width * 0.38, y: viewport.height * 0.42)
    let pinchSchedule = pinchTargets(frames: frames)
    let scrollSchedule = scrollProgress(frames: frames)

    var cpuMilliseconds: [Double] = []
    cpuMilliseconds.reserveCapacity(frames * options.reps)
    var wallMilliseconds: [Double] = []
    wallMilliseconds.reserveCapacity(frames * options.reps)
    var repMedians: [Double] = []
    var placeholderFrames = 0
    var checksum = ""

    func applyStep(frame: Int, view: CanvasScrollView) {
        switch scenario {
        case .scroll:
            let maxY = max(view.document.frame.height - viewport.height, 0)
            scrollDocument(toY: maxY * CGFloat(scrollSchedule[frame]), view: view, viewport: viewport)
        case .pinch:
            let target = pinchSchedule[frame]
            let current = Double(view.magnification)
            let factor = target / max(current, 0.0001)
            view.magnify(by: CGFloat(factor - 1), atWindowPoint: pinchPoint)
        }
    }

    func drawOnce(view: CanvasScrollView) {
        let dirty = view.document.visibleRect
        bitmap.beginFrame(documentOrigin: dirty.origin)
        view.document.draw(dirty)
        bitmap.endFrame()
    }

    for rep in 0..<options.reps {
        let view = makeScrollView(viewport: viewport, sheets: sheets, selection: anchorSheet)
        resetScene(view, scenario: scenario, viewport: viewport, anchorSheet: anchorSheet)

        for _ in 0..<options.warmup {
            for frame in 0..<frames {
                applyStep(frame: frame, view: view)
                try prewarmVisibleImages(in: view, drawScale: drawScale, cache: .shared)
                drawOnce(view: view)
            }
            resetScene(view, scenario: scenario, viewport: viewport, anchorSheet: anchorSheet)
        }

        var repCPU: [Double] = []
        repCPU.reserveCapacity(frames)
        for frame in 0..<frames {
            applyStep(frame: frame, view: view)
            try prewarmVisibleImages(in: view, drawScale: drawScale, cache: .shared)
            if scenario == .pinch {
                // Cache warming can pump the main run loop long enough for an optimized canvas's settle timer to
                // fire. Re-arm its interactive-pinch state identically to the magnify step that just happened,
                // so the timed draw represents the gesture frame rather than the pause after a slow prewarm.
                view.document.magnificationDidChange()
            }
            let dirty = view.document.visibleRect

            bitmap.beginFrame(documentOrigin: dirty.origin)
            let cpuStart = threadCPUSeconds()
            let wallStart = wallSeconds()
            view.document.draw(dirty)
            let wallEnd = wallSeconds()
            let cpuEnd = threadCPUSeconds()
            bitmap.endFrame()

            let cpuMs = (cpuEnd - cpuStart) * 1000
            let wallMs = (wallEnd - wallStart) * 1000
            cpuMilliseconds.append(cpuMs)
            wallMilliseconds.append(wallMs)
            repCPU.append(cpuMs)

            let visiblePlaceholders = visibleSheetIndices(in: view).reduce(into: 0) { count, index in
                if view.document.placeholders.contains(index) { count += 1 }
            }
            if visiblePlaceholders > 0 { placeholderFrames += 1 }

            if !options.noChecksum, rep == options.reps - 1, frame == frames - 1 {
                checksum = bitmap.checksum()
            }
            if let pngPath = options.pngPath, rep == options.reps - 1, frame == frames - 1 {
                try bitmap.writePNG(to: pngPath)
            }
        }
        let repMedian = median(repCPU.sorted())
        repMedians.append(repMedian)
        progress(String(format: "  %@ rep %d/%d: median %.3f ms/frame, mean %.3f ms/frame",
                        scenario.rawValue, rep + 1, options.reps, repMedian,
                        repCPU.reduce(0, +) / Double(repCPU.count)))
    }

    let sortedCPU = cpuMilliseconds.sorted()
    let sortedWall = wallMilliseconds.sorted()
    return ScenarioResult(
        scenario: scenario.rawValue,
        frames: frames,
        reps: options.reps,
        meanMs: cpuMilliseconds.reduce(0, +) / Double(cpuMilliseconds.count),
        medianMs: median(sortedCPU),
        p90Ms: percentile(sortedCPU, 0.90),
        p95Ms: percentile(sortedCPU, 0.95),
        maxMs: sortedCPU.last ?? 0,
        totalCPUms: cpuMilliseconds.reduce(0, +),
        meanWallMs: wallMilliseconds.reduce(0, +) / Double(wallMilliseconds.count),
        medianWallMs: median(sortedWall),
        repMediansMs: repMedians,
        placeholderFrames: placeholderFrames,
        checksum: checksum
    )
}

@MainActor
func runBenchmark() throws {
    let options = try Options.parse(CommandLine.arguments)

    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)

    let loaded = try loadSheets(options: options)
    defer {
        if let temporary = loaded.temporaryDirectory {
            try? FileManager.default.removeItem(at: temporary)
        }
    }

    let effectiveDrawScale: CGFloat = NSScreen.main?.backingScaleFactor ?? 2
    let bitmapScale = options.scaleOverride ?? effectiveDrawScale
    let bitmap = try OffscreenBitmap(pointSize: options.viewport, scale: bitmapScale)

    let selected: [ScenarioKind]
    let requested = options.scenario.split(separator: ",").map(String.init)
    if requested.contains("all") {
        selected = [.scroll, .pinch]
    } else {
        selected = ScenarioKind.allCases.filter { requested.contains($0.rawValue) }
    }
    guard !selected.isEmpty else { throw BenchFailure("no scenarios selected") }

    let label = options.label ?? "canvas"
    let jsonToStdout = options.jsonPath == "-"
    func progress(_ line: String) {
        if !jsonToStdout {
            print(line)
            fflush(stdout)
        }
    }

    progress("DrawBench \(label) (offscreen CPU bitmap, no window)")
    progress("  sheets: \(loaded.items.count) from \(loaded.description)")
    progress("  viewport: \(Int(options.viewport.width))x\(Int(options.viewport.height)) pt, " +
             "bitmap \(bitmap.pixelWidth)x\(bitmap.pixelHeight) px at \(bitmapScale)x, " +
             "cache bucket scale \(effectiveDrawScale)x")
    progress("  frames: \(options.frames), warmup passes: \(options.warmup), reps: \(options.reps)")

    var results: [ScenarioResult] = []
    for scenario in selected {
        let result = try measureScenario(scenario, options: options, sheets: loaded.items,
                                         drawScale: effectiveDrawScale, bitmap: bitmap, progress: progress)
        results.append(result)
    }

    let report = BenchReport(
        label: label,
        sheets: loaded.description,
        sheetCount: loaded.items.count,
        viewport: "\(Int(options.viewport.width))x\(Int(options.viewport.height))",
        bitmapScale: Double(bitmapScale),
        drawBucketScale: Double(effectiveDrawScale),
        bitmapPixels: "\(bitmap.pixelWidth)x\(bitmap.pixelHeight)",
        frames: options.frames,
        warmup: options.warmup,
        reps: options.reps,
        scenarios: results
    )

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let jsonData = try encoder.encode(report)
    if let path = options.jsonPath {
        if path == "-" {
            FileHandle.standardOutput.write(jsonData)
            FileHandle.standardOutput.write(Data([0x0a]))
        } else {
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try jsonData.write(to: url)
        }
    }

    if !jsonToStdout {
        progress("")
        progress("CPU draw time per frame (ms), measured around document.draw into the offscreen bitmap:")
        let header = ["scenario", "frames", "median", "mean", "p90", "p95", "max", "total_s", "misses"]
        let widths = [9, 8, 9, 9, 9, 9, 9, 9, 8]
        func row(_ columns: [String]) -> String {
            zip(columns, widths).map { value, width in
                let pad = max(0, width - value.count)
                return String(repeating: " ", count: pad) + value
            }.joined(separator: " ")
        }
        progress("  " + row(header))
        for result in results {
            progress("  " + row([
                result.scenario, "\(result.frames * result.reps)",
                String(format: "%.3f", result.medianMs), String(format: "%.3f", result.meanMs),
                String(format: "%.3f", result.p90Ms), String(format: "%.3f", result.p95Ms),
                String(format: "%.3f", result.maxMs), String(format: "%.3f", result.totalCPUms / 1000),
                "\(result.placeholderFrames)"
            ]))
        }
        progress("  median wall time: " + results.map {
            String(format: "%@ %.3f ms", $0.scenario, $0.medianWallMs)
        }.joined(separator: ", "))
        if !options.noChecksum {
            progress("  final bitmap checksum: " + results.map { "\($0.scenario)=\($0.checksum)" }.joined(separator: ", "))
        }
        if let path = options.jsonPath, path != "-" { progress("  JSON: \(path)") }
    }
}

@main
struct DrawBench {
    @MainActor
    static func main() {
        do {
            try runBenchmark()
        } catch {
            fputs("draw-bench: \(error)\n", stderr)
            exit(1)
        }
    }
}
