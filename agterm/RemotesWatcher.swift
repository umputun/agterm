import Foundation
import Observation
import agtermCore

/// RemotesWatcher re-reads `remotes.conf` into `entries` when the file or its directory changes, and works out
/// which entries name this Mac off the main thread, publishing both together.
@MainActor
@Observable
final class RemotesWatcher {
    private(set) var entries: [RemoteEntry] = []
    private(set) var selfDestinations: Set<String> = []
    /// issueCount is how many problems the file has: its parse diagnostics, or one when it cannot be read.
    private(set) var issueCount = 0
    @ObservationIgnored private var url: URL
    @ObservationIgnored private var sources: [DispatchSourceFileSystemObject] = []
    @ObservationIgnored private let onIssues: (Int) -> Void
    @ObservationIgnored private var requested: [RemoteEntry]?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var published = 0
    @ObservationIgnored private var waiters: [CheckedContinuation<Void, Never>] = []

    var others: [RemoteEntry] { entries.filter { !selfDestinations.contains($0.destination) } }

    /// `onIssues` runs when an edit turns a clean file into one with problems, once per such episode.
    init(url: URL, onIssues: @escaping (Int) -> Void = { _ in }) {
        self.url = url
        self.onIssues = onIssues
        refresh(reporting: false)
    }

    isolated deinit {
        sources.forEach { $0.cancel() }
    }

    /// watch switches to another file, as a config directory change does.
    func watch(_ url: URL) {
        self.url = url
        refresh(reporting: false)
    }

    /// recheck works out again which entries name this Mac, whose addresses change with the network.
    func recheck() {
        classify(requested ?? entries)
    }

    /// settled returns once the entries read last are published with their self flags.
    func settled() async {
        guard published != generation else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    /// refresh re-arms on every event: an editor that saves by replacing the file leaves the old descriptor
    /// on a file nothing names any more, and a directory created later is only visible from its parent.
    private func refresh(reporting: Bool) {
        let loaded = try? RemotesFile.load(at: url)
        let entries = loaded?.remotes.entries ?? []
        if entries != requested { classify(entries) }
        let issues = loaded?.diagnostics.count ?? 1
        let turnedBad = issueCount == 0 && issues > 0
        if issues != issueCount { issueCount = issues }
        if reporting, turnedBad { onIssues(issues) }
        sources.forEach { $0.cancel() }
        sources = watchedPaths().compactMap(source)
    }

    // the list on screen stays until the pass lands, so an edit or a path change never empties the pickers
    private func classify(_ entries: [RemoteEntry]) {
        requested = entries
        generation += 1
        let current = generation
        let destinations = entries.map(\.destination)
        let work: @Sendable () -> Void = { [weak self] in
            let found = RemoteSelf.selfDestinations(destinations)
            Task { @MainActor in self?.publish(entries, selfDestinations: found, generation: current) }
        }
        Thread.detachNewThread(work)
    }

    private func publish(_ entries: [RemoteEntry], selfDestinations: Set<String>, generation current: Int) {
        guard current == generation else { return }
        if entries != self.entries { self.entries = entries }
        if selfDestinations != self.selfDestinations { self.selfDestinations = selfDestinations }
        published = current
        let resumed = waiters
        waiters = []
        resumed.forEach { $0.resume() }
    }

    /// watchedPaths includes a symlink target's directory, so a target recreated later is observed.
    private func watchedPaths() -> [String] {
        var paths = [url.path, Self.nearestExistingDirectory(of: url)]
        if let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) {
            let target = URL(fileURLWithPath: destination, relativeTo: url.deletingLastPathComponent())
            let directory = Self.nearestExistingDirectory(of: target.standardizedFileURL)
            if !paths.contains(directory) { paths.append(directory) }
        }
        return paths
    }

    private func source(for path: String) -> DispatchSourceFileSystemObject? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.refresh(reporting: true) }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }

    private static func nearestExistingDirectory(of url: URL) -> String {
        var directory = url.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: directory.path), directory.path != "/" {
            directory = directory.deletingLastPathComponent()
        }
        return directory.path
    }
}
