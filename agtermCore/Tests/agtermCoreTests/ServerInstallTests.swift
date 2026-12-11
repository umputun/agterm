import Foundation
import Testing
@testable import agtermCore

struct ServerInstallTests {
    private let digest = String(repeating: "ab", count: 32)

    @Test(arguments: [
        "abc  a.tar.gz\n",
        "\(String(repeating: "zz", count: 32))  a.tar.gz\n",
        "\(String(repeating: "ab", count: 32)) a.tar.gz\n",
        "\(String(repeating: "ab", count: 32))\n",
    ])
    func aMalformedLineIsAnErrorEvenBesideAGoodOne(_ bad: String) {
        #expect(throws: ServerInstall.Failure.self) {
            try ServerInstall.checksum(for: "a.tar.gz", in: "\(digest)  a.tar.gz\n" + bad)
        }
    }

    @Test func anOptionLookingDestinationIsRefused() {
        #expect(throws: TerminfoInstall.Failure.invalidDestination) {
            try ServerInstall.probeCommand(TerminfoInstall.Connection(destination: "-oProxyCommand=x"))
        }
    }

    #if os(macOS)
    @Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/tcsh"])
    func theUnpackSwapsInTheTarballUnderEveryLoginShell(_ shell: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("server-unpack-\(UUID().uuidString)")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let remote = try #require(ServerInstall.unpackCommand(TerminfoInstall.Connection(destination: "box")).last)

        for (name, body) in [("old", "first"), ("install.sh", "second")] {
            let stage = root.appendingPathComponent("stage-\(name)")
            try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            try Data(body.utf8).write(to: stage.appendingPathComponent(name))
            let tarball = root.appendingPathComponent("\(name).tar.gz")
            #expect(try Self.exec("/usr/bin/tar", ["-C", stage.path, "-czf", tarball.path, "."], stdin: nil, home: home) == 0)
            #expect(try Self.exec(shell, ["-c", remote], stdin: tarball, home: home) == 0)
        }

        let lib = home.appendingPathComponent(".local/lib")
        #expect(try FileManager.default.contentsOfDirectory(atPath: lib.path) == ["agterm-server"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: lib.appendingPathComponent("agterm-server").path) == ["install.sh"])
    }

    private static func exec(_ executable: String, _ arguments: [String], stdin: URL?, home: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        if let stdin { process.standardInput = try FileHandle(forReadingFrom: stdin) }
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
    #endif
}
