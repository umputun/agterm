import agtermCore
import SwiftUI

/// QuestionSheet answers an agent question the host holds for the list, without opening the session. It shows the
/// pane's answer card; "Open Session" leaves the question to the terminal instead.
struct QuestionSheet: View {
    let name: String
    let question: CatalogQuestion
    /// source is what the list holds for the session now: a current question of another id or none means this one ended.
    let source: HostSessions.QuestionSource
    let answer: (PresentationAskAnswer, UUID) async -> HostSessions.QuestionReply
    let openSession: () -> Void
    @State private var card: PaneAsk
    @State private var notice: String?
    /// endedHere is the host's own word that the question ended, which no catalog update can undo.
    @State private var endedHere: String?
    /// unconfirmed is an answer whose reply was lost: the host may have taken it.
    @State private var unconfirmed = false
    @Environment(\.dismiss) private var dismiss

    init(name: String, question: CatalogQuestion, source: HostSessions.QuestionSource,
         answer: @escaping (PresentationAskAnswer, UUID) async -> HostSessions.QuestionReply, openSession: @escaping () -> Void) {
        self.name = name
        self.question = question
        self.source = source
        self.answer = answer
        self.openSession = openSession
        _card = State(initialValue: Self.card(question, now: Date()))
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let context = question.context {
                        QuestionExcerpt(text: context)
                        Divider()
                    }
                    if let ended {
                        Label(ended, systemImage: "checkmark.circle")
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("question-ended")
                    } else {
                        if let waiting {
                            Label(waiting, systemImage: "arrow.triangle.2.circlepath")
                                .foregroundStyle(.secondary)
                                .accessibilityIdentifier("question-reconnecting")
                        }
                        AskCard(card: card, side: nil, press: press)
                            .disabled(waiting != nil)
                    }
                    if let notice {
                        Text(notice).font(.callout).foregroundStyle(.red).accessibilityIdentifier("question-notice")
                    }
                }
                .padding()
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Open Session") {
                        dismiss()
                        openSession()
                    }
                    .disabled(waiting != nil || source == .windowClosed)
                    .accessibilityIdentifier("question-open-session")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .accessibilityIdentifier("question-sheet")
    }

    /// waiting says why the question can be neither answered nor called ended now.
    private var waiting: String? {
        switch source {
        case .reconnecting: "Reconnecting…"
        case .unavailable(let reason): reason
        case .windowClosed, .current: nil
        }
    }

    private var ended: String? {
        if let endedHere { return endedHere }
        if source == .windowClosed { return Self.windowClosed }
        guard !card.sent, case .current(let live) = source, live?.ask.id != question.ask.id else { return nil }
        return Self.endedElsewhere
    }

    static let endedElsewhere = "No longer waiting here: it was answered in the terminal, handed back, or ran out of time."
    static let windowClosed = "No longer waiting here: its window was closed on the Mac."
    static let endedAfterLostReply = "No longer waiting here. Your earlier answer may have reached it; open the session to check."

    private func press(_ index: Int) {
        guard var sent = card.answer(buttonAt: index, now: Date()) else { return }
        sent.button = sent.button ?? question.ask.cancelID
        notice = nil
        Task {
            switch await answer(sent, question.pane) {
            case .accepted:
                dismiss()
            case .ended:
                endedHere = unconfirmed ? Self.endedAfterLostReply : Self.endedElsewhere
            case .unanswered:
                unconfirmed = true
                retry(notice: "The host did not answer. Check the connection and try again.")
            case .failed(let reason):
                retry(notice: reason)
            }
        }
    }

    /// retry puts the card back with the user's draft, so the answer can be sent again.
    private func retry(notice: String) {
        let draft = card.draft
        card = Self.card(question, now: Date())
        card.draft = draft
        self.notice = notice
    }

    /// card is the answer card for `question`, its countdown running to the host's deadline.
    static func card(_ question: CatalogQuestion, now: Date) -> PaneAsk {
        var request = question.ask
        request.remaining = question.expires.map { max(0, $0 - now.timeIntervalSince1970) }
        return PaneAsk(request, now: now)
    }
}
