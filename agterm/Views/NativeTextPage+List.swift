import AppKit
import agtermCore

// MARK: - list

extension NativeTextPage {
    /// toggleList opens `list`, in place of another one, or closes it.
    func toggleList(_ list: NativeTextBarModel.List) {
        if bar.listOpen, bar.list == list { return closeFiles(refocus: true) }
        guard list == .parts ? listsParts && sections?.isEmpty != true : !rows(of: list).isEmpty else { return }
        bar.filter = ""
        resumesField = false
        bar.list = list
        bar.listOpen = true
        fillFiles()
        // the filter field can take focus only once the list is laid out and shown
        textView.layoutSubtreeIfNeeded()
        bar.listRequest += 1
    }

    // the field commits its text when it loses focus, after a pick has closed the list
    func filterFiles(_ value: String) {
        guard bar.listOpen else { return }
        bar.filter = value
        fillFiles()
    }

    private func rows(of list: NativeTextBarModel.List) -> [NativeTextBarModel.Row] {
        switch list {
        case .parts: (sections ?? []).enumerated().map { NativeTextBarModel.Row(index: $0, label: String($0 + 1), text: $1.path) }
        case .notes: review?.noteRows ?? []
        case .questions: review?.cardRows ?? []
        }
    }

    func fillFiles() {
        guard bar.listOpen else { return }
        let filter = bar.filter.lowercased(), list = bar.list, all = rows(of: list)
        bar.rows = if filter.isEmpty { all } else if list == .parts { all.filter { $0.text.lowercased().contains(filter) } } else {
            fuzzyRank(query: filter, items: all) { [$0.text] }
        }
        let nothing = switch list {
        case .parts: markdown ? "no matching headings" : "no matching files"
        case .notes: "no matching notes"
        case .questions: "nothing matches"
        }
        bar.listNote = list == .parts && sections == nil ? "indexing files…" : bar.rows.isEmpty ? nothing : nil
        let current = list == .parts ? file : review?.currentRow(of: list)
        bar.selected = filter.isEmpty ? bar.rows.firstIndex { $0.index == current } ?? 0 : 0
        let width = min(560, textView.bounds.width - 12)
        let room = (review?.place?.listRoom?() ?? textView.bounds.height) - 12
        let height = min(room, 400, 46 + CGFloat(max(bar.rows.count, 1)) * 22)
        // a review's lists open from buttons on the right and cover what they lead to least in the middle
        let left = list == .parts ? bar.partsX : (textView.bounds.width - width) / 2
        textView.listFrame = NSRect(x: max(6, min(left, textView.bounds.width - 6 - width)), y: 2, width: width, height: height)
    }

    func moveFileSelection(by step: Int) {
        guard !bar.rows.isEmpty else { return }
        bar.selected = (bar.selected + step + bar.rows.count) % bar.rows.count
    }

    /// pick goes to what the open list's `row` names.
    func pick(_ row: NativeTextBarModel.Row) {
        guard bar.listOpen else { return }
        if row.item == nil, sections?.indices.contains(row.index) != true { return }
        closeFiles(refocus: true)
        if let item = row.item { review?.pick(item) } else { go(to: row.index) }
    }

    /// refillReviewList draws an open notes or questions list again after the draft changed, the same row staying selected.
    func refillReviewList() {
        guard bar.listOpen, bar.list != .parts else { return }
        let selected = bar.rows.indices.contains(bar.selected) ? bar.rows[bar.selected].item : nil
        fillFiles()
        if let selected, let row = bar.rows.firstIndex(where: { $0.item == selected }) { bar.selected = row }
    }

    /// filterBlurred closes the list once focus has left it; a click on a row takes focus from the field to the list
    /// first, and closing then would drop the click.
    func filterBlurred() {
        DispatchQueue.main.async { [weak self] in
            guard let self, !textView.listHoldsFocus else { return }
            closeFiles(refocus: false)
        }
    }

    /// barFieldFocused hears Find or the file filter take the keyboard, by the user unless the page is putting it back.
    func barFieldFocused() {
        if !resumesField { taken?() }
        fieldFocused()
    }

    func fieldReturn() -> PageFieldReturn? {
        if findHoldsFocus {
            return PageFieldReturn(page: id) { [weak self] in
                guard let self, textView.findShown else { return }
                focusSearch()
                resumesField = true
            }
        }
        guard bar.listOpen, textView.listHoldsFocus else { return nil }
        let list = bar.list, filter = bar.filter, selected = bar.selected
        return PageFieldReturn(page: id) { [weak self] in
            guard let self else { return }
            if bar.listOpen { bar.listRequest += 1 } else { toggleList(list) }
            // the list may have nothing left to show
            guard bar.listOpen else { return _ = textView.window?.makeFirstResponder(focusView) }
            filterFiles(filter)
            if bar.rows.indices.contains(selected) { bar.selected = selected }
            resumesField = true
        }
    }

    /// closeFiles hides the file list, keeping the search; `refocus` hands the keys back to the text.
    func closeFiles(refocus: Bool) {
        guard bar.listOpen else { return }
        bar.listOpen = false
        textView.listFrame = nil
        if refocus { textView.window?.makeFirstResponder(focusView) }
    }
}
