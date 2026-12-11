import Foundation
import Testing
@testable import agtermCore

@MainActor
final class WindowLibraryOriginCatalogTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
    private lazy var library = WindowLibrary(directory: directory)

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func refusal(_ window: String?, live: Bool = true) -> OriginCatalogRefusal? {
        guard case .failure(let refusal) = library.originCatalogStore(window: window, liveActive: live) else { return nil }
        return refusal
    }

    @Test func aRemoteWindowIsRefusedForGood() throws {
        let remote = library.newRemoteWindow(host: "buildbox")

        let refused = try #require(refusal(remote.id.uuidString))

        #expect(refused == .remote(remote.name))
        #expect(refused.final)
        #expect(refused.message(host: "box") == "window \(remote.name) on box is a remote window itself")
    }

    @Test func aClosedWindowIsRefusedUntilItReopens() throws {
        let second = library.newWindow(name: "second")
        library.closeWindow(second.id)

        let refused = try #require(refusal(second.id.uuidString))

        #expect(refused == .closed("second"))
        #expect(!refused.final)
        #expect(refused.message(host: "box") == "window second is closed on box")
    }
}
