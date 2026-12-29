import Foundation

/// Event kinds retained by the app-run control event ring.
public enum ControlEventKind: String, Codable, CaseIterable, Sendable, Equatable {
    case status
    case notify
    case sessionCreated = "session.created"
    case sessionClosed = "session.closed"
    case sessionSelected = "session.selected"
    case treeChanged = "tree.changed"
    case paneSplit = "pane.split"
    case paneScratch = "pane.scratch"
    case paneFocused = "pane.focused"
    case remoteOpened = "remote.opened"
    case remoteClosed = "remote.closed"
    case appLaunched = "app.launched"
    case message
    case openerRun = "opener.run"
    case progress
    case reviewOpened = "review.opened"
    case reviewChanged = "review.changed"
    case reviewLater = "review.later"
    case reviewEnded = "review.ended"
    case page
}

/// Kind-specific event data. Optional fields keep the encoded payload compact while preserving one
/// stable object shape for shell/JSON consumers.
public struct ControlEventPayload: Codable, Sendable, Equatable {
    public var name: String?
    public var status: String?
    public var pane: String?
    public var blink: Bool?
    public var color: String?
    /// The `status` event's per-call glyph silhouette (a `StatusShape` raw value), nil when the glyph uses the
    /// Settings shape / default plain circle. A shape-only change emits a `status` event, unexplainable without it.
    public var shape: String?
    /// previous is what the event replaced. On `status` it is the status before the accepted write, equal
    /// to `status` when only shape, color, pane or blink changed. On `session.selected` it is the id of
    /// the session that lost the selection, nil when there was none.
    public var previous: String?
    public var title: String?
    public var body: String?
    /// The `remote.opened` / `remote.closed` ssh destination the row is attached to, as `zmx attach` was
    /// given it.
    public var host: String?
    /// The `pane.focused` pane's surface token, the value `tree` reports as `surfaces[].paneID`; nil while
    /// that pane's surface does not exist yet.
    public var paneID: String?
    /// The `session.created` companion's parent id; nil for a top-level session.
    public var parent: String?
    /// The `message` event's sender address, nil for a sender outside agterm.
    public var from: String?
    /// The `message` event's message id; the body is never carried.
    public var messageID: String?
    /// The `remote.opened` / `remote.closed` row's session id on its origin, the id `zmx attach` takes.
    public var remoteSessionID: String?
    /// The `opener.run` file the rule's command received.
    public var path: String?
    /// The `opener.run` rule's selector list as `keymap.conf` wrote it.
    public var selector: String?
    /// The `progress` pane's resulting report state, nil on `cleared`.
    public var state: String?
    /// The `progress` change: started, resumed, paused, error or cleared.
    public var transition: String?
    /// The `progress` report's percent, nil when it carried none.
    public var percent: Int?
    /// Why a `progress` report was cleared.
    public var reason: String?
    /// The `review.*` review's id and draft revision, and on `review.ended` how it ended and by which route.
    public var review: String?
    public var revision: Int?
    public var outcome: String?
    public var by: String?
    /// The `page` event's page id, the name its document passed to `agterm.emit`, and the JSON sent with it: nil when
    /// none was, `.null` for an explicit null.
    public var page: String?
    public var event: String?
    var data: PageEventData?
    public var pageData: ControlJSON? {
        get { try? data?.value }
        set { data = newValue.map(PageEventData.decoded) }
    }

    public init(name: String? = nil, status: String? = nil, pane: String? = nil,
                blink: Bool? = nil, color: String? = nil, shape: String? = nil,
                previous: String? = nil, title: String? = nil, body: String? = nil,
                host: String? = nil, paneID: String? = nil, parent: String? = nil,
                from: String? = nil, messageID: String? = nil, remoteSessionID: String? = nil,
                path: String? = nil, selector: String? = nil, state: String? = nil,
                transition: String? = nil, percent: Int? = nil, reason: String? = nil) {
        self.state = state
        self.transition = transition
        self.percent = percent
        self.reason = reason
        self.remoteSessionID = remoteSessionID
        self.path = path
        self.selector = selector
        self.parent = parent
        self.from = from
        self.messageID = messageID
        self.name = name
        self.status = status
        self.pane = pane
        self.blink = blink
        self.color = color
        self.shape = shape
        self.previous = previous
        self.title = title
        self.body = body
        self.host = host
        self.paneID = paneID
    }
}

private extension KeyedDecodingContainer {
    // keeps an explicit null in payload.data, as ControlResult does for result.value
    func decodeIfPresent(_: PageEventData.Type, forKey key: Key) throws -> PageEventData? {
        guard contains(key) else { return nil }
        return try decode(PageEventData.self, forKey: key)
    }
}

/// An event before the ring assigns its app-run sequence and timestamp.
public struct ControlEventDraft: Sendable, Equatable {
    public let kind: ControlEventKind
    public let window: String?
    public let workspace: String?
    public let session: String?
    public let payload: ControlEventPayload

    public init(kind: ControlEventKind, window: String? = nil, workspace: String? = nil,
                session: String? = nil, payload: ControlEventPayload = ControlEventPayload()) {
        self.kind = kind
        self.window = window
        self.workspace = workspace
        self.session = session
        self.payload = payload
    }
}

/// One immutable entry in the event ring.
public struct ControlEvent: Codable, Sendable, Equatable {
    public let seq: UInt64
    public let ts: TimeInterval
    public let kind: ControlEventKind
    public let window: String?
    public let workspace: String?
    public let session: String?
    public let payload: ControlEventPayload

    public init(seq: UInt64, ts: TimeInterval, kind: ControlEventKind,
                window: String? = nil, workspace: String? = nil, session: String? = nil,
                payload: ControlEventPayload = ControlEventPayload()) {
        self.seq = seq
        self.ts = ts
        self.kind = kind
        self.window = window
        self.workspace = workspace
        self.session = session
        self.payload = payload
    }

    public init(seq: UInt64, ts: TimeInterval, draft: ControlEventDraft) {
        self.init(seq: seq, ts: ts, kind: draft.kind, window: draft.window,
                  workspace: draft.workspace, session: draft.session, payload: draft.payload)
    }
}

/// An independent consumer's position within one app run.
public struct ControlEventCursor: Sendable, Equatable {
    public let run: UUID
    public let after: UInt64

    public init(run: UUID, after: UInt64) {
        self.run = run
        self.after = after
    }
}

/// A page returned by a ring read. `next` is the global sequence through which the ring scanned,
/// including filtered-out entries.
public struct ControlEventBatch: Codable, Sendable, Equatable {
    public let run: UUID
    public let next: UInt64
    public let items: [ControlEvent]

    public init(run: UUID, next: UInt64, items: [ControlEvent]) {
        self.run = run
        self.next = next
        self.items = items
    }
}

/// Cursor failures that require the caller to choose whether to rebaseline.
public enum ControlEventReadError: String, Sendable, Equatable {
    case runChanged = "event run changed"
    case cursorExpired = "event cursor expired"
    case cursorAhead = "event cursor is ahead of the current sequence"
}

/// Stable dispatcher validation errors shared with CLI and socket tests.
public enum ControlEventRequestError {
    public static let cursorPair = "events.read requires --run and --after together"
    public static let invalidCursor = "invalid event cursor"
    public static let invalidRun = "invalid event run id"
    public static let invalidLimit = "event limit must be between 1 and 1000"

    public static func invalidKind(_ kind: String) -> String {
        "invalid event kind: \(kind)"
    }
}

/// A successful page or a loud cursor failure carrying the ring's current anchor.
public enum ControlEventReadResult: Sendable, Equatable {
    case batch(ControlEventBatch)
    case failure(ControlEventReadError, anchor: ControlEventBatch)
}

/// Bounded, non-destructive event history for one app process. Main-actor isolation matches the model
/// mutation and control-dispatch seams, so the ring needs no lock or subscriber lifecycle.
@MainActor
public final class ControlEventRing {
    public static let defaultCapacity = 4_096

    private let capacity: Int
    private let runID: UUID
    private let now: () -> Date
    private var entries: [ControlEvent] = []
    private var currentSequence: UInt64 = 0

    public init(capacity: Int = ControlEventRing.defaultCapacity,
                runID: UUID = UUID(), now: @escaping () -> Date = Date.init) {
        precondition(capacity > 0, "event ring capacity must be positive")
        self.capacity = capacity
        self.runID = runID
        self.now = now
    }

    /// Append one event, assigning the next sequence and current Unix timestamp.
    @discardableResult
    public func append(_ draft: ControlEventDraft) -> ControlEvent {
        currentSequence += 1
        let event = ControlEvent(seq: currentSequence, ts: now().timeIntervalSince1970, draft: draft)
        entries.append(event)
        if entries.count > capacity {
            entries.removeFirst(entries.count - capacity)
        }
        return event
    }

    /// Read retained entries after `cursor`, optionally filtering by kind. A nil cursor is the
    /// subscribe-from-now bootstrap: it anchors at the tail and intentionally returns no history.
    public func read(cursor: ControlEventCursor?, kinds: Set<ControlEventKind>? = nil,
                     limit: Int = 100) -> ControlEventReadResult {
        let anchor = ControlEventBatch(run: runID, next: currentSequence, items: [])
        guard let cursor else { return .batch(anchor) }
        guard cursor.run == runID else { return .failure(.runChanged, anchor: anchor) }
        guard cursor.after <= currentSequence else { return .failure(.cursorAhead, anchor: anchor) }
        guard cursor.after < currentSequence, let oldest = entries.first?.seq else { return .batch(anchor) }
        guard cursor.after >= oldest - 1 else { return .failure(.cursorExpired, anchor: anchor) }

        // subtract the boundary first to avoid UInt64 underflow at after == oldest - 1
        var items: [ControlEvent] = []
        for event in entries[Int(cursor.after - (oldest - 1))...] {
            guard kinds == nil || kinds!.contains(event.kind) else { continue }
            items.append(event)
            if items.count == limit {
                return .batch(ControlEventBatch(run: runID, next: event.seq, items: items))
            }
        }
        return .batch(ControlEventBatch(run: runID, next: currentSequence, items: items))
    }

    /// readResponse is `read` as the `events.read` reply: a failure still carries the anchor to resume from.
    public func readResponse(_ options: ControlEventReadOptions) -> ControlResponse {
        switch read(cursor: options.cursor, kinds: options.kinds, limit: options.limit) {
        case .batch(let batch):
            return ControlResponse(ok: true, result: ControlResult(events: batch))
        case .failure(let error, let anchor):
            return ControlResponse(ok: false, result: ControlResult(events: anchor), error: error.rawValue)
        }
    }
}
