#if !os(iOS)
import Foundation
import Testing
@testable import agtermCore

@Suite struct PairingInviteTests {
    static let privateKey = """
    -----BEGIN OPENSSH PRIVATE KEY-----
    b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAAAMwAAAAtzc2gtZW
    QyNTUxOQAAACA6syWosz8iBLlkmsiVmQ+ixXnrCm0Fw3S5TH8koLK2QgAAAIjIhbFIyIWx
    SAAAAAtzc2gtZWQyNTUxOQAAACA6syWosz8iBLlkmsiVmQ+ixXnrCm0Fw3S5TH8koLK2Qg
    AAAEAtBrigA88LXhvB+7ojwvVOZMzKXX963M/8RL75JtXWxDqzJaizPyIEuWSayJWZD6LF
    eesKbQXDdLlMfySgsrZCAAAAAAECAwQF
    -----END OPENSSH PRIVATE KEY-----

    """
    static let publicKey = "AAAAC3NzaC1lZDI1NTE5AAAAIDqzJaizPyIEuWSayJWZD6LFeesKbQXDdLlMfySgsrZC"
    static let seed = "LQa4oAPPC14bwfu6I8L1TmTMyl1/etzP/ES++SbV1sQ="

    @Test func makeInviteReadsWhatSshKeygenWroteAndRemovesIt() throws {
        let written = LockedPath()
        let identity = HostIdentity(user: "me", home: "/nonexistent") { argv in
            guard argv.first == "ssh-keygen", let path = argv.last else { return nil }
            written.set(path)
            try? Data(Self.privateKey.utf8).write(to: URL(fileURLWithPath: path))
            return .init(status: 0, stdout: Data())
        }
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let invite = try #require(identity.makeInvite(now: now))
        #expect(invite.seed.base64EncodedString() == Self.seed)
        #expect(invite.publicKey == Self.publicKey)
        #expect(invite.expires == now.addingTimeInterval(300))
        let path = try #require(written.get())
        #expect(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).deletingLastPathComponent().path))
    }
}

private final class LockedPath: @unchecked Sendable {
    private let lock = NSLock()
    private var path: String?

    func set(_ value: String) { lock.withLock { path = value } }
    func get() -> String? { lock.withLock { path } }
}
#endif
