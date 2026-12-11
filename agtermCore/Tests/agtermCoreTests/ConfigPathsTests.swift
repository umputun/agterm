import Foundation
import Testing
@testable import agtermCore

struct ConfigPathsTests {
    private let home = URL(fileURLWithPath: "/Users/test")

    @Test func stateDirUsedWhenSetAndNoSetting() {
        let dir = ConfigPaths.configDirectory(setting: nil, stateDir: "/state", home: home)
        #expect(dir.path == "/state/config")
    }

    // MARK: - Cross-shell behavioral tests
    //
    // These run the command exactly as libghostty does (`/bin/sh -c "<cmd>"`). The `vi` fallback is
    // deliberately not exercised behaviorally: a login shell's path_helper reorders PATH so the real,
    // tty-blocking `/usr/bin/vi` would win over a fake one. The golden test above pins it literally instead.

    /// Writes an executable recorder at `<dir>/<name>` that records its first argument to `<dir>/<name>.got`,
    /// returning the script path and the marker URL.
    private func makeRecorder(in dir: URL, named name: String) throws -> (script: String, got: URL) {
        let got = dir.appendingPathComponent("\(name).got")
        let script = dir.appendingPathComponent(name)
        try "#!/bin/sh\nprintf '%s' \"$1\" > \"\(got.path)\"\n".writeExecutable(to: script)
        return (script.path, got)
    }

    private func makeTmp() throws -> URL {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-editorcmd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return tmp
    }

    /// Runs `editorCommand(forPath:)` under `/bin/sh -c` with `overrides` merged onto the process env;
    /// EDITOR/VISUAL are cleared first (so only `overrides` set them) and the login-shell rc is isolated to
    /// `tmp` via HOME/ZDOTDIR/XDG_CONFIG_HOME. Returns the exit status; a nil value in `overrides` removes a key.
    @discardableResult
    private func runEditorCommand(forPath path: String, tmp: URL, env overrides: [String: String?]) throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", ConfigPaths.editorCommand(forPath: path)]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tmp.path
        env["ZDOTDIR"] = tmp.path
        env["XDG_CONFIG_HOME"] = tmp.path
        env.removeValue(forKey: "EDITOR")
        env.removeValue(forKey: "VISUAL")
        for (key, value) in overrides {
            if let value { env[key] = value } else { env.removeValue(forKey: key) }
        }
        proc.environment = env
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    }

    @Test(.enabled(if: ConfigPathsTests.fishPath() != nil,
                   "no non-POSIX login shell (fish) installed — the cross-shell parse assertion is skipped here"))
    func editorCommandWorksUnderNonPosixLoginShell() throws {
        // a non-POSIX login shell (fish) must run the command without choking on `${`.
        let fish = try #require(ConfigPathsTests.fishPath())
        let tmp = try makeTmp(); defer { try? FileManager.default.removeItem(at: tmp) }
        let (editor, got) = try makeRecorder(in: tmp, named: "editor")
        let path = tmp.appendingPathComponent("a b/o'd.conf").path
        let status = try runEditorCommand(forPath: path, tmp: tmp, env: ["SHELL": fish, "EDITOR": editor])
        #expect(status == 0)
        #expect((try? String(contentsOf: got, encoding: .utf8)) == path)
    }

    /// The first installed `fish` binary, or nil — gates the non-POSIX behavioral test above.
    private static func fishPath() -> String? {
        ["/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
