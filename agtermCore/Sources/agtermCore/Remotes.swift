import Foundation

/// RemoteEntry is one `destination [label...]` line of `remotes.conf`. The destination is the entry's
/// identity; the label equals it when the line gives none.
public struct RemoteEntry: Equatable, Sendable {
    public let destination: String
    public let label: String
    public let line: Int

    public init(destination: String, label: String, line: Int) {
        self.destination = destination
        self.label = label
        self.line = line
    }
}

/// Remotes is the parsed `remotes.conf`, entries in file order.
public struct Remotes: Equatable, Sendable {
    public let entries: [RemoteEntry]

    public init(entries: [RemoteEntry] = []) {
        self.entries = entries
    }
}

/// RemotesFile reads `remotes.conf` from disk.
public enum RemotesFile {
    /// load parses the file at `url`. A missing file is an empty list; one that exists and cannot be read
    /// throws, so it is never mistaken for "no remotes".
    public static func load(at url: URL) throws -> (remotes: Remotes, diagnostics: [KeymapDiagnostic]) {
        guard FileManager.default.fileExists(atPath: url.path) else { return (Remotes(), []) }
        return parseRemotesConf(try String(contentsOf: url, encoding: .utf8))
    }
}

/// parseRemotesConf reads `remotes.conf`. Only a whole-line `#` is a comment: the rest of a line after
/// the destination is the label verbatim. A bad line is diagnosed and skipped; later lines still parse.
public func parseRemotesConf(_ text: String) -> (remotes: Remotes, diagnostics: [KeymapDiagnostic]) {
    var entries: [RemoteEntry] = []
    var seen: Set<String> = []
    var diagnostics: [KeymapDiagnostic] = []

    let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    for (index, rawLine) in normalized.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let lineNumber = index + 1
        let line = rawLine.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("#") { continue }

        let destination = String(line.prefix(while: { !$0.isWhitespace }))
        guard RemoteSession.isHost(destination) else {
            diagnostics.append(KeymapDiagnostic(line: lineNumber, message: "invalid destination; remote skipped"))
            continue
        }
        let rest = line.dropFirst(destination.count).trimmingCharacters(in: .whitespaces)
        guard !rest.unicodeScalars.contains(where: { ($0.value < 0x20 && $0 != "\t") || $0.value == 0x7f }) else {
            diagnostics.append(KeymapDiagnostic(
                line: lineNumber, message: "label for '\(destination)' has control characters; remote skipped"))
            continue
        }
        guard seen.insert(destination).inserted else {
            diagnostics.append(KeymapDiagnostic(
                line: lineNumber, message: "remote '\(destination)' is already defined; remote skipped"))
            continue
        }
        entries.append(RemoteEntry(destination: destination, label: rest.isEmpty ? destination : rest, line: lineNumber))
    }
    return (Remotes(entries: entries), diagnostics)
}

/// RemoteSelf tells which `remotes.conf` entries name this Mac, so the pickers can leave it out and
/// `remote.list` can mark it.
public enum RemoteSelf {
    /// Identity is what names this Mac: its host names, its interface addresses and the ports its sshd listens on.
    public struct Identity: Equatable, Sendable {
        public var names: [String]
        public var addresses: [String]
        public var ports: [Int]

        public init(names: [String], addresses: [String], ports: [Int]) {
            self.names = names
            self.addresses = addresses
            self.ports = ports
        }
    }

    /// Target is a destination as ssh connects to it: `ssh -G`'s hostname and port, and the addresses the name
    /// resolves to.
    public struct Target: Equatable, Sendable {
        public var host: String
        public var port: Int
        public var addresses: [String]

        public init(host: String, port: Int, addresses: [String] = []) {
            self.host = host
            self.port = port
            self.addresses = addresses
        }
    }

    static let loopback: Set<String> = ["localhost", "127.0.0.1", "::1"]

    /// isSelf is true when `target` reaches this Mac's own sshd: a port it listens on, and a host that is loopback,
    /// one of its names, or one of its addresses. A loopback port forwarded to a container or VM stays a remote.
    public static func isSelf(_ target: Target, identity: Identity) -> Bool {
        guard identity.ports.contains(target.port) else { return false }
        let host = target.host.lowercased()
        if identity.names.contains(where: { $0.lowercased() == host }) { return true }
        let own = Set(identity.addresses.map { $0.lowercased() })
        return ([host] + target.addresses.map { $0.lowercased() }).contains { loopback.contains($0) || own.contains($0) }
    }
}

#if os(macOS)
extension RemoteSelf {
    /// selfDestinations is the subset of `destinations` naming this Mac. It blocks for up to 5 s, so callers run it
    /// off the main actor; a destination not resolved by then counts as not self.
    public static func selfDestinations(_ destinations: [String]) -> Set<String> {
        guard !destinations.isEmpty else { return [] }
        let identity = Locked<Identity?>(nil)
        let targets = Locked<[String: Target]>([:])
        let group = DispatchGroup()
        group.enter()
        let readIdentity: @Sendable () -> Void = {
            let current = currentIdentity()
            identity.withLock { $0 = current }
            group.leave()
        }
        Thread.detachNewThread(readIdentity)
        for destination in Set(destinations) {
            group.enter()
            let resolve: @Sendable () -> Void = {
                if let target = target(of: destination) { targets.withLock { $0[destination] = target } }
                group.leave()
            }
            Thread.detachNewThread(resolve)
        }
        _ = group.wait(timeout: .now() + 5)
        guard let identity = identity.withLock({ $0 }) else { return [] }
        return Set(targets.withLock { $0 }.filter { isSelf($0.value, identity: identity) }.keys)
    }

    static func currentIdentity() -> Identity {
        var names = [HostIdentity.hostName()]
        if let output = HostIdentity.runBounded(["scutil", "--get", "LocalHostName"]), output.status == 0 {
            let local = String(decoding: output.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if !local.isEmpty { names += [local, local + ".local"] }
        }
        let ports = HostIdentity.current().config()?.ports ?? []
        return Identity(names: names, addresses: HostIdentity.interfaceAddresses(), ports: ports.isEmpty ? [22] : ports)
    }

    // ssh -G applies the user's ssh config, so an alias is judged by the host and port it really connects to
    static func target(of destination: String) -> Target? {
        guard RemoteSession.isHost(destination), let output = HostIdentity.runBounded(["ssh", "-G", destination]),
              output.status == 0 else { return nil }
        var host: String?
        var port: Int?
        for line in String(decoding: output.stdout, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: " ", maxSplits: 1).map(String.init)
            guard fields.count == 2 else { continue }
            if fields[0] == "hostname" { host = fields[1] }
            if fields[0] == "port" { port = Int(fields[1]) }
        }
        guard let host, let port else { return nil }
        return Target(host: host, port: port, addresses: addresses(of: host))
    }

    // getaddrinfo has no timeout of its own, so a stalled resolver is abandoned on its thread after 2 s
    static func addresses(of host: String) -> [String] {
        let found = Locked<[String]>([])
        let done = DispatchSemaphore(value: 0)
        let lookup: @Sendable () -> Void = {
            let list = resolve(host)
            found.withLock { $0 = list }
            done.signal()
        }
        Thread.detachNewThread(lookup)
        guard done.wait(timeout: .now() + 2) == .success else { return [] }
        return found.withLock { $0 }
    }

    private static func resolve(_ host: String) -> [String] {
        var head: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, nil, &head) == 0, let first = head else { return [] }
        defer { freeaddrinfo(head) }
        var found: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ai_next }) {
            guard let address = entry.pointee.ai_addr else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, entry.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else {
                continue
            }
            let value = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if !found.contains(value) { found.append(value) }
        }
        return found
    }
}
#endif
