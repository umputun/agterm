import Foundation
import Testing
@testable import AgtermServerKit
@testable import agtermCore

/// Page rows: their attached views and the asks and picks their presenter answers.
extension ServerStreamsTests {
    private func pageRow(accepting: Bool = false) async throws -> Session {
        let path = harness.scratch.root + "/row.html"
        try Data("<p>row</p>".utf8).write(to: URL(fileURLWithPath: path))
        var args = ControlArgs()
        args.html = path
        if accepting {
            args.javascript = true
            args.acceptFiles = true
        }
        let anchor = try newSession()
        return try harness.session(await harness.actions.serve(ControlRequest(cmd: .sessionPage, target: anchor.id.uuidString,
                                                                              args: args)))
    }

    private func bridge(_ client: LogClient, _ request: String) async throws -> PageServeFrame? {
        try await offPool { () throws -> PageServeFrame? in
            try client.send(.bridge(id: 1, request: request))
            return client.frame()
        }
    }

    @Test func anAcceptingPageRowIsHandedOnlyToAViewerThatDeclaresIt() async throws {
        let row = try await pageRow(accepting: true)

        #expect(harness.actions.attachCompanionPage(row.id.uuidString, window: nil)
            == ControlResponse(ok: false, error: PageAttachmentBook.acceptRefusal))
        let declared = harness.actions.attachCompanionPage(row.id.uuidString, window: nil, acceptsFiles: true)
        #expect(declared.result?.companionPage?.acceptFiles == true)
        #expect(try await pageRow().htmlOverlay?.acceptFiles == false)
    }

    @Test func anAttachmentTokenIsClaimedOnceAndExpires() async throws {
        let row = try await pageRow()
        let terminal = try newSession()
        let now = Date()
        streams.now = { now }
        let first = try #require(harness.actions.attachCompanionPage(row.id.uuidString, window: nil).result?.companionPage)
        let late = try #require(harness.actions.attachCompanionPage(row.id.uuidString, window: nil).result?.companionPage)

        #expect(streams.claimPageStream(first.token).ok)
        #expect(streams.claimPageStream(first.token) == ControlResponse(ok: false, error: "page not claimable"))
        streams.now = { now.addingTimeInterval(AppStore.pageClaimWindow + 1) }
        #expect(streams.claimPageStream(late.token) == ControlResponse(ok: false, error: "page not claimable"))
        #expect(first.page == row.htmlOverlay?.id.uuidString)
        #expect(harness.actions.attachCompanionPage(terminal.id.uuidString, window: nil)
            == ControlResponse(ok: false, error: "not a page session"))
    }
}
