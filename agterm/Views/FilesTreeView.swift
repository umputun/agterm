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
    /// refusal says why a link was not followed, until the selection moves.
    var refusal: String?
    /// worktrees are the checkouts the page can move to, the shown one with the page's root as its path.
    var worktrees: [FileTreeListing.Worktree] = []
    var showsIgnored = false
    /// isGit is false where every file is listed, git's ignored ones too, one open folder at a time.
    var isGit = true
    /// showsDiff is the Diff switch, which stays as it was set from file to file.
    var showsDiff = false
    /// isWriting is true while a note is open, which the shown file has to stay for.
    var isWriting = false
    /// base is what the marks and the diff compare with, nil outside git and when git could not compare.
    var base: FileTreeListing.Base?
    /// changeNote is what the shown file's diff cannot show as lines.
    var changeNote: String?
    /// shownPath is the file beside the tree, relative to the root.
    var shownPath: String?
    var message: String?
    /// text is the shown file's own page when it is a text or markdown file.
    var text: NativeTextPage?
    /// cards is a folder review's page above a file without text of its own, with the cards and notes on it.
    var cards: NativeTextPage?
    /// notes counts a folder review's notes on each file.
    var notes: [String: Int] = [:]
    /// isCopy is true while the shown file is a review's copy of it, whatever the file holds now.
    var isCopy = false
    /// focused is true while the tree or its filter has the keyboard.
    var focused = false { didSet { page?.treeTook(keys: focused) } }
    var filterRequest = 0
    /// scrollRequest brings the selected row into view when the rows changed around it.
    var scrollRequest = 0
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
            if !model.tree.base.isEmpty { narrowed }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.tree.rows) { line($0) }
                    }
                    .padding(.bottom, 6)
                }
                .onChange(of: model.tree.selected) { if let path = model.tree.selected { proxy.scrollTo(path) } }
                .onChange(of: model.scrollRequest) { if let path = model.tree.selected { proxy.scrollTo(path, anchor: .center) } }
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
        if let refusal = model.refusal { return refusal }
        guard let matches = model.tree.matches else { return model.note }
        if matches == 0 { return "no matches" }
        return matches > FileTree.maxMatches ? "first \(FileTree.maxMatches) matches" : "\(matches) \(matches == 1 ? "match" : "matches")"
    }

    // narrowing hides the rest of the tree, so the way back stays in sight
    private var narrowed: some View {
        Button { model.page?.narrow(to: "") } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.left").font(.system(size: 9, weight: .semibold)).frame(width: 10)
                Text(FileTree.shown(model.tree.base)).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
            }
            .foregroundStyle(model.foreground.opacity(0.6))
            .padding(.horizontal, 6)
            .frame(height: 22)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .toolTip("Show the Whole Folder", isShown: model.toolTipsShown)
        .accessibilityLabel("Show the Whole Folder")
        .accessibilityIdentifier("files.narrowed")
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
                if let notes = model.notes[row.path] {
                    HStack(spacing: 2) { Image(systemName: "pencil"); Text("\(notes)").monospacedDigit() }
                        .font(.system(size: 11)).foregroundStyle(isSelected ? model.foreground : Color(nsColor: model.theme.color(of: .note)))
                        .accessibilityLabel(notes == 1 ? "1 note" : "\(notes) notes")
                }
                if let mark = row.mark {
                    Text(mark.rawValue).font(.system(size: 11, weight: .bold, design: .monospaced))
                        // the theme's yellow is lost on the picked row's color
                        .foregroundStyle(isSelected ? model.foreground : color(of: mark))
                } else if row.holdsMark {
                    Circle().fill(color(of: .modified)).frame(width: 5, height: 5).padding(.trailing, 1)
                }
            }
            .padding(.leading, 6 + CGFloat(row.depth) * 14)
            .padding(.trailing, 10)
            .frame(height: 22)
            .background(isSelected ? (model.focused ? model.accent.opacity(0.35) : model.foreground.opacity(0.16))
                : hovered == row.path || row.path == model.shownPath ? model.foreground.opacity(0.07) : .clear)
            .opacity(row.isIgnored ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .contextMenu { menu(row) }
        .onHover { hovered = $0 ? row.path : hovered == row.path ? nil : hovered }
        .toolTip(FileTree.shown(row.path), isShown: model.toolTipsShown)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private func menu(_ row: FileTree.Row) -> some View {
        if isFolder(row) { Button("Show Only This Folder") { model.page?.narrow(to: row.path) } }
        if !model.tree.base.isEmpty { Button("Show the Whole Folder") { model.page?.narrow(to: "") } }
        if model.isGit { Button(model.showsIgnored ? "Hide Ignored Files" : "Show Ignored Files") { model.page?.toggleIgnored() } }
    }

    private func isFolder(_ row: FileTree.Row) -> Bool { row.kind == .folder && model.tree.filter.isEmpty }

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

/// FilesDiffToggle switches between the picked file and what changed in it, absent outside git.
struct FilesDiffToggle: View {
    let model: FilesModel
    let foreground: Color
    let toolTipsShown: Bool

    var body: some View {
        if model.isGit {
            NativeTextToggle(title: "Diff", symbol: "plusminus.circle", isOn: model.showsDiff,
                             help: model.showsDiff ? "Show the file (d)" : "Show changes \(model.base?.text ?? "") (d)",
                             foreground: foreground, toolTipsShown: toolTipsShown) { model.page?.setDiff(!model.showsDiff) }
                .disabled(model.isWriting)
                .accessibilityIdentifier("files.diff")
        }
    }
}

/// FilesComparison says in the page's bar what the shown diff compares with, and what it cannot show as lines.
struct FilesComparison: View {
    let model: FilesModel
    let foreground: Color
    /// showsBase is false in a narrow bar.
    let showsBase: Bool
    let toolTipsShown: Bool

    var body: some View {
        let parts = [model.changeNote, showsBase || model.changeNote == nil ? model.base?.text : nil].compactMap { $0 }
        if model.isGit, model.showsDiff, !parts.isEmpty {
            CappedTextLayout { Text(parts.joined(separator: " · ")).lineLimit(1).truncationMode(.middle) }
                .foregroundStyle(foreground.opacity(0.55))
                .toolTip(help, isShown: toolTipsShown)
                .accessibilityIdentifier("files.base")
        }
    }

    private var help: String {
        let base = model.base, commit = base?.commit?.prefix(8) ?? ""
        let compared = base?.main.map { "Compared with \(commit), where the branch left \($0)" } ?? (commit.isEmpty ? nil : "Compared with the last commit, \(commit)")
        return [model.changeNote, compared].compactMap { $0 }.joined(separator: "\n")
    }
}

/// FilesBranch names the shown branch in the page's bar, a menu of the repository's worktrees when it has several.
struct FilesBranch: View {
    let model: FilesModel
    let foreground: Color
    /// showsName is false in a narrow bar, which keeps only the menu's symbol.
    let showsName: Bool
    let toolTipsShown: Bool

    var body: some View {
        if model.worktrees.count > 1 {
            Menu {
                ForEach(model.worktrees, id: \.path) { worktree in
                    Toggle(isOn: Binding(get: { worktree.path == model.page?.root }, set: { _ in model.page?.show(worktree) })) {
                        Text(worktree.branch ?? "detached")
                        Text((worktree.path as NSString).abbreviatingWithTildeInPath)
                    }
                }
            } label: { label }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .pointer(.pointingHand)
            .toolTip("Worktree: \(name)", isShown: toolTipsShown)
            .accessibilityLabel("Worktree: \(name)")
            .accessibilityIdentifier("files.worktrees")
        } else if showsName, model.branch != nil {
            label
                .toolTip(name, isShown: toolTipsShown)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("files.branch")
        }
    }

    private var name: String { model.branch ?? "detached" }

    private var label: some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch").font(.system(size: 11))
            if showsName { CappedTextLayout { Text(name).lineLimit(1).truncationMode(.middle) } }
            if model.worktrees.count > 1 { Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)) }
        }
        .foregroundStyle(foreground.opacity(0.55))
        .contentShape(Rectangle())
    }
}
