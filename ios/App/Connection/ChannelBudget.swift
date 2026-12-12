import Foundation

/// ChannelKind is what a channel on a host connection is for; each kind has its own share of the connection.
enum ChannelKind: String, Sendable {
    case catalog, presentation, attach, oneShot, page
}

/// ChannelBudget keeps one connection within a stock sshd's `MaxSessions 10`: three catalog streams, one
/// presentation stream, one attach, two one-shot commands and two page channels. A stream past its share is refused
/// at once, while one-shots and page channels queue in order for a free slot of their kind.
@MainActor
final class ChannelBudget {
    static let limits: [ChannelKind: Int] = [.catalog: 3, .presentation: 1, .attach: 1, .oneShot: 2, .page: 2]

    private var used: [ChannelKind: Int] = [:]
    private var waiting: [(id: UUID, kind: ChannelKind, resume: CheckedContinuation<Bool, Never>)] = []
    private var closed = false

    /// take claims a slot of `kind` if one is free.
    func take(_ kind: ChannelKind) -> Bool {
        guard !closed, used[kind, default: 0] < Self.limits[kind, default: 0] else { return false }
        used[kind, default: 0] += 1
        return true
    }

    /// release returns a slot; it passes straight to the first channel waiting for one of its kind.
    func release(_ kind: ChannelKind) {
        guard used[kind, default: 0] > 0 else { return }
        if let index = waiting.firstIndex(where: { $0.kind == kind }) {
            waiting.remove(at: index).resume.resume(returning: true)
            return
        }
        used[kind, default: 0] -= 1
    }

    /// queue waits for a slot of `kind`; false when the task was cancelled before one came free.
    func queue(_ kind: ChannelKind) async -> Bool {
        if take(kind) { return true }
        guard !closed else { return false }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled {
                    continuation.resume(returning: false)
                    return
                }
                waiting.append((id, kind, continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.dropWaiter(id) }
        }
    }

    /// close wakes queued channels empty-handed when the connection is gone. Each connection has its own budget,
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
