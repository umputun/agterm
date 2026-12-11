import Foundation
import Testing
@testable import agtermCore

struct SessionHostTests {
    @Test func placementMarksPanesRootedOnAHostOtherThanTheCurrentOneAsStale() {
        let roots = SessionHost.Roots(hosts: [20, 21], current: .running(20))
        let cases: [(SessionHost.ResponsibleProcess, SessionHost.Placement)] = [
            (.live(20), .init(attribution: .supervisor, staleHost: false)),
            (.live(21), .init(attribution: .supervisor, staleHost: true)),
            (.live(30), .init(attribution: .app, staleHost: false)),
            (.live(40), .init(attribution: .unknown, staleHost: false)),
            (.dead, .init(attribution: .orphaned, staleHost: false)),
        ]
        for (responsible, expected) in cases {
            #expect(SessionHost.place(leader: 10, responsible: responsible, roots: roots, appPid: 30) == expected)
        }
        let noCurrent = SessionHost.Roots(hosts: [21], current: .absent)
        #expect(SessionHost.place(leader: 10, responsible: .live(21), roots: noCurrent, appPid: 30)
            == .init(attribution: .supervisor, staleHost: true))
    }

    private let hello = SessionHost.Hello(bundleID: "com.umputun.agterm", bundlePath: "/Applications/agterm.app")

    @Test func helloUsesTheDocumentedWireKeys() throws {
        let frame = try SessionHost.encodeFrame(SessionHost.Request.hello(hello))
        let object = try #require(JSONSerialization.jsonObject(with: frame) as? [String: [String: Any]])
        let body = try #require(object["hello"])

        #expect(Set(object.keys) == ["hello"])
        #expect(body["protocol"] as? Int == 1)
        #expect(body["bundleID"] as? String == "com.umputun.agterm")
        #expect(body["bundlePath"] as? String == "/Applications/agterm.app")
        #expect(body["pid"] == nil)
        #expect(try SessionHost.decodeFrame(SessionHost.Request.self, from: frame) == .hello(hello))
    }

    @Test func ensurePreservesArgumentsAndEnvironmentInOneLine() throws {
        let ensure = SessionHost.Ensure(
            name: "agterm-test", argv: ["/Applications/My App.app/zmx", "attach", "agterm-test", "/bin/zsh", "-lic", "echo 'a b'"],
            cwd: "/Users/test/my project", env: ["MULTILINE": "first\nsecond", "QUOTED": "a\"b\\c", "EMPTY": ""], rows: 40, cols: 120)
        let frame = try SessionHost.encodeFrame(SessionHost.Request.ensure(ensure))

        #expect(frame.last == 0x0A)
        #expect(frame.filter { $0 == 0x0A }.count == 1)
        #expect(try SessionHost.decodeFrame(SessionHost.Request.self, from: frame) == .ensure(ensure))
        let object = try #require(JSONSerialization.jsonObject(with: frame) as? [String: [String: Any]])
        #expect(object["ensure"]?["argv"] as? [String] == ensure.argv)
        #expect(object["ensure"]?["env"] as? [String: String] == ensure.env)
        #expect(object["ensure"]?["rows"] as? Int == 40)
        #expect(object["ensure"]?["cols"] as? Int == 120)
    }

    @Test func responseVariantsUseTheDocumentedEnvelopes() throws {
        let responses: [(String, SessionHost.Response)] = [
            ("hello", .hello(.init(bundleID: hello.bundleID, bundlePath: hello.bundlePath, pid: 4242))),
            ("ok", .ok(.init(state: .existing, leaderPid: 12345))),
            ("ok", .ok(.init(state: .created, leaderPid: 12346))),
            ("error", .error(.init(stage: .before, message: "invalid cwd"))),
            ("error", .error(.init(stage: .started, message: "timeout\nwaiting for leader"))),
        ]
        for (key, response) in responses {
            let frame = try SessionHost.encodeFrame(response)
            let object = try #require(JSONSerialization.jsonObject(with: frame) as? [String: [String: Any]])
            #expect(Set(object.keys) == [key])
            #expect(try SessionHost.decodeFrame(SessionHost.Response.self, from: frame) == response)
        }
        let ready = Data("{\"ok\":{\"state\":\"created\",\"leaderPid\":12345}}\n".utf8)
        #expect(try SessionHost.decodeFrame(SessionHost.Response.self, from: ready) == .ok(.init(state: .created, leaderPid: 12345)))
    }

    @Test(arguments: ["", "0a1b2c3d4e5f", "0a1b2c3d4e5f-", "0A1B2C3D4E5F-1", "0a1b2c3d4e5-1", "0a1b2c3d4e5fa-1",
                      "0a1b2c3d4e5g-1", "0a1b2c3d4e5f--1", "0a1b2c3d4e5f-12345678901", "0a1b2c3d4e5f-1-2",
                      "../../etc-1", "0a1b2c3d4e5f-١"])
    func malformedEndpointKeysAreRejected(_ key: String) {
        #expect(throws: SessionHost.Rejection.invalidEndpointKey) {
            try SessionHost.paths(socketDirectory: "/tmp/agterm-zmx-test", key: key)
        }
    }

    @Test func handshakeUsesBundleIdentityAndSupportedProtocol() {
        #expect(SessionHost.handshakeAccepts(local: hello, remote: .init(bundleID: hello.bundleID, bundlePath: hello.bundlePath, pid: 42)))
        #expect(!SessionHost.handshakeAccepts(local: hello, remote: .init(bundleID: "com.umputun.agterm.debug", bundlePath: hello.bundlePath)))
        #expect(!SessionHost.handshakeAccepts(local: hello, remote: .init(bundleID: hello.bundleID, bundlePath: "/Other/agterm.app")))
        #expect(!SessionHost.handshakeAccepts(local: hello, remote: .init(bundleID: hello.bundleID, bundlePath: hello.bundlePath, protocolVersion: 2)))
        #expect(!SessionHost.handshakeAccepts(local: hello, remote: .init(bundleID: hello.bundleID, bundlePath: "agterm.app")))
    }

    #if os(macOS)
    #endif
}
