// compile ESBUILD OUT TEMPLATE… : each template folder as OUT/<template hash>.templatebundle, as a Mac's sync would send it to an iPad.
import Foundation
import ImageFlowTemplateCompiler

let arguments = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0).absoluteURL }
let compiler = EsbuildTemplateCompiler(executable: arguments[0])
for folder in arguments.dropFirst(2) {
    let template = try TemplateSnapshot(folder: folder)
    guard let hash = template.templateHash else { fatalError("\(folder.path) has no hash") }
    let bundle = try await compiler.compile(template)
    let file = arguments[1].appendingPathComponent(hash + ".templatebundle")
    guard !FileManager.default.fileExists(atPath: file.path) else { print(folder.path, hash, "same"); continue }
    try FileManager.default.moveItem(at: TemplateBundleCache(folder: arguments[1]).store(bundle, templateHash: hash, compiler: compiler.fingerprint), to: file)
    print(folder.path, hash, bundle.warnings)
}
