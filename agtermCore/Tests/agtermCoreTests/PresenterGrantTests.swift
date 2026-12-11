import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PresenterGrantTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []
        var closed: PresentationHub.CloseReason?

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_ reason: PresentationHub.CloseReason) { closed = reason }

        var bodies: [PresentationFrame.Body] { frames.map(\.body) }
    }

    final class Clock {
        var now = Date(timeIntervalSince1970: 1_789_000_000)
    }

    static let presenterHello = PresentationHello(version: 1, kinds: ["status", "hud", "notify"], mode: .presenter)
    static let vacancyHello = PresentationHello(version: 1, kinds: ["status", PresentationHub.presenterVacantKind], mode: .presenter)
    static let session = UUID()
    static let empty = PresentationSnapshot(status: nil, hud: nil)

    let clock = Clock()

    func makeHub() -> PresentationHub {
        let clock = clock
        return PresentationHub(staleTimeout: 30, now: { clock.now })
    }

    func acquire(_ hub: PresentationHub, _ id: PresentationHub.SubscriberID, gen: Int) {
        hub.receive(PresentationFrame(gen: gen, rev: 0, body: .presenterAcquire), from: id)
    }

    @Test func aClosedStreamTellsTheMirrorsThatSpeakItTheRoleIsVacant() throws {
        let hub = makeHub()
        let presenter = Sink()
        let mirror = Sink()
        let older = Sink()
        let elsewhere = Sink()
        let presenterID = try hub.subscribe(session: Self.session, hello: Self.vacancyHello, sink: presenter) { Self.empty }
        let mirrorID = try hub.subscribe(session: Self.session, hello: Self.vacancyHello, sink: mirror) { Self.empty }
        try hub.subscribe(session: Self.session, hello: Self.presenterHello, sink: older) { Self.empty }
        try hub.subscribe(session: UUID(), hello: Self.vacancyHello, sink: elsewhere) { Self.empty }
        acquire(hub, presenterID, gen: presenter.frames[0].gen)
        acquire(hub, mirrorID, gen: mirror.frames[0].gen)

        hub.unsubscribe(presenterID)
        acquire(hub, mirrorID, gen: mirror.frames[0].gen)

        #expect(mirror.bodies.suffix(3) == [.presenterRefused, .presenterVacant, .presenterGranted])
        #expect(!older.bodies.contains(.presenterVacant))
        #expect(!elsewhere.bodies.contains(.presenterVacant))
        #expect(hub.hasPresenter(session: Self.session))
    }
}
