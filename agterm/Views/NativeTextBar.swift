import AppKit
import SwiftUI
import agtermCore

/// NativeTextBarModel is what a native text page's bar and file list show; the page writes it, and the controls call
/// back into the page.
@MainActor
@Observable
final class NativeTextBarModel {
    weak var page: NativeTextPage?
    var wrapped = false
    /// following is a log page's Follow state, nil on any other page.
    var following: Bool?
    /// notes say what a log page's text lacks: a clipped first line, a missing file, unreadable data.
    var notes = ""
    /// wraps shows the Wrap toggle; a markdown page always wraps.
    var wraps = true
    /// List is what the page's list holds: a patch's files or a markdown page's headings, or a review's notes or cards.
    enum List { case parts, notes, questions }

    /// Row is one line of the list, with its index in the whole list and, in a review's lists, the note or card it names.
    struct Row: Equatable {
        let index: Int
        let label: String
        let text: String
        var item: NativeReviewItem.Key?
        /// edge is the color of the card or note along the row, and isDone dims an answered one.
        var edge: NSColor?
        var isDone = false
    }

    /// parts names what the file button lists: a patch's files or a markdown page's headings.
    var parts = "Files"
    /// folder is the Files page the file is picked on, whose Diff switch stands among the controls.
    var folder: FilesModel?
    /// expanded is the Expand button's state, nil on a page that cannot lay records out.
    var expanded: Bool?
    /// columns makes that button Columns, for a CSV or TSV file.
    var columns = false
    /// changes is the change stepper's label, nil while the page has no change to step.
    var changes: String?
    /// file is the file button's path and place, nil on a page with no files.
    var file: (path: String, place: String)?
    var query = ""
    var counter = ""
    var focusRequest = 0
    /// toolTipsShown is the strip's tooltip gate, which Find over the text follows.
    var toolTipsShown = true
    var foreground = Color.primary
    var background = Color.clear
    var rule = Color.gray
    /// review is a review's own state, nil on any other page.
    var review: ReviewStatus?
    /// whole says whether a diff review shows whole files, nil on any other page; wholeFits is false for a change too large to.
    var whole: Bool?
    var wholeFits = true
    /// files are a reviewed diff's, openFile the one shown; filesFocused is true while the keys move through them.
    var files: [NativeReviewFiles.Row] = []
    var openFile = 0
    var filesFocused = false
    var keysShown = false
    var accent = Color.accentColor
    var warning = Color.yellow
    /// partsX is the left edge of the button for the files or headings across the panel, where their list opens.
    var partsX: CGFloat = 0
    var list = List.parts
    /// ready is false while the page has nothing to act on: waiting for its content, or failed.
    var ready = true
    var listOpen = false
    var listRequest = 0
    var filter = ""
    /// rows are the ones the filter keeps.
    var rows: [Row] = []
    var selected = 0
    /// listNote stands in for the rows while there are none to show.
    var listNote: String?
}

/// NativeTextFind is a native text page's Find: the terminal's own search bar on the page's query.
struct NativeTextFind: View {
    let model: NativeTextBarModel

    var body: some View {
        TerminalSearchBar(needle: Binding(get: { model.query }, set: { model.page?.typed($0) }),
                          displayText: model.counter,
                          onNext: { model.page?.jump(forward: true) },
                          onPrevious: { model.page?.jump(forward: false) },
                          onClose: { model.page?.closeSearch() },
                          chromeText: model.foreground, terminalColor: model.background,
                          toolTipsShown: model.toolTipsShown && model.ready, takesFocus: false, focusRequest: model.focusRequest,
                          closesOnCommandPeriod: true, onFocus: { model.page?.barFieldFocused() })
            .disabled(!model.ready)
    }
}

/// NativeFindHost hosts a page's Find over its text, so a field focused in it counts as the page's for keys, `insert`
/// and the walk that tells a page from a terminal.
final class NativeFindHost: NSHostingView<NativeTextFind>, OverlayPageView {}

/// NativeTextControls are a native text page's toggles, change stepper and file button. The toggles and stepper keep
/// their width; only the file button's name gives way.
struct NativeTextControls: View {
    let model: NativeTextBarModel
    let toolTipsShown: Bool

    /// space is the coordinate space the file button is measured in: a row as wide as the page.
    static let space = "nativeTextBar"

    /// shown is whether the page has any control to show.
    static func shown(_ model: NativeTextBarModel) -> Bool {
        model.wraps || model.expanded != nil || model.changes != nil || model.file != nil || model.folder != nil
    }

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if let following = model.following {
                    toggle(following ? "Follow" : "Paused", symbol: "arrow.down.square", isOn: following,
                           help: following ? "Pause following (F)" : "Resume following (F)") { model.page?.setFollowing(!following) }
                }
                if model.wraps {
                    toggle("Wrap", symbol: "arrow.uturn.down.square", isOn: model.wrapped,
                           help: model.wrapped ? "Unwrap long lines (w)" : "Wrap long lines (w)") { model.page?.toggleWrap() }
                }
            }
            .disabled(!model.ready)
            // a file that cannot be shown keeps the way back from its changes
            if let folder = model.folder { FilesDiffToggle(model: folder, foreground: model.foreground, toolTipsShown: toolTipsShown) }
            Group {
                if let expanded = model.expanded {
                    toggle(model.columns ? "Columns" : "Expand", symbol: model.columns ? "tablecells" : "curlybraces.square", isOn: expanded,
                           help: expanded ? "Show records as written (e)" : model.columns ? "Line up columns (e)" : "Lay records out (e)") {
                        model.page?.toggleExpand()
                    }
                }
                if let changes = model.changes { stepper(changes) }
                if let file = model.file {
                    if model.wraps || model.expanded != nil || model.changes != nil || model.folder != nil { separator }
                    fileButton(file)
                    if model.review == nil { separator }
                }
                if !model.notes.isEmpty { Text(model.notes).lineLimit(1).padding(.leading, 6) }
            }
            .disabled(!model.ready)
        }
        .font(.system(size: 12))
        .foregroundStyle(model.foreground.opacity(0.7))
    }

    private var separator: some View {
        Rectangle().fill(model.foreground.opacity(0.25)).frame(width: 1, height: 16)
    }

    private func toggle(_ title: String, symbol: String, isOn: Bool, help: String, action: @escaping () -> Void) -> some View {
        NativeTextToggle(title: title, symbol: symbol, isOn: isOn, help: help, foreground: model.foreground, toolTipsShown: toolTipsShown, action: action)
    }

    private func stepper(_ label: String) -> some View {
        HStack(spacing: 0) {
            glyph("chevron.up", help: "Previous change ([)") { model.page?.moveChange(forward: false) }
            glyph("chevron.down", help: "Next change (])") { model.page?.moveChange(forward: true) }
            Text(label).lineLimit(1).padding(.horizontal, 4)
        }
        .fixedSize()
    }

    private func glyph(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name) }
            .buttonStyle(HtmlToolbarButtonStyle(tint: model.foreground))
            .focusable(false)
            .toolTip(help, isShown: toolTipsShown)
            .accessibilityLabel(help)
    }

    // a reviewed diff gives the name alone, since a long path would push the review's buttons to a second row
    private func fileButton(_ file: (path: String, place: String)) -> some View {
        let listed = !model.files.isEmpty
        return Button { model.page?.toggleList(.parts) } label: {
            HStack(spacing: 6) {
                CappedTextLayout {
                    Text(listed ? URL(fileURLWithPath: file.path).lastPathComponent : file.path).lineLimit(1).truncationMode(model.parts == "Headings" ? .tail : .head)
                }
                Text(file.place).opacity(0.7)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
        }
        .buttonStyle(HtmlToolbarButtonStyle(tint: model.foreground, width: nil))
        .focusable(false)
        .toolTip(listed ? "\(file.path)\n\(model.parts) (f)" : "\(model.parts) (f)", isShown: toolTipsShown)
        .layoutPriority(-1)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).minX } action: { model.partsX = $0 }
    }
}

/// NativeTextToggle is one switch of the bar: filled is on and an outline is off, as the titlebar's buttons draw it.
struct NativeTextToggle: View {
    let title: String
    let symbol: String
    let isOn: Bool
    let help: String
    let foreground: Color
    let toolTipsShown: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "\(symbol).fill" : symbol).font(.system(size: 13))
                Text(title)
            }
        }
        .buttonStyle(HtmlToolbarButtonStyle(tint: foreground, width: nil))
        .focusable(false)
        .toolTip(help, isShown: toolTipsShown)
        .accessibilityValue(isOn ? "on" : "off")
        .fixedSize()
    }
}

/// NativeTextFileList is a page's list: a filter field over the rows it keeps.
struct NativeTextFileList: View {
    let model: NativeTextBarModel
    @FocusState private var focused: Bool
    @State private var hovered: Int?

    private var kind: String {
        switch model.list {
        case .parts: model.parts.lowercased()
        case .notes: "notes"
        case .questions: "the inbox"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Filter \(kind)", text: Binding(get: { model.filter }, set: { model.page?.filterFiles($0) }))
                .textFieldStyle(.plain)
                .foregroundStyle(model.foreground)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(model.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(model.rule, lineWidth: 1))
                .focused($focused)
                .onKeyPress(phases: [.down, .repeat]) { press in
                    if press.key == .return, press.phase == .down {
                        if model.rows.indices.contains(model.selected) { model.page?.pick(model.rows[model.selected]) }
                        return .handled
                    }
                    guard let step = Self.step(press) ?? (model.list == .parts ? nil : Self.reviewStep(press)) else { return .ignored }
                    model.page?.moveFileSelection(by: step)
                    return .handled
                }
                .onKeyPress(.escape) { model.page?.closeFiles(refocus: true); return .handled }
                .onExitCommand { model.page?.closeFiles(refocus: true) }
            if let note = model.listNote {
                Text(note).foregroundStyle(model.foreground.opacity(0.6)).padding(.horizontal, 8)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.rows.indices, id: \.self) { row in
                            line(row).id(row)
                        }
                    }
                }
                .onChange(of: model.selected) { proxy.scrollTo(model.selected) }
            }
        }
        .font(.system(size: 12))
        .padding(6)
        .background(model.background, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(model.rule, lineWidth: 1))
        .shadow(radius: 8)
        .onChange(of: model.listRequest) { if !GhosttySurfaceView.paletteOwnsFocus(in: NSApp.keyWindow) { focused = true } }
        .onChange(of: focused) { if focused { model.page?.barFieldFocused() } else { model.page?.filterBlurred() } }
    }

    // the list moves on the arrows and on Ctrl-J and Ctrl-K, as the command palette does; the physical key comes
    // from the event being dispatched, since `KeyPress` carries the typed character, `о`/`л` on a Cyrillic layout
    static func step(_ press: KeyPress) -> Int? {
        if press.key == .downArrow { return 1 }
        if press.key == .upArrow { return -1 }
        guard press.modifiers.intersection([.control, .command, .option, .shift]) == .control,
              let event = NSApp.currentEvent, event.type == .keyDown else { return nil }
        return CommandPalette.selectionStep(keyCode: event.keyCode, produced: event.charactersIgnoringModifiers,
                                            layoutIsASCIICapable: KeyboardLayout.isASCIICapable)
    }

    // a review's own lists also move on Ctrl-N and Ctrl-P
    private static func reviewStep(_ press: KeyPress) -> Int? {
        guard press.modifiers.intersection([.control, .command, .option, .shift]) == .control,
              let event = NSApp.currentEvent, event.type == .keyDown else { return nil }
        let key = chordKey(forKeyCode: event.keyCode, produced: event.charactersIgnoringModifiers, layoutIsASCIICapable: KeyboardLayout.isASCIICapable)
        return key == "n" ? 1 : key == "p" ? -1 : nil
    }

    private func line(_ row: Int) -> some View {
        let picked = row == model.selected, entry = model.rows[row]
        return HStack(spacing: 8) {
            if let edge = entry.edge { Capsule().fill(Color(nsColor: edge)).frame(width: 3).padding(.vertical, 3) }
            Text(entry.label).lineLimit(1)
                .frame(minWidth: 34, alignment: .trailing)
                .foregroundStyle(model.foreground.opacity(picked ? 0.85 : 0.55))
            Text(entry.text).lineLimit(1).truncationMode(model.list == .parts ? .head : .tail)
                .foregroundStyle(model.foreground.opacity(entry.isDone && !picked ? 0.55 : 1))
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(picked ? model.accent.opacity(0.38) : hovered == row ? model.foreground.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .pointer(.pointingHand)
        .onHover { hovered = $0 ? row : hovered == row ? nil : hovered }
        // the row shows selected while pressed and picks its file on release over it, after a moment so a quick click
        // is seen; the file is taken at release, since the rows can change under the delay
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in model.selected = row }
            .onEnded { press in
                guard abs(press.translation.height) < 11, model.rows.indices.contains(row) else { return }
                let picked = model.rows[row]
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { model.page?.pick(picked) }
            })
    }
}
