import agtermCore
import XCTest
@testable import agterm

@MainActor
final class GhosttySurfaceViewTitleTests: XCTestCase {
    func testTitleIsSanitizedBeforeTheCwdComparison() {
        let (session, view) = makeView()

        view.applyPwd("/tmp/repo")
        view.applyTitle("/tmp/\u{7}repo")

        XCTAssertNil(session.oscTitle)
    }

    func testScratchPwdReachesOnlyTheScratchCwd() {
        let session = Session(initialCwd: "/tmp/start")
        let view = GhosttySurfaceView(workingDirectory: session.initialCwd)
        view.watermarkSession = session
        session.scratchSurface = view

        view.applyPwd("/tmp/start/\u{7}docs")

        XCTAssertEqual(session.scratchCwd, "/tmp/start/docs")
        XCTAssertNil(session.currentCwd)
        XCTAssertNil(session.splitCwd)
        XCTAssertEqual(session.displayName, "start")
    }

    private func makeView(split: Bool = false) -> (Session, GhosttySurfaceView) {
        let session = Session(initialCwd: "/tmp/start")
        let view = GhosttySurfaceView(workingDirectory: session.initialCwd)
        view.session = session
        view.isSplitPane = split
        return (session, view)
    }
}
