import SwiftUI

/// NativeReviewStatus is what the strip says about a review.
struct NativeReviewStatus: Equatable {
    /// ready is true once the review is loaded, so Submit can act.
    var ready = false
    var notes = 0
    var cards = 0
    /// open counts the questions that hold back a submit.
    var open = 0
    var notesHidden = false
    var alert: NativeReview.Alert?
    /// problem is why the last change was refused.
    var problem: String?
    /// unsaved is true while the disk refuses the draft, which lives in memory meanwhile.
    var unsaved = false
}

/// NativeReviewLists are the strip's Notes and Questions buttons.
private struct NativeReviewLists: View {
    let model: NativeTextBarModel
    let status: NativeReviewStatus
    let toolTipsShown: Bool

    var body: some View {
        list("Notes \(status.notes)", symbol: "text.bubble", kind: .notes, help: "Notes (m)")
            .disabled(status.notes == 0)
        if status.cards > 0 { list("Questions \(status.cards)", symbol: "questionmark.bubble", kind: .questions, help: "Questions (i)") }
    }

    private func list(_ title: String, symbol: String, kind: NativeTextBarModel.List, help: String) -> some View {
        Button { model.page?.toggleList(kind) } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 13))
                Text(title)
            }
        }
        .buttonStyle(HtmlToolbarButtonStyle(tint: model.foreground, width: nil))
        .focusable(false)
        .toolTip(help, isShown: toolTipsShown)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(NativeTextControls.space)).minX } action: { model.listX[kind] = $0 }
    }
}

/// NativeReviewActions are the strip's Notes, Questions, Cancel and Submit, in place of the close button of a page.
struct NativeReviewActions: View {
    let page: NativeTextPage
    let toolTipsShown: Bool

    var body: some View {
        let status = page.bar.review ?? NativeReviewStatus()
        let foreground = page.bar.foreground
        HStack(spacing: 6) {
            NativeReviewLists(model: page.bar, status: status, toolTipsShown: toolTipsShown)
            Rectangle().fill(foreground.opacity(0.25)).frame(width: 1, height: 16)
            if status.unsaved {
                Button("Not saved, try again") { page.review?.saveAgain() }
                    .buttonStyle(HtmlToolbarButtonStyle(tint: .red, width: nil))
                    .toolTip("The disk refused the last change", isShown: toolTipsShown)
            } else if let problem = status.problem {
                Text(problem).lineLimit(1).foregroundStyle(.red).toolTip(problem, isShown: toolTipsShown)
            }
            Button(label(.cancel, status) ?? "Cancel") { page.cancelReview() }
                .buttonStyle(HtmlToolbarButtonStyle(tint: foreground, width: nil))
                .toolTip("Cancel the review (esc)", isShown: toolTipsShown)
                .accessibilityIdentifier("review.cancel")
            Button(label(.submit, status) ?? (status.open > 0 ? "Submit, \(status.open) open" : "Submit")) { page.review?.submit() }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .opacity(status.open > 0 ? 0.5 : 1)
                .disabled(!status.ready)
                .toolTip(status.open > 0 ? "Show the questions still open (⌘↵)" : "Submit the review (⌘↵)", isShown: toolTipsShown)
                .accessibilityIdentifier("review.submit")
        }
        .focusable(false)
        .fixedSize()
    }

    private func label(_ button: NativeReview.Alert.Button, _ status: NativeReviewStatus) -> String? {
        status.alert.flatMap { $0.button == button ? $0.label : nil }
    }
}
