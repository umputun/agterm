import AppKit
import XCTest
import agtermCore
@testable import agterm

@MainActor
final class OpenCodeHookInstallationTests: XCTestCase {
    private var directory: URL!
    private var home: URL!
    private var scripts: URL!
    private var environment: [String: String]!
    private var clickedChoice = false
    private var v1Path: String { home.appendingPathComponent(".config/opencode/plugins/agterm-status.js").path }
    private var v2Path: String { home.appendingPathComponent(".config/opencode/plugins/agterm-v2/tui.js").path }

    override func setUp() async throws {
        try await super.setUp()
        let fm = FileManager.default
        directory = fm.temporaryDirectory.appendingPathComponent("opencode-install-\(UUID().uuidString)")
        home = directory.appendingPathComponent("home")
        let bin = directory.appendingPathComponent("bin")
        try fm.createDirectory(at: home.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let command = bin.appendingPathComponent("opencode")
        try "#!/bin/sh\nprintf 'unknown-version\\n'\n".write(to: command, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: command.path)
        try "export PATH=\(CommandRestore.shellQuotedLine([bin.path]))\n"
            .write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        environment = ["PATH": bin.path, "HOME": home.path, "ZDOTDIR": home.path, "SHELL": "/bin/zsh"]
        scripts = try XCTUnwrap(Bundle.main.resourceURL).appendingPathComponent("agent-status")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory)
        try await super.tearDown()
    }

    func testV2PreservesAnUnmarkedV1Plugin() async throws {
        let contents = "export const UserPlugin = async () => ({});\n"
        let legacy = try writeV1Plugin(contents)
        let outcome = try await install(choosing: "OpenCode v2")

        XCTAssertEqual(outcome, .v1CleanupUserOwned(path: v1Path))
        XCTAssertTrue(outcome.isWarning)
        XCTAssertTrue(outcome.text.contains("user-owned"))
        XCTAssertTrue(outcome.text.contains("left untouched"))
        XCTAssertEqual(try String(contentsOf: legacy, encoding: .utf8), contents)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/opencode/plugins/agterm-v2/tui.js").path))
    }

    func testFallbackPreservesAUserOwnedPlugin() async throws {
        let legacy = try writeV1Plugin()
        let destination = home.appendingPathComponent(".config/opencode/plugins/agterm-v2/tui.js")
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = "export default { id: 'user-plugin', setup() {} };\n"
        try existing.write(to: destination, atomically: true, encoding: .utf8)
        let outcome = try await install(choosing: "OpenCode v2")

        XCTAssertEqual(outcome, .userOwned(.v2, path: v2Path))
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), existing)
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.path))
    }

    private func writeV1Plugin(_ contents: String = "// agterm-opencode-status-plugin\nexport const AgtermStatusPlugin = async () => ({});\n") throws -> URL {
        let legacy = home.appendingPathComponent(".config/opencode/plugins/agterm-status.js")
        try FileManager.default.createDirectory(at: legacy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: legacy, atomically: true, encoding: .utf8)
        return legacy
    }

    private func install(choosing button: String?) async throws -> AgentHooksInstaller.OpenCodeResult {
        clickedChoice = false
        let timer = Timer(timeInterval: 0.02, target: self, selector: #selector(clickChoice(_:)),
                          userInfo: ["button": button ?? "Skip OpenCode", "deadline": Date().addingTimeInterval(10)] as [String: Any], repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        defer { timer.invalidate() }
        let probe = await OpenCodeEnvironmentProbe.detect(environment: environment)
        let outcome = try AgentHooksInstaller.installOpenCodePlugin(home: home, scriptDirectory: scripts, probe: probe)
        XCTAssertEqual(clickedChoice, button != nil, "manual selection should occur only when detection fails")
        return outcome
    }

    @objc private func clickChoice(_ timer: Timer) {
        guard let info = timer.userInfo as? [String: Any], let title = info["button"] as? String,
              let deadline = info["deadline"] as? Date else { return }
        if let root = NSApp.modalWindow?.contentView, let button = findButton(title: title, in: root) {
            timer.invalidate()
            clickedChoice = true
            button.performClick(nil)
        } else if NSApp.modalWindow != nil && Date() >= deadline {
            timer.invalidate()
            XCTFail("OpenCode version button not found: \(title)")
            NSApp.abortModal()
        }
    }

    private func findButton(title: String, in view: NSView) -> NSButton? {
        if let button = view as? NSButton, button.title == title { return button }
        for child in view.subviews {
            if let button = findButton(title: title, in: child) { return button }
        }
        return nil
    }
}
