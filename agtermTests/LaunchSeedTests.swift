import XCTest
@testable import agterm
import agtermCore

/// The deferred launch seed: which panes are classified as paceable without consuming anything, and what
/// each disposition consumes when the seed finally resolves.
@MainActor
final class LaunchSeedTests: XCTestCase {
    private let configuration = ZmxSupport.Configuration(
        executablePath: "/bin/zmx",
        environment: ["SHELL": "/bin/zsh", "ZDOTDIR": "/bundle/zsh"],
        daemonName: "agterm-pane",
        socketDirectory: "/tmp/zmx",
        paneID: "pane"
    )

    // MARK: - ordinary

    func testOrdinaryCaptureUsesAccountShellQuoting() {
        let session = restoredSession()
        let argv = ["printf", "a\\\\b", "tail\\", "it's", ""]
        session.pendingForegroundCommand = argv
        let provider = ordinaryProvider(session: session, pane: .left)

        let seed = provider.resolve(.left)

        XCTAssertNil(seed.command)
        XCTAssertEqual(seed.initialInput, argv.map(CommandRestore.accountShellQuoted).joined(separator: " ") + "\n")
        XCTAssertNotEqual(seed.initialInput, CommandRestore.shellQuotedLine(argv) + "\n")
    }

    func testOrdinaryConsumesEachPendingSlotOnce() {
        let session = restoredSession()
        session.pendingForegroundCommand = ["npm", "run", "dev"]
        session.pendingRestoreCommand = "tail -f /tmp/log"
        session.restoreCommand = "tail -f /tmp/log"

        _ = ordinaryProvider(session: session, pane: .left).resolve(.left)

        XCTAssertNil(session.pendingForegroundCommand)
        XCTAssertNil(session.pendingRestoreCommand)
        XCTAssertEqual(session.restoreCommand, "tail -f /tmp/log", "the sticky pin outlives the launch")
    }

    // a captured command whose directory was deleted ran in the home directory
    func testACaptureIsDroppedWhenItsDirectoryIsGoneAndTheCreationCommandStillRuns() throws {
        let gone = Session(initialCwd: "/tmp/agterm-gone-\(UUID().uuidString)")
        gone.wasRestored = true
        gone.pendingForegroundCommand = ["rm", "-rf", "build"]
        let provider = ordinaryProvider(session: gone, pane: .left)
        XCTAssertFalse(provider.shouldPace)
        XCTAssertEqual(provider.resolve(.left), LaunchSeed(command: nil, initialInput: nil, waitAfterCommand: false))

        gone.pendingForegroundCommand = ["rm", "-rf", "build"]
        gone.initialCommand = "htop"
        let command = try XCTUnwrap(wrappedProvider(session: gone, pane: .left).resolve(.left).command)
        XCTAssertFalse(command.contains("build"))
        XCTAssertTrue(command.contains("htop"))
        XCTAssertNil(gone.pendingForegroundCommand)
    }

    // MARK: - fallback

    func testFallbackIsNeverPacedAndLeavesThePinAndCapturePending() {
        let session = restoredSession()
        session.initialCommand = "htop"
        session.pendingForegroundCommand = ["npm", "run", "dev"]
        session.pendingRestoreCommand = "tail -f /tmp/log"

        let provider = LaunchSeedProvider.pane(
            session: session, pane: .left, disposition: .fallback,
            policy: .init(restoreEnabled: true, denylist: [], runningNames: nil))

        XCTAssertFalse(provider.shouldPace)
        XCTAssertNil(provider.resolve(.left).command, "a restored fallback pane runs no durable command")
        XCTAssertEqual(session.pendingForegroundCommand, ["npm", "run", "dev"])
        XCTAssertEqual(session.pendingRestoreCommand, "tail -f /tmp/log")
    }

    /// `session.swap` moves a mounted surface into the other slot and swaps the pending payloads with it,
    /// so the seed must read the slot the pane occupies at spawn time.
    func testResolvingReadsTheLivePaneNotTheOneItWasBuiltIn() {
        let session = restoredSession()
        session.createSplitTerminal()
        session.pendingForegroundCommand = ["npm", "run", "dev"]
        session.pendingSplitForegroundCommand = ["htop"]

        let seed = ordinaryProvider(session: session, pane: .left).resolve(.right)

        XCTAssertEqual(seed.initialInput, "'htop'\n")
        XCTAssertNil(session.pendingSplitForegroundCommand)
        XCTAssertEqual(session.pendingForegroundCommand, ["npm", "run", "dev"])
    }

    // MARK: - classification

    private func restoredSession() -> Session {
        let session = Session(initialCwd: "/tmp")
        session.wasRestored = true
        return session
    }

    private func ordinaryProvider(session: Session, pane: StatusPane, denylist: Set<String> = [],
                                  restoreEnabled: Bool = true) -> LaunchSeedProvider {
        LaunchSeedProvider.pane(
            session: session, pane: pane, disposition: .ordinary,
            policy: .init(restoreEnabled: restoreEnabled, denylist: denylist, runningNames: nil))
    }

    private func wrappedProvider(session: Session, pane: StatusPane, denylist: Set<String> = [],
                                 runningNames: Set<String>? = nil, suppressed: Bool = false) -> LaunchSeedProvider {
        LaunchSeedProvider.pane(
            session: session, pane: pane, disposition: .wrapped(configuration),
            policy: .init(restoreEnabled: true, denylist: denylist, runningNames: runningNames,
                          suppressedDaemons: suppressed ? [configuration.daemonName] : []))
    }

    func testSuppressedPrimaryAttachesWithoutReplayPinOrCommand() throws {
        let session = restoredSession()
        session.pendingForegroundCommand = ["npm", "run", "dev"]
        session.initialCommand = "htop"
        session.pendingRestoreCommand = "tail -f /tmp/log"

        let provider = wrappedProvider(session: session, pane: .left, suppressed: true)

        XCTAssertFalse(provider.shouldPace)
        XCTAssertEqual(provider.resolve(.left).command, configuration.command)
        XCTAssertNil(session.pendingRestoreCommand)
    }

    func testAWrappedPinIsPacedAndAPinToNothingStartsNoProgram() {
        let pinned = restoredSession()
        pinned.pendingRestoreCommand = "tail -f /tmp/log"
        let none = restoredSession()
        none.pendingForegroundCommand = ["npm", "run", "dev"]
        none.initialCommand = "htop"
        none.pendingRestoreCommand = ""

        XCTAssertTrue(wrappedProvider(session: pinned, pane: .left).shouldPace)
        let provider = wrappedProvider(session: none, pane: .left)
        XCTAssertFalse(provider.shouldPace)
        XCTAssertEqual(provider.resolve(.left).command, configuration.command)
        XCTAssertNil(none.pendingForegroundCommand)
    }
}
