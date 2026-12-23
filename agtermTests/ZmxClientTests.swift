import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ZmxClientTests: XCTestCase {
    func testKillObservedOrphanNeverForcesAndSeparatesAStaleSocketFromAKill() {
        var invocations: [[String]] = []
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir") { invocation in
            invocations.append(invocation.arguments)
            return invocation.arguments.contains("agterm-gone")
                ? "cleaned up stale session agterm-gone\n"
                : "killed session agterm-live\n"
        }

        let outcomes = client.killObservedOrphan(names: ["agterm-live", "agterm-gone"])

        XCTAssertEqual(outcomes["agterm-live"], .killed)
        XCTAssertEqual(outcomes["agterm-gone"], .staleSocket,
                       "an unlinked socket may leave the daemon running, so it is not a kill")
        XCTAssertEqual(Set(invocations), [["kill", "agterm-live"], ["kill", "agterm-gone"]])
        XCTAssertFalse(invocations.contains { $0.contains("--force") },
                       "--force would unlink a live daemon's socket and still exit zero")
    }

    func testRunGivesUpOnAWriteEndHeldPastTheChildsExit() {
        let invocation = ZmxClient.Invocation(
            executablePath: "/bin/sh", arguments: ["-c", "sleep 30 & echo row"],
            environment: [:], timeout: 5, mergesStderr: false)
        let started = Date()

        XCTAssertThrowsError(try ZmxClient.run(invocation)) { error in
            guard case ZmxClient.CommandError.timedOut = error else { return XCTFail("\(error)") }
        }

        XCTAssertLessThan(Date().timeIntervalSince(started), ZmxClient.terminationGrace + 1)
    }

    func testLiveReapListsThenKillsOnlyUnclaimedZeroClientNames() {
        let known = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        let orphan = "agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        var invocations: [ZmxClient.Invocation] = []
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir", timeout: 1.5) {
            invocations.append($0)
            if $0.arguments == ["list"] {
                return """
                name=\(ZmxSupport.daemonName(for: known))\tpid=1\tclients=0\tcreated=1
                name=\(orphan)\tpid=2\tclients=0\tcreated=1
                name=agterm-attached\tpid=3\tclients=1\tcreated=1
                """
            }
            return ""
        }

        XCTAssertTrue(client.reap(
            knownPaneIdentities: [known],
            launchDecision: RestoreMode.live.launchDecision(liveUnavailableReason: nil)).killedAll)
        XCTAssertEqual(invocations.map(\.arguments), [["list"], ["kill", orphan, "--force"]])
        XCTAssertEqual(invocations.map(\.timeout), [1.5, 1.5])
        XCTAssertEqual(invocations[0].environment["ZMX_DIR"], "/tmp/zmx-dir")
        XCTAssertNil(invocations[0].environment["ZMX_SESSION"])
    }

    func testIncompleteLiveInventorySkipsEveryProcessInvocation() {
        var calls = 0
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir") { _ in
            calls += 1
            return ""
        }

        XCTAssertTrue(client.reap(
            knownPaneIdentities: nil,
            launchDecision: RestoreMode.live.launchDecision(liveUnavailableReason: nil)).killedAll)
        XCTAssertEqual(calls, 0)
    }

    func testUnknownRestoreModeSkipsEveryProcessInvocation() {
        var calls = 0
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir") { _ in
            calls += 1
            return ""
        }

        client.reap(knownPaneIdentities: [],
                    launchDecision: RestoreMode.none.launchDecision(liveUnavailableReason: nil, modeKnown: false))
        XCTAssertEqual(calls, 0)
    }

    func testRequestedLiveFallbackPreservesClaimedDaemons() {
        let known = UUID(uuidString: "11111111-2222-3333-4444-555555555555")!
        var invocations: [[String]] = []
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir") {
            invocations.append($0.arguments)
            return "name=\(ZmxSupport.daemonName(for: known))\tpid=1\tclients=0\tcreated=1"
        }

        let fallback = RestoreMode.live.launchDecision(liveUnavailableReason: "login shell is not zsh")
        XCTAssertEqual(fallback.active, .none)
        XCTAssertTrue(client.reap(knownPaneIdentities: [known], launchDecision: fallback).killedAll)
        XCTAssertEqual(invocations, [["list"]])
    }

    private static let sweptDaemon = "agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

    private func sweepingClient(reply: String = "killed session \(ZmxClientTests.sweptDaemon)", resumed: ResumeLog = ResumeLog(),
                                signals: @escaping (Int32, pid_t) -> Void) -> ZmxClient {
        var sweeper = ProcessSweeper()
        sweeper.resume = { resumed.add($0) }
        sweeper.table = { _ in
            [ProcessRecord(pid: 100, started: 1, group: 100, foreground: 300),
             ProcessRecord(pid: 300, started: 2, group: 300, foreground: 300),
             ProcessRecord(pid: 301, started: 3, group: 300, foreground: 300),
             ProcessRecord(pid: 400, started: 4, group: 400, foreground: 300),
             ProcessRecord(pid: 200, started: 5, group: 200)]
        }
        sweeper.signal = signals
        return ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir", sweeper: sweeper, runner: { invocation in
            XCTAssertNotEqual(invocation.arguments.first, "list", "a kill reads leaders from the kernel scan")
            return reply
        }, leaders: { [Self.sweptDaemon: 100] })
    }

    func testAConfirmedKillHangsUpOnlyTheShellsForegroundJob() {
        var sent: [String] = []
        let client = sweepingClient { sent.append("\($0):\($1)") }

        XCTAssertEqual(client.killConfirmed(name: Self.sweptDaemon), .killed)

        XCTAssertEqual(sent.sorted(), ["\(SIGHUP):300", "\(SIGHUP):301"],
                       "the background job and the unrelated process must never be signalled")
    }

    func testAKillZmxDidNotConfirmSignalsNothing() throws {
        var sent: [String] = []
        let client = sweepingClient(reply: "cleaned up stale session \(Self.sweptDaemon)") { sent.append("\($0):\($1)") }
        let pane = try XCTUnwrap(ZmxSupport.paneIdentity(fromDaemonName: Self.sweptDaemon))

        XCTAssertEqual(client.killConfirmed(name: Self.sweptDaemon), .staleSocket)
        _ = client.killObservedOrphan(names: [Self.sweptDaemon])
        client.kill(paneIdentities: [pane])

        XCTAssertEqual(sent, [])
    }

    func testEveryKillPathHandsTheHungUpJobWithItsShellToOneResumePass() throws {
        let resumed = ResumeLog()
        let client = sweepingClient(resumed: resumed) { _, _ in }
        let pane = try XCTUnwrap(ZmxSupport.paneIdentity(fromDaemonName: Self.sweptDaemon))

        _ = client.killConfirmed(name: Self.sweptDaemon)
        _ = client.killObservedOrphan(names: [Self.sweptDaemon])
        _ = client.killBatch(names: [Self.sweptDaemon], shells: [Self.sweptDaemon: 100], timeout: 1)
        client.kill(paneIdentities: [pane])

        XCTAssertEqual(resumed.batches.count, 4)
        for batch in resumed.batches {
            XCTAssertEqual(batch.map { $0.shell?.pid }, [100])
            XCTAssertEqual(batch.map { Set($0.job.map(\.pid)) }, [[300, 301]])
        }
    }

    func testTheResumePassReleasesAStoppedJobWithAPendingHangup() throws {
        let catcher = Process()
        catcher.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        // perl runs a caught handler only at a safe point, so a long sleep would hold the hangup behind it
        catcher.arguments = ["-e", "$| = 1; $SIG{HUP} = sub { exit 7 }; print \"ready\\n\"; select(undef, undef, undef, 0.05) while 1"]
        let ready = Pipe()
        catcher.standardOutput = ready
        try catcher.run()
        defer { if catcher.isRunning { Darwin.kill(catcher.processIdentifier, SIGKILL) } }
        var readable = pollfd(fd: ready.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        guard poll(&readable, 1, 60_000) == 1 else { return XCTFail("the process never became ready") }
        XCTAssertEqual(String(decoding: ready.fileHandleForReading.availableData, as: UTF8.self), "ready\n")
        let pid = catcher.processIdentifier
        XCTAssertEqual(Darwin.kill(pid, SIGSTOP), 0)
        let row = { ProcessTable.record(of: pid) }
        let stoppedBy = Date().addingTimeInterval(60)
        while row()?.stopped != true, Date() < stoppedBy { Thread.sleep(forTimeInterval: 0.02) }
        let job = try XCTUnwrap(row())
        XCTAssertTrue(job.stopped)
        XCTAssertEqual(Darwin.kill(pid, SIGHUP), 0)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertTrue(catcher.isRunning, "a stopped process keeps a caught hangup pending")

        ProcessSweeper().resume([Hangup(shell: ProcessRecord(pid: Int32.max - 1, started: 1), job: [job])])

        let endedBy = Date().addingTimeInterval(60)
        while catcher.isRunning, Date() < endedBy { Thread.sleep(forTimeInterval: 0.02) }
        guard !catcher.isRunning else { return XCTFail("the continued process kept running") }
        XCTAssertEqual(catcher.terminationStatus, 7)
    }

    final class ResumeLog: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [[Hangup]] = []
        var batches: [[Hangup]] { lock.withLock { stored } }
        func add(_ batch: [Hangup]) { lock.withLock { stored.append(batch) } }
    }

    func testLeadersAndForegroundJobsAreReadWhileDaemonsAreStoppedAndAnotherSpawnIsStuck() throws {
        let state = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-leaders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let daemons = LiveDaemons(stateDirectory: state)
        defer {
            daemons.stop()
            try? FileManager.default.removeItem(at: state)
        }
        let panes = (0..<5).map { _ in UUID() }
        try daemons.start(paneID: panes[0], command: ["/bin/bash", "--norc", "-ic", "/bin/sleep 611; :"])
        for (index, pane) in panes.enumerated().dropFirst() { try daemons.start(paneID: pane, command: ["/bin/sleep", "\(611 + index)"]) }
        let foreign = ["other", "agterm-notes"]
        for name in foreign { try daemons.start(name: name, command: ["/bin/sleep", "620"]) }
        let names = panes.map(ZmxSupport.daemonName(for:)) + foreign
        var running: [String: pid_t] = [:]
        let deadline = Date().addingTimeInterval(10)
        while running.count < names.count, Date() < deadline {
            for name in names { running[name] = ZmxDaemonForeground.leaderPID(directory: daemons.socketDirectory, name: name) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        XCTAssertEqual(running.count, names.count)
        let expected = running.filter { !foreign.contains($0.key) }
        for pane in panes.dropFirst() { try daemons.suspend(leader: XCTUnwrap(running[ZmxSupport.daemonName(for: pane)])) }
        let client = ZmxClient(executablePath: daemons.zmx.path, socketDirectory: daemons.socketDirectory)
        let shell = try XCTUnwrap(running[ZmxSupport.daemonName(for: panes[0])])
        let sweeper = ProcessSweeper()
        while sweeper.foregroundJob(of: shell)?.isEmpty != false, Date() < deadline { usleep(20_000) }
        let release = try stickSpawn(fifo: state.appendingPathComponent("fifo").path, releasedAfter: 3)
        defer { release() }

        let started = ContinuousClock.now
        XCTAssertEqual(client.sessionLeaderPIDs(), expected)
        let job = try XCTUnwrap(sweeper.foregroundJob(of: shell))
        XCTAssertEqual(job.count, 1)
        XCTAssertNotEqual(job.first?.pid, shell)
        XCTAssertTrue(sweeper.isRunning(job))
        XCTAssertLessThan(started.duration(to: .now), .seconds(2))
    }

    func testAStoppedDaemonStaysReachableHoweverOftenItIsLookedUp() throws {
        let daemons = try makeDaemons()
        let pane = UUID()
        let name = ZmxSupport.daemonName(for: pane)
        try daemons.start(paneID: pane, command: ["/bin/sleep", "631"])
        let shell = try daemons.leaderPID(paneID: pane)
        addTeardownBlock { Darwin.kill(shell, SIGKILL) }
        try daemons.suspend(leader: shell)

        // a full accept queue made zmx list delete a living daemon's socket
        for _ in 0..<129 { _ = ZmxDaemonForeground.leaders(directory: daemons.socketDirectory) }
        XCTAssertEqual(ZmxDaemonForeground.leaders(directory: daemons.socketDirectory), [name: shell])
        XCTAssertEqual(ZmxDaemonForeground.leaderPID(directory: daemons.socketDirectory, name: name), shell)
        XCTAssertEqual(ZmxDaemonForeground.socket(directory: daemons.socketDirectory).foregroundPID(name), shell)
        let connection = try XCTUnwrap(UnixSocket.connected(path: daemons.socketDirectory + "/" + name))
        close(connection)
    }

    func testANewDaemonUnderAnOldNameIsFoundWhileTheOldOneStillRuns() throws {
        let daemons = try makeDaemons()
        let pane = UUID()
        let name = ZmxSupport.daemonName(for: pane)
        try daemons.start(paneID: pane, command: ["/bin/sleep", "632"])
        let old = try daemons.leaderPID(paneID: pane)
        addTeardownBlock { Darwin.kill(old, SIGKILL) }
        XCTAssertEqual(ZmxDaemonForeground.leaders(directory: daemons.socketDirectory), [name: old])

        try FileManager.default.removeItem(atPath: daemons.socketDirectory + "/" + name)
        try daemons.start(paneID: pane, command: ["/bin/sleep", "633"])
        let new = try daemons.leaderPID(paneID: pane)
        addTeardownBlock { Darwin.kill(new, SIGKILL) }
        XCTAssertNotEqual(new, old)
        XCTAssertEqual(Darwin.kill(old, 0), 0)
        XCTAssertEqual(ZmxDaemonForeground.leaders(directory: daemons.socketDirectory), [name: new])
        XCTAssertEqual(ZmxDaemonForeground.leaderPID(directory: daemons.socketDirectory, name: name), new)
    }

    private func makeDaemons() throws -> LiveDaemons {
        let state = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-leaders-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let daemons = LiveDaemons(stateDirectory: state)
        addTeardownBlock { @MainActor in
            daemons.stop()
            try? FileManager.default.removeItem(at: state)
        }
        return daemons
    }

    private func stickSpawn(fifo: String, releasedAfter seconds: TimeInterval) throws -> () -> Void {
        guard mkfifo(fifo, 0o600) == 0 else { throw POSIXError(.EIO) }
        let before = Set(ownChildren())
        let spawned = DispatchGroup()
        DispatchQueue.global().async(group: spawned) {
            _ = try? ForegroundSpawn.run(["/usr/bin/true"], input: .file(fifo), environment: [:])
        }
        let release: @Sendable () -> Void = {
            let writer = open(fifo, O_RDWR | O_NONBLOCK)
            guard writer >= 0 else { return }
            _ = spawned.wait(timeout: .now() + 5)
            close(writer)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: release)
        let deadline = Date().addingTimeInterval(2)
        while Set(ownChildren()).subtracting(before).isEmpty, Date() < deadline { usleep(5000) }
        XCTAssertFalse(Set(ownChildren()).subtracting(before).isEmpty)
        return release
    }

    private func ownChildren() -> [pid_t] {
        var pids = [pid_t](repeating: 0, count: 256)
        let count = proc_listchildpids(getpid(), &pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
        return Array(pids.prefix(max(Int(count), 0)))
    }
}
