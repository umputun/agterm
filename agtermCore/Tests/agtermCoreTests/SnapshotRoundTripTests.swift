import Foundation
import Testing
@testable import agtermCore

// SessionSnapshot / Snapshot serialization + restore round-trips, forward-compat legacy decodes, and
// restore-time clamping.
@MainActor
struct SnapshotRoundTripTests {
    @Test func remoteSessionIsAbsentFromTheSnapshot() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let local = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        _ = store.addSession(toWorkspace: ws.id, cwd: "/b", remoteHost: "buildbox")!

        let snapshot = store.snapshot()

        let ids = snapshot.workspaces.flatMap(\.sessions).map(\.id)
        #expect(ids == [local.id])
    }

    @Test func aLivePaneThatLedOrWasNeverAttachedSavesItsLeadAndARestoreArmsIt() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let split = UUID(), scratch = UUID()
        session.createSplitTerminal(id: split)
        session.hasSplit = true
        store.recordLiveScratch(session.id, identity: scratch)
        let led = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(led, pane: session.paneIdentity)
        _ = ZmxLeadBook.shared.apply(try #require(ZmxLeadNotice(title: "zmx-role;\(led.nonce):leader:1")), pane: session.paneIdentity)
        let followed = ZmxLeadAttachment(claim: true)
        ZmxLeadBook.shared.begin(followed, pane: split)
        _ = ZmxLeadBook.shared.apply(try #require(ZmxLeadNotice(title: "zmx-role;\(followed.nonce):follower:1")), pane: split)
        ZmxLeadBook.shared.arm([scratch: "hidden"])

        let saved = try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(store.snapshot()))
        #expect(saved.workspaces[0].sessions[0].leads == [session.paneIdentity: led.nonce, scratch: "hidden"])
        ZmxLeadBook.shared.disarm([scratch])

        let restored = makeStore()
        restored.restore(from: saved, launchRestore: true)

        #expect(ZmxLeadBook.shared.pendingReclaim(pane: session.paneIdentity) == led.nonce)
        #expect(ZmxLeadBook.shared.pendingReclaim(pane: scratch) == "hidden")
        #expect(ZmxLeadBook.shared.pendingReclaim(pane: split) == nil)
    }

    @Test func paneIdentitiesRoundTrip() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        store.toggleSplit(session.id)
        let primary = session.paneIdentity
        let split = session.splitPaneIdentity
        let restored = makeStore()
        restored.restore(from: store.snapshot())
        #expect(restored.workspaces[0].sessions[0].paneIdentity == primary)
        #expect(restored.workspaces[0].sessions[0].splitPaneIdentity == split)
    }

    @Test func aLiveScratchRestoresHiddenWithItsDaemon() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        let identity = UUID()
        store.recordLiveScratch(session.id, identity: identity)
        store.toggleScratch(session.id)

        let restored = makeStore()
        restored.restore(from: store.snapshot())

        let copy = restored.workspaces[0].sessions[0]
        #expect(copy.scratchDaemon == Session.ScratchDaemon(identity: identity, shown: false))
        #expect(!copy.scratchActive)
    }

    @Test func legacySnapshotMintsPaneIdentities() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","cwd":"/tmp","isSplit":true}"#
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        #expect(snapshot.paneIdentity == nil)
        #expect(snapshot.splitPaneIdentity == nil)
        let store = makeStore()
        store.restore(from: Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [snapshot])]))
        let session = store.workspaces[0].sessions[0]
        #expect(session.splitPaneIdentity != nil)
    }

    @Test func aSessionAnOlderBuildSavedLoadsUnsnoozed() throws {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","cwd":"/tmp","flagged":true}"#
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        let store = makeStore()
        store.restore(from: Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [snapshot])]))
        #expect(store.workspaces[0].sessions[0].snooze == nil)
        #expect(store.navigableSessions.count == 1)
    }

    @Test func aSnoozeWhoseTimePassedWhileTheAppWasClosedReturnsAtRestore() throws {
        let now = Date().timeIntervalSince1970
        let passed = SessionSnapshot(id: UUID(), customName: "passed", cwd: "/a", snoozedUntil: now - 60, snoozeMode: "never")
        let pending = SessionSnapshot(id: UUID(), customName: "pending", cwd: "/b", snoozedUntil: now + 3600, snoozeMode: "on-blocked")
        let store = makeStore()
        store.restore(from: try throughDisk(Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "work", sessions: [passed, pending]),
        ])))
        #expect(store.navigableSessions.map(\.id) == [passed.id])
        #expect(store.workspaces[0].sessions[0].snooze == nil)
        #expect(store.workspaces[0].sessions[1].snooze?.mode == .onBlocked)
    }

    @Test func aSnapshotSelectingASnoozedSessionRestoresWithAShownSelection() throws {
        let until = Date().timeIntervalSince1970 + 3600
        let snoozed = SessionSnapshot(id: UUID(), customName: "snoozed", cwd: "/a", snoozedUntil: until, snoozeMode: "never")
        let shown = SessionSnapshot(id: UUID(), customName: "shown", cwd: "/b")
        let store = makeStore()
        store.restore(from: try throughDisk(Snapshot(selectedSessionID: snoozed.id, workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "work", sessions: [snoozed, shown]),
        ])))
        #expect(store.selectedSessionID == shown.id)
    }

    @Test func splitCwdRoundTripsThroughSnapshot() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.createSplitTerminal()
        session.isSplit = true
        session.currentCwd = "/a/primary"
        session.splitCwd = "/var/log"
        let snap = store.snapshot()
        let snapped = snap.workspaces[0].sessions[0]
        #expect(snapped.cwd == "/a/primary")
        #expect(snapped.splitCwd == "/var/log")
        let restored = makeStore()
        restored.restore(from: snap)
        let r = restored.workspaces[0].sessions[0]
        #expect(r.initialCwd == "/a/primary")
        #expect(r.initialSplitCwd == "/var/log")
        #expect(r.isSplit == true)
    }

    @Test func foregroundCommandRoundTripsThroughSnapshot() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.createSplitTerminal()
        session.isSplit = true
        session.foregroundCommand = ["ssh", "gate", "-p", "22"]
        session.splitForegroundCommand = ["tail", "-f", "/var/log/x"]
        let snap = store.snapshot()
        let snapped = snap.workspaces[0].sessions[0]
        #expect(snapped.foregroundCommand == ["ssh", "gate", "-p", "22"])
        #expect(snapped.splitForegroundCommand == ["tail", "-f", "/var/log/x"])
        // the executable half of the round trip is quit → next-launch bootstrap; a non-launch rebuild
        // deliberately drops the captured commands (see AppStoreRestoreSeedTests).
        let restored = makeStore()
        restored.restore(from: snap, launchRestore: true)
        let r = restored.workspaces[0].sessions[0]
        #expect(r.pendingForegroundCommand == ["ssh", "gate", "-p", "22"])
        #expect(r.pendingSplitForegroundCommand == ["tail", "-f", "/var/log/x"])
        #expect(r.initialSplitCwd == "/a", "saved without a directory, it must not follow the main pane")
        // re-snapshotting the restored store must not write the argv back — that is what makes the
        // launch-time strip durable against any save before the surfaces consume it.
        #expect(restored.snapshot().workspaces[0].sessions[0].foregroundCommand == nil)
    }

    @Test func aSampledCommandIsNotSavedForADirectoryItDidNotRunIn() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        #expect(session.recordForegroundSample(["make", "deploy"], pane: .left))
        #expect(store.snapshot().workspaces[0].sessions[0].foregroundCommand == ["make", "deploy"])

        session.currentCwd = "/b"
        #expect(store.snapshot().workspaces[0].sessions[0].foregroundCommand == nil)

        store.save()
        session.currentCwd = "/a"
        #expect(session.recordForegroundSample(["make", "deploy"], pane: .left), "the file no longer has it")

        session.currentCwd = "/b"
        session.foregroundCommand = ["make", "deploy"]
        #expect(store.snapshot().workspaces[0].sessions[0].foregroundCommand == ["make", "deploy"])
    }

    @Test func initialCommandRoundTripsThroughSnapshot() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.initialCommand = "ssh user@host -t 'ssh inner'"
        #expect(session.wasRestored == false)
        let snap = store.snapshot()
        #expect(snap.workspaces[0].sessions[0].initialCommand == "ssh user@host -t 'ssh inner'")
        let restored = makeStore()
        restored.restore(from: snap)
        let r = restored.workspaces[0].sessions[0]
        #expect(r.initialCommand == "ssh user@host -t 'ssh inner'")
        #expect(r.wasRestored == true) // the surface factory gates the re-run on this
    }

    @Test func splitCreationIdentityRoundTripsForShownAndHiddenSplits() {
        let shownStore = makeStore()
        let shownWorkspace = shownStore.addWorkspace(name: "shown")
        let shown = shownStore.addSession(toWorkspace: shownWorkspace.id, cwd: "/shown")!
        shown.isSplit = true
        shown.hasSplit = true
        shown.splitInitialCommand = "ssh split-host"
        shown.splitCommandWait = true

        let shownSnapshot = shownStore.snapshot()
        #expect(shownSnapshot.workspaces[0].sessions[0].splitInitialCommand == "ssh split-host")
        #expect(shownSnapshot.workspaces[0].sessions[0].splitCommandWait == true)

        let restoredShown = makeStore()
        restoredShown.restore(from: shownSnapshot)
        #expect(restoredShown.workspaces[0].sessions[0].splitInitialCommand == "ssh split-host")
        #expect(restoredShown.workspaces[0].sessions[0].splitCommandWait)

        let hiddenStore = makeStore()
        let hiddenWorkspace = hiddenStore.addWorkspace(name: "hidden")
        let hidden = hiddenStore.addSession(toWorkspace: hiddenWorkspace.id, cwd: "/hidden")!
        hidden.hasSplit = true
        hidden.splitInitialCommand = "ssh hidden-host"
        hidden.splitCommandWait = true

        let restoredHidden = makeStore()
        restoredHidden.restore(from: hiddenStore.snapshot())
        #expect(restoredHidden.workspaces[0].sessions[0].splitInitialCommand == "ssh hidden-host")
        #expect(restoredHidden.workspaces[0].sessions[0].splitCommandWait)
    }

    @Test func splitAxisRoundTripsAndLegacyOrUnknownValuesDefaultLeftRight() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.isSplit = true
        session.hasSplit = true
        session.splitAxis = .topBottom

        let snapshot = store.snapshot()
        #expect(snapshot.workspaces[0].sessions[0].splitAxis == .topBottom)
        let restored = makeStore()
        restored.restore(from: snapshot)
        #expect(restored.workspaces[0].sessions[0].splitAxis == .topBottom)

        let legacy = #"{"id":"00000000-0000-0000-0000-000000000001","cwd":"/tmp","isSplit":true}"#
        let legacySession = try JSONDecoder().decode(SessionSnapshot.self, from: Data(legacy.utf8))
        #expect(legacySession.splitAxis == nil)
        let legacyStore = makeStore()
        legacyStore.restore(from: Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "legacy", sessions: [legacySession]),
        ]))
        #expect(legacyStore.workspaces[0].sessions[0].splitAxis == .leftRight)

        let unknown = #"{"id":"00000000-0000-0000-0000-000000000002","cwd":"/tmp","isSplit":true,"splitAxis":"diagonal"}"#
        let unknownSession = try JSONDecoder().decode(SessionSnapshot.self, from: Data(unknown.utf8))
        #expect(unknownSession.splitAxis == nil)
    }

    @Test func anUnknownTintColorDropsOnlyTheTint() throws {
        let session = #"{"id":"00000000-0000-0000-0000-000000000003","cwd":"/tmp","flagged":true,"tint":{"color":"maroon","on":["name"]}}"#
        let decodedSession = try JSONDecoder().decode(SessionSnapshot.self, from: Data(session.utf8))
        #expect(decodedSession.tint == nil)
        #expect(decodedSession.flagged == true)

        let workspace = #"{"id":"00000000-0000-0000-0000-000000000004","name":"w","sessions":[],"collapsed":true,"tint":"red"}"#
        let decodedWorkspace = try JSONDecoder().decode(WorkspaceSnapshot.self, from: Data(workspace.utf8))
        #expect(decodedWorkspace.tint == nil)
        #expect(decodedWorkspace.collapsed == true)
    }

    @Test func hiddenSplitKeepsIdentityAndAxisButDefaultsFocusToPrimary() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        store.toggleSplit(session.id)
        let splitIdentity = session.splitPaneIdentity
        session.splitFocused = true
        store.toggleSplit(session.id)
        session.isSplit = false
        session.splitAxis = .topBottom
        let snapshot = store.snapshot()
        let saved = snapshot.workspaces[0].sessions[0]
        #expect(saved.hasSplit == true)
        #expect(saved.splitPaneIdentity == splitIdentity)
        #expect(saved.splitAxis == .topBottom)

        let restored = makeStore()
        restored.restore(from: snapshot)
        let result = restored.workspaces[0].sessions[0]
        #expect(result.hasSplit)
        #expect(!result.isSplit)
        #expect(!result.splitFocused)
        #expect(result.splitPaneIdentity == splitIdentity)
        #expect(result.splitAxis == .topBottom)
    }

    @Test func companionLinksAndParentFoldRoundTripThroughSnapshot() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: ws.id, cwd: "/parent"))
        let companion = try store.addCompanion(to: parent.id).get()
        parent.isExpanded = false

        let snapshot = store.snapshot()
        let restored = makeStore()
        restored.restore(from: snapshot)

        let sessions = try #require(restored.workspaces.first).sessions
        #expect(sessions.map(\.id) == [parent.id, companion.id])
        #expect(sessions[1].parentID == parent.id)
        #expect(!sessions[0].isExpanded)
        #expect(sessions[1].isExpanded)
        #expect(snapshot.workspaces[0].sessions[1].collapsed == nil)
    }

    @Test func restoreDropsAnInvalidCompanionLinkAndRegroupsAHandEditedOrder() {
        let parent = UUID()
        let companion = UUID()
        let orphan = UUID()
        let other = UUID()
        let snapshot = Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [
            SessionSnapshot(id: companion, customName: nil, cwd: "/c", parentID: parent),
            SessionSnapshot(id: other, customName: nil, cwd: "/o"),
            SessionSnapshot(id: parent, customName: nil, cwd: "/p"),
            SessionSnapshot(id: orphan, customName: nil, cwd: "/x", parentID: UUID()),
        ])])
        let store = makeStore()

        store.restore(from: snapshot)

        let sessions = store.workspaces[0].sessions
        #expect(sessions.map(\.id) == [other, parent, companion, orphan])
        #expect(sessions.map(\.parentID) == [nil, nil, parent, nil])
    }

    // `stored` is the JSON-ESCAPED body: an unescaped control byte is invalid JSON, so embedding one would
    // test the parser's leniency instead of the context rule.
    @Test(arguments: [#""#, #"   "#, #"PR\n517"#, #"PR\u2028517"#, #"PR\t517"#, #"PR517\n"#])
    func handEditedInvalidContextDropsWithoutFailingTheDecode(stored: String) throws {
        let json = #"{"id":"\#(UUID().uuidString)","cwd":"/tmp","context":"\#(stored)","customName":"keep"}"#
        let snap = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        #expect(snap.context == nil)
        #expect(snap.customName == "keep")
    }

    @Test func emptyRestoreCommandRoundTripsAsEmptyNotNil() throws {
        // "" is the tri-state's "pinned to nothing"; collapsing it to nil turns the opt-out back into
        // auto-capture.
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.createSplitTerminal()
        session.isSplit = true // a split pin only survives a rebuild that rebuilds the split
        session.restoreCommand = ""
        session.splitRestoreCommand = ""
        let data = try JSONEncoder().encode(store.snapshot())
        let decoded = try JSONDecoder().decode(Snapshot.self, from: data)
        #expect(decoded.workspaces[0].sessions[0].restoreCommand == "")
        #expect(decoded.workspaces[0].sessions[0].splitRestoreCommand == "")
        let restored = makeStore()
        restored.restore(from: decoded)
        #expect(restored.workspaces[0].sessions[0].restoreCommand == "")
        #expect(restored.workspaces[0].sessions[0].splitRestoreCommand == "")
    }

    private func throughDisk(_ snapshot: Snapshot) throws -> Snapshot {
        try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(snapshot))
    }

    @Test func aFilePageRowRoundTripsWithItsOptions() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let overlay = HtmlOverlay(source: .file(path: "/tmp/site/index.html", grantRoot: "/tmp/site"), navigation: true,
                                  javascript: true, acceptFiles: true, chromeless: true, pageKeysFirst: true)
        let page = try addPageRow(to: store, workspace: ws.id, overlay: overlay, backgroundColor: "#102030")
        store.renameSession(page.id, to: "dash")
        page.flagged = true
        page.context = "build status"

        let snapshot = try throughDisk(store.snapshot())
        let saved = try #require(snapshot.workspaces.first { $0.id == ws.id }?.sessions.first)
        let restored = makeStore()
        restored.restore(from: snapshot)

        #expect(saved.page == PageSnapshot(source: .file(path: "/tmp/site/index.html", grantRoot: "/tmp/site"),
                                           javascript: true, acceptFiles: true, navigation: true, chromeless: true,
                                           pageKeysFirst: true, backgroundColor: "#102030"))
        #expect(saved.paneIdentity == nil)
        #expect(saved.cwd == "/page")
        let row = try #require(restored.session(withID: page.id))
        #expect(row.effectiveCwd == "/page")
        let shown = try #require(row.htmlOverlay)
        #expect(row.content == .page)
        #expect(shown.source == overlay.source)
        #expect(shown.javascript && shown.acceptFiles && shown.navigation && shown.chromeless)
        #expect(!shown.persistent && !shown.browse)
        #expect(shown.pageKeysFirst)
        #expect(restored.htmlOverlayNodes(row, zoom: nil, viewerZoom: nil)?.first?.pageKeysFirst == true)
        #expect(shown.id != overlay.id)
        #expect(row.overlayActive)
        #expect(row.overlayBackgroundColor == "#102030")
        #expect(row.overlaySizePercent == nil)
        #expect(row.displayName == "dash")
        #expect(row.flagged)
        #expect(row.context == "build status")
        #expect(row.locallyManagedPaneIdentities.isEmpty)
    }

    @Test func aMarkdownPageRowRoundTripsWithItsLinks() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let path = "/tmp/docs/guide.md"
        let grant = try #require(MarkdownPage.linkGrant(for: path))
        let overlay = HtmlOverlay(source: .markdown(path: path), navigation: true, markdownLinks: grant)
        let page = try addPageRow(to: store, workspace: ws.id, overlay: overlay)

        let snapshot = try throughDisk(store.snapshot())
        let restored = makeStore()
        restored.restore(from: snapshot)

        let shown = try #require(restored.session(withID: page.id)?.htmlOverlay)
        #expect(shown.source == .markdown(path: path))
        #expect(shown.navigation)
        #expect(shown.markdownLinks == grant)
    }

    @Test func aPageParentRoundTripsWithTerminalAndPageCompanions() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let root = try addPageRow(to: store, workspace: ws.id, overlay: HtmlOverlay(source: .file(path: "/tmp/root.html", grantRoot: nil)))
        let after = try #require(store.addSession(toWorkspace: ws.id, cwd: "/after"))
        let terminal = try store.addCompanion(to: root.id, options: CompanionOptions(cwd: "/term")).get()
        let url = try #require(URL(string: "https://example.com"))
        let nested = try store.addPageCompanion(to: root.id, overlay: HtmlOverlay(source: .url(url))).get()
        root.isExpanded = false

        let restored = makeStore()
        restored.restore(from: try throughDisk(store.snapshot()))

        let sessions = try #require(restored.workspaces.first { $0.id == ws.id }).sessions
        #expect(sessions.map(\.id) == ([root.id, terminal.id, nested.id, after.id] as [UUID]))
        #expect(sessions.map(\.content) == [.page, .terminal, .page, .terminal])
        #expect(sessions.map(\.parentID) == [nil, root.id, root.id, nil])
        #expect(!sessions[0].isExpanded)
        #expect(sessions[0].htmlOverlay?.source == .file(path: "/tmp/root.html", grantRoot: nil))
        #expect(sessions[1].paneIdentity == terminal.paneIdentity)
        #expect(sessions[1].initialCwd == "/term")
        #expect(sessions[2].htmlOverlay?.source == .url(url))
        #expect(restored.companions(of: root.id).map(\.id) == [terminal.id, nested.id])
    }

    @Test func aReplicaPageRowIsAbsentFromTheSnapshot() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let local = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let replica = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b", remoteHost: "buildbox", content: .page))
        let overlay = HtmlOverlay(source: .replica(path: "/srv/page.html", content: .html), replicaOf: UUID())
        #expect(store.openHtmlOverlay(replica.id, pane: nil, overlay: overlay, sizePercent: nil) == nil)
        let url = try #require(URL(string: "https://example.com"))
        let remoteURL = try addPageRow(to: store, workspace: ws.id, overlay: HtmlOverlay(source: .url(url)))
        let remote = try #require(store.addSession(toWorkspace: ws.id, cwd: "/c", remoteHost: "buildbox", content: .page))
        #expect(store.openHtmlOverlay(remote.id, pane: nil, overlay: HtmlOverlay(source: .url(url)), sizePercent: nil) == nil)

        let ids = store.snapshot().workspaces.first { $0.id == ws.id }?.sessions.map(\.id)

        #expect(ids == [local.id, remoteURL.id])
        #expect(replica.pageSnapshot == nil)
        #expect(remote.pageSnapshot == nil)
    }

    @Test(arguments: [#"{"url":"ftp://example.com"}"#, #"{"javascript":true}"#, #"{"file":42}"#, #""page""#,
                      #"{"slides":"/tmp/deck.key"}"#])
    func anUnreadablePageDescriptorRestoresAFailedPageRowWithItsCompanions(page: String) throws {
        let root = UUID(), companion = UUID(), pane = UUID(), workspace = UUID()
        let json = #"{"id":"\#(root.uuidString)","cwd":"/tmp","customName":"dash","page":\#(page)}"#
        let unreadable = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        let store = makeStore()

        store.restore(from: Snapshot(workspaces: [WorkspaceSnapshot(id: workspace, name: "work", sessions: [
            unreadable,
            SessionSnapshot(id: companion, paneIdentity: pane, customName: nil, cwd: "/tmp", parentID: root),
        ])]))

        let row = try #require(store.session(withID: root))
        let shown = try #require(row.htmlOverlay)
        #expect(row.content == .page)
        #expect(row.displayName == "dash")
        #expect(shown.source == .unreadable(reason: PageSnapshot.unreadableReason))
        #expect(shown.loadState == .failed)
        #expect(shown.loadError == PageSnapshot.unreadableReason)
        #expect(row.locallyManagedPaneIdentities.isEmpty)
        #expect(store.companions(of: root).map(\.id) == [companion])
        #expect(PaneIdentityInventory.identities(in: store.workspaces.flatMap(\.sessions)) == [pane])
        #expect(store.htmlOverlayNodes(row, zoom: nil, viewerZoom: nil)?.first.map { [$0.file, $0.url, $0.document] } == [nil, nil, nil])
    }

    @Test func anUnreadablePageRowSurvivesASecondSave() throws {
        let root = UUID(), companion = UUID()
        let json = #"{"id":"\#(root.uuidString)","cwd":"/tmp","page":{"url":"ftp://example.com","navigation":true}}"#
        let first = makeStore()
        first.restore(from: Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [
            try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8)),
            SessionSnapshot(id: companion, paneIdentity: UUID(), customName: nil, cwd: "/tmp", parentID: root),
        ])]))
        let second = makeStore()

        second.restore(from: try throughDisk(first.snapshot()))
        let saved = try throughDisk(second.snapshot()).workspaces[0].sessions

        #expect(saved.map(\.id) == [root, companion])
        #expect(saved[0].page == PageSnapshot(source: .unreadable(PageSnapshot.unreadableReason)))
        #expect(saved[0].paneIdentity == nil)
        #expect(second.session(withID: root)?.content == .page)
        #expect(second.session(withID: root)?.htmlOverlay?.loadState == .failed)
        #expect(second.companions(of: root).map(\.id) == [companion])
    }

    @Test func rootSessionsRoundTripInTheRoot() throws {
        let store = makeStore()
        store.addWorkspace(name: "work")
        store.ensureRoot()
        let root = try #require(store.rootWorkspace)
        let top = try #require(store.addSession(toWorkspace: root.id, cwd: "/top"))
        let restored = makeStore()

        restored.restore(from: store.snapshot())

        #expect(restored.rootWorkspace?.sessions.map(\.id) == [top.id])
    }
}
