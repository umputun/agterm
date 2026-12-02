import agtermCore
import Foundation
import Testing
@testable import agterm

@MainActor
struct PhonesSettingsViewTests {
    static let p256 = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI= agterm-phone"
    nonisolated static let hostKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El"

    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("phones-tab-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("keys"), withIntermediateDirectories: true)
        try Data("\(Self.hostKey) root@host\n".utf8).write(to: root.appendingPathComponent("keys/ssh_host_ed25519_key.pub"))
    }

    private var file: URL { root.appendingPathComponent("home/.ssh/authorized_keys") }

    private func settings(listening: Bool = true, defaultKeysFile: String = ".ssh/authorized_keys",
                          gate: DispatchSemaphore? = nil) -> PhonesSettings {
        let identity = HostIdentity(user: "me", home: root.appendingPathComponent("home").path,
                                    keyDirectory: root.appendingPathComponent("keys").path) { argv in
            gate?.wait()
            gate?.signal()
            return switch argv[0] {
            case "sshd" where argv.last == "user=me,lport=2222":
                .init(status: 0, stdout: Data("port 22\nauthorizedkeysfile .ssh/phones\n".utf8))
            case "sshd": .init(status: 0, stdout: Data("port 22\nauthorizedkeysfile \(defaultKeysFile)\n".utf8))
            case "ssh-keyscan": .init(status: 0, stdout: Data((listening ? "host \(Self.hostKey)\n" : "").utf8))
            case "ssh-keygen": .init(status: 0, stdout: Data("256 SHA256:hostfp root@host (ED25519)\n".utf8))
            default: nil
            }
        }
        return PhonesSettings(store: AuthorizedPhones(file: file), identity: identity)
    }

    @Test func installListsThePhoneAndRemoveTakesItAway() async throws {
        let settings = settings()
        await settings.refresh()
        #expect(settings.phones.isEmpty)
        #expect(settings.unansweredPort == nil)

        let installed = try #require(await settings.install(Self.p256, name: "Pocket"))

        guard case .added(let phone) = installed else { throw CancellationError() }
        #expect(settings.phones == [phone])
        #expect(settings.note == nil)
        #expect(await settings.endpoint(address: "mac.local", port: 22) == PhonesSettings.Endpoint(
            pairing: .code(PairingCode(host: "mac.local", user: "me", fingerprints: ["SHA256:hostfp"])), keysFileRefusal: nil))

        await settings.remove(phone)
        #expect(settings.phones.isEmpty)
        #expect(settings.note == nil)
    }

    @Test func aRefusedKeyLeavesANoteAndInstallsNothing() async {
        let settings = settings()
        #expect(await settings.install("ssh-ed25519 AAAA x", name: "Pocket") == nil)
        #expect(settings.note == PhoneKey.Refusal.unsupportedType("ssh-ed25519").message)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func removingAKeyThatStaysOnAForeignLineSaysItCanStillLogIn() async throws {
        let settings = settings()
        let installed = try #require(await settings.install(Self.p256, name: "Pocket"))
        guard case .added(let phone) = installed else { throw CancellationError() }
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("\(Self.p256)\n".utf8))
        try handle.close()

        await settings.remove(phone)

        #expect(settings.note?.hasSuffix("on a line agterm did not write, so it can still log in.") == true)
    }

    @Test func anEndpointWhoseSshdReadsAnotherKeysFileSaysSo() async {
        let endpoint = await settings().endpoint(address: "mac.local", port: 2222)
        #expect(endpoint.keysFileRefusal?.hasPrefix("sshd reads AuthorizedKeysFile .ssh/phones for me") == true)
    }

    @Test func installingStaysSetUntilTheWriteAndItsRefreshEndSoTheSheetCannotBeDismissed() async throws {
        let gate = DispatchSemaphore(value: 0)
        let settings = settings(gate: gate)
        let install = Task { await settings.install(Self.p256, name: "Pocket") }
        for _ in 0..<200 where !settings.installing { try await Task.sleep(for: .milliseconds(10)) }
        #expect(settings.installing)
        #expect(settings.phones.isEmpty)

        gate.signal()
        #expect(await install.value != nil)

        #expect(!settings.installing)
        #expect(settings.phones.map(\.name) == ["Pocket"])
    }

    @Test func installDoesNotRefuseForTheDefaultPortBeforeTheEndpointIsPicked() async throws {
        let settings = settings(defaultKeysFile: ".ssh/other")
        #expect(await settings.install(Self.p256, name: "Pocket") != nil)
        #expect((await settings.endpoint(address: "mac.local", port: 22)).keysFileRefusal != nil)
        #expect((await settings.endpoint(address: "mac.local", port: 2222)).keysFileRefusal?.contains(".ssh/phones") == true)
    }

    @Test func noListenerIsReportedWithoutAnyHostKeyFiles() async throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent("keys"))
        let settings = settings(listening: false)
        await settings.refresh()
        #expect(settings.unansweredPort == 22)
    }

    @Test func noListenerIsReportedWithItsPortAndNothingIsChanged() async {
        let settings = settings(listening: false)
        await settings.refresh()
        #expect(settings.unansweredPort == 22)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("home/.ssh").path))
    }

    @Test func thePairedDayShowsAsADateWithoutShiftingDays() {
        #expect(PhonesSettingsView.pairedText("2026-12-01").contains("2026"))
        #expect(PhonesSettingsView.pairedText("2026-12-01").contains("1"))
        #expect(PhonesSettingsView.pairedText("not-a-day") == "not-a-day")
    }
}
