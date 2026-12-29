import Foundation
import Observation

/// ReviewModel is the rules every screen of a review follows: what a pick does, how the open editor saves and is put back,
/// what holds a submit back and what is asked twice. The draft itself lives in its `ReviewHolder`, here or on another
/// machine; a screen draws this and sends it what the user does.
@MainActor
public final class ReviewModel {
    /// Target is what an editor writes: the answer to a card, or a note.
    public enum Target: Hashable, Sendable { case card(String), note(ReviewAnchor) }

    public struct Editor {
        /// id tells this editor from the ones before it, for text that arrives late.
        public let id: Int
        public let target: Target
        /// original is what the item held when the editor opened; written is what the editor last saved over it.
        var original: ReviewReply
        var written: ReviewReply?
        public fileprivate(set) var text: String
        /// stored is `text` as it was last put in the draft, which trims it.
        var stored: String

        /// isNew is an editor opened on nothing, whose Cancel leaves nothing behind.
        public var isNew: Bool { original.text.isEmpty }
    }

    /// Alert is a question or a refusal shown on a button for a moment.
    public struct Alert: Equatable, Sendable {
        public enum Button: Sendable { case submit, cancel }
        public let button: Button
        public let label: String
        /// confirms is true when a second press of the same button goes through.
        public let confirms: Bool
    }

    /// Submitted is what a press of Submit led to.
    public enum Submitted { case unsaved, unanswered, asked, sent }

    public let review: Review
    private let holder: any ReviewHolder
    public private(set) var draft: ReviewDraft
    public private(set) var editor: Editor?
    /// missing are the questions that held the last submit back and are still open.
    public private(set) var missing: Set<String> = []
    public private(set) var alert: Alert?
    /// unsaved is true while the last change is only in memory.
    public private(set) var unsaved: Bool
    /// ending is true while the machine that keeps the review has not answered a submit or a cancel.
    public private(set) var ending = false
    private var refusal: String?
    /// wasRefused is true once the draft refused the open editor's text, which may have stopped a move to another screen.
    @ObservationIgnored private var wasRefused = false
    private var alertTask: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    private var closed = false
    private var editors = 0

    /// onChange is told that something here is to be drawn again.
    public var onChange: (@MainActor () -> Void)?
    /// onEditorClosed is told what the editor that just closed was about.
    public var onEditorClosed: (@MainActor (Target) -> Void)?
    /// onEnd lets go of the review, or says why it did not.
    public var onEnd: (@MainActor (ReviewExit, @escaping @MainActor (ReviewFailure?) -> Void) -> Void)?
    /// onLeave closes the page here and leaves a review open whose machine does not answer.
    public var onLeave: (@MainActor () -> Void)?

    public init(_ review: Review, in holder: any ReviewHolder) {
        self.review = review
        self.holder = holder
        let current = holder.current
        draft = current?.draft ?? ReviewDraft(for: review)
        unsaved = current?.unsaved ?? false
        holder.onOvertaken = { [weak self] in self?.overtaken(by: $0) }
        watch()
    }

    /// close saves what is typed and stops following the review; false when that text is lost.
    @discardableResult
    public func close() -> Bool {
        guard !closed else { return true }
        let kept = store()
        closed = true
        alertTask?.cancel()
        editor = nil
        return kept
    }

    /// pause is why the review takes no input now, nil while it does.
    public var pause: String? { holder.pause ?? (ending ? "Ending the review" : nil) }

    /// isSaving is whether a change is on its way to the machine that keeps the review.
    public var isSaving: Bool { holder.isSaving }

    /// problem is what the user has to know about the last change, or why there can be none now.
    public var problem: String? { pause ?? refusal ?? holder.problem }

    // MARK: Draft

    private func watch() {
        guard !closed else { return }
        withObservationTracking { _ = (holder.current, holder.problem, holder.pause, holder.isSaving) } onChange: { [weak self] in
            Task { @MainActor in
                self?.watch()
                self?.readDraft()
                self?.takeBack()
                self?.onChange?()
            }
        }
    }

    /// takeBack shows a note the review refused after it was saved in its editor again, once no other one is open.
    private func takeBack() {
        guard !closed, let returned = holder.returned.first else { return }
        let target = Target.note(returned.anchor)
        if editor == nil, open(target) { editor?.text = returned.text }
        guard editor?.target == target else { return }
        holder.returned.removeFirst()
        editor?.stored = saved(target).text
        holder.isTyping = true
        wasRefused = true
    }

    private func readDraft() {
        // an ended review's page is on its way out and keeps what it shows
        guard let current = holder.current else { return }
        (draft, unsaved) = current
        missing = draft.blocking(in: review).isEmpty ? [] : missing.intersection(draft.unanswered(in: review).map(\.id))
    }

    /// send is false when the draft refused the edit; one the disk refused is in the draft and counts as taken.
    @discardableResult
    private func send(_ edit: ReviewEdit, isUndo: Bool = false) -> Bool {
        refusal = nil
        // `problem` says so for as long as it lasts
        guard pause == nil else { return false }
        if let failure = isUndo ? holder.undo(edit) : holder.apply(edit) {
            if case .notSaved = failure {} else { refusal = failure.message }
        }
        readDraft()
        return refusal == nil
    }

    /// report shows `problem` until the next change.
    public func report(_ problem: String) {
        refusal = problem
        onChange?()
    }

    /// retract takes back a reported `problem` that no longer holds.
    func retract(_ problem: String) {
        guard refusal == problem else { return }
        refusal = nil
        onChange?()
    }

    /// saveAgain retries what the disk refused; the draft keeps it, so any edit writes it all, a note on `file` unchanged
    /// or missing included.
    public func saveAgain(_ file: ReviewAnchor) {
        send(.note(file, draft.note(at: file) ?? ""))
        onChange?()
    }

    /// saved is what the draft holds for `target`.
    public func saved(_ target: Target) -> ReviewReply {
        switch target {
        case .card(let id): draft.replies[id] ?? ReviewReply()
        case .note(let anchor): ReviewReply(text: draft.note(at: anchor) ?? "")
        }
    }

    /// shown is `target` as it is drawn: a pick that the text being typed replaces is already gone.
    public func shown(_ target: Target) -> ReviewReply {
        var reply = saved(target)
        if let editor, editor.target == target, replacesPick(editor) { reply.picks = [] }
        return reply
    }

    private func replacesPick(_ editor: Editor) -> Bool {
        guard case .card(let id) = editor.target, review.card(id)?.multi == false else { return false }
        return !ReviewText.isBlank(editor.text)
    }

    @discardableResult
    private func put(_ reply: ReviewReply, at target: Target, isUndo: Bool = false) -> Bool {
        switch target {
        case .card(let id): send(.reply(card: id, reply), isUndo: isUndo)
        case .note(let anchor): send(.note(anchor, reply.text), isUndo: isUndo)
        }
    }

    // MARK: Editor

    /// overtaken has a cancel of the open editor restore what other hands wrote while its text was on its way.
    private func overtaken(by edit: ReviewEdit) {
        switch edit {
        case .note(let anchor, let text) where editor?.target == .note(anchor): editor?.original = ReviewReply(text: text)
        case .reply(let card, let reply) where editor?.target == .card(card): editor?.original = reply
        default: break
        }
    }

    /// open opens an item's text for editing. A card's opens in place of any other editor, whose text is saved; a note
    /// waits for the open one. False leaves everything as it was.
    public func open(_ target: Target) -> Bool {
        guard pause == nil else { return false }
        if let editor {
            if editor.target == target { return false }
            if case .note = target { return false }
            guard leave(), self.editor == nil else { return false }
        }
        disarm()
        let held = saved(target)
        editors += 1
        editor = Editor(id: editors, target: target, original: held, text: held.text, stored: held.text)
        return true
    }

    /// typed takes the text of the open editor, which reaches the draft within half a second.
    public func typed(_ text: String) {
        guard editor != nil, editor?.text != text else { return }
        editor?.text = text
        holder.isTyping = true
        disarm()
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.store()
            self?.onChange?()
        }
    }

    /// store saves what was typed since the last time, leaving the editor open; false when the draft refused it.
    @discardableResult
    public func store() -> Bool { store(overCommand: false) }

    private func store(overCommand: Bool) -> Bool {
        saving?.cancel()
        saving = nil
        guard write(overCommand: overCommand) else {
            wasRefused = true
            return false
        }
        holder.isTyping = false
        return true
    }

    /// write puts the editor's text in the draft. Text the user has not changed since the last store goes over a command's
    /// change only with `overCommand`, for his own Save: what the editor shows is what he sends.
    private func write(overCommand: Bool) -> Bool {
        guard !closed, let editor, overCommand || editor.text != editor.stored else { return true }
        // a change the watch has not told of yet counts too
        readDraft()
        let held = saved(editor.target)
        guard editor.text != held.text else {
            self.editor?.stored = editor.text
            return true
        }
        var reply = held
        reply.text = editor.text
        if replacesPick(editor) { reply.picks = [] }
        guard put(reply, at: editor.target) else { return false }
        // cancelling the edit restores the latest command's change
        if held != editor.written ?? editor.original { self.editor?.original = held }
        self.editor?.written = saved(editor.target)
        self.editor?.stored = editor.text
        return true
    }

    private func closeEditor() {
        saving?.cancel()
        saving = nil
        guard let target = editor?.target else { return }
        editor = nil
        holder.isTyping = false
        if wasRefused {
            (wasRefused, refusal) = (false, nil)
            holder.refusedTextIsGone()
        }
        // first, so the screen that hears of the close draws the editor open now
        takeBack()
        onEditorClosed?(target)
    }

    /// save is the user's own Save: it closes the editor, if one is open, with its text in the draft even over a command's
    /// change. Text the draft refused stays in the open editor, and the answer is false.
    @discardableResult
    public func save() -> Bool {
        guard editor != nil else { return true }
        guard store(overCommand: true) else { return false }
        closeEditor()
        return true
    }

    /// leave closes the open editor as the user goes elsewhere, writing only text changed since the last store.
    @discardableResult
    public func leave() -> Bool {
        guard store() else { return false }
        closeEditor()
        return true
    }

    /// handOver leaves the open editor before the review goes to another screen, and says why it could not.
    public func handOver() -> String? {
        closed || leave() ? nil : refusal ?? "the open editor could not be saved"
    }

    /// cancelEditor puts back what the item held, unless a command changed it since the editor's own last save.
    public func cancelEditor() {
        guard let editor else { return }
        readDraft()
        if let written = editor.written, saved(editor.target) == written { put(editor.original, at: editor.target, isUndo: true) }
        closeEditor()
    }

    /// deleteText takes the open editor's text away for good.
    public func deleteText() {
        guard let editor else { return }
        var reply = saved(editor.target)
        reply.text = ""
        put(reply, at: editor.target)
        closeEditor()
    }

    // MARK: Choices

    /// choose is a press on choice `index` of `card`; false leaves everything as it was.
    public func choose(_ index: Int, of card: ReviewCard) -> Bool {
        guard index < card.choiceCount, pause == nil else { return false }
        disarm()
        let target = Target.card(card.id)
        let replaces = editor?.target == target && !card.multi
        if replaces {
            closeEditor()
        } else if editor?.target != target {
            guard leave() else { return false }
        }
        var reply = saved(target)
        let labels = card.options.map(\.label)
        if !card.multi {
            // a pick made while typing replaces that text, even with the same pick still saved under it
            reply.picks = !replaces && reply.picks == [labels[index]] ? [] : [labels[index]]
            reply.text = ""
        } else if index < labels.count {
            reply.picks = reply.picks.contains(labels[index]) ? reply.picks.filter { $0 != labels[index] } : reply.picks + [labels[index]]
            reply.none = false
        } else if index == labels.count {
            reply.none.toggle()
            reply.picks = []
        } else {
            reply.picks = reply.picks.count == labels.count ? [] : labels
            reply.none = false
        }
        put(reply, at: target)
        if editor != nil {
            let now = saved(target)
            editor?.original.takeChoice(of: now)
            editor?.written?.takeChoice(of: now)
        }
        return true
    }

    // MARK: Ending

    /// submit sends the answer, or says what holds it back. With `asks` it wants a second press once there is anything to
    /// send.
    @discardableResult
    public func submit(asks: Bool = false) -> Submitted {
        guard save(), editor == nil else { return .unsaved }
        let blocking = Set(draft.blocking(in: review).map(\.id))
        if !blocking.isEmpty {
            missing = blocking
            show(Alert(button: .submit, label: "\(blocking.count) unanswered", confirms: false))
            return .unanswered
        }
        if asks, draft.holdsInput, !isConfirmed(.submit) {
            show(Alert(button: .submit, label: "Press ⌘↵ again", confirms: true))
            return .asked
        }
        end(.submit)
        return .sent
    }

    /// cancel ends the review with no answer, asked for twice once there is anything to lose.
    public func cancel() {
        // the machine that keeps it does not answer, so a second press closes the page here and leaves the review open there
        if ending { return onLeave?() ?? () }
        let typing = editor.map { !ReviewText.isBlank($0.text) && saved($0.target).text.isEmpty } ?? false
        let notes = draft.notes.count + (typing ? 1 : 0)
        let answers = draft.replies.values.count { !$0.seeded }
        if notes + answers > 0, !isConfirmed(.cancel) {
            let what = notes == 0 ? "\(answers) answer\(answers == 1 ? "" : "s")" : answers == 0 ? "\(notes) note\(notes == 1 ? "" : "s")"
                : "\(notes + answers) notes and answers"
            return show(Alert(button: .cancel, label: "Discard \(what)?", confirms: true))
        }
        end(.cancel)
    }

    /// later puts the review aside for its own session, which shows it again; only one over another session can go there.
    public func later() {
        guard holder.isAway else { return }
        guard leave() else {
            onChange?()
            return
        }
        end(.later)
    }

    private func isConfirmed(_ button: Alert.Button) -> Bool { alert?.button == button && alert?.confirms == true }

    private func end(_ exit: ReviewExit) {
        guard !ending, let onEnd else { return }
        disarm()
        ending = true
        onEnd(exit) { [weak self] failure in
            guard let failure else { return }
            self?.ending = false
            self?.report(failure.message)
        }
    }

    private func show(_ alert: Alert) {
        self.alert = alert
        alertTask?.cancel()
        alertTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.disarm()
        }
        onChange?()
    }

    /// disarm takes back a question on a button.
    public func disarm() {
        alertTask?.cancel()
        guard alert != nil else { return }
        alert = nil
        onChange?()
    }

    /// status is what the strip over the page shows.
    public var status: ReviewStatus {
        var status = ReviewStatus()
        status.ready = true
        status.away = holder.isAway
        status.notes = draft.notes.count
        status.cards = review.cards.count
        status.unanswered = draft.unanswered(in: review).count
        status.open = draft.blocking(in: review).count
        (status.alert, status.problem, status.unsaved) = (alert, problem, unsaved)
        return status
    }
}

/// ReviewStatus is what the strip over a review shows.
public struct ReviewStatus: Equatable, Sendable {
    /// ready is true once the review is loaded, so Submit can act.
    public var ready = false
    /// away is true for a review over another session, which Later takes back to its own one.
    public var away = false
    public var notes = 0
    public var cards = 0
    /// unanswered is how many questions have no answer; open is how many of them hold a submit back, none once there is a
    /// note on the whole file.
    public var unanswered = 0
    public var open = 0
    /// notesHidden is true while the screen leaves the cards and notes out of the text.
    public var notesHidden = false
    /// hasParts is whether a page of its own has headings to list; the app's viewers list theirs beside the review's buttons.
    public var hasParts = false
    public var alert: ReviewModel.Alert?
    public var problem: String?
    /// unsaved is true while the last change is only in memory.
    public var unsaved = false

    public init() {}

    public var submitLabel: String { label(.submit) ?? "Submit" }
    public var cancelLabel: String { label(.cancel) ?? "Cancel" }

    private func label(_ button: ReviewModel.Alert.Button) -> String? { alert.flatMap { $0.button == button ? $0.label : nil } }
}

extension ReviewCard {
    /// choiceCount is the card's options, then a multiple choice's "none of these" and its select-all button.
    public var choiceCount: Int { options.isEmpty ? 0 : options.count + (multi ? 2 : 0) }
}

extension ReviewAnchor {
    /// label names the place in words, nil for the whole file, which needs none.
    public var label: String? {
        guard let lines else { return nil }
        return "\(side == .old ? "old " : "")\(lines.first == lines.last ? "line" : "lines") \(lines.label)"
    }
}
