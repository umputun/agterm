import agtermCore
import Foundation
import UserNotifications

/// PushAlert is a "needs you" notification's routing, as the relay builds its payload: the phone's own host id, the
/// pane the host saw waiting, and the held question when there was one. The relay lowercases every id.
struct PushAlert: Equatable, Sendable {
    let host: UUID
    let window: UUID
    let session: UUID
    let pane: UUID
    let question: String?

    init(host: UUID, window: UUID, session: UUID, pane: UUID, question: String? = nil) {
        self.host = host
        self.window = window
        self.session = session
        self.pane = pane
        self.question = question
    }

    init?(_ info: [AnyHashable: Any]) {
        func id(_ key: String) -> UUID? { (info[key] as? String).flatMap(UUID.init(uuidString:)) }
        guard let host = id("host"), let window = id("window"), let session = id("session"), let pane = id("pane") else {
            return nil
        }
        self.init(host: host, window: window, session: session, pane: pane, question: info["question"] as? String)
    }

    /// Target is where a tap lands once the host's catalog is fresh.
    enum Target: Equatable {
        case question(SessionList.Row)
        case session
        case list
    }

    /// target reads the session as the fresh catalog lists it, nil when it no longer does. A question other than the
    /// alert's means the alerted one was settled, so the tap stays on the list.
    func target(_ row: SessionList.Row?) -> Target {
        guard let row, !row.ended else { return .list }
        if let held = row.question { return question == nil || question == held.ask.id ? .question(row) : .list }
        return question == nil ? .session : .list
    }

    /// catalogWindow is the key of the catalog that lists the session: agterm-server has one catalog with no window.
    func catalogWindow(_ kind: Host.Kind) -> UUID? {
        kind == .server ? nil : window
    }

    /// settled names the delivered alerts of `host`'s catalog `window` whose session is no longer among `waiting`.
    static func settled(_ delivered: [(id: String, alert: PushAlert)], host: UUID, window: UUID?, kind: Host.Kind,
                        waiting: Set<UUID>) -> [String] {
        delivered.filter { $0.alert.host == host && $0.alert.catalogWindow(kind) == window && !waiting.contains($0.alert.session) }
            .map(\.id)
    }
}

/// DeliveredAlerts clears notifications a fresh catalog shows are no longer waiting.
struct DeliveredAlerts {
    let clear: @MainActor (_ host: UUID, _ window: UUID?, _ kind: Host.Kind, _ waiting: Set<UUID>) -> Void

    static let live = DeliveredAlerts { host, window, kind, waiting in
        let center = UNUserNotificationCenter.current()
        Task { @MainActor in
            let delivered = await center.deliveredNotifications().compactMap { note in
                PushAlert(note.request.content.userInfo).map { (id: note.request.identifier, alert: $0) }
            }
            let gone = PushAlert.settled(delivered, host: host, window: window, kind: kind, waiting: waiting)
            if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
        }
    }

    static let none = DeliveredAlerts { _, _, _, _ in }
}
