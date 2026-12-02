import Foundation

/// ChannelKind is what a channel on a host connection is for; each kind has its own share of the connection.
enum ChannelKind: String, Sendable {
    case catalog, presentation, attach, oneShot
}

/// ChannelBudget keeps one connection within a stock sshd's `MaxSessions 10`: five catalog streams, one
/// presentation stream, one attach and two one-shot commands. A stream past its share is refused at once, while
/// one-shots queue in order for a free slot, since a burst of them at connect is normal.
@MainActor
final class ChannelBudget {
    static let limits: [ChannelKind: Int] = [.catalog: 5, .presentation: 1, .attach: 1, .oneShot: 2]

    private var used: [ChannelKind: Int] = [:]
    private var waiting: [(id: UUID, resume: CheckedContinuation<Bool, Never>)] = []
    private var closed = false

    /// take claims a slot of `kind` if one is free.
    func take(_ kind: ChannelKind) -> Bool {
        guard !closed, used[kind, default: 0] < Self.limits[kind, default: 0] else { return false }
        used[kind, default: 0] += 1
        return true
    }

    /// release returns a slot; a one-shot slot passes straight to the first command waiting for one.
    func release(_ kind: ChannelKind) {
        guard used[kind, default: 0] > 0 else { return }
        if kind == .oneShot, !waiting.isEmpty {
            waiting.removeFirst().resume.resume(returning: true)
            return
        }
        used[kind, default: 0] -= 1
    }

    /// queueOneShot waits for a one-shot slot; false when the task was cancelled before one came free.
    func queueOneShot() async -> Bool {
        if take(.oneShot) { return true }
        guard !closed else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                waiting.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.dropWaiter(id) }
        }
    }

    /// close wakes queued one-shots empty-handed when the connection is gone. Each connection has its own budget,
    /// so a channel of a lost connection that releases late never frees a slot of the next one.
    func close() {
        closed = true
        let queued = waiting
        waiting = []
        for waiter in queued { waiter.resume.resume(returning: false) }
    }

    private func dropWaiter(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
        waiting.remove(at: index).resume.resume(returning: false)
    }
}
