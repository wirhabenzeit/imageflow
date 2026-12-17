// A control window for stall-probe.mjs: plain AppKit, no web content, that moves a stripe pattern by one step per
// display refresh. If this window misses refreshes too, the cause is outside the app under test.
//
//   swiftc -O -parse-as-library spikes/canvas-bench/Control.swift -o .build/canvas-bench/control
//   control            then `run <seconds>` on stdin; prints `done` when finished
//   control --locked   exits 0 if the screen is locked or the display asleep, 1 otherwise
import AppKit
import QuartzCore

final class Stripes: NSView {
    var offset: CGFloat = 0
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
        NSColor.black.setFill()
        var x = -80 + offset.truncatingRemainder(dividingBy: 80)
        while x < bounds.width {
            NSRect(x: x, y: 0, width: 40, height: bounds.height).fill()
            x += 80
        }
    }
}

final class Target: NSObject {
    let view: Stripes
    var until: CFTimeInterval = 0
    init(_ view: Stripes) { self.view = view }
    @objc func step(_ link: CADisplayLink) {
        guard CACurrentMediaTime() < until else { return }
        view.offset += 2
        view.needsDisplay = true
    }
}

@main
struct Control {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--locked") {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
            let locked = (session["CGSSessionScreenIsLocked"] as? Bool ?? false) || CGDisplayIsAsleep(CGMainDisplayID()) != 0
            exit(locked ? 0 : 1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let screen = NSScreen.screens[0].frame
        let window = NSWindow(contentRect: NSRect(x: 120, y: screen.height - 80 - 840, width: 1100, height: 840),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.level = .floating
        let view = Stripes(frame: window.contentView!.bounds)
        view.autoresizingMask = [.width, .height]
        window.contentView = view
        window.orderFrontRegardless()
        let target = Target(view)
        let link = view.displayLink(target: target, selector: #selector(Target.step(_:)))
        link.add(to: .main, forMode: .common)
        Thread.detachNewThread {
            while let line = readLine() {
                let parts = line.split(separator: " ")
                guard parts.first == "run", let seconds = Double(parts.last ?? "") else { continue }
                DispatchQueue.main.async {
                    target.until = CACurrentMediaTime() + seconds
                    DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.1) { print("done"); fflush(stdout) }
                }
            }
            exit(0)
        }
        print("ready"); fflush(stdout)
        app.run()
    }
}
