import Foundation
import Testing
@testable import agtermCore

@MainActor
final class SshConnectionPoolTests {
    private var ran: [[String]] = []
    private var alive: Set<String> = []
    private var startStatus: Int32 = 0
    private var gate: CheckedContinuation<Void, Never>?
    private var holdStarts = false
    private var holdChecks = false
    private var gateOpen = false
    private var startLog: String?

    private func pool(key: String = "window-1", root: String = "/tmp/agterm-ssh-501") -> SshConnectionPool {
        SshConnectionPool(host: "box", root: root, key: key) { [weak self] argv in
            guard let self else { return 255 }
            ran.append(argv)
            let path = argv.joined(separator: " ").components(separatedBy: "ControlPath=").last?
                .components(separatedBy: CharacterSet(charactersIn: " '")).first ?? ""
            if argv.contains("check") {
                if holdChecks, !gateOpen { await withCheckedContinuation { gate = $0 } }
                return alive.contains(path) ? 0 : 255
            }
            if holdStarts, !gateOpen, gate == nil { await withCheckedContinuation { gate = $0 } }
            if let startLog { try? Self.append(startLog, to: path + ".log") }
            if startStatus == 0 { alive.insert(path) }
            return startStatus
        }
    }

    private var starts: Int { ran.filter { $0.first == "/bin/sh" }.count }

    private func checked(_ path: String) -> Bool {
        ran.contains { $0.contains("check") && $0.contains("ControlPath=" + path) }
    }

    private func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    // bounded by retries, not wall time: the Linux start-of-run scheduling stall outlasts any short deadline
    private func held() async -> Bool {
        for _ in 0..<1000 where gate == nil { await Task.yield() }
        return gate != nil
    }

    private static func append(_ text: String, to path: String) throws {
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        let handle = try #require(FileHandle(forWritingAtPath: path))
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((text + "\n").utf8))
    }

    private func openGate() {
        gateOpen = true
        gate?.resume()
        gate = nil
    }

    @Test func aColdOpenStartsEachConnectionOnceHoweverManyUsersArrive() async {
        let pool = pool()

        for index in 0..<20 {
            pool.lease("pane:\(index)")
            pool.lease("present:\(index)")
        }
        await settle()

        #expect(pool.load == [8, 8, 8, 8, 8])
        #expect(starts == 5)
    }

    @Test func aReattachInAFullSlotWhoseConnectionDiedBringsThatConnectionBack() async {
        let pool = pool()
        let paths = (0..<8).map { pool.lease("pane:\($0)") }
        await settle()
        alive.remove(paths[0])
        let probe = pool.leaseOnce()
        await settle()
        let afterProbe = starts

        let reattach = pool.lease("pane:3")
        await settle()

        #expect(probe.path != paths[0])
        #expect(afterProbe == 2)
        #expect(reattach == paths[0])
        #expect(alive.contains(paths[0]))
        #expect(starts == 3)
    }

    @Test func aConnectionThatFinishesStartingAfterCloseIsEndedAtOnce() async {
        let pool = pool()
        holdStarts = true
        let path = pool.lease("catalog")
        #expect(await held())

        _ = pool.close()
        openGate()
        await settle()

        #expect(starts == 1)
        #expect(ran.last == SshConnectionPool.exitCommand(host: "box", path: path))
    }

    @Test func anAgentRefusalHoldsEveryStartUntilResumeAndNothingElseDoes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pool-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let pool = pool(root: root)
        let refusal = "sign_and_send_pubkey: signing failed for ECDSA \"key\" from agent: agent refused operation\n"
            + "user@box: Permission denied (publickey)."
        let live = pool.lease("catalog")
        #expect(await pool.ready(live))
        startStatus = 255
        var user = 0
        while pool.load.count < 2 {
            pool.lease("pane:\(user)")
            user += 1
        }
        let path = pool.leaseOnce().path
        await settle()
        try Self.append(refusal, to: path + ".log")
        startLog = "ssh: connect to host box port 22: Operation timed out"

        #expect(await !pool.ready(path))
        #expect(!pool.paused)
        startLog = refusal
        #expect(await !pool.ready(path))
        #expect(pool.paused)
        let refused = starts
        pool.lease("pane:new")
        #expect(await !pool.ready(pool.leaseOnce().path))
        #expect(await pool.ready(live))
        await settle()
        #expect(starts == refused)

        pool.resume()
        startStatus = 0
        #expect(await pool.ready(path))
        #expect(starts == refused + 1)
    }

    // #1298: cold slots started their masters together, so a Touch ID agent got several signing requests at once
    @Test func coldConnectionsLogInOneAtATimeSoARefusalStopsTheRest() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pool-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let pool = pool(root: root)
        holdStarts = true
        startStatus = 255
        startLog = "sign_and_send_pubkey: signing failed for ECDSA \"key\" from agent: agent refused operation\n"
            + "user@box: Permission denied (publickey)."

        let first = pool.lease("pane:0")
        for index in 1..<SshConnectionPool.channelsPerConnection { pool.lease("pane:\(index)") }
        let second = pool.lease("pane:\(SshConnectionPool.channelsPerConnection)")
        #expect(await held())
        for _ in 0..<1000 where !checked(second) { await Task.yield() }
        await settle()
        #expect(first != second)
        #expect(checked(second))
        #expect(starts == 1)

        openGate()
        #expect(await !pool.ready(first))
        #expect(await !pool.ready(second))
        #expect(pool.paused)
        #expect(starts == 1)
    }

    @Test func theConnectionStartsDetachedFromTheRunnersPipes() {
        let command = SshConnectionPool.startCommand(host: "box", path: "/tmp/p-0")

        #expect(command.prefix(2) == ["/bin/sh", "-c"])
        #expect(command[2].hasSuffix(" </dev/null >/dev/null 2>&1"))
        #expect(command[2].contains("ControlPersist=60"))
        #expect(command[2].contains("'-f' '-N' '-M'"))
    }

    // regression: a killed master leaves its socket, and ssh -M then runs without multiplexing
    @Test func aStartRemovesTheSocketADeadConnectionLeft() {
        let command = SshConnectionPool.startCommand(host: "box", path: "/tmp/p-0")

        #expect(command[2].hasPrefix("rm -f '/tmp/p-0'; "))
        #expect(command[2].components(separatedBy: "; exec ").count == 2)
    }

    // regression: panes joined to a master ignore their own keepalive, so a master without one never notices a dead link
    @Test(arguments: zip(["serveraliveinterval 0", "serveraliveinterval 15", ""], [true, false, false]))
    func theSharedConnectionGetsKeepAliveOnlyWhenTheUsersConfigSetsNone(config: String, added: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("pool-keepalive-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("calls")
        try """
        #!/bin/sh
        printf '%s\\n' "$*" >> '\(log.path)'
        if [ "$1" = -G ]; then printf '%s\\n' '\(config)'; fi
        """.writeExecutable(to: directory.appendingPathComponent("ssh"))
        let command = SshConnectionPool.startCommand(host: "box", path: directory.appendingPathComponent("p-0").path)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.environment = ["PATH": directory.path + ":/usr/bin:/bin"]
        try process.run()
        process.waitUntilExit()

        let calls = try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
        #expect(calls.count == 2)
        #expect(calls.first?.hasPrefix("-G -N -o BatchMode=yes") == true, "the check sees the master's own options")
        #expect(calls.last?.hasPrefix("-f -N -M") == true)
        #expect(calls.last?.contains("-o ServerAliveInterval=5 -o ServerAliveCountMax=2 box") == added)
    }
}
