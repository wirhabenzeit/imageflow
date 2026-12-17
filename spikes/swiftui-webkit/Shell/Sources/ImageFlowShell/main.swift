import AppKit
import SwiftUI
import WebKit

// ImageFlowShell <dump folder> [--repo <repository>] [--export <out.pdf>] [--cover]
//
// Without --export: a window showing the book as the export frame lays it out, with Export buttons.
// With --export: no window; exports and prints the post-processor's report, for scripted runs.
struct Options {
    var dump: URL
    var repo = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    var export: URL?
    var surface = Surface.interior

    static func parse() -> Options {
        var args = Array(CommandLine.arguments.dropFirst())
        func usage() -> Never {
            FileHandle.standardError.write("Usage: ImageFlowShell <dump folder> [--repo <repository>] [--export <out.pdf>] [--cover]\n".data(using: .utf8)!)
            exit(2)
        }
        guard let first = args.first, !first.hasPrefix("--") else { usage() }
        args.removeFirst()
        var options = Options(dump: URL(fileURLWithPath: first).standardizedFileURL)
        while let arg = args.first {
            args.removeFirst()
            switch arg {
            case "--repo": guard let v = args.first else { usage() }; options.repo = URL(fileURLWithPath: v); args.removeFirst()
            case "--export": guard let v = args.first else { usage() }; options.export = URL(fileURLWithPath: v).standardizedFileURL; args.removeFirst()
            case "--cover": options.surface = .cover
            default: usage()
            }
        }
        return options
    }
}

let options = Options.parse()
let server: BookServer
do {
    server = try BookServer(dump: options.dump, dist: options.repo.appendingPathComponent("dist"))
} catch {
    FileHandle.standardError.write("Cannot read the dumped book: \(error)\n".data(using: .utf8)!)
    exit(1)
}

if let output = options.export {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        let exporter = Exporter(server: server, repo: options.repo) { FileHandle.standardError.write(($0 + "\n").data(using: .utf8)!) }
        do {
            print(try await exporter.export(options.surface, to: output))
            exit(0)
        } catch {
            FileHandle.standardError.write("Export failed: \(error)\n".data(using: .utf8)!)
            exit(1)
        }
    }
    app.run()
} else {
    ShellApp.main()
}
