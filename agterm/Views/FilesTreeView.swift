import SwiftUI
import agtermCore

/// FilesModel is what a Files page's tree and strip show.
@MainActor
@Observable
final class FilesModel {
    weak var page: FilesPage?
    var tree = FileTree()
    var branch: String?
    var note: String?
    /// shownPath is the file beside the tree, relative to the root.
    var shownPath: String?
    var message: String?
    /// text is the shown file's own page when it is a text or markdown file.
    var text: NativeTextPage?
    /// focused is true while the tree or its filter has the keyboard.
    var focused = false { didSet { if !focused { page?.treeLostKeys() } } }
    var filterRequest = 0
    var takesPointer = true
    var toolTipsShown = false
    var theme: NativeTextTheme

    init(theme: NativeTextTheme) { self.theme = theme }

    var foreground: Color { Color(nsColor: theme.textColor) }
    var background: Color { Color(nsColor: theme.backgroundColor) }
    var rule: Color { Color(nsColor: theme.ruleColor) }
    var accent: Color { Color(nsColor: theme.accentColor) }
}

/// FilesTreeView is a Files page's tree under its filter field, drawn as a diff review's file list is.
struct FilesTreeView: View {
    let model: FilesModel
    @FocusState private var filtering: Bool
    @State private var hovered: String?

    var body: some View {
        VStack(spacing: 0) {
            filter.padding(6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.tree.rows) { line($0) }
                    }
                    .padding(.bottom, 6)
                }
                .onChange(of: model.tree.selected) { if let path = model.tree.selected { proxy.scrollTo(path) } }
                .onChange(of: model.tree.filter) { if let path = model.tree.selected { proxy.scrollTo(path) } }
            }
            if let footer {
                Text(footer)
                    .font(.system(size: 11))
                    .foregroundStyle(model.foreground.opacity(0.6))
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(model.rule).frame(height: 1) }
                    .accessibilityIdentifier("files.note")
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(model.foreground)
        .background(model.foreground.opacity(0.04))
        .background(model.background)
        .overlay(alignment: .trailing) { Rectangle().fill(model.rule).frame(width: 1) }
        .environment(\.showsPointer, model.takesPointer)
        .accessibilityIdentifier("files.tree")
    }

    private var footer: String? {
        guard let matches = model.tree.matches else { return model.note }
        if matches == 0 { return "no matches" }
        return matches > FileTree.maxMatches ? "first \(FileTree.maxMatches) matches" : "\(matches) \(matches == 1 ? "match" : "matches")"
    }

    private var filter: some View {
        TextField("Filter files", text: Binding(get: { model.tree.filter }, set: { model.page?.filter($0) }))
            .textFieldStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(model.background, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(model.rule, lineWidth: 1))
            .focused($filtering)
            .onKeyPress(phases: [.down, .repeat]) { press in
                if let step = NativeTextFileList.step(press) {
                    model.page?.move(by: step, repeated: press.phase == .repeat)
                    return .handled
                }
                guard press.phase == .down else { return .ignored }
                switch press.key {
                case .return: model.page?.focusText()
                case .tab: model.page?.focusTree()
                default: return .ignored
                }
                return .handled
            }
            .onKeyPress(.escape) { model.page?.closeFilter(); return .handled }
            .onExitCommand { model.page?.closeFilter() }
            .onChange(of: model.filterRequest) { if !GhosttySurfaceView.paletteOwnsFocus(in: NSApp.keyWindow) { filtering = true } }
            .onChange(of: filtering) { model.page?.filterFocused(filtering) }
            .accessibilityIdentifier("files.filter")
    }

    private func line(_ row: FileTree.Row) -> some View {
        let isSelected = row.path == model.tree.selected, isFolder = row.kind == .folder
        return Button { model.page?.clicked(row) } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .rotationEffect(.degrees(row.isOpen ? 90 : 0))
                    .foregroundStyle(model.foreground.opacity(0.6))
                    .opacity(isFolder ? 1 : 0)
                    .frame(width: 10)
                Image(systemName: FileTree.symbol(for: row))
                    .font(.system(size: 11))
                    .foregroundStyle(model.foreground.opacity(0.6))
                    .frame(width: 16)
                Text(row.name).lineLimit(1).truncationMode(.middle).strikethrough(row.mark == .deleted)
                Spacer(minLength: 0)
                if let mark = row.mark {
                    Text(mark.rawValue).font(.system(size: 11, weight: .bold, design: .monospaced)).foregroundStyle(color(of: mark))
                } else if row.holdsMark {
                    Circle().fill(color(of: .modified)).frame(width: 5, height: 5).padding(.trailing, 1)
                }
            }
            .padding(.leading, 6 + CGFloat(row.depth) * 14)
            .padding(.trailing, 10)
            .frame(height: 22)
            .background(isSelected ? (model.focused ? model.accent.opacity(0.35) : model.foreground.opacity(0.16))
                : hovered == row.path || row.path == model.shownPath ? model.foreground.opacity(0.07) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .onHover { hovered = $0 ? row.path : hovered == row.path ? nil : hovered }
        .toolTip(FileTree.shown(row.path), isShown: model.toolTipsShown)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func color(of mark: FileTreeListing.Mark) -> Color {
        let color = switch mark {
        case .added, .untracked: model.theme.addedColor
        case .deleted, .conflict: model.theme.removedColor
        case .modified: model.theme.color(of: .note)
        case .renamed: model.theme.linkColor
        }
        return Color(nsColor: color)
    }
}

struct FilesMessage: View {
    let model: FilesModel

    var body: some View {
        Text(model.message ?? "")
            .font(.system(size: 13))
            .multilineTextAlignment(.center)
            .foregroundStyle(model.foreground.opacity(0.6))
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(model.background)
            .accessibilityIdentifier("files.message")
    }
}
