import Foundation
import Testing
@testable import agtermCore

struct BundleRefreshTests {
    private func write(_ files: [String: String], links: [String: String] = [:], to root: URL) throws {
        for path in Array(files.keys) + Array(links.keys) {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path).deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
        }
        for (path, text) in files { try Data(text.utf8).write(to: root.appendingPathComponent(path)) }
        for (path, target) in links {
            try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(path).path, withDestinationPath: target)
        }
    }

    private func read(_ root: URL) throws -> [String: String] {
        var found: [String: String] = [:]
        for path in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            let full = root.appendingPathComponent(path).path
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: full) {
                found[path] = "-> \(target)"
            } else if let data = FileManager.default.contents(atPath: full) {
                found[path] = String(decoding: data, as: UTF8.self)
            }
        }
        return found
    }

    @Test func replaceLeavesExactlyTheNewBundleAfterAnInterruptedRun() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-refresh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("new.app"), bundle = root.appendingPathComponent("host/agterm.app")
        try write(["MacOS/agterm": "new", "MacOS/zmx": "new", "Kit/B/lib": "new", "Kit/plain": "new"], links: ["Kit/Current": "B"], to: source)
        try write(["MacOS/agterm": "old", "MacOS/zmx": "old", "MacOS/gone": "old", "Kit/A/lib": "old", "Kit/plain/file": "old"],
                  links: ["Kit/Current": "A"], to: bundle)

        let inode = try FileManager.default.attributesOfItem(atPath: bundle.path)[.systemFileNumber] as? Int
        let locked = bundle.appendingPathComponent("Kit/B")
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o555])
        #expect(throws: (any Error).self) { try BundleRefresh.replace(bundle, with: source, executable: "MacOS/agterm") }
        #expect(BundleRefresh.isUnfinished(bundle))
        #expect(try read(bundle)["MacOS/agterm"] == "old")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)

        try BundleRefresh.replace(bundle, with: source, executable: "MacOS/agterm")

        #expect(!BundleRefresh.isUnfinished(bundle))
        #expect(try FileManager.default.attributesOfItem(atPath: bundle.path)[.systemFileNumber] as? Int == inode)
        #expect(try read(bundle) == read(source))
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("host").path) == ["agterm.app"])
    }
}
