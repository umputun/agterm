import XCTest
@testable import agterm
@testable import agtermCore

@MainActor
final class SurfaceFactorySeedTests: XCTestCase {
    private var stateDir: URL!
    private var store: AppStore!
    private var library: WindowLibrary!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-surface-factory-seed-tests-\(UUID().uuidString)", isDirectory: true)
            store = AppStore(persistence: PersistenceStore(directory: stateDir))
            library = WindowLibrary(directory: stateDir)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            store = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
        }
        try await super.tearDown()
    }

    private let configuration = ZmxSupport.Configuration(
        executablePath: "/bin/zmx",
        environment: ["SHELL": "/bin/zsh", "ZDOTDIR": "/bundle/zsh"],
        daemonName: "agterm-pane",
        socketDirectory: "/tmp/zmx",
        paneID: "pane"
    )

    func testWrappedPrimaryRunsItsPinOnceOverADenylistedCaptureAndKeepsItSticky() throws {
        let session = restoredSession()
        session.pendingForegroundCommand = ["claude"]
        session.restoreCommand = "claude --resume abc"
        session.pendingRestoreCommand = "claude --resume abc"

        let first = try XCTUnwrap(ZmxLaunch.surfaceSeed(
            disposition: .wrapped(configuration), session: session, pane: .left, denylist: ["claude"]
        ))
        XCTAssertEqual(first.command, ZmxSupport.attachCommand(
            configuration, replaying: nil, creationCommand: "claude --resume abc", denylist: ["claude"]
        ))
        XCTAssertNil(first.initialInput)
        XCTAssertNil(session.pendingForegroundCommand)
        XCTAssertNil(session.pendingRestoreCommand)
        XCTAssertEqual(session.restoreCommand, "claude --resume abc")

        let second = try XCTUnwrap(ZmxLaunch.surfaceSeed(
            disposition: .wrapped(configuration), session: session, pane: .left, denylist: ["claude"]
        ))
        XCTAssertEqual(second.command, configuration.command)
        XCTAssertNil(second.initialInput)
    }

    func testFreshWrappedPrimaryUsesCreateOnlyPayload() throws {
        let session = Session(initialCwd: "/tmp")
        session.initialCommand = "ssh example"

        let seed = try XCTUnwrap(ZmxLaunch.surfaceSeed(
            disposition: .wrapped(configuration), session: session, pane: .left, denylist: []
        ))

        XCTAssertEqual(seed.command, ZmxSupport.attachCommand(
            configuration, replaying: nil, paneCommand: "ssh example", denylist: []
        ))
        XCTAssertNil(seed.initialInput)
    }

    // MARK: - factory wiring

    private func splitSurface(for session: Session, registry: SpawnRegistry? = nil) -> GhosttySurfaceView {
        agtermApp.makeSplitSurface(for: session, store: store, env: [:], services: services(registry))
    }

    /// A restored split hidden at quit is not armed: shown later it attaches through the unarmed path,
    /// its capture still waiting for that spawn, and the queue drains without it.
    func testAHiddenSplitShownLaterAttachesUnarmedWithItsCaptureIntact() {
        let session = restoredSession()
        session.splitPaneIdentity = UUID()
        session.hasSplit = true
        setPendingCapture(["split"], on: .right, session: session)
        let registry = SpawnRegistry(pacer: SpawnPacer())
        registry.pacer.arm(order: [session.paneIdentity], burst: [])

        let view = splitSurface(for: session, registry: registry)

        XCTAssertTrue(view.requestSpawnPermit(), "a key outside the armed order never waits")
        XCTAssertNotNil(view.launchSeed)
        XCTAssertEqual(pendingCapture(on: .right, session: session), ["split"])
        XCTAssertFalse(registry.pacer.isPassthrough, "the armed primary still waits its turn")
    }

    private func scratchSurface(for session: Session) -> GhosttySurfaceView {
        agtermApp.makeScratchSurface(for: session, store: store, env: [:], suppressAutoFocus: true,
                                     actions: AppActions(library: library))
    }

    private let liveDecision = RestoreMode.live.launchDecision(liveUnavailableReason: nil)

    func testABrokenSettingsLaunchKeepsASavedLiveScratch() throws {
        let session = try liveSession()
        let saved = UUID()
        store.recordLiveScratch(session.id, identity: saved)

        let view = agtermApp.makeScratchSurface(
            for: session, store: store, env: [:], suppressAutoFocus: true, actions: AppActions(library: library),
            decision: RestoreMode.none.launchDecision(liveUnavailableReason: nil, modeKnown: false))

        XCTAssertFalse(view.backedByZmx)
        XCTAssertEqual(session.localScratchIdentity, saved)
    }

    func testALiveScratchAttachesItsSavedDaemon() throws {
        let session = try liveSession()
        let saved = UUID()
        store.recordLiveScratch(session.id, identity: saved)

        let live = try XCTUnwrap(agtermApp.liveScratch(for: session, store: store, env: [:], command: nil,
                                                       decision: liveDecision))

        XCTAssertEqual(live.identity, saved)
        XCTAssertEqual(live.environment["AGTERM_PANE_ID"], saved.uuidString)
        XCTAssertTrue(live.command.contains(ZmxSupport.daemonName(for: saved)), live.command)
        XCTAssertFalse(live.command.contains("--ends-pane"), live.command)
    }

    func testARestoredLiveScratchReclaimsItsSavedLeadOnItsFirstAttach() throws {
        let session = try liveSession()
        let identity = UUID()
        store.recordLiveScratch(session.id, identity: identity)
        ZmxLeadBook.shared.arm([identity: "n1"])
        defer { ZmxLeadBook.shared.forget(pane: identity) }

        let view = agtermApp.makeScratchSurface(for: session, store: store, env: [:], suppressAutoFocus: true,
                                                actions: AppActions(library: library), decision: liveDecision)

        XCTAssertEqual(view.env[ZmxLeadAttachment.reclaimVariable], "n1")
        XCTAssertEqual(ZmxLeadBook.shared.states[identity]?.attachment.reclaim, "n1")
        XCTAssertNil(ZmxLeadBook.shared.pendingReclaim(pane: identity))
    }

    func testAnExitedLiveScratchStartsANewDaemonOnTheNextShow() throws {
        let session = try liveSession()
        let first = agtermApp.makeScratchSurface(for: session, store: store, env: [:], suppressAutoFocus: true,
                                                 actions: AppActions(library: library), decision: liveDecision)
        let old = try XCTUnwrap(session.scratchDaemon?.identity)
        defer { ZmxLeadBook.shared.forget(pane: old) }
        session.scratchSurface = first
        session.scratchActive = true

        first.onExit?()

        XCTAssertNil(session.scratchSurface)
        XCTAssertNil(session.scratchDaemon)
        XCTAssertNil(ZmxLeadBook.shared.states[old])
        let next = agtermApp.makeScratchSurface(for: session, store: store, env: [:], suppressAutoFocus: true,
                                                actions: AppActions(library: library), decision: liveDecision)
        let fresh = try XCTUnwrap(session.scratchDaemon?.identity)
        defer { ZmxLeadBook.shared.forget(pane: fresh) }
        XCTAssertNotEqual(fresh, old)
        XCTAssertEqual(next.paneToken, fresh.uuidString)
    }

    private func liveSession() throws -> Session {
        let workspace = store.addWorkspace(name: "work")
        return try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
    }

    func testASplitCreatedAfterClosingTheAttachTimeSplitIsALocalLoginShell() throws {
        let workspace = store.addWorkspace(name: "remote")
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: NSHomeDirectory(),
                                                     command: "ssh -tt box zmx attach primary",
                                                     remoteHost: "box"))
        session.splitInitialCommand = "ssh -tt box zmx attach split"
        session.currentCwd = stateDir.appendingPathComponent("only-on-the-remote").path
        session.hasSplit = true
        session.isSplit = true

        XCTAssertEqual(splitSurface(for: session).resolveLaunchSeed().command, "ssh -tt box zmx attach split")
        XCTAssertEqual(splitSurface(for: session).resolveLaunchSeed().command, "ssh -tt box zmx attach split",
                       "the attach seed is durable across a re-created split surface")

        store.closeSplit(session.id)

        let fresh = splitSurface(for: session)
        XCTAssertNil(fresh.resolveLaunchSeed().command)
        XCTAssertEqual(fresh.workingDirectory, NSHomeDirectory())
    }

    func testAnOrdinaryReplayTypesABangOnlyIntoAShellThatKeepsIt() {
        let session = restoredSession()
        let capture = ["grep", "!needle", "log"]
        let seed = { (shell: String) -> LaunchSeed in
            self.setPendingCapture(capture, on: .left, session: session)
            let policy = LaunchSeedPolicy(restoreEnabled: true, denylist: [], runningNames: nil, receivingShell: shell)
            return LaunchSeedProvider.pane(session: session, pane: .left, disposition: .ordinary, policy: policy).resolve(.left)
        }

        XCTAssertNil(seed("/bin/tcsh").initialInput)
        XCTAssertEqual(seed("/bin/zsh").initialInput, "'grep' '!needle' 'log'\n")
    }

    private func services(_ registry: SpawnRegistry?) -> agtermApp.SurfaceServices {
        agtermApp.SurfaceServices(library: library, actions: AppActions(library: library), zmxForegroundResolver: nil, spawnRegistry: registry,
                                  launchContext: agtermApp.LaunchSpawnContext())
    }

    private func restoredSession() -> Session {
        let session = Session(initialCwd: "/tmp")
        session.wasRestored = true
        return session
    }

    private func setPendingCapture(_ argv: [String], on pane: StatusPane, session: Session) {
        switch pane {
        case .left: session.pendingForegroundCommand = argv
        case .right: session.pendingSplitForegroundCommand = argv
        case .scratch: XCTFail("scratch is not restored")
        }
    }

    private func pendingCapture(on pane: StatusPane, session: Session) -> [String]? {
        switch pane {
        case .left: session.pendingForegroundCommand
        case .right: session.pendingSplitForegroundCommand
        case .scratch: nil
        }
    }
}
