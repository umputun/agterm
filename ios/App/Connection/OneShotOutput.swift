import Foundation
import NIOConcurrencyHelpers

/// OneShotOutput collects a one-shot command's stdout to its end, refusing more than a command's answer needs.
final class OneShotOutput: Sendable {
    static let maxBytes = 1 << 20

    private struct State {
        var stdout = Data()
        var result: Result<(status: Int32, stdout: String), Error>?
        var waiter: CheckedContinuation<(status: Int32, stdout: String), Error>?
    }

    private let state = NIOLockedValueBox(State())

    var events: ChildEvents {
        ChildEvents(
            started: {},
            output: { [self] data, stderr in
                guard !stderr else { return true }
                let fits = state.withLockedValue { value -> Bool in
                    guard value.stdout.count + data.count <= Self.maxBytes else { return false }
                    value.stdout.append(data)
                    return true
                }
                if !fits { finish(.failure(LinkError.overflow)) }
                return fits
            },
            refused: { [self] what in finish(.failure(LinkError.refused(what))) },
            closed: { [self] status in
                let stdout = state.withLockedValue { $0.stdout }
                finish(.success((status ?? -1, String(decoding: stdout, as: UTF8.self))))
            })
    }

    /// result waits for the command's end.
    func result() async throws -> (status: Int32, stdout: String) {
        try await withCheckedThrowingContinuation { continuation in
            let done = state.withLockedValue { value -> Result<(status: Int32, stdout: String), Error>? in
                if value.result == nil { value.waiter = continuation }
                return value.result
            }
            if let done { continuation.resume(with: done) }
        }
    }

    private func finish(_ result: Result<(status: Int32, stdout: String), Error>) {
        let waiter = state.withLockedValue { value -> CheckedContinuation<(status: Int32, stdout: String), Error>? in
            guard value.result == nil else { return nil }
            value.result = result
            defer { value.waiter = nil }
            return value.waiter
        }
        waiter?.resume(with: result)
    }
}
