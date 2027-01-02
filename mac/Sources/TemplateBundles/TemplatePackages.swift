import Foundation

/// Makes the saved bundle of the packages a template imports (`template/vendor/`, docs/decisions/0006-template-capabilities.md) anew from packages that are installed.
/// Only when somebody asks: a book is always drawn from the bundle it has, and needs none of this. On the Mac `InstalledTemplatePackages` does it. A platform without a compiler has none.
public protocol TemplatePackages: Sendable {
    /// `template` is the folder `template/` of a book, which is only read. `chosen` is where its packages are installed; nil: where the app says they are to be. Throws
    /// `TemplatePackagesFailure`, or `TemplateCompileError` for a template whose imports cannot be read.
    func build(for template: URL, installedIn chosen: URL?) async throws -> PackageBuild
}

/// What a rebuild puts into `template/`.
public struct PackageBuild: Equatable, Sendable {
    /// Everything `vendor/` is to hold, by path in it. Empty for a template without packages, which has no such folder.
    public var vendor: [String: Data]
    /// New contents of `package-lock.json` and `tsconfig.json`; nil for one that stays as it is.
    public var lockfile, editorConfiguration: Data?
    /// Package names and versions in the bundle; linked `file:` folders are not among them.
    public var packages: [String: String]
    /// The imports the bundle provides.
    public var imports: [String]
    /// Imports without type declarations.
    public var untyped: [String]
    /// What the rebuild did not write into the book beside the bundle, in sentences (`AuthoringSDK.write`).
    public var unwritten: [String] = []

    public init(vendor: [String: Data] = [:], lockfile: Data? = nil, editorConfiguration: Data? = nil, packages: [String: String] = [:], imports: [String] = [],
                untyped: [String] = []) {
        (self.vendor, self.lockfile, self.editorConfiguration, self.packages) = (vendor, lockfile, editorConfiguration, packages)
        (self.imports, self.untyped) = (imports, untyped)
    }

    /// Whether `vendor/` holds this very bundle. Then it stays: replaced by the same files the book would be loaded again for nothing.
    private func isInstalled(in template: URL) -> Bool {
        let folder = template.appendingPathComponent("vendor"), files = FileManager.default
        guard !vendor.isEmpty, let paths = try? files.subpathsOfDirectory(atPath: folder.path) else { return false }
        var isFolder: ObjCBool = false
        let there = paths.filter { files.fileExists(atPath: folder.path + "/" + $0, isDirectory: &isFolder) && !isFolder.boolValue && !$0.hasSuffix(".DS_Store") }
        return there.count == vendor.count && there.allSatisfy { path in vendor[path].map { files.contents(atPath: folder.path + "/" + path) == $0 } ?? false }
    }

    /// Writes the new bundle beside the old one, under a name that is no part of a book. `Staged.install` then only renames.
    public func stage(in template: URL) throws -> Staged {
        if isInstalled(in: template) { return Staged(build: self, name: nil) }
        let folder = template.appendingPathComponent(".vendor-" + UUID().uuidString.lowercased() + ".tmp", isDirectory: true)
        let files = FileManager.default
        do {
            for (path, contents) in vendor {
                let file = folder.appendingPathComponent(path)
                try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try contents.write(to: file)
            }
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
        return Staged(build: self, name: folder.lastPathComponent)
    }

    public struct Staged: Sendable {
        fileprivate let build: PackageBuild
        /// Nil when there is nothing to put there.
        fileprivate let name: String?

        /// Puts the new bundle in the place of the old one, and writes the other two files.
        public func install(in template: URL) throws {
            let files = FileManager.default, vendor = template.appendingPathComponent("vendor")
            defer { discard(in: template) }
            let new = name.map { template.appendingPathComponent($0) }
            if build.vendor.isEmpty {
                if (try? files.attributesOfItem(atPath: vendor.path)) != nil { try files.removeItem(at: vendor) }
            } else if let new, (try? files.attributesOfItem(atPath: vendor.path)) == nil {
                try files.moveItem(at: new, to: vendor)
            } else if let new, renamex_np(new.path, vendor.path, UInt32(RENAME_SWAP)) != 0 {
                // A volume that cannot exchange the two, such as exFAT.
                let old = template.appendingPathComponent(".vendor-old-" + UUID().uuidString.lowercased() + ".tmp")
                try files.moveItem(at: vendor, to: old)
                do { try files.moveItem(at: new, to: vendor) } catch {
                    try? files.moveItem(at: old, to: vendor)
                    throw error
                }
                try? files.removeItem(at: old)
            }
            for (name, contents) in [("package-lock.json", build.lockfile), ("tsconfig.json", build.editorConfiguration)] {
                let file = template.appendingPathComponent(name)
                if let contents, (try? Data(contentsOf: file)) != contents { try contents.write(to: file, options: .atomic) }
            }
        }
        /// After an exchange it is the old one that has this name.
        public func discard(in template: URL) { if let name { try? FileManager.default.removeItem(at: template.appendingPathComponent(name)) } }
    }
}

/// What its author is to do before the packages of a template can be bundled.
public struct PackageInstallation: Equatable, Sendable {
    /// Where the packages are to be, outside the book.
    public var folder: URL
    /// For a terminal. It needs Node.js, which the app does not.
    public var command: String
    public init(folder: URL, command: String) { (self.folder, self.command) = (folder, command) }
}

public enum TemplatePackagesFailure: Error, Equatable, Sendable, LocalizedError {
    /// This app cannot bundle packages.
    case unavailable(String)
    /// Nobody has installed them, or not those that `package.json` lists now.
    case notInstalled(PackageInstallation)
    /// Making the bundle failed.
    case failed(String)
    /// `package.json` does not say what is needed.
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let message), .failed(let message), .invalid(let message): return message
        case .notInstalled(let installation):
            return "ImageFlow bundles the packages of a template, but does not install them. Run this command in a terminal, which needs Node.js, and then rebuild again:\n" + installation.command
        }
    }
}
