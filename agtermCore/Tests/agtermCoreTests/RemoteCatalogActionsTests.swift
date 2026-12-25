import Foundation
import Testing
@testable import agtermCore

@MainActor
final class RemoteCatalogActionsTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agts-actions-\(UUID().uuidString)")
    private let store: AppStore
    private let effects = Effects()
    private let mirror: RemoteCatalogMirror
    private let script = Script()
    private var actions: RemoteCatalogActions!
    private static let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")
    private static let versions = CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1)
    private let catalogID = UUID()
    private let workspaceID = UUID()
    private let sessionID = UUID()
    private let panes = [UUID(), UUID()]

    init() {
        store = AppStore(persistence: PersistenceStore(directory: directory), paneFinalizer: nil)
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState())
        let script = script
        actions = RemoteCatalogActions(mirror: mirror, runner: { argv in await script.answer(argv) })
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private final class Effects: RemoteCatalogEffects {
        func attachCommand(host: String, pane: CatalogPane, claim: Bool) -> String { "attach \(host) \(pane.daemon)\(claim ? " claim" : "")" }
        func catalogRowAdded(_: Session) {}
        func catalogRowRemoved(_: UUID) {}
        func catalogRowEnded(_: UUID) {}
        func catalogPaneNeedsAttach(_: UUID, session _: UUID) {}
        func catalogBound(_: UUID) -> Bool { true }
        func catalogStateChanged(_: RemoteCatalogMirror.State) {}
    }

    @MainActor
    private final class Script {
        var commands: [(String) -> String] = []
        var lookups: [(String) -> String] = []
        var calls: [[String]] = []
        var lookupGate: CheckedContinuation<Void, Never>?
        var gateNextLookup = false
        var commandGate: CheckedContinuation<Void, Never>?
        var gateNextCommand = false
        var commandStatus: Int32 = 0
        var commandStatuses: [Int32] = []

        func answer(_ argv: [String]) async -> (status: Int32, stdout: String) {
            calls.append(argv)
            let line = Self.plain(argv)
            let opID = Self.opID(line)
            guard line.contains(" catalog op ") else {
                if gateNextCommand {
                    gateNextCommand = false
                    await withCheckedContinuation { commandGate = $0 }
                }
                let status = commandStatuses.isEmpty ? commandStatus : commandStatuses.removeFirst()
                return (status, commands.isEmpty ? "" : commands.removeFirst()(opID))
            }
            if gateNextLookup {
                gateNextLookup = false
                await withCheckedContinuation { lookupGate = $0 }
            }
            return (0, lookups.isEmpty ? "" : lookups.removeFirst()(opID))
        }

        func openCommandGate() {
            commandGate?.resume()
            commandGate = nil
        }

        func openGate() {
            lookupGate?.resume()
            lookupGate = nil
        }

        static func plain(_ argv: [String]) -> String {
            (argv.last ?? "").replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\\", with: "")
        }

        static func opID(_ line: String) -> String {
            let marker = line.range(of: "--op-id ") ?? line.range(of: " catalog op ")
            return marker.map { String(line[$0.upperBound...].prefix(36)) } ?? ""
        }

        var lookupCalls: [String] { calls.map(Self.plain).filter { $0.contains(" catalog op ") } }
        var commandCalls: [String] { calls.map(Self.plain).filter { !$0.contains(" catalog op ") } }
    }

    private func reply(_ outcome: CatalogReceipt.Outcome, epoch: String = "e1", rev: Int? = nil, ok: Bool = true,
                       id: String? = nil) -> (String) -> String {
        { opID in
            var result = ControlResult()
            result.receipt = CatalogReceipt(opID: opID, epoch: epoch, outcome: outcome, rev: rev,
                                            error: outcome == .refused ? "refused here" : nil)
            result.id = id
            let response = ControlResponse(ok: ok && (outcome == .applied || outcome == .noop), result: result,
                                           error: outcome == .refused ? "refused here" : nil)
            return String(decoding: (try? JSONEncoder().encode(response)) ?? Data(), as: UTF8.self)
        }
    }

    private func queue(_ build: @escaping (String) -> String, before: (() -> Void)? = nil) {
        script.commands.append { opID in
            before?()
            return build(opID)
        }
    }

    private func queueLookup(_ build: @escaping (String) -> String) {
        script.lookups.append(build)
    }

    private func session(_ id: UUID, panes: [UUID]) -> CatalogSession {
        let catalogPanes = panes.map { CatalogPane(identity: $0, daemon: "agterm-\($0.uuidString)", endpoint: Self.endpoint) }
        return CatalogSession(fields: CatalogSessionFields(id: id, name: "s", parent: nil, cwd: "/srv", primary: panes.first ?? UUID(),
                                                           axis: panes.count > 1 ? "vertical" : nil, shown: panes.count > 1,
                                                           lifecycle: panes.isEmpty ? .ended : .live),
                              panes: catalogPanes)
    }

    private func snapshot(epoch: String = "e1", rev: Int = 0, sessions: [CatalogSession]? = nil) -> CatalogSnapshot {
        CatalogSnapshot(epoch: epoch, rev: rev, catalogID: catalogID, versions: Self.versions,
                        workspaces: [CatalogWorkspace(id: workspaceID, name: "w", sessions: sessions ?? [session(sessionID, panes: panes)])])
    }

    private func install(_ snapshot: CatalogSnapshot) {
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: snapshot.epoch, versions: Self.versions)))
        _ = mirror.receive(.snapshot(snapshot))
    }

    private func settleLookups() async {
        await actions.lookupTask?.value
    }

    private var rename: RemoteOperation { .renameSession(sessionID, name: "build") }

    private func send(_ operation: RemoteOperation) async -> ControlResponse {
        switch actions.prepare(operation) {
        case .ready(let prepared): await actions.send(prepared)
        case .refused(let refusal): refusal
        }
    }

    @Test func aRunningServerThatCannotDecodeACompanionMoveIsAFinalAnswer() async {
        install(snapshot())
        let refusal = ControlResponse(ok: false, error: "invalid request: unknown cmd session.companion.move")
        queue({ _ in String(decoding: (try? JSONEncoder().encode(refusal)) ?? Data(), as: UTF8.self) })

        let response = await send(.moveCompanion(sessionID, parent: UUID(), index: nil))
        await settleLookups()

        #expect(response.error == "the agterm-server on box is too old for companion moves")
        #expect(actions.marks.isEmpty)
        #expect(script.lookupCalls.isEmpty)
    }

    @Test func aServerCliThatRefusesAMarkdownPageRowIsAFinalAnswer() async throws {
        install(snapshot())
        script.commandStatus = 64
        let page = try #require(RemotePageOptions(ControlSessionOverlayOpenOptions(
            command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil, page: .markdown(path: "/srv/notes.md"))))

        let response = await send(.newPage(anchor: sessionID, companion: false, page: page))
        await settleLookups()

        #expect(!response.ok)
        #expect(actions.marks.isEmpty)
        #expect(script.lookupCalls.isEmpty)
    }

    @Test func theSameActionOnTheSameRowIsHeldWhilePending() async {
        install(snapshot())
        queue(reply(.applied, rev: 5))
        queue(reply(.noop))
        _ = await send(rename)

        let repeated = await send(rename)
        let other = await send(.swap(sessionID))

        #expect(repeated.error == "Rename Session is still pending on box")
        #expect(other.ok)
        #expect(script.commandCalls.count == 2)
    }

    @Test func aLostReplyIsSettledByALookupWhereItWasSent() async {
        install(snapshot(rev: 3))
        queue({ _ in "" })
        queueLookup(reply(.applied, rev: 3))

        let response = await send(rename)
        let marked = actions.marks
        await settleLookups()

        #expect(!response.ok)
        #expect(marked.map(\.unknown) == [true])
        #expect(script.lookupCalls.count == 1)
        #expect(script.lookupCalls.first?.contains("--epoch e1 --rev 3 --json") == true)
        #expect(actions.marks.isEmpty)
    }

    @Test func aHideChoosesThePaneOnlyOnceTheServerAppliedItAndNoNewStatusCame() async throws {
        install(snapshot())
        let row = try #require(store.session(withID: sessionID))
        func hide(_ answer: @escaping (String) -> String, before: (() -> Void)? = nil) async -> Bool {
            row.isSplit = true
            row.dropPaneChoice()
            queue(answer, before: before)
            _ = await send(.setSplit(sessionID, shown: false, axis: nil))
            await settleLookups()
            row.isSplit = false
            return row.keepsChosenPane
        }

        var keptWhilePending = false
        let applied = await hide(reply(.applied, rev: 0)) {
            row.isSplit = false
            keptWhilePending = row.keepsChosenPane
        }
        let refused = await hide(reply(.refused))
        let blockedMeanwhile = await hide(reply(.applied, rev: 0)) {
            self.store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: self.sessionID)
        }
        queueLookup(reply(.applied, rev: 0))
        let lookedUp = await hide { _ in "" }

        #expect(keptWhilePending)
        #expect(applied)
        #expect(!refused)
        #expect(!blockedMeanwhile)
        #expect(lookedUp)
    }

    @Test func aCreateThatCommittedAndLostItsReplyIsAppliedByALookupAfterARestart() async {
        install(snapshot())
        queue({ _ in "" })
        queueLookup({ _ in "" })
        _ = await send(.newWorkspace(name: "dev"))
        await settleLookups()
        queueLookup(reply(.applied, epoch: "e2", rev: 4))

        install(snapshot(epoch: "e2", rev: 4))
        await settleLookups()

        #expect(script.lookupCalls.count == 2)
        #expect(actions.marks.isEmpty)
    }

    @Test(arguments: [false, true])
    func aNewWorkspaceIsCurrentUnlessTheUserMovedOnBeforeItArrived(movedOn: Bool) async {
        let created = UUID(), other = UUID()
        install(snapshot(sessions: [session(sessionID, panes: panes), session(other, panes: [UUID()])]))
        store.selectSession(sessionID)
        store.setFocusedWorkspace(workspaceID)
        queue(reply(.applied, rev: 1, id: created.uuidString))
        var changes = 0
        actions.onChange = { [weak self] in
            changes += 1
            let replied = changes == 2
            guard replied else { return }
            Task { @MainActor in
                guard let self else { return }
                if movedOn { self.store.selectSession(other) }
                let added = CatalogWorkspace(id: created, name: "dev", sessions: [])
                _ = self.mirror.receive(.delta(epoch: "e1", rev: 1, change: .workspaceAdded(added, index: 1)))
            }
        }

        let response = await send(.newWorkspace(name: "dev"))

        #expect(response.result?.id == created.uuidString)
        #expect(store.currentWorkspaceID == (movedOn ? workspaceID : created))
        #expect(store.visibleWorkspaces.map(\.id) == [workspaceID, created])
        #expect(store.focusEnabled)
    }

    @Test func aPaneActionKeepsThePanesSeenWhenItWasDecided() async throws {
        install(snapshot())
        queue(reply(.refused))
        guard case .ready(let prepared) = actions.prepare(.swap(sessionID)) else { Issue.record("not prepared"); return }
        let replacement = CatalogPane(identity: UUID(), daemon: "agterm-new", endpoint: Self.endpoint)
        _ = mirror.receive(.delta(epoch: "e1", rev: 1, change: .paneRemoved(panes[1], session: sessionID)))
        _ = mirror.receive(.delta(epoch: "e1", rev: 2, change: .paneAdded(replacement, session: sessionID)))

        _ = await actions.send(prepared)

        let line = script.commandCalls.first ?? ""
        #expect(line.contains("--expect-panes \(panes[0].uuidString),\(panes[1].uuidString) --op-id"))
        #expect(!line.contains(replacement.identity.uuidString))
    }

    @Test func aRemoteCliThatRefusesTheIntentRunsTheOperationOnceWithoutIt() async {
        install(snapshot())
        script.commandStatuses = [64, 0]
        queue({ _ in "" })
        queue(reply(.applied, rev: 1, id: "new-id"))

        let response = await send(.newSession(workspace: workspaceID, shell: RemoteShellOptions(command: "codex")))

        #expect(response.result?.id == "new-id")
        #expect(script.commandCalls.count == 2)
        #expect(script.commandCalls[0].contains("--attach-pending"))
        #expect(!script.commandCalls[1].contains("--attach-pending"))
        #expect(Script.opID(script.commandCalls[0]) == Script.opID(script.commandCalls[1]))
    }

    @Test func anOperationWithoutTheIntentIsNeverRetried() async {
        install(snapshot())
        script.commandStatus = 64

        let response = await send(rename)

        #expect(response.ok == false)
        #expect(script.commandCalls.count == 1)
    }

    @Test func everyCommandAndLookupToAMacNamesItsWindow() async {
        let window = UUID()
        let mac = RemoteCatalogMirror(host: "mac", store: store, effects: effects, viewState: RemoteWindowViewState(),
                                      originWindow: window)
        let script = script
        let macActions = RemoteCatalogActions(mirror: mac, runner: { argv in await script.answer(argv) })
        _ = mac.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: Self.versions)))
        _ = mac.receive(.snapshot(snapshot(rev: 3)))
        queue({ _ in "" })
        queueLookup(reply(.applied, rev: 3))

        guard case .ready(let prepared) = macActions.prepare(rename) else {
            Issue.record("not prepared")
            return
        }
        _ = await macActions.send(prepared)
        await macActions.lookupTask?.value

        #expect(script.commandCalls.count == 1)
        #expect(script.lookupCalls.count == 1)
        #expect(script.calls.map(Script.plain).allSatisfy { $0.contains("--window \(window.uuidString)") })
    }

    private func recentItem(_ sessions: [UUID]) -> ControlRecentItem {
        ControlRecentItem(id: UUID().uuidString, kind: "session", title: "s", subtitle: nil, closedAt: 0,
                          workspaceID: workspaceID.uuidString, sessionIDs: sessions.map(\.uuidString), host: nil)
    }

    private func installMac(_ snapshot: CatalogSnapshot) {
        mirror.checkVersions(nil, mac: Self.versions, app: nil)
        install(snapshot)
    }

    private func answering(_ edit: @escaping (inout ControlResult) -> Void) -> (String) -> String {
        let base = reply(.applied, rev: 1)
        return { opID in
            var response = try? JSONDecoder().decode(ControlResponse.self, from: Data(base(opID).utf8))
            if var result = response?.result {
                edit(&result)
                response?.result = result
            }
            return String(decoding: (try? JSONEncoder().encode(response)) ?? Data(), as: UTF8.self)
        }
    }

    private func macActions(window: UUID = UUID()) -> RemoteCatalogActions {
        let mac = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState(), originWindow: window)
        let script = script
        return RemoteCatalogActions(mirror: mac, runner: { argv in await script.answer(argv) })
    }

    private func splitPane(held: Bool) -> CatalogPane {
        CatalogPane(identity: panes[1], daemon: "agterm-\(panes[1].uuidString)", endpoint: Self.endpoint, held: held ? true : nil)
    }

    private func rowWithHeldSplit() -> CatalogSession {
        var row = session(sessionID, panes: panes)
        row.panes[1] = splitPane(held: true)
        return row
    }

    private func reopenReply() {
        queue(answering { $0.recentOpen = ControlRecentOpen(item: self.recentItem([self.sessionID]), window: UUID().uuidString, complete: true) })
    }

    // a reopened hidden split showed "Ended on HOST" in a remote window until it was shown there
    @Test func aReopenAsksTheOriginToStartEveryPane() async {
        installMac(snapshot(sessions: []))
        reopenReply()

        _ = await send(.reopenRecent(nil))

        #expect(script.commandCalls.first?.contains("--attach-pending") == true)
    }

    @Test func aNewStreamDropsTheClaimOfAPaneStillHeld() async throws {
        installMac(snapshot(sessions: []))
        reopenReply()
        _ = await send(.reopenRecent(nil))
        _ = mirror.receive(.delta(epoch: "e1", rev: 1, change: .sessionAdded(rowWithHeldSplit(), workspace: workspaceID, index: 0)))

        mirror.subscribing()
        install(snapshot(epoch: "e2", sessions: [rowWithHeldSplit()]))
        _ = mirror.receive(.delta(epoch: "e2", rev: 1, change: .paneChanged(splitPane(held: false), session: sessionID)))

        #expect(store.session(withID: sessionID)?.splitInitialCommand == "attach box agterm-\(panes[1].uuidString)")
    }
}
