import Foundation
import Testing
@testable import agtermCore

/// Control-character sanitizing on every store arm whose value reaches a `{AGT_*}` custom-command
/// token (#347); see TerminalText.
@MainActor
struct AppStoreNameSanitizeTests {
    @Test func addSessionStripsInteriorControlCharactersFromNameAndCwd() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try! #require(store.addSession(toWorkspace: ws.id,
                                                     cwd: "/work\ntouch /tmp/pwned",
                                                     name: "demo\ntouch /tmp/pwned"))
        #expect(session.customName == "demotouch /tmp/pwned")
        #expect(session.initialCwd == "/worktouch /tmp/pwned")
        #expect(session.effectiveCwd == "/worktouch /tmp/pwned")
    }

    // regression: a name past the frame cap made every snapshot unencodable, so the stream could never come up
    @Test func aNameTooLargeForAFrameStillTravels() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))
        let hub = PresentationHub(staleTimeout: 30)
        store.presentationHub = hub
        let sink = NameSink()
        try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: [PresentationHub.nameKind], mode: .mirror),
                          sink: sink) { store.presentationSnapshot(forSession: session.id) }

        store.renameSession(session.id, to: String(repeating: "é", count: 300_000))
        let snapshot = store.presentationSnapshot(forSession: session.id)

        #expect(try !PresentationCodec.encode(PresentationFrame(gen: 1, rev: 1, body: .snapshot(snapshot))).isEmpty)
        #expect(snapshot.name?.unicodeScalars.count == PresentationRename.maxNameScalars)
        #expect(sink.names.last?.unicodeScalars.count == PresentationRename.maxNameScalars)
        #expect(session.customName?.count == 300_000)
    }

    final class NameSink: PresentationSink {
        var names: [String] = []
        func offer(_ frame: PresentationFrame) -> Bool {
            switch frame.body {
            case .snapshot(let snapshot): names.append(snapshot.name ?? "nil")
            case .name(let name): names.append(name)
            default: break
            }
            return true
        }
        func close(_ reason: PresentationHub.CloseReason) {}
    }
}
