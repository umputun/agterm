import AppKit
import SwiftUI

/// NativeTextBarModel is what a native text page's bar and file list show; the page writes it, and the controls call
/// back into the page.
@MainActor
@Observable
final class NativeTextBarModel {
    weak var page: NativeTextPage?
    var wrapped = false
    /// wraps shows the Wrap toggle; a markdown page always wraps.
    var wraps = true
    /// expanded is the Expand button's state, nil on a page that cannot lay records out.
    var expanded: Bool?
    /// changes is the change stepper's label, nil while the page has no change to step.
    var changes: String?
    /// file is the file button's path and place, nil on a page with no files.
    var file: (path: String, place: String)?
    var query = ""
    var counter = ""
    var focusRequest = 0
    var foreground = Color.primary
    var background = Color.clear
    var rule = Color.gray
    /// fileButtonX is the file button's left edge in the bar, where the list opens.
    var fileButtonX: CGFloat = 0
    var listOpen = false
    var listRequest = 0
    var filter = ""
    /// rows are the files the filter keeps, each with its number from 1.
    var rows: [(number: Int, path: String)] = []
    var selected = 0
    /// listNote stands in for the rows while there are none to show.
    var listNote: String?
}

/// NativeTextBar is a native text page's bar: the toggles, the change stepper and the file button on the left, the
/// terminal's own Find on the right.
struct NativeTextBar: View {
    let model: NativeTextBarModel

    var body: some View {
        HStack(spacing: 12) {
            if model.wraps {
                toggle(model.wrapped ? "Wrap: on" : "Wrap: off", help: "Wrap long lines (w)") { model.page?.toggleWrap() }
            }
            if let expanded = model.expanded {
                toggle(expanded ? "Expand: on" : "Expand: off", help: "Lay records out (e)") { model.page?.toggleExpand() }
            }
            if let changes = model.changes { stepper(changes) }
            if let file = model.file { fileButton(file) }
            Spacer(minLength: 0)
            TerminalSearchBar(needle: Binding(get: { model.query }, set: { model.page?.typed($0) }),
                              displayText: model.counter,
                              onNext: { model.page?.jump(forward: true) },
                              onPrevious: { model.page?.jump(forward: false) },
                              onClose: { model.page?.closeSearch() },
                              chromeText: model.foreground, terminalColor: model.background,
                              autofocus: false, focusRequest: model.focusRequest, closesOnCommandPeriod: true,
                              onFocus: { model.page?.fieldFocused() })
        }
        .font(.system(size: 12))
        .foregroundStyle(model.foreground.opacity(0.7))
        .padding(.horizontal, 6)
        .frame(height: NativeTextView.barHeight)
        .frame(maxWidth: .infinity)
        .background(model.background)
        .overlay(alignment: .bottom) { Rectangle().fill(model.rule).frame(height: 1) }
        .coordinateSpace(.named(Self.space))
    }

    private static let space = "nativeTextBar"

    private func toggle(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(model.foreground)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(model.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(model.rule, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
    }

    private func stepper(_ label: String) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 0) {
                glyph("chevron.up", help: "Previous change ([)") { model.page?.moveChange(forward: false) }
                Rectangle().fill(model.rule).frame(width: 1, height: 20)
                glyph("chevron.down", help: "Next change (])") { model.page?.moveChange(forward: true) }
            }
            .background(model.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(model.rule, lineWidth: 1))
            Text(label).lineLimit(1)
        }
    }

    private func glyph(_ name: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(model.foreground)
                .frame(width: 22, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .accessibilityLabel(help)
    }

    private func fileButton(_ file: (path: String, place: String)) -> some View {
        Button { model.page?.toggleFiles() } label: {
            HStack(spacing: 8) {
                Text(file.path).foregroundStyle(model.foreground).lineLimit(1).truncationMode(.head)
                Text(file.place)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .padding(.horizontal, 8)
            .frame(height: 20)
            .background(model.foreground.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(model.rule, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help("Files (f)")
        .layoutPriority(-1)
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.space)).minX } action: { model.fileButtonX = $0 }
    }
}

/// NativeTextFileList is a diff page's file menu: a filter field over the numbered files it keeps.
struct NativeTextFileList: View {
    let model: NativeTextBarModel
    @FocusState private var focused: Bool
    @State private var hovered: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Filter files", text: Binding(get: { model.filter }, set: { model.page?.filterFiles($0) }))
                .textFieldStyle(.plain)
                .foregroundStyle(model.foreground)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(model.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(model.rule, lineWidth: 1))
                .focused($focused)
                .onKeyPress(phases: [.down, .repeat]) { press in
                    if press.key == .return, press.phase == .down {
                        if model.rows.indices.contains(model.selected) { model.page?.pickFile(index: model.rows[model.selected].number - 1) }
                        return .handled
                    }
                    guard let step = Self.step(press) else { return .ignored }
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
        .onChange(of: model.listRequest) { focused = true }
        .onChange(of: focused) { if focused { model.page?.fieldFocused() } else { model.page?.filterBlurred() } }
    }

    // the list moves on the arrows and on Ctrl-J and Ctrl-K, as the command palette does; the physical key comes
    // from the event being dispatched, since `KeyPress` carries the typed character, `о`/`л` on a Cyrillic layout
    private static func step(_ press: KeyPress) -> Int? {
        if press.key == .downArrow { return 1 }
        if press.key == .upArrow { return -1 }
        guard press.modifiers.intersection([.control, .command, .option, .shift]) == .control,
              let event = NSApp.currentEvent, event.type == .keyDown else { return nil }
        return CommandPalette.selectionStep(keyCode: event.keyCode, produced: event.charactersIgnoringModifiers,
                                            layoutIsASCIICapable: KeyboardLayout.isASCIICapable)
    }

    private func line(_ row: Int) -> some View {
        let picked = row == model.selected
        return HStack(spacing: 8) {
            Text("\(model.rows[row].number)")
                .frame(width: 34, alignment: .trailing)
                .foregroundStyle(picked ? Color.white.opacity(0.85) : model.foreground.opacity(0.55))
            Text(model.rows[row].path).lineLimit(1).truncationMode(.head)
                .foregroundStyle(picked ? Color.white : model.foreground)
        }
        .padding(.horizontal, 8)
        .frame(height: 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(picked ? Color.accentColor : hovered == row ? model.foreground.opacity(0.08) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 4))
        .contentShape(Rectangle())
        .onHover { hovered = $0 ? row : hovered == row ? nil : hovered }
        // the row shows selected while pressed and picks its file on release over it, after a moment so a quick click
        // is seen; the file is taken at release, since the rows can change under the delay
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in model.selected = row }
            .onEnded { press in
                guard abs(press.translation.height) < 11, model.rows.indices.contains(row) else { return }
                let index = model.rows[row].number - 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { model.page?.pickFile(index: index) }
            })
    }
}
