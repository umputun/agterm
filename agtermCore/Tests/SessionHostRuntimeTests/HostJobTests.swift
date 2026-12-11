import Foundation
import Testing
@testable import SessionHostRuntime

struct HostJobTests {
    private let job = HostJob(bundleID: "com.example.app", key: "0123456789ab-100003", executable: "/A.app/Contents/MacOS/agterm-session-host",
                              socketDirectory: "/tmp/zmx", umask: 0o022, nonce: "deadbeef")

    @Test func plistDefinesAnInteractiveOneShotJobWithoutAnEnvironment() throws {
        let plist = try #require(try PropertyListSerialization.propertyList(from: job.plist(), format: nil) as? [String: Any])
        #expect(Set(plist.keys) == ["Label", "ProgramArguments", "RunAtLoad", "KeepAlive", "ProcessType", "AbandonProcessGroup", "Umask"])
        #expect(plist["Label"] as? String == job.label)
        #expect(plist["ProgramArguments"] as? [String] == job.arguments)
        #expect(plist["RunAtLoad"] as? Bool == true)
        #expect(plist["KeepAlive"] as? Bool == false)
        #expect(plist["ProcessType"] as? String == "Interactive")
        #expect(plist["AbandonProcessGroup"] as? Bool == true)
        #expect(plist["Umask"] as? Int == 18)
    }
}
