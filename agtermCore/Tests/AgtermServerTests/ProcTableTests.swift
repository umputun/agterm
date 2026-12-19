import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

struct ProcTableTests {
    @Test func aStatLineWhoseNameTheKernelCutMidCharacterStillParses() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("stat-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: path) }
        var bytes = Data("100 (abcdefghijklm".utf8) + Data([0xE2, 0x82])
        bytes += Data(") S 10 100 100 34816 120 4194560 1 0 0 0 0 0 0 0 20 0 1 0 98765 1000 10".utf8)
        #expect(FileManager.default.createFile(atPath: path, contents: bytes))

        let line = try #require(ProcFile.text(atPath: path))

        #expect(ProcDaemon.row(pid: 100, stat: line) == ZmxDaemonLeader.Row(parent: 10, ownsTerminal: true, foreground: 120))
        #expect(ProcProcessTable.record(pid: 100, stat: line)?.foreground == 120)
        #expect(ProcProcessTable.record(pid: 100, stat: line)?.started == 98765)
        #expect(ProcCwd.parseForegroundGroup(line) == 120)
        #expect(ProcFile.text(atPath: path + "-missing") == nil)
    }

    private let target = ProcDaemon.Target(name: "agterm-a", directory: "/run/zmx", executable: "/opt/zmx", launchedAt: 500)

    private func daemon(_ pid: Int32, executable: String = "/opt/zmx", directory: String = "/run/zmx", started: Int64 = 600,
                        child: Int32) -> ProcDaemon.Process {
        ProcDaemon.Process(pid: pid, argv: { [executable, "attach", "--detached", "agterm-a", "/bin/zsh"] },
                           environment: { ["HOME=/root", "ZMX_DIR=\(directory)"] }, started: { started }, children: { [child] })
    }

    private func shellRow(of daemons: [Int32: Int32]) -> (Int32) -> ZmxDaemonLeader.Row? {
        { child in daemons[child].map { ZmxDaemonLeader.Row(parent: $0, ownsTerminal: true, foreground: child) } }
    }

    @Test func aDaemonStartedBeforeTheLaunchStillRunningItsShellDoesNotHideTheNewOne() {
        let processes = [daemon(10, started: 400, child: 100), daemon(20, child: 200)]

        #expect(ProcDaemon.select(processes, target: target, row: shellRow(of: [100: 10, 200: 20])) == 200)
    }

    private func named(_ pid: Int32, _ name: String, directory: String = "/run/zmx", started: Int64 = 600,
                       child: Int32) -> ProcDaemon.Process {
        ProcDaemon.Process(pid: pid, argv: { ["/opt/zmx", "attach", "--detached", name, "/bin/zsh"] },
                           environment: { ["ZMX_DIR=\(directory)"] }, started: { started }, children: { [child] })
    }

    @Test func leadersMapEveryDaemonOfThisDirectoryAndExecutableScratchesIncluded() {
        let scratch = ZmxSupport.scratchDaemonName(for: UUID())
        let processes = [named(10, "agterm-a", child: 100), named(20, scratch, child: 200),
                         named(30, "agterm-b", directory: "/run/other", child: 300), daemon(40, executable: "/usr/bin/zmx", child: 400)]

        let leaders = ProcDaemon.collect(processes, directory: "/run/zmx", executable: "/opt/zmx",
                                         row: shellRow(of: [100: 10, 200: 20, 300: 30, 400: 40]))

        #expect(leaders == ["agterm-a": 100, scratch: 200])
    }

    @Test func leadersSkipTheTransientCreatorSoItNeverShadowsItsDaemon() {
        let creator = ProcDaemon.Process(pid: 5, argv: { ["/opt/zmx", "attach", "--detached", "agterm-a"] },
                                         environment: { ["ZMX_DIR=/run/zmx"] }, started: { 900 }, children: { [10] })
        let rows: (Int32) -> ZmxDaemonLeader.Row? = { pid in
            pid == 10 ? ZmxDaemonLeader.Row(parent: 5, ownsTerminal: false, foreground: 0)
                : pid == 100 ? ZmxDaemonLeader.Row(parent: 10, ownsTerminal: true, foreground: 100) : nil
        }

        #expect(ProcDaemon.collect([creator, named(10, "agterm-a", child: 100)], directory: "/run/zmx", executable: "/opt/zmx",
                                   row: rows) == ["agterm-a": 100])
    }

    @Test func aZmxPathSpelledThroughASymlinkStillFindsDaemonsStartedFromItsTarget() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("proctable-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let binary = directory + "/zmx", link = directory + "/zmx-link"
        #expect(FileManager.default.createFile(atPath: binary, contents: Data()))
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: binary)
        let started = ProcDaemon.Process(pid: 10, argv: { [binary, "attach", "--detached", "agterm-a", "/bin/zsh"] },
                                         environment: { ["ZMX_DIR=/run/zmx"] }, started: { 600 }, children: { [100] })
        let relative = ProcDaemon.Process(pid: 20, argv: { ["zmx", "attach", "--detached", "agterm-b", "/bin/zsh"] },
                                          environment: { ["ZMX_DIR=/run/zmx"] }, started: { 600 }, children: { [200] })
        let target = ProcDaemon.Target(name: "agterm-a", directory: "/run/zmx", executable: link, launchedAt: 500)

        #expect(ProcDaemon.collect([started, relative], directory: "/run/zmx", executable: link,
                                   row: shellRow(of: [100: 10, 200: 20])) == ["agterm-a": 100])
        #expect(ProcDaemon.select([started], target: target, row: shellRow(of: [100: 10])) == 100)
    }
}
