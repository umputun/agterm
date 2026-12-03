import agtermCore
import CryptoKit
import Foundation
import LocalAuthentication
import NIOSSH
import Observation

/// Pairing dials the host a pairing code names, accepts only a host key the code lists, installs this iPhone's key with
/// the code's throwaway login, and pins the host key in the host store the moment the host accepts the iPhone's own key,
/// before any command runs. `added` fires once a pinned host's
/// pairing connection has closed, so the host's own link never dials while this one is still open.
@MainActor
@Observable
final class Pairing {
    enum State: Equatable {
        case connecting
        /// keyRefused is a host that took the code yet refused this iPhone's key; Retry waits for the user, since
        /// refusals in a row make OpenSSH refuse this phone for minutes.
        case keyRefused
        /// codeRefused is a code the host no longer takes: used, expired or cancelled.
        case codeRefused
        case presenceNeeded
        /// hostKeyNotInCode is a host presenting a key its code does not list; there is no way past it.
        case hostKeyNotInCode(presented: String)
        /// hostKeyChanged is a host whose key changed since this pairing's first login; a retry keeps that pin.
        case hostKeyChanged(presented: String)
        case unreachable(String)
        case duplicate(name: String)
        case paired(Host)
    }

    let code: PairingCode
    private(set) var state = State.connecting

    @ObservationIgnored private let store: HostStore
    @ObservationIgnored private let keys: KeySource
    @ObservationIgnored private let timing: LinkTiming
    @ObservationIgnored private let added: () -> Void
    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pinned: Host?
    @ObservationIgnored private var suspended = false
    // the key the code's own login verified; later attempts pin it, since the code may list several
    @ObservationIgnored private var verifiedHostKey: NIOSSHPublicKey?

    init(code: PairingCode, store: HostStore, keys: KeySource, deviceName: String = "iPhone", timing: LinkTiming = LinkTiming(),
         added: @escaping () -> Void = {}) {
        self.deviceName = deviceName
        self.code = code
        self.store = store
        self.keys = keys
        self.timing = timing
        self.added = added
    }

    /// start makes one attempt; Retry calls it again. Face ID unlocks this iPhone's key first, so a declined prompt
    /// leaves the code unspent. The code's throwaway key then logs in and hands the host this iPhone's key, and the
    /// iPhone's own key connects, pinned to the host key that login verified. A host that already installed the key
    /// from an earlier attempt takes the second login even after it refuses the spent code.
    func start() {
        cancel()
        if let host = store.existing(code) {
            state = .duplicate(name: host.name)
            return
        }
        guard let seed = code.inviteSeed, let invite = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) else {
            state = .codeRefused
            return
        }
        state = .connecting
        let current = generation
        attempt = Task { [keys, timing] in
            do {
                let key = try await keys.signingKey()
                guard current == self.generation else { return }
                let redeemed = try await self.redeem(NIOSSHPrivateKey(ed25519Key: invite))
                guard current == self.generation else { return }
                let check = self.verifiedHostKey.map { HostCheck.pinned($0) } ?? .fingerprints(self.code.fingerprints)
                let parent: SSHParent
                do {
                    parent = try await SSHParent.connect(to: self.target, key: key, check: check,
                                                         deadline: timing.connect, sleep: timing.sleep)
                } catch LinkError.keyRefused where !redeemed {
                    throw PairingRefusal()
                }
                guard current == self.generation, !Task.isCancelled else {
                    parent.close()
                    return
                }
                do {
                    try await self.pin(parent, current)
                    await parent.shutdown()
                    self.added()
                } catch {
                    parent.close()
                    throw error
                }
            } catch {
                guard current == self.generation else { return }
                self.failed(error)
            }
        }
    }

    private var target: SSHTarget { SSHTarget(host: code.host, port: code.port, user: code.user) }

    // redeemed is false only when the host refused the code, at login or in its answer; a lost answer may follow a
    // redeem that landed, so it counts as redeemed and the iPhone's own key decides
    private func redeem(_ invite: NIOSSHPrivateKey) async throws -> Bool {
        let check = verifiedHostKey.map { HostCheck.pinned($0) } ?? .fingerprints(code.fingerprints)
        let parent: SSHParent
        do {
            parent = try await SSHParent.connect(to: target, key: invite, check: check, deadline: timing.connect, sleep: timing.sleep)
        } catch LinkError.keyRefused {
            return false
        } catch LinkError.closed where verifiedHostKey != nil {
            // a host at MaxAuthTries 1 drops a refused login; the iPhone's own key decides, pinned as before
            return false
        }
        verifiedHostKey = parent.hostKey
        guard let command = RemoteCommand(argv: ["ssh", "-T", code.host, "agtermctl phone redeem"]) else {
            parent.close()
            throw LinkError.closed("no redeem command")
        }
        let request = try JSONEncoder().encode(["key": keys.publicKeyLine, "name": deviceName])
        let run = timing.run
        let result = try? await Deadline.bounded(run, sleep: timing.sleep, error: .timedOut("redeem")) {
            try await parent.run(command, stdin: request)
        }
        await parent.shutdown()
        return result.map { $0.status == 0 } ?? true
    }

    /// cancel drops the attempt; a host that accepts the key after this saves nothing, and a kind probe still
    /// running leaves the saved host's kind unknown.
    func cancel() {
        generation += 1
        attempt?.cancel()
        attempt = nil
    }

    /// suspend ends the attempt as the app goes to the background: one not yet pinned starts again on `resume`, and
    /// one already pinned shows as paired with its kind unknown.
    func suspend() {
        guard attempt != nil else { return }
        cancel()
        if let pinned {
            state = .paired(pinned)
            return
        }
        suspended = true
    }

    func resume() {
        guard suspended else { return }
        suspended = false
        start()
    }

    private func pin(_ parent: SSHParent, _ current: Int) async throws {
        var host = Host(name: Host.name(for: code), address: code.host, port: code.port, user: code.user,
                        hostKey: String(openSSHPublicKey: parent.hostKey), lastSeen: Date())
        try store.add(host)
        pinned = host
        host.kind = await kind(of: parent)
        guard current == generation else { return }
        if let kind = host.kind { try? store.update(host.id) { $0.kind = kind } }
        state = .paired(host)
    }

    /// kind asks the host's `agtermctl version`: a Mac serving remote windows advertises its catalog there.
    private func kind(of parent: SSHParent) async -> Host.Kind? {
        guard let argv = try? RemoteSession.controlCommand(host: code.host, arguments: ["version"], controlPath: nil),
              let command = RemoteCommand(argv: argv),
              let result = try? await Deadline.bounded(timing.run, sleep: timing.sleep, error: .timedOut("run"), {
                  try await parent.run(command)
              }),
              case .serves(let kind) = Host.Kind.probe(status: result.status, stdout: result.stdout)
        else { return nil }
        return kind
    }

    private func failed(_ error: Error) {
        attempt = nil
        switch error {
        case let duplicate as HostStore.Duplicate:
            state = .duplicate(name: duplicate.name)
        case LinkError.keyRefused:
            state = .keyRefused
        case is PairingRefusal:
            state = .codeRefused
        case LinkError.presenceNeeded:
            state = .presenceNeeded
        case _ where (error as NSError).domain == LAError.errorDomain:
            // the Secure Enclave refused a grant still cached, as HostLink handles it
            keys.forget()
            state = .presenceNeeded
        case LinkError.hostKeyNotInCode(let presented):
            state = .hostKeyNotInCode(presented: presented)
        case LinkError.hostKeyChanged(let presented):
            state = .hostKeyChanged(presented: presented)
        default:
            state = .unreachable(String(describing: error))
        }
    }
}

/// PairingRefusal is a host that answered the code's login and refused the code.
struct PairingRefusal: Error {}
