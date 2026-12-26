import SwiftUI
import agtermCore

/// NativeReviewLists are the strip's Notes and Questions buttons.
private struct NativeReviewLists: View {
    let page: any ReviewedPage
    let status: ReviewStatus
    let foreground: Color
    let toolTipsShown: Bool

    var body: some View {
        list("Notes \(status.notes)", symbol: "text.bubble", kind: .notes, help: "Notes (m)")
            .disabled(status.notes == 0)
        if status.cards > 0 { list("Questions \(status.cards)", symbol: "questionmark.bubble", kind: .questions, help: "Questions (i)") }
    }

    private func list(_ title: String, symbol: String, kind: NativeTextBarModel.List, help: String) -> some View {
        Button { page.toggleList(kind) } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 13))
                Text(title)
            }
        }
        .buttonStyle(HtmlToolbarButtonStyle(tint: foreground, width: nil))
        .focusable(false)
        .toolTip(help, isShown: toolTipsShown)
        .fixedSize()
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(NativeTextControls.space)).minX } action: { page.place(kind, at: $0) }
    }
}

/// NativeReviewActions are the strip's Notes, Questions, Cancel and Submit, in place of the close button of a page.
struct NativeReviewActions: View {
    let page: any ReviewedPage
    let foreground: Color
    let toolTipsShown: Bool

    var body: some View {
        let status = page.status
        HStack(spacing: 6) {
            NativeReviewLists(page: page, status: status, foreground: foreground, toolTipsShown: toolTipsShown)
            Rectangle().fill(foreground.opacity(0.25)).frame(width: 1, height: 16)
            Button(status.cancelLabel) { page.cancel() }
                .buttonStyle(HtmlToolbarButtonStyle(tint: foreground, width: nil))
                .toolTip("Cancel the review (esc)", isShown: toolTipsShown)
                .accessibilityIdentifier("review.cancel")
            Button(status.submitLabel) { page.submit() }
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
}

/// NativeReviewProblem is the line under the strip with what the user has to know about the last change.
struct NativeReviewProblem: View {
    let page: any ReviewedPage
    let foreground: Color
    let background: Color
    let toolTipsShown: Bool

    var body: some View {
        let status = page.status
        if status.unsaved {
            line {
                Button("Not saved, try again") { page.saveAgain() }
                    .buttonStyle(HtmlToolbarButtonStyle(tint: .red, width: nil))
                    .focusable(false)
                    .toolTip("The disk refused the last change", isShown: toolTipsShown)
            }
        } else if let problem = status.problem {
            line { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private func line(_ content: () -> some View) -> some View {
        VStack(spacing: 0) {
            content()
                .font(.system(size: 12))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(background)
            Rectangle().fill(foreground.opacity(0.1)).frame(height: 1)
        }
    }
}
