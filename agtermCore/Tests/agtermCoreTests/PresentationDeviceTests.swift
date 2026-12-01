import Foundation
import Observation
import Testing
@testable import agtermCore

@MainActor
struct PresentationDeviceTests {
    private let store = makeStore()
    private let hub = PresentationHub(staleTimeout: 30)
    private let phone = PresentationHello(version: 1, kinds: [PresentationHub.leadReportKind], mode: .mirror, device: "iphone")
    private let mac = PresentationHello(version: 1, kinds: [PresentationHub.leadReportKind, PresentationHub.leadDeviceKind], mode: .presenter)

    @MainActor
    private final class SendOrder {
        var sinks: [PresentationHubTests.Sink] = []
    }

    @MainActor
    private final class RecordingSink: PresentationHubTests.Sink {
        weak var order: SendOrder?

        override func offer(_ frame: PresentationFrame) -> Bool {
            if case .leadDevices = frame.body { order?.sinks.append(self) }
            return super.offer(frame)
        }
    }

    @MainActor
    private final class Viewer {
        let sink = RecordingSink()
        let id: PresentationHub.SubscriberID

        init(_ hub: PresentationHub, session: UUID, hello: PresentationHello) throws {
            id = try hub.subscribe(session: session, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        }

        var snapshotDevices: PresentationLeadDevices? {
            sink.bodies.lazy.compactMap { body -> PresentationSnapshot? in
                if case .snapshot(let snapshot) = body { snapshot } else { nil }
            }.first?.leadDevices
        }

        var deviceFrames: [PresentationLeadDevices] {
            sink.bodies.compactMap { if case .leadDevices(let devices) = $0 { devices } else { nil } }
        }
    }

    private func addSession(split: Bool = false) throws -> Session {
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/tmp"))
        if split { store.toggleSplit(session.id) }
        return session
    }

    private func viewer(_ session: Session, _ hello: PresentationHello) throws -> Viewer {
        try Viewer(hub, session: session.id, hello: hello)
    }

    private func report(_ viewer: Viewer, _ panes: [UUID]) {
        let generation = viewer.sink.frames[0].gen
        hub.receive(PresentationFrame(gen: generation, rev: 0, body: .leadReport(PresentationLeadReport(leaders: panes))), from: viewer.id)
    }

    private func lead(_ role: ZmxLeadRole, pane: UUID) {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        guard let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1") else { return }
        _ = ZmxLeadBook.shared.apply(notice, pane: pane)
    }

    @Test func aReportFromAPhoneNamesItsDeviceOnTheHostAndToAMacListingTheKind() throws {
        let session = try addSession()
        let viewerMac = try viewer(session, mac)
        let older = try viewer(session, PresentationHello(version: 1, kinds: ["status"], mode: .mirror))
        let viewerPhone = try viewer(session, phone)
        #expect(session.leadDevice(ofPane: session.paneIdentity) == nil)

        report(viewerPhone, [session.paneIdentity])
        report(viewerPhone, [session.paneIdentity])

        #expect(session.leadDevice(ofPane: session.paneIdentity) == .iphone)
        #expect(viewerMac.deviceFrames == [PresentationLeadDevices([session.paneIdentity: .iphone])])
        #expect(older.deviceFrames.isEmpty)
        #expect(viewerPhone.deviceFrames.isEmpty)
    }

    @Test func aJoiningMacSeesTheDeviceInItsSnapshotAndAnOlderOneDoesNot() throws {
        let session = try addSession()
        report(try viewer(session, phone), [session.paneIdentity])

        let joining = try viewer(session, mac)
        let older = try viewer(session, PresentationHello(version: 1, kinds: ["status"], mode: .mirror))

        #expect(joining.snapshotDevices?.devices == [session.paneIdentity: .iphone])
        #expect(joining.deviceFrames.isEmpty)
        #expect(older.snapshotDevices == nil)
    }

    @Test func losingTheClaimantsStreamClearsTheDevice() throws {
        let session = try addSession()
        let viewerMac = try viewer(session, mac)
        let viewerPhone = try viewer(session, phone)
        report(viewerPhone, [session.paneIdentity])

        hub.unsubscribe(viewerPhone.id)

        #expect(session.leadDevice(ofPane: session.paneIdentity) == nil)
        #expect(viewerMac.deviceFrames.last == PresentationLeadDevices())
    }

    @Test func aWithdrawnClaimClearsTheDevice() throws {
        let session = try addSession()
        let viewerPhone = try viewer(session, phone)
        report(viewerPhone, [session.paneIdentity])

        report(viewerPhone, [])

        #expect(session.leadDevice(ofPane: session.paneIdentity) == nil)
    }

    @Test func aSplitLedByTwoViewersNamesOnlyThePhonesPane() throws {
        let session = try addSession(split: true)
        let right = try #require(session.splitPaneIdentity)
        let viewerMac = try viewer(session, mac)
        report(viewerMac, [session.paneIdentity])

        report(try viewer(session, phone), [right])

        #expect(session.leadDevice(ofPane: session.paneIdentity) == nil)
        #expect(session.leadDevice(ofPane: right) == .iphone)
        #expect(viewerMac.deviceFrames == [PresentationLeadDevices([right: .iphone])])
    }

    @Test func aNewerMacClaimReplacesThePhonesUntilItIsWithdrawn() throws {
        let session = try addSession()
        report(try viewer(session, phone), [session.paneIdentity])
        let viewerMac = try viewer(session, mac)

        report(viewerMac, [session.paneIdentity])
        #expect(session.leadDevice(ofPane: session.paneIdentity) == nil)

        report(viewerMac, [])
        #expect(session.leadDevice(ofPane: session.paneIdentity) == .iphone)
    }

    @Test func aStalledMacDroppedWhileDevicesAreSentLeavesEveryViewerOnTheFinalMap() throws {
        let session = try addSession()
        let macs = [try viewer(session, mac), try viewer(session, mac)]
        let order = SendOrder()
        macs.forEach { $0.sink.order = order }
        report(try viewer(session, phone), [session.paneIdentity])
        #expect(order.sinks.count == 2)
        let stalled = try #require(macs.first { $0.sink === order.sinks.first })
        let other = try #require(macs.first { $0.sink === order.sinks.last })
        stalled.sink.capacity = stalled.sink.frames.count

        report(stalled, [session.paneIdentity])

        #expect(stalled.sink.closed != nil)
        #expect(other.deviceFrames.last?.devices == [session.paneIdentity: .iphone])
    }

    @Test(arguments: [nil, "toaster"] as [String?])
    func aViewerWithNoKnownDeviceNamesNone(device: String?) throws {
        let session = try addSession()
        let viewerMac = try viewer(session, mac)
        let hello = PresentationHello(version: 1, kinds: [PresentationHub.leadReportKind], mode: .mirror, device: device)

        report(try viewer(session, hello), [session.paneIdentity])

        #expect(session.leadDevice(ofPane: session.paneIdentity) == nil)
        #expect(viewerMac.deviceFrames.isEmpty)
    }

    @Test func aPaneThisMacLeadsNamesNoDevice() throws {
        let session = try addSession()
        report(try viewer(session, phone), [session.paneIdentity])

        lead(.leader, pane: session.paneIdentity)
        #expect(session.leadDevice(ofPane: session.paneIdentity) == nil)

        lead(.follower, pane: session.paneIdentity)
        #expect(session.leadDevice(ofPane: session.paneIdentity) == .iphone)
    }

    @Test func aReportArrivingAfterTheRoleIsObserved() async throws {
        let session = try addSession()
        lead(.follower, pane: session.paneIdentity)
        let viewerPhone = try viewer(session, phone)

        await confirmation { changed in
            withObservationTracking {
                _ = session.leadDevice(ofPane: session.paneIdentity)
            } onChange: {
                changed()
            }
            report(viewerPhone, [session.paneIdentity])
        }
    }

    @Test func anAttachedRowNamesTheDeviceByItsOwnPaneUntilItsStreamDrops() throws {
        let row = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/tmp", remoteHost: "buildbox",
                                                remoteSessionID: "o1"))
        let origin = UUID()
        store.bindRemote(RemoteBinding(remoteSessionID: "o1", daemonsByLocalPane: [row.paneIdentity: ZmxSupport.daemonName(for: origin)],
                                       presentationVersion: 1), forSession: row.id)
        store.setRemoteConnection(.connected, forSession: row.id)

        store.applyRemoteLeadDevices([origin: .iphone], forSession: row.id)
        #expect(row.leadDevice(ofPane: row.paneIdentity) == .iphone)

        store.setRemoteConnection(.failed("gone"), forSession: row.id)
        #expect(row.leadDevice(ofPane: row.paneIdentity) == nil)
    }

    @Test func theFrameCrossesTheWireAndAnUnknownDeviceIsLeftOut() throws {
        let pane = UUID(), other = UUID()
        let devices = PresentationLeadDevices(panes: [pane.uuidString: "iphone", other.uuidString: "toaster"])
        let frame = PresentationFrame(gen: 1, rev: 2, body: .leadDevices(devices))

        let decoded = try PresentationCodec.decode(try PresentationCodec.encode(frame).dropLast())

        #expect(decoded == frame)
        #expect(devices.devices == [pane: .iphone])
    }

    @Test func aHelloWithoutADeviceKeepsItsWireForm() throws {
        let hello = PresentationFrame(gen: 0, rev: 0, body: .hello(PresentationHello(version: 1, kinds: ["status"], mode: .mirror)))

        #expect(!String(decoding: try PresentationCodec.encode(hello), as: UTF8.self).contains("device"))
    }
}
