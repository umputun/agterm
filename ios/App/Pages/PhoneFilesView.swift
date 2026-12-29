import agtermCore
import SwiftUI
import WebKit

/// PhoneFilesView draws a folder's tree and, over it, the file picked there. A folder review's page lies on top: its bar
/// with the cards, or the whole text it draws.
struct PhoneFilesView: View {
    let files: PhoneFiles
    let review: HtmlOverlayPage?
    let interactive: Bool
    let switchPane: ((Int) -> Void)?
    let paneBefore: Bool
    let theme: HtmlOverlayTheme

    /// listTop is the review bar's height over the list, kept while a file with cards of its own stands there.
    @State private var listTop: CGFloat = 0

    private var background: Color { Color(uiColor: UIColor(agtermHex: theme.background) ?? .black) }
    private var foreground: Color { Color(uiColor: UIColor(agtermHex: theme.foreground) ?? .white) }
    private var strip: ReviewPageBridge.Strip? { review?.reviewPage?.strip }

    var body: some View {
        GeometryReader { layers(in: $0.size.height) }
            .background(background)
    }

    private func layers(in height: CGFloat) -> some View {
        let front = files.front, isOpen = strip?.isOpen == true
        // tall cards scroll in their own part and leave the rest to what they are about
        let top = strip.map { isOpen ? CGFloat($0.height) : min(CGFloat($0.height), height * 0.6) } ?? 0
        let isWhole = isOpen || front?.inReview == true
        return ZStack(alignment: .top) {
            list(usable: interactive && front == nil && !isOpen)
                .padding(.top, listTop)
            if let front {
                file(front, usable: interactive && !isWhole)
                    .padding(.top, top)
                    .accessibilityHidden(isWhole)
            }
            if let review {
                PageWebView(page: review, interactive: interactive, history: nil, back: back, switchPane: switchPane, paneBefore: paneBefore)
                    .frame(height: isWhole ? height : top)
            }
        }
        .onChange(of: front == nil ? top : listTop, initial: true) { _, top in listTop = top }
    }

    private var back: (() -> Void)? { files.front == nil ? nil : { files.back() } }

    private func list(usable: Bool) -> some View {
        SwipeHost(usable: usable, isHidden: files.front != nil, switchPane: switchPane, paneBefore: paneBefore) {
            PhoneFilesList(files: files, theme: theme, foreground: foreground, background: background)
        }
        .allowsHitTesting(usable)
    }

    private func file(_ front: PhoneFiles.Front, usable: Bool) -> some View {
        ZStack {
            PageBackdrop(color: UIColor(background), back: back, switchPane: usable ? switchPane : nil, paneBefore: paneBefore) { _ in }
            if let page = files.file {
                let isSeen = front.isReady && front.message == nil
                PageWebView(page: page.view, interactive: usable && isSeen, history: nil, back: back, switchPane: switchPane, paneBefore: paneBefore)
                    .id(ObjectIdentifier(page))
                    .opacity(isSeen ? 1 : 0)
                    .accessibilityHidden(!isSeen)
            }
            if let message = front.message {
                Text(message).font(.callout).multilineTextAlignment(.center).foregroundStyle(foreground.opacity(0.6)).padding(24)
                    .allowsHitTesting(false)
                    .accessibilityIdentifier("files-message")
            } else if !front.isReady {
                ProgressView().allowsHitTesting(false)
            }
        }
    }
}

/// SwipeHost gives the list the sideways swipe that every page has.
private struct SwipeHost<Content: View>: UIViewControllerRepresentable {
    let usable: Bool
    let isHidden: Bool
    let switchPane: ((Int) -> Void)?
    let paneBefore: Bool
    @ViewBuilder let content: Content

    func makeUIViewController(context: Context) -> UIHostingController<Content> {
        let controller = UIHostingController(rootView: content)
        controller.view.backgroundColor = .clear
        context.coordinator.attach(to: controller.view)
        return controller
    }

    func updateUIViewController(_ controller: UIHostingController<Content>, context: Context) {
        controller.rootView = content
        // `accessibilityHidden` around the controller does not reach what it hosts
        controller.view.accessibilityElementsHidden = !usable
        controller.view.isHidden = isHidden
        (context.coordinator.switchPane, context.coordinator.paneBefore) = (usable ? switchPane : nil, paneBefore)
    }

    static func dismantleUIViewController(_ controller: UIHostingController<Content>, coordinator: PageSwipe) { coordinator.detach(from: controller.view) }

    func makeCoordinator() -> PageSwipe { PageSwipe { view, x in view.pull(x) } }
}

/// PhoneFilesList is the Mac's tree under its filter, with the same order, symbols and marks.
private struct PhoneFilesList: View {
    let files: PhoneFiles
    let theme: HtmlOverlayTheme
    let foreground: Color
    let background: Color
    @FocusState private var filtering: Bool

    var body: some View {
        VStack(spacing: 0) {
            filter.padding(.horizontal, 12).padding(.vertical, 8)
            if !files.tree.base.isEmpty { narrowed }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(files.tree.rows) { line($0) }
                    }
                    .padding(.bottom, 8)
                }
                .scrollDismissesKeyboard(.immediately)
                .onChange(of: files.scrollRequest, initial: true) { if let path = files.tree.selected { proxy.scrollTo(path, anchor: .center) } }
            }
            if let footer {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(foreground.opacity(0.6))
                    .padding(.horizontal, 16).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(foreground.opacity(0.15)).frame(height: 1) }
                    .accessibilityIdentifier("files-note")
            }
        }
        .foregroundStyle(foreground)
        .background(background)
        .environment(\.colorScheme, theme.dark ? .dark : .light)
    }

    private var footer: String? {
        if let refusal = files.refusal { return refusal }
        let notes = [files.tree.matchesText, files.note].compactMap(\.self)
        return notes.isEmpty ? nil : notes.joined(separator: ", ")
    }

    private var filter: some View {
        HStack(spacing: 6) {
            TextField("Filter files", text: Binding(get: { files.tree.filter }, set: { files.filter($0) }))
                .textFieldStyle(.plain)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($filtering)
                .accessibilityIdentifier("files-filter")
            if !files.tree.filter.isEmpty {
                Button { files.filter("") } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(foreground.opacity(0.4)) }
                    .accessibilityLabel("Clear filter")
            }
        }
        .padding(.horizontal, 10)
        .frame(minHeight: 36)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(foreground.opacity(0.2), lineWidth: 1))
        .onChange(of: filtering) { files.isFiltering = filtering }
        .onChange(of: files.isFiltering) { if !files.isFiltering { filtering = false } }
    }

    private var narrowed: some View {
        Button { files.narrow(to: "") } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").font(.caption.weight(.semibold)).frame(width: 14)
                Text(FileTree.shown(files.tree.base)).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .foregroundStyle(foreground.opacity(0.6))
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show the Whole Folder")
    }

    private func line(_ row: FileTree.Row) -> some View {
        let isSelected = row.path == files.tree.selected, isFolder = row.kind == .folder
        return Button { files.tapped(row) } label: {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(row.isOpen ? 90 : 0))
                    .foregroundStyle(foreground.opacity(0.6))
                    .opacity(isFolder ? 1 : 0)
                    .frame(width: 14)
                    .accessibilityHidden(true)
                Image(systemName: FileTree.symbol(for: row))
                    .foregroundStyle(foreground.opacity(0.6))
                    .frame(width: 24)
                    .accessibilityHidden(true)
                Text(row.name).lineLimit(1).truncationMode(.middle).strikethrough(row.mark == .deleted)
                Spacer(minLength: 0)
                if let notes = files.notes[row.path] {
                    HStack(spacing: 3) { Image(systemName: "text.bubble"); Text("\(notes)").monospacedDigit() }
                        .font(.footnote).foregroundStyle(palette(3))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(notes == 1 ? "1 note" : "\(notes) notes")
                }
                if let mark = row.mark {
                    Text(mark.rawValue).font(.footnote.monospaced().bold()).foregroundStyle(color(of: mark))
                } else if row.holdsMark {
                    Circle().fill(color(of: .modified)).frame(width: 6, height: 6).padding(.trailing, 2)
                }
            }
            .font(.callout)
            .padding(.leading, 12 + CGFloat(row.depth) * 14)
            .padding(.trailing, 16)
            .frame(minHeight: 40)
            .background(isSelected ? foreground.opacity(0.1) : .clear)
            .opacity(row.isIgnored ? 0.55 : 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu { menu(row) }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityValue(isFolder ? (row.isOpen ? "open" : "closed") : "")
    }

    @ViewBuilder private func menu(_ row: FileTree.Row) -> some View {
        if row.kind == .folder, files.tree.filter.isEmpty { Button("Show Only This Folder") { files.narrow(to: row.path) } }
        if !files.tree.base.isEmpty { Button("Show the Whole Folder") { files.narrow(to: "") } }
        if files.isGit { Button(files.showsIgnored ? "Hide Ignored Files" : "Show Ignored Files") { files.toggleIgnored() } }
    }

    private func color(of mark: FileTreeListing.Mark) -> Color {
        switch mark {
        case .added, .untracked: palette(2)
        case .deleted, .conflict: palette(1)
        case .modified: palette(3)
        case .renamed: palette(6)
        }
    }

    private func palette(_ index: Int) -> Color {
        theme.palette.indices.contains(index) ? UIColor(agtermHex: theme.palette[index]).map(Color.init) ?? foreground : foreground
    }
}

/// PhoneFilesTitle names the folder over its list, and the picked file with the folder it is in.
struct PhoneFilesTitle: View {
    let files: PhoneFiles
    let name: String

    var body: some View {
        VStack(spacing: 0) {
            if let path = files.front?.path {
                let folder = (path as NSString).deletingLastPathComponent
                Text(FileTree.shown((path as NSString).lastPathComponent)).font(.headline).lineLimit(1).truncationMode(.middle)
                let parts = [files.front?.isCopy == true ? "copy" : nil, folder.isEmpty ? nil : FileTree.shown(folder)].compactMap(\.self)
                if !parts.isEmpty { Text(parts.joined(separator: " · ")).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
            } else {
                Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("page-identity")
    }
}

/// PhoneFilesBar is the bar under the page: the worktrees under the list, the way back and the Diff switch under a file.
struct PhoneFilesBar: View {
    let files: PhoneFiles
    let interactive: Bool

    var body: some View {
        HStack(spacing: 12) {
            if files.front == nil {
                branch
                Spacer(minLength: 0)
            } else {
                Button { files.back() } label: { Label("Files", systemImage: "chevron.backward").labelStyle(.titleAndIcon) }
                    .accessibilityLabel("Back to the files")
                    .accessibilityIdentifier("files-back")
                Spacer(minLength: 0)
                if files.isGit { diff }
            }
        }
        .font(.callout)
        .disabled(!interactive)
        .padding(.horizontal, 16)
        .frame(height: 44)
        .background(.bar)
    }

    @ViewBuilder private var branch: some View {
        let name = files.branch ?? "detached"
        let label = HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.branch")
            Text(name).lineLimit(1).truncationMode(.middle)
        }
        if files.worktrees.count > 1 {
            Menu {
                ForEach(files.worktrees, id: \.path) { worktree in
                    Toggle(isOn: Binding(get: { worktree.path == files.root }, set: { _ in files.show(worktree) })) {
                        Text(worktree.branch ?? "detached")
                        let folder = (worktree.path as NSString).lastPathComponent
                        if folder != worktree.branch { Text(folder) }
                    }
                }
            } label: {
                HStack(spacing: 5) { label; Image(systemName: "chevron.down").font(.caption.weight(.semibold)) }
            }
            .accessibilityLabel("Worktree: \(name)")
            .accessibilityIdentifier("files-worktrees")
        } else if files.branch != nil {
            label.foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var diff: some View {
        if files.showsDiff {
            VStack(alignment: .trailing, spacing: 0) {
                if let note = files.front?.changeNote { Text(note) }
                if let base = files.base?.text { Text(base) }
            }
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            .accessibilityElement(children: .combine)
        }
        Toggle(isOn: Binding(get: { files.showsDiff }, set: { files.setDiff($0) })) { Label("Diff", systemImage: "plusminus.circle").labelStyle(.titleAndIcon) }
            .toggleStyle(.button)
            .buttonBorderShape(.capsule)
            .disabled(files.isWriting)
            .accessibilityIdentifier("files-diff")
    }
}
