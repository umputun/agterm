import Foundation

/// PairingInvite is the throwaway login a pairing code carries: an ed25519 key sshd accepts until `expires`, once, and
/// only to run `agtermctl phone redeem`. Its id names the authorized_keys row and the phone entry redeem replaces it with.
public struct PairingInvite: Equatable, Sendable {
    public static let lifetime: TimeInterval = 300

    public let id: UUID
    /// seed is the private key's 32-byte ed25519 seed, the secret the code hands to the phone.
    public let seed: Data
    /// publicKey is the key's base64 wire blob, as authorized_keys holds it.
    public let publicKey: String
    public let expires: Date

    /// seed(openSSHPrivateKey:) reads the ed25519 seed out of an unencrypted `openssh-key-v1` file, as ssh-keygen writes it.
    static func seed(openSSHPrivateKey text: String) -> (seed: Data, publicKey: Data)? {
        let body = text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        guard let data = Data(base64Encoded: body) else { return nil }
        let magic = Data("openssh-key-v1\0".utf8)
        guard data.starts(with: magic) else { return nil }
        var reader = SSHWireReader(data.dropFirst(magic.count))
        guard reader.string() == Data("none".utf8), reader.string() == Data("none".utf8), reader.string() == Data(),
              reader.uint32() == 1, let publicBlob = reader.string(), let section = reader.string() else { return nil }
        var inner = SSHWireReader(section)
        guard let check = inner.uint32(), inner.uint32() == check, inner.string() == Data("ssh-ed25519".utf8),
              let pub = inner.string(), pub.count == 32, let priv = inner.string(), priv.count == 64,
              priv.suffix(32) == pub, publicBlob == wireBlob(pub) else { return nil }
        return (Data(priv.prefix(32)), Data(publicBlob))
    }

    private static func wireBlob(_ pub: Data) -> Data {
        func string(_ bytes: Data) -> Data { withUnsafeBytes(of: UInt32(bytes.count).bigEndian) { Data($0) } + bytes }
        return string(Data("ssh-ed25519".utf8)) + string(pub)
    }
}

#if !os(iOS)
extension HostIdentity {
    /// makeInvite generates a fresh ed25519 key with ssh-keygen in a private temporary directory; nil when ssh-keygen
    /// fails or the directory holding the private key cannot be removed. Nothing is installed: `addInvite` does that.
    func makeInvite(now: Date = Date()) -> PairingInvite? {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-invite-\(UUID().uuidString)")
        guard (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                         attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        let file = directory.appendingPathComponent("key")
        let output = run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "", "-f", file.path])
        let text = try? String(contentsOf: file, encoding: .utf8)
        guard (try? FileManager.default.removeItem(at: directory)) != nil, output?.status == 0, let text,
              let (seed, publicKey) = PairingInvite.seed(openSSHPrivateKey: text) else { return nil }
        return PairingInvite(id: UUID(), seed: seed, publicKey: publicKey.base64EncodedString(),
                             expires: now.addingTimeInterval(PairingInvite.lifetime))
    }

    /// Invitation is an installed invite and the code that carries it, or why none was issued.
    public enum Invitation: Equatable, Sendable {
        case issued(PairingCode, PairingInvite)
        case refused(String)
    }

    /// invite issues a one-scan pairing code for `address` and `port`: only where this host's key answers, sshd reports
    /// this user's settings there, reads `store`'s file, and neither a ForceCommand nor PermitTunnel would let the
    /// invite's login do more than its own command. `redeemer` is the absolute agtermctl path sshd runs for it. With
    /// `confirm` the phone that scans it is added only once the host confirms its request.
    public func invite(address: String, port: Int, store: AuthorizedPhones, redeemer: String, confirm: Bool = false,
                       now: Date = Date()) -> Invitation {
        let matched = matchedConfig(address: address, port: port)
        guard let config = matched.config else {
            return .refused("sshd did not report \(user)'s settings for port \(port), which pairing needs to confirm the code's "
                + "login can run only its own command" + (matched.diagnostic.map { ": \($0)" } ?? ""))
        }
        if let force = config.forceCommand {
            return .refused("sshd runs ForceCommand \(force) for \(user), which would replace the pairing login's own command")
        }
        if config.permitTunnel {
            return .refused("sshd allows tunnel forwarding (PermitTunnel) for \(user), which the pairing login could use")
        }
        if let refusal = keysFileRefusal(store.file, config: config) { return .refused(refusal) }
        var code: PairingCode
        switch pairing(address: address, port: port, config: config) {
        case .code(let confirmed): code = confirmed
        case let .unconfirmed(reason, _): return .refused(reason.message)
        }
        guard let invite = makeInvite(now: now) else { return .refused("ssh-keygen could not make a pairing key") }
        do {
            try store.addInvite(invite, redeemer: redeemer, confirm: confirm, now: now)
        } catch let failure as AuthorizedPhones.Failure {
            return .refused(failure.message)
        } catch {
            return .refused(error.localizedDescription)
        }
        code.inviteSeed = invite.seed
        code.confirm = confirm
        return .issued(code, invite)
    }
}
#endif
