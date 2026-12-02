import agtermCore

/// LeadTracker follows one attach's role reports. It adds to `ZmxLeadState` the one case that state reports as no
/// change: the lead lost and won back between two reports, seen only as a higher generation of the same role. The
/// host may have routed work elsewhere in between, so the lead is withdrawn and reported again.
struct LeadTracker: Equatable {
    enum Change: Equatable {
        case none
        case role(ZmxLeadRole)
        /// regained is the lead again at a higher generation with no report of losing it.
        case regained
    }

    private(set) var state: ZmxLeadState
    private var generation: UInt32?

    init(attachment: ZmxLeadAttachment) {
        state = ZmxLeadState(attachment: attachment)
    }

    var role: ZmxLeadRole? { state.role }
    var attachment: ZmxLeadAttachment { state.attachment }

    /// apply reads a terminal title; a report for another attach, a repeat or an older generation changes nothing.
    mutating func apply(title: String) -> Change {
        guard let notice = ZmxLeadNotice(title: title), notice.nonce == state.attachment.nonce else { return .none }
        let previous = generation
        let before = state.role
        if let previous, notice.generation < previous { return .none }
        generation = notice.generation
        if state.apply(notice) { return .role(notice.role) }
        guard let previous, notice.generation > previous, before == .leader, notice.role == .leader else { return .none }
        return .regained
    }
}
