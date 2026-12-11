import Foundation
import Testing
@testable import agtermCore

extension RemotePresentationClientTests {
    @Test func layoutPrecedesSnapshotEffectsAndMalformedLayoutsKeepTheLinkUp() {
        let first = UUID()
        let layout = PresentationLayout(panes: [first], primary: first, shown: false)
        var received: [PresentationLayout] = []
        var order: [String] = []
        let effects = RemotePresentationEffects(
            status: { _ in order.append("status") }, snapshotStatus: { _ in order.append("status") },
            hud: { _ in order.append("hud") }, notify: { _ in }, connection: { _ in },
            context: { _ in order.append("context") },
            layout: { received.append($0); order.append("layout") }, warn: { _ in })
        let client = RemotePresentationClient(argv: [], presentationVersion: 1, transport: transport, effects: effects)
        client.start()
        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, layout: layout))
        #expect(order == ["layout", "status", "hud", "context"])
        for (index, payload) in [#"{"panes":["bad"],"primary":42,"shown":true}"#, "null", "{}"].enumerated() {
            transport.deliver(Data("{\"kind\":\"layout\",\"gen\":7,\"rev\":\(index + 2),\"layout\":\(payload)}".utf8))
        }
        transport.deliver(Data(#"{"kind":"snapshot","gen":7,"rev":5,"snapshot":{"layout":{"panes":[]}}}"#.utf8))
        #expect(!transport.links[0].stopped)
        #expect(received == [layout])
        transport.deliver(line(.layout(layout), rev: 6))
        #expect(received == [layout, layout])
    }
}
