// Records what the window server shows of one window, as the user sees it, with ScreenCaptureKit.
//
//   recorder <pid> <out-dir>
//
// Reads commands on stdin, one per line, and answers each on stdout:
//   start <name>  → "started": frames from now on are kept
//   stop          → "stopped <frames>": writes <name>.gray (8-bit luma, one point per pixel, frames back to back) and
//                   <name>.json (size, the window's frame in global top-left points, and each frame's display time)
//
// ScreenCaptureKit only delivers a frame when the window's pixels changed, so frame times are presentation times and
// gaps between them while input is running are frames the app did not produce. Times are mach_absolute_time in
// nanoseconds, the clock Node's process.hrtime and the drivers use.
import AppKit
import CoreMedia
import ScreenCaptureKit

struct Frame: Encodable { let t: UInt64 }
struct Meta: Encodable {
    let width: Int
    let height: Int
    let window: [Double]
    let frames: [Frame]
}

final class Recorder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "recorder")
    let width: Int
    let height: Int
    let windowFrame: CGRect
    var name: String?
    var frames: [Frame] = []
    var pixels = Data()
    let outDir: URL
    var timebase = mach_timebase_info()

    init(window: SCWindow, outDir: URL) {
        self.width = Int(window.frame.width.rounded())
        self.height = Int(window.frame.height.rounded())
        self.windowFrame = window.frame
        self.outDir = outDir
        super.init()
        mach_timebase_info(&timebase)
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, name != nil,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let display = info[.displayTime] as? UInt64,
              let image = CMSampleBufferGetImageBuffer(buffer) else { return }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        // Plane 0 of 420f is luma at the configured size.
        guard let base = CVPixelBufferGetBaseAddressOfPlane(image, 0) else { return }
        let stride = CVPixelBufferGetBytesPerRowOfPlane(image, 0)
        let rows = min(height, CVPixelBufferGetHeightOfPlane(image, 0))
        let columns = min(width, CVPixelBufferGetWidthOfPlane(image, 0))
        var frame = Data(count: width * height)
        frame.withUnsafeMutableBytes { out in
            for row in 0..<rows {
                memcpy(out.baseAddress! + row * width, base + row * stride, columns)
            }
        }
        pixels.append(frame)
        frames.append(Frame(t: display * UInt64(timebase.numer) / UInt64(timebase.denom)))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        print("error \(error.localizedDescription)")
        fflush(stdout)
        exit(1)
    }

    func start(_ name: String) {
        queue.sync {
            frames = []
            pixels = Data()
            self.name = name
        }
    }

    func stop() -> Int {
        queue.sync {
            guard let name else { return 0 }
            self.name = nil
            try! pixels.write(to: outDir.appendingPathComponent(name + ".gray"))
            let meta = Meta(width: width, height: height,
                            window: [windowFrame.minX, windowFrame.minY, windowFrame.width, windowFrame.height], frames: frames)
            try! JSONEncoder().encode(meta).write(to: outDir.appendingPathComponent(name + ".json"))
            let count = frames.count
            frames = []
            pixels = Data()
            return count
        }
    }
}

@main
struct Main {
    static func main() async throws {
        let arguments = CommandLine.arguments
        guard arguments.count == 3, let pid = Int32(arguments[1]) else {
            FileHandle.standardError.write("usage: recorder <pid> <out-dir>\n".data(using: .utf8)!)
            exit(2)
        }
        // ScreenCaptureKit needs this process's window-server connection.
        _ = NSApplication.shared
        // The window server composites nothing behind the lock screen or on a sleeping display, and apps stop drawing.
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        if session?["CGSSessionScreenIsLocked"] as? Bool == true || CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
            print("error the screen is locked or the display is asleep: unlock it and keep it awake while the benchmark runs")
            exit(1)
        }
        let outDir = URL(fileURLWithPath: arguments[2], isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        // The app's largest on-screen window: the document window, not a helper or a hidden capture window. The benchmark
        // floats it above other windows, so any layer.
        guard let window = content.windows
            .filter({ $0.owningApplication?.processID == pid && $0.isOnScreen && $0.frame.width > 400 })
            .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
            print("error no window for pid \(pid)")
            exit(1)
        }
        let recorder = Recorder(window: window, outDir: outDir)
        let configuration = SCStreamConfiguration()
        configuration.width = recorder.width
        configuration.height = recorder.height
        configuration.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
        configuration.queueDepth = 8
        configuration.showsCursor = false
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration, delegate: recorder)
        try stream.addStreamOutput(recorder, type: .screen, sampleHandlerQueue: recorder.queue)
        try await stream.startCapture()
        print("ready \(window.windowID) \(window.frame.minX) \(window.frame.minY) \(window.frame.width) \(window.frame.height)")
        fflush(stdout)
        while let line = readLine() {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            switch parts.first {
            case "start" where parts.count == 2:
                recorder.start(parts[1])
                print("started")
            case "stop":
                print("stopped \(recorder.stop())")
            default:
                print("error unknown command \(line)")
            }
            fflush(stdout)
        }
        try await stream.stopCapture()
    }
}
