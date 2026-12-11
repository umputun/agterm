import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for the status-sound player: which names resolve, and that a resolved clip is started
/// off the main thread. The recording sound overrides playback, so nothing here proves it is audible.
@MainActor
final class StatusSoundPlayerTests: XCTestCase {
    private var player: StatusSoundPlayer!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run { player = StatusSoundPlayer() }
    }

    func testStartingAClipLeavesTheMainThread() async throws {
        // #575: the first NSSound.play() of a process took ~0.9s, on the main actor
        let fixture = try registerRecordingSound()
        let resolved = await player.action(for: fixture.name)
        let action = try XCTUnwrap(resolved)

        action()

        await fulfillment(of: [fixture.sound.log.playCalled], timeout: 2)
        let calls = fixture.sound.log.calls
        XCTAssertEqual(calls.map(\.selector), ["stop", "play"], "a replay must stop the clip before starting it")
        XCTAssertEqual(calls.filter(\.onMainThread), [], "neither call may run on the main thread")
    }

    func testResolutionLeavesMainActorFreeWhileWorkerIsHeld() async {
        let gate = StatusSoundResolutionGate(sound: nil)
        let player = StatusSoundPlayer(resolve: { _ in gate.resolve() })
        let pending = Task { await player.action(for: "held") != nil }
        await fulfillment(of: [gate.started], timeout: 2)
        XCTAssertFalse(gate.onMainThread)
        XCTAssertFalse(gate.finished)
        gate.release.signal()
        let resolved = await pending.value
        XCTAssertFalse(resolved)
    }

    /// A sound that records its own playback instead of making noise, published under a name unique to the
    /// call so `NSSound(named:)` hands the player this instance and no test inherits another's cache entry.
    private func registerRecordingSound() throws -> (sound: RecordingSound, name: String) {
        let url = URL(fileURLWithPath: "/System/Library/Sounds/Tink.aiff")
        let sound = try XCTUnwrap(RecordingSound(contentsOf: url, byReference: true))
        let name = NSSound.Name("agterm-status-sound-test-\(UUID().uuidString)")
        XCTAssertTrue(sound.setName(name), "the fixture has to be resolvable by name")
        return (sound, name as String)
    }
}

final class RecordingSound: NSSound {
    let log = PlaybackLog()

    override func stop() -> Bool {
        log.record("stop")
        return true
    }

    override func play() -> Bool {
        log.record("play")
        return true
    }
}

final class PlaybackLog: @unchecked Sendable {
    struct Call: Equatable {
        let selector: String
        let onMainThread: Bool
    }

    let playCalled = XCTestExpectation(description: "play reached the sound")

    private let lock = NSLock()
    private var recorded: [Call] = []
    private var playHold: DispatchSemaphore?

    var calls: [Call] {
        lock.withLock { recorded }
    }

    /// Block the caller's queue inside `play()` until `semaphore` is signalled, so a test can hold the
    /// playback queue occupied while it exercises something that must not wait on it.
    func holdPlay(until semaphore: DispatchSemaphore) {
        lock.withLock { playHold = semaphore }
    }

    func record(_ selector: String) {
        let hold = lock.withLock { () -> DispatchSemaphore? in
            recorded.append(Call(selector: selector, onMainThread: Thread.isMainThread))
            return selector == "play" ? playHold : nil
        }
        if selector == "play" { playCalled.fulfill() }
        if let hold { _ = hold.wait(timeout: .now() + 10) }
    }
}

final class StatusSoundResolutionGate: @unchecked Sendable {
    let started = XCTestExpectation(description: "resolver entered")
    let completed = XCTestExpectation(description: "resolver finished")
    let release = DispatchSemaphore(value: 0)
    private let sound: NSSound?
    private let lock = NSLock()
    private var recordedMainThread = false
    private var didFinish = false

    init(sound: NSSound?) { self.sound = sound }

    var onMainThread: Bool { lock.withLock { recordedMainThread } }
    var finished: Bool { lock.withLock { didFinish } }

    func resolve() -> NSSound? {
        defer { completed.fulfill() }
        lock.withLock { recordedMainThread = Thread.isMainThread }
        started.fulfill()
        if !Thread.isMainThread { _ = release.wait(timeout: .now() + 10) }
        lock.withLock { didFinish = true }
        return sound
    }
}
