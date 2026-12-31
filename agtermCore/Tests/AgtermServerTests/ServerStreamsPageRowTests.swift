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

    private func channel(_ token: String) throws -> LogClient {
        let claim = try #require(streams.claimPageStream(token).result?.id.flatMap(UUID.init(uuidString:)))
        var pair: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, UnixSocket.streamType, 0, &pair) == 0)
        streams.adoptPageServeStream(descriptor: pair[0], page: claim, token: token)
        return LogClient(fd: pair[1])
    }

    @Test func aRemoteOverlayPublishesBeforeAcknowledgingAndRefusesInvalidInput() async throws {
        let session = try newSession()
        let viewer = try await presenter(for: session)
        defer { viewer.disconnect() }
        var args = ControlArgs()
        args.html = harness.scratch.root + "/event.html"
        args.javascript = true
        try Data("<p>event</p>".utf8).write(to: URL(fileURLWithPath: try #require(args.html)))
        let opened = await harness.actions.serve(ControlRequest(cmd: .sessionOverlayOpen, target: session.id.uuidString, args: args))
        try #require(opened.ok)
        let offer = await offPool { viewer.first { if case .pageRequest = $0 { true } else { false } } }
        guard case .pageRequest(let page)? = offer else { Issue.record("no page offered"); return }
        let client = try channel(page.token)
        let start = try #require(await harness.actions.serve(ControlRequest(cmd: .eventsRead)).result?.events)
        let invalid = try await bridge(client, #"{"cmd":"page.emit","args":{"event":"bad"}}"#)
        #expect(invalid == .failure(id: 1, error: PageEventError.invalidName.message))
        let reply = try await bridge(client, #"{"cmd":"page.emit","args":{"event":"task.done","data":"null"}}"#)
        #expect(reply == .reply(id: 1, response: #"{"ok":true}"#))
        let since = ControlArgs(after: String(start.next), run: start.run.uuidString, kinds: ["page"])
        let batch = await harness.actions.serve(ControlRequest(cmd: .eventsRead, args: since)).result?.events
        #expect(batch?.items.count == 1)
        let event = try #require(batch?.items.first)
        #expect(event.session == session.id.uuidString)
        #expect(event.payload.name == session.displayName)
        #expect(event.payload.page == page.page)
        #expect(event.payload.instance != nil)
        #expect(event.payload.pageData == .null)
    }

    @Test func anAttachmentNeedsJavaScriptToEmit() async throws {
        for scripting in [false, true] {
            let row = try await pageRow(accepting: scripting)
            let result = harness.actions.attachCompanionPage(row.id.uuidString, window: nil, acceptsFiles: true)
            let client = try channel(try #require(result.result?.companionPage?.token))
            let reply = try await bridge(client, #"{"cmd":"page.emit","args":{"event":"task.done"}}"#)
            if scripting {
                #expect(reply == .reply(id: 1, response: #"{"ok":true}"#))
            } else {
                #expect(reply == .failure(id: 1, error: "page unavailable"))
            }
        }
    }

    // regression: a page closed with undo refused its own requests until the undo
    @Test func anAttachedPageAnswersWhileItsCloseCanBeUndone() async throws {
        let row = try await pageRow()
        let page = try #require(harness.actions.attachCompanionPage(row.id.uuidString, window: nil).result?.companionPage)
        let client = try channel(page.token)

        #expect(harness.store.softCloseSession(row.id, grace: 60))

        guard case .reply = try await bridge(client, #"{"cmd":"tree"}"#) else { Issue.record("the page was refused"); return }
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
