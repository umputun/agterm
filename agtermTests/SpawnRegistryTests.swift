import XCTest
@testable import agterm
@testable import agtermCore

/// The pacer knows only keys, so the registry is what turns a grant into a spawn. Its weak entries are the
/// contract that matters: a queued pane the user closed must not be resurrected by its own grant.
@MainActor
final class SpawnRegistryTests: XCTestCase {
    private var registry: SpawnRegistry!
    private var key: UUID!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            registry = SpawnRegistry(pacer: SpawnPacer())
            key = UUID()
            registry.pacer.arm(order: [key], burst: [])
        }
    }

    override func tearDown() async throws {
        await MainActor.run { registry = nil; key = nil }
        try await super.tearDown()
    }

    func testABurstGrantIsConsumedByTheRequesterNotReplayedThroughTheRegistry() {
        registry.pacer.arm(order: [key], burst: [key])
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        enqueue(view)
        view.unregisterDraggedTypes()

        XCTAssertTrue(view.requestSpawnPermit(), "a burst key is granted on request")

        XCTAssertTrue(view.registeredDraggedTypes.isEmpty, "the grant re-entered createSurface under the requester")
        XCTAssertNil(registry.view(for: key))
    }

    // MARK: - launch pipeline

    /// The launch as the app runs it, minus the factories: arm from the plan, queue each pane, request as
    /// each mounts. The selected pane spawns on its request; the rest follow one interval apart, in model
    /// order; a session created after the drain never waits.
    func testALaunchSpawnsTheSelectedPaneNowAndTheRestOneIntervalApart() throws {
        let sessions = (0..<3).map { _ in restoredSession() }
        let plan = LaunchSpawnPlan.make(windows: [
            LaunchSpawnWindow(selectedSessionID: sessions[1].id, sessions: sessions),
        ])
        let interval = Duration.milliseconds(120)
        var clock = ContinuousClock().now
        var wakes: [@MainActor () -> Void] = []
        let pacer = SpawnPacer(interval: interval, now: { clock }, schedule: { _, body in wakes.append(body) })
        let paced = SpawnRegistry(pacer: pacer)
        var grants: [(key: UUID, at: ContinuousClock.Instant)] = []
        let route = pacer.onGrant
        pacer.onGrant = { grants.append(($0, clock)); route?($0) }
        pacer.arm(order: plan.order, burst: plan.burst)
        let views = sessions.map { session -> GhosttySurfaceView in
            let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
            paced.enqueue(view, key: session.paneIdentity, provider: replaying())
            return view
        }

        XCTAssertFalse(views[0].requestSpawnPermit())
        XCTAssertTrue(views[1].requestSpawnPermit(), "the selected pane spawns as soon as it asks")
        XCTAssertFalse(views[2].requestSpawnPermit())
        var fired = 0
        while !wakes.isEmpty, fired < 10 {
            clock += interval
            wakes.removeFirst()()
            fired += 1
        }

        XCTAssertEqual(grants.map(\.key),
                       [sessions[1].paneIdentity, sessions[0].paneIdentity, sessions[2].paneIdentity])
        let times = try XCTUnwrap(grants.count == 3 ? grants.map(\.at) : nil, "every pane must be granted")
        XCTAssertEqual(times[1] - times[0], interval)
        XCTAssertEqual(times[2] - times[1], interval)
        XCTAssertTrue(pacer.isPassthrough)
        let late = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        paced.enqueue(late, key: UUID(), provider: replaying())
        XCTAssertTrue(late.requestSpawnPermit(), "after the drain a new session never waits")
    }

    private func restoredSession() -> Session {
        let session = Session(initialCwd: "/tmp")
        session.wasRestored = true
        return session
    }

    private func replaying() -> LaunchSeedProvider {
        LaunchSeedProvider(shouldPace: true) { _ in
            LaunchSeed(command: nil, initialInput: nil, waitAfterCommand: false)
        }
    }

    private func enqueue(_ view: GhosttySurfaceView) {
        registry.enqueue(view, key: key, provider: LaunchSeedProvider(shouldPace: true) { _ in
            LaunchSeed(command: nil, initialInput: nil, waitAfterCommand: false)
        })
    }
}
