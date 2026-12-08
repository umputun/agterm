import Foundation

/// NavigationHistory is a window's browser-style Back/Forward list of visited sessions. `index` is the current
/// entry; -1 means none, so Back is unavailable and Forward starts at entry 0. Entries of sessions outside the
/// caller's valid set are skipped by the target search but kept, so they come back when the view widens.
public struct NavigationHistory: Equatable, Sendable {
    public static let limit = 50

    public private(set) var entries: [UUID] = []
    public private(set) var index = -1

    public init() {}

    /// record notes a user move from `from` to `to`: entries after the current one are dropped, `from` is
    /// appended unless it already is the current entry, then `to`. No-op without an origin (a first selection
    /// is placement, not a move) or when nothing moved.
    public mutating func record(to: UUID, from: UUID?) {
        guard let from, from != to else { return }
        entries.removeSubrange((index + 1)...)
        if entries.last != from { entries.append(from) }
        entries.append(to)
        if entries.count > Self.limit { entries.removeFirst(entries.count - Self.limit) }
        index = entries.count - 1
    }

    /// backTarget is the nearest entry at or before the cursor that is in `valid` and is not `current`, with its
    /// position. The cursor entry counts when it is not `current`: an unrecorded move left the selection elsewhere,
    /// and Back returns to the last recorded visit.
    public func backTarget(current: UUID?, valid: Set<UUID>) -> (id: UUID, position: Int)? {
        guard index >= 0 else { return nil }
        let start = entries[index] == current ? index - 1 : index
        return target(in: stride(from: start, through: 0, by: -1), current: current, valid: valid)
    }

    /// forwardTarget is the nearest entry after the cursor that is in `valid` and is not `current`, with its position.
    public func forwardTarget(current: UUID?, valid: Set<UUID>) -> (id: UUID, position: Int)? {
        target(in: stride(from: index + 1, to: entries.count, by: 1), current: current, valid: valid)
    }

    public mutating func move(to position: Int) {
        guard entries.indices.contains(position) else { return }
        index = position
    }

    /// remove drops every entry of `ids`. A surviving current entry keeps the cursor; a removed one leaves it
    /// between the same survivors, so Back and Forward still mean what they meant.
    public mutating func remove(_ ids: Set<UUID>) {
        guard entries.contains(where: ids.contains) else { return }
        let kept = index >= 0 ? entries[...index].count { !ids.contains($0) } : 0
        entries.removeAll { ids.contains($0) }
        index = kept - 1
    }

    private func target(in positions: some Sequence<Int>, current: UUID?, valid: Set<UUID>) -> (id: UUID, position: Int)? {
        for position in positions where entries[position] != current && valid.contains(entries[position]) {
            return (entries[position], position)
        }
        return nil
    }
}
