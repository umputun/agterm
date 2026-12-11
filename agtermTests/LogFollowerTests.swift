import os
import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class LogFollowerTests: XCTestCase {
    private var directory: URL!
    private var store: AppStore!
    private var session: Session!
    private var log: URL!
    private var overlay: HtmlOverlay!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-log-follower-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = AppStore(persistence: PersistenceStore(directory: directory.appendingPathComponent("state")))
        let workspace = store.addWorkspace(name: "work")
        session = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        log = directory.appendingPathComponent("app.log")
        try write("a\n")
        overlay = HtmlOverlay(source: .text(path: log.path, line: nil), textLog: TextLog(tail: 50, follow: true))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
    }

    override func tearDown() async throws {
        store.closeSession(session.id)
        try? FileManager.default.removeItem(at: directory)
    }

    private func follower(following: Bool = false, interval: Duration = .seconds(60),
                          read: @escaping LogFollower.Reader = LogFollower.fileReader) -> LogFollower {
        LogFollower(path: log.path, log: TextLog(tail: 50, follow: following), following: following, pageID: overlay.id,
                    store: store, webView: nil, world: .defaultClient, interval: interval, read: read)
    }

    private func write(_ text: String) throws {
        try Data(text.utf8).write(to: log)
    }

    private func append(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: log)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private var report: TextLogReport? { session.htmlOverlay?.logState?.report }

    func testACopyTruncatedLogShowsWhatFollowsTheTruncation() async throws {
        let follower = follower()
        try write("a\nb\nc\n")
        await follower.tick()
        let handle = try FileHandle(forWritingTo: log)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data("d\n".utf8))
        try handle.close()

        await follower.tick()

        XCTAssertEqual(follower.snapshot?.text, "d\n")
    }

    func testAnUnchangedFileIsCheckedWithoutReadingIt() async throws {
        let skipped = OSAllocatedUnfairLock(initialState: 0)
        let follower = follower { path, tail, stamp in
            let result = TextProbe.loadLog(path: path, tail: tail, unchangedFrom: stamp)
            if case .success(nil) = result { skipped.withLock { $0 += 1 } }
            return result
        }
        await follower.tick()

        await follower.tick()
        await follower.tick()

        XCTAssertEqual(skipped.withLock { $0 }, 2)
        XCTAssertEqual(follower.snapshot?.text, "a\n")
    }

    func testStopEndsTheTicks() async throws {
        let follower = follower(following: true, interval: .milliseconds(20))
        follower.onScreen = false
        follower.onScreen = true
        let deadline = Date().addingTimeInterval(5)
        while follower.snapshot == nil, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(follower.snapshot?.text, "a\n")

        follower.stop()
        try append("b\n")
        try await Task.sleep(for: .milliseconds(200))

        XCTAssertEqual(follower.snapshot?.text, "a\n")
    }

    private func stamp(inode: UInt64 = 7, size: Int) -> BoundedFile.FileStamp {
        BoundedFile.FileStamp(device: 1, inode: inode, size: size, modifiedSeconds: size, modifiedNanoseconds: 0)
    }
}
