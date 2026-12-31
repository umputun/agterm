import Foundation
import Testing
@testable import agtermCore

@MainActor
struct HeldReviewsTests {
    @Test func onlyAReviewTheLastRunDiedOpeningIsHeld() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-held-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        func launch() -> HeldReviews {
            let reviews = HeldReviews()
            reviews.load(from: directory)
            return reviews
        }
        let opened = UUID(), moved = UUID(), old = UUID(), new = UUID()
        let crashed = launch()
        crashed.begin(opened, on: old)
        crashed.finish(opened, on: old)
        crashed.begin(moved, on: old)
        crashed.begin(moved, on: new)
        crashed.finish(moved, on: old)
        #expect(launch().held == [moved])

        let quit = launch()
        quit.begin(opened, on: old)
        quit.finishAll()
        #expect(launch().held == [moved], "a quit holds nothing new and keeps what still waits for the user")
        quit.open(moved)
        #expect(launch().held == [moved], "opening it again leaves no gap")
        quit.begin(moved, on: new)
        quit.finish(moved, on: new)
        #expect(launch().held.isEmpty)
    }
}
