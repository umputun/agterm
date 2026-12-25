import agtermCore
import Foundation
import Observation

/// Host is one paired host: where to dial, as whom, and the host key pinned when it was paired.
struct Host: Codable, Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable { case mac, server }

    var id = UUID()
    var name: String
    var address: String
    var port: Int
    var user: String
    /// hostKey is the pinned key in OpenSSH form, `type base64`.
    var hostKey: String
    /// kind is nil until the first connection asked the host.
    var kind: Kind?
    var lastSeen: Date?

    /// isAt says whether this host is reached at `address`, `port` as `user`.
    func isAt(_ address: String, _ port: Int, _ user: String) -> Bool {
        self.address.lowercased() == address.lowercased() && self.port == port && self.user == user
    }

    /// name(at:) is what a host is called until the user names it: the first label of a DNS name, or the address itself.
    static func name(at address: String) -> String {
        guard address.contains(where: \.isLetter), !address.contains(":") else { return address }
        return String(address.split(separator: ".").first ?? Substring(address))
    }
}

/// HostStore keeps the paired hosts in one JSON file, rewritten whole and atomically on every change.
@MainActor
@Observable
final class HostStore {
    /// Duplicate refuses a code for a host already added; pairing again never replaces a pinned key.
    struct Duplicate: Error, Equatable {
        let name: String
    }

    private(set) var hosts: [Host] = []
    @ObservationIgnored private let url: URL

    init(url: URL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let hosts = try? JSONDecoder().decode([Host].self, from: data) {
            self.hosts = hosts
        }
    }

    static func live() -> HostStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return HostStore(url: base.appendingPathComponent("hosts.json"))
    }

    /// existing returns the added host a code points at.
    func existing(_ code: PairingCode) -> Host? {
        hosts.first { $0.isAt(code.host, code.port, code.user) }
    }

    func add(_ host: Host) throws {
        if let same = hosts.first(where: { $0.isAt(host.address, host.port, host.user) }) {
            throw Duplicate(name: same.name)
        }
        try save(hosts + [host])
    }

    func remove(_ id: Host.ID) throws {
        try save(hosts.filter { $0.id != id })
    }

    /// update changes what a connection learned about a host; a host removed meanwhile stays removed.
    func update(_ id: Host.ID, _ change: (inout Host) -> Void) throws {
        guard let index = hosts.firstIndex(where: { $0.id == id }) else { return }
        var next = hosts
        change(&next[index])
        try save(next)
    }

    /// rename takes an empty name as a return to the automatic one.
    func rename(_ id: Host.ID, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        try update(id) { $0.name = name.isEmpty ? Host.name(at: $0.address) : name }
    }

    private func save(_ next: [Host]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(next).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        hosts = next
    }
}

extension Host.Kind {
    /// Probe is what a host's `agtermctl version` says about the sessions it serves.
    enum Probe: Equatable {
        case serves(Host.Kind)
        /// cannotServe is an agterm that answered without a catalog to offer.
        case cannotServe
        case noAnswer(String)
    }

    /// probe reads `version`: agterm-server advertises `versions`, a Mac serving its windows `macCatalog` alone.
    static func probe(status: Int32, stdout: String) -> Probe {
        let response = try? JSONDecoder().decode(ControlResponse.self, from: Data(stdout.utf8))
        if let response, !response.ok { return .noAnswer(LinkFailure.bounded(response.error ?? "agtermctl refused")) }
        guard status == 0 else { return .noAnswer(exited(status)) }
        guard let response else { return .noAnswer("its reply could not be read") }
        if response.result?.versions != nil { return .serves(.server) }
        if response.result?.macCatalog != nil { return .serves(.mac) }
        return .cannotServe
    }

    private static func exited(_ status: Int32) -> String {
        switch status {
        case ..<0: "the command ended without an exit status"
        case 127: "agtermctl was not found there"
        default: "agtermctl exited with status \(status)"
        }
    }

    /// servesEveryWindow reads whether a Mac's `version` offers every window's catalog on one stream.
    static func servesEveryWindow(stdout: String) -> Bool {
        let response = try? JSONDecoder().decode(ControlResponse.self, from: Data(stdout.utf8))
        return response?.result?.macCatalog?.windows == true
    }
}
