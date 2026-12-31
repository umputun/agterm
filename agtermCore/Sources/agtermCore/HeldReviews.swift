import Foundation
import Observation

/// HeldReviews keeps a mark on disk for each review this machine is opening. A mark an earlier run left means agterm died
/// while that review opened, so it is held: shown without its content until the user opens it again.
@MainActor
@Observable
public final class HeldReviews {
    public static let shared = HeldReviews()

    public private(set) var held: Set<UUID> = []
    /// opening is the page that opens each review: a review moved meanwhile has a newer one, whose mark stays.
    @ObservationIgnored private var opening: [UUID: UUID] = [:]
    @ObservationIgnored private var directory: URL?

    public init() {}

    /// load takes `directory` as the place of the marks and holds every review an earlier run left one for.
    public func load(from directory: URL) {
        self.directory = directory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        held = Set(names.compactMap(UUID.init))
    }

    /// open takes the hold off review `id`, whose old mark stays until its new page has one.
    public func open(_ id: UUID) { held.remove(id) }

    /// begin marks review `id` as opening on `page`. A disk that refuses the mark leaves it unprotected.
    public func begin(_ id: UUID, on page: UUID) {
        opening[id] = page
        guard let directory else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? Data().write(to: mark(id, in: directory))
    }

    /// finish takes the mark away once review `id` is open on `page`, or `page` is gone.
    public func finish(_ id: UUID, on page: UUID) {
        if opening[id] == page { forget(id) }
    }

    /// finishAll takes away the marks of this run for a quit, which no review caused.
    public func finishAll() { opening.keys.forEach(forget) }

    /// forget drops the mark and the hold of review `id`, which ended.
    public func forget(_ id: UUID) {
        held.remove(id)
        opening[id] = nil
        if let directory { try? FileManager.default.removeItem(at: mark(id, in: directory)) }
    }

    private func mark(_ id: UUID, in directory: URL) -> URL { directory.appendingPathComponent(id.uuidString) }
}
