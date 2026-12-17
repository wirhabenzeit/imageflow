import AppKit
import WebKit

// WEBKIT_SMOKE only. Mirrors spikes/cef/probe.mjs inside the embedded WKWebView:
// preview-to-live alignment, crop overlay, three photo pans with text sampling,
// and a saved crop. Native NSEvents go to the WKWebView, exercising WebKit's own
// event handling.

struct ProbeFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor private func evaluate(_ web: WKWebView, _ body: String) async throws -> Any? {
    try await web.callAsyncJavaScript(body, contentWorld: .page)
}

@MainActor private func gray(_ image: NSImage, _ width: Int, _ height: Int, crop: CGRect? = nil) -> [UInt8] {
    var rect = NSRect(origin: .zero, size: image.size)
    guard var cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return [] }
    if let crop {
        let w = CGFloat(cg.width), h = CGFloat(cg.height)
        if let part = cg.cropping(to: CGRect(x: crop.minX * w, y: crop.minY * h,
                                             width: crop.width * w, height: crop.height * h).integral) { cg = part }
    }
    var pixels = [UInt8](repeating: 255, count: width * height)
    pixels.withUnsafeMutableBytes { buffer in
        let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    return pixels
}

// Best integer translation of the right-side text block, in snapshot pixels.
@MainActor private func alignment(_ reference: NSImage, _ live: NSImage) -> (dx: Int, dy: Int, width: Int, height: Int) {
    let width = Int(live.size.width * 2), height = Int(live.size.height * 2)
    let a = gray(reference, width, height), b = gray(live, width, height)
    var best = Int.max, result = (0, 0)
    for dy in -6...6 { for dx in -6...6 {
        var error = 0
        var y = Int(Double(height) * 0.34)
        while y < Int(Double(height) * 0.8) {
            var x = Int(Double(width) * 0.57)
            while x < Int(Double(width) * 0.94) {
                error += abs(Int(a[y * width + x]) - Int(b[(y + dy) * width + x + dx]))
                x += 3
            }
            y += 3
        }
        if error < best { best = error; result = (dx, dy) }
    } }
    return (result.0, result.1, width, height)
}

@MainActor private func mouse(_ web: WKWebView, _ type: NSEvent.EventType, _ x: CGFloat, _ y: CGFloat) {
    guard let window = web.window else { return }
    let local = NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y)
    let event = NSEvent.mouseEvent(with: type, location: web.convert(local, to: nil), modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                   context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1)!
    // The test app is usually in the background, where AppKit spends a click on
    // activating the window. Deliver the native event to WebKit directly instead.
    switch type {
    case .leftMouseDown: web.mouseDown(with: event)
    case .leftMouseDragged: web.mouseDragged(with: event)
    case .leftMouseUp: web.mouseUp(with: event)
    default: window.sendEvent(event)
    }
}

@MainActor func probeWebKit(_ view: NSView) async throws {
    guard let web = IFWebKitViewLookup.webView(in: view) else { throw ProbeFailure("No embedded WKWebView") }
    if let timing = try? await evaluate(web, """
        const nav = performance.getEntriesByType('navigation')[0];
        const slow = performance.getEntriesByType('resource').sort((a, b) => b.responseEnd - a.responseEnd).slice(0, 14)
          .map(r => [r.name.replace(/^.*__imageflow\\//, '').slice(0, 70), Math.round(r.startTime), Math.round(r.responseEnd)]);
        const marks = performance.getEntriesByType('mark').map(m => [m.name, Math.round(m.startTime)]);
        return JSON.stringify({ domContentLoaded: Math.round(nav.domContentLoadedEventEnd), load: Math.round(nav.loadEventEnd), now: Math.round(performance.now()), slow, marks });
        """) { fputs("Page timing \(timing ?? "nil")\n", stderr) }
    let fingerprint = "return JSON.stringify((await window.imageflow.currentProject()).value.project)"
    let initial = try await evaluate(web, fingerprint) as? String
    let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    if let reference = NSImage(contentsOf: directory.appendingPathComponent(String(format: "sheet-%03d.png", (Int(ProcessInfo.processInfo.environment["PROBE_SHEET"] ?? "") ?? 3) + 1))) {
        let live = try await webKitSnapshot(view)
        let shift = alignment(reference, live)
        if let dump = ProcessInfo.processInfo.environment["PROBE_DUMP"], let tiff = live.tiffRepresentation {
            try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dump + "/live.png"))
            let state = try? await evaluate(web, "const r=[...document.querySelectorAll('img,iframe,[class*=crop],[class*=photo]')].slice(0,30).map(e=>e.tagName+'.'+e.className+' '+JSON.stringify(e.getBoundingClientRect())); return JSON.stringify({w:innerWidth,h:innerHeight,dpr:devicePixelRatio,hit:document.elementFromPoint(innerWidth*.24,innerHeight*.43)?.outerHTML.slice(0,300),r})")
            fputs("STATE \(state ?? "nil")\n", stderr)
        }
        fputs("Preview to live text alignment {dx: \(shift.dx), dy: \(shift.dy), width: \(shift.width), height: \(shift.height)}\n", stderr)
    }
    _ = try await evaluate(web, "window.__probeLog=[]; for (const t of ['pointerdown','mousedown','pointerup','click']) addEventListener(t, e => __probeLog.push(t+' '+Math.round(e.clientX)+','+Math.round(e.clientY)+' '+(e.target?.className||e.target?.tagName)), true); return 0")
    let size = web.bounds.size
    let x = (size.width * (Double(ProcessInfo.processInfo.environment["PROBE_X"] ?? "") ?? 0.24)).rounded(), y = (size.height * 0.43).rounded()
    let opened = "return !!document.querySelector('.crop-window')"
    var clickStart = ProcessInfo.processInfo.systemUptime
    for _ in 0..<2 {
        clickStart = ProcessInfo.processInfo.systemUptime
        mouse(web, .leftMouseDown, x, y)
        mouse(web, .leftMouseUp, x, y)
        var waited = 0
        while waited < 35, try await evaluate(web, opened) as? Bool != true {
            try await Task.sleep(for: .milliseconds(10)); waited += 1
        }
        if try await evaluate(web, opened) as? Bool == true { break }
    }
    if try await evaluate(web, opened) as? Bool != true {
        var late = -1
        for i in 0..<300 where late < 0 {
            if try await evaluate(web, opened) as? Bool == true { late = i * 10 } else { try await Task.sleep(for: .milliseconds(10)) }
        }
        fputs("Photo opened late: \(late) ms after giving up\n", stderr)
        let log = try? await evaluate(web, "const s=window.__imageflowNativeCanvasLive||{}; return JSON.stringify({log: window.__probeLog, key: document.hasFocus(), hit: document.elementFromPoint(\(x), \(y))?.className, gaveUp: window.__ifRefreshGaveUp, refresh: window.__ifRefreshTimeout, stage: window.__ifStage, stageAtInstall: s.stageAtInstall, measured: s.lastMeasuredSpread, pending: s.pending, editors: [...document.querySelectorAll('.crop-editor,.inline-text-editor,.edit-popover,.element-editor')].map(e=>e.className), selected: document.querySelector('.selected,[aria-selected=true]')?.className})")
        fputs("Probe events \(log ?? "nil") window key=\(web.window?.isKeyWindow ?? false) first=\(String(describing: web.window?.firstResponder))\n", stderr)
        throw ProbeFailure("Photo did not open")
    }
    let openMs = Int((ProcessInfo.processInfo.systemUptime - clickStart) * 1000)
    // The crop loads a larger rendition of the photo for the area beyond the frame.
    let ghostStart = ProcessInfo.processInfo.systemUptime
    for _ in 0..<1000 {
        if try await evaluate(web, "const p = document.querySelector('.crop-ghost'); return !!(p?.complete && p.naturalWidth)") as? Bool == true { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let ghostMs = Int((ProcessInfo.processInfo.systemUptime - ghostStart) * 1000)
    if let dump = ProcessInfo.processInfo.environment["PROBE_DUMP"] {
        try await Task.sleep(for: .milliseconds(300))
        let shot = try await webKitSnapshot(view)
        if let tiff = shot.tiffRepresentation {
            try? NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dump + "/crop.png"))
        }
        let rects = try? await evaluate(web, """
            const r = (e) => { if (!e) return null; const b = e.getBoundingClientRect(); return [b.x, b.y, b.width, b.height].map(v => Math.round(v * 100) / 100); };
            const live = document.querySelector('iframe.canvas-live-frame[data-current]');
            return JSON.stringify({ window: r(document.querySelector('.crop-window')), img: r(document.querySelector('.crop-window img')),
              ghost: r(document.querySelector('.crop-ghost')), natural: [document.querySelector('.crop-ghost')?.naturalWidth, document.querySelector('.crop-ghost')?.naturalHeight],
              frame: r(live), host: r(live?.closest('.canvas-sheet-frame')), viewport: [innerWidth, innerHeight], dpr: devicePixelRatio })
            """) as? String
        fputs("CROP RECTS \(rects ?? "nil")\n", stderr)
    }
    let ghost = try await evaluate(web, "return !!document.querySelector('.crop-ghost')?.checkVisibility({visibilityProperty:true,opacityProperty:true})") as? Bool ?? false
    let overflow = try await evaluate(web, """
        const photo = document.querySelector('.crop-ghost');
        const frame = document.querySelector('.crop-window').getBoundingClientRect();
        const editor = document.querySelector('.crop-editor');
        if (!photo?.naturalWidth || getComputedStyle(editor).clipPath !== 'none') {
          window.__ghost = JSON.stringify({ src: photo?.currentSrc?.slice(-90), complete: photo?.complete, natural: photo?.naturalWidth, clip: getComputedStyle(editor).clipPath });
          return 0;
        }
        return Math.min(innerWidth, photo.getBoundingClientRect().right) - frame.right;
        """) as? Double ?? 0

    // Sample the composited view while panning, like the CEF screencast.
    var counts: [Int] = []
    final class Flag: @unchecked Sendable { var on = true }
    let flag = Flag()
    let sampler = Task { @MainActor in
        while flag.on {
            if let image = try? await webKitSnapshot(view) {
                let pixels = gray(image, 147, 115, crop: CGRect(x: 0.64, y: 0.36, width: 0.28, height: 0.36))
                counts.append(pixels.reduce(0) { $0 + ($1 < 190 ? 1 : 0) })
            }
            try? await Task.sleep(for: .milliseconds(16))
        }
    }
    var dragFrames: [Double] = []
    for dx in [70.0, -90.0, 50.0] {
        mouse(web, .leftMouseDown, x, y)
        for i in 1...8 {
            let before = ProcessInfo.processInfo.systemUptime
            mouse(web, .leftMouseDragged, x + dx * Double(i) / 8, y)
            // Round trip through the page to measure input-to-JS latency.
            _ = try await evaluate(web, "await new Promise(r => requestAnimationFrame(() => r())); return 0")
            dragFrames.append((ProcessInfo.processInfo.systemUptime - before) * 1000)
            try await Task.sleep(for: .milliseconds(22))
        }
        mouse(web, .leftMouseUp, x + dx, y)
        try await Task.sleep(for: .milliseconds(850))
    }
    flag.on = false
    _ = await sampler.value
    let blank = counts.filter { $0 == 0 }.count
    let sorted = dragFrames.sorted()
    let median = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    fputs("Crop probe {\"ghost\":\(ghost),\"overflow\":\(overflow),\"frames\":\(counts.count),\"minInk\":\(counts.min() ?? 0),\"maxInk\":\(counts.max() ?? 0),\"blank\":\(blank),\"cropOpenMs\":\(openMs),\"ghostLoadMs\":\(ghostMs),\"dragFrameMedianMs\":\(Int(median)),\"dragFrameMaxMs\":\(Int(sorted.last ?? 0))}\n", stderr)
    guard try await evaluate(web, fingerprint) as? String != initial else { throw ProbeFailure("Crop was not saved") }
    guard counts.count >= 3 else { throw ProbeFailure("Insufficient snapshots") }
    guard ghost, overflow > 1 else {
        let detail = try? await evaluate(web, "return window.__ghost ?? ''")
        throw ProbeFailure("No visible photo beyond crop \(detail ?? "")")
    }
    guard blank == 0 else { throw ProbeFailure("Text vanished during drag") }
}
