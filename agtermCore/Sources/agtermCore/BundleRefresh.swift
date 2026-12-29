import Foundation

/// BundleRefresh replaces an app bundle under processes still running from it. A file both versions have is
/// renamed over, because macOS denies privacy requests of a process while nothing is at its path.
public enum BundleRefresh {
    /// isUnfinished is true after a replace that did not reach its end, so `bundle` can hold files of two versions.
    public static func isUnfinished(_ bundle: URL) -> Bool {
        exists(staging(for: bundle))
    }

    /// replace makes `bundle` equal to `source`, creating it when absent. `executable`, the main one's path in
    /// the bundle, moves last: macOS denies while it is newer than the files its signature covers.
    public static func replace(_ bundle: URL, with source: URL, executable: String) throws {
        let files = FileManager.default
        try files.createDirectory(at: bundle.deletingLastPathComponent(), withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        let staged = staging(for: bundle)
        if exists(staged) { try files.removeItem(at: staged) }
        try files.copyItem(at: source, to: staged)
        guard exists(bundle) else { return try move(staged, bundle) }

        let incoming = try contents(staged)
        let isDirectory = Dictionary(uniqueKeysWithValues: incoming.map { ($0.path, $0.isDirectory) })
        for old in try contents(bundle) where isDirectory[old.path] != old.isDirectory {
            let url = bundle.appendingPathComponent(old.path)
            if exists(url) { try files.removeItem(at: url) }
        }
        for item in incoming where item.isDirectory {
            try files.createDirectory(at: bundle.appendingPathComponent(item.path), withIntermediateDirectories: true)
        }
        let moved = incoming.filter { !$0.isDirectory }.map(\.path)
        for path in moved.filter({ $0 != executable }) + moved.filter({ $0 == executable }) {
            try move(staged.appendingPathComponent(path), bundle.appendingPathComponent(path))
        }
        try files.removeItem(at: staged)
    }

    private static func staging(for bundle: URL) -> URL {
        bundle.deletingLastPathComponent().appendingPathComponent(".staged-\(bundle.lastPathComponent)")
    }

    private static func contents(_ root: URL) throws -> [(path: String, isDirectory: Bool)] {
        try FileManager.default.subpathsOfDirectory(atPath: root.path).map { path in
            let type = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(path).path)[.type]
            return (path, type as? FileAttributeType == .typeDirectory)
        }
    }

    // attributesOfItem reads a link itself, where fileExists follows it
    private static func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private static func move(_ from: URL, _ to: URL) throws {
        guard rename(from.path, to.path) == 0 else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: to.path, NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(errno))])
        }
    }
}
