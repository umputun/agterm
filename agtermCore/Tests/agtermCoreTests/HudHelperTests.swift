import Foundation
import Testing
@testable import agtermCore

// Tests the shipped panel painter `agterm/Resources/hud/hud.sh` by running it against a temp body file and
// reading the escape stream it writes. It reaches the app target's resource on purpose: the script is the
// rendering half of the agtermCore `HudLayout` model, and the three contracts (the header line, the
// rendered body's empty-line separator, the file as the ONLY changing input) only hold if both halves are
// pinned together.
struct HudHelperTests {
    private static var helper: String {
        URL(fileURLWithPath: #filePath)      // …/agtermCore/Tests/agtermCoreTests/HudHelperTests.swift
            .deletingLastPathComponent()     // agtermCoreTests
            .deletingLastPathComponent()     // Tests
            .deletingLastPathComponent()     // agtermCore
            .deletingLastPathComponent()     // repo root
            .appendingPathComponent("agterm/Resources/hud/hud.sh")
            .path
    }

    // a helper process painting into a temp file, so the frames can be read at any point without racing
    // a pipe's EOF.
    private final class Run {
        static let ignoredTermMessage = "hud.sh ignored SIGTERM"
        let bodyFile: URL
        private let dir: URL
        private let outFile: URL
        private let proc = Process()

        init(_ body: String, cols: Int, rows: Int, spinner: HudSpinner? = nil, textColor: String? = nil,
             blockWidth: Int = 0, ownerPid: Int32 = ProcessInfo.processInfo.processIdentifier,
             ignoresTerm: Bool = false) throws {
            let fm = FileManager.default
            dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agterm-hud-\(UUID().uuidString)")
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            bodyFile = dir.appendingPathComponent("body")
            outFile = dir.appendingPathComponent("out")
            try Run.write(body, header: Run.header(grid: (cols, rows), spinner: spinner,
                                                   textColor: textColor, blockWidth: blockWidth, owner: ownerPid),
                          to: bodyFile)
            fm.createFile(atPath: outFile.path, contents: nil)

            proc.executableURL = URL(fileURLWithPath: "/bin/sh")
            // a signal ignored when the shell starts cannot be trapped, so the helper's own TERM trap is inert
            proc.arguments = ignoresTerm
                ? ["-c", "trap '' TERM; exec /bin/sh \"$0\"", HudHelperTests.helper]
                : [HudHelperTests.helper]
            // no LANG/LC_*, which is what a Dock-launched app inherits from launchd: the script's own
            // LC_CTYPE is the only thing making `${#line}` count characters.
            proc.environment = [HudLayout.fileEnvKey: bodyFile.path]
            proc.standardOutput = try FileHandle(forWritingTo: outFile)
            proc.standardError = FileHandle.nullDevice
            try proc.run()
        }

        /// Builds the header by hand rather than through `HudLayout.renderedBody`, so a test can hand the
        /// script a grid no message would produce; the FORMAT still has to match, which is the contract these
        /// tests exist to pin.
        private static func header(grid: (cols: Int, rows: Int), spinner: HudSpinner?, textColor: String?,
                                   blockWidth: Int, owner: Int32) -> String {
            let interval = spinner?.interval ?? HudSpinner.staticInterval
            let frames = (spinner?.frames ?? []).map { " " + $0 }.joined()
            let color = textColor ?? HudLayout.noTextColor
            return "\(grid.cols) \(grid.rows) \(spinner != nil ? 1 : 0) \(owner) \(interval) \(color) \(blockWidth)\(frames)\n"
        }

        private static func write(_ body: String, header: String, to file: URL) throws {
            try (header + body).write(to: file, atomically: true, encoding: .utf8)
        }

        var painted: String { (try? String(contentsOf: outFile, encoding: .utf8)) ?? "" }
        var running: Bool { proc.isRunning }

        func rewrite(_ body: String, cols: Int = 40, rows: Int = 7, spinner: HudSpinner? = nil,
                     textColor: String? = nil, blockWidth: Int = 0,
                     ownerPid: Int32 = ProcessInfo.processInfo.processIdentifier) throws {
            try Run.write(body, header: Run.header(grid: (cols, rows), spinner: spinner,
                                                   textColor: textColor, blockWidth: blockWidth, owner: ownerPid),
                          to: bodyFile)
        }
        func removeBody() throws { try FileManager.default.removeItem(at: bodyFile) }

        func use(_ test: (Run) async throws -> Void) async throws {
            do {
                try await test(self)
            } catch {
                await stop()
                throw error
            }
            await stop()
        }

        @discardableResult
        func wait(polls: Int = 250, until check: (String) -> Bool) async -> String {
            var text = ""
            _ = await Run.poll(polls) {
                text = painted
                return check(text)
            }
            return text
        }

        /// Whether every needle reaches the painted stream before the timeout — the whole assertion for most
        /// of these tests, since the helper writes frames and never rewrites history.
        func paints(_ needles: String...) async -> Bool { await paints(needles) }

        func paints(_ needles: [String]) async -> Bool {
            let text = await wait { painted in needles.allSatisfy(painted.contains) }
            return needles.allSatisfy(text.contains)
        }

        func waitForExit(polls: Int = 250) async -> Bool {
            await Run.poll(polls) { !proc.isRunning }
        }

        // count polls so Linux startup stalls cannot expire a wait before the helper runs
        static func poll(_ polls: Int, until done: () -> Bool) async -> Bool {
            var left = polls
            while !done(), left > 0 {
                try? await Task.sleep(for: .milliseconds(20))
                left -= 1
            }
            return done()
        }

        /// Ends the helper with SIGTERM, and fails the test if that does not work. The fallback then removes
        /// the body file, the helper's own stop, and SIGKILLs as a last resort; every wait is bounded.
        func stop() async {
            defer { try? FileManager.default.removeItem(at: dir) }
            if proc.isRunning { proc.terminate() }
            if await waitForExit(polls: 100) { return }
            Issue.record("\(Run.ignoredTermMessage): pid \(proc.processIdentifier)\n\(await missEvidence())")
            try? removeBody()
            if await waitForExit(polls: 100) { return }
            Issue.record("hud.sh outlived its body file: pid \(proc.processIdentifier)")
            kill(proc.processIdentifier, SIGKILL)
            if await !waitForExit(polls: 100) { Issue.record("hud.sh survived SIGKILL: pid \(proc.processIdentifier)") }
        }

        private func missEvidence() async -> String {
            let first = (painted.utf8.count, Run.processTree(of: proc.processIdentifier))
            try? await Task.sleep(for: .milliseconds(500))
            let second = (painted.utf8.count, Run.processTree(of: proc.processIdentifier))
            return "output \(first.0) -> \(second.0) bytes over 0.5s\n\(first.1)\n\(second.1)"
        }

        private static func processTree(of pid: Int32) -> String {
            let ps = Process()
            ps.executableURL = URL(fileURLWithPath: "/bin/ps")
            ps.arguments = ["-A", "-o", "pid=,ppid=,stat=,pending=,sigmask=,etime=,command="]
            let out = Pipe()
            ps.standardOutput = out
            ps.standardError = FileHandle.nullDevice
            guard (try? ps.run()) != nil else { return "ps failed to start" }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            ps.waitUntilExit()
            let rows = String(decoding: data, as: UTF8.self).split(separator: "\n").filter { row in
                let fields = row.split(separator: " ", maxSplits: 2)
                return fields.count >= 2 && (fields[0] == "\(pid)" || fields[1] == "\(pid)")
            }
            return "PID PPID STAT PENDING BLOCKED ELAPSED COMMAND\n" + rows.joined(separator: "\n")
        }
    }

    #if canImport(Darwin)
    #endif

    @Test func exitsWhenTheBodyFileDisappears() async throws {
        try await Run("bye\n", cols: 40, rows: 7, spinner: .bar).use { run in
            await run.wait { $0.contains("bye") }
            try run.removeBody()
            #expect(await run.waitForExit())
        }
    }

    // pins the fix for the orphan a HARD-killed app used to leave: no teardown deletes the body file and no
    // SIGHUP reaches the pty (its session leader is `login`), so the pid in the header is the only stop.
    @Test func exitsWhenTheOwningProcessIsGone() async throws {
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/bin/sh")
        owner.arguments = ["-c", "while :; do sleep 0.2; done"]
        try owner.run()
        // `Run`'s initializer can throw, which would otherwise leave this sleeper behind for the whole run
        defer { if owner.isRunning { owner.terminate() } }

        try await Run("bye\n", cols: 40, rows: 7, spinner: .bar, ownerPid: owner.processIdentifier).use { run in
            await run.wait { $0.contains("bye") }
            #expect(run.running)

            owner.terminate()
            // waitUntilExit can hang after an await resumes on a different thread
            #expect(await Run.poll(500) { !owner.isRunning })

            #expect(await run.waitForExit())
        }
    }

    #if canImport(Darwin)
    #endif

    #if canImport(Darwin)
    #endif
}
