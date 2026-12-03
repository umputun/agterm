import Foundation
import LocalAuthentication
import NIOSSH

/// PresenceGate asks for Face ID or the passcode before a dial and keeps the answer for five minutes, through redials and
/// short trips to the background. Dials waiting at the same time share one prompt.
@MainActor
final class PresenceGate {
    typealias Evaluate = @MainActor (LAContext) async throws -> Void

    static let lifetime: TimeInterval = 300

    private let now: () -> Date
    private let evaluate: Evaluate
    private var granted: (context: LAContext, at: Date)?
    private var pending: (context: LAContext, evaluation: Task<Void, Error>)?

    init(now: @escaping () -> Date = Date.init, evaluate: @escaping Evaluate = PresenceGate.authorizeSigning) {
        self.now = now
        self.evaluate = evaluate
    }

    /// context returns a context authorized for signing that never prompts again; `presenceNeeded` when the user
    /// declined or the prompt failed.
    func context() async throws -> LAContext {
        if let granted, now().timeIntervalSince(granted.at) < Self.lifetime { return granted.context }
        let attempt = pending ?? start()
        do {
            try await attempt.evaluation.value
        } catch {
            if pending?.context === attempt.context { pending = nil }
            throw LinkError.presenceNeeded
        }
        if pending?.context === attempt.context {
            pending = nil
            attempt.context.interactionNotAllowed = true
            granted = (attempt.context, now())
        }
        return attempt.context
    }

    private func start() -> (context: LAContext, evaluation: Task<Void, Error>) {
        let context = LAContext()
        let evaluate = evaluate
        let attempt = (context: context, evaluation: Task { @MainActor in try await evaluate(context) })
        pending = attempt
        return attempt
    }

    /// forget drops the kept answer, after the Secure Enclave refused a signature with it.
    func forget() {
        granted = nil
    }

    static func authorizeSigning(_ context: LAContext) async throws {
        _ = try await context.evaluateAccessControl(try DeviceKey.accessControl(), operation: .useKeySign,
                                                    localizedReason: "Unlock this iPhone's key to connect to your host")
    }
}

/// DeviceKeySource opens this iPhone's key for each dial, through the gate when the key needs Face ID.
@MainActor
final class DeviceKeySource: KeySource {
    let key: DeviceKey
    private let gate: PresenceGate

    init(key: DeviceKey, gate: PresenceGate = PresenceGate()) {
        self.key = key
        self.gate = gate
    }

    var publicKeyLine: String { key.line }

    func signingKey() async throws -> NIOSSHPrivateKey {
        try key.privateKey(context: DeviceKey.needsPresence ? try await gate.context() : nil)
    }

    func forget() {
        gate.forget()
    }
}
