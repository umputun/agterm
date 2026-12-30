import Foundation

/// PresentationPane names a pane of the origin session on the wire. A main or split pane travels as its stable
/// identity, never as a left/right role, so a swap or promotion on either Mac cannot misroute it.
public enum PresentationPane: Equatable, Sendable, Codable {
    case identity(UUID)
    case scratch

    private static let scratchName = "scratch"

    /// identity is the pane's stable identity, nil for the scratch.
    public var identity: UUID? {
        if case .identity(let id) = self { return id }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        if text == Self.scratchName {
            self = .scratch
            return
        }
        guard let id = UUID(uuidString: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                                                    debugDescription: "pane is neither scratch nor a uuid"))
        }
        self = .identity(id)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .identity(let id): try container.encode(id.uuidString)
        case .scratch: try container.encode(Self.scratchName)
        }
    }
}

/// PresentationMode is what a viewer asks to be: a mirror beside the origin, or the sole presenter.
public enum PresentationMode: String, Codable, Sendable {
    case mirror, presenter
}

/// PresentationHello opens a stream in both directions and carries what each side can speak.
public struct PresentationHello: Codable, Equatable, Sendable {
    public var version: Int
    public var kinds: [String]
    public var mode: PresentationMode
    /// device is the viewer's own `PresentationDevice`, set on its opening hello; a Mac sends none.
    public var device: String?

    public init(version: Int, kinds: [String], mode: PresentationMode, device: String? = nil) {
        self.version = version
        self.kinds = kinds
        self.mode = mode
        self.device = device
    }
}

/// PresentationStatus is a session's full non-idle agent status. Idle travels as an absent status.
public struct PresentationStatus: Codable, Equatable, Sendable {
    public var status: AgentStatus
    public var blink: Bool
    public var color: String?
    public var shape: StatusShape?
    public var pane: PresentationPane?
    /// Epoch seconds on the origin's clock.
    public var changedAt: Double?
    /// autoReset is true for a status that selection ends; absent from an older origin, which never sent it.
    public var autoReset: Bool?
    /// activePanes lists the panes still reporting work, empty when none; absent from an older origin.
    public var activePanes: [PresentationPane]?
    /// restored is true for a completion the origin restored at launch, or the block of a review put back on its session,
    /// not rewritten since. A viewer shows it without a status event; absent from an older origin.
    public var restored: Bool?
    /// attentionSince is when this blocked or completed status began asking for its pane, on the origin's clock. A
    /// repeated block of the same pane keeps it, as `changedAt` does not; absent from an older origin.
    public var attentionSince: Double?

    public init(status: AgentStatus, blink: Bool, color: String?, shape: StatusShape?, pane: PresentationPane?,
                changedAt: Double?, autoReset: Bool? = nil, activePanes: [PresentationPane]? = nil, restored: Bool? = nil,
                attentionSince: Double? = nil) {
        self.status = status
        self.blink = blink
        self.color = color
        self.shape = shape
        self.pane = pane
        self.changedAt = changedAt
        self.autoReset = autoReset
        self.activePanes = activePanes
        self.restored = restored
        self.attentionSince = attentionSince
    }
}

/// PresentationHud is the origin's live HUD. `generation` counts its publications; a withdrawal carries
/// none, and the frame's `rev` is what orders it against a replacement.
public struct PresentationHud: Codable, Equatable, Sendable {
    public var spec: HudSpec
    /// The pane a pane-scoped panel sits over; nil for a session-wide one. `HudSpec` holds only the position
    /// inside that area.
    public var pane: PresentationPane?
    public var generation: Int
    /// Seconds until the origin hides the panel, sampled when the frame was built; nil for a persistent one.
    public var remaining: Double?

    public init(spec: HudSpec, pane: PresentationPane?, generation: Int, remaining: Double?) {
        self.spec = spec
        self.pane = pane
        self.generation = generation
        self.remaining = remaining
    }
}

/// PresentationNotify is one control-origin notification. It is a live event, never part of a snapshot.
public struct PresentationNotify: Codable, Equatable, Sendable {
    public var title: String
    public var body: String
    public var pane: PresentationPane?
    public var source: String

    public init(title: String, body: String, pane: PresentationPane?, source: String) {
        self.title = title
        self.body = body
        self.pane = pane
        self.source = source
    }
}

/// PresentationMessage is mail queued for one of the session's panes on the origin, without its body. A live event,
/// never part of a snapshot.
public struct PresentationMessage: Codable, Equatable, Sendable {
    public var pane: UUID
    public var from: String?
    public var messageID: UUID

    public init(pane: UUID, from: String?, messageID: UUID) {
        self.pane = pane
        self.from = from
        self.messageID = messageID
    }
}

/// PresentationMail is a session's unacked mail count per origin pane, keyed by the pane's uuidString, zeros
/// omitted. Always a full replacement: an empty map clears every count.
public struct PresentationMail: Codable, Equatable, Sendable {
    public var panes: [String: Int]

    public init(panes: [String: Int]) {
        self.panes = panes
    }
}

/// PresentationCompanions is a session's companion membership in the origin's sidebar order, so a viewer can attach a
/// member it has not handled yet. Only rows the origin owns are members: one it shows from another host is not its own.
public struct PresentationCompanions: Codable, Equatable, Sendable {
    public struct Member: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            case terminal, page
        }

        public var id: UUID
        public var kind: Kind

        public init(id: UUID, kind: Kind) {
            self.id = id
            self.kind = kind
        }
    }

    public var members: [Member]

    public init(members: [Member]) {
        self.members = members
    }
}

/// PresentationSound is a status sound the origin hands its presenter to play instead of playing it itself.
/// A nil `name` is the presenter's own Settings blocked sound, so each Mac's choice applies where it plays.
public struct PresentationSound: Codable, Equatable, Sendable {
    public var name: String?

    public init(name: String?) {
        self.name = name
    }
}

/// PresentationAsk is an ask the origin hands a viewer to draw. `owner` is the token of the viewer it
/// was handed to, and every answer echoes it, so one arriving after a handback is recognisably stale.
public struct PresentationAsk: Codable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var message: String?
    public var buttons: [ControlAskButton]
    public var defaultID: String?
    public var destructiveID: String?
    public var style: ControlAskStyle
    public var align: ControlAskAlignment
    public var width: Int?
    /// The origin's pane the dialog covers, nil for the whole session.
    public var pane: PresentationPane?
    public var owner: Int
    /// input and choices carry the ask's form; a presenter without `ask.form` never receives either.
    public var input: AskInputForm?
    public var choices: AskChoiceForm?
    public var cancelID: String?
    /// offer numbers this hand-over under `offer.id`; every reply about it echoes it.
    public var offer: Int?
    /// remaining is the seconds the ask has left at the hand-over, nil for one that waits for an answer.
    public var remaining: Double?

    public init(_ ask: PendingAsk, pane: PresentationPane?, owner: Int, offer: Int? = nil) {
        id = ask.id
        title = ask.title
        message = ask.message
        buttons = ask.buttons
        defaultID = ask.defaultID
        destructiveID = ask.destructiveID
        style = ask.style
        align = ask.align
        width = ask.width
        self.pane = pane
        self.owner = owner
        self.offer = offer
        cancelID = ask.cancelID
        remaining = ask.deadline.map { max($0.timeIntervalSinceNow, 0) }
        switch ask.form {
        case .input(let form): input = form
        case .choices(let form): choices = form
        case nil: break
        }
    }

    /// The form the request carries, input first should a malformed frame carry both.
    public var form: AskForm? {
        if let input { return .input(input) }
        return choices.map(AskForm.choices)
    }

    /// Whether the presenter must understand `ask.form` to show this ask as the origin means it.
    public var needsFormSupport: Bool { input != nil || choices != nil || cancelID != nil }

    /// Whether the presenter must also understand `ask.other` to show the choice list's free-form row.
    public var needsOtherSupport: Bool { choices?.other != nil }

    /// Whether the request, and the largest answer it can produce, each fit one stream frame, measured through
    /// the codec with the widest counters. A text answer is tried with every button and the text cap at twice
    /// its bytes, the worst escaping the allowed characters reach; a selection alone names only ids the request
    /// already carried, but a checkbox list's free-form text rides beside every id.
    public func fitsFrames() -> Bool {
        guard Self.fits(.askRequest(self)) else { return false }
        // String(repeating:) of this size takes 0.6 s in the static Linux build
        let text = String(decoding: [UInt8](repeating: UInt8(ascii: "\""), count: AskInputForm.maxTextBytes), as: UTF8.self)
        if input != nil {
            return buttons.allSatisfy { Self.fits(.askResolve(PresentationAskAnswer(id: id, owner: owner, button: $0.id, text: text))) }
        }
        guard let choices, choices.other != nil else { return true }
        let selected = choices.multiple ? choices.choices.map(\.id) : []
        return buttons.allSatisfy {
            Self.fits(.askResolve(PresentationAskAnswer(id: id, owner: owner, button: $0.id, text: text, selected: selected)))
        }
    }

    private static func fits(_ body: PresentationFrame.Body) -> Bool {
        (try? PresentationCodec.encode(PresentationFrame(gen: .max, rev: .max, body: body))) != nil
    }
}

/// PresentationAskAnswer is the presenter's answer: a button id, or nil for a dismissal with Esc or Command-W.
/// The origin derives label and index from the buttons it stored and checks `text` and `selected` against
/// the form it stored.
public struct PresentationAskAnswer: Codable, Equatable, Sendable {
    public var id: String
    public var owner: Int
    public var button: String?
    public var text: String?
    public var selected: [String]?
    public var offer: Int?

    public init(id: String, owner: Int, button: String?, text: String? = nil, selected: [String]? = nil, offer: Int? = nil) {
        self.id = id
        self.owner = owner
        self.button = button
        self.text = text
        self.selected = selected
        self.offer = offer
    }
}

/// PresentationAskRef names one handed-over ask, for a refusal or a dismissal.
public struct PresentationAskRef: Codable, Equatable, Sendable {
    public var id: String
    public var owner: Int
    public var offer: Int?

    public init(id: String, owner: Int, offer: Int? = nil) {
        self.id = id
        self.owner = owner
        self.offer = offer
    }
}

/// PresentationOverlay asks the presenter to show an overlay whose program runs on the origin: the viewer
/// opens a local surface running the job's helper over ssh. Nothing of the command or its environment is
/// sent; the helper gets those from the origin when it claims the job.
public struct PresentationOverlay: Codable, Equatable, Sendable {
    public var job: String
    /// The origin's pane the overlay covers, nil for the session-wide slot.
    public var pane: PresentationPane?
    public var sizePercent: Int?
    /// width and height are the `--width`/`--height` point overrides, sent only to a presenter listing
    /// `PresentationHub.overlayPointsKind`.
    public var width: Int?
    public var height: Int?
    public var backgroundColor: String?
    public var follow: Bool
    public var wait: Bool
    /// token is the offer token the presenter passes to the job's helper, sent only to one listing `job.token`.
    public var token: String?

    public init(job: String, pane: PresentationPane?, sizePercent: Int?, points: OverlayPointSize = OverlayPointSize(),
                backgroundColor: String?, follow: Bool, wait: Bool, token: String? = nil) {
        self.job = job
        self.pane = pane
        self.sizePercent = sizePercent
        width = points.width
        height = points.height
        self.backgroundColor = backgroundColor
        self.follow = follow
        self.wait = wait
        self.token = token
    }

    public var points: OverlayPointSize {
        get { OverlayPointSize(width: width, height: height) }
        set {
            width = newValue.width
            height = newValue.height
        }
    }
}

/// PresentationOverlayChange names one remote overlay job, with a size for a resize.
public struct PresentationOverlayChange: Codable, Equatable, Sendable {
    public var job: String
    public var sizePercent: Int?
    public var width: Int?
    public var height: Int?

    public init(job: String, sizePercent: Int? = nil, points: OverlayPointSize = OverlayPointSize()) {
        self.job = job
        self.sizePercent = sizePercent
        width = points.width
        height = points.height
    }

    public var points: OverlayPointSize {
        get { OverlayPointSize(width: width, height: height) }
        set {
            width = newValue.width
            height = newValue.height
        }
    }
}

/// PresentationRespawns is how often the origin respawned each of a session's panes, by daemon name, in one
/// origin app lifetime: `epoch` changes on every launch, so a counter that restarted is never read as older.
public struct PresentationRespawns: Codable, Equatable, Sendable {
    public let epoch: String
    public let generations: [String: Int]

    public init(epoch: String, generations: [String: Int]) {
        self.epoch = epoch
        self.generations = generations
    }
}

/// PresentationLeadReport is the full set of the session's origin panes a viewer leads; each report replaces the last.
public struct PresentationLeadReport: Codable, Equatable, Sendable {
    public var leaders: [UUID]

    public init(leaders: [UUID]) {
        self.leaders = leaders
    }
}

/// PresentationViewReport is the full set of the session's origin panes a viewer shows on a Mac in use; each report
/// replaces the last, and the origin forgets one older than `PresentationHub.viewLife`.
public struct PresentationViewReport: Codable, Equatable, Sendable {
    public var panes: [UUID]
    /// inUse is whether the viewer's Mac is in use at all, whatever it shows; nil from a viewer that does not say.
    public var inUse: Bool?

    public init(panes: [UUID], inUse: Bool? = nil) {
        self.panes = panes
        self.inUse = inUse
    }
}

/// PresentationHeldPanes is the full set of the session's origin panes whose agent question waits on the phone list;
/// each one replaces the last, and an empty set means none.
public struct PresentationHeldPanes: Codable, Equatable, Sendable {
    public var panes: [UUID]

    public init(_ panes: Set<UUID>) {
        self.panes = panes.sorted { $0.uuidString < $1.uuidString }
    }
}

/// PresentationHandBack asks the origin to return the question held for `pane` to its agent.
public struct PresentationHandBack: Codable, Equatable, Sendable {
    public var pane: UUID

    public init(pane: UUID) {
        self.pane = pane
    }
}

/// PresentationInfo is a session's local info line as the origin mirrors it. The viewer parses the source itself and
/// runs no timer: `hideAfter` is the configured value for read-back, and the origin's expiry arrives as a clear.
public struct PresentationInfo: Codable, Equatable, Sendable {
    public var source: String
    public var markdown: Bool
    public var hideAfter: Double

    public init(source: String, markdown: Bool, hideAfter: Double) {
        self.source = source
        self.markdown = markdown
        self.hideAfter = hideAfter
    }
}

/// PresentationJobProgress is a `session.progress` write to an overlay slot whose job a presenter shows, with the
/// same fields as `PresentationProgress` but addressed by job.
public struct PresentationJobProgress: Codable, Equatable, Sendable {
    public var job: String
    public var state: String?
    public var percent: Int?
    public var remaining: Double

    public init(job: String, state: String?, percent: Int?, remaining: Double) {
        self.job = job
        self.state = state
        self.percent = percent
        self.remaining = remaining
    }
}

/// PresentationProgress is one origin pane's progress as a `session.progress` write left it, or as a snapshot holds it.
/// `state` stays raw so a value this build does not know drops one report rather than the stream; nil is a clear.
public struct PresentationProgress: Codable, Equatable, Sendable {
    /// pane is the origin's pane identity, its scratch daemon's for a scratch.
    public var pane: UUID
    public var state: String?
    public var percent: Int?
    /// remaining is the report's lifetime left when the origin sent it, in seconds; 0 for a clear.
    public var remaining: Double

    public init(pane: UUID, state: String?, percent: Int?, remaining: Double) {
        self.pane = pane
        self.state = state
        self.percent = percent
        self.remaining = remaining
    }
}

/// PresentationSnapshot is the replaceable state a subscriber starts from.
public struct PresentationSnapshot: Codable, Equatable, Sendable {
    public var status: PresentationStatus?
    public var hud: PresentationHud?
    public var context: String?
    public var layout: PresentationLayout?
    /// respawns is nil from an origin that predates parent respawn.
    public var respawns: PresentationRespawns?
    /// info is nil from an origin that predates the info line, or with no local line set.
    public var info: PresentationInfo?
    /// mail is nil from an origin that predates mail counts.
    public var mail: PresentationMail?
    /// companions is nil from an origin that predates the membership, for a row it shows from another host, and for
    /// a parent in its undo grace. An empty list means no companions the origin owns, though it may still show a
    /// companion from another host.
    public var companions: PresentationCompanions?
    /// progress is nil from an origin that predates mirrored progress; it lists every pane holding a report.
    public var progress: [PresentationProgress]?
    /// leadDevices is nil when no pane is led from a device, and for a viewer not listing the kind.
    public var leadDevices: PresentationLeadDevices?
    /// heldPanes is nil when no question is held in the session, and for a viewer not listing the kind.
    public var heldPanes: PresentationHeldPanes?
    /// name is the session's manual name, `""` when it has none; nil from an origin that predates mirrored names.
    public var name: String?
    /// appearance is the origin's terminal look; nil from an origin that sends none and for a viewer not listing the kind.
    public var appearance: PresentationAppearance?
    /// statusSince is when the origin's status last changed, idle included, in epoch seconds; nil from an origin that
    /// predates it or has no stamp.
    public var statusSince: Double?

    public init(status: PresentationStatus?, hud: PresentationHud?, context: String? = nil, layout: PresentationLayout? = nil,
                respawns: PresentationRespawns? = nil, info: PresentationInfo? = nil, mail: PresentationMail? = nil,
                companions: PresentationCompanions? = nil, progress: [PresentationProgress]? = nil,
                leadDevices: PresentationLeadDevices? = nil, heldPanes: PresentationHeldPanes? = nil, name: String? = nil,
                appearance: PresentationAppearance? = nil, statusSince: Double? = nil) {
        self.status = status
        self.hud = hud
        self.context = context
        self.layout = layout
        self.respawns = respawns
        self.info = info
        self.mail = mail
        self.companions = companions
        self.progress = progress
        self.leadDevices = leadDevices
        self.heldPanes = heldPanes
        self.name = name
        self.appearance = appearance
        self.statusSince = statusSince
    }
}

/// PresentationAppearance is the origin's terminal look as its own Ghostty resolved it. Every value stays raw, so one
/// this build cannot read falls back to the viewer's own default instead of failing the stream.
public struct PresentationAppearance: Codable, Equatable, Sendable {
    /// colors are `#rrggbb`, except `cursor`: a raw ghostty color value, nil when unset or drawn in the cell's colors.
    public var foreground: String?
    public var background: String?
    /// sidebarBackground is the origin's sidebar color, nil from an origin that does not send it.
    public var sidebarBackground: String?
    public var cursor: String?
    /// palette holds the first 16 palette colors.
    public var palette: [String]
    /// cursorStyle is a ghostty `cursor-style` name.
    public var cursorStyle: String?
    /// cursorBlink nil is ghostty's default: blinking, and a program's DEC mode 12 may change it.
    public var cursorBlink: Bool?

    /// empty is what an origin sends while it does not share its look: every field unset, so the viewer draws its
    /// own. A change to it withdraws a look sent earlier without a frame an older viewer cannot read.
    public static let empty = PresentationAppearance(foreground: nil, background: nil, cursor: nil, palette: [],
                                                     cursorStyle: nil, cursorBlink: nil)

    public init(foreground: String?, background: String?, sidebarBackground: String? = nil, cursor: String?,
                palette: [String], cursorStyle: String?, cursorBlink: Bool?) {
        self.foreground = foreground
        self.background = background
        self.sidebarBackground = sidebarBackground
        self.cursor = cursor
        self.palette = palette
        self.cursorStyle = cursorStyle
        self.cursorBlink = cursorBlink
    }
}

/// PresentationRename is a viewer asking the origin to set the session's manual name; `""` clears it.
public struct PresentationRename: Codable, Equatable, Sendable {
    /// id is the viewer's own request number, echoed in the result.
    public var id: Int
    public var name: String

    public init(id: Int, name: String) {
        self.id = id
        self.name = name
    }

    /// wireName is `name` as a frame carries it, `""` for none: cut to `maxNameScalars`, since the control socket takes a
    /// name far past the frame cap and a frame that cannot be encoded drops the viewer.
    static func wireName(_ name: String?) -> String {
        String(String.UnicodeScalarView((name ?? "").unicodeScalars.prefix(maxNameScalars)))
    }

    static let maxNameScalars = 1024
}

/// PresentationRenameResult answers one rename to the viewer that sent it: the session's manual name after it, `""`
/// for none, or why the origin did not apply it.
public struct PresentationRenameResult: Codable, Equatable, Sendable {
    public var id: Int
    public var name: String?
    public var error: String?

    public init(id: Int, name: String? = nil, error: String? = nil) {
        self.id = id
        self.name = name
        self.error = error
    }
}

/// PresentationPendingChunk is slice `index` of the frames a headless origin hands a new presenter at once: base64
/// of their encoded array, cut at a byte count so an entry of any size stays behind the commit.
public struct PresentationPendingChunk: Codable, Equatable, Sendable {
    public var index: Int
    public var data: String

    public init(index: Int, data: String) {
        self.index = index
        self.data = data
    }
}

/// PresentationPendingBatch cuts a batch into chunks and gathers chunks back into it.
public struct PresentationPendingBatch: Sendable {
    public enum Failure: Error, Equatable {
        case outOfOrder(Int)
        case malformed
    }

    static let chunkBytes = CatalogCodec.chunkBytes

    private var data = Data()
    private var count = 0
    private var failure: Failure?

    public init() {}

    /// chunks is `bodies` encoded as one array and cut into slices.
    public static func chunks(_ bodies: [PresentationFrame.Body]) throws -> [PresentationPendingChunk] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(bodies.map { PresentationFrame(gen: 0, rev: 0, body: $0) })
        return stride(from: 0, to: data.count, by: chunkBytes).enumerated().map { index, offset in
            PresentationPendingChunk(index: index, data: data[offset..<min(offset + chunkBytes, data.count)].base64EncodedString())
        }
    }

    public mutating func add(_ chunk: PresentationPendingChunk) {
        guard failure == nil else { return }
        guard chunk.index == count, let bytes = Data(base64Encoded: chunk.data) else {
            failure = .outOfOrder(chunk.index)
            return
        }
        data.append(bytes)
        count += 1
    }

    /// commit yields the gathered batch and starts over, nothing for a commit with no chunks before it.
    public mutating func commit() throws -> [PresentationFrame.Body] {
        defer { self = PresentationPendingBatch() }
        if let failure { throw failure }
        guard count > 0 else { return [] }
        guard let frames = try? JSONDecoder().decode([PresentationFrame].self, from: data) else { throw Failure.malformed }
        return frames.map(\.body)
    }
}

/// PresentationFrame is one line of the presentation stream. `gen` is the connection generation and `rev` a
/// revision monotonic within it, so a receiver can drop anything left over from an earlier connection.
public struct PresentationFrame: Equatable, Sendable {
    public enum Body: Equatable, Sendable {
        case hello(PresentationHello)
        case ping
        case ack
        case snapshot(PresentationSnapshot)
        case status(PresentationStatus?)
        case context(String?)
        case info(PresentationInfo?)
        case layout(PresentationLayout)
        case hud(PresentationHud?)
        case notify(PresentationNotify)
        case message(PresentationMessage)
        /// mail replaces the session's mail counts; sent only when they changed for that viewer.
        case mail(PresentationMail)
        /// companions replaces the session's companion membership; sent only to a viewer listing the kind, when it changed.
        case companions(PresentationCompanions)
        /// progress mirrors one `session.progress` write to a pane; sent only to a viewer listing the kind.
        case progress(PresentationProgress)
        /// jobProgress goes to the job's presenter alone, which lists the kind.
        case jobProgress(PresentationJobProgress)
        /// leadDevices replaces the devices leading the session's panes; sent only to a viewer listing the kind.
        case leadDevices(PresentationLeadDevices)
        case sound(PresentationSound)
        /// A viewer asking to be the session's sole presenter. Sent only after the origin's hello offered it.
        case presenterAcquire
        case presenterGranted
        /// The role is held by another viewer; this one stays a mirror until it reconnects or the role falls vacant.
        case presenterRefused
        /// The presenter's stream ended, so a mirror may send `presenterAcquire` again; the first to arrive wins.
        case presenterVacant
        /// ended: the origin removed the session for good; the stream closes after it and is not retried.
        case ended
        /// leadReport: a viewer telling the origin which of the session's panes it leads, so new work for them goes there.
        case leadReport(PresentationLeadReport)
        /// viewReport: a viewer telling the origin which of the session's panes it shows on a Mac in use.
        case viewReport(PresentationViewReport)
        /// heldPanes replaces the panes whose question waits on the phone list; sent only to a viewer listing the kind.
        case heldPanes(PresentationHeldPanes)
        /// handBack: a viewer's first key in a held pane, which returns the question to the agent.
        case handBack(PresentationHandBack)
        case askRequest(PresentationAsk)
        case askResolve(PresentationAskAnswer)
        /// The presenter cannot show the ask, so the origin takes it back.
        case askRejected(PresentationAskRef)
        /// The ask ended on the origin; the presenter takes its dialog down without answering.
        case askDismiss(PresentationAskRef)
        case pickRequest(PresentationPick)
        case pickResolve(PresentationPickAnswer)
        /// The presenter cannot show the pick, so the origin takes it back.
        case pickRejected(PresentationPickRef)
        /// The pick ended on the origin; the presenter takes its picker down without answering.
        case pickDismiss(PresentationPickRef)
        case overlayRequest(PresentationOverlay)
        /// The presenter cannot show the overlay; the origin fails the job without launching anything.
        case overlayRejected(PresentationOverlayChange)
        case overlayClose(PresentationOverlayChange)
        case overlayResize(PresentationOverlayChange)
        /// The viewer closed its surface, which frees a slot held only for a `--wait` surface.
        case overlayClosed(PresentationOverlayChange)
        /// panelRequest, and the state that follows it, go only to a viewer listing the kind.
        case panelRequest(PresentationSessionPanel)
        case panelState(PresentationPanelUpdate)
        case panelTyped(PresentationPanelTyped)
        case pageRequest(PresentationPage)
        /// pageRejected: the presenter cannot show the page, so the origin ends it without waiting for a claim.
        case pageRejected(PresentationPageChange)
        case pageClose(PresentationPageChange)
        /// pageClosed: the presenter took the page down, so the origin ends it, keeping an answer it recorded.
        case pageClosed(PresentationPageChange)
        case pageCommand(PresentationPageCommand)
        case pageState(PresentationPageState)
        /// pageResult: the presenter's answer to one text action, by its sequence number.
        case pageResult(PresentationPageResult)
        /// The origin respawned a pane's shell under the same daemon name; carries that pane's new count alone.
        case respawn(PresentationRespawns)
        /// linkClick: the presenter forwards a path clicked in one of the session's panes for the origin to open.
        case linkClick(PresentationLinkClick)
        /// linkRefused: the origin did not open a forwarded click.
        case linkRefused(PresentationLinkRefusal)
        /// folderOpen: the viewer's Files key, for the origin to open the folder the named pane works in on that viewer;
        /// answered by `linkRefused` when it does not.
        case folderOpen(PresentationFolderOpen)
        /// linkSnapshot: the origin offers the file a forwarded click resolved to, for an `open` rule or a save on the
        /// viewer.
        case linkSnapshot(PresentationLinkSnapshot)
        /// statusClear and statusSeen: the presenter saw what may end the origin's status or unseen badge.
        case statusClear(PresentationStatusClear)
        case statusSeen(PresentationSeen)
        /// pendingChunk carries a slice of what a headless origin held for a new presenter, applied only at the commit.
        case pendingChunk(PresentationPendingChunk)
        /// pendingCommit applies every chunk since the presenter was granted, in order.
        case pendingCommit
        /// name replaces the session's manual name, `""` for none; sent only to a viewer listing the kind.
        case name(String)
        /// appearance replaces the origin's terminal look; sent only to a viewer listing the kind.
        case appearance(PresentationAppearance)
        case rename(PresentationRename)
        case renameResult(PresentationRenameResult)
        /// A kind this build does not speak. Kept, with its ordering, so a newer peer does not break the stream.
        case unknown(String)

        var kind: String {
            switch self {
            case .hello: return "hello"
            case .ping: return "ping"
            case .ack: return "ack"
            case .snapshot: return "snapshot"
            case .status: return "status"
            case .context: return "context"
            case .info: return "info"
            case .layout: return "layout"
            case .hud: return "hud"
            case .notify: return "notify"
            case .message: return "message"
            case .mail: return "mail"
            case .companions: return "companions"
            case .progress: return "progress"
            case .jobProgress: return "job.progress"
            case .leadDevices: return "lead.device"
            case .sound: return "sound"
            case .presenterAcquire: return "presenter.acquire"
            case .presenterGranted: return "presenter.granted"
            case .presenterRefused: return "presenter.refused"
            case .presenterVacant: return "presenter.vacant"
            case .ended: return "ended"
            case .leadReport: return "lead.report"
            case .viewReport: return "view.report"
            case .heldPanes: return "question.held"
            case .handBack: return "question.handback"
            case .askRequest: return "ask.request"
            case .askResolve: return "ask.resolve"
            case .askRejected: return "ask.rejected"
            case .askDismiss: return "ask.dismiss"
            case .pickRequest: return "pick.request"
            case .pickResolve: return "pick.resolve"
            case .pickRejected: return "pick.rejected"
            case .pickDismiss: return "pick.dismiss"
            case .overlayRequest: return "overlay.request"
            case .overlayRejected: return "overlay.rejected"
            case .overlayClose: return "overlay.close"
            case .overlayResize: return "overlay.resize"
            case .overlayClosed: return "overlay.closed"
            case .panelRequest: return "overlay.session"
            case .panelState: return "overlay.session.state"
            case .panelTyped: return "overlay.session.typed"
            case .pageRequest: return "page.request"
            case .pageRejected: return "page.rejected"
            case .pageClose: return "page.close"
            case .pageClosed: return "page.closed"
            case .pageCommand: return "page.command"
            case .pageState: return "page.state"
            case .pageResult: return "page.result"
            case .respawn: return "pane.respawn"
            case .linkClick: return "link.click"
            case .statusClear: return "status.clear"
            case .statusSeen: return "status.seen"
            case .linkRefused: return "link.refused"
            case .folderOpen: return "folder.open"
            case .linkSnapshot: return "link.snapshot"
            case .pendingChunk: return "pending.chunk"
            case .pendingCommit: return "pending.commit"
            case .name: return "name"
            case .appearance: return "appearance"
            case .rename: return "rename"
            case .renameResult: return "rename.result"
            case .unknown(let kind): return kind
            }
        }
    }

    public var gen: Int
    public var rev: Int
    public var body: Body
    /// statusSince rides beside a `status` body as its own key, since idle travels as an absent status: when the origin's
    /// status last changed, in epoch seconds. nil on every other body and from an origin that predates it.
    public var statusSince: Double?

    public init(gen: Int, rev: Int, body: Body, statusSince: Double? = nil) {
        self.gen = gen
        self.rev = rev
        self.body = body
        self.statusSince = statusSince
    }
}

/// PresentationCodec frames the stream as newline-delimited JSON, one frame per line.
public enum PresentationCodec {
    public enum FrameError: Error, Equatable {
        case oversize(Int)
        case malformed(String)
    }

    public static let version = 1
    /// A HUD body is the largest legitimate frame; this leaves it room and still bounds a hostile line.
    public static let maxFrameBytes = 256 * 1024
    /// Frames a subscriber may have queued before it counts as stalled.
    public static let maxPendingFrames = 256

    /// Encodes `frame` as one line, newline included.
    public static func encode(_ frame: PresentationFrame) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(frame)
        guard line.count < maxFrameBytes else { throw FrameError.oversize(line.count) }
        line.append(UInt8(ascii: "\n"))
        return line
    }

    /// Decodes one line, without its newline.
    public static func decode(_ line: Data) throws -> PresentationFrame {
        guard line.count <= maxFrameBytes else { throw FrameError.oversize(line.count) }
        do {
            return try JSONDecoder().decode(PresentationFrame.self, from: line)
        } catch let error as DecodingError {
            throw FrameError.malformed(detail(error))
        } catch {
            throw FrameError.malformed(error.localizedDescription)
        }
    }

    /// The version both sides speak, or nil when the peer's is not a version at all.
    public static func negotiatedVersion(ours: Int, theirs: Int) -> Int? {
        guard ours >= 1, theirs >= 1 else { return nil }
        return min(ours, theirs)
    }

    private static func detail(_ error: DecodingError) -> String {
        switch error {
        case .keyNotFound(let key, _): return "missing \(key.stringValue)"
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .dataCorrupted(let context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        @unknown default: return "undecodable frame"
        }
    }
}
