import Foundation
import Testing
@testable import agtermCore

struct LiveResetTests {
    private static let sessionA = UUID()
    private static let paneA = UUID()

    private static func record(_ pane: UUID, leader: Int32?, created: TimeInterval? = nil) -> ZmxSessionRecord {
        ZmxSessionRecord(name: ZmxSupport.daemonName(for: pane), clients: 0, leaderPID: leader,
                         createdAt: created.map { Date(timeIntervalSince1970: $0) })
    }

    private static func target(_ pane: UUID, session: UUID = sessionA, leader: Int32,
                               reason: LiveReset.Reason = .unsupervised) -> LiveReset.Target {
        LiveReset.Target(paneIdentity: pane, sessionID: session, daemon: ZmxSupport.daemonName(for: pane), leaderPID: leader,
                         reason: reason)
    }

    private static func marker(_ targets: [LiveReset.Target]) -> LiveReset.Marker {
        LiveReset.Marker(targets: targets, createdAt: Date(timeIntervalSince1970: 0))
    }

    @Test(arguments: [
        (claimed: false, leader: Int32?.some(10), attribution: SessionHost.Attribution.orphaned),
        (claimed: true, leader: Int32?.some(11), attribution: SessionHost.Attribution.orphaned),
        (claimed: true, leader: Int32?.none, attribution: SessionHost.Attribution.orphaned),
        (claimed: true, leader: Int32?.some(10), attribution: SessionHost.Attribution.supervisor),
        (claimed: true, leader: Int32?.some(10), attribution: SessionHost.Attribution.app),
        (claimed: true, leader: Int32?.some(10), attribution: SessionHost.Attribution.unknown),
    ])
    func narrowSkipsUnclaimedChangedUnreadableOrReattributed(claimed: Bool, leader: Int32?, attribution: SessionHost.Attribution) {
        let target = Self.target(Self.paneA, leader: 10)
        let narrowed = LiveReset.narrow(marker: Self.marker([target]), claimed: claimed ? [Self.paneA] : [],
                                        records: [Self.record(Self.paneA, leader: leader)], classify: { _, _ in attribution })

        #expect(narrowed.dispositions[target] == .skipped)
        #expect(narrowed.kill.isEmpty)
    }

    @Test func narrowWithoutAListingKillsNothingAndReportsInventoryFailure() {
        let target = Self.target(Self.paneA, leader: 10)
        let narrowed = LiveReset.narrow(marker: Self.marker([target]), claimed: [Self.paneA], records: nil,
                                        classify: { _, _ in .orphaned })

        #expect(narrowed.inventoryFailed)
        #expect(narrowed.kill.isEmpty)
        #expect(narrowed.dispositions[target] == .skipped)
    }

    @Test func narrowWithoutClaimsKillsNothing() {
        let target = Self.target(Self.paneA, leader: 10)
        let narrowed = LiveReset.narrow(marker: Self.marker([target]), claimed: nil,
                                        records: [Self.record(Self.paneA, leader: 10)], classify: { _, _ in .orphaned })

        #expect(narrowed.kill.isEmpty)
        #expect(narrowed.dispositions[target] == .skipped)
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-live-reset-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func markerStoreWritesThenConsumesOnce() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LiveResetMarkerStore(directory: dir)
        let marker = Self.marker([Self.target(Self.paneA, leader: 10)])

        try store.write(marker)
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(LiveReset.markerFilename).path))

        let consumed = try store.consume()
        #expect(consumed == marker)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(LiveReset.markerFilename).path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent(LiveReset.consumedFilename).path))

        #expect(try store.consume() == nil)

        store.removeConsumed()
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(LiveReset.consumedFilename).path))
    }

    @Test func markerStoreStillConsumesAVersionTwoMarker() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LiveResetMarkerStore(directory: dir)
        let v2 = """
        {"version":2,"createdAt":0,"targets":[{"paneIdentity":"\(Self.paneA.uuidString)",\
        "sessionID":"\(Self.sessionA.uuidString)","daemon":"\(ZmxSupport.daemonName(for: Self.paneA))","leaderPID":10,\
        "reason":"outdated"}]}
        """
        try v2.write(to: dir.appendingPathComponent(LiveReset.markerFilename), atomically: true, encoding: .utf8)

        let consumed = try #require(try store.consume())

        #expect(consumed.targets == [Self.target(Self.paneA, leader: 10, reason: .outdated)])
    }
}
