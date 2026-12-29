import SwiftUI
import agtermCore

/// NativeReviewActions are the strip's review buttons, in place of the close button of a page: the lists, the note on the
/// whole file, Cancel and Submit.
struct NativeReviewActions: View {
    /// Form is how much a button says, from its title with its key down to an icon alone.
    enum Form: CaseIterable { case keys, titles, icons }

    let page: any ReviewedPage
    let form: Form
    /// hasPanel is whether a diff's file panel, where its keys are listed, has room beside the text.
    let hasPanel: Bool
    let foreground: Color
    let toolTipsShown: Bool

    private var hasKeys: Bool { form == .keys }
    private var hasTitles: Bool { form != .icons }

    var body: some View {
        let status = page.status
        HStack(spacing: 6) {
            // a button asking for a second press needs their room for its longer label
            if status.alert == nil { others(status) }
            Button { page.cancel() } label: { Text(status.cancelLabel) }
                .buttonStyle(NativeReviewBarButtonStyle(tint: foreground))
                .toolTip("Cancel the review (esc)", isShown: toolTipsShown)
                .accessibilityIdentifier("review.cancel")
            Button { page.submit() } label: { submitLabel(status) }
                .buttonStyle(NativeReviewBarButtonStyle(tint: foreground, isMain: true, isHeld: status.open > 0, accent: page.accent))
                .disabled(!status.ready)
                .toolTip(status.open > 0 ? "Show the questions still open (⌘↵)" : "Submit the review (⌘↵)", isShown: toolTipsShown)
                .accessibilityIdentifier("review.submit")
        }
        .focusable(false)
        .fixedSize()
    }

    @ViewBuilder private func others(_ status: ReviewStatus) -> some View {
        if let bar = page.diffBar {
            if !bar.files.isEmpty, hasPanel {
                button("Keys", symbol: "keyboard", key: "h", isOn: bar.keysShown, help: "The keys of a diff (h)") { bar.keysShown.toggle() }
            }
            button("Changes", symbol: "plusminus", key: "v", isOn: bar.whole == false,
                   help: !bar.wholeFits ? "The change is too large to show whole files"
                       : bar.whole == true ? "Show only the changed parts (v)" : "Show whole files (v)") { bar.page?.toggleWhole() }
                .disabled(!bar.wholeFits)
        }
        if status.hasParts {
            button("Contents", symbol: "list.bullet", key: "t", help: "The headings (t)") { page.toggleList(.parts) }
        }
        if status.cards > 0 {
            button("Inbox", symbol: "tray", count: status.unanswered, key: "i", help: "Questions and remarks (i)") { page.toggleList(.questions) }
        }
        button("Notes", symbol: "text.bubble", count: status.notes, key: "m", help: "Your notes (m)") { page.toggleList(.notes) }
            .disabled(status.notes == 0)
        button(status.notesHidden ? "Show notes" : "Hide notes", symbol: status.notesHidden ? "eye.slash" : "eye", key: "s",
               help: status.notesHidden ? "Show cards and notes (s)" : "Hide cards and notes (s)") { page.toggleNotes() }
            .disabled(status.notes + status.cards == 0)
        button("File note", symbol: "doc.badge.plus", key: "A", help: "Note on the whole file (A)") { page.writeFileNote() }
            .disabled(!status.ready)
        if status.away {
            button("Later", symbol: "clock", key: "L", help: "Answer later, back in the review's own session (L)") { page.later() }
                .accessibilityIdentifier("review.later")
        }
    }

    private func button(_ title: String, symbol: String, count: Int? = nil, key: String, isOn: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if !hasTitles { Image(systemName: symbol).font(.system(size: 12)) }
                if hasTitles { Text(title) }
                if let count { Text("\(count)").monospacedDigit() }
                if hasKeys { hint(key) }
            }
        }
        .buttonStyle(NativeReviewBarButtonStyle(tint: foreground, isOn: isOn, accent: page.accent))
        .toolTip(help, isShown: toolTipsShown)
        .accessibilityLabel([title, count.map(String.init)].compactMap(\.self).joined(separator: " "))
    }

    // its width stays the same in every form and while Cancel asks, or a second click there could meet Submit
    private func submitLabel(_ status: ReviewStatus) -> some View {
        HStack(spacing: 5) {
            Text(status.submitLabel)
            if status.open > 0, status.alert?.button != .submit {
                Text("\(status.open)").font(.system(size: 11, weight: .bold)).monospacedDigit().foregroundStyle(.white)
                    .frame(minWidth: 16, minHeight: 16)
                    .padding(.horizontal, status.open > 9 ? 3 : 0)
                    .background(.red, in: Capsule())
                    .accessibilityLabel("\(status.open) open")
            }
        }
    }

    private func hint(_ key: String) -> some View { Text(key).opacity(0.55).accessibilityHidden(true) }
}

/// NativeReviewBarButtonStyle draws a filled button of the strip; the main one takes the accent color, muted while it is held.
private struct NativeReviewBarButtonStyle: ButtonStyle {
    let tint: Color
    var isMain = false
    var isHeld = false
    var isOn = false
    var accent = Color.accentColor

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, tint: tint, isMain: isMain, isHeld: isHeld, isOn: isOn, accent: accent)
    }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color
        let isMain: Bool
        let isHeld: Bool
        let isOn: Bool
        let accent: Color
        @Environment(\.isEnabled) private var isEnabled
        @State private var hovered = false

        var body: some View {
            let lit = isEnabled && (hovered || configuration.isPressed)
            configuration.label
                .foregroundStyle((isMain && !isHeld ? Color(nsColor: GhosttyApp.contrastingText(for: NSColor(accent))) : tint).opacity(isEnabled ? 1 : 0.4))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .background(isMain ? accent.opacity(isHeld ? (lit ? 0.4 : 0.3) : isEnabled ? 1 : 0.4) : isOn ? accent.opacity(0.4) : .clear,
                            in: RoundedRectangle(cornerRadius: 5))
                .background(tint.opacity(isMain ? 0 : lit ? 0.16 : isEnabled ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 5))
                .brightness(isMain && !isHeld && lit ? 0.06 : 0)
                .contentShape(Rectangle())
                .pointer(.pointingHand)
                .onHover { hovered = $0 }
        }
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
                .background(background, ignoresSafeAreaEdges: [])
            Rectangle().fill(foreground.opacity(0.1)).frame(height: 1)
        }
    }
}
