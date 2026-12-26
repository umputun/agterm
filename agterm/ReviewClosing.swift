import AppKit
import agtermCore

/// ReviewClosing saves what is still typed in the reviews a closing window or a quit puts away, one whose row is detached
/// included. A review kept or shown on another machine is given three seconds.
@MainActor
struct ReviewClosing {
    private struct Item {
        let title: String
        let screen: (any ReviewScreen)?
        /// kept is the review's id when this machine keeps it, nil when it only shows it.
        let kept: UUID?
    }

    private let reviews: [Item]

    init(_ stores: [AppStore]) {
        let sessions = stores.flatMap(\.workspaces).flatMap(\.sessions), registry = ReviewRegistry.shared
        let windows = Set(stores.compactMap(\.windowID))
        let kept = registry.reviews(where: { $0.window.map(windows.contains) == true })
            .map { Item(title: $0.review.title, screen: registry.screen(of: $0.review.id), kept: $0.review.id) }
        let shown = sessions.flatMap(\.shownReplicas).compactMap { page -> Item? in
            HtmlOverlayRegistry.shared.existing(page.id)?.reviewed?.replica.map { Item(title: page.identity, screen: $0, kept: nil) }
        }
        reviews = kept + shown
    }

    /// isNeeded is false when no review has a screen or an unsaved change.
    var isNeeded: Bool { reviews.contains { $0.screen != nil || $0.kept.flatMap { ReviewRegistry.shared.entry($0) }?.unsaved == true } }

    /// save has every screen save what was typed there and says which reviews could not, nil when all is saved.
    func save() async -> String? {
        let answers = reviews.map { review in
            Task {
                let answer = await review.screen?.answer(within: .seconds(3)) ?? .saved
                guard answer == .saved || answer == .unsaved, let id = review.kept else { return answer }
                return ReviewRegistry.shared.saveAgain(id) ? .saved : .unsaved
            }
        }
        var problems: [String] = []
        for (review, answer) in zip(reviews, answers) {
            if let problem = await answer.value.problem { problems.append("The last change of the review “\(review.title)” is not saved: \(problem).") }
        }
        return problems.isEmpty ? nil : problems.joined(separator: "\n")
    }

    /// keepOpen gives the input back when nothing closes after all.
    func keepOpen() {
        for review in reviews { review.screen?.resume() }
    }

    /// leave tells the machines whose reviews are shown here that no more text comes, for an app that ends next. Without
    /// it they warn that some may be missing.
    func leave() async {
        let goodbyes = reviews.compactMap { $0.screen as? ReviewReplica }.map { shown in Task { await shown.sendLast() } }
        guard !goodbyes.isEmpty else { return }
        let (said, end) = AsyncStream<Void>.makeStream()
        let limit = Task {
            try? await Task.sleep(for: .seconds(1))
            end.finish()
        }
        Task {
            for goodbye in goodbyes { await goodbye.value }
            end.finish()
        }
        for await _ in said {}
        limit.cancel()
    }

    /// saveNow asks every screen to save and waits for none, for an app that ends at once.
    func saveNow() {
        for review in reviews { review.screen?.flush { _ in } }
    }

    /// save saves as above and, when a review could not be saved, asks in `window` whether to go on without that text.
    /// It returns false when the user keeps it open, with the input given back.
    func save(orAsk title: String, in window: NSWindow?) async -> Bool {
        guard let problem = await save() else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "A review is not saved"
        alert.informativeText = problem
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: title)
        let answer = if let window { await alert.beginSheetModal(for: window) } else { alert.runModal() }
        if answer != .alertSecondButtonReturn { keepOpen() }
        return answer == .alertSecondButtonReturn
    }
}
