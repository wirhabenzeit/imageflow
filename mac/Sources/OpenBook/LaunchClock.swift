import Foundation

/// When the steps of the launch were done, in milliseconds since the process began: one line each in the log, for the checks and for whoever asks where the time goes. The steps of the
/// first book only.
public enum LaunchClock {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var noted: Set<String> = []
    private static let began: TimeInterval = {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride, name = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&name, 4, &info, &size, nil, 0) == 0 else { return Date().timeIntervalSince1970 }
        let start = info.kp_proc.p_starttime
        return TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1e6
    }()

    public static func note(_ step: String) {
        let at = Int((Date().timeIntervalSince1970 - began) * 1000), isFirst: Bool = lock.withLock { noted.insert(step).inserted }
        if isFirst { fputs("Launch: \(step) at \(at) ms\n", stderr) }
    }
}
