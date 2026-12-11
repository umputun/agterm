import Foundation
import Testing
@testable import agtermCore

struct TerminalClipboardTests {
    private static let daemon = "agterm-357e181888f34450b5c225bd00239b9b"
    private static let live = ["ZMX_SESSION": daemon, "ZMX_DIR": "/tmp/agterm-zmx-1"]

    private let fixture: Fixture

    init() throws { fixture = try Fixture() }

    @Test func copyClearsTheSessionVariablesAndKeepsTheSocketDirectory() throws {
        let zmx = try fixture.fakeZmx(exitCode: 0)
        let environment = Self.live.merging(["ZMX_SESSION_PREFIX": "work-"]) { _, new in new }

        try TerminalClipboard.copy(Data("hello".utf8), clientPath: nil, environment: environment, zmx: zmx)

        #expect(try fixture.environment() == ["ZMX_DIR=/tmp/agterm-zmx-1", "ZMX_SESSION=", "ZMX_SESSION_PREFIX="])
    }

    @Test func aZmxThatExitsWithoutReadingStdinStillReportsItsStatus() throws {
        let zmx = try fixture.fakeZmx(exitCode: 4, readsStdin: false)
        let text = Data(count: 1024 * 1024)

        #expect(throws: TerminalClipboard.Failure.printFailed(status: 4, stderr: "")) {
            try TerminalClipboard.copy(text, clientPath: nil, environment: Self.live, zmx: zmx)
        }
    }
}

private struct Fixture {
    let root: URL
    private var args: URL { root.appendingPathComponent("args") }
    private var input: URL { root.appendingPathComponent("stdin") }
    private var env: URL { root.appendingPathComponent("env") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-clipboard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func bundle(withZmx: Bool) throws -> (client: String, zmx: String) {
        let macOS = root.appendingPathComponent("agterm.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let client = macOS.appendingPathComponent("agtermctl")
        try Data().write(to: client)
        let zmx = macOS.appendingPathComponent("zmx")
        if withZmx { try script(at: zmx, body: "exit 0") }
        return (client.path, zmx.path)
    }

    func fakeZmx(exitCode: Int32, stderr: String? = nil, readsStdin: Bool = true) throws -> String {
        let read = readsStdin ? "cat > '\(input.path)'" : ""
        let complain = stderr.map { "printf '%s\\n' '\($0)' >&2" } ?? ""
        return try script(at: root.appendingPathComponent("zmx"), body: """
        printf '%s\\n' "$@" > '\(args.path)'
        env | grep '^ZMX_' | sort > '\(env.path)'
        \(read)
        \(complain)
        exit \(exitCode)
        """)
    }

    func arguments() throws -> [String] { try lines(of: args) }

    func environment() throws -> [String] { try lines(of: env) }

    func stdin() throws -> Data { try Data(contentsOf: input) }

    func zmxWasCalled() -> Bool { FileManager.default.fileExists(atPath: args.path) }

    private func lines(of file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @discardableResult
    private func script(at file: URL, body: String) throws -> String {
        try "#!/bin/sh\n\(body)\n".writeExecutable(to: file)
        return file.path
    }
}
