import Darwin
import XCTest

/// End-to-end tests for the multi-window scene: seed `AGTERM_STATE_DIR` with a `windows.json` index +
/// per-window snapshot files, launch the real app, and assert on two oracles — the live window count
/// (`app.windows`) and the persisted index.
///
/// Per-window sidebar content isn't asserted across BOTH windows — the test-only force-sidebar fixup
/// reliably expands only the key window's sidebar — so per-window-store resolution is proven by one
/// seeded workspace rendering plus the two-window count.
///
/// The seed is raw JSON (the UI-test target doesn't link `agtermCore`) matching the `WindowsIndex` and
/// `Snapshot` Codable shapes.
@MainActor
final class MultiWindowUITests: XCTestCase {
    private var app: XCUIApplication!
    private var stateDir: URL!
    /// The control socket the app binds. Kept under NSTemporaryDirectory so it fits `sun_path`'s
    /// ~104-byte limit, like `ControlAPIUITests`.
    private var socketPath: String!
    /// A temp dir the spawned shell writes env-probe marker files into, short-pathed like the socket.
    private var markerDir: URL!
    private var windowAID = UUID()
    private var windowBID = UUID()
    /// The selected session id seeded per window by `seedTwoWindowsWithSelection`.
    private var selectedByWindow: [UUID: UUID] = [:]

    override func setUp() async throws {
        continueAfterFailure = false
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-multiwin-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        socketPath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("agtermm-\(UUID().uuidString.prefix(8)).sock")
        markerDir = URL(fileURLWithPath: (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("agtermm-mark-\(UUID().uuidString.prefix(8))"), isDirectory: true)
        try FileManager.default.createDirectory(at: markerDir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        app?.terminate()
        if let stateDir { try? FileManager.default.removeItem(at: stateDir) }
        if let socketPath { try? FileManager.default.removeItem(atPath: socketPath) }
        if let markerDir { try? FileManager.default.removeItem(at: markerDir) }
    }

    // MARK: - Seeding

    /// Writes `windows.json` marking both seeded windows open, frontmost = window A.
    private func writeIndex() throws {
        let index: [String: Any] = [
            "version": 1,
            "frontmost": windowAID.uuidString,
            "windows": [
                ["id": windowAID.uuidString, "name": "win-a", "isOpen": true],
                ["id": windowBID.uuidString, "name": "win-b", "isOpen": true],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: index)
        try data.write(to: stateDir.appendingPathComponent("windows.json"))
    }

    /// Writes `windows/<id>.json` with TWO sessions in one workspace, selecting the SECOND, and records the
    /// selected id in `selectedByWindow` so the reopen-all test can assert selection survives a relaunch.
    private func writeWindowFileWithSelection(_ id: UUID, workspaceName: String) throws {
        let windowsDir = stateDir.appendingPathComponent("windows", isDirectory: true)
        try FileManager.default.createDirectory(at: windowsDir, withIntermediateDirectories: true)
        let firstSession = UUID()
        let selected = UUID()
        selectedByWindow[id] = selected
        let snapshot: [String: Any] = [
            "version": 1,
            "selectedSessionID": selected.uuidString,
            "workspaces": [[
                "id": UUID().uuidString,
                "name": workspaceName,
                "sessions": [
                    ["id": firstSession.uuidString, "customName": "\(workspaceName)-first", "cwd": NSHomeDirectory()],
                    ["id": selected.uuidString, "customName": "\(workspaceName)-selected", "cwd": NSHomeDirectory()],
                ],
            ]],
        ]
        let data = try JSONSerialization.data(withJSONObject: snapshot)
        try data.write(to: windowsDir.appendingPathComponent("\(id.uuidString).json"))
    }

    /// Seeds two windows (each with a known selected second session) + the index marking both open.
    private func seedTwoWindowsWithSelection() throws {
        try writeWindowFileWithSelection(windowAID, workspaceName: "alpha-ws")
        try writeWindowFileWithSelection(windowBID, workspaceName: "beta-ws")
        try writeIndex()
    }

    /// Reads `selectedSessionID` from a window's per-window snapshot file, or nil if absent.
    private func windowSelectedSessionID(_ id: UUID) -> UUID? {
        let file = stateDir.appendingPathComponent("windows", isDirectory: true)
            .appendingPathComponent("\(id.uuidString).json")
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let str = obj["selectedSessionID"] as? String else { return nil }
        return UUID(uuidString: str)
    }

    private func launch() {
        app = XCUIApplication()
        app.launchEnvironment["AGTERM_STATE_DIR"] = stateDir.path
        app.launchEnvironment["AGTERM_CONTROL_SOCKET"] = socketPath
        app.launchForUITest()
    }

    /// Simulate a quit/relaunch cycle: terminate the running app and relaunch against the SAME state dir
    /// + socket, so the persisted open-set + per-window selection drive the relaunch reopen.
    private func relaunch() {
        app?.terminate()
        launch()
    }

    // MARK: - Oracles

    /// Reads the open-state map (window id → open flag) from `windows.json`.
    private func indexOpenState() -> [UUID: Bool]? {
        let file = stateDir.appendingPathComponent("windows.json")
        guard let data = try? Data(contentsOf: file),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let windows = obj["windows"] as? [[String: Any]] else { return nil }
        var actual: [UUID: Bool] = [:]
        for entry in windows {
            if let idStr = entry["id"] as? String, let id = UUID(uuidString: idStr) {
                actual[id] = (entry["isOpen"] as? Bool) ?? false
            }
        }
        return actual
    }

    /// Polls `windows.json` until its open-state map equals `expected`.
    private func pollIndexOpenState(_ expected: [UUID: Bool], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if indexOpenState() == expected { return true }
            usleep(200_000)
        }
        return false
    }

    /// Polls until the app exposes at least `count` windows. `app.windows` can briefly include
    /// transient/auxiliary windows, so the index file is the authoritative open-set oracle; this is a
    /// liveness check that windows actually materialized.
    private func pollWindowCount(atLeast count: Int, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if app.windows.count >= count { return true }
            usleep(200_000)
        }
        return false
    }

    // MARK: - Tests

    func testReopenAllAfterSimulatedQuitRestoresOpenSetAndSelection() throws {
        try seedTwoWindowsWithSelection()
        let expectedSelection = selectedByWindow

        launch()

        let alpha = app.staticTexts["alpha-ws"]
        let beta = app.staticTexts["beta-ws"]
        XCTAssertTrue(alpha.waitForExistence(timeout: 30) || beta.waitForExistence(timeout: 30),
                      "a seeded window's workspace should render after launch")
        XCTAssertTrue(pollWindowCount(atLeast: 2, timeout: 10), "two windows should open, got \(app.windows.count)")
        XCTAssertTrue(pollIndexOpenState([windowAID: true, windowBID: true], timeout: 10),
                      "both seeded windows should be open after the first launch")
        XCTAssertEqual(windowSelectedSessionID(windowAID), expectedSelection[windowAID],
                       "window A's seeded selection should be intact after launch")
        XCTAssertEqual(windowSelectedSessionID(windowBID), expectedSelection[windowBID],
                       "window B's seeded selection should be intact after launch")

        relaunch()

        XCTAssertTrue(app.staticTexts["alpha-ws"].waitForExistence(timeout: 30)
                      || app.staticTexts["beta-ws"].waitForExistence(timeout: 30),
                      "a seeded window should render after the simulated quit/relaunch")
        XCTAssertTrue(pollWindowCount(atLeast: 2, timeout: 10),
                      "both windows should reopen after the simulated quit, got \(app.windows.count)")
        XCTAssertTrue(pollIndexOpenState([windowAID: true, windowBID: true], timeout: 10),
                      "both windows should be marked open again after the simulated quit/relaunch")
        XCTAssertEqual(windowSelectedSessionID(windowAID), expectedSelection[windowAID],
                       "window A's selected session should survive the simulated quit/relaunch")
        XCTAssertEqual(windowSelectedSessionID(windowBID), expectedSelection[windowBID],
                       "window B's selected session should survive the simulated quit/relaunch")
    }

    // MARK: - Socket client

    /// Open a unix-domain stream socket and connect to `path`, retrying while the server finishes binding.
    private func connect(to path: String) throws -> Int32 {
        let deadline = Date().addingTimeInterval(15)
        var lastErrno: Int32 = 0
        repeat {
            let fd = socket(AF_UNIX, SOCK_STREAM, 0)
            guard fd >= 0 else { throw posixError("socket", errno) }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let pathBytes = path.utf8CString
            withUnsafeMutablePointer(to: &addr.sun_path) { dst in
                dst.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { buf in
                    pathBytes.withUnsafeBufferPointer { src in buf.update(from: src.baseAddress!, count: src.count) }
                }
            }
            let result = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
                }
            }
            if result == 0 { return fd }
            lastErrno = errno
            close(fd)
            usleep(200_000)
        } while Date() < deadline
        throw posixError("connect(\(path))", lastErrno)
    }

    private func posixError(_ op: String, _ code: Int32) -> NSError {
        NSError(domain: "control-socket", code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: "\(op) failed: \(String(cString: strerror(code)))"])
    }
}
