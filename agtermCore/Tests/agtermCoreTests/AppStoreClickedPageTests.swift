import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreClickedPageTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}
    }

    enum Occupant: CaseIterable {
        case shownClickedPage, hiddenPlainPage, hiddenProgram
    }

    let store: AppStore
    let session: Session

    init() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        store = AppStore(persistence: PersistenceStore(directory: dir))
        let workspace = store.addWorkspace(name: "work")
        session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
    }

    @Test(arguments: Occupant.allCases)
    func anyOtherOccupantIsLeftInPlace(_ occupant: Occupant) throws {
        switch occupant {
        case .shownClickedPage:
            _ = try openPage(clicked: true)
        case .hiddenPlainPage:
            _ = try openPage(clicked: false)
            #expect(store.setOverlaysHidden(session.id, pane: nil, hidden: true) == nil)
        case .hiddenProgram:
            #expect(store.openOverlay(session.id, command: "less"))
            #expect(store.setOverlaysHidden(session.id, pane: nil, hidden: true) == nil)
        }
        let hidden = session.overlayHidden

        #expect(!store.releaseHiddenClickedPage(session.id))

        #expect(session.overlayActive)
        #expect(session.overlayHidden == hidden)
    }

    private func openPage(clicked: Bool) throws -> HtmlOverlay {
        let page = HtmlOverlay(source: .url(try #require(URL(string: "https://example.com/pr/1"))), navigation: true,
                               javascript: true, persistent: true, browse: true, clicked: clicked)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil) == nil)
        return page
    }
}
