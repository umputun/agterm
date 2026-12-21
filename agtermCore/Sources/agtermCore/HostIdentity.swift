import Foundation

#if !os(iOS)
/// HostIdentity works out what a phone needs to reach this host: the `authorized_keys` file sshd reads, the addresses
/// it could dial, and which of the host's own keys answer at the chosen address and port. Every probe is a bounded
/// child process the caller can replace.
public struct HostIdentity: Sendable {
    /// Output is a finished child's status, stdout and stderr; a probe that could not start or ran past its bound gives nil.
    public struct Output: Sendable {
        public let status: Int32
        public let stdout: Data
        public let stderr: Data

        public init(status: Int32, stdout: Data, stderr: Data = Data()) {
            self.status = status
            self.stdout = stdout
            self.stderr = stderr
        }
    }

    public typealias Run = @Sendable (_ argv: [String]) -> Output?

    /// Config is what sshd reports for this user; advisory, since a client's own address can still match other rules.
    public struct Config: Equatable, Sendable {
        public var ports: [Int]
        public var hostKeys: [String]
        public var authorizedKeysFiles: [String]
        /// forceCommand is sshd's ForceCommand, which would run instead of a pairing key's own command.
        public var forceCommand: String?
        /// permitTunnel is false only when sshd reports PermitTunnel `no`; OpenSSH before 10.6 lets a `restrict` key
        /// open a tunnel.
        public var permitTunnel = true
        /// listenAddresses are the hosts of sshd's ListenAddress lines, without the port.
        public var listenAddresses: [String] = []
    }

    /// Unconfirmed is why no pairing code was made for an address.
    public enum Unconfirmed: Equatable, Sendable {
        case noListener(address: String, port: Int)
        /// something answered, but with none of this host's ed25519 or ECDSA keys: another ssh server, Tailscale SSH,
        /// or RSA keys only
        case noUsableKey(address: String, port: Int)
        case noKeyFiles

        public var message: String {
            switch self {
            case let .noListener(address, port): "no ssh server answered at \(address) port \(port)"
            case let .noUsableKey(address, port):
                "the ssh server at \(address) port \(port) presented none of this host's ed25519 or ECDSA keys"
            case .noKeyFiles: "this host's public key files could not be read"
            }
        }
    }

    public enum Pairing: Equatable, Sendable {
        case code(PairingCode)
        /// fingerprints are of the host's key files, for the user to check by hand
        case unconfirmed(Unconfirmed, fingerprints: [String])
    }

    static let supportedTypes: Set<String> = ["ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521"]

    public let user: String
    public let home: String
    let keyDirectory: String
    /// sshd is the program every sshd query runs: the system one by default, or an absolute path.
    let sshd: String
    /// sshdConfig is the config file every sshd query reads instead of sshd's own; nil reads sshd's own.
    let sshdConfig: String?
    /// listenedOnly offers a phone only the addresses sshd's config listens on, for the debug fixture's private sshd.
    let listenedOnly: Bool
    let run: Run

    public init(user: String, home: String, keyDirectory: String = "/etc/ssh", sshd: String = "sshd",
                sshdConfig: String? = nil, listenedOnly: Bool = false, run: @escaping Run = HostIdentity.runBounded) {
        self.user = user
        self.home = home
        self.keyDirectory = keyDirectory
        self.sshd = sshd
        self.sshdConfig = sshdConfig
        self.listenedOnly = listenedOnly
        self.run = run
    }

    /// serving is this identity reading its settings from `sshd` with `config`, nil for that sshd's own default.
    public func serving(sshd: String, config: String?) -> HostIdentity {
        HostIdentity(user: user, home: home, keyDirectory: keyDirectory, sshd: sshd, sshdConfig: config,
                     listenedOnly: listenedOnly, run: run)
    }

    /// current is this user from the password database, which is the home sshd uses whatever `HOME` says.
    /// A debug build with `AGTERM_SSH_FIXTURE` set to a directory reads that directory as the home, the host key
    /// directory and, from its `sshd_config`, sshd's settings, so a test or demo instance never edits the real keys file.
    public static func current() -> HostIdentity {
        let user = getpwuid(getuid()).map { String(cString: $0.pointee.pw_name) } ?? NSUserName()
        #if DEBUG
        if let fixture = ProcessInfo.processInfo.environment["AGTERM_SSH_FIXTURE"], fixture.hasPrefix("/") {
            return HostIdentity(user: user, home: fixture, keyDirectory: fixture,
                                sshdConfig: (fixture as NSString).appendingPathComponent("sshd_config"), listenedOnly: true)
        }
        #endif
        guard let entry = getpwuid(getuid()) else { return HostIdentity(user: user, home: NSHomeDirectory()) }
        return HostIdentity(user: user, home: String(cString: entry.pointee.pw_dir))
    }

    /// defaultKeysFile is the file agterm edits, `~/.ssh/authorized_keys` under the password database's home.
    public var defaultKeysFile: URL { URL(fileURLWithPath: home).appendingPathComponent(".ssh/authorized_keys") }

    /// config asks sshd for this user's settings on the local `address` and `port`, the port defaulting to sshd's own;
    /// nil when sshd answers nothing. Match rules apply when they need only the user, the local port and a numeric local
    /// address: the client's address and name are unknown here, and sshd refuses a rule that needs them, which leaves
    /// the global settings.
    public func config(address: String? = nil, port: Int? = nil) -> Config? {
        let global = query(["-G"]).config
        return matchedConfig(address: address, port: port ?? global?.ports.first ?? 22).config ?? global
    }

    /// matchedConfig is `config` with no fallback to the global settings: its config is nil unless sshd evaluated this
    /// user's Match rules, which takes `-G`, so OpenSSH 9.3 or later. `diagnostic` is what sshd said when it refused.
    func matchedConfig(address: String?, port: Int) -> (config: Config?, diagnostic: String?) {
        var spec = "user=\(user),lport=\(port)"
        if let address, Self.isNumeric(address) { spec += ",laddr=\(address)" }
        return query(["-G", "-T", "-C", spec])
    }

    /// keysFileRefusal says why adding to `file` would not let a phone in: sshd reads other files for this user. Nil when
    /// sshd reads it, or when that cannot be told.
    public func keysFileRefusal(_ file: URL, config: Config?) -> String? {
        guard let config else { return nil }
        let wanted = file.standardizedFileURL.path
        let expanded = config.authorizedKeysFiles.map(expand)
        guard !expanded.contains(wanted) else { return nil }
        let named = config.authorizedKeysFiles.isEmpty ? "none" : config.authorizedKeysFiles.joined(separator: " ")
        return "sshd reads AuthorizedKeysFile \(named) for \(user), not \(wanted)"
    }

    /// answers says whether an ssh server at `address` and `port` presented a host key of any type.
    public func answers(address: String, port: Int) -> Bool { scan(address: address, port: port) != nil }

    /// pairing makes the code for `address` and `port` when an ssh server there presents one of this host's ed25519 or
    /// ECDSA keys; the code accepts exactly those.
    public func pairing(address: String, port: Int, config: Config?) -> Pairing {
        // the scan goes first: macOS writes the host key files on sshd's first connection after Remote Login is enabled
        let scanned = scan(address: address, port: port)
        let keys = hostKeys(config)
        let all = keys.compactMap { fingerprint($0.file) }
        guard let scanned else {
            return .unconfirmed(.noListener(address: address, port: port), fingerprints: all)
        }
        guard !keys.isEmpty else { return .unconfirmed(.noKeyFiles, fingerprints: []) }
        let matched = keys.filter { scanned.contains($0.blob) }.compactMap { fingerprint($0.file) }
        guard !matched.isEmpty else { return .unconfirmed(.noUsableKey(address: address, port: port), fingerprints: all) }
        return .code(PairingCode(host: address, port: port, user: user, fingerprints: matched))
    }

    /// addresses are what a phone could dial: the Tailscale name when Tailscale answers, the host name, then this host's
    /// interface addresses other than loopback and link-local.
    public func addresses() -> [String] {
        if listenedOnly {
            var listened: [String] = []
            for host in config()?.listenAddresses ?? [] where !["0.0.0.0", "::"].contains(host) && !listened.contains(host) {
                listened.append(host)
            }
            return listened.isEmpty ? ["127.0.0.1"] : listened
        }
        var names: [String] = []
        if let tailscale = tailscaleName() { names.append(tailscale) }
        names.append(Self.hostName())
        return names + Self.interfaceAddresses().filter { !names.contains($0) }
    }

    // MARK: - probes

    private func hostKeys(_ config: Config?) -> [(file: String, blob: Data)] {
        let files: [String]
        if let configured = config?.hostKeys, !configured.isEmpty {
            files = configured.map { $0 + ".pub" }
        } else {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: keyDirectory)) ?? []
            files = names.filter { $0.hasPrefix("ssh_host_") && $0.hasSuffix("_key.pub") }.sorted()
                .map { (keyDirectory as NSString).appendingPathComponent($0) }
        }
        return files.compactMap { file in
            guard let text = try? String(contentsOfFile: file, encoding: .utf8),
                  let key = Self.publicKey(text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init))
            else { return nil }
            return (file, key)
        }
    }

    // the usable keys the listener presented; nil when nothing answered with a key of any type
    private func scan(address: String, port: Int) -> Set<Data>? {
        guard PairingCode.isDialable(address),
              let output = run(["ssh-keyscan", "-T", "3", "-p", String(port), address]) else { return nil }
        let presented = String(decoding: output.stdout, as: UTF8.self).split(separator: "\n")
            .map { $0.split(separator: " ").map(String.init) }
            .filter { $0.count >= 3 && !$0[0].hasPrefix("#") }
        guard !presented.isEmpty else { return nil }
        return Set(presented.compactMap { Self.publicKey(Array($0.dropFirst())) })
    }

    private func query(_ arguments: [String]) -> (config: Config?, diagnostic: String?) {
        let argv = [sshd] + (sshdConfig.map { ["-f", $0] } ?? []) + arguments
        guard let output = run(argv) else { return (nil, nil) }
        guard output.status == 0 else { return (nil, Self.diagnostic(output.stderr)) }
        return (Self.parseConfig(output.stdout), nil)
    }

    // every line before an old sshd's usage block, since a config warning can precede the line that says why it failed
    static func diagnostic(_ stderr: Data) -> String? {
        let lines = String(decoding: stderr, as: UTF8.self).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .prefix { !$0.hasPrefix("usage:") }
            .filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "; ")
    }

    private func fingerprint(_ file: String) -> String? {
        guard let output = run(["ssh-keygen", "-l", "-E", "sha256", "-f", file]), output.status == 0 else { return nil }
        return String(decoding: output.stdout, as: UTF8.self).split(separator: " ").map(String.init)
            .first { $0.hasPrefix("SHA256:") }
    }

    private static let tailscaleStatusArguments = ["status", "--json"]

    private func tailscaleName() -> String? {
        let candidates = ["tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"]
        for candidate in candidates {
            guard let output = run([candidate] + Self.tailscaleStatusArguments), output.status == 0,
                  let status = try? JSONSerialization.jsonObject(with: output.stdout) as? [String: Any],
                  let me = status["Self"] as? [String: Any], let name = me["DNSName"] as? String else { continue }
            let trimmed = name.hasSuffix(".") ? String(name.dropLast()) : name
            if !trimmed.isEmpty { return trimmed }
        }
        return nil
    }

    // a relative entry is under the home; %h, %u and %% expand as sshd expands them
    private func expand(_ entry: String) -> String {
        var path = ""
        var escape = false
        for character in entry {
            if escape {
                switch character {
                case "h": path += home
                case "u": path += user
                case "%": path += "%"
                default: path += "%\(character)"
                }
                escape = false
            } else if character == "%" {
                escape = true
            } else {
                path.append(character)
            }
        }
        let absolute = path.hasPrefix("/") ? path : (home as NSString).appendingPathComponent(path)
        return URL(fileURLWithPath: absolute).standardizedFileURL.path
    }

    // MARK: - parsing

    static func parseConfig(_ data: Data) -> Config? {
        var config = Config(ports: [], hostKeys: [], authorizedKeysFiles: [])
        var seen = false
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let fields = line.split(separator: " ").map(String.init)
            guard let keyword = fields.first?.lowercased(), fields.count > 1 else { continue }
            switch keyword {
            case "port":
                seen = true
                config.ports += fields.dropFirst().compactMap { Int($0) }
            case "hostkey": config.hostKeys.append(fields[1])
            case "authorizedkeysfile":
                config.authorizedKeysFiles = fields.dropFirst().filter { $0.lowercased() != "none" }
            case "listenaddress":
                let spec = fields[1]
                let host = spec.hasPrefix("[") ? spec.dropFirst().prefix { $0 != "]" }
                    : spec.lastIndex(of: ":").map { spec[..<$0] } ?? spec[...]
                config.listenAddresses.append(String(host))
            case "permittunnel":
                config.permitTunnel = fields[1].lowercased() != "no"
            case "forcecommand" where fields[1].lowercased() != "none":
                config.forceCommand = fields.dropFirst().joined(separator: " ")
            default: break
            }
        }
        return seen ? config : nil
    }

    // `TYPE BASE64 ...`: the decoded blob when its inner type matches and the type is one a phone verifies
    static func publicKey(_ fields: [String]) -> Data? {
        guard fields.count >= 2, supportedTypes.contains(fields[0]), let blob = Data(base64Encoded: fields[1]) else { return nil }
        var reader = SSHWireReader(blob)
        return reader.string() == Data(fields[0].utf8) ? blob : nil
    }

    static func isNumeric(_ address: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, address, &v4) == 1 || inet_pton(AF_INET6, address, &v6) == 1
    }

    static func hostName() -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        guard gethostname(&buffer, buffer.count) == 0 else { return "localhost" }
        return cText(buffer)
    }

    static func interfaceAddresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let first = head else { return [] }
        defer { freeifaddrs(head) }
        var found: [String] = []
        for entry in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let address = entry.pointee.ifa_addr, entry.pointee.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  entry.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let family = Int32(address.pointee.sa_family)
            guard family == AF_INET || family == AF_INET6 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let length = socklen_t(family == AF_INET ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
            guard getnameinfo(address, length, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = cText(host)
            guard !text.lowercased().hasPrefix("fe80"), !text.hasPrefix("169.254."), !found.contains(text) else { continue }
            found.append(text)
        }
        return found
    }

    private static func cText(_ buffer: [CChar]) -> String {
        String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    static func executable(_ name: String) -> String? {
        if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) ? name : nil }
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        // the system copies first: a second sshd earlier on PATH would answer from its own config, not the listener's
        let directories = ["/usr/sbin", "/usr/bin"] + path.split(separator: ":").map(String.init) + ["/usr/local/bin", "/opt/homebrew/bin"]
        return directories.map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// runBounded runs `argv`, its program found in the system directories or on PATH, with stdin closed; it reads stdout
    /// and stderr each on its own thread so a full pipe cannot stall the child, and stops the child when both are not
    /// drained within 5 seconds. Nil when the program is not installed or does not finish.
    public static let runBounded: Run = { argv in
        guard let program = executable(argv[0]) else { return nil }
        let process = Process()
        let executableURL = URL(fileURLWithPath: program)
        process.executableURL = executableURL
        process.arguments = Array(argv.dropFirst())
        #if os(macOS)
        if executableURL.lastPathComponent.lowercased() == "tailscale", process.arguments == tailscaleStatusArguments {
            // the macOS bundle can start its GUI when launched without a terminal environment.
            var environment = ProcessInfo.processInfo.environment
            environment["TAILSCALE_BE_CLI"] = "1"
            process.environment = environment
        }
        #endif
        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        let out = Locked(Data()), err = Locked(Data())
        let drained = DispatchGroup()
        do { try process.run() } catch { return nil }
        for (pipe, sink) in [(stdout, out), (stderr, err)] {
            drained.enter()
            Thread.detachNewThread {
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                sink.withLock { $0 = data }
                drained.leave()
            }
        }
        guard drained.wait(timeout: .now() + 5) == .success else {
            process.terminate()
            return nil
        }
        process.waitUntilExit()
        return Output(status: process.terminationStatus, stdout: out.withLock { $0 }, stderr: err.withLock { $0 })
    }
}
#endif
