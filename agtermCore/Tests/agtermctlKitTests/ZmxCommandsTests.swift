import ArgumentParser
import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

/// The requests the zmx group builds and the human output it renders. Nothing here talks to a socket:
/// the point is that the CLI cannot send a kill the server would have to refuse, and that a reader can
/// tell a closed window's resting state from a leak.
struct ZmxCommandsTests {
    @Test func killRefusesLocallyRatherThanSendingSomethingTheServerMustReject() throws {
        // parse runs validate, so a bad invocation never reaches the socket at all
        #expect(throws: (any Error).self) { try Zmx.Kill.parse(["--target", "abc", "--pane", "left"]) }
        #expect(throws: (any Error).self) {
            try Zmx.Kill.parse(["--target", "abc", "--pane", "scratch", "--force"])
        }
        // no --target at all: it must not default to the active session the way every other command does
        #expect(throws: (any Error).self) { try Zmx.Kill.parse(["--pane", "left", "--force"]) }
        #expect(throws: (any Error).self) {
            try Zmx.Kill.parse(["--target", "active", "--pane", "left", "--force"])
        }
        #expect(throws: (any Error).self) {
            try Zmx.Kill.parse(["--target", "abc", "--window", "active", "--pane", "left", "--force"])
        }
    }
}
