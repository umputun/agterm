import Foundation

/// ReviewVersions keeps which versions of a folder review's files its screen has: notes are made on the one shown, and the
/// machine with the folder keeps every version it was told of.
@MainActor
public final class ReviewVersions {
    private let model: ReviewModel
    private let holder: any ReviewHolder
    private let ask: @MainActor (FolderRequest) async -> FolderAnswer
    /// current is the version of the shown file its page has, or reads now.
    public private(set) var current: FolderAnswer.Copied?
    /// parked is the version of the file whose changes stand in its place.
    public var parked: Int? { didSet { if parked != oldValue { report() } } }
    /// told is the last reading the owner of the files heard of.
    private var told: ReviewReading?
    /// asked is the number of the reading the last request for a file went with.
    private var asked = 0
    private var closed = false
    /// awaited is the shown file while the text a note from elsewhere was made on is still on its way.
    private var awaited: String?
    private var noted: Set<String>
    private var wasHeld = false

    public init(_ model: ReviewModel, in holder: any ReviewHolder, ask: @escaping @MainActor (FolderRequest) async -> FolderAnswer) {
        (self.model, self.holder, self.ask) = (model, holder, ask)
        noted = model.draft.paths(in: model.review)
    }

    public func close() { closed = true }

    /// isHeld is true while the text on screen has to stay: a note on it is being written, on its way, or came back refused.
    public var isHeld: Bool { model.editor != nil || model.isSaving || !holder.returned.isEmpty }

    /// follow takes a change of the review, `noted` being the files with a card or a note now. True once nothing holds the
    /// shown text any more.
    public func follow(_ noted: Set<String>) -> Bool {
        let isNew = shown.map { noted.contains($0.path) && !self.noted.contains($0.path) } == true, isFree = wasHeld && !isHeld
        // a note of this screen was made on the text it shows
        if isNew, !wasHeld, !isHeld { awaited = shown?.path }
        if let path = awaited, !noted.contains(path) { awaited = nil }
        (self.noted, wasHeld) = (noted, isHeld)
        return isFree
    }

    /// hides is true for the notes on `path` while the page shows another text of it than they were made on.
    public func hides(_ path: String?) -> Bool { awaited != nil && awaited == path }

    /// settle waits until the owner answered every note sent; false while one still holds the file on screen.
    public func settle() async -> Bool {
        await (holder as? ReviewReplica)?.settled()
        return !isHeld
    }

    /// shown is the file whose text is on screen, with the version its notes are made on.
    public var shown: ReviewShownFile? { holder.file }

    /// request asks for the version of the file at `path` to show.
    public func request(_ path: String) -> FolderRequest {
        let reading = reading()
        asked = reading.number
        return .copy(path: path, reading)
    }

    /// isOvertaken is true once the owner heard of a later reading than the last request's, which can have cost the page the
    /// version it was answered with.
    public var isOvertaken: Bool { told?.number != asked }

    private func reading() -> ReviewReading {
        let reading = needs(number: (told?.number ?? 0) + 1)
        told = reading
        return reading
    }

    /// take follows the version the owner sent, which it keeps for this page from then on.
    public func take(_ copied: FolderAnswer.Copied) {
        current = copied
        told = told.map { ReviewReading(number: $0.number, kept: $0.kept.union([copied.file.version]), pending: $0.pending, editing: $0.editing) }
        if var file = holder.file, file.version == copied.file.version {
            file.refusal = copied.refusal
            show(file)
        }
    }

    // a refusal of the file that leaves says nothing about the next one
    private func show(_ file: ReviewShownFile?) {
        let refusal = holder.file?.refusal
        holder.file = file
        if let refusal, refusal != file?.refusal { model.retract(refusal) }
    }

    /// painted follows the text of `copied` reaching the screen.
    public func painted(_ copied: FolderAnswer.Copied, of path: String) {
        if holder.file?.path != path || holder.file?.version != copied.file.version {
            show(ReviewShownFile(path: path, version: copied.file.version, refusal: copied.refusal))
        }
        if copied.isCopy || awaited != path { awaited = nil }
        report()
    }

    /// fileGone follows the shown file leaving the screen.
    public func fileGone() {
        (current, awaited) = (nil, nil)
        show(nil)
    }

    private func needs(number: Int) -> ReviewReading {
        var editing: Int?
        if case .note(let anchor) = model.editor?.target, let file = holder.file, file.path == anchor.path { editing = file.version }
        return ReviewReading(number: number, kept: Set([current?.file.version, holder.file?.version, parked].compactMap(\.self)),
                             pending: (holder as? ReviewReplica)?.versions ?? [], editing: editing)
    }

    /// report tells the owner what the screen needs, when that changed. A read under way is dropped by the owner for a later
    /// reading, and asked for again.
    public func report() {
        guard !closed, let told, needs(number: told.number) != told else { return }
        let reading = reading()
        Task { [weak self, ask] in
            guard case .kept(let refusal?) = await ask(.keeps(reading)), let self, holder.file?.version == reading.editing else { return }
            holder.file?.refusal = refusal
            model.report(refusal)
        }
    }

    /// canWrite is whether a note can go on `anchor` now, and says why it cannot when the user has to know.
    public func canWrite(_ anchor: ReviewAnchor) -> Bool {
        guard let file = holder.file, file.path == anchor.path else { return false }
        guard let refusal = file.refusal else { return true }
        model.report(refusal)
        return false
    }
}
