import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

struct ZmxRunnerTests {
    @Test func aUserManagerPutsEachDaemonInItsOwnScope() throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        try FileManager.default.createDirectory(atPath: scratch.runtime + "/systemd", withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: scratch.runtime + "/systemd/private", contents: Data())
        let run = scratch.bin + "/systemd-run"
        FileManager.default.createFile(atPath: run, contents: Data(), attributes: [.posixPermissions: 0o755])

        let placement = ServerPlacement.detect(environment: ["XDG_RUNTIME_DIR": scratch.runtime, "PATH": "/nowhere:" + scratch.bin])

        #expect(placement == .systemdScope(systemdRun: run))
        let prefix = placement.prefix(for: "agterm-abc")
        #expect(prefix.prefix(6) == [run, "--user", "--scope", "--quiet", "--collect", prefix[5]])
        #expect(prefix[5].hasPrefix("--unit=agterm-abc-") && prefix[5].hasSuffix(".scope"))
        #expect(prefix.last == "--")
        #expect(placement.prefix(for: "agterm-abc")[5] != prefix[5])
    }

    @Test(arguments: ["printf 'name=agterm-a\\tclients=0\\nclients=0\\n'", "printf 'name=agterm-a\\tclients=0\\n'; exit 1"])
    func aListingThatIsNotWholeFails(script: String) throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let fake = scratch.bin + "/fake-zmx"
        try writeExecutable(fake, "#!/bin/sh\n\(script)\n")
        let runner = ProcessZmxRunner(zmxPath: fake, socketDirectory: scratch.runtime, placement: .direct, baseEnvironment: [:])

        #expect(throws: (any Error).self) { try runner.list() }
    }

    // a listing read cut short at the collector's grace parsed as no daemons, and the observer ended live sessions
    @Test func aListingWhoseOutputNeverEndedFails() throws {
        let scratch = try ServerScratch()
        defer { scratch.remove() }
        let hold = scratch.root + "/hold"
        FileManager.default.createFile(atPath: hold, contents: Data())
        let fake = scratch.bin + "/fake-zmx"
        try writeExecutable(fake, "#!/bin/sh\n(while [ -e \(hold) ]; do sleep 0.05; done; printf 'name=agterm-a\\tclients=0\\n') &\n")
        let runner = ProcessZmxRunner(zmxPath: fake, socketDirectory: scratch.runtime, placement: .direct, baseEnvironment: [:])

        #expect(throws: (any Error).self) { try runner.list() }
    }
}
