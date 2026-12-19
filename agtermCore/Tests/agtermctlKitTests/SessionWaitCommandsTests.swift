import ArgumentParser
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct SessionWaitCommandsTests {
    private let run = UUID(uuidString: "CBB5E3D0-7A9B-4C96-9EA2-18B14380DDB1")!
    private let worker = UUID(uuidString: "AAAA1111-0000-4000-8000-000000000001")!
    private let other = UUID(uuidString: "BBBB2222-0000-4000-8000-000000000002")!
    private let window = UUID(uuidString: "CCCC3333-0000-4000-8000-000000000003")!

    private final class FakeApp {
        var eventPages: [Result<ControlResponse, Error>] = []
        var trees: [String: ControlTree]
        var later: ControlTree?
        var laterTreeErrors: [Error] = []
        var windows: [ControlWindowNode]
        var requests: [ControlRequest] = []
        var sleeps: [TimeInterval] = []
        var clock: TimeInterval = 0

        init(trees: [String: ControlTree], windows: [ControlWindowNode]) {
            self.trees = trees
            self.windows = windows
        }

        var dependencies: SessionWaitDependencies {
            SessionWaitDependencies(
                send: { request in
                    self.requests.append(request)
                    switch request.cmd {
                    case .windowList: return ControlResponse(ok: true, result: ControlResult(windows: self.windows))
                    case .tree:
                        if self.requests.filter({ $0.cmd == .tree }).count > 1 {
                            if !self.laterTreeErrors.isEmpty { throw self.laterTreeErrors.removeFirst() }
                            if let later = self.later { return ControlResponse(ok: true, result: ControlResult(tree: later)) }
                        }
                        guard let tree = self.trees[request.args?.window ?? ""] else {
                            return ControlResponse(ok: false, error: "window not open")
                        }
                        return ControlResponse(ok: true, result: ControlResult(tree: tree))
                    default:
                        guard !self.eventPages.isEmpty else { return self.page([]) }
                        return try self.eventPages.removeFirst().get()
                    }
                },
                sleep: { delay in
                    self.sleeps.append(delay)
                    self.clock += delay
                },
                now: { self.clock }
            )
        }

        func page(_ items: [ControlEvent], next: UInt64 = 10) -> ControlResponse {
            ControlResponse(ok: true, result: ControlResult(events: ControlEventBatch(
                run: UUID(uuidString: "CBB5E3D0-7A9B-4C96-9EA2-18B14380DDB1")!, next: next, items: items)))
        }
    }

    private func session(_ id: UUID, status: String? = nil, active: Bool = false) -> ControlSessionNode {
        ControlSessionNode(id: id.uuidString, name: "s", cwd: "/tmp", active: active, split: false, backedByZmx: nil,
                           status: status)
    }

    private func app(worker workerStatus: String? = nil, selected: UUID? = nil) -> FakeApp {
        let sessions = [session(worker, status: workerStatus, active: selected == worker),
                        session(other, status: "completed", active: selected == other)]
        return FakeApp(trees: [window.uuidString: tree(sessions)],
                       windows: [ControlWindowNode(id: window.uuidString, name: "main", open: true, active: true)])
    }

    private func tree(_ sessions: [ControlSessionNode]) -> ControlTree {
        ControlTree(workspaces: [ControlWorkspaceNode(id: UUID().uuidString, name: "w", active: true, sessions: sessions)])
    }

    private func statusEvent(_ seq: UInt64, session id: UUID, _ status: String, previous: String? = nil) -> ControlEvent {
        ControlEvent(seq: seq, ts: 1, kind: .status, session: id.uuidString,
                     payload: ControlEventPayload(name: "s", status: status, previous: previous))
    }

    private func command(_ argv: [String]) throws -> agtermctlKit.Session.Wait {
        try #require(try Agtermctl.parseAsRoot(["session", "wait"] + argv) as? agtermctlKit.Session.Wait)
    }

    @Test func anchorIsTakenBeforeTheTreeIsRead() throws {
        let fake = app(worker: "active")
        fake.eventPages = [.success(fake.page([], next: 7)), .success(fake.page([statusEvent(8, session: worker, "completed")], next: 8))]
        _ = try command(["--target", worker.uuidString, "--until", "completed"]).wait(dependencies: fake.dependencies)
        #expect(fake.requests.map(\.cmd) == [.eventsRead, .windowList, .tree, .eventsRead])
        #expect(fake.requests.first?.args?.after == nil)
        #expect(fake.requests.last?.args?.after == "7")
        #expect(fake.requests.last?.args?.run == run.uuidString)
        #expect(fake.requests.last?.args?.kinds == ["status", "session.closed", "tree.changed"])
    }

    @Test func aSilentChangeIsReadFromTheSessionsWindowTree() throws {
        let fake = app()
        fake.later = tree([session(worker, status: "completed")])
        fake.eventPages = [
            .success(fake.page([])),
            .success(fake.page([ControlEvent(seq: 11, ts: 1, kind: .treeChanged, window: UUID().uuidString)])),
            .success(fake.page([ControlEvent(seq: 12, ts: 1, kind: .treeChanged, window: window.uuidString)])),
        ]
        let outcome = try command(["--target", worker.uuidString, "--until", "completed"]).wait(dependencies: fake.dependencies)
        #expect(outcome == .matched(id: worker, status: .completed))
        #expect(fake.requests.map(\.cmd) == [.eventsRead, .windowList, .tree, .eventsRead, .eventsRead, .tree, .eventsRead])
    }

    @Test func aBatchsStatusesMatchInOrderBeforeItsTreeChangeIsRead() throws {
        let fake = app(worker: "active")
        fake.later = tree([session(worker, status: "completed")])
        fake.eventPages = [
            .success(fake.page([])),
            .success(fake.page([ControlEvent(seq: 11, ts: 1, kind: .treeChanged, window: window.uuidString),
                                statusEvent(12, session: worker, "blocked", previous: "active"),
                                statusEvent(13, session: worker, "completed", previous: "blocked")])),
        ]
        let outcome = try command(["--target", worker.uuidString, "--until", "blocked", "--until", "completed", "--timeout", "1"])
            .wait(dependencies: fake.dependencies)
        #expect(outcome == .matched(id: worker, status: .blocked))
    }

    @Test func aRefusedTreeReadIsRetriedAndEventsQueuedMeanwhileMatchFirst() throws {
        let fake = app()
        fake.later = tree([session(worker, status: "completed")])
        fake.laterTreeErrors = [SocketClientError("connect failed: Connection refused", connectErrno: ECONNREFUSED)]
        fake.eventPages = [
            .success(fake.page([])),
            .success(fake.page([ControlEvent(seq: 11, ts: 1, kind: .treeChanged, window: window.uuidString)])),
            .success(fake.page([statusEvent(12, session: worker, "active", previous: "idle"),
                                statusEvent(13, session: worker, "completed", previous: "active")])),
        ]
        let outcome = try command(["--target", worker.uuidString, "--until", "active", "--until", "completed", "--timeout", "10"])
            .wait(dependencies: fake.dependencies)
        #expect(outcome == .matched(id: worker, status: .active))
        #expect(fake.sleeps == [EventStreamState.firstRetryDelay])
        #expect(fake.requests.map(\.cmd) == [.eventsRead, .windowList, .tree, .eventsRead, .tree, .tree, .eventsRead])
    }

    @Test(arguments: [("completed", "idle", true), ("idle", "active", false)])
    func onlyACompletionIsMatchedByTheChangeLeavingIt(wanted: String, next: String, matches: Bool) throws {
        let fake = app(worker: "active")
        fake.eventPages = [.success(fake.page([])), .success(fake.page([statusEvent(11, session: worker, next, previous: wanted)]))]
        let outcome = try command(["--target", worker.uuidString, "--until", wanted, "--timeout", "1"])
            .wait(dependencies: fake.dependencies)
        #expect(outcome == (matches ? .matched(id: worker, status: .completed) : .timedOut))
    }

    @Test func laterEventForTheSessionMatchesAndOthersAreIgnored() throws {
        let fake = app(worker: "active")
        fake.eventPages = [
            .success(fake.page([])),
            .success(fake.page([statusEvent(11, session: other, "blocked"), statusEvent(12, session: worker, "active")])),
            .success(fake.page([statusEvent(13, session: worker, "blocked", previous: "active")])),
        ]
        let outcome = try command(["--target", worker.uuidString, "--until", "completed", "--until", "blocked"])
            .wait(dependencies: fake.dependencies)
        #expect(outcome == .matched(id: worker, status: .blocked))
    }

    @Test func sessionClosedEndsTheWait() throws {
        let fake = app(worker: "active")
        fake.eventPages = [
            .success(fake.page([])),
            .success(fake.page([ControlEvent(seq: 11, ts: 1, kind: .sessionClosed, session: other.uuidString),
                                ControlEvent(seq: 12, ts: 1, kind: .sessionClosed, session: worker.uuidString)])),
        ]
        let outcome = try command(["--target", worker.uuidString, "--until", "completed"]).wait(dependencies: fake.dependencies)
        #expect(outcome == .closed)
    }

    @Test func deadlinePassesWithoutAMatch() throws {
        let fake = app(worker: "active")
        let outcome = try command(["--target", worker.uuidString, "--until", "completed", "--timeout", "1"])
            .wait(dependencies: fake.dependencies)
        #expect(outcome == .timedOut)
        #expect(fake.sleeps.allSatisfy { $0 <= agtermctlKit.Session.Wait.pollDelay })
        #expect(fake.clock == 1)
    }

    // regression: a timer on the shared global queue starved when its worker threads were all blocked
    @Test func watchdogFiresWhileTheGlobalQueueIsExhausted() throws {
        let probe = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/debug/session-wait-watchdog-probe")
        let stageDir = FileManager.default.temporaryDirectory.appendingPathComponent("watchdog-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stageDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stageDir) }
        let stageLog = stageDir.appendingPathComponent("stages.log")
        FileManager.default.createFile(atPath: stageLog.path, contents: nil)
        let process = Process()
        process.executableURL = probe
        process.environment = ProcessInfo.processInfo.environment.merging(["AGTERM_PROBE_LOG": stageLog.path]) { $1 }
        try process.run()
        let runMs = DispatchTime.now().uptimeNanoseconds / 1_000_000
        let clock = ContinuousClock()
        let started = clock.now
        while process.isRunning, clock.now - started < .seconds(15) { Thread.sleep(forTimeInterval: 0.05) }
        guard process.isRunning else {
            #expect(process.terminationStatus == 0, "exit 1: the watchdog did not fire; exit 3: the global queue was not exhausted")
            return
        }
        let pid = process.processIdentifier
        let elapsed = clock.now - started
        let state = Self.processState(pid)
        let killResult = kill(pid, 0)
        let killErrno = killResult == 0 ? 0 : errno
        let stages = (try? String(contentsOf: stageLog, encoding: .utf8)) ?? "<unreadable>"
        Issue.record("""
            watchdog probe did not exit within 15 s: pid=\(pid) elapsed since run=\(elapsed) \
            isRunning=\(process.isRunning) p_stat=\(state) kill(pid,0)=\(killResult) errno=\(killErrno) \
            runMs=\(runMs) nowMs=\(DispatchTime.now().uptimeNanoseconds / 1_000_000)
            probe stages (uptime ms):
            \(stages)
            """)
        process.terminate()
        let cleanupStarted = clock.now
        while process.isRunning, clock.now - cleanupStarted < .seconds(5) { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { kill(pid, SIGKILL) }
    }

    private static func processState(_ pid: pid_t) -> String {
        #if !canImport(Darwin)
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8) else { return "absent" }
        return stat.split(separator: ")").last.map { "state \($0.split(separator: " ").first ?? "?")" } ?? stat
        #else
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return "sysctl errno \(errno)" }
        guard size > 0 else { return "absent" }
        let names: [Int32: String] = [1: "SIDL", 2: "SRUN", 3: "SSLEEP", 4: "SSTOP", 5: "SZOMB"]
        let stat = Int32(info.kp_proc.p_stat)
        return "\(names[stat] ?? "\(stat)") flags=0x\(String(info.kp_proc.p_flag, radix: 16))"
        #endif
    }
}
