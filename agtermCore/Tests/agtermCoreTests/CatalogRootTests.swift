import Foundation
import Testing
@testable import agtermCore

@MainActor
struct CatalogRootTests {
    private func directory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("agterm-catalog-\(UUID().uuidString)")
    }

    @Test func aMalformedIdIsAnErrorAndLeftAlone() throws {
        let dir = directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(CatalogRoot.filename)
        try Data("not-a-uuid\n".utf8).write(to: file)

        #expect(throws: CatalogRoot.Failure.malformed(file.path)) { try CatalogRoot.load(directory: dir, name: "x") }
        #expect(try String(contentsOf: file, encoding: .utf8) == "not-a-uuid\n")
    }
}
