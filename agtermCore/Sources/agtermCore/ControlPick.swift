/// One caller-provided choice displayed by the native picker.
public struct ControlPickItem: Codable, Sendable, Equatable {
    public static let maxItems = 1_000

    public let id: String
    public let label: String
    public let subtitle: String?
    /// status is the row's glyph in `session.status` values; absent or idle draws none.
    public let status: String?
    public let statusColor: String?
    public let statusShape: String?
    /// search is hidden text the picker also matches, never shown; see `pickRank` for the rule.
    public let search: String?

    public init(id: String, label: String, subtitle: String? = nil, status: String? = nil,
                statusColor: String? = nil, statusShape: String? = nil, search: String? = nil) {
        self.id = id
        self.label = label
        self.subtitle = subtitle
        self.status = status
        self.statusColor = statusColor
        self.statusShape = statusShape
        self.search = search
    }

    var searchPrepared: ControlPickItem {
        guard let search else { return self }
        return ControlPickItem(id: id, label: label, subtitle: subtitle, status: status, statusColor: statusColor,
                               statusShape: statusShape, search: pickSearchForm(search))
    }

    /// indicator drops unknown values: app-built items bypass `pick.open` validation.
    public var indicator: AgentIndicator {
        guard let parsed = status.flatMap(AgentStatus.init(rawValue:)), parsed != .idle else { return AgentIndicator() }
        return AgentIndicator(status: parsed, color: statusColor, shape: statusShape.flatMap(StatusShape.init(rawValue:)))
    }
}

/// The state or terminal outcome returned by `pick.result`.
public enum ControlPickOutcome: String, Codable, Sendable, CaseIterable {
    case pending
    case picked
    case custom
    case cancelled
}

/// The nested wire payload returned by `pick.result`.
public struct ControlPickResult: Codable, Sendable, Equatable {
    public let result: ControlPickOutcome
    public let id: String?
    public let label: String?
    public let index: Int?
    public let query: String?

    public init(result: ControlPickOutcome, id: String? = nil, label: String? = nil,
                index: Int? = nil, query: String? = nil) {
        self.result = result
        self.id = id
        self.label = label
        self.index = index
        self.query = query
    }
}

/// A completed picker result paired with the picker id that produced it. `sequence` orders results
/// across windows so the app-wide retention evicts the oldest ANSWER rather than the oldest transfer;
/// it is internal bookkeeping and never crosses the wire.
public struct ResolvedPick: Codable, Sendable, Equatable {
    public let id: String
    public let result: ControlPickResult
    public let sequence: Int

    public init(id: String, result: ControlPickResult, sequence: Int = 0) {
        self.id = id
        self.result = result
        self.sequence = sequence
    }
}
