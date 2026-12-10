import Foundation
import Testing
@testable import agtermCore

@Suite struct PairingSshdTests {
    let dir: URL
    let program: String
    let config: String

    init() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("pairing-sshd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        program = dir.appendingPathComponent("sshd").path
        config = dir.appendingPathComponent("sshd_config").path
        FileManager.default.createFile(atPath: program, contents: Data(), attributes: [.posixPermissions: 0o755])
        FileManager.default.createFile(atPath: config, contents: Data("port 2222\n".utf8))
    }

    @Test func disabledIsTheSystemSshdWhateverTheFieldsHold() {
        #expect(PairingSshd().resolved == .system)
        #expect(PairingSshd(enabled: false, program: "sshd", port: "x").resolved == .system)
    }

    @Test func emptyOptionalFieldsTakeTheSshdsOwnDefaults() {
        #expect(PairingSshd(enabled: true, program: program).resolved == .custom(.init(program: program, config: nil, port: nil)))
        #expect(PairingSshd(enabled: true, program: program, config: config, port: " 2222 ").resolved
            == .custom(.init(program: program, config: config, port: 2222)))
    }

    @Test(arguments: [
        ("", "", "", "choose the sshd program"),
        ("sshd", "", "", "the sshd must be an absolute path"),
        ("/nonexistent/sshd", "", "", "/nonexistent/sshd is not an executable file"),
        ("PROGRAM", "sshd_config", "", "the sshd config must be an absolute path"),
        ("PROGRAM", "/nonexistent/sshd_config", "", "/nonexistent/sshd_config cannot be read"),
        ("PROGRAM", "", "0", "the port must be 1 to 65535"),
        ("PROGRAM", "", "65536", "the port must be 1 to 65535"),
        ("PROGRAM", "", "22a", "the port must be 1 to 65535"),
    ])
    func invalidFieldsSayWhy(programField: String, configField: String, port: String, problem: String) {
        let sshd = PairingSshd(enabled: true, program: programField == "PROGRAM" ? program : programField, config: configField, port: port)
        #expect(sshd.resolved == .invalid(problem))
    }

    @Test func aNonExecutableProgramIsRefused() throws {
        let plain = dir.appendingPathComponent("plain").path
        FileManager.default.createFile(atPath: plain, contents: Data(), attributes: [.posixPermissions: 0o644])
        #expect(PairingSshd.programProblem(plain) == "\(plain) is not an executable file")
    }
}
