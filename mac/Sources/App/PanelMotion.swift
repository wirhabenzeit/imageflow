import AppKit
import QuartzCore

/// How the sidebar, the assets and the Inspector open, close and change their mode: alike, with the time and curve that the system's
/// own Inspector takes. Nothing moves in a window that nobody sees or
/// with Reduce Motion (`AppPorts.isAttended`: a check reads the layout right after a change).
@MainActor
enum PanelMotion {
    static let duration: TimeInterval = 0.25

    /// For a test of the slides themselves: its window lies behind all others.
    static var isForced = false

    static func isOn(in window: NSWindow?) -> Bool {
        isForced || window?.occlusionState.contains(.visible) == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

/// A panel's way from one size to another. Where it goes is asked with every frame: while its edge is dragged that is where the pointer is by then, so the panel
/// arrives there and has nothing left to jump.
@MainActor
final class PanelGlide: NSObject {
    private var link: CADisplayLink?
    /// A display link stands still in a window that is covered or closed, and the panel has to arrive all the same.
    private var deadline: Timer?
    private var start: CFTimeInterval = 0
    private var step: ((CGFloat) -> Void)?
    private var end: (() -> Void)?

    var isRunning: Bool { link != nil }

    /// Takes the place of one on its way, which then does not end. `place` is called with each size and the part of the way that is done, the last time with the target itself, and then `end`.
    func run(in view: NSView, from: CGFloat, to target: @escaping () -> CGFloat, place: @escaping (_ size: CGFloat, _ part: CGFloat) -> Void, end: @escaping () -> Void) {
        stop()
        step = { part in place(from + (target() - from) * part, part) }
        self.end = end
        start = CACurrentMediaTime()
        let link = view.displayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
        let deadline = Timer(timeInterval: 2 * PanelMotion.duration, target: self, selector: #selector(finish), userInfo: nil, repeats: false)
        RunLoop.main.add(deadline, forMode: .common)
        self.deadline = deadline
    }

    /// The panel stays where it is.
    func stop() {
        link?.invalidate()
        deadline?.invalidate()
        (link, deadline, step, end) = (nil, nil, nil, nil)
    }

    @objc private func tick() {
        let time = (CACurrentMediaTime() - start) / PanelMotion.duration
        if time >= 1 { finish() } else { step?(Self.eased(time)) }
    }
    @objc private func finish() {
        let (step, end) = (step, end)
        stop()
        step?(1)
        end?()
    }

    /// Slow at both ends.
    static func eased(_ time: Double) -> CGFloat {
        let time = min(max(time, 0), 1)
        return CGFloat(time * time * (3 - 2 * time))
    }
}
