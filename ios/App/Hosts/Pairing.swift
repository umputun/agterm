import agtermCore
import Foundation
import LocalAuthentication
import NIOSSH
import Observation

/// Pairing dials the host a pairing code names, accepts only a host key the code lists, and pins that key in the host
/// store the moment the host accepts the phone's key, before any command runs. `added` fires once a pinned host's
/// pairing connection has closed, so the host's own link never dials while this one is still open.
@MainActor
@Observable
final class Pairing {
    enum State: Equatable {
        case connecting
        /// keyRefused waits for an explicit Retry: refusals in a row make OpenSSH refuse this phone for minutes,
        /// even after its key is installed.
        case keyRefused
        case presenceNeeded
        /// hostKeyNotInCode is a host presenting a key its code does not list; there is no way past it.
        case hostKeyNotInCode(presented: String)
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
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var pinned: Host?
    @ObservationIgnored private var suspended = false

    init(code: PairingCode, store: HostStore, keys: KeySource, timing: LinkTiming = LinkTiming(),
         added: @escaping () -> Void = {}) {
        self.code = code
        self.store = store
        self.keys = keys
        self.timing = timing
        self.added = added
    }

    /// start makes one attempt; Retry calls it again.
    func start() {
        cancel()
        if let host = store.existing(code) {
            state = .duplicate(name: host.name)
            return
        }
        state = .connecting
        let current = generation
        attempt = Task { [code, keys, timing] in
            do {
                let key = try await keys.signingKey()
                guard current == self.generation else { return }
                let parent = try await SSHParent.connect(to: SSHTarget(host: code.host, port: code.port, user: code.user), key: key,
                                                         check: .fingerprints(code.fingerprints), deadline: timing.connect,
                                                         sleep: timing.sleep)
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
        case LinkError.presenceNeeded:
            state = .presenceNeeded
        case _ where (error as NSError).domain == LAError.errorDomain:
            // the Secure Enclave refused a grant still cached, as HostLink handles it
            keys.forget()
            state = .presenceNeeded
        case LinkError.hostKeyNotInCode(let presented):
            state = .hostKeyNotInCode(presented: presented)
        default:
            state = .unreachable(String(describing: error))
        }
    }
}
