import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PendingOpenerClicksTests {
    final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1_789_000_000) }

    private let clock = Clock()
    private let connection = UUID()
    private let session = UUID()

    private func rules(_ text: String) -> [FileOpener] {
        let (keymap, diagnostics) = parseKeymap(text)
        #expect(diagnostics.isEmpty)
        return keymap.openers
    }

    private func book() -> PendingOpenerClicks {
        let clock = clock
        return PendingOpenerClicks(now: { clock.now })
    }

    private func record(_ raw: String, in book: PendingOpenerClicks, rules: [FileOpener]) -> UUID? {
        book.record(raw: raw, connection: connection, session: session, rules: rules)
    }

    private func snapshot(_ click: UUID, name: String) -> PresentationLinkSnapshot {
        PresentationLinkSnapshot(click: click, token: "tok", name: name, size: 1)
    }

    @Test func aSnapshotIsTakenOnceAndOnlyForItsOwnConnectionSessionAndCandidates() throws {
        let book = book()
        let click = try #require(record("/srv/notes.md", in: book, rules: rules("open *.md view")))

        #expect(book.accept(snapshot(UUID(), name: "notes.md"), connection: connection, session: session) == nil)
        #expect(book.accept(snapshot(click, name: "notes.md"), connection: UUID(), session: session) == nil)
        #expect(book.accept(snapshot(click, name: "notes.md"), connection: connection, session: UUID()) == nil)
        #expect(book.accept(snapshot(click, name: "other.md"), connection: connection, session: session) == nil)
        let accepted = try #require(book.accept(snapshot(click, name: "notes.md"), connection: connection, session: session))
        #expect(accepted.entry.click == click)
        #expect(book.accept(snapshot(click, name: "notes.md"), connection: connection, session: session) == nil)
        #expect(book.contains(click))
    }
}
