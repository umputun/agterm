import ArgumentParser
import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

struct PhoneCommandsTests {
    static let p256 = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI= agterm-phone"
    static let p256b = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBM5WeA4dtj5H4TbeSx+FRmhKUls9WK/PlvaiY8nGm3v48YqWoCW3ObHMW+/kQ2VYQT5aSH0epkUm2DkjKLIhEFQ= agterm-phone"
    static let ed25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El x"
    static let hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El"

    let home: URL
    let keys: URL

    init() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("phone-cli-\(UUID().uuidString)")
        home = root.appendingPathComponent("home")
        keys = root.appendingPathComponent("etc-ssh")
        try FileManager.default.createDirectory(at: keys, withIntermediateDirectories: true)
        try Data("\(Self.hostKey) root@host\n".utf8).write(to: keys.appendingPathComponent("ssh_host_ed25519_key.pub"))
    }

    private var phones: AuthorizedPhones { AuthorizedPhones(file: home.appendingPathComponent(".ssh/authorized_keys")) }

    private func identity(keysFile: String = ".ssh/authorized_keys", listening: Bool = true) -> HostIdentity {
        HostIdentity(user: "me", home: home.path, keyDirectory: keys.path) { argv in
            switch argv[0] {
            case "sshd": return .init(status: 0, stdout: Data("port 2222\nauthorizedkeysfile \(keysFile)\n".utf8))
            case "ssh-keyscan": return .init(status: 0, stdout: Data((listening ? "host \(Self.hostKey)\n" : "").utf8))
            case "ssh-keygen": return .init(status: 0, stdout: Data("256 SHA256:hostfp root@host (ED25519)\n".utf8))
            case "tailscale": return .init(status: 0, stdout: Data(#"{"Self":{"DNSName":"mac.ts.net."}}"#.utf8))
            default: return nil
            }
        }
    }

    private func add(_ arguments: [String], identity: HostIdentity? = nil, stdin: String? = nil) throws -> [String] {
        var lines: [String] = []
        try Phone.Add.parse(arguments).execute(phones: phones, identity: identity ?? self.identity(), input: { stdin },
                                               output: { lines.append($0) })
        return lines.joined(separator: "\n").components(separatedBy: "\n")
    }

    private func list(_ arguments: [String] = []) throws -> [String] {
        var lines: [String] = []
        try Phone.List.parse(arguments).execute(phones: phones, output: { lines.append($0) })
        return lines
    }

    private func remove(_ target: String) throws -> [String] {
        var lines: [String] = []
        try Phone.Remove.parse([target]).execute(phones: phones, output: { lines.append($0) })
        return lines
    }

    private func refusal(_ body: () throws -> Void) -> String? {
        do {
            try body()
            return nil
        } catch {
            return String(describing: error)
        }
    }

    @Test func addInstallsTheKeyAndPrintsTheCodeForTheTailscaleNameAndSshdPort() throws {
        let output = try add([Self.p256, "--name", "Pocket"])
        #expect(output == ["installed Pocket", "pairing code: agterm://host?h=mac.ts.net&p=2222&u=me&fp=SHA256%3Ahostfp"])
        #expect(try phones.list().map(\.name) == ["Pocket"])
    }

    @Test func addReadsTheKeyFromStdinAndTakesAnExplicitEndpoint() throws {
        let output = try add(["--address", "192.168.1.20", "--port", "22"], stdin: Self.p256)
        #expect(output == ["installed iPhone", "pairing code: agterm://host?h=192.168.1.20&u=me&fp=SHA256%3Ahostfp"])
    }

    @Test func addingTheSameKeyAgainSaysSoAndStillPrintsTheCode() throws {
        _ = try add([Self.p256, "--name", "Pocket"])
        let output = try add([Self.p256, "--name", "Other"])
        #expect(output.first?.hasPrefix("Pocket was already installed, paired ") == true)
        #expect(output.last?.hasPrefix("pairing code: ") == true)
        #expect(try phones.list().count == 1)
    }

    @Test func aRefusedKeyOrAKeysFileSshdDoesNotReadInstallsNothing() {
        #expect(refusal { _ = try add([Self.ed25519]) } == PhoneKey.Refusal.unsupportedType("ssh-ed25519").message)
        #expect(refusal { _ = try add([], stdin: nil) } == PhoneKey.Refusal.notOneKey.message)
        let other = refusal { _ = try add([Self.p256], identity: identity(keysFile: "/etc/ssh/keys/%u")) }
        #expect(other?.hasPrefix("sshd reads AuthorizedKeysFile /etc/ssh/keys/%u for me") == true)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".ssh").path))
    }

    @Test func withNoListenerTheKeyIsInstalledAndTheFingerprintsArePrinted() throws {
        let output = try add([Self.p256], identity: identity(listening: false))
        #expect(output[0] == "installed iPhone")
        #expect(output[1].hasPrefix("no pairing code: no ssh server answered at mac.ts.net port 2222"))
        #if os(macOS)
        #expect(output[1].hasSuffix("is Remote Login on in System Settings ▸ General ▸ Sharing?"))
        #endif
        #expect(Array(output.suffix(2)) == ["enter the address by hand and check the phone shows one of this host's keys:", "  SHA256:hostfp"])
    }

    @Test func addPrintsJSON() throws {
        let output = try add([Self.p256, "--json"]).joined()
        let object = try #require(try JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
        #expect(object["added"] as? Bool == true)
        #expect(object["code"] as? String == "agterm://host?h=mac.ts.net&p=2222&u=me&fp=SHA256%3Ahostfp")
        #expect(object["fingerprints"] as? [String] == ["SHA256:hostfp"])
        #expect((object["phone"] as? [String: Any])?["name"] as? String == "iPhone")
    }

    @Test func listShowsNamesPairedDatesAndIds() throws {
        #expect(try list() == ["no phones"])
        _ = try add([Self.p256, "--name", "A"])
        _ = try add([Self.p256b, "--name", "B"])
        let phones = try phones.list()
        #expect(try list() == phones.map { "\($0.name)  paired \($0.paired)  \($0.id.uuidString.lowercased())" })
        let json = try #require(try JSONSerialization.jsonObject(with: Data(try list(["--json"]).joined().utf8)) as? [[String: String]])
        #expect(json.map { $0["name"] } == ["A", "B"])
    }

    @Test func removeTakesAnIdOrAUniqueNameAndRefusesAnAmbiguousOne() throws {
        _ = try add([Self.p256, "--name", "Twin"])
        _ = try add([Self.p256b, "--name", "Twin"])
        let ids = try phones.list().map { $0.id.uuidString.lowercased() }
        #expect(refusal { _ = try remove("Twin") } == "several phones are named Twin; remove one by id: \(ids.joined(separator: ", "))")
        #expect(refusal { _ = try remove("Nobody") } == "no phone Nobody")
        #expect(try remove(ids[0].uppercased()) == ["removed Twin"])
        #expect(try remove("Twin") == ["removed Twin"])
        #expect(try phones.list().isEmpty)
    }

    @Test func removeWarnsWhenTheKeyStaysOnAForeignLine() throws {
        _ = try add([Self.p256, "--name", "Pocket"])
        let file = home.appendingPathComponent(".ssh/authorized_keys")
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\(Self.p256)\n".utf8))
        try handle.close()
        #expect(try remove("Pocket") == ["removed Pocket",
                                          "its key is still in \(file.path) on a line agterm did not write, so it can still log in"])
    }

    @Test(arguments: [["--port", "0"], ["--port", "65536"], ["a", "b"], ["--address", "-oProxyCommand=x"], ["--address", "a,b"]])
    func addRefusesABadPortAddressOrExtraArguments(_ arguments: [String]) {
        #expect(throws: (any Error).self) { try Phone.Add.parse(arguments) }
    }

    @Test func phoneIsNotAControlCommand() throws {
        #expect(!(try Agtermctl.parseAsRoot(["phone", "list"]) is any RequestCommand))
    }
}
