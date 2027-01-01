import agtermCore
import Foundation
import Observation

/// HostSessions is what one host serves to the session list: agterm-server's one catalog, or every open window of a
/// Mac on one stream, each window's catalog kept in the Mac's window order.
@MainActor
@Observable
final class HostSessions {
    enum Availability: Equatable {
        case waiting
        case serving
        case noOpenWindows
        case cannotServe(String)
        /// unanswered is a host that did not say what it serves; a refresh or the next connection asks again.
        case unanswered(String)
    }

    /// Catalog is one catalog the list shows: a Mac window's, or agterm-server's with no window.
    struct Catalog: Equatable {
        let window: UUID?
        let name: String?
        var snapshot: CatalogSnapshot?
        var fresh: Bool
        var refusal: String?
    }

    /// Summary is screen 1's line for the host: worst status over its current catalogs.
    struct Summary: Equatable {
        /// windows is a Mac's open window count, nil for agterm-server and before a Mac listed its windows.
        var windows: Int?
        var worst: CatalogStatus?
        /// partial is set when some catalog is not current, so `worst` may miss one.
        var partial: Bool
    }

    /// lookupDeadline bounds the wait for a fresh catalog after an attach exited or a size read failed.
    static let lookupDeadline: TimeInterval = 5
    /// tapWait bounds a tapped alert's wait for the host's catalog.
    static let tapWait: TimeInterval = 15
    /// arrivalWait bounds the wait for a session the host created to show up live in its catalog.
    static let arrivalWait: TimeInterval = 10

    let hostID: Host.ID
    private(set) var kind: Host.Kind?
    /// pane is the session shown on the phone, one at a time: a connection has one attach and one presentation slot.
    private(set) var pane: PaneSession?
    private(set) var page: PageSession?
    /// notice is a message the list has yet to show, such as why the last session opened from it did not open.
    var notice: String?
    /// foldedWindows are the collapsed window blocks of a Mac with more than one window.
    private(set) var foldedWindows: Set<UUID> = []
    /// alert is a tapped notification the host's list routes once its catalog is fresh.
    var alert: PushAlert?
    /// waking is an open waiting for the host to end the snooze holding its session.
    private(set) var waking = false

    private var blocked: Availability?
    /// probing is true while a connection's `version` call runs; a stream's reason from before it does not apply yet.
    private var probing = false
    var drafts = ComposeDrafts()
    private var server: CatalogFeed?
    private var mac: MacFeed?
    private var folds: [UUID?: Set<UUID>] = [:]

    @ObservationIgnored private let link: HostLink
    @ObservationIgnored private let store: HostStore
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sleep: RemoteCatalogClient.Sleep
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let alerts: DeliveredAlerts
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var waiters: [UUID?: [(session: UUID, answer: Once<CatalogLookup>)]] = [:]
    @ObservationIgnored private var switching: Task<Void, Never>?
    /// left waits, per pane closed or replaced here, for the host to hear the phone left it.
    @ObservationIgnored private var left: [ObjectIdentifier: Task<Void, Never>] = [:]
    @ObservationIgnored private var alerted: [UUID?: Set<UUID>] = [:]
    @ObservationIgnored private var arrivals: [UUID?: [(session: UUID, live: Once<Bool>)]] = [:]
    @ObservationIgnored private var wake: Task<Void, Never>?
    /// panels are the Mac windows' sidebar panels, docked under the list.
    @ObservationIgnored private(set) lazy var panels = SidebarPanels(host: hostID, defaults: defaults) { [weak self] panel, window in
        self?.makePanel(panel, window: window)
    }

    init(hostID: Host.ID, link: HostLink, store: HostStore, defaults: UserDefaults = .standard,
         sleep: @escaping RemoteCatalogClient.Sleep = { try? await Task.sleep(for: .seconds($0)) },
         alerts: DeliveredAlerts = .live, now: @escaping () -> Date = Date.init) {
        self.hostID = hostID
        self.link = link
        self.store = store
        self.defaults = defaults
        self.sleep = sleep
        self.alerts = alerts
        self.now = now
        kind = store.hosts.first { $0.id == hostID }?.kind
        foldedWindows = loadFolds(Self.windowsKey)
    }

    var availability: Availability {
        // the reason is from the last connection; while the link is down its own failure is the one shown
        if case .unanswered = blocked, link.state != .connected { return .waiting }
        if let blocked { return blocked }
        if let server { return server.refusal.map(Availability.cannotServe) ?? .serving }
        guard let mac else { return .waiting }
        if let refusal = mac.refusal { return .cannotServe(refusal) }
        if !mac.windows.isEmpty { return .serving }
        return mac.listed ? .noOpenWindows : .waiting
    }

    /// dropped is why the session list's stream last ended while connected, nil while that connection is checked.
    var dropped: String? { probing ? nil : server?.dropped ?? mac?.dropped }

    /// windows is a Mac's open windows in its window order, the last list kept while the stream is reached again.
    var windows: [CatalogWindowEntry] { mac?.windows ?? [] }

    /// catalogs are what the list shows, a Mac's in its window order, each window listed whether or not it has loaded.
    var catalogs: [Catalog] {
        if let server {
            return [Catalog(window: nil, name: nil, snapshot: server.snapshot, fresh: server.fresh, refusal: server.refusal)]
        }
        guard let mac else { return [] }
        return mac.windows.map { window in
            let held = mac.catalogs[window.id]
            return Catalog(window: window.id, name: window.name, snapshot: held?.snapshot, fresh: held?.fresh ?? false,
                           refusal: held?.refusal)
        }
    }

    /// reportsChangeTimes is whether the catalogs held say when each status took its value, which the recent filter
    /// needs; nil before any has loaded.
    var reportsChangeTimes: Bool? {
        let loaded = catalogs.compactMap(\.snapshot)
        guard !loaded.isEmpty else { return nil }
        return loaded.allSatisfy { $0.versions.statusSince == true }
    }

    /// current is whether the open stream serves the list now; a Mac's last list stays shown while it is reached again.
    var current: Bool { server.map { $0.fresh } ?? mac?.listed ?? false }

    var summary: Summary {
        let shown = catalogs
        let worst = shown.filter(\.fresh).compactMap { $0.snapshot.flatMap { SessionList.worst($0, now: now()) } }
            .min { $0.state.attentionRank < $1.state.attentionRank }
        let listed = kind == .mac && mac?.listed == true
        return Summary(windows: listed ? windows.count : nil, worst: worst,
                       partial: availability == .serving && (!current || shown.contains { !$0.fresh }))
    }

    /// waiting is the needs-you rows of every catalog in window order; a row from a catalog not current is stale.
    var waiting: [SessionList.Row] { everyWindow(\.needsYou) }

    /// snoozed is the snoozed rows of every catalog, soonest return first; a row from a catalog not current is stale.
    var snoozed: [SessionList.Row] { SessionList.soonestFirst(everyWindow(\.snoozed)) }

    private func everyWindow(_ rows: (SessionList) -> [SessionList.Row]) -> [SessionList.Row] {
        let named = windows.count > 1
        let instant = now()
        return catalogs.flatMap { catalog -> [SessionList.Row] in
            guard let snapshot = catalog.snapshot else { return [] }
            return rows(SessionList.build(snapshot, window: catalog.window, now: instant)).map { row in
                var row = row
                row.windowName = named ? catalog.name : nil
                row.stale = !catalog.fresh
                return row
            }
        }
    }

    /// folded are the collapsed workspaces across every catalog; workspace ids are unique across a host's windows.
    var folded: Set<UUID> { folds.values.reduce(into: Set<UUID>()) { $0.formUnion($1) } }

    /// QuestionSource is what the list knows now of a question shown in the sheet.
    enum QuestionSource: Equatable {
        /// reconnecting is a catalog being reached again: the question can be neither answered nor called ended.
        case reconnecting
        /// windowClosed is a Mac window the open stream's list no longer has; its catalog is gone for good.
        case windowClosed
        /// unavailable is a catalog the host refused or this iPhone could not read, with the reason the list shows.
        case unavailable(String)
        /// current is the question the catalog holds for the session, nil when it holds none.
        case current(CatalogQuestion?)
    }

    /// question reads the question held for `session` in the catalog of `window`.
    func question(for session: UUID, window: UUID?) -> QuestionSource {
        if let mac, mac.listed, let window, !mac.windows.contains(where: { $0.id == window }) { return .windowClosed }
        guard let catalog = catalogs.first(where: { $0.window == window }) else { return .reconnecting }
        if !catalog.fresh, let refusal = catalog.refusal { return .unavailable(refusal) }
        guard catalog.fresh, let snapshot = catalog.snapshot else { return .reconnecting }
        return .current(Self.session(session, in: snapshot)?.fields.question)
    }

    /// connected loads what the host serves after its connection came up, and starts every feed over.
    func connected() {
        load()
        pane?.connected()
        page?.connected()
        panels.connected()
    }

    enum Opened {
        case pane(PaneSession)
        case page(PageSession)
    }

    /// open shows a page or a pane. `keeping` nil follows Keep current size on each attach; a choice lasts across split
    /// switches until the pane closes.
    func open(_ id: UUID, window: UUID?, pane showing: UUID? = nil, keeping: Bool? = nil) -> Opened? {
        if let snapshot = catalogs.first(where: { $0.window == window })?.snapshot,
           let session = Self.session(id, in: snapshot), session.fields.page != nil {
            return openPage(session, window: window).map(Opened.page)
        }
        return openPane(id, window: window, pane: showing, keeping: keeping).map(Opened.pane)
    }

    private func openPage(_ session: CatalogSession, window: UUID?) -> PageSession? {
        notice = nil
        if let page, page.sessionID == session.id, page.phase != .closed, page.phase != .gone { return page }
        guard let host = store.hosts.first(where: { $0.id == hostID }) else { return nil }
        guard session.fields.lifecycle == .live else {
            notice = "\(session.fields.name) ended on \(host.name)."
            return nil
        }
        page?.close()
        let next = PageSession(session: session, window: window, host: .init(name: host.name, address: host.address),
                               environment: .init(run: { [link] in await link.run($0) }, pageHost: pageHost, sleep: sleep))
        page = next
        next.open()
        return next
    }

    func closePage(_ shown: PageSession) {
        shown.close()
        if page === shown { page = nil }
    }

    private func makePanel(_ panel: CatalogPanel, window: UUID) -> PageSession? {
        guard let host = store.hosts.first(where: { $0.id == hostID }) else { return nil }
        return PageSession(panel: panel, window: window, host: .init(name: host.name, address: host.address),
                           environment: .init(run: { [link] in await link.run($0) }, pageHost: pageHost, sleep: sleep))
    }

    private var pageHost: PageHost {
        PageHost(channel: { [link] in link.pageLink($0) }, forward: { [link] in link.pageForward($0, onRefused: $1) },
                 upgradeKey: { [link] in await link.upgradeKey() }, connected: { [link] in link.state == .connected })
    }

    /// openPane shows `id` from the catalog of `window`, on `pane` when given, after the pane shown before it has left.
    func openPane(_ id: UUID, window: UUID?, pane showing: UUID? = nil, keeping: Bool? = nil) -> PaneSession? {
        notice = nil
        if let pane, pane.sessionID == id, pane.phase != .closed, !pane.isLeaving { return pane }
        guard let host = store.hosts.first(where: { $0.id == hostID }) else { return nil }
        guard kind != nil, let snapshot = catalogs.first(where: { $0.window == window })?.snapshot,
              let session = Self.session(id, in: snapshot) else {
            notice = "This session is no longer listed here. Pull to refresh."
            return nil
        }
        guard session.fields.lifecycle == .live else {
            notice = "\(session.fields.name) ended on \(host.name)."
            return nil
        }
        guard session.panes.contains(where: { $0.held != true }) else {
            notice = "\(session.fields.name) has no terminal pane to open. Pull to refresh."
            return nil
        }
        let presence = QuestionPresence(host: host.address, run: { [link] argv, deadline in await link.run(argv, deadline: deadline) },
                                        sleep: sleep)
        var environment = PaneEnvironment(
            attach: { [link] argv, grid, output, end in link.attach(argv, grid: grid, onStart: {}, onOutput: output, onEnd: end) },
            transport: link.transport(.presentation),
            lookup: { [weak self] fresh in await self?.lookup(id, window: window, fresh: fresh) ?? .unknown },
            connected: { [link] in link.state == .connected },
            sleep: sleep)
        environment.shows = { pane, acknowledged in
            guard let pane else { return presence.stop() }
            presence.show(pane, acknowledged: acknowledged)
        }
        environment.presenceCleared = { await presence.cleared() }
        environment.pageHost = pageHost
        environment.keepsHostSize = { [defaults] in keeping ?? defaults.bool(forKey: KeepHostSize.key) }
        environment.hostGrid = { [link, address = host.address] pane in
            guard let argv = try? RemoteSession.screenCommand(host: address, endpoint: pane.endpoint, daemon: pane.daemon) else { return nil }
            let result = await link.run(argv, deadline: 5)
            guard result.status == 0, let grid = ZmxScreen(output: result.stdout)?.grid else { return nil }
            return PtyGrid(cols: grid.columns, rows: grid.rows)
        }
        environment.stage = { [link, address = host.address] image in
            do {
                let (bundle, argv) = (try await image.bundle(), try RemoteSession.pasteReceiveCommand(host: address))
                // room for a mobile uplink of about 1 Mbit/s; a lost connection ends the run by itself
                let deadline = 15 + 10 * Double(bundle.count) / 1_000_000
                let result = try await link.attempt(argv, deadline: deadline, stdin: bundle)
                return PasteStaging.Reply(result: RemoteCommandResult(status: result.status, stdout: result.stdout, stderr: ""))
            } catch LinkError.timedOut {
                return PasteStaging.Reply(error: "Copying the image took too long on this connection.")
            } catch let error as LinkError {
                return PasteStaging.Reply(error: LinkFailure.words(error))
            } catch {
                return PasteStaging.Reply(error: PasteStaging.reason(for: error))
            }
        }
        let next = PaneSession(session: session, window: window, host: .init(name: host.name, address: host.address),
                               environment: environment, showing: showing)
        let previous = pane
        pane = next
        let before = switching
        switching = Task {
            await before?.value
            await previous?.close()
            next.open()
        }
        if let previous { noteLeft(previous, after: switching) }
        return next
    }

    /// QuestionReply is what the host said of an answer to a held question.
    enum QuestionReply: Equatable {
        case accepted
        /// ended is a question answered elsewhere, handed back to the terminal, or past its deadline.
        case ended
        /// unanswered is a call that got no reply: the host may or may not have taken the answer.
        case unanswered
        case failed(String)
    }

    /// answerQuestion sends `answer` to the agent question held on `pane`; the host takes it at most once.
    func answerQuestion(_ answer: PresentationAskAnswer, pane: UUID) async -> QuestionReply {
        guard let host = store.hosts.first(where: { $0.id == hostID }) else { return .failed("This host is no longer listed.") }
        guard let argv = try? RemoteSession.controlCommand(host: host.address,
                                                           arguments: ["question", "answer", "--pane-id", pane.uuidString]),
              let input = try? JSONEncoder().encode(answer) else {
            return .failed("The answer could not be sent.")
        }
        let result = await link.run(argv, stdin: input)
        return Self.questionReply(status: result.status, stdout: result.stdout)
    }

    static func questionReply(status: Int32, stdout: String) -> QuestionReply {
        let response = stdout.split(separator: "\n").last.flatMap { try? JSONDecoder().decode(ControlResponse.self, from: Data($0.utf8)) }
        if response?.ok == true { return .accepted }
        if response?.error == "question ended" { return .ended }
        guard status >= 0 else { return .unanswered }
        return .failed(response?.error ?? "The host refused the answer.")
    }

    enum Outcome: Equatable {
        case done
        /// created is a new session live in its catalog, ready to open.
        case created(UUID, window: UUID?)
        /// notYet is a session the host created that its catalog has not listed live in time.
        case notYet
        /// createdSnoozed is a new session a snoozed parent hides, left unopened since opening it ends that snooze.
        case createdSnoozed
        /// changed is a close the host refused while its catalog now lists other companions; confirm again.
        case changed(Closing)
        case refused(String)
        case unanswered
    }

    /// create asks the host for a session and waits for it to be live in `window`'s catalog. Never resent: a lost reply
    /// leaves the session's existence unknown.
    func create(_ action: SessionAction, window: UUID?) async -> Outcome {
        switch await run(action.arguments(window: window)) {
        case .unanswered: return .unanswered
        case .refused(let error): return .refused(error)
        case .ok(let result):
            guard let id = result?.id.flatMap(UUID.init(uuidString:)) else { return .notYet }
            guard await arrival(id, window: window) else { return .notYet }
            return holds(id, window: window) ? .createdSnoozed : .created(id, window: window)
        }
    }

    func cwd(of id: UUID, window: UUID?) -> String? {
        catalogs.first { $0.window == window }?.snapshot.flatMap { Self.session(id, in: $0) }?.fields.cwd
    }

    /// Closing is a session to close with the companions its host lists under it, the set the close expects.
    struct Closing: Equatable, Identifiable {
        let id: UUID
        let name: String
        let window: UUID?
        let catalog: UUID
        let companions: [CatalogSession]

        var companionNames: [String] { companions.map(\.fields.name) }
    }

    func servesClose(_ window: UUID?) -> Bool {
        guard let catalog = catalogs.first(where: { $0.window == window }), catalog.fresh else { return false }
        return catalog.snapshot?.versions.checkedClose == true
    }

    /// closing reads `id`'s group from `window`'s current catalog; nil when that catalog is not current or its host
    /// does not serve the checked close.
    func closing(_ id: UUID, window: UUID?) -> Closing? {
        guard servesClose(window), let snapshot = catalogs.first(where: { $0.window == window })?.snapshot,
              let session = Self.session(id, in: snapshot) else { return nil }
        let companions = snapshot.workspaces.flatMap(\.sessions).filter { $0.fields.parent == id }
        return Closing(id: id, name: session.fields.name, window: window, catalog: snapshot.catalogID, companions: companions)
    }

    /// close closes `closing`'s group. A refusal is checked against a fresh catalog: a group that changed is asked about
    /// again, and one that did not is the host's own refusal.
    func close(_ closing: Closing) async -> Outcome {
        let expected = closing.companions.map(\.id)
        switch await run(SessionAction.closeArguments(closing.id, window: closing.catalog, companions: expected)) {
        case .unanswered: return .unanswered
        case .ok: return .done
        case .refused(let error):
            _ = await lookup(closing.id, window: closing.window, fresh: true)
            guard let now = self.closing(closing.id, window: closing.window), now.companions.map(\.id) != expected else {
                return .refused(error)
            }
            return .changed(now)
        }
    }

    func customCommands() async -> Result<[String], CommandListFailure> {
        switch await run(["keymap", "list"]) {
        case .unanswered: .failure(.unanswered)
        case .refused(let error): .failure(.refused(error))
        case .ok(let result): .success(result?.keymap?.commands.map(\.name) ?? [])
        }
    }

    enum CommandListFailure: Error, Equatable {
        case refused(String)
        case unanswered
    }

    /// runCommand runs the Mac's custom command `name` against `id`; the host reports only that it started.
    func runCommand(_ name: String, on id: UUID, window: UUID, pane: UUID?) async -> Outcome {
        switch await run(SessionAction.runArguments(id, window: window, pane: pane), operands: [name]) {
        case .ok: .done
        case .refused(let error): .refused(error)
        case .unanswered: .unanswered
        }
    }

    /// rename gives `id` the custom name `name`; an empty one restores its automatic name.
    func rename(_ id: UUID, to name: String, window: UUID?) async -> Outcome {
        switch await run(SessionAction.renameArguments(id, window: window), operands: [name]) {
        case .ok: .done
        case .refused(let error): .refused(error)
        case .unanswered: .unanswered
        }
    }

    func flag(_ id: UUID, on: Bool, window: UUID?) async -> Outcome {
        Self.outcome(await run(SessionAction.flagArguments(id, on: on, window: window)))
    }

    /// holds says a snooze holds `id` in `window`'s catalog, so opening it first ends that snooze, as a Mac click does.
    func holds(_ id: UUID, window: UUID?) -> Bool {
        guard let snapshot = catalogs.first(where: { $0.window == window })?.snapshot else { return false }
        return SnoozeVisibility(snapshot, now: now()).holdsDelivery(id)
    }

    /// reach runs `then` once `id` may be opened: at once, or once the host ended the snooze holding it, as opening it
    /// on the Mac does; a showing session opens with its snooze kept. A newer reach or `stopReaching` drops one still
    /// waiting, and only an ended snooze runs `then`: a refusal or no answer stays in `notice`.
    func reach(_ id: UUID, window: UUID?, then: @escaping @MainActor () -> Void) {
        stopReaching()
        guard holds(id, window: window) else { return then() }
        waking = true
        wake = Task {
            let outcome = await unsnooze(id, window: window)
            guard !Task.isCancelled else { return }
            waking = false
            wake = nil
            switch outcome {
            case .done: then()
            case .refused(let error): notice = error
            default:
                let name = store.hosts.first { $0.id == hostID }?.name ?? "The host"
                notice = "\(name) did not answer. The session may still be snoozed: check the list."
            }
        }
    }

    func stopReaching() {
        wake?.cancel()
        wake = nil
        waking = false
    }

    /// snooze snoozes `id` for `preset`, timed by the host's clock, or changes the mode of the snooze `owner` holds.
    /// The owner is read again first: a snooze that ended or moved since the menu showed is not changed.
    func snooze(_ id: UUID, owner: UUID?, window: UUID?, preset: String?, wake: SnoozeWakeMode?) async -> Outcome {
        if let owner {
            let current = catalogs.first { $0.window == window }?.snapshot.flatMap { SnoozeVisibility($0, now: now()).owner(id) }
            guard current == owner else { return .refused("The snooze changed. Check the list and try again.") }
        }
        return Self.outcome(await run(SessionAction.snoozeArguments(owner ?? id, window: window, preset: preset, wake: wake)))
    }

    /// panelCommand runs the Mac's sidebar panel `verb` (reload or close) on `window`, as its header menu does there.
    func panelCommand(_ verb: String, window: UUID, page: UUID) async -> Outcome {
        Self.outcome(await run(SessionAction.panelArguments(verb, window: window, page: page)))
    }

    /// unsnooze brings `id` back now, with the parent whose snooze hides it.
    func unsnooze(_ id: UUID, window: UUID?) async -> Outcome {
        Self.outcome(await run(SessionAction.unsnoozeArguments(id, window: window)))
    }

    private static func outcome(_ reply: SessionAction.Reply) -> Outcome {
        switch reply {
        case .ok: .done
        case .refused(let error): .refused(error)
        case .unanswered: .unanswered
        }
    }

    private func run(_ arguments: [String], operands: [String] = []) async -> SessionAction.Reply {
        guard let host = store.hosts.first(where: { $0.id == hostID }) else { return .refused("This host is no longer listed.") }
        guard let argv = try? RemoteSession.controlCommand(host: host.address, arguments: arguments, operands: operands) else {
            return .refused("The request could not be sent.")
        }
        let result = await link.run(argv)
        return SessionAction.reply(status: result.status, stdout: result.stdout, host: host.name)
    }

    /// arrival waits until `id` is live in `window`'s catalog, through every change of it, or `arrivalWait` passes.
    private func arrival(_ id: UUID, window: UUID?) async -> Bool {
        if let snapshot = catalogs.first(where: { $0.window == window })?.snapshot, Self.isLive(id, in: snapshot) { return true }
        let live = Once<Bool>()
        arrivals[window, default: []].append((id, live))
        Task { [sleep] in
            await sleep(Self.arrivalWait)
            live.fire(false)
        }
        let answer = await live.wait() ?? false
        arrivals[window]?.removeAll { $0.live === live }
        return answer
    }

    private static func isLive(_ id: UUID, in snapshot: CatalogSnapshot) -> Bool {
        guard let session = session(id, in: snapshot) else { return false }
        return session.fields.lifecycle == .live && !session.panes.isEmpty
    }

    /// closePane leaves `shown`, and forgets it unless another session replaced it.
    func closePane(_ shown: PaneSession) async {
        if shown.pasting, pane === shown, page == nil {
            // the pane's own alert goes with its screen
            shown.cancelPaste()
            notice = notice ?? "Image not pasted. You left \(shown.name) before it was copied."
        }
        await shown.close()
        noteLeft(shown)
        if pane === shown { pane = nil }
    }

    /// needsLeave is a shown pane, or a pane closed or replaced here whose presence clear may not have reached the
    /// host.
    var needsLeave: Bool { pane != nil || !left.isEmpty }

    /// leaveForBackground leaves the shown pane once a switch in flight has settled, unless `current` says the app came
    /// back meanwhile, and returns when the host has heard the phone left every pane, so the link may close after it.
    func leaveForBackground(while current: () -> Bool) async {
        await switching?.value
        if current(), let pane {
            await pane.leaveForBackground()
            await pane.left()
        }
        for clear in Array(left.values) { await clear.value }
    }

    private func noteLeft(_ shown: PaneSession, after step: Task<Void, Never>? = nil) {
        let id = ObjectIdentifier(shown)
        left[id] = Task { [weak self] in
            await step?.value
            await shown.left()
            self?.left[id] = nil
        }
    }

    /// lookup reads `id` from the catalog of `window`; `fresh` asks for that catalog again and waits for its next whole
    /// snapshot, or for the Mac's window list to drop the window, which leaves the session missing.
    func lookup(_ id: UUID, window: UUID?, fresh: Bool) async -> CatalogLookup {
        if let mac, mac.listed, let window, !mac.windows.contains(where: { $0.id == window }) { return .missing }
        guard let catalog = catalogs.first(where: { $0.window == window }) else { return .unknown }
        guard fresh else { return catalog.snapshot.map { Self.lookup(id, in: $0) } ?? .unknown }
        let waiter = Once<CatalogLookup>()
        waiters[window, default: []].append((id, waiter))
        if let window { mac?.refresh(window) } else { server?.connected() }
        Task { [sleep] in
            await sleep(Self.lookupDeadline)
            waiter.fire(nil)
        }
        let answer = await waiter.wait()
        waiters[window]?.removeAll { $0.answer === waiter }
        return answer ?? .unknown
    }

    /// target waits for the catalog listing `alert`'s session, then reads where a tap on it lands; a host that never
    /// says what it serves, or a catalog that never comes, leaves the tap on the list.
    func target(of alert: PushAlert) async -> PushAlert.Target {
        let answer = Once<PushAlert.Target>()
        let searching = Task { answer.fire(await search(alert)) }
        let timer = Task { [sleep] in
            await sleep(Self.tapWait)
            answer.fire(.list)
        }
        // a cancelled tap ends the timer early, which answers the list at once
        let target = await withTaskCancellationHandler { await answer.wait() ?? .list } onCancel: { timer.cancel() }
        searching.cancel()
        timer.cancel()
        return target
    }

    private func search(_ alert: PushAlert) async -> PushAlert.Target {
        while !Task.isCancelled {
            if let kind {
                let window = alert.catalogWindow(kind)
                let found = await lookup(alert.session, window: window, fresh: true)
                switch found {
                case .found(let session): return alert.target(SessionList.row(session, window: window))
                case .missing: return .list
                case .unknown: break
                }
            }
            await sleep(0.2)
        }
        return .list
    }

    private static func lookup(_ id: UUID, in snapshot: CatalogSnapshot) -> CatalogLookup {
        session(id, in: snapshot).map(CatalogLookup.found) ?? .missing
    }

    private static func session(_ id: UUID, in snapshot: CatalogSnapshot) -> CatalogSession? {
        snapshot.workspaces.lazy.flatMap(\.sessions).first { $0.id == id }
    }

    /// reload asks the host again what it serves and starts its stream over.
    func reload() {
        load()
    }

    /// pause ends every stream and retry, as a backgrounded app needs; the last catalogs stay.
    func pause() {
        loading?.cancel()
        loading = nil
        probing = false
        server?.close()
        mac?.close()
        panels.pause()
    }

    func toggleFold(_ workspace: UUID, window: UUID?) {
        var set = folds[window] ?? loadFolds(foldKey(window))
        if set.remove(workspace) == nil { set.insert(workspace) }
        folds[window] = set
        saveFolds(set, foldKey(window))
    }

    func toggleWindowFold(_ window: UUID) {
        if foldedWindows.remove(window) == nil { foldedWindows.insert(window) }
        saveFolds(foldedWindows, Self.windowsKey)
    }

    /// forget drops what the phone keeps for a removed host.
    func forget() {
        pause()
        panels.forget()
        let prefix = Self.foldPrefix(hostID)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) { defaults.removeObject(forKey: key) }
    }

    private func load() {
        loading?.cancel()
        probing = true
        loading = Task { [weak self] in await self?.loadServed() }
    }

    /// loadServed reads `version` on every connection: a Mac updated or downgraded since the last one serves its windows
    /// only when it says so now.
    private func loadServed() async {
        defer { if !Task.isCancelled { probing = false } }
        guard let host = store.hosts.first(where: { $0.id == hostID }),
              let argv = try? RemoteSession.controlCommand(host: host.address, arguments: ["version"]) else { return }
        if case .unanswered = blocked { blocked = nil }
        var result: (status: Int32, stdout: String) = (-1, "")
        var thrown: String?
        do {
            result = try await link.attempt(argv)
        } catch {
            thrown = LinkFailure.words(error)
        }
        guard !Task.isCancelled else { return }
        var everyWindow = Host.Kind.servesEveryWindow(stdout: result.stdout)
        switch Host.Kind.probe(status: result.status, stdout: result.stdout) {
        case .serves(let probed):
            if kind != probed {
                kind = probed
                try? store.update(hostID) { $0.kind = probed }
            }
        case .cannotServe:
            blocked = .cannotServe("This host cannot serve its sessions; update agterm there or run agterm-server")
            return
        case .noAnswer(let why):
            // a host that served on an earlier connection keeps its stream, whose feed reports what fails now
            guard server != nil || mac != nil else {
                blocked = .unanswered(thrown ?? why)
                return
            }
            everyWindow = true
        }
        if kind == .server {
            blocked = nil
            let feed = server ?? makeServerFeed(host.address)
            server = feed
            feed.connected()
            return
        }
        guard everyWindow else {
            blocked = .cannotServe("Update agterm on this host to see its sessions here")
            mac?.close()
            return
        }
        blocked = nil
        let feed = mac ?? makeMacFeed(host.address)
        mac = feed
        feed.connected()
    }

    private func makeServerFeed(_ address: String) -> CatalogFeed {
        CatalogFeed(window: nil, host: address, transport: link.transport(.catalog), sleep: sleep,
                    events: .init(snapshot: { [weak self] snapshot in self?.updated(nil, snapshot, whole: true) }))
    }

    private func makeMacFeed(_ address: String) -> MacFeed {
        MacFeed(host: address, transport: link.transport(.catalog), sleep: sleep,
                events: .init(catalog: { [weak self] window, snapshot, whole in self?.updated(window, snapshot, whole: whole) },
                              removed: { [weak self] windows in self?.removed(windows) },
                              listed: { [weak self] windows in self?.listed(windows) }))
    }

    /// updated follows each change of a catalog: the shown pane's row and the delivered alerts, and on a whole
    /// snapshot the waiting lookups and the folds.
    private func updated(_ window: UUID?, _ snapshot: CatalogSnapshot, whole: Bool) {
        if let pane, pane.window == window, let session = Self.session(pane.sessionID, in: snapshot) { pane.catalog(session) }
        if let page, page.window == window { page.catalog(Self.session(page.sessionID, in: snapshot)) }
        if let window { panels.follow(window, snapshot.panel) }
        settle(window, snapshot, whole: whole)
        arrivals[window]?.removeAll { arrival in
            guard Self.isLive(arrival.session, in: snapshot) else { return false }
            arrival.live.fire(true)
            return true
        }
        guard whole else { return }
        for waiter in waiters.removeValue(forKey: window) ?? [] { waiter.answer.fire(Self.lookup(waiter.session, in: snapshot)) }
        prune(window, snapshot)
    }

    /// settle clears the delivered alerts of sessions no longer waiting: on every whole snapshot, since an alert may
    /// have arrived while the app was away, and on a change only when the waiting set moved.
    private func settle(_ window: UUID?, _ snapshot: CatalogSnapshot, whole: Bool) {
        guard let kind else { return }
        let waiting = Set(SessionList.build(snapshot, window: window, now: now()).needsYou.map(\.id))
        defer { alerted[window] = waiting }
        guard whole || alerted[window] != waiting else { return }
        alerts.clear(hostID, window, kind, waiting)
    }

    /// removed answers the lookups waiting on windows a Mac no longer lists.
    private func removed(_ windows: Set<UUID>) {
        for window in windows {
            for waiter in waiters.removeValue(forKey: window) ?? [] { waiter.answer.fire(.missing) }
            for arrival in arrivals.removeValue(forKey: window) ?? [] { arrival.live.fire(false) }
            alerted[window] = nil
            if page?.window == window { page?.catalog(nil) }
            panels.removed(window)
        }
    }

    /// listed clears the delivered alerts of windows a Mac no longer lists, those closed while the app was not
    /// running included: their sessions are gone with them.
    private func listed(_ windows: Set<UUID>) {
        alerts.unlisted(hostID, windows)
        panels.keepTabs(windows)
    }

    /// prune drops fold entries for workspaces a whole snapshot of that same catalog no longer has.
    private func prune(_ window: UUID?, _ snapshot: CatalogSnapshot) {
        let present = Set(snapshot.workspaces.map(\.id))
        let stored = loadFolds(foldKey(window))
        let kept = stored.intersection(present)
        if kept != stored { saveFolds(kept, foldKey(window)) }
        if folds[window] != kept { folds[window] = kept }
    }

    private static let windowsKey = "windows"

    private static func foldPrefix(_ host: Host.ID) -> String { "folded.\(host.uuidString)." }

    private func foldKey(_ window: UUID?) -> String { window?.uuidString ?? "server" }

    private func loadFolds(_ key: String) -> Set<UUID> {
        Set((defaults.stringArray(forKey: Self.foldPrefix(hostID) + key) ?? []).compactMap(UUID.init(uuidString:)))
    }

    private func saveFolds(_ folded: Set<UUID>, _ key: String) {
        defaults.set(folded.map(\.uuidString).sorted(), forKey: Self.foldPrefix(hostID) + key)
    }
}
