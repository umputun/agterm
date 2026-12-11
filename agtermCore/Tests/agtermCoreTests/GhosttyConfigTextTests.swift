import Foundation
import Testing
@testable import agtermCore

struct GhosttyConfigTextTests {
    private static func commands(loading paths: [String], files: [String: String]) -> [String] {
        GhosttyConfigText.keyValues(loading: paths, home: "/home/me") { files[$0] }
            .filter { $0.key == "command" }.map(\.value)
    }

    @Test func anIncludeCycleLoadsEachIncludeOnce() {
        let files = [
            "/cfg/main.conf": "config-file = loop.conf",
            "/cfg/loop.conf": "command = loop\nconfig-file = loop.conf",
        ]
        #expect(Self.commands(loading: ["/cfg/main.conf"], files: files) == ["loop"])
    }
}
