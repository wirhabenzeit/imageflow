// The program of mac/checks/icloud.mjs: loads the bundle of SyncTests, whose tests then have the entitlements of this process, and lets its `ICloudRunner` run them.
//   ImageFlow BUNDLE NAMESPACE COMMAND [ARGUMENTS]
import Foundation
import Security
import XCTest

func stop(_ message: String) -> Never { print("The runner stops: " + message); exit(3) }
func entitlement(_ name: String) -> Any? { SecTaskCreateFromSelf(nil).flatMap { SecTaskCopyValueForEntitlement($0, name as CFString, nil) } }

setlinebuf(stdout)
// Before anything that could make a container. `ICloudRunner` looks at the same once more.
guard entitlement("com.apple.developer.icloud-container-environment") as? String == "Development" else { stop("it is not signed for iCloud's Development environment.") }
// Its bundle ID is that of the real app, so its home must not be.
func resolved(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"], resolved(NSHomeDirectory()) == resolved(home), resolved(home) != resolved(String(cString: getpwuid(getuid()).pointee.pw_dir)) else {
    stop("it has no home of its own.")
}
let given = CommandLine.arguments
guard given.count >= 4, let bundle = Bundle(path: given[1]) else { stop("mac/checks/icloud.mjs starts it.") }
do { try bundle.loadAndReturnError() } catch { stop("\(error)") }
guard let runner = NSClassFromString("ICloudRunner") as? NSObject.Type else { stop("the bundle has no ICloudRunner.") }
runner.perform(NSSelectorFromString("runWithArguments:"), with: Array(given.dropFirst(2)))
