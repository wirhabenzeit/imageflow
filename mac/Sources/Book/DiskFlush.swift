import Foundation

/// Whether files are left to the system to write out, which only the unit tests may do: their books are in temporary folders, and waiting for the disk after every
/// file took most of the time of a run. Each flush is still a step that a test can watch or let fail. The full run (`IMAGEFLOW_FULL_TESTS=1`) waits for the disk.
public enum DiskFlush {
    #if DEBUG
    public static let isLeftOut = NSClassFromString("XCTestCase") != nil && ProcessInfo.processInfo.environment["IMAGEFLOW_FULL_TESTS"] != "1"
    #else
    public static let isLeftOut = false
    #endif
}
